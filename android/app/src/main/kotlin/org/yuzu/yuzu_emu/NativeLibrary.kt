package org.yuzu.yuzu_emu

import android.app.Activity
import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.util.Log
import android.view.Surface
import androidx.annotation.Keep
import org.yuzu.yuzu_emu.model.Patch
import java.io.File
import java.lang.ref.WeakReference

/**
 * Puente JNI oficial hacia `libyuzu-android.so` (motor Vulkan ARM64 embebido
 * dentro de Inutix TV, sin requerir ninguna app externa).
 */
@Keep
object NativeLibrary {
    private const val TAG = "InutixSwitchJNI"

    @Volatile
    var isLoaded: Boolean = false
        private set

    @Volatile
    var appContext: Context? = null

    @Volatile
    var hostActivity: WeakReference<Activity> = WeakReference(null)

    @Volatile
    var onStartedCallback: (() -> Unit)? = null

    @Volatile
    var onStoppedCallback: ((Int) -> Unit)? = null

    @Volatile
    var onExitCallback: ((Int) -> Unit)? = null

    @Volatile
    var onShaderProgressCallback: ((Int, Int, Int) -> Unit)? = null

    @Synchronized
    fun ensureLoaded(context: Context? = appContext): Boolean {
        if (isLoaded) return true
        return try {
            val resolved = context?.let {
                dev.cesar.tubotv.InutixCoreLocator.resolveCoreFile(it, "libyuzu-android.so")
            }
            if (resolved != null && context != null &&
                !dev.cesar.tubotv.InutixCoreLocator.isBundledInNativeDir(context, resolved)
            ) {
                System.load(resolved.absolutePath)
                Log.i(TAG, "libyuzu-android.so loaded dynamically from ${resolved.absolutePath} (version=${safeBuildVersion()})")
            } else {
                System.loadLibrary("yuzu-android")
                Log.i(TAG, "libyuzu-android.so loaded successfully (version=${safeBuildVersion()})")
            }
            isLoaded = true
            true
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to load libyuzu-android.so: ${t.message}", t)
            false
        }
    }

    private fun safeBuildVersion(): String = try {
        getBuildVersion()
    } catch (_: Throwable) {
        "embedded"
    }

    // ── Callbacks estáticos invocados por JNI_OnLoad / C++ ───────────────────

    @JvmStatic
    fun openContentUri(path: String?, openmode: String?): Int {
        if (path.isNullOrEmpty()) return -1
        val mode = openmode ?: "r"
        return try {
            if (path.startsWith("content://")) {
                val ctx = appContext ?: return -1
                val pfd = ctx.contentResolver.openFileDescriptor(Uri.parse(path), mode)
                pfd?.detachFd() ?: -1
            } else {
                val file = File(path)
                val pfdMode = when {
                    mode.contains("w") && mode.contains("r") ->
                        ParcelFileDescriptor.MODE_READ_WRITE or ParcelFileDescriptor.MODE_CREATE
                    mode.contains("w") ->
                        ParcelFileDescriptor.MODE_WRITE_ONLY or ParcelFileDescriptor.MODE_CREATE
                    else -> ParcelFileDescriptor.MODE_READ_ONLY
                }
                ParcelFileDescriptor.open(file, pfdMode).detachFd()
            }
        } catch (t: Throwable) {
            Log.w(TAG, "openContentUri($path, $mode) failed: ${t.message}")
            -1
        }
    }

    @JvmStatic
    fun getSize(path: String?): Long {
        if (path.isNullOrEmpty()) return 0L
        return try {
            if (path.startsWith("content://")) {
                val ctx = appContext ?: return 0L
                ctx.contentResolver.openFileDescriptor(Uri.parse(path), "r")?.use { it.statSize }
                    ?: 0L
            } else {
                val f = File(path)
                if (f.exists()) f.length() else 0L
            }
        } catch (_: Throwable) {
            0L
        }
    }

    @JvmStatic
    fun exists(path: String?): Boolean {
        if (path.isNullOrEmpty()) return false
        return try {
            if (path.startsWith("content://")) {
                val ctx = appContext ?: return false
                ctx.contentResolver.openFileDescriptor(Uri.parse(path), "r")?.use { true } ?: false
            } else {
                File(path).exists()
            }
        } catch (_: Throwable) {
            false
        }
    }

    @JvmStatic
    fun isDirectory(path: String?): Boolean {
        if (path.isNullOrEmpty()) return false
        return try {
            if (path.startsWith("content://")) false else File(path).isDirectory
        } catch (_: Throwable) {
            false
        }
    }

    @JvmStatic
    fun getParentDirectory(path: String): String {
        return try {
            File(path).parent ?: ""
        } catch (_: Throwable) {
            ""
        }
    }

    @JvmStatic
    fun getFilename(path: String): String {
        return try {
            if (path.startsWith("content://")) {
                Uri.parse(path).lastPathSegment ?: path
            } else {
                File(path).name
            }
        } catch (_: Throwable) {
            path
        }
    }

    @JvmStatic
    fun copyFileToStorage(source: String, destdir: String): Boolean {
        return try {
            val destFolder = File(destdir)
            if (!destFolder.exists()) destFolder.mkdirs()
            val srcFile = File(source)
            if (!srcFile.exists()) return false
            val outFile = File(destFolder, srcFile.name)
            srcFile.inputStream().use { input ->
                outFile.outputStream().use { output ->
                    input.copyTo(output)
                }
            }
            true
        } catch (t: Throwable) {
            Log.w(TAG, "copyFileToStorage failed: ${t.message}")
            false
        }
    }

    @JvmStatic
    fun getFileExtension(source: String): String {
        val name = getFilename(source)
        val dot = name.lastIndexOf('.')
        return if (dot >= 0 && dot + 1 < name.length) name.substring(dot + 1) else ""
    }

    @JvmStatic
    fun addNetPlayMessage(type: Int, message: String) {
        Log.d(TAG, "netplay[$type]: $message")
    }

    @JvmStatic
    fun clearChat() {}

    @JvmStatic
    fun exitEmulationActivity(resultCode: Int) {
        Log.w(TAG, "exitEmulationActivity(resultCode=$resultCode)")
        onExitCallback?.invoke(resultCode)
    }

    @JvmStatic
    fun onEmulationStarted() {
        Log.i(TAG, "onEmulationStarted()")
        onStartedCallback?.invoke()
    }

    @JvmStatic
    fun onEmulationStopped(status: Int) {
        Log.i(TAG, "onEmulationStopped(status=$status)")
        onStoppedCallback?.invoke(status)
    }

    @JvmStatic
    fun onProgramChanged(programIndex: Int) {
        Log.i(TAG, "onProgramChanged(programIndex=$programIndex)")
    }

    @JvmStatic
    fun openExternalUrl(url: String) {
        Log.d(TAG, "openExternalUrl ignored in embedded mode: $url")
    }

    @Keep
    class UpdateResult {
        var tag: String = ""
        var title: String = ""
        var body: String = ""
        var url: String = ""
        val assets: MutableList<String> = mutableListOf()

        fun addAsset(asset: String) {
            assets.add(asset)
        }
    }

    // ── Métodos nativos exportados por libyuzu-android.so ────────────────────

    external fun setAppDirectory(directory: String)
    external fun initializeEmptyUserDirectory()
    external fun initializeGpuDriver(
        hookLibDir: String?,
        customDriverDir: String?,
        customDriverName: String?,
        fileRedirectDir: String?,
    )
    external fun reloadKeys(): Boolean
    external fun initializeSystem(reload: Boolean)
    external fun run(path: String?, programIndex: Int, frontendInitiated: Boolean)
    external fun surfaceChanged(surf: Surface?)
    external fun surfaceDestroyed()
    external fun unpauseEmulation()
    external fun pauseEmulation()
    external fun stopEmulation()
    external fun isRunning(): Boolean
    external fun isPaused(): Boolean
    external fun getPerfStats(): DoubleArray
    external fun getShadersBuilding(): Int
    external fun getCpuBackend(): String
    external fun getGpuDriver(): String
    external fun applySettings()
    external fun getVulkanDriverVersion(): String
    external fun getVulkanApiVersion(): String
    external fun getGpuModel(): String
    external fun getCpuSummary(): String
    external fun getBuildVersion(): String
    external fun logDeviceInfo()
    external fun submitInlineKeyboardText(text: String?)
    external fun submitInlineKeyboardInput(key_code: Int)
    external fun isFirmwareAvailable(): Boolean
    external fun firmwareVersion(): String
    external fun gameRequiresFirmware(programId: String): Boolean
    external fun installKeys(path: String, ext: String): Int
    external fun getPatchesForFile(path: String, programId: String): Array<Patch>?
    external fun addFileToFilesystemProvider(path: String)
    external fun clearFilesystemProvider()
    external fun areKeysPresent(): Boolean
    external fun updatePowerState(percentage: Int, isCharging: Boolean, hasBattery: Boolean)
    external fun reloadProfiles()
    external fun setTurboSpeedLimit(enabled: Boolean)
    external fun setStandardSpeedLimit(enabled: Boolean)
}
