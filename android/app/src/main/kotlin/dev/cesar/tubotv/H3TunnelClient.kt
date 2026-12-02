package dev.cesar.tubotv

import android.content.Context
import android.net.Network
import android.os.Build
import android.os.SystemClock
import android.util.Log
import org.chromium.net.CronetEngine
import org.chromium.net.CronetException
import org.chromium.net.ExperimentalCronetEngine
import org.chromium.net.UploadDataProviders
import org.chromium.net.UrlRequest
import org.chromium.net.UrlResponseInfo
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

/**
 * Cliente VPN dual-stream sobre HTTP/3 (QUIC / UDP) o HTTP/2 (TCP) con Cronet embebido.
 *
 * Diseñado para redes corporativas y restrictivas:
 *   - `Mode.H3_UDP`: evade proxies transparentes TCP (como proxies corporativos
 *     que bloquean HTTPS/WSS por SNI) usando QUIC sobre UDP (443, 8443, 2083...).
 *   - `Mode.H2_TCP`: evade proxies que rechazan `Upgrade: websocket` (`101`)
 *     cuando UDP también está cerrado, usando `GET`/`POST` HTTPS normales.
 *
 * Protocolo contra `/v1/tun-h3/down` y `/v1/tun-h3/up` (framing `[len:u16][ip_pkt]`).
 */
internal class H3TunnelClient(
    private val context: Context,
    private val host: String,
    private val port: Int,
    private val edgeIp: String,
    private val token: String,
    private val requestedMtu: Int,
    private val underlyingNetwork: Network?,
    private val mode: Mode = Mode.H3_UDP,
    private val onDownPacket: (ByteArray) -> Unit,
    private val onUpStats: (packets: Int, bytes: Long) -> Unit,
) {
    enum class Mode { H3_UDP, H2_TCP }

    companion object {
        private const val TAG = "InutilTunnelH3"
        private const val HANDSHAKE_TIMEOUT_MS = 6_500L
        private const val UPLINK_KEEPALIVE_MS = 12_000L
        private const val DOWNLINK_STALE_MS = 55_000L
        private const val MAX_UPLINK_INFLIGHT = 8
        private const val MAX_UPLINK_BATCH_BYTES = 28_672

        /**
         * IPs Anycast de borde Cloudflare que sirven `*.inutix.com` por HTTP/3 y HTTP/2
         * en todos los puertos HTTPS de Cloudflare (443, 8443, 2053, 2083, 2087, 2096)
         * y NO coinciden con los registros A DNS de `api.inutix.com`
         * (`104.21.7.108` / `172.67.130.32`), permitiendo excluir solo estas IPs
         * del `tun0` y mantener `api.inutix.com` 100% dentro del túnel VPN.
         */
        val DEDICATED_EDGE_IPS: List<String> = listOf("162.159.135.42", "104.18.2.2")
    }

    class CodedFailure(val code: String, message: String) : IOException(message)

    val sid: String = UUID.randomUUID().toString().replace("-", "").take(24)
    @Volatile var negotiatedMtu: Int = requestedMtu
        private set
    @Volatile var assignedClientIp: String = ""
        private set
    @Volatile var negotiatedProtocol: String = ""
        private set

    private val closed = AtomicBoolean(false)
    private val readyLatch = CountDownLatch(1)
    private val doneLatch = CountDownLatch(1)
    private val fatalError = AtomicReference<Throwable?>(null)
    private val lastDownRxMs = AtomicLong(SystemClock.elapsedRealtime())
    private val consecutiveUpFails = AtomicInteger(0)

    private val upQueue = LinkedBlockingQueue<ByteArray>(512)
    private val upInflight = Semaphore(MAX_UPLINK_INFLIGHT)
    private val executor = Executors.newFixedThreadPool(3) { r ->
        Thread(r, "InutilH3Cronet").apply { isDaemon = true }
    }

    @Volatile private var engine: CronetEngine? = null
    @Volatile private var downRequest: UrlRequest? = null
    @Volatile private var upSenderThread: Thread? = null
    @Volatile private var watchdogThread: Thread? = null

    /**
     * Abre la conexión QUIC/HTTP3 y espera el frame `ready` (`0x0000`) del relay.
     * Lanza [CodedFailure] o [IOException] si falla o si un proxy interceptó TCP.
     */
    fun connectAndWaitReady() {
        val isQuic = mode == Mode.H3_UDP
        val optionsJson = buildString {
            append("{")
            var hasField = false
            if (isQuic) {
                append("\"QUIC\":{")
                append("\"goaway_sessions_on_ip_change\":true,")
                append("\"idle_connection_timeout_seconds\":60,")
                append("\"delay_tcp_race\":true,")
                append("\"retry_without_alt_svc_on_quic_errors\":false")
                append("}")
                hasField = true
            }
            if (edgeIp.isNotEmpty()) {
                if (hasField) append(",")
                append("\"HostResolverRules\":{\"host_resolver_rules\":\"MAP ")
                append(host).append(" ").append(edgeIp).append("\"}")
            }
            append("}")
        }

        val built = try {
            val b = ExperimentalCronetEngine.Builder(context)
                .enableQuic(isQuic)
                .enableHttp2(!isQuic)
                .setExperimentalOptions(optionsJson)
            if (isQuic) b.addQuicHint(host, port, port)
            b.build()
        } catch (t: Throwable) {
            throw CodedFailure("h3_init_error", "No se pudo inicializar Cronet: ${t.message}")
        }
        engine = built

        // En Android < 13 no existe `excludeRoute(IpPrefix)`, así que enlazamos
        // Cronet a la red subyacente real. En API 33+ `excludeRoute` sobre las
        // IPs dedicadas de borde ya evita el bucle de ruteo a nivel de kernel.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            underlyingNetwork != null
        ) {
            try {
                built.bindToNetwork(underlyingNetwork.networkHandle)
            } catch (t: Throwable) {
                Log.w(TAG, "bindToNetwork falló (continuando): ${t.message}")
            }
        }

        val portPart = if (port == 443) "" else ":$port"
        val downUrl = "https://$host$portPart/v1/tun-h3/down?sid=$sid&mtu=$requestedMtu&multi=1"
        Log.i(TAG, "abriendo downlink ${mode.name} -> $host:$port (edge=${edgeIp.ifEmpty { "dns" }}) sid=${sid.take(8)}")

        val rxAccum = ByteArrayOutputStream(32_768)
        val readBuf = ByteBuffer.allocateDirect(32_768)

        val callback = object : UrlRequest.Callback() {
            private var accepted = false

            override fun onRedirectReceived(
                request: UrlRequest,
                info: UrlResponseInfo,
                newLocationUrl: String,
            ) {
                // Nunca seguir redirecciones (portales cautivos / páginas de bloqueo).
                failAndClose(CodedFailure("h3_redirect", "Redirección inesperada hacia $newLocationUrl"))
                request.cancel()
            }

            override fun onResponseStarted(request: UrlRequest, info: UrlResponseInfo) {
                val status = info.httpStatusCode
                val proto = info.negotiatedProtocol ?: ""
                negotiatedProtocol = proto
                val headers = info.allHeaders
                val serverSid = headers.entries
                    .firstOrNull { it.key.equals("x-inutix-sid", ignoreCase = true) }
                    ?.value?.firstOrNull()
                val serverMtu = headers.entries
                    .firstOrNull { it.key.equals("x-inutix-mtu", ignoreCase = true) }
                    ?.value?.firstOrNull()?.toIntOrNull()
                val serverIp = headers.entries
                    .firstOrNull { it.key.equals("x-inutix-client-ip", ignoreCase = true) }
                    ?.value?.firstOrNull()?.trim() ?: ""

                Log.i(TAG, "downlink ${mode.name} status=$status proto=$proto sidMatch=${serverSid == sid} mtu=$serverMtu ip=$serverIp")

                when {
                    status == 401 -> {
                        failAndClose(CodedFailure("http_401", "H3 rechazado 401"))
                        request.cancel()
                        return
                    }
                    status == 403 -> {
                        failAndClose(CodedFailure("http_403", "H3 rechazado 403"))
                        request.cancel()
                        return
                    }
                    status == 409 -> {
                        failAndClose(CodedFailure("vpn_en_curso", "H3 vpn_en_curso (409)"))
                        request.cancel()
                        return
                    }
                    status != 200 -> {
                        failAndClose(CodedFailure("h3_http_$status", "H3 HTTP $status"))
                        request.cancel()
                        return
                    }
                    serverSid != sid -> {
                        failAndClose(CodedFailure("h3_proxy_intercept", "Respuesta sin firma del relay (proto=$proto)"))
                        request.cancel()
                        return
                    }
                }

                if (serverMtu != null && serverMtu in 576..1500) {
                    negotiatedMtu = serverMtu
                }
                if (serverIp.isNotEmpty()) {
                    assignedClientIp = serverIp
                }
                accepted = true
                lastDownRxMs.set(SystemClock.elapsedRealtime())
                readBuf.clear()
                request.read(readBuf)
            }

            override fun onReadCompleted(
                request: UrlRequest,
                info: UrlResponseInfo,
                byteBuffer: ByteBuffer,
            ) {
                if (closed.get() || !accepted) {
                    request.cancel()
                    return
                }
                byteBuffer.flip()
                val n = byteBuffer.remaining()
                if (n > 0) {
                    val tmp = ByteArray(n)
                    byteBuffer.get(tmp)
                    rxAccum.write(tmp)
                    drainFrames(rxAccum)
                }
                lastDownRxMs.set(SystemClock.elapsedRealtime())
                byteBuffer.clear()
                if (!closed.get()) {
                    request.read(byteBuffer)
                }
            }

            override fun onSucceeded(request: UrlRequest, info: UrlResponseInfo) {
                Log.i(TAG, "downlink H3 cerrado limpiamente por el servidor")
                if (readyLatch.count > 0) {
                    failAndClose(CodedFailure("h3_eof", "Downlink cerró antes de ready"))
                } else {
                    doneLatch.countDown()
                }
            }

            override fun onFailed(
                request: UrlRequest,
                info: UrlResponseInfo?,
                error: CronetException,
            ) {
                if (!closed.get()) {
                    Log.w(TAG, "downlink H3 falló: ${error.message}")
                    failAndClose(CodedFailure("h3_net_error", error.message ?: "Cronet error"))
                }
            }

            override fun onCanceled(request: UrlRequest, info: UrlResponseInfo?) {
                doneLatch.countDown()
                readyLatch.countDown()
            }
        }

        val reqBuilder = built.newUrlRequestBuilder(downUrl, callback, executor)
            .setHttpMethod("GET")
            .disableCache()
            .addHeader("User-Agent", "InutixTV-H3/1.0")
        if (token.isNotEmpty()) {
            reqBuilder.addHeader("Authorization", "Bearer $token")
        }
        val req = reqBuilder.build()
        downRequest = req
        req.start()

        val ok = readyLatch.await(HANDSHAKE_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        val err = fatalError.get()
        if (err != null) {
            close()
            throw err
        }
        if (!ok) {
            close()
            throw CodedFailure("h3_timeout", "Timeout esperando handshake HTTP/3 (${HANDSHAKE_TIMEOUT_MS} ms)")
        }

        startUplinkSender()
        startDownlinkWatchdog()
    }

    private fun drainFrames(accum: ByteArrayOutputStream) {
        val data = accum.toByteArray()
        var pos = 0
        val total = data.size
        while (pos + 2 <= total) {
            val plen = ((data[pos].toInt() and 0xFF) shl 8) or (data[pos + 1].toInt() and 0xFF)
            if (pos + 2 + plen > total) break
            pos += 2
            if (plen == 0) {
                if (readyLatch.count > 0) {
                    readyLatch.countDown()
                }
            } else if (plen <= 2048) {
                val pkt = data.copyOfRange(pos, pos + plen)
                try {
                    onDownPacket(pkt)
                } catch (t: Throwable) {
                    if (!closed.get()) Log.w(TAG, "error escribiendo paquete al tun: ${t.message}")
                }
            }
            pos += plen
        }
        if (pos > 0) {
            accum.reset()
            if (pos < total) {
                accum.write(data, pos, total - pos)
            }
        }
    }

    /** Encola un paquete IP crudo leído del `tun0` para enviarse por HTTP/3 POST 0-RTT. */
    fun enqueueUplinkPacket(pkt: ByteArray) {
        if (closed.get() || pkt.isEmpty() || pkt.size > 2048) return
        // Si la cola se llena bajo congestión, descartamos el paquete más viejo
        // (semántica estándar de cola IP/FIFO: TCP ajustará congestión sin bloquear).
        if (!upQueue.offer(pkt)) {
            upQueue.poll()
            upQueue.offer(pkt)
        }
    }

    private fun startUplinkSender() {
        val portPart = if (port == 443) "" else ":$port"
        val upUrl = "https://$host$portPart/v1/tun-h3/up?sid=$sid"

        upSenderThread = Thread {
            val batchBuf = ByteArrayOutputStream(MAX_UPLINK_BATCH_BYTES + 2050)
            while (!closed.get()) {
                try {
                    val first = upQueue.poll(UPLINK_KEEPALIVE_MS, TimeUnit.MILLISECONDS)
                    if (closed.get()) break

                    batchBuf.reset()
                    var pkts = 0
                    var rawBytes = 0L

                    if (first == null) {
                        // Keepalive de 2 bytes `[0x00, 0x00]` para mantener viva la sesión en el relay.
                        batchBuf.write(0)
                        batchBuf.write(0)
                    } else {
                        writeFramed(batchBuf, first)
                        pkts++
                        rawBytes += first.size
                        while (batchBuf.size() < MAX_UPLINK_BATCH_BYTES) {
                            val next = upQueue.poll() ?: break
                            writeFramed(batchBuf, next)
                            pkts++
                            rawBytes += next.size
                        }
                    }

                    val payload = batchBuf.toByteArray()
                    sendUplinkBatch(upUrl, payload, pkts, rawBytes)
                } catch (_: InterruptedException) {
                    break
                } catch (t: Throwable) {
                    if (!closed.get()) Log.w(TAG, "upSender error: ${t.message}")
                }
            }
        }.apply { name = "InutilH3Uplink"; isDaemon = true; start() }
    }

    private fun writeFramed(out: ByteArrayOutputStream, pkt: ByteArray) {
        val n = pkt.size
        out.write((n shr 8) and 0xFF)
        out.write(n and 0xFF)
        out.write(pkt)
    }

    private fun sendUplinkBatch(url: String, payload: ByteArray, pkts: Int, rawBytes: Long) {
        val eng = engine ?: return
        if (closed.get()) return
        if (!upInflight.tryAcquire(5, TimeUnit.SECONDS)) {
            Log.w(TAG, "uplink H3 saturado (sin slots libres en 5 s): reconectando")
            failAndClose(CodedFailure("h3_uplink_stall", "Uplink H3 saturado"))
            return
        }
        val discardBuf = ByteBuffer.allocateDirect(512)
        val cb = object : UrlRequest.Callback() {
            override fun onRedirectReceived(r: UrlRequest, info: UrlResponseInfo, loc: String) {
                r.cancel()
            }

            override fun onResponseStarted(r: UrlRequest, info: UrlResponseInfo) {
                val code = info.httpStatusCode
                if (code == 204 || code == 200) {
                    consecutiveUpFails.set(0)
                    if (pkts > 0) onUpStats(pkts, rawBytes)
                } else if (code == 410 || code == 401 || code == 403) {
                    Log.w(TAG, "uplink H3 devolvió HTTP $code: cerrando sesión para reconectar")
                    failAndClose(CodedFailure("http_$code", "Uplink HTTP $code"))
                } else if (consecutiveUpFails.incrementAndGet() >= 3) {
                    failAndClose(CodedFailure("h3_up_http_$code", "Uplink HTTP $code repetido"))
                }
                discardBuf.clear()
                r.read(discardBuf)
            }

            override fun onReadCompleted(r: UrlRequest, info: UrlResponseInfo, buf: ByteBuffer) {
                buf.clear()
                r.read(buf)
            }

            override fun onSucceeded(r: UrlRequest, info: UrlResponseInfo) {
                upInflight.release()
            }

            override fun onFailed(r: UrlRequest, info: UrlResponseInfo?, error: CronetException) {
                upInflight.release()
                if (!closed.get() && consecutiveUpFails.incrementAndGet() >= 3) {
                    Log.w(TAG, "uplink H3 falló 3x: ${error.message}")
                    failAndClose(CodedFailure("h3_up_failed", error.message ?: "Cronet uplink error"))
                }
            }

            override fun onCanceled(r: UrlRequest, info: UrlResponseInfo?) {
                upInflight.release()
            }
        }

        val reqBuilder = eng.newUrlRequestBuilder(url, cb, executor)
            .setHttpMethod("POST")
            .disableCache()
            .addHeader("Content-Type", "application/octet-stream")
            .addHeader("User-Agent", "InutixTV-H3/1.0")
            .setUploadDataProvider(UploadDataProviders.create(payload), executor)
        if (token.isNotEmpty()) {
            reqBuilder.addHeader("Authorization", "Bearer $token")
        }
        reqBuilder.build().start()
    }

    private fun startDownlinkWatchdog() {
        watchdogThread = Thread {
            while (!closed.get()) {
                try {
                    Thread.sleep(5_000)
                    if (closed.get()) break
                    val silenceMs = SystemClock.elapsedRealtime() - lastDownRxMs.get()
                    if (silenceMs >= DOWNLINK_STALE_MS) {
                        Log.w(TAG, "downlink H3 sin actividad por ${silenceMs} ms: reconectando")
                        failAndClose(CodedFailure("h3_stale", "Downlink H3 inactivo"))
                        break
                    }
                } catch (_: InterruptedException) {
                    break
                }
            }
        }.apply { name = "InutilH3Watchdog"; isDaemon = true; start() }
    }

    /** Bloquea el hilo de sesión hasta que el stream H3 termine o se cierre. */
    fun awaitClosed() {
        try {
            doneLatch.await()
        } catch (_: InterruptedException) {}
    }

    private fun failAndClose(err: Throwable) {
        fatalError.compareAndSet(null, err)
        readyLatch.countDown()
        doneLatch.countDown()
        close()
    }

    fun close() {
        if (!closed.compareAndSet(false, true)) return
        readyLatch.countDown()
        doneLatch.countDown()
        try { downRequest?.cancel() } catch (_: Throwable) {}
        downRequest = null
        try { upSenderThread?.interrupt() } catch (_: Throwable) {}
        try { watchdogThread?.interrupt() } catch (_: Throwable) {}
        val eng = engine
        engine = null
        // CronetEngine.shutdown() no puede ejecutarse dentro del propio executor de Cronet.
        Thread {
            try { Thread.sleep(150) } catch (_: Throwable) {}
            try { eng?.shutdown() } catch (_: Throwable) {}
            try { executor.shutdownNow() } catch (_: Throwable) {}
        }.apply { name = "InutilH3Shutdown"; isDaemon = true; start() }
    }
}
