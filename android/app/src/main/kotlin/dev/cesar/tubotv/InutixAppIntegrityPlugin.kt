package dev.cesar.tubotv

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.IntegrityTokenRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

/**
 * Exposes the runtime Android package name, APK signing certificate SHA-256,
 * environment metadata, and optional Google Play Integrity attestation token
 * (with graceful degradation on AOSP TV boxes without GMS).
 */
class InutixAppIntegrityPlugin(
    private val context: Context,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "inutil_tv/app_integrity"

        fun register(messenger: BinaryMessenger, context: Context): MethodChannel {
            val channel = MethodChannel(messenger, CHANNEL_NAME)
            channel.setMethodCallHandler(InutixAppIntegrityPlugin(context.applicationContext))
            return channel
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getIntegrityInfo" -> {
                try {
                    result.success(readIntegrityInfo())
                } catch (t: Throwable) {
                    result.error("INTEGRITY_ERROR", t.message, null)
                }
            }
            "requestPlayIntegrityToken" -> {
                val nonce = (call.argument<String>("nonce") ?: "").trim()
                val cloudProjectNumber = call.argument<Number>("cloudProjectNumber")?.toLong() ?: 0L
                requestPlayIntegrityToken(nonce, cloudProjectNumber, result)
            }
            else -> result.notImplemented()
        }
    }

    private fun readIntegrityInfo(): Map<String, Any?> {
        val pkgName = context.packageName
        val certSha256 = readSigningCertSha256(pkgName)
        val installer = readInstallerPackage(pkgName)
        val isDebuggable = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        val hasGms = isGooglePlayServicesInstalled()
        return mapOf(
            "packageName" to pkgName,
            "apkCertSha256" to certSha256,
            "installerPackage" to installer,
            "isDebuggable" to isDebuggable,
            "hasGooglePlayServices" to hasGms,
        )
    }

    private fun requestPlayIntegrityToken(
        nonce: String,
        cloudProjectNumber: Long,
        result: MethodChannel.Result,
    ) {
        if (nonce.length < 16) {
            result.success(
                mapOf(
                    "available" to false,
                    "status" to "error",
                    "reason" to "nonce_too_short",
                ),
            )
            return
        }
        if (!isGooglePlayServicesInstalled()) {
            result.success(
                mapOf(
                    "available" to false,
                    "status" to "gms_unavailable",
                    "reason" to "google_play_services_missing",
                ),
            )
            return
        }
        try {
            val manager = IntegrityManagerFactory.create(context)
            val builder = IntegrityTokenRequest.builder().setNonce(nonce)
            if (cloudProjectNumber > 0L) {
                builder.setCloudProjectNumber(cloudProjectNumber)
            }
            var replied = false
            manager.requestIntegrityToken(builder.build())
                .addOnSuccessListener { response ->
                    if (replied) return@addOnSuccessListener
                    replied = true
                    val token = response.token() ?: ""
                    if (token.isNotEmpty()) {
                        result.success(
                            mapOf(
                                "available" to true,
                                "status" to "ok",
                                "token" to token,
                            ),
                        )
                    } else {
                        result.success(
                            mapOf(
                                "available" to false,
                                "status" to "error",
                                "reason" to "empty_token",
                            ),
                        )
                    }
                }
                .addOnFailureListener { exc ->
                    if (replied) return@addOnFailureListener
                    replied = true
                    val msg = exc.message ?: exc.javaClass.simpleName
                    val isGmsMissing = msg.contains("PLAY_SERVICES_NOT_FOUND", ignoreCase = true) ||
                        msg.contains("PLAY_STORE_NOT_FOUND", ignoreCase = true) ||
                        msg.contains("API_NOT_AVAILABLE", ignoreCase = true)
                    result.success(
                        mapOf(
                            "available" to false,
                            "status" to if (isGmsMissing) "gms_unavailable" else "error",
                            "reason" to msg.take(180),
                        ),
                    )
                }
        } catch (t: Throwable) {
            result.success(
                mapOf(
                    "available" to false,
                    "status" to "error",
                    "reason" to (t.message ?: t.javaClass.simpleName).take(180),
                ),
            )
        }
    }

    private fun isGooglePlayServicesInstalled(): Boolean {
        return try {
            val pm = context.packageManager
            val info = pm.getApplicationInfo("com.google.android.gms", 0)
            info.enabled
        } catch (_: Throwable) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun readInstallerPackage(packageName: String): String {
        return try {
            val pm = context.packageManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                pm.getInstallSourceInfo(packageName).installingPackageName ?: ""
            } else {
                pm.getInstallerPackageName(packageName) ?: ""
            }
        } catch (_: Throwable) {
            ""
        }
    }

    @Suppress("DEPRECATION")
    private fun readSigningCertSha256(packageName: String): String {
        val pm = context.packageManager
        val certBytes: ByteArray? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val info = pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
            val signingInfo = info.signingInfo
            val signatures =
                signingInfo?.apkContentsSigners?.takeIf { it.isNotEmpty() }
                    ?: signingInfo?.signingCertificateHistory?.takeIf { it.isNotEmpty() }
            signatures?.firstOrNull()?.toByteArray()
                ?: pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
                    .signatures?.firstOrNull()?.toByteArray()
        } else {
            val info = pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
            info.signatures?.firstOrNull()?.toByteArray()
        }

        if (certBytes == null || certBytes.isEmpty()) {
            return ""
        }
        val digest = MessageDigest.getInstance("SHA-256").digest(certBytes)
        return digest.joinToString("") { byte -> "%02x".format(byte) }
    }
}
