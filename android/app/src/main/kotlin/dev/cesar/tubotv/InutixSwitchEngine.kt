package dev.cesar.tubotv

import android.app.Activity
import android.content.Context
import android.os.Build
import android.os.Process
import android.util.Log
import android.view.Surface
import org.yuzu.yuzu_emu.NativeLibrary
import org.yuzu.yuzu_emu.features.input.NativeInput
import org.yuzu.yuzu_emu.features.input.model.NativeAnalog
import org.yuzu.yuzu_emu.features.input.model.NativeButton
import org.yuzu.yuzu_emu.utils.NativeConfig
import java.io.File
import java.io.FileOutputStream
import java.lang.ref.WeakReference
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.zip.ZipFile
import java.util.zip.ZipInputStream
import kotlin.math.roundToInt

/**
 * Motor embebido Nintendo Switch ARM64 Vulkan (`libyuzu-android.so`) integrado
 * directamente en Inutix TV, sin requerir ninguna app externa.
 */
object InutixSwitchEngine {
    private const val TAG = "InutixSwitchEngine"

    @Volatile
    private var initialized = false

    @Volatile
    var isSessionActive: Boolean = false
        private set

    @Volatile
    private var lastExitCode: Int = 0

    @Volatile
    private var lastMask: Int = 0

    @Volatile
    private var touchDown: Boolean = false

    @Volatile
    private var emulationThread: Thread? = null

    @Volatile
    private var activeRomPath: String = ""

    private val bitToSwitchButton: Array<NativeButton> = arrayOf(
        NativeButton.B,      // 0: RETRO_DEVICE_ID_JOYPAD_B
        NativeButton.Y,      // 1: RETRO_DEVICE_ID_JOYPAD_Y
        NativeButton.Minus,  // 2: RETRO_DEVICE_ID_JOYPAD_SELECT
        NativeButton.Plus,   // 3: RETRO_DEVICE_ID_JOYPAD_START
        NativeButton.DUp,    // 4: RETRO_DEVICE_ID_JOYPAD_UP
        NativeButton.DDown,  // 5: RETRO_DEVICE_ID_JOYPAD_DOWN
        NativeButton.DLeft,  // 6: RETRO_DEVICE_ID_JOYPAD_LEFT
        NativeButton.DRight, // 7: RETRO_DEVICE_ID_JOYPAD_RIGHT
        NativeButton.A,      // 8: RETRO_DEVICE_ID_JOYPAD_A
        NativeButton.X,      // 9: RETRO_DEVICE_ID_JOYPAD_X
        NativeButton.L,      // 10: RETRO_DEVICE_ID_JOYPAD_L
        NativeButton.R,      // 11: RETRO_DEVICE_ID_JOYPAD_R
        NativeButton.ZL,     // 12: RETRO_DEVICE_ID_JOYPAD_L2
        NativeButton.ZR,     // 13: RETRO_DEVICE_ID_JOYPAD_R2
        NativeButton.LStick, // 14: RETRO_DEVICE_ID_JOYPAD_L3
        NativeButton.RStick, // 15: RETRO_DEVICE_ID_JOYPAD_R3
    )

    fun switchDataDir(context: Context): File =
        File(context.filesDir, "inutix_switch").apply { mkdirs() }

    fun keysDir(context: Context): File =
        File(switchDataDir(context), "keys").apply { mkdirs() }

    fun hasCoreBinary(context: Context): Boolean {
        val so = InutixCoreLocator.resolveCoreFile(context, "libyuzu-android.so") ?: return false
        return so.exists() && so.length() > 1_000_000L
    }

    @Synchronized
    fun ensureInitialized(context: Context, activity: Activity? = null): Boolean {
        NativeLibrary.appContext = context.applicationContext
        if (activity != null) {
            NativeLibrary.hostActivity = WeakReference(activity)
        }
        if (!hasCoreBinary(context)) {
            Log.e(TAG, "libyuzu-android.so missing in nativeLibraryDir and filesDir/inutix_cores")
            return false
        }
        if (!NativeLibrary.ensureLoaded(context)) {
            return false
        }
        if (initialized) {
            autoImportExternalKeysIfPresent(context)
            return true
        }
        return try {
            val baseDir = switchDataDir(context)
            val keysFolder = keysDir(context)
            val redirectDir = File(baseDir, "gpu/vk_file_redirect").apply { mkdirs() }
            val driverDir = File(baseDir, "gpu_driver").apply { mkdirs() }
            File(baseDir, "nand/system/Contents/registered").mkdirs()
            File(baseDir, "sdmc").mkdirs()

            autoImportExternalKeysIfPresent(context)

            NativeLibrary.setAppDirectory(baseDir.absolutePath)
            NativeConfig.initializeGlobalConfig()
            NativeLibrary.initializeSystem(false)
            runCatching { NativeLibrary.reloadProfiles() }
            runCatching { NativeLibrary.initializeEmptyUserDirectory() }

            val hookLibPath = (context.applicationInfo.nativeLibraryDir ?: "") + "/"
            val (turnipDirPath, turnipLibName) = extractTurnipForSwitch(context, driverDir)
            NativeLibrary.initializeGpuDriver(
                hookLibPath,
                turnipDirPath,
                turnipLibName,
                redirectDir.absolutePath + "/",
            )
            NativeLibrary.reloadKeys()
            runCatching { NativeInput.loadInputProfiles() }
            runCatching { NativeLibrary.logDeviceInfo() }

            initialized = true
            Log.i(
                TAG,
                "Switch engine initialized: driver=${turnipLibName.ifEmpty { "system" }} " +
                    "keys=${keysFolder.list()?.joinToString()} " +
                    "areKeysPresent=${safeAreKeysPresent()} fw=${safeFirmwareVersion()}",
            )
            true
        } catch (t: Throwable) {
            Log.e(TAG, "Switch engine init failed: ${t.message}", t)
            false
        }
    }

    private fun extractTurnipForSwitch(context: Context, fallbackDir: File): Pair<String, String> {
        val kgsl = File("/dev/kgsl-3d0")
        if (!kgsl.exists()) return (fallbackDir.absolutePath + "/") to ""
        return try {
            val gpuModel = runCatching {
                File("/sys/class/kgsl/kgsl-3d0/gpu_model").takeIf { it.exists() }?.readText()?.trim().orEmpty()
            }.getOrDefault("")
            val soc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL.orEmpty() else ""
            val combined = "$gpuModel $soc ${Build.HARDWARE} ${Build.BOARD}".lowercase()
            val isAdreno8xx = combined.contains("adreno8") ||
                combined.contains("adreno (tm) 8") ||
                combined.contains("adreno 8") ||
                combined.contains("sm8750") ||
                combined.contains("sm8850") ||
                combined.contains("pakala") ||
                combined.contains("canoe")
            val assetZip = if (isAdreno8xx) "xendroid/turnip_a8xx.zip" else "xendroid/turnip_aio.zip"
            val variantDir = if (isAdreno8xx) "turnip_a8xx_v27.0.0-20270102" else "turnip_aio_v27.0.0-20270102"
            val outDir = File(File(context.applicationInfo.dataDir, "inutix_x360_driver"), variantDir).apply {
                mkdirs()
            }
            val targetSo = File(outDir, "libvulkan_freedreno.so")
            if (!targetSo.exists() || targetSo.length() <= 1_000_000L) {
                val rawStream = InutixCoreLocator.openBundledOrDownloadedAsset(context, assetZip)
                rawStream?.use { raw ->
                    ZipInputStream(raw).use { zis ->
                        var entry = zis.nextEntry
                        while (entry != null) {
                            val base = entry.name.replace('\\', '/').substringAfterLast('/')
                            if (!entry.isDirectory && base.endsWith(".so")) {
                                val tmp = File(outDir, "$base.tmp")
                                FileOutputStream(tmp).use { out -> zis.copyTo(out) }
                                tmp.setReadable(true, false)
                                tmp.setExecutable(true, false)
                                if (targetSo.exists()) targetSo.delete()
                                tmp.renameTo(targetSo)
                                break
                            }
                            entry = zis.nextEntry
                        }
                    }
                }
            } else {
                targetSo.setReadable(true, false)
                targetSo.setExecutable(true, false)
            }
            if (targetSo.exists() && targetSo.length() > 1_000_000L) {
                (outDir.absolutePath.trimEnd('/') + "/") to "libvulkan_freedreno.so"
            } else {
                (fallbackDir.absolutePath + "/") to ""
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Switch Turnip fallback to system driver: ${t.message}")
            (fallbackDir.absolutePath + "/") to ""
        }
    }

    private fun autoImportExternalKeysIfPresent(context: Context) {
        val dstKeys = File(keysDir(context), "prod.keys")
        if (dstKeys.exists() && dstKeys.length() > 512L) return
        val candidates = listOf(
            File(context.getExternalFilesDir(null), "keys/prod.keys"),
            File(context.filesDir, "retro_system/switch/prod.keys"),
            File("/sdcard/Download/prod.keys"),
            File("/sdcard/Documents/prod.keys"),
            File("/sdcard/Switch/prod.keys"),
        )
        for (cand in candidates) {
            try {
                if (cand.exists() && cand.isFile && cand.canRead() && cand.length() > 512L) {
                    cand.copyTo(dstKeys, overwrite = true)
                    val titleCand = File(cand.parentFile, "title.keys")
                    if (titleCand.exists() && titleCand.canRead() && titleCand.length() > 64L) {
                        titleCand.copyTo(File(keysDir(context), "title.keys"), overwrite = true)
                    }
                    Log.i(TAG, "Auto-imported prod.keys from ${cand.absolutePath}")
                    if (initialized) {
                        runCatching { NativeLibrary.reloadKeys() }
                    }
                    break
                }
            } catch (_: Throwable) {
            }
        }
    }

    fun getRuntimeStatus(context: Context, activity: Activity? = null): Map<String, Any> {
        val coreReady = hasCoreBinary(context)
        val initOk = if (coreReady) ensureInitialized(context, activity) else false
        val keysPresent = initOk && safeAreKeysPresent()
        val fwAvailable = initOk && safeIsFirmwareAvailable()
        val fwVersion = if (initOk) safeFirmwareVersion() else ""
        val gpuModel = if (initOk) runCatching { NativeLibrary.getGpuModel() }.getOrDefault("") else ""
        val vkVersion = if (initOk) runCatching { NativeLibrary.getVulkanApiVersion() }.getOrDefault("") else ""
        return mapOf(
            "coreReady" to coreReady,
            "initialized" to initOk,
            "keysPresent" to keysPresent,
            "firmwareAvailable" to fwAvailable,
            "firmwareVersion" to fwVersion,
            "gpuModel" to gpuModel,
            "vulkanApiVersion" to vkVersion,
            "keysDir" to keysDir(context).absolutePath,
        )
    }

    fun installKeysFromFile(context: Context, activity: Activity?, sourceFile: File): Boolean {
        if (!ensureInitialized(context, activity)) return false
        return try {
            val lower = sourceFile.name.lowercase()
            val targetName = if (lower.contains("title")) "title.keys" else "prod.keys"
            val dst = File(keysDir(context), targetName)
            sourceFile.copyTo(dst, overwrite = true)
            runCatching { NativeLibrary.installKeys(dst.absolutePath, "keys") }
            val reloaded = runCatching { NativeLibrary.reloadKeys() }.getOrDefault(false)
            val ok = reloaded || safeAreKeysPresent()
            Log.i(TAG, "installKeysFromFile($targetName) -> reloaded=$reloaded keysPresent=$ok")
            ok
        } catch (t: Throwable) {
            Log.e(TAG, "installKeysFromFile failed: ${t.message}", t)
            false
        }
    }

    fun installFirmwareFromZip(context: Context, activity: Activity?, zipFile: File): Map<String, Any> {
        if (!ensureInitialized(context, activity)) {
            return mapOf("ok" to false, "version" to "", "ncaCount" to 0)
        }
        return try {
            val regDir = File(switchDataDir(context), "nand/system/Contents/registered").apply {
                mkdirs()
            }
            var ncaCount = 0
            ZipFile(zipFile).use { zip ->
                val entries = zip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    if (entry.isDirectory) continue
                    val baseName = entry.name.replace('\\', '/').substringAfterLast('/')
                    if (!baseName.lowercase().endsWith(".nca")) continue
                    val outFile = File(regDir, baseName)
                    zip.getInputStream(entry).use { input ->
                        FileOutputStream(outFile).use { output ->
                            input.copyTo(output)
                        }
                    }
                    ncaCount++
                }
            }
            if (ncaCount > 0) {
                runCatching { NativeLibrary.initializeSystem(true) }
                runCatching { NativeLibrary.reloadKeys() }
            }
            val available = safeIsFirmwareAvailable()
            val version = safeFirmwareVersion()
            Log.i(TAG, "installFirmwareFromZip ncaCount=$ncaCount available=$available version=$version")
            mapOf("ok" to (ncaCount > 0 && available), "version" to version, "ncaCount" to ncaCount)
        } catch (t: Throwable) {
            Log.e(TAG, "installFirmwareFromZip failed: ${t.message}", t)
            mapOf("ok" to false, "version" to "", "ncaCount" to 0, "error" to (t.message ?: "error"))
        }
    }

    fun applyPerformanceProfile(perfMode: String) {
        if (!initialized) return
        try {
            val isPerf = perfMode.lowercase() == "ultra_low" || perfMode.lowercase() == "performance"
            // Vulkan backend (1) + NCE ARM64 nativo (cpu_backend=1) + Async GPU/Shaders + Fast CPU
            NativeConfig.setInt("backend", 1)
            NativeConfig.setInt("cpu_backend", 1) // NCE (Native Code Execution): 2x–4x más FPS en ARM64
            NativeConfig.setInt("cpu_accuracy", 2) // Fast/Unsafe para máximo FPS móvil
            NativeConfig.setBoolean("use_docked_mode", false)
            NativeConfig.setBoolean("use_asynchronous_gpu_emulation", true)
            NativeConfig.setBoolean("async_presentation", true)
            NativeConfig.setBoolean("use_disk_shader_cache", true)
            NativeConfig.setBoolean("use_asynchronous_shaders", true)
            NativeConfig.setBoolean("use_fast_gpu_time", true)
            NativeConfig.setBoolean("use_reactive_flushing", false)
            NativeConfig.setBoolean("async_astc", true)
            NativeConfig.setInt("nvdec_emulation", 2)
            // Mailbox VSync (3) en auto/quality (0 tearing, sin caída 60->30 FPS) o Immediate (0) en performance
            NativeConfig.setInt("use_vsync", if (isPerf) 0 else 3)
            NativeConfig.setBoolean("use_speed_limit", true)
            NativeConfig.setInt("speed_limit", 100)
            // Español (5) + Región América (1) para evitar arranque por defecto en japonés.
            NativeConfig.setInt("language_index", 5)
            NativeConfig.setInt("region_index", 1)
            // resolution_setup: 1 = 0.75x (540p), 2 = 1x (720p)
            val resIndex = if (isPerf) 1 else 2
            NativeConfig.setInt("resolution_setup", resIndex)
            NativeConfig.setInt("gpu_accuracy", 0) // Normal accuracy for best FPS on mobile
            NativeConfig.saveGlobalConfig()
            NativeLibrary.applySettings()
            runCatching { NativeLibrary.setStandardSpeedLimit(true) }
        } catch (t: Throwable) {
            Log.w(TAG, "applyPerformanceProfile skipped: ${t.message}")
        }
    }

    data class StartResult(
        val ok: Boolean,
        val errorCode: String = "",
        val errorMessage: String = "",
        val width: Int = 1280,
        val height: Int = 720,
    )

    @Synchronized
    fun start(
        context: Context,
        activity: Activity?,
        romPath: String,
        surface: Surface,
        perfMode: String,
    ): StartResult {
        if (!ensureInitialized(context, activity)) {
            return StartResult(
                ok = false,
                errorCode = "core_missing",
                errorMessage = "No se pudo inicializar el motor nativo de Nintendo Switch.",
            )
        }

        val romFile = File(romPath)
        if (!romFile.exists() || romFile.length() < 1024L) {
            return StartResult(
                ok = false,
                errorCode = "rom_missing",
                errorMessage = "Archivo de juego Switch no encontrado.",
            )
        }

        val lowerExt = romFile.extension.lowercase()
        val isEncryptedRetail = lowerExt == "nsp" || lowerExt == "xci" || lowerExt == "nca"
        if (isEncryptedRetail && !safeAreKeysPresent()) {
            return StartResult(
                ok = false,
                errorCode = "switch_keys_missing",
                errorMessage = "Importa tu archivo prod.keys dentro de Inutix TV para descifrar juegos de Nintendo Switch (.nsp/.xci).",
            )
        }

        // Detener cualquier sesión previa de Switch limpiamente
        stop()

        applyPerformanceProfile(perfMode)
        runCatching {
            NativeInput.connectControllers(0, true)
            NativeInput.reloadInputDevices()
        }
        runCatching { NativeLibrary.addFileToFilesystemProvider(romPath) }

        val startedLatch = CountDownLatch(1)
        lastExitCode = 0
        lastMask = 0
        touchDown = false
        activeRomPath = romPath

        NativeLibrary.onStartedCallback = {
            isSessionActive = true
            startedLatch.countDown()
        }
        NativeLibrary.onExitCallback = { code ->
            lastExitCode = code
            isSessionActive = false
            startedLatch.countDown()
        }
        NativeLibrary.onStoppedCallback = { status ->
            lastExitCode = status
            isSessionActive = false
            startedLatch.countDown()
        }

        try {
            NativeLibrary.surfaceChanged(surface)
        } catch (t: Throwable) {
            Log.e(TAG, "surfaceChanged failed: ${t.message}", t)
            return StartResult(
                ok = false,
                errorCode = "surface_failed",
                errorMessage = "No se pudo vincular la superficie Vulkan: ${t.message}",
            )
        }

        isSessionActive = true
        val thread = Thread(
            {
                try {
                    runCatching { Process.setThreadPriority(-10) }
                    Log.i(TAG, "Starting native Switch emulation thread: $romPath")
                    NativeLibrary.run(romPath, 0, true)
                } catch (t: Throwable) {
                    Log.e(TAG, "Switch emulation thread crashed: ${t.message}", t)
                    lastExitCode = -1
                    isSessionActive = false
                    startedLatch.countDown()
                }
            },
            "InutixSwitchEmu",
        )
        emulationThread = thread
        thread.start()

        // Esperar confirmación breve de arranque o error temprano (llaves/formato).
        startedLatch.await(2200L, TimeUnit.MILLISECONDS)

        if (!isSessionActive && lastExitCode != 0) {
            val (code, msg) = mapExitError(lastExitCode)
            return StartResult(ok = false, errorCode = code, errorMessage = msg)
        }

        return StartResult(ok = true, width = 1280, height = 720)
    }

    private fun mapExitError(code: Int): Pair<String, String> {
        // Core::SystemResultStatus codes de Yuzu/Eden
        return when (code) {
            3, 4, 5, 6, 7, 8, 9, 10, 11 -> "switch_keys_missing" to
                "Faltan llaves válidas (prod.keys) para descifrar este título de Switch (código $code)."
            else -> "switch_boot_failed" to
                "No se pudo iniciar el juego en el motor Switch integrado (código $code)."
        }
    }

    @Synchronized
    fun stop() {
        val wasActive = isSessionActive || runCatching {
            initialized && (NativeLibrary.isRunning() || NativeLibrary.isPaused())
        }.getOrDefault(false)
        isSessionActive = false
        lastMask = 0
        touchDown = false
        if (wasActive && initialized) {
            runCatching { NativeLibrary.stopEmulation() }
            try {
                emulationThread?.join(2500L)
            } catch (_: InterruptedException) {
            }
            runCatching { NativeLibrary.surfaceDestroyed() }
        }
        emulationThread = null
        activeRomPath = ""
    }

    fun rebindSurface(surface: Surface) {
        if (!initialized || !isSessionActive) return
        runCatching { NativeLibrary.surfaceChanged(surface) }
    }

    fun setPaused(paused: Boolean) {
        if (!initialized || !isSessionActive) return
        runCatching {
            if (paused) NativeLibrary.pauseEmulation() else NativeLibrary.unpauseEmulation()
        }
    }

    fun setMuted(muted: Boolean) {
        if (!initialized) return
        runCatching {
            NativeConfig.setBoolean("audio_muted", muted)
            NativeLibrary.applySettings()
        }
    }

    fun setFastForward(multiplier: Float) {
        if (!initialized || !isSessionActive) return
        runCatching {
            if (multiplier > 1.05f) {
                NativeLibrary.setTurboSpeedLimit(true)
            } else {
                NativeLibrary.setStandardSpeedLimit(true)
            }
        }
    }

    private fun activeOverlayPort(): Int {
        return if (runCatching { NativeInput.isHandheldOnly() }.getOrDefault(false)) {
            8 // NativeInput.ConsoleDevice (Handheld)
        } else {
            0 // NativeInput.Player1Device
        }
    }

    fun setInputMask(slot: Int, mask: Int) {
        if (!initialized || !isSessionActive || slot != 0) return
        val prev = lastMask
        val diff = prev xor mask
        if (diff == 0) return
        lastMask = mask
        val port = activeOverlayPort()
        for (bit in 0 until bitToSwitchButton.size) {
            if ((diff and (1 shl bit)) != 0) {
                val pressed = (mask and (1 shl bit)) != 0
                NativeInput.onOverlayButtonEvent(port, bitToSwitchButton[bit], if (pressed) 1 else 0)
            }
        }
    }

    fun setAnalog(slot: Int, lx: Int, ly: Int, rx: Int, ry: Int) {
        if (!initialized || !isSessionActive || slot != 0) return
        val lxF = (lx / 32767f).coerceIn(-1f, 1f)
        val lyF = (-ly / 32767f).coerceIn(-1f, 1f)
        val rxF = (rx / 32767f).coerceIn(-1f, 1f)
        val ryF = (-ry / 32767f).coerceIn(-1f, 1f)
        val port = activeOverlayPort()
        NativeInput.onOverlayJoystickEvent(port, NativeAnalog.LStick, lxF, lyF)
        NativeInput.onOverlayJoystickEvent(port, NativeAnalog.RStick, rxF, ryF)
    }

    fun setTouchPointer(xNorm: Float, yNorm: Float, pressed: Boolean) {
        if (!initialized || !isSessionActive) return
        val nx = xNorm.coerceIn(0f, 1f)
        val ny = yNorm.coerceIn(0f, 1f)
        if (pressed) {
            if (!touchDown) {
                touchDown = true
                NativeInput.onTouchPressed(0, nx, ny)
            } else {
                NativeInput.onTouchMoved(0, nx, ny)
            }
        } else if (touchDown) {
            touchDown = false
            NativeInput.onTouchReleased(0)
        }
    }

    fun getMetricsMap(): Map<String, Any> {
        val fps = if (initialized && isSessionActive) {
            runCatching {
                val stats = NativeLibrary.getPerfStats()
                // stats[1] = game FPS en Yuzu/Eden
                (stats.getOrNull(1) ?: stats.getOrNull(0) ?: 0.0).roundToInt().coerceIn(0, 120)
            }.getOrDefault(0)
        } else {
            0
        }
        return mapOf(
            "fps" to fps,
            "width" to 1280,
            "height" to 720,
            "rollbackActive" to false,
            "currentFrame" to 0,
            "confirmedFrame" to 0,
            "frameAdvantage" to 0,
            "pingMs" to 0,
            "rollbackCount" to 0,
            "maxRollbackDepth" to 0,
            "desyncCount" to 0,
            "udpDirect" to false,
            "needsResync" to false,
            "peerStalled" to false,
            "jitterMs" to 0,
            "inputDelay" to 0,
            "surfaceLost" to false,
        )
    }

    private fun safeAreKeysPresent(): Boolean =
        runCatching { NativeLibrary.areKeysPresent() }.getOrDefault(false)

    private fun safeIsFirmwareAvailable(): Boolean =
        runCatching { NativeLibrary.isFirmwareAvailable() }.getOrDefault(false)

    private fun safeFirmwareVersion(): String =
        runCatching { NativeLibrary.firmwareVersion() }.getOrDefault("")
}
