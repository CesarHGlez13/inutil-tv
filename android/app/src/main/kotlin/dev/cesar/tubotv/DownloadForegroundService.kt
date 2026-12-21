package dev.cesar.tubotv

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import java.util.concurrent.atomic.AtomicInteger

/**
 * Servicio en primer plano (`foregroundServiceType="dataSync"`) que mantiene
 * vivo el proceso, la CPU (`PARTIAL_WAKE_LOCK`) y el Wi-Fi (`WifiLock`)
 * mientras existan descargas activas de películas, series, anime o ROMs Arcade.
 *
 * Se detiene automáticamente al terminar la cola (0% consumo en reposo).
 */
class DownloadForegroundService : Service() {
    companion object {
        private const val TAG = "InutixBgDownload"
        private const val CHANNEL_PROGRESS = "inutix_downloads_progress"
        private const val CHANNEL_DONE = "inutix_downloads_done"
        private const val NOTIF_ID_PROGRESS = 41021
        private val DONE_NOTIF_SEQ = AtomicInteger(41100)

        const val ACTION_UPDATE = "dev.cesar.tubotv.action.BG_DL_UPDATE"
        const val ACTION_STOP = "dev.cesar.tubotv.action.BG_DL_STOP"

        const val EXTRA_TITLE = "title"
        const val EXTRA_SUBTITLE = "subtitle"
        const val EXTRA_PROGRESS = "progress"
        const val EXTRA_INDETERMINATE = "indeterminate"

        fun update(
            context: Context,
            title: String,
            subtitle: String,
            progress: Int,
            indeterminate: Boolean,
        ) {
            val intent = Intent(context, DownloadForegroundService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_SUBTITLE, subtitle)
                putExtra(EXTRA_PROGRESS, progress.coerceIn(0, 100))
                putExtra(EXTRA_INDETERMINATE, indeterminate)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (t: Throwable) {
                Log.w(TAG, "No se pudo iniciar/actualizar DownloadForegroundService", t)
            }
        }

        fun stop(context: Context) {
            try {
                context.stopService(Intent(context, DownloadForegroundService::class.java))
            } catch (t: Throwable) {
                Log.w(TAG, "Error deteniendo DownloadForegroundService", t)
            }
        }

        fun notifyCompleted(context: Context, title: String, subtitle: String) {
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                ensureChannels(nm)
                val openIntent = buildLaunchPendingIntent(context)
                val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Notification.Builder(context, CHANNEL_DONE)
                } else {
                    @Suppress("DEPRECATION")
                    Notification.Builder(context)
                }
                val notif = builder
                    .setSmallIcon(android.R.drawable.stat_sys_download_done)
                    .setContentTitle(title)
                    .setContentText(subtitle)
                    .setAutoCancel(true)
                    .setOngoing(false)
                    .setContentIntent(openIntent)
                    .build()
                nm.notify(DONE_NOTIF_SEQ.incrementAndGet(), notif)
            } catch (t: Throwable) {
                Log.w(TAG, "Error publicando notificación de descarga completada", t)
            }
        }

        private fun ensureChannels(nm: NotificationManager) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            if (nm.getNotificationChannel(CHANNEL_PROGRESS) == null) {
                val progressCh = NotificationChannel(
                    CHANNEL_PROGRESS,
                    "Descargas en curso",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "Progreso en segundo plano de películas, series, anime y juegos Arcade."
                    setShowBadge(false)
                    enableVibration(false)
                    setSound(null, null)
                }
                nm.createNotificationChannel(progressCh)
            }
            if (nm.getNotificationChannel(CHANNEL_DONE) == null) {
                val doneCh = NotificationChannel(
                    CHANNEL_DONE,
                    "Descargas completadas",
                    NotificationManager.IMPORTANCE_DEFAULT,
                ).apply {
                    description = "Avisos cuando una película, episodio o juego queda listo offline."
                }
                nm.createNotificationChannel(doneCh)
            }
        }

        private fun buildLaunchPendingIntent(context: Context): PendingIntent {
            val intent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            return PendingIntent.getActivity(context, 41021, intent, flags)
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var isInForeground = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopAndRelease()
            return START_NOT_STICKY
        }

        val title = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }
            ?: "Descargando contenido"
        val subtitle = intent?.getStringExtra(EXTRA_SUBTITLE) ?: "Preparando descarga…"
        val progress = (intent?.getIntExtra(EXTRA_PROGRESS, 0) ?: 0).coerceIn(0, 100)
        val indeterminate = intent?.getBooleanExtra(EXTRA_INDETERMINATE, false) ?: false

        acquireLocks()
        val notif = buildProgressNotification(title, subtitle, progress, indeterminate)

        if (!isInForeground) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIF_ID_PROGRESS,
                        notif,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                    )
                } else {
                    startForeground(NOTIF_ID_PROGRESS, notif)
                }
                isInForeground = true
            } catch (t: Throwable) {
                Log.w(TAG, "startForeground falló", t)
                stopAndRelease()
                return START_NOT_STICKY
            }
        } else {
            try {
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                nm.notify(NOTIF_ID_PROGRESS, notif)
            } catch (t: Throwable) {
                Log.w(TAG, "nm.notify falló", t)
            }
        }

        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int) {
        Log.w(TAG, "Android dataSync timeout alcanzado; deteniendo limpio.")
        stopAndRelease()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        Log.w(TAG, "Android dataSync timeout (type=$fgsType) alcanzado; deteniendo limpio.")
        stopAndRelease()
    }

    override fun onDestroy() {
        releaseLocks()
        isInForeground = false
        super.onDestroy()
    }

    private fun buildProgressNotification(
        title: String,
        subtitle: String,
        progress: Int,
        indeterminate: Boolean,
    ): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        ensureChannels(nm)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_PROGRESS)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(subtitle)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(100, progress, indeterminate)
            .setContentIntent(buildLaunchPendingIntent(this))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    private fun acquireLocks() {
        try {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "InutixTV:BgDownload",
                ).apply { setReferenceCounted(false) }
            }
            if (wakeLock?.isHeld == false) {
                // Tope de seguridad de 3 horas para no dejar el CPU despierto indefinidamente
                wakeLock?.acquire(3L * 60L * 60L * 1000L)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "No se pudo adquirir WakeLock", t)
        }

        try {
            if (wifiLock == null) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wm.createWifiLock(mode, "InutixTV:BgDownloadWifi").apply {
                    setReferenceCounted(false)
                }
            }
            if (wifiLock?.isHeld == false) {
                wifiLock?.acquire()
            }
        } catch (t: Throwable) {
            Log.w(TAG, "No se pudo adquirir WifiLock", t)
        }
    }

    private fun releaseLocks() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Throwable) {}
        wakeLock = null
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        } catch (_: Throwable) {}
        wifiLock = null
    }

    private fun stopAndRelease() {
        releaseLocks()
        if (isInForeground) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(true)
                }
            } catch (_: Throwable) {}
            isInForeground = false
        }
        stopSelf()
    }
}
