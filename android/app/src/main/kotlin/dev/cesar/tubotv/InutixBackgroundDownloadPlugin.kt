package dev.cesar.tubotv

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Puente Flutter ↔ Android nativo para descargas en segundo plano
 * (`inutil_tv/bg_download`).
 */
object InutixBackgroundDownloadPlugin {
    private const val CHANNEL = "inutil_tv/bg_download"
    private const val REQ_POST_NOTIFICATIONS = 41022
    private var requestedNotifOnce = false

    fun register(
        messenger: BinaryMessenger,
        appContext: Context,
        activityProvider: () -> Activity?,
    ) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    val granted = appContext.checkSelfPermission(
                        Manifest.permission.POST_NOTIFICATIONS,
                    ) == PackageManager.PERMISSION_GRANTED
                    if (granted) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    if (!requestedNotifOnce) {
                        requestedNotifOnce = true
                        val act = activityProvider()
                        act?.runOnUiThread {
                            try {
                                act.requestPermissions(
                                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                    REQ_POST_NOTIFICATIONS,
                                )
                            } catch (_: Throwable) {}
                        }
                    }
                    result.success(false)
                }

                "updateProgress" -> {
                    val title = call.argument<String>("title") ?: "Descargando"
                    val subtitle = call.argument<String>("subtitle") ?: ""
                    val progress = call.argument<Int>("progress") ?: 0
                    val indeterminate = call.argument<Boolean>("indeterminate") ?: false
                    DownloadForegroundService.update(
                        context = appContext,
                        title = title,
                        subtitle = subtitle,
                        progress = progress,
                        indeterminate = indeterminate,
                    )
                    result.success(true)
                }

                "notifyCompleted" -> {
                    val title = call.argument<String>("title") ?: "Descarga completada"
                    val subtitle = call.argument<String>("subtitle") ?: "Lista para ver sin conexión"
                    DownloadForegroundService.notifyCompleted(appContext, title, subtitle)
                    result.success(true)
                }

                "stop" -> {
                    DownloadForegroundService.stop(appContext)
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }
    }
}
