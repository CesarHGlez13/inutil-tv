package dev.cesar.tubotv

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.IpPrefix
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.util.Base64
import android.util.Log
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.channels.SocketChannel
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager
import kotlin.random.Random

/**
 * Túnel VPN real a nivel de app (sub-opcodes `0x05`/`0x06` del relay, v3.3.65).
 *
 * El builder limita el túnel a ESTA app (`addAllowedApplication`), así el resto
 * del dispositivo sigue saliendo por la red normal (misma semántica que el modo
 * per-app de Psiphon). Los paquetes IP crudos viajan dentro de frames WebSocket
 * cifrados hacia `wss://api.inutix.com/v1/tun` y salen desde la IP residencial
 * del nodo.
 *
 * Protocolo dentro del payload del frame WS (primer byte):
 *   0x05 = OPEN `[0x05][mtu:u16]`         -> ACK `[0x00][mtu:u16]`
 *   0x06 = paquete IP crudo `[0x06][IP]`
 *   0x09/0x0A = ping/pong RFC 6455 (el relay manda `inutix` cada 25 s)
 *
 * Solo una sesión VPN a la vez en el nodo: si hay otra abierta, el relay
 * responde `[0x01]vpn_en_curso`. El relay tarda varios segundos en liberar el
 * slot tras una desconexión, por eso el reintento espera antes de reabrir.
 */
class TunnelVpnService : VpnService() {

    companion object {
        private const val TAG = "InutilTunnelVpn"
        private const val WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        private const val SUB_VPN_OPEN = 0x05
        private const val SUB_VPN_PACKET = 0x06

        private const val SOCKET_HANDSHAKE_TIMEOUT_MS = 6_500
        private const val SOCKET_READ_TIMEOUT_MS = 65_000
        private const val TRANSPORT_CACHE_PREFS = "inutix_vpn_transport_cache"
        private const val ORACLE_CUSTOM_HOST = "vpn2.inutix.com"
        private const val ORACLE_WORKERS_HOST = "inutix-vpn-oracle.scada-xiaomi-server.workers.dev"

        /** Acción de parada FORZADA desde el plugin/toggle (ver `onStartCommand`). */
        const val ACTION_STOP_TUNNEL = "inutix.stop_tunnel"

        /** Estado visible para el plugin/Flutter. */
        @Volatile var running = false
        @Volatile var connected = false
        @Volatile var lastError = ""
        @Volatile var tlsTolerantUsed = false
        @Volatile var transportMode = ""
        val upPackets = AtomicLong(0)
        val downPackets = AtomicLong(0)
        val upBytes = AtomicLong(0)
        val downBytes = AtomicLong(0)

        /** Params del último arranque, para reintentos y reconstrucción. */
        private var lastParams: Bundle? = null

        fun buildParams(
            host: String, port: Int, tls: Boolean, token: String,
            mtu: Int, localIp: String, peerIp: String,
            endpointIps: List<String> = emptyList(),
            tlsTolerant: Boolean = true,
            proxyHostPort: String = "",
            proxyIps: List<String> = emptyList(),
        ): Bundle = Bundle().apply {
            putString("host", host); putInt("port", port); putBoolean("tls", tls)
            putString("token", token); putInt("mtu", mtu)
            putString("localIp", localIp); putString("peerIp", peerIp)
            putStringArrayList("endpointIps", ArrayList(endpointIps))
            putBoolean("tlsTolerant", tlsTolerant)
            putString("proxyHostPort", proxyHostPort)
            putStringArrayList("proxyIps", ArrayList(proxyIps))
        }

        fun snapshot(): Map<String, Any?> = mapOf(
            "running" to running,
            "connected" to connected,
            "upPackets" to upPackets.get(),
            "downPackets" to downPackets.get(),
            "upBytes" to upBytes.get(),
            "downBytes" to downBytes.get(),
            "lastError" to lastError,
            "tlsTolerantUsed" to tlsTolerantUsed,
            "transportMode" to transportMode,
        )

        /**
         * Arranque normal de un servicio en segundo plano (la app está al
         * frente cuando el usuario activa el toggle). No se usa
         * `startForegroundService` porque obligaría a publicar una notificación
         * permanente dentro de los primeros 5 s.
         */
        fun launch(context: Context, params: Bundle) {
            val intent = Intent(context, TunnelVpnService::class.java).putExtras(params)
            try {
                context.startService(intent)
            } catch (t: Throwable) {
                Log.w(TAG, "launch fallido", t)
            }
        }
    }

    private class TunnelCodedException(val code: String, message: String) : IOException(message)

    private data class ParsedProxy(val host: String, val port: Int, val authHeader: String?)

    private enum class TransportKind { WS_TCP, H3_UDP, H2_TCP }

    private data class TransportCandidate(
        val kind: TransportKind,
        val port: Int,
        val hostOverride: String = "",
        val labelOverride: String = "",
    ) {
        val id: String
            get() {
                if (labelOverride.isNotEmpty()) return labelOverride
                return when (kind) {
                    TransportKind.WS_TCP -> if (port == 443) "ws" else "ws:$port"
                    TransportKind.H3_UDP -> if (port == 443) "h3" else "h3:$port"
                    TransportKind.H2_TCP -> if (port == 443) "h2" else "h2:$port"
                }
            }
    }

    /**
     * Escalera multiprotocolo + multipuerto + multinodo (Huawei + Oracle Cloud, v3.3.69):
     *   1. WS TCP 443 (Huawei)           -> redes abiertas / 4G / 5G (700 Mbps)
     *   2. HTTP/3 UDP 443 (Huawei)       -> vence proxies corporativos TCP (tipo Ford)
     *   3. HTTP/3 UDP 443 (Oracle N2)    -> failover/capacidad extra en nube 24/7
     *   4. WS TCP 443 (Oracle workers)   -> dominio *.workers.dev (vence bloqueo de *.inutix.com sin UDP)
     *   5. HTTP/2 TCP 443 (Oracle wdev)  -> *.workers.dev sin WS y sin UDP
     *   6. WS TCP 8443 (Huawei)          -> puerto HTTPS alterno Cloudflare
     *   7. HTTP/3 UDP 8443 (Huawei)      -> puerto QUIC alterno Cloudflare
     *   8. HTTP/2 TCP 443 (Huawei)       -> HTTPS estándar sin WS
     *   9. WS TCP 443 (Oracle N2)        -> respaldo WS en Oracle
     *  10. Puertos alternos 2053 / 2083 / 2096
     */
    private val multiTransportCascade = listOf(
        TransportCandidate(TransportKind.WS_TCP, 443),
        TransportCandidate(TransportKind.H3_UDP, 443),
        TransportCandidate(TransportKind.H3_UDP, 443, ORACLE_CUSTOM_HOST, "h3:n2"),
        TransportCandidate(TransportKind.WS_TCP, 443, ORACLE_WORKERS_HOST, "ws:wdev"),
        TransportCandidate(TransportKind.H2_TCP, 443, ORACLE_WORKERS_HOST, "h2:wdev"),
        TransportCandidate(TransportKind.WS_TCP, 8443),
        TransportCandidate(TransportKind.H3_UDP, 8443),
        TransportCandidate(TransportKind.H2_TCP, 443),
        TransportCandidate(TransportKind.WS_TCP, 443, ORACLE_CUSTOM_HOST, "ws:n2"),
        TransportCandidate(TransportKind.WS_TCP, 2053),
        TransportCandidate(TransportKind.H3_UDP, 2083),
        TransportCandidate(TransportKind.WS_TCP, 2096),
    )

    private val stopping = AtomicBoolean(false)
    private val wsWriteLock = Any()
    @Volatile private var wsSocket: Socket? = null
    @Volatile private var wsOut: OutputStream? = null
    @Volatile private var activeH3: H3TunnelClient? = null
    @Volatile private var tunFd: ParcelFileDescriptor? = null
    @Volatile private var currentTunMtu: Int = 1500
    @Volatile private var currentTunIp: String = "10.99.0.2"
    @Volatile private var useTolerantTls: Boolean = false
    @Volatile private var preferredTransportId: String = ""
    @Volatile private var activeNetwork: Network? = null
    @Volatile private var networkChanged = AtomicBoolean(false)
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    private var tunReader: Thread? = null
    private var sessionThread: Thread? = null

    private fun isH3Eligible(host: String, port: Int, tls: Boolean): Boolean {
        val h = host.trim().lowercase()
        return tls && port == 443 && (
            h == "inutix.com" ||
                h.endsWith(".inutix.com") ||
                h == ORACLE_WORKERS_HOST
            )
    }

    /**
     * Firma anónima de la red subyacente (tipo de transporte + DNS + dominios)
     * sin pedir permiso de ubicación: permite recordar qué técnica venció el
     * bloqueo en cada Wi-Fi/red y reconectar al instante (<250 ms).
     */
    private fun currentNetworkSignature(): String {
        return try {
            val cm = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return "default"
            val net = activeNetwork ?: cm.activeNetwork ?: return "default"
            val caps = cm.getNetworkCapabilities(net)
            val transport = when {
                caps == null -> "unk"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cell"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "eth"
                else -> "other"
            }
            val lp = cm.getLinkProperties(net)
            val dns = lp?.dnsServers?.mapNotNull { it.hostAddress }?.sorted()?.take(3)?.joinToString(",") ?: ""
            val domains = lp?.domains?.trim()?.lowercase() ?: ""
            "$transport|$dns|$domains"
        } catch (_: Throwable) {
            "default"
        }
    }

    private fun loadCachedTransport(sig: String): String {
        return try {
            val prefs = getSharedPreferences(TRANSPORT_CACHE_PREFS, MODE_PRIVATE)
            prefs.getString("net_$sig", "") ?: ""
        } catch (_: Throwable) {
            ""
        }
    }

    private fun saveCachedTransport(sig: String, transportId: String) {
        if (sig.isEmpty() || transportId.isEmpty()) return
        try {
            val prefs = getSharedPreferences(TRANSPORT_CACHE_PREFS, MODE_PRIVATE)
            prefs.edit().putString("net_$sig", transportId).apply()
        } catch (_: Throwable) {}
    }

    private fun orderedCandidatesForNetwork(sig: String): List<TransportCandidate> {
        val preferred = preferredTransportId.ifEmpty { loadCachedTransport(sig) }
        if (preferred.isEmpty()) return multiTransportCascade
        val match = multiTransportCascade.firstOrNull { it.id == preferred } ?: return multiTransportCascade
        return listOf(match) + multiTransportCascade.filter { it != match }
    }

    private fun computeExcludedIps(
        host: String,
        port: Int,
        tls: Boolean,
        proxyHostPort: String,
        proxyIps: List<String>,
        endpointIps: List<String>,
    ): List<String> {
        val h3 = isH3Eligible(host, port, tls)
        return when {
            proxyHostPort.isNotEmpty() && h3 -> (proxyIps + H3TunnelClient.DEDICATED_EDGE_IPS).distinct()
            proxyHostPort.isNotEmpty() -> proxyIps
            // En producción `*.inutix.com`: excluimos SOLO las IPs dedicadas de
            // borde Cloudflare para Cronet HTTP/3 (`162.159.135.42`, `104.18.2.2`),
            // que NO son los registros A de `api.inutix.com`. Así el WS TCP sale
            // vía `protect(plain)`, Cronet H3 sale vía `excludeRoute`, y todo el
            // tráfico de la app hacia `api.inutix.com` entra 100% por el túnel.
            h3 -> H3TunnelClient.DEDICATED_EDGE_IPS
            else -> endpointIps
        }
    }

    private fun establishTun(
        mtu: Int,
        localIp: String,
        peerIp: String,
        excludedIps: List<String>,
        fallbackHost: String,
    ): ParcelFileDescriptor? {
        val builder = Builder()
            .setSession("Inutix Tunnel VPN")
            .setMtu(mtu)
            .setBlocking(true)
        // Per-app: SOLO esta app (el resto del dispositivo sale por la red
        // normal). Es la misma semántica que el modo "por app" de Psiphon.
        try {
            builder.addAllowedApplication(packageName)
        } catch (t: Throwable) {
            lastError = "addAllowedApplication: ${t.message}"
            Log.w(TAG, "addAllowedApplication falló", t)
            return null
        }
        // El relay asigna peerIp al nodo y localIp a la app; la ruta default hace
        // que TODO el tráfico IPv4 de la app (incluido DNS) baje por el túnel.
        // DNS públicos dentro del tun: sin `addDnsServer`, Android sigue enviando
        // DNS a la IP interna del router/empresa (10.x/192.168.x), que viaja por
        // el túnel al nodo residencial donde esa IP privada no existe y falla.
        builder.addAddress(localIp, 32)
        builder.addRoute(peerIp, 32)
        builder.addRoute("0.0.0.0", 0)
        builder.addDnsServer("1.1.1.1")
        builder.addDnsServer("8.8.8.8")

        // Cinturón y tirantes junto con `protect(plainSocket)`: en API 33+
        // excluimos también las IPs del proxy o del relay para que no entren al tun.
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val ipList = if (excludedIps.isNotEmpty()) excludedIps
                else if (fallbackHost.isNotEmpty() && fallbackHost.all { it.isDigit() || it == '.' }) listOf(fallbackHost)
                else emptyList()
                val excluded = mutableListOf<String>()
                for (ipStr in ipList) {
                    val addr = try { InetAddress.getByName(ipStr) } catch (_: Throwable) { null }
                    if (addr != null && addr.address.size == 4 &&
                        !addr.isLoopbackAddress && !addr.isAnyLocalAddress
                    ) {
                        builder.excludeRoute(IpPrefix(addr, 32))
                        excluded += addr.hostAddress ?: ipStr
                    }
                }
                Log.i(TAG, "tun MTU=$mtu DNS=1.1.1.1/8.8.8.8 excluidas=$excluded")
            } else {
                Log.i(TAG, "tun MTU=$mtu DNS=1.1.1.1/8.8.8.8 (API < 33: salida via protect(plainSocket))")
            }
        } catch (t: Throwable) {
            Log.w(TAG, "excludeRoute falló", t)
        }

        return try {
            val fd = builder.establish()
            if (fd == null) {
                lastError = "consentimiento de VPN pendiente"
            } else {
                currentTunMtu = mtu
                currentTunIp = localIp
            }
            fd
        } catch (t: Throwable) {
            lastError = "establish: ${t.message}"
            Log.w(TAG, "establish() falló", t)
            null
        }
    }

    private fun registerUnderlyingNetworkCallback() {
        unregisterUnderlyingNetworkCallback()
        try {
            val cm = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            val req = NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                .build()
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    val prev = activeNetwork
                    activeNetwork = network
                    if (prev != null && prev != network) {
                        Log.i(TAG, "cambio de red subyacente ($prev -> $network): reconectando túnel")
                        useTolerantTls = false
                        tlsTolerantUsed = false
                        preferredTransportId = ""
                        transportMode = ""
                        networkChanged.set(true)
                        closeQuietly(sendClose = true)
                    }
                }

                override fun onLost(network: Network) {
                    if (activeNetwork == network) {
                        Log.i(TAG, "red subyacente perdida ($network): cerrando socket para reconectar")
                        activeNetwork = null
                        useTolerantTls = false
                        tlsTolerantUsed = false
                        preferredTransportId = ""
                        transportMode = ""
                        networkChanged.set(true)
                        closeQuietly(sendClose = false)
                    }
                }
            }
            cm.registerNetworkCallback(req, cb)
            netCallback = cb
        } catch (t: Throwable) {
            Log.w(TAG, "registerNetworkCallback falló", t)
        }
    }

    private fun unregisterUnderlyingNetworkCallback() {
        val cb = netCallback ?: return
        netCallback = null
        activeNetwork = null
        try {
            val cm = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager
            cm?.unregisterNetworkCallback(cb)
        } catch (_: Throwable) {}
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Parada FORZADA del toggle: `stopService` solo NO destruye el servicio
        // mientras `system` sostiene el binding del VPN (medido 2026-11-30: tras
        // apagar el toggle el `ServiceRecord` seguía vivo y el icono de VPN se
        // quedaba en la barra). Cerrar el fd del tun AQUI es lo que tumba la red
        // VPN y el icono al instante, sin esperar al `onDestroy`.
        if (intent?.action == ACTION_STOP_TUNNEL) {
            stopTunnel()
            running = false
            connected = false
            tlsTolerantUsed = false
            transportMode = ""
            lastError = ""
            stopSelf()
            return START_NOT_STICKY
        }
        intent?.extras?.let { lastParams = it }
        val p = lastParams ?: return START_NOT_STICKY
        lastError = ""
        tlsTolerantUsed = false
        useTolerantTls = false
        preferredTransportId = ""
        transportMode = ""
        networkChanged.set(false)
        upPackets.set(0); downPackets.set(0); upBytes.set(0); downBytes.set(0)
        stopping.set(false)

        val host = p.getString("host") ?: return START_NOT_STICKY
        val port = p.getInt("port")
        val tls = p.getBoolean("tls")
        val token = p.getString("token") ?: ""
        val mtu = p.getInt("mtu").coerceIn(576, 1500)
        val localIp = p.getString("localIp") ?: "10.99.0.2"
        val peerIp = p.getString("peerIp") ?: "10.99.0.1"
        val endpointIps: List<String> = p.getStringArrayList("endpointIps") ?: emptyList()
        val tlsTolerant = p.getBoolean("tlsTolerant", true)
        val proxyHostPort = p.getString("proxyHostPort")?.trim() ?: ""
        val proxyIps: List<String> = p.getStringArrayList("proxyIps") ?: emptyList()

        // Reconstrucción limpia: cerrar el túnel anterior antes de rehacerlo.
        if (running) {
            stopping.set(true)
            stopTunReader()
            closeQuietly(sendClose = true)
            try { tunFd?.close() } catch (_: Throwable) {}
            tunFd = null
            try { sessionThread?.interrupt() } catch (_: Throwable) {}
            stopping.set(false)
        }

        val excludedIps = computeExcludedIps(host, port, tls, proxyHostPort, proxyIps, endpointIps)
        val fd = establishTun(mtu, localIp, peerIp, excludedIps, if (proxyHostPort.isEmpty()) host else "")
        if (fd == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        tunFd = fd
        running = true
        registerUnderlyingNetworkCallback()

        sessionThread = Thread {
            runSession(
                host = host,
                port = port,
                tls = tls,
                initialToken = token,
                initialMtu = mtu,
                localIp = localIp,
                peerIp = peerIp,
                initialEndpointIps = endpointIps,
                initialTlsTolerant = tlsTolerant,
                initialProxyHostPort = proxyHostPort,
                initialProxyIps = proxyIps,
            )
        }.apply { name = "InutilTunnelVpn"; isDaemon = true; start() }

        return START_STICKY
    }

    /**
     * Sesión completa: intenta WS TCP (TLS estricto -> tolerante) y, si una red
     * corporativa bloquea TCP 443 (`*.inutix.com`), cambia al instante a HTTP/3
     * (QUIC sobre UDP 443 con Cronet embebido) sin interceptación de proxy.
     */
    private fun runSession(
        host: String,
        port: Int,
        tls: Boolean,
        initialToken: String,
        initialMtu: Int,
        localIp: String,
        peerIp: String,
        initialEndpointIps: List<String>,
        initialTlsTolerant: Boolean,
        initialProxyHostPort: String,
        initialProxyIps: List<String>,
    ) {
        var attempt = 0
        var currentToken = initialToken
        var currentEndpointIps = initialEndpointIps
        var currentTlsTolerant = initialTlsTolerant
        var currentProxyHostPort = initialProxyHostPort
        var currentProxyIps = initialProxyIps
        val h3Eligible = isH3Eligible(host, port, tls)

        while (!stopping.get() && running) {
            attempt++
            // Si hubo cambio de red (Wi-Fi <-> datos móviles), pedimos a Dart
            // proxy/tolerancia/token actualizados para no quedarnos con el proxy
            // de la empresa al salir a datos móviles.
            if (networkChanged.getAndSet(false)) {
                val refreshed = InutixTunnelVpnPlugin.instance?.refreshNetworkConfigSync()
                if (refreshed != null) {
                    (refreshed["proxyHostPort"] as? String)?.let { currentProxyHostPort = it.trim() }
                    (refreshed["tlsTolerant"] as? Boolean)?.let { currentTlsTolerant = it }
                    (refreshed["token"] as? String)?.takeIf { it.isNotEmpty() }?.let { currentToken = it }
                    @Suppress("UNCHECKED_CAST")
                    (refreshed["proxyIps"] as? List<String>)?.let { currentProxyIps = it }
                    @Suppress("UNCHECKED_CAST")
                    (refreshed["endpointIps"] as? List<String>)?.takeIf { it.isNotEmpty() }?.let { currentEndpointIps = it }
                    Log.i(TAG, "config de red refrescada tras cambio: proxy='${currentProxyHostPort}' tlsTolerant=$currentTlsTolerant")
                }
            }

            try {
                if (h3Eligible) {
                    val netSig = currentNetworkSignature()
                    val candidates = orderedCandidatesForNetwork(netSig)
                    var lastErr: Throwable? = null
                    var succeeded = false

                    for (cand in candidates) {
                        if (stopping.get() || !running || networkChanged.get()) break
                        val targetHost = cand.hostOverride.ifEmpty { host }
                        val candEndpointIps = if (cand.hostOverride.isNotEmpty()) emptyList() else currentEndpointIps
                        try {
                            val ok = when (cand.kind) {
                                TransportKind.WS_TCP -> runWsAttempt(
                                    host = targetHost, port = cand.port, basePort = port, tls = tls,
                                    token = currentToken, initialMtu = initialMtu,
                                    localIp = localIp, peerIp = peerIp,
                                    endpointIps = candEndpointIps, tlsTolerant = currentTlsTolerant,
                                    proxyHostPort = currentProxyHostPort, proxyIps = currentProxyIps,
                                    attempt = attempt, transportId = cand.id,
                                    onConnected = {
                                        preferredTransportId = cand.id
                                        saveCachedTransport(netSig, cand.id)
                                    },
                                )
                                TransportKind.H3_UDP -> runCronetAttempt(
                                    host = targetHost, port = cand.port, basePort = port,
                                    mode = H3TunnelClient.Mode.H3_UDP,
                                    token = currentToken, initialMtu = initialMtu,
                                    localIp = localIp, peerIp = peerIp,
                                    proxyHostPort = currentProxyHostPort, proxyIps = currentProxyIps,
                                    endpointIps = candEndpointIps, attempt = attempt,
                                    transportId = cand.id,
                                    onConnected = {
                                        preferredTransportId = cand.id
                                        saveCachedTransport(netSig, cand.id)
                                    },
                                )
                                TransportKind.H2_TCP -> runCronetAttempt(
                                    host = targetHost, port = cand.port, basePort = port,
                                    mode = H3TunnelClient.Mode.H2_TCP,
                                    token = currentToken, initialMtu = initialMtu,
                                    localIp = localIp, peerIp = peerIp,
                                    proxyHostPort = currentProxyHostPort, proxyIps = currentProxyIps,
                                    endpointIps = candEndpointIps, attempt = attempt,
                                    transportId = cand.id,
                                    onConnected = {
                                        preferredTransportId = cand.id
                                        saveCachedTransport(netSig, cand.id)
                                    },
                                )
                            }
                            if (ok) {
                                succeeded = true
                                attempt = 0
                                break
                            }
                        } catch (candErr: Throwable) {
                            val code = codedErrorOf(candErr)
                            // Solo 401 (token expirado) detiene la cascada; `vpn_en_curso`,
                            // `502`/`503` o bloqueos siguen hacia el nodo secundario Oracle.
                            if (code == "http_401" || stopping.get()) {
                                throw candErr
                            }
                            if (preferredTransportId == cand.id) {
                                preferredTransportId = ""
                            }
                            lastErr = candErr
                            Log.i(
                                TAG,
                                "transporte ${cand.id} ($targetHost:${cand.port}) falló " +
                                    "(${code ?: candErr.javaClass.simpleName}); probando siguiente técnica",
                            )
                        }
                    }
                    if (!succeeded && lastErr != null && !stopping.get() && !networkChanged.get()) {
                        throw lastErr
                    }
                } else {
                    val wsOk = runWsAttempt(
                        host = host, port = port, basePort = port, tls = tls,
                        token = currentToken, initialMtu = initialMtu,
                        localIp = localIp, peerIp = peerIp,
                        endpointIps = currentEndpointIps, tlsTolerant = currentTlsTolerant,
                        proxyHostPort = currentProxyHostPort, proxyIps = currentProxyIps,
                        attempt = attempt, transportId = "ws",
                        onConnected = {},
                    )
                    if (wsOk) attempt = 0
                }

                if (stopping.get()) break
                if (!networkChanged.get()) sleepRetry(1)
            } catch (t: Throwable) {
                connected = false
                transportMode = ""
                stopTunReader()
                closeQuietly(sendClose = false)
                val code = codedErrorOf(t)
                if (code == "http_401") {
                    Log.i(TAG, "túnel devolvió 401: solicitando token fresco a Dart")
                    val fresh = InutixTunnelVpnPlugin.instance?.requestFreshTokenSync()
                    if (!fresh.isNullOrEmpty() && fresh != currentToken) {
                        currentToken = fresh
                        lastError = ""
                        if (!stopping.get()) continue
                    }
                }
                lastError = code ?: t.javaClass.simpleName
                Log.w(TAG, "intento $attempt fallido [$lastError]: ${t.message}", t)
                if (stopping.get()) break
                sleepRetry(attempt)
            }
        }
        running = false
        connected = false
        transportMode = ""
        stopTunReader()
        unregisterUnderlyingNetworkCallback()
        stopSelf()
    }

    private fun codedErrorOf(t: Throwable): String? = when (t) {
        is TunnelCodedException -> t.code
        is H3TunnelClient.CodedFailure -> t.code
        else -> null
    }

    private fun rebuildTunIfNeeded(
        ackMtu: Int,
        assignedIp: String,
        host: String,
        port: Int,
        tls: Boolean,
        defaultLocalIp: String,
        peerIp: String,
        proxyHostPort: String,
        proxyIps: List<String>,
        endpointIps: List<String>,
    ) {
        val targetMtu = if (ackMtu in 576 until currentTunMtu) ackMtu else currentTunMtu
        val targetIp = if (assignedIp.isNotEmpty()) assignedIp else defaultLocalIp
        if (targetMtu == currentTunMtu && targetIp == currentTunIp) return
        Log.i(TAG, "reconstruyendo tun (mtu $currentTunMtu->$targetMtu, ip $currentTunIp->$targetIp)")
        val excludedIps = computeExcludedIps(host, port, tls, proxyHostPort, proxyIps, endpointIps)
        val newFd = establishTun(targetMtu, targetIp, peerIp, excludedIps, if (proxyHostPort.isEmpty()) host else "")
        if (newFd != null) {
            val oldFd = tunFd
            tunFd = newFd
            try { oldFd?.close() } catch (_: Throwable) {}
        }
    }

    private fun runWsAttempt(
        host: String,
        port: Int,
        basePort: Int,
        tls: Boolean,
        token: String,
        initialMtu: Int,
        localIp: String,
        peerIp: String,
        endpointIps: List<String>,
        tlsTolerant: Boolean,
        proxyHostPort: String,
        proxyIps: List<String>,
        attempt: Int,
        transportId: String,
        onConnected: () -> Unit,
    ): Boolean {
        val connectIp = pickIpForAttempt(endpointIps, attempt)
        val proxyIp = pickIpForAttempt(proxyIps, attempt)
        val socket = openSocketWithCorporateFallback(
            host = host,
            port = port,
            tls = tls,
            connectIp = connectIp,
            proxyHostPort = proxyHostPort,
            proxyIp = proxyIp,
            tlsTolerant = tlsTolerant,
        )
        wsSocket = socket
        wsOut = socket.getOutputStream()
        wsHandshake(socket, host, port, token)

        // OPEN `[0x05][mtu:u16][flags=0x01]` (multi-IP) -> ACK `[0x00][mtu:u16][ip:4B?]`.
        sendFrame(byteArrayOf(SUB_VPN_OPEN.toByte(), (initialMtu shr 8).toByte(), initialMtu.toByte(), 0x01.toByte()))
        val ack = readFrame(socket.getInputStream())
        if (ack == null || ack.second.isEmpty()) {
            closeQuietly(sendClose = false)
            throw TunnelCodedException("sin_ACK", "Relay cerró sin responder ACK")
        }
        if (ack.second[0] != 0x00.toByte()) {
            closeQuietly(sendClose = false)
            val code = if (String(ack.second, Charsets.UTF_8).contains("vpn_en_curso"))
                "vpn_en_curso" else "ack_inválido"
            throw TunnelCodedException(code, "ACK rechazado: $code")
        }

        val ackMtu = if (ack.second.size >= 3) {
            ((ack.second[1].toInt() and 0xFF) shl 8) or (ack.second[2].toInt() and 0xFF)
        } else currentTunMtu
        val assignedIp = if (ack.second.size >= 7) {
            "${ack.second[3].toInt() and 0xFF}.${ack.second[4].toInt() and 0xFF}." +
                "${ack.second[5].toInt() and 0xFF}.${ack.second[6].toInt() and 0xFF}"
        } else ""
        rebuildTunIfNeeded(ackMtu, assignedIp, host, basePort, tls, localIp, peerIp, proxyHostPort, proxyIps, endpointIps)

        socket.soTimeout = SOCKET_READ_TIMEOUT_MS
        transportMode = transportId
        connected = true
        lastError = ""
        onConnected()
        Log.i(TAG, "túnel VPN conectado vía $transportId (puerto $port, ip=$currentTunIp)")
        startTunReader()
        drainSocket(socket.getInputStream())
        connected = false
        transportMode = ""
        stopTunReader()
        closeQuietly(sendClose = true)
        return true
    }

    private fun runCronetAttempt(
        host: String,
        port: Int,
        basePort: Int,
        mode: H3TunnelClient.Mode,
        token: String,
        initialMtu: Int,
        localIp: String,
        peerIp: String,
        proxyHostPort: String,
        proxyIps: List<String>,
        endpointIps: List<String>,
        attempt: Int,
        transportId: String,
        onConnected: () -> Unit,
    ): Boolean {
        val edgeIp = H3TunnelClient.DEDICATED_EDGE_IPS[
            (attempt - 1).coerceAtLeast(0) % H3TunnelClient.DEDICATED_EDGE_IPS.size
        ]
        var tunOutRef: java.io.FileOutputStream? = null
        val tunOutLock = Any()

        val client = H3TunnelClient(
            context = applicationContext,
            host = host,
            port = port,
            edgeIp = edgeIp,
            token = token,
            requestedMtu = initialMtu,
            underlyingNetwork = activeNetwork,
            mode = mode,
            onDownPacket = { pkt ->
                synchronized(tunOutLock) {
                    val out = tunOutRef ?: return@synchronized
                    out.write(pkt)
                    out.flush()
                }
                downPackets.incrementAndGet()
                downBytes.addAndGet(pkt.size.toLong())
            },
            onUpStats = { pkts, bytes ->
                upPackets.addAndGet(pkts.toLong())
                upBytes.addAndGet(bytes)
            },
        )
        activeH3 = client
        try {
            client.connectAndWaitReady()
            rebuildTunIfNeeded(
                client.negotiatedMtu, client.assignedClientIp, host, basePort, true, localIp, peerIp,
                proxyHostPort, proxyIps, endpointIps,
            )
            val fd = tunFd ?: throw TunnelCodedException("sin_tun", "tunFd no disponible")
            synchronized(tunOutLock) {
                tunOutRef = java.io.FileOutputStream(fd.fileDescriptor)
            }
            transportMode = transportId
            connected = true
            lastError = ""
            onConnected()
            Log.i(TAG, "túnel VPN conectado por $transportId (${client.negotiatedProtocol}) edge=$edgeIp:$port ip=$currentTunIp mtu=${client.negotiatedMtu}")
            startTunReaderH3(client)
            client.awaitClosed()
            return true
        } finally {
            connected = false
            transportMode = ""
            stopTunReader()
            client.close()
            if (activeH3 === client) activeH3 = null
            synchronized(tunOutLock) {
                try { tunOutRef?.close() } catch (_: Throwable) {}
                tunOutRef = null
            }
        }
    }

    private fun pickIpForAttempt(ips: List<String>, attempt: Int): String {
        if (ips.isEmpty()) return ""
        // Rotar IPs resueltas y, tras probar todas, permitir 1 intento por DNS directo
        // (útil cuando el teléfono pasa a datos móviles IPv6/NAT64 donde las IPv4 viejas fallan).
        val idx = (attempt - 1) % (ips.size + 1)
        return if (idx < ips.size) ips[idx] else ""
    }

    private fun sleepRetry(attempt: Int) {
        val ms = minOf(1000L * attempt.coerceAtLeast(1), 6000L)
        try { Thread.sleep(ms) } catch (_: Throwable) {}
    }

    private fun parseProxy(raw: String): ParsedProxy? {
        val clean = raw.trim().removePrefix("http://").removePrefix("https://").trimEnd('/')
        if (clean.isEmpty()) return null
        var authHeader: String? = null
        var hostPort = clean
        val at = clean.lastIndexOf('@')
        if (at > 0 && at < clean.length - 1) {
            val userInfo = clean.substring(0, at)
            hostPort = clean.substring(at + 1)
            val b64 = Base64.encodeToString(userInfo.toByteArray(Charsets.UTF_8), Base64.NO_WRAP)
            authHeader = "Basic $b64"
        }
        val colon = hostPort.lastIndexOf(':')
        if (colon <= 0 || colon >= hostPort.length - 1) return null
        val pHost = hostPort.substring(0, colon).trim()
        val pPort = hostPort.substring(colon + 1).trim().toIntOrNull() ?: return null
        if (pHost.isEmpty() || pPort !in 1..65535) return null
        return ParsedProxy(pHost, pPort, authHeader)
    }

    private fun openSocketWithCorporateFallback(
        host: String,
        port: Int,
        tls: Boolean,
        connectIp: String,
        proxyHostPort: String,
        proxyIp: String,
        tlsTolerant: Boolean,
    ): Socket {
        if (!tls || useTolerantTls) {
            return openConnectedSocket(host, port, tls, connectIp, proxyHostPort, proxyIp, tolerant = useTolerantTls)
        }
        return try {
            openConnectedSocket(host, port, tls = true, connectIp = connectIp,
                proxyHostPort = proxyHostPort, proxyIp = proxyIp, tolerant = false)
        } catch (sslErr: SSLException) {
            if (!tlsTolerant) throw sslErr
            Log.i(
                TAG,
                "TLS estricto falló (${sslErr.javaClass.simpleName}: ${sslErr.message}); " +
                    "reintento inmediato en modo corporativo tolerante",
            )
            val s = openConnectedSocket(host, port, tls = true, connectIp = connectIp,
                proxyHostPort = proxyHostPort, proxyIp = proxyIp, tolerant = true)
            useTolerantTls = true
            tlsTolerantUsed = true
            s
        }
    }

    private fun createTolerantSslContext(): SSLContext {
        val trustAll = arrayOf<javax.net.ssl.TrustManager>(object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<X509Certificate>?, authType: String?) {}
            override fun checkServerTrusted(chain: Array<X509Certificate>?, authType: String?) {}
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        })
        return SSLContext.getInstance("TLS").apply {
            init(null, trustAll, SecureRandom())
        }
    }

    private fun openConnectedSocket(
        host: String,
        port: Int,
        tls: Boolean,
        connectIp: String,
        proxyHostPort: String,
        proxyIp: String,
        tolerant: Boolean,
    ): Socket {
        // CRÍTICO: usar `SocketChannel.open()` (crea el fd nativo del kernel al
        // instante; un `Socket()` plano sin bind aún no tiene fd asignado y
        // `protect(Socket)` devuelve `false` en Android 15), llamar `protect(plain)`
        // y conectar ANTES de envolver en `SSLSocket`. Así funciona desde API 24
        // hasta API 36 sin depender solo de `excludeRoute`.
        val channel = SocketChannel.open()
        val plain = channel.socket()
        try {
            val protectedOk = protect(plain)
            if (!protectedOk) {
                Log.w(TAG, "protect(plain) devolvió false; confiando en excludeRoute")
            } else {
                Log.i(TAG, "protect(plain) OK")
            }
            plain.tcpNoDelay = true
            plain.soTimeout = SOCKET_HANDSHAKE_TIMEOUT_MS

            val proxy = parseProxy(proxyHostPort)
            if (proxy != null) {
                val proxyTarget = if (proxyIp.isNotEmpty()) InetAddress.getByName(proxyIp) else null
                val proxyDest = if (proxyTarget != null) InetSocketAddress(proxyTarget, proxy.port)
                else InetSocketAddress(proxy.host, proxy.port)
                Log.i(TAG, "conectando túnel vía proxy ${proxy.host}:${proxy.port} (ip=${proxyIp.ifEmpty { "dns" }})")
                plain.connect(proxyDest, SOCKET_HANDSHAKE_TIMEOUT_MS)
                httpConnectProxy(plain, host, port, proxy.authHeader)
            } else {
                val target = if (connectIp.isNotEmpty()) InetAddress.getByName(connectIp) else null
                val dest = if (target != null) InetSocketAddress(target, port)
                else InetSocketAddress(host, port)
                plain.connect(dest, SOCKET_HANDSHAKE_TIMEOUT_MS)
            }

            if (!tls) return plain

            val ctx = if (tolerant) createTolerantSslContext()
            else SSLContext.getInstance("TLS").apply { init(null, null, null) }
            val ssl = ctx.socketFactory.createSocket(plain, host, port, true) as SSLSocket
            val sp = ssl.sslParameters
            sp.serverNames = mutableListOf(SNIHostName(host))
            sp.endpointIdentificationAlgorithm = if (tolerant) null else "HTTPS"
            ssl.sslParameters = sp
            ssl.soTimeout = SOCKET_HANDSHAKE_TIMEOUT_MS
            ssl.startHandshake()
            ssl.tcpNoDelay = true
            return ssl
        } catch (t: Throwable) {
            try { plain.close() } catch (_: Throwable) {}
            throw t
        }
    }

    private fun httpConnectProxy(socket: Socket, targetHost: String, targetPort: Int, authHeader: String?) {
        val req = StringBuilder("CONNECT $targetHost:$targetPort HTTP/1.1\r\n")
        req.append("Host: $targetHost:$targetPort\r\n")
        req.append("Proxy-Connection: Keep-Alive\r\n")
        if (!authHeader.isNullOrEmpty()) {
            req.append("Proxy-Authorization: ").append(authHeader).append("\r\n")
        }
        req.append("\r\n")
        val out = socket.getOutputStream()
        out.write(req.toString().toByteArray(Charsets.US_ASCII))
        out.flush()

        val input = socket.getInputStream()
        val statusLine = readLine(input)
            ?: throw TunnelCodedException("proxy_sin_respuesta", "El proxy cerró la conexión sin responder")
        val code = statusLine.split(" ").getOrNull(1)?.toIntOrNull()
        // Consumir cabeceras restantes de la respuesta del proxy antes de iniciar TLS.
        while (true) {
            val l = readLine(input) ?: break
            if (l.isEmpty()) break
        }
        when (code) {
            200 -> return
            407 -> throw TunnelCodedException("proxy_requiere_auth", "Proxy exige autenticación (HTTP 407)")
            403 -> throw TunnelCodedException("proxy_bloqueo_destino", "Proxy bloqueó $targetHost:$targetPort (HTTP 403)")
            else -> throw TunnelCodedException("proxy_http_${code ?: 0}", "Proxy rechazó CONNECT: $statusLine")
        }
    }

    private fun wsHandshake(socket: Socket, host: String, port: Int, token: String) {
        val key = Base64.encodeToString(ByteArray(16).also { Random.nextBytes(it) }, Base64.NO_WRAP)
        val req = StringBuilder("GET /v1/tun HTTP/1.1\r\n")
        req.append("Host: ").append(if (port == 443) host else "$host:$port").append("\r\n")
        if (token.isNotEmpty()) req.append("Authorization: Bearer ").append(token).append("\r\n")
        req.append("Upgrade: websocket\r\n")
        req.append("Connection: Upgrade\r\n")
        req.append("Sec-WebSocket-Key: ").append(key).append("\r\n")
        req.append("Sec-WebSocket-Version: 13\r\n")
        req.append("\r\n")
        val out = socket.getOutputStream()
        out.write(req.toString().toByteArray(Charsets.US_ASCII))
        out.flush()

        // Leer solo los headers de la respuesta (el cuerpo ya sería frame binario).
        val input = socket.getInputStream()
        val line = readLine(input)
        val statusCode = line?.split(" ")?.getOrNull(1)?.toIntOrNull()
        if (statusCode == 401) {
            throw TunnelCodedException("http_401", "handshake WS rechazado: $line")
        }
        if (statusCode == 403) {
            throw TunnelCodedException("http_403", "handshake WS rechazado: $line")
        }
        if (statusCode == 503 || statusCode == 502) {
            throw TunnelCodedException("http_$statusCode", "servidor temporalmente no disponible: $line")
        }
        if (line == null || statusCode != 101) {
            throw IOException("handshake WS rechazado: $line")
        }
        var acceptSeen = false
        val expected = Base64.encodeToString(
            MessageDigest.getInstance("SHA-1").digest((key + WS_GUID).toByteArray(Charsets.US_ASCII)),
            Base64.NO_WRAP,
        )
        while (true) {
            val l = readLine(input) ?: break
            if (l.isEmpty()) break
            val lower = l.lowercase()
            if (lower.startsWith("sec-websocket-accept:")) {
                // El prefijo "sec-websocket-accept:" mide 21 caracteres; con 19 se
                // recorta dentro de la palabra y el valor nunca coincide (bug que
                // tumbaba el intento 1 contra el relay real, medido 2026-11-30).
                acceptSeen = lower.substring(21).trim() == expected.lowercase()
            }
        }
        if (!acceptSeen) throw IOException("Sec-WebSocket-Accept no coincide")
    }

    private fun readLine(input: InputStream): String? {
        val sb = StringBuilder()
        var c = input.read()
        if (c < 0) return null
        while (c != '\r'.code) {
            sb.append(c.toChar())
            c = input.read()
            if (c < 0) return if (sb.isEmpty()) null else sb.toString()
        }
        val next = input.read() // \n
        if (next == '\n'.code) { /* ok */ } else if (next >= 0) sb.append(next.toChar())
        return sb.toString()
    }

    /**
     * Extrae un frame WebSocket COMPLETO del socket. Devuelve `(opcode, payload)`
     * con el payload desenmascarado, o `null` solo si el socket se cerró. La
     * comprobación de longitud completa es crítica: un frame partido entre
     * segmentos TCP no debe recortarse (fue la causa de los stalls en la primera
     * batería de pruebas).
     */
    private fun readFrame(input: InputStream): Pair<Int, ByteArray>? {
        val b0 = input.read(); if (b0 < 0) return null
        val b1 = input.read(); if (b1 < 0) return null
        val opcode = b0 and 0x0F
        var len = b1 and 0x7F
        if (len == 126) {
            val hi = input.read(); val lo = input.read()
            if (hi < 0 || lo < 0) return null
            len = (hi shl 8) or lo
        } else if (len == 127) {
            var l = 0L
            for (i in 0 until 8) { val b = input.read(); if (b < 0) return null; l = (l shl 8) or b.toLong() }
            len = l.toInt()
        }
        val masked = (b1 and 0x80) != 0
        val mask = ByteArray(4)
        if (masked) {
            for (i in 0 until 4) { val b = input.read(); if (b < 0) return null; mask[i] = b.toByte() }
        }
        val payload = ByteArray(len)
        var got = 0
        while (got < len) {
            val n = input.read(payload, got, len - got)
            if (n < 0) return null
            got += n
        }
        if (!masked) return Pair(opcode, payload)
        return Pair(opcode, ByteArray(len) { i -> (payload[i].toInt() xor mask[i % 4].toInt()).toByte() })
    }

    /** Frame cliente->servidor enmascarado (RFC 6455), payload binario. */
    private fun frameOut(payload: ByteArray, opcode: Int = 0x02): ByteArray {
        val b0 = 0x80 or (opcode and 0x0F)
        val n = payload.size
        val header = ArrayList<Byte>()
        header.add(b0.toByte())
        if (n < 126) {
            header.add((n or 0x80).toByte())
        } else if (n < 65536) {
            header.add((126 or 0x80).toByte())
            header.add((n shr 8).toByte()); header.add(n.toByte())
        } else {
            header.add((127 or 0x80).toByte())
            for (i in 0 until 8) header.add(((n.toLong() shr (56 - 8 * i)) and 0xFF).toByte())
        }
        val mask = ByteArray(4).also { Random.nextBytes(it) }
        val out = ByteArray(header.size + 4 + n)
        var k = 0
        for (h in header) out[k++] = h
        for (m in mask) out[k++] = m
        for (i in payload.indices) out[k++] = (payload[i].toInt() xor mask[i % 4].toInt()).toByte()
        return out
    }

    private fun sendFrame(payload: ByteArray, opcode: Int = 0x02) {
        synchronized(wsWriteLock) {
            val out = wsOut ?: return
            out.write(frameOut(payload, opcode))
            out.flush()
        }
    }

    /** Hilo del tun: cada lectura es 1 paquete IP -> frame `[0x06][IP]`. */
    private fun startTunReader() {
        stopTunReader()
        val fd = tunFd ?: return
        tunReader = Thread {
            val input = java.io.FileInputStream(fd.fileDescriptor)
            val buf = ByteArray(2048)
            try {
                while (!stopping.get()) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    sendFrame(byteArrayOf(SUB_VPN_PACKET.toByte()) + buf.copyOf(n))
                    upPackets.incrementAndGet()
                    upBytes.addAndGet(n.toLong())
                }
            } catch (t: Throwable) {
                if (!stopping.get()) Log.w(TAG, "lector del tun cayó", t)
            } finally {
                try { input.close() } catch (_: Throwable) {}
            }
        }.apply { name = "InutilTunReader"; isDaemon = true; start() }
    }

    /** Hilo del tun para HTTP/3: cada lectura es 1 paquete IP -> cola 0-RTT Cronet. */
    private fun startTunReaderH3(client: H3TunnelClient) {
        stopTunReader()
        val fd = tunFd ?: return
        tunReader = Thread {
            val input = java.io.FileInputStream(fd.fileDescriptor)
            val buf = ByteArray(2048)
            try {
                while (!stopping.get() && activeH3 === client) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    client.enqueueUplinkPacket(buf.copyOf(n))
                }
            } catch (t: Throwable) {
                if (!stopping.get()) Log.w(TAG, "lector del tun (H3) cayó", t)
            } finally {
                try { input.close() } catch (_: Throwable) {}
            }
        }.apply { name = "InutilTunReaderH3"; isDaemon = true; start() }
    }

    private fun stopTunReader() {
        tunReader?.interrupt()
        tunReader = null
    }

    /** Hilo del WS: pongs a los pings del relay, pings propios y paquetes hacia el tun. */
    private fun drainSocket(input: InputStream) {
        val fd = tunFd ?: return
        val tunOut = java.io.FileOutputStream(fd.fileDescriptor)
        val pingStop = AtomicBoolean(false)
        Thread {
            while (!pingStop.get() && !stopping.get()) {
                try {
                    Thread.sleep(25_000)
                    if (stopping.get() || pingStop.get()) break
                    sendFrame("inutix".toByteArray(), 0x09)
                } catch (_: Throwable) { break }
            }
        }.apply { name = "InutilTunnelPing"; isDaemon = true; start() }

        try {
            while (!stopping.get()) {
                val frame = readFrame(input) ?: break
                val opcode = frame.first
                val payload = frame.second
                when (opcode) {
                    // El relay manda ping (0x09) cada 15-25 s y cierra la sesión si no
                    // hay actividad: hay que responder con pong (0x0A).
                    0x09 -> sendFrame(payload, 0x0A)
                    0x0A -> { /* pong del relay a nuestro ping */ }
                    0x08 -> {
                        // El servidor cerró esta sesión WS (reinicio/idle/preempt):
                        // responder Close y salir de drainSocket para reconectar,
                        // SIN marcar `stopping` (eso solo lo hace el toggle/onRevoke).
                        try { sendFrame(ByteArray(0), 0x08) } catch (_: Throwable) {}
                        break
                    }
                    0x01, 0x02 -> {
                        if (payload.isNotEmpty() && payload[0] == SUB_VPN_PACKET.toByte()
                            && payload.size > 1
                        ) {
                            tunOut.write(payload.copyOfRange(1, payload.size))
                            tunOut.flush()
                            downPackets.incrementAndGet()
                            downBytes.addAndGet((payload.size - 1).toLong())
                        }
                    }
                    else -> { /* ignora lo desconocido */ }
                }
            }
        } catch (t: Throwable) {
            if (!stopping.get()) Log.w(TAG, "drenado del WS cayó: ${t.message}")
        } finally {
            pingStop.set(true)
            try { tunOut.close() } catch (_: Throwable) {}
        }
    }

    private fun closeQuietly(sendClose: Boolean = false) {
        val h3 = activeH3
        activeH3 = null
        if (h3 != null) {
            try { h3.close() } catch (_: Throwable) {}
        }
        val sock = wsSocket
        val out = wsOut
        wsSocket = null
        wsOut = null
        if (sock == null && out == null) return

        val doClose = Runnable {
            if (sendClose && out != null) {
                try {
                    synchronized(wsWriteLock) {
                        out.write(frameOut(ByteArray(0), 0x08))
                        out.flush()
                    }
                } catch (_: Throwable) {}
            }
            try { sock?.close() } catch (_: Throwable) {}
        }

        // `onStartCommand(ACTION_STOP_TUNNEL)` corre en el hilo principal:
        // escribir el frame Close `0x08` ahí lanzaría `NetworkOnMainThreadException`.
        if (Looper.myLooper() == Looper.getMainLooper()) {
            val t = Thread(doClose, "InutilTunnelClose").apply { isDaemon = true; start() }
            try { t.join(250) } catch (_: Throwable) {}
        } else {
            doClose.run()
        }
    }

    private fun stopTunnel() {
        stopping.set(true)
        unregisterUnderlyingNetworkCallback()
        stopTunReader()
        closeQuietly(sendClose = true)
        try { tunFd?.close() } catch (_: Throwable) {}
        tunFd = null
        try { sessionThread?.interrupt() } catch (_: Throwable) {}
        sessionThread = null
    }

    override fun onRevoke() {
        Log.i(TAG, "VPN revocado por el sistema")
        stopTunnel()
        running = false
        connected = false
        tlsTolerantUsed = false
        transportMode = ""
        lastError = ""
        stopSelf()
        super.onRevoke()
    }

    override fun onDestroy() {
        stopTunnel()
        running = false
        connected = false
        tlsTolerantUsed = false
        transportMode = ""
        super.onDestroy()
    }
}
