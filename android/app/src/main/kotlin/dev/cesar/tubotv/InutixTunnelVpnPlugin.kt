package dev.cesar.tubotv

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.VpnService
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Canal MethodChannel del tunel VPN real a nivel de app (`TunnelVpnService`).
 *
 * Metodos expuestos a Flutter:
 *   `prepare`        -> true si NO hace falta el dialogo de consentencia.
 *   `requestConsent` -> levanta el dialogo del sistema (si aplica).
 *   `start`          -> args: host, port, tls, token, mtu, localIp, peerIp.
 *   `stop`           -> detiene el servicio (destruye el tun).
 *   `status`         -> snapshot de contadores y estado.
 *
 * El canal tambien manda `onEvent` a Dart cuando cambia `connected` o
 * `lastError`, para que la UI de ajustes lo refleje sin sondeo pesado.
 */
class InutixTunnelVpnPlugin(
    private val context: Context,
    private val activitySupplier: () -> Activity?,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "inutil_tv/tunnel_vpn"

        /** Code para `startActivityForResult` del dialogo de consentencia.
         * `MainActivity` lo reenvia a [onConsentResult] desde `onActivityResult`
         * porque las ROMs de HONOR/MIUI terminan el dialogo solas en ~1 ms
         * (medido 2026-11-30) y el resultado solo llega por esa via. */
        internal const val REQ_CONSENT = 0x76

        /** Instancia registrada por [register]; `MainActivity` la usa para
         * entregar el resultado del dialogo. */
        internal var instance: InutixTunnelVpnPlugin? = null

        fun register(
            messenger: BinaryMessenger,
            context: Context,
            activitySupplier: () -> Activity?,
        ) {
            val channel = MethodChannel(messenger, CHANNEL_NAME)
            val plugin = InutixTunnelVpnPlugin(context.applicationContext, activitySupplier)
            channel.setMethodCallHandler(plugin)
            plugin.attachChannel(channel)
            instance = plugin
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var lastSentState = ""
    private var pendingConsent: MethodChannel.Result? = null
    private var consentTimeout: Runnable? = null
    private var consentLaunchedAtMs: Long = 0L

    fun attachChannel(ch: MethodChannel) {
        channel = ch
        lastSentState = currentStateKey()
    }

    private fun currentStateKey(): String =
        "${TunnelVpnService.running}|${TunnelVpnService.connected}|${TunnelVpnService.lastError}|${TunnelVpnService.tlsTolerantUsed}|${TunnelVpnService.transportMode}"

    /**
     * Pide a Dart un token Firebase fresco desde el hilo de fondo del túnel
     * (p. ej. tras recibir HTTP 401 al reconectar después de >1 hora).
     */
    internal fun requestFreshTokenSync(timeoutMs: Long = 8_000L): String? {
        val ch = channel ?: return null
        val latch = CountDownLatch(1)
        val ref = AtomicReference<String?>(null)
        mainHandler.post {
            try {
                ch.invokeMethod("requestFreshToken", null, object : MethodChannel.Result {
                    override fun success(res: Any?) {
                        ref.set(res as? String)
                        latch.countDown()
                    }
                    override fun error(code: String, message: String?, details: Any?) {
                        latch.countDown()
                    }
                    override fun notImplemented() {
                        latch.countDown()
                    }
                })
            } catch (_: Throwable) {
                latch.countDown()
            }
        }
        return try {
            latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            ref.get()
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Pide a Dart proxy/tolerancia/IPs actualizados tras un cambio de red
     * (Wi-Fi corporativo <-> datos móviles).
     */
    internal fun refreshNetworkConfigSync(timeoutMs: Long = 6_000L): Map<String, Any?>? {
        val ch = channel ?: return null
        val latch = CountDownLatch(1)
        val ref = AtomicReference<Map<String, Any?>?>(null)
        mainHandler.post {
            try {
                ch.invokeMethod("refreshNetworkConfig", null, object : MethodChannel.Result {
                    override fun success(res: Any?) {
                        @Suppress("UNCHECKED_CAST")
                        ref.set(res as? Map<String, Any?>)
                        latch.countDown()
                    }
                    override fun error(code: String, message: String?, details: Any?) {
                        latch.countDown()
                    }
                    override fun notImplemented() {
                        latch.countDown()
                    }
                })
            } catch (_: Throwable) {
                latch.countDown()
            }
        }
        return try {
            latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            ref.get()
        } catch (_: Throwable) {
            null
        }
    }

    init {
        Thread {
            while (true) {
                try {
                    Thread.sleep(2000)
                    val key = currentStateKey()
                    if (key != lastSentState) {
                        lastSentState = key
                        val ch = channel ?: continue
                        val payload = TunnelVpnService.snapshot()
                        mainHandler.post { ch.invokeMethod("onEvent", payload) }
                    }
                } catch (t: Throwable) {
                    break
                }
            }
        }.apply { name = "InutilTunnelVpnWatcher"; isDaemon = true; start() }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "prepare" -> {
                try {
                    result.success(VpnService.prepare(context) == null)
                } catch (t: Throwable) {
                    result.error("prepare_failed", t.message, null)
                }
            }
            "requestConsent" -> {
                val intent = try {
                    VpnService.prepare(context)
                } catch (t: Throwable) {
                    result.error("prepare_failed", t.message, null); return
                }
                if (intent == null) {
                    result.success(true)
                    return
                }
                // Android 13+ con la app en "ajustes restringidos" (APK
                // instalada fuera de Play, medido 2026-11-30): prepare() ya no
                // devuelve el dialogo de VPN sino la pagina de detalles de la
                // app, reconocible porque trae data URI `package:`. Ahi hay que
                // pedirle al usuario que levante la restriction PRIMER, con el
                // dialogo oficial `SHOW_RESTRICTED_SETTING_DIALOG` y el extra
                // `package_name` (SOLO extra: si se le agrega data URI
                // `package:` el intent NO resuelve, medido "unable to resolve").
                // Este dialogo no otorga el VPN, solo quita la restriction, asi
                // que hay que volver a tocar el interruptor despues de permitir.
                if (intent.data?.scheme == "package") {
                    Log.i("InutilTunnelVpn", "prepare() devolvio la pagina de la app: ajustes restringidos activos")
                    val dialog = Intent("android.settings.SHOW_RESTRICTED_SETTING_DIALOG")
                        .putExtra("package_name", context.packageName)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    try {
                        context.startActivity(dialog)
                        Log.i("InutilTunnelVpn", "dialogo de ajustes restringidos abierto")
                    } catch (t: Throwable) {
                        Log.w("InutilTunnelVpn", "dialogo de ajustes restringidos no abrio, cai a la pagina de la app", t)
                        try { context.startActivity(intent) } catch (_: Throwable) {}
                    }
                    result.error("consent_restricted",
                        "ajustes restringidos activos: permitelos y vuelve a tocar el interruptor", null)
                    return
                }
                // Protocolo con Dart: `true` = consentencia CONFIRMADA (el
                // dialogo se respondio o `prepare()` ya devolvio null); `false`
                // = el dialogo se levanto pero no hay forma de recibir el
                // resultado, ahi Dart mantiene su sondeo de 60 s.
                val activity = activitySupplier()
                if (activity == null) {
                    // Sin actividad (p. ej. el plugin se registro tarde o la app
                    // viene del launcher): se lanza desde el contexto con NEW_TASK;
                    // el dialogo de consentencia es una activity de Settings.
                    try {
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(intent)
                        Log.i("InutilTunnelVpn", "dialogo de consentencia lanzado desde el contexto")
                        result.success(false)
                    } catch (t: Throwable) {
                        Log.w("InutilTunnelVpn", "startActivity del dialogo fallo", t)
                        result.error("consent_failed", t.message, null)
                    }
                    return
                }
                // Con actividad pedimos el resultado real con `startActivityForResult`.
                // CRÍTICO: NO agregar `FLAG_ACTIVITY_NEW_TASK` aquí — en Android
                // `ActivityTaskManagerService` despacha `RESULT_CANCELED` en ~1 ms
                // si se combina `NEW_TASK` con `startActivityForResult`, ocultando el
                // diálogo real de VPN.
                try {
                    pendingConsent = result
                    consentLaunchedAtMs = SystemClock.elapsedRealtime()
                    @Suppress("DEPRECATION")
                    activity.startActivityForResult(intent, REQ_CONSENT)
                    Log.i("InutilTunnelVpn", "dialogo de consentimiento lanzado esperando resultado")
                    // Red de seguridad: si el sistema nunca entrega el resultado,
                    // se resuelve `false` para que Dart caiga al sondeo largo.
                    val timeout = Runnable {
                        if (pendingConsent === result) {
                            pendingConsent = null
                            consentTimeout = null
                            Log.w("InutilTunnelVpn", "el sistema no devolvio el resultado del dialogo, caigo al sondeo")
                            result.success(false)
                        }
                    }
                    consentTimeout = timeout
                    mainHandler.postDelayed(timeout, 75_000)
                } catch (t: Throwable) {
                    pendingConsent = null
                    result.error("consent_failed", t.message, null)
                }
            }
            "start" -> {
                val host = call.argument<String>("host")
                val port = call.argument<Int>("port") ?: 0
                val tls = call.argument<Boolean>("tls") ?: true
                val token = call.argument<String>("token") ?: ""
                val mtu = call.argument<Int>("mtu") ?: 1500
                val localIp = call.argument<String>("localIp") ?: "10.99.0.2"
                val peerIp = call.argument<String>("peerIp") ?: "10.99.0.1"
                val endpointIps = call.argument<List<String>>("endpointIps") ?: emptyList()
                val tlsTolerant = call.argument<Boolean>("tlsTolerant") ?: true
                val proxyHostPort = call.argument<String>("proxyHostPort") ?: ""
                val proxyIps = call.argument<List<String>>("proxyIps") ?: emptyList()
                if (host.isNullOrEmpty() || port <= 0) {
                    result.error("invalid_args", "Faltan host/port.", null)
                    return
                }
                val params = TunnelVpnService.buildParams(
                    host = host,
                    port = port,
                    tls = tls,
                    token = token,
                    mtu = mtu,
                    localIp = localIp,
                    peerIp = peerIp,
                    endpointIps = endpointIps,
                    tlsTolerant = tlsTolerant,
                    proxyHostPort = proxyHostPort,
                    proxyIps = proxyIps,
                )
                TunnelVpnService.launch(context, params)
                result.success(true)
            }
            "stop" -> {
                try {
                    // El toggle fuerza la parada en seco: `stopService` solo NO
                    // destruye el servicio mientras `system` lo tiene binded por
                    // el VPN, así que primero se manda la acción de parada
                    // (`onStartCommand` cierra el fd del tun = quita la red VPN y
                    // el icono de la barra al instante) y luego se suelta el
                    // servicio.
                    val stopIntent = Intent(context, TunnelVpnService::class.java)
                        .setAction(TunnelVpnService.ACTION_STOP_TUNNEL)
                    try {
                        context.startService(stopIntent)
                    } catch (t: Throwable) {
                        Log.w("InutilTunnelVpn", "arranque de parada forzada falló", t)
                    }
                    context.stopService(Intent(context, TunnelVpnService::class.java))
                    TunnelVpnService.running = false
                    TunnelVpnService.connected = false
                    result.success(true)
                } catch (t: Throwable) {
                    result.error("stop_failed", t.message, null)
                }
            }
            "status" -> result.success(TunnelVpnService.snapshot())
            "openAppSettings" -> {
                // Android 13+ deja la app en "ajustes restringidos" cuando se
                // instala fuera de Play y entonces el dialogo de consentencia del
                // VPN NO se muestra (medido 2026-11-30 en un telefono Android con
                // APK firmada por el keystore propio). Se abre la pagina de la app
                // para que el usuario active "Permitir ajustes restringidos".
                try {
                    // Primero el dialogo directo de "Permitir ajustes
                    // restringidos" (Android 13+); en MIUI lo resuelve
                    // com.android.settings/.ActionDisabledByAppOpsDialog (medido
                    // via `cmd package resolve-activity` y abriendo el dialogo
                    // el 2026-11-30). Lleva SOLO el extra `package_name`: con
                    // data URI `package:` el intent NO resuelve (medido "unable
                    // to resolve"). Si ese dialogo no abre en ese dispositivo,
                    // se cae a la pagina de la app (ahi si lleva data URI).
                    val dialog = Intent("android.settings.SHOW_RESTRICTED_SETTING_DIALOG")
                        .putExtra("package_name", context.packageName)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    try {
                        context.startActivity(dialog)
                        Log.i("InutilTunnelVpn", "abierto el dialogo de ajustes restringidos")
                        result.success(true)
                        return
                    } catch (t: Throwable) {
                        Log.w("InutilTunnelVpn", "dialogo de ajustes restringidos no abrio, cai a la pagina de la app", t)
                    }
                    val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                        .setData(Uri.fromParts("package", context.packageName, null))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(intent)
                    Log.i("InutilTunnelVpn", "abierta la pagina de ajustes de la app")
                    result.success(true)
                } catch (t: Throwable) {
                    Log.w("InutilTunnelVpn", "openAppSettings fallo", t)
                    result.error("settings_failed", t.message, null)
                }
            }
            else -> result.notImplemented()
        }
    }

    /** `MainActivity` reenvia aqui el resultado del dialogo de consentimiento
     * (`REQ_CONSENT`). `RESULT_OK` = el usuario dijo si; si la ROM cerró el
     * diálogo automáticamente en <350 ms sin darle tiempo al usuario (ajustes
     * restringidos en HONOR/MIUI), abrimos el diálogo de ajustes restringidos;
     * si el usuario tocó Cancelar normalmente, devolvemos el rechazo sin sacarlo
     * de la app. */
    internal fun onConsentResult(resultCode: Int) {
        val result = pendingConsent ?: return
        pendingConsent = null
        consentTimeout?.let { mainHandler.removeCallbacks(it) }
        consentTimeout = null
        val elapsedMs = if (consentLaunchedAtMs > 0L)
            SystemClock.elapsedRealtime() - consentLaunchedAtMs else 9999L
        Log.i("InutilTunnelVpn", "resultado del dialogo de consentimiento: resultCode=$resultCode elapsed=${elapsedMs}ms")
        if (resultCode == Activity.RESULT_OK) {
            result.success(true)
            return
        }
        if (elapsedMs < 350L) {
            try {
                val dialog = Intent("android.settings.SHOW_RESTRICTED_SETTING_DIALOG")
                    .putExtra("package_name", context.packageName)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(dialog)
                Log.i("InutilTunnelVpn", "abierto el dialogo de ajustes restringidos tras auto-cierre (${elapsedMs}ms)")
            } catch (t: Throwable) {
                Log.w("InutilTunnelVpn", "dialogo de ajustes restringidos no abrio, cai a la pagina de la app", t)
                try {
                    val page = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                        .setData(Uri.fromParts("package", context.packageName, null))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(page)
                    Log.i("InutilTunnelVpn", "abierta la pagina de ajustes de la app tras auto-cierre")
                } catch (_: Throwable) {}
            }
            result.error(
                "consent_denied",
                "el sistema cerró el diálogo sin otorgar: activa «Permitir ajustes restringidos» en la página de la app y vuelve a tocar el interruptor",
                null,
            )
            return
        }
        result.error(
            "consent_denied",
            "consentimiento de VPN denegado",
            null,
        )
    }
}
