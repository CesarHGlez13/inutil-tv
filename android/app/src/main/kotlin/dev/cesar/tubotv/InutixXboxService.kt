package dev.cesar.tubotv

import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.util.Log
import android.view.Surface
import com.rfandango.haku_x.NativeCoreActivity
import java.io.File
import java.io.FileOutputStream
import java.util.zip.ZipInputStream
import kotlin.math.roundToInt

/**
 * Servicio aislado (`android:process=":xbox"`) que ejecuta el motor nativo
 * hakuX 1.3.0 (`libhakuxcore.so` + shim `libSDL3.so` + Mesa Turnip A8xx/Banners-AIO)
 * directamente sobre la SurfaceTexture de Inutix TV, sin BIOS ni app externa.
 */
class InutixXboxService : Service() {

    companion object {
        private const val TAG = "InutixXboxSvc"

        const val MSG_START = 1
        const val MSG_STOP = 2
        const val MSG_INPUT_MASK = 3
        const val MSG_ANALOG = 4
        const val MSG_REBIND_SURFACE = 5
        const val MSG_SET_PAUSED = 6
        const val MSG_SET_MUTED = 7
        const val MSG_SET_PERF_TIER = 8
        const val MSG_SAVE_STATE = 9
        const val MSG_LOAD_STATE = 10

        const val MSG_START_RESULT = 101
        const val MSG_METRICS_UPDATE = 102
        const val MSG_STATE_OP_RESULT = 103

        const val KEY_ROM_PATH = "romPath"
        const val KEY_PERF_MODE = "perfMode"
        const val KEY_SURFACE = "surface"
        const val KEY_WIDTH = "width"
        const val KEY_HEIGHT = "height"
        const val KEY_SLOT = "slot"
        const val KEY_MASK = "mask"
        const val KEY_LX = "lx"
        const val KEY_LY = "ly"
        const val KEY_RX = "rx"
        const val KEY_RY = "ry"
        const val KEY_LT = "lt"
        const val KEY_RT = "rt"
        const val KEY_BOOL = "flag"
        const val KEY_PATH = "path"
        const val KEY_OK = "ok"
        const val KEY_ERROR = "error"
        const val KEY_FPS_X10 = "fpsX10"
        const val KEY_FRAME_COUNT = "frameCount"
        const val KEY_GPU_LABEL = "gpuLabel"
        const val KEY_DRIVER_ID = "driverId"
        const val KEY_RUNNING = "running"

        private const val TURNIP_VERSION_STAMP = "v27.0.0-20270102"
    }

    private lateinit var workerThread: HandlerThread
    private lateinit var workerHandler: Handler
    private lateinit var messenger: Messenger

    @Volatile
    private var booted = false

    @Volatile
    private var stopping = false

    @Volatile
    private var emuRunning = false

    @Volatile
    private var clientReplyMessenger: Messenger? = null

    private var activeSurface: Surface? = null
    private var emuThread: Thread? = null
    private var frameTickCount = 0
    private var chosenTurnipLabel = "system"

    // Estado de entrada del puerto 0 (combinando táctil + mando físico BT/USB).
    private var padMask = 0
    private var padLx = 0f
    private var padLy = 0f
    private var padRx = 0f
    private var padRy = 0f
    private var padAnalogLt = -1f // < 0 => usar botón digital bit 12
    private var padAnalogRt = -1f // < 0 => usar botón digital bit 13

    private val metricsPoller = object : Runnable {
        override fun run() {
            if (!booted || stopping) return
            try {
                val stats = runCatching { NativeCoreActivity.nativeGetFrameStats() }.getOrNull()
                val fps = if (stats != null && stats.isNotEmpty() && stats[0].isFinite()) {
                    stats[0].coerceIn(0f, 240f)
                } else {
                    0f
                }
                val shown = runCatching { NativeCoreActivity.nativeGetFrameShown() }.getOrDefault(false)
                if (shown || fps > 0.5f) {
                    frameTickCount += 1
                }
                val reply = clientReplyMessenger
                if (reply != null) {
                    val msg = Message.obtain(null, MSG_METRICS_UPDATE).apply {
                        data = Bundle().apply {
                            putInt(KEY_FPS_X10, (fps * 10f).roundToInt())
                            putInt(KEY_FRAME_COUNT, frameTickCount)
                            putString(KEY_GPU_LABEL, "hakuX Vulkan")
                            putString(KEY_DRIVER_ID, chosenTurnipLabel)
                            putBoolean(KEY_RUNNING, emuRunning && !stopping)
                        }
                    }
                    runCatching { reply.send(msg) }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "metricsPoller error: ${t.message}")
            }
            if (booted && !stopping) {
                workerHandler.postDelayed(this, 500L)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        workerThread = HandlerThread("InutixXboxWorker").apply { start() }
        workerHandler = object : Handler(workerThread.looper) {
            override fun handleMessage(msg: Message) {
                val b = msg.data
                b.classLoader = Surface::class.java.classLoader
                when (msg.what) {
                    MSG_START -> handleStart(b, msg.replyTo)
                    MSG_STOP -> handleStop()
                    MSG_INPUT_MASK -> handleInputMask(
                        b.getInt(KEY_SLOT, 0),
                        b.getInt(KEY_MASK, 0),
                    )
                    MSG_ANALOG -> handleAnalog(
                        b.getInt(KEY_SLOT, 0),
                        b.getInt(KEY_LX, 0),
                        b.getInt(KEY_LY, 0),
                        b.getInt(KEY_RX, 0),
                        b.getInt(KEY_RY, 0),
                        b.getInt(KEY_LT, -1),
                        b.getInt(KEY_RT, -1),
                    )
                    MSG_REBIND_SURFACE -> handleRebindSurface(
                        @Suppress("DEPRECATION") b.getParcelable(KEY_SURFACE),
                        b.getInt(KEY_WIDTH, 1280),
                        b.getInt(KEY_HEIGHT, 720),
                    )
                    MSG_SET_PAUSED -> handleSetPaused(b.getBoolean(KEY_BOOL, false))
                    MSG_SET_MUTED -> {
                        // hakuX gestiona audio vía AAudio interno sin mute por API separada.
                    }
                    MSG_SET_PERF_TIER -> {
                        // El render scale de hakuX se aplica en arranque; ignorar en caliente.
                    }
                    MSG_SAVE_STATE -> handleSaveState(
                        b.getString(KEY_PATH).orEmpty(),
                        msg.replyTo,
                    )
                    MSG_LOAD_STATE -> {
                        // hakuX carga estado al iniciar (loadstate=<path>).
                        sendStateReply(msg.replyTo, false)
                    }
                }
            }
        }
        messenger = Messenger(workerHandler)
        Log.i(TAG, "InutixXboxService created in pid=${Process.myPid()}")
    }

    override fun onBind(intent: Intent?): IBinder = messenger.binder

    override fun onDestroy() {
        Log.i(TAG, "InutixXboxService onDestroy")
        workerHandler.removeCallbacks(metricsPoller)
        runCatching { InutixXboxNative.nativeRequestQuit() }
        runCatching { InutixXboxNative.nativeClearSurface() }
        runCatching { activeSurface?.release() }
        activeSurface = null
        workerThread.quitSafely()
        super.onDestroy()
    }

    private fun detectAndExtractTurnipDriver(): Pair<String, String> {
        val kgsl = File("/dev/kgsl-3d0")
        if (!kgsl.exists()) {
            Log.i(TAG, "Non-KGSL GPU detected -> using system Vulkan driver")
            return "" to "system"
        }

        val gpuModel = runCatching {
            File("/sys/class/kgsl/kgsl-3d0/gpu_model").takeIf { it.exists() }?.readText()?.trim().orEmpty()
        }.getOrDefault("")
        val soc = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            Build.SOC_MODEL.orEmpty()
        } else {
            ""
        }
        val combined = "$gpuModel $soc ${Build.HARDWARE} ${Build.BOARD}".lowercase()
        val isAdreno8xx = combined.contains("adreno8") ||
            combined.contains("adreno (tm) 8") ||
            combined.contains("adreno 8") ||
            combined.contains("sm8750") ||
            combined.contains("sm8850") ||
            combined.contains("pakala") ||
            combined.contains("canoe")

        val assetZip = if (isAdreno8xx) "xendroid/turnip_a8xx.zip" else "xendroid/turnip_aio.zip"
        val variantDir = if (isAdreno8xx) "turnip_a8xx_$TURNIP_VERSION_STAMP" else "turnip_aio_$TURNIP_VERSION_STAMP"
        val label = if (isAdreno8xx) "Turnip A8xx" else "Turnip AIO"

        val driverDir = File(File(applicationInfo.dataDir, "inutix_x360_driver"), variantDir).apply {
            mkdirs()
        }
        val targetSo = File(driverDir, "libvulkan_freedreno.so")
        if (!targetSo.exists() || targetSo.length() <= 1_000_000L) {
            try {
                val rawStream = InutixCoreLocator.openBundledOrDownloadedAsset(this, assetZip)
                rawStream?.use { raw ->
                    ZipInputStream(raw).use { zis ->
                        var entry = zis.nextEntry
                        while (entry != null) {
                            val base = entry.name.replace('\\', '/').substringAfterLast('/')
                            if (!entry.isDirectory && base.endsWith(".so")) {
                                val tmp = File(driverDir, "$base.tmp")
                                FileOutputStream(tmp).use { out -> zis.copyTo(out) }
                                tmp.setReadable(true, false)
                                tmp.setExecutable(true, false)
                                if (targetSo.exists()) targetSo.delete()
                                tmp.renameTo(targetSo)
                                Log.i(TAG, "Extracted $label -> ${targetSo.absolutePath} (${targetSo.length()} B)")
                                break
                            }
                            entry = zis.nextEntry
                        }
                    }
                }
            } catch (t: Throwable) {
                Log.e(TAG, "Turnip extraction failed ($assetZip): ${t.message}", t)
                return "" to "system"
            }
        } else {
            targetSo.setReadable(true, false)
            targetSo.setExecutable(true, false)
        }

        if (!targetSo.exists() || targetSo.length() <= 1_000_000L) {
            return "" to "system"
        }

        val hookDir = applicationInfo.nativeLibraryDir.trimEnd('/') + "/"
        val drvDirSlash = driverDir.absolutePath.trimEnd('/') + "/"
        val vkDriverArg = "vkdriver=$drvDirSlash|libvulkan_freedreno.so|$hookDir"
        Log.i(TAG, "Selected $label (gpu='$gpuModel' soc='$soc') -> $vkDriverArg")
        return vkDriverArg to label
    }

    private fun handleStart(data: Bundle, replyTo: Messenger?) {
        clientReplyMessenger = replyTo
        stopping = false
        frameTickCount = 0

        val romPath = data.getString(KEY_ROM_PATH).orEmpty()
        val perfMode = data.getString(KEY_PERF_MODE) ?: "auto"
        @Suppress("DEPRECATION")
        val surface = data.getParcelable<Surface>(KEY_SURFACE)
        val width = data.getInt(KEY_WIDTH, 1280).coerceAtLeast(320)
        val height = data.getInt(KEY_HEIGHT, 720).coerceAtLeast(240)

        if (romPath.isEmpty() || !File(romPath).exists()) {
            sendStartReply(replyTo, false, "rom_not_found")
            return
        }
        if (surface == null || !surface.isValid) {
            sendStartReply(replyTo, false, "invalid_surface")
            return
        }

        try {
            if (!InutixXboxNative.ensureLoaded(this)) {
                sendStartReply(replyTo, false, "xbox_core_load_failed")
                return
            }

            activeSurface?.release()
            activeSurface = surface
            if (!InutixXboxNative.nativeSetSurface(surface, width, height)) {
                sendStartReply(replyTo, false, "xbox_surface_bind_failed")
                return
            }

            val hakuxRoot = File(filesDir, "hakux").apply { mkdirs() }
            val hddDir = File(hakuxRoot, "hdd").apply { mkdirs() }
            File(hakuxRoot, "hle/hle_pipeline_cache").mkdirs()
            File(hakuxRoot, "hle/hle_pipelines").mkdirs()
            val (vkDriverArg, driverLabel) = detectAndExtractTurnipDriver()
            chosenTurnipLabel = driverLabel

            val renderScale = when (perfMode) {
                "quality" -> 2
                else -> 1
            }
            val lowerName = File(romPath).name.lowercase()
            val consoleLang = if (lowerName.contains("europe") ||
                lowerName.contains("(eu)") ||
                lowerName.contains("(pal)") ||
                lowerName.contains("spanish") ||
                lowerName.contains("espa") ||
                lowerName.contains("(es") ||
                lowerName.contains(",es")
            ) {
                5 // Español
            } else {
                1 // Inglés (NTSC USA seguro)
            }

            val args = mutableListOf(
                romPath,
                hddDir.absolutePath,
                "scale=$renderScale",
                "aspect=stretch",
                "upscale=bilinear",
                "video=490000", // Widescreen (0x10000) + 480p (0x80000) + PAL60 (0x400000)
                "avpack=hdtv",
                "lang=$consoleLang",
                "asyncpipe=1",
                "prebuild=1",
                "pads=1",
            )
            if (vkDriverArg.isNotEmpty()) {
                args.add(vkDriverArg)
            }

            Log.i(
                TAG,
                "Booting hakuX 1.3.0 rom=$romPath size=${width}x$height scale=$renderScale driver=$driverLabel",
            )

            emuRunning = true
            val thread = Thread({
                try {
                    runCatching { Process.setThreadPriority(-10) }
                    val rc = InutixXboxNative.nativeRunMain(args.toTypedArray())
                    Log.i(TAG, "hakuX thread exited with rc=$rc")
                } catch (t: Throwable) {
                    Log.e(TAG, "hakuX thread threw: ${t.message}", t)
                } finally {
                    emuRunning = false
                }
            }, "InutixHakuXMain")
            emuThread = thread
            thread.start()

            // Espera breve para detectar fallo temprano de carga/Vulkan.
            var earlyFatal: String? = null
            for (i in 0 until 20) {
                Thread.sleep(100L)
                val fatal = runCatching { NativeCoreActivity.nativeGetFatal() }.getOrNull()
                if (!fatal.isNullOrBlank()) {
                    earlyFatal = fatal
                    break
                }
                if (!emuRunning) {
                    earlyFatal = "core_exited_early"
                    break
                }
                if (runCatching { NativeCoreActivity.nativeGetFrameShown() }.getOrDefault(false)) {
                    break
                }
            }

            if (earlyFatal != null) {
                Log.e(TAG, "hakuX early boot failure: $earlyFatal")
                booted = false
                sendStartReply(replyTo, false, "xbox_boot_failed:$earlyFatal")
                return
            }

            booted = true
            pushOverlayPad()
            Log.i(TAG, "hakuX 1.3.0 boot launched OK! driver=$driverLabel")
            sendStartReply(replyTo, true, "")
            workerHandler.postDelayed(metricsPoller, 500L)
        } catch (t: Throwable) {
            Log.e(TAG, "hakuX start exception: ${t.message}", t)
            booted = false
            sendStartReply(replyTo, false, "xbox_exception:${t.message ?: t.javaClass.simpleName}")
        }
    }

    private fun sendStartReply(replyTo: Messenger?, ok: Boolean, error: String) {
        if (replyTo == null) return
        try {
            val msg = Message.obtain(null, MSG_START_RESULT).apply {
                data = Bundle().apply {
                    putBoolean(KEY_OK, ok)
                    putString(KEY_ERROR, error)
                }
            }
            replyTo.send(msg)
        } catch (t: Throwable) {
            Log.w(TAG, "Failed to send start reply: ${t.message}")
        }
    }

    private fun sendStateReply(replyTo: Messenger?, ok: Boolean) {
        if (replyTo == null) return
        try {
            val msg = Message.obtain(null, MSG_STATE_OP_RESULT).apply {
                data = Bundle().apply {
                    putBoolean(KEY_OK, ok)
                }
            }
            replyTo.send(msg)
        } catch (t: Throwable) {
            Log.w(TAG, "Failed to send state reply: ${t.message}")
        }
    }

    private fun handleStop() {
        stopping = true
        workerHandler.removeCallbacks(metricsPoller)
        if (booted) {
            Log.i(TAG, "Stopping hakuX session...")
            runCatching { NativeCoreActivity.nativeSetPaused(false) }
            runCatching { InutixXboxNative.nativeRequestQuit() }
        }
        booted = false
        emuRunning = false
        runCatching { InutixXboxNative.nativeClearSurface() }
        runCatching { activeSurface?.release() }
        activeSurface = null
        stopSelf()
        workerHandler.postDelayed({
            Process.killProcess(Process.myPid())
        }, 150L)
    }

    private fun handleInputMask(slot: Int, mask: Int) {
        if (!booted || stopping || slot != 0) return
        if (padMask == mask) return
        padMask = mask
        pushOverlayPad()
    }

    private fun handleAnalog(
        slot: Int,
        lx: Int,
        ly: Int,
        rx: Int,
        ry: Int,
        lt: Int,
        rt: Int,
    ) {
        if (!booted || stopping || slot != 0) return
        padLx = (lx / 32767f).coerceIn(-1f, 1f)
        padLy = (ly / 32767f).coerceIn(-1f, 1f)
        padRx = (rx / 32767f).coerceIn(-1f, 1f)
        padRy = (ry / 32767f).coerceIn(-1f, 1f)
        if (lt >= 0) {
            padAnalogLt = (lt / 255f).coerceIn(0f, 1f)
        }
        if (rt >= 0) {
            padAnalogRt = (rt / 255f).coerceIn(0f, 1f)
        }
        pushOverlayPad()
    }

    /**
     * Traduce la máscara RetroPad de Inutix Arcade (layout nativo Xbox:
     * 0=A, 1=X, 2=BACK, 3=START, 4..7=D-Pad U/D/L/R, 8=B, 9=Y,
     * 10=LB/WHITE, 11=RB/BLACK, 12=LT, 13=RT, 14=L3, 15=R3) al contrato
     * exacto de `NativeCoreActivity.nativeSetOverlayPad(...)` de hakuX.
     */
    private fun pushOverlayPad() {
        val m = padMask
        var digital = 0
        if ((m and (1 shl 4)) != 0) digital = digital or 0x01 // DPAD_UP
        if ((m and (1 shl 5)) != 0) digital = digital or 0x02 // DPAD_DOWN
        if ((m and (1 shl 6)) != 0) digital = digital or 0x04 // DPAD_LEFT
        if ((m and (1 shl 7)) != 0) digital = digital or 0x08 // DPAD_RIGHT
        if ((m and (1 shl 3)) != 0) digital = digital or 0x10 // START
        if ((m and (1 shl 2)) != 0) digital = digital or 0x20 // BACK
        if ((m and (1 shl 14)) != 0) digital = digital or 0x40 // L3
        if ((m and (1 shl 15)) != 0) digital = digital or 0x80 // R3

        var analogBtns = 0
        if ((m and (1 shl 0)) != 0) analogBtns = analogBtns or (1 shl 0) // A
        if ((m and (1 shl 8)) != 0) analogBtns = analogBtns or (1 shl 1) // B
        if ((m and (1 shl 1)) != 0) analogBtns = analogBtns or (1 shl 2) // X
        if ((m and (1 shl 9)) != 0) analogBtns = analogBtns or (1 shl 3) // Y
        if ((m and (1 shl 11)) != 0) analogBtns = analogBtns or (1 shl 4) // BLACK (RB)
        if ((m and (1 shl 10)) != 0) analogBtns = analogBtns or (1 shl 5) // WHITE (LB)

        val ltDigital = if ((m and (1 shl 12)) != 0) 1f else 0f
        val rtDigital = if ((m and (1 shl 13)) != 0) 1f else 0f
        val lt = if (padAnalogLt >= 0f) maxOf(padAnalogLt, ltDigital) else ltDigital
        val rt = if (padAnalogRt >= 0f) maxOf(padAnalogRt, rtDigital) else rtDigital

        runCatching {
            NativeCoreActivity.nativeSetOverlayPad(
                digital,
                analogBtns,
                padLx,
                padLy,
                padRx,
                padRy,
                lt,
                rt,
            )
        }
    }

    private fun handleRebindSurface(surface: Surface?, width: Int, height: Int) {
        if (!booted || stopping || surface == null || !surface.isValid) return
        val prev = activeSurface
        activeSurface = surface
        InutixXboxNative.nativeSetSurface(surface, width.coerceAtLeast(320), height.coerceAtLeast(240))
        if (prev != null && prev !== surface) {
            runCatching { prev.release() }
        }
    }

    private fun handleSetPaused(paused: Boolean) {
        if (!booted || stopping) return
        if (paused) {
            padMask = 0
            padLx = 0f
            padLy = 0f
            padRx = 0f
            padRy = 0f
            padAnalogLt = -1f
            padAnalogRt = -1f
            pushOverlayPad()
        }
        runCatching { NativeCoreActivity.nativeSetPaused(paused) }
    }

    private fun handleSaveState(path: String, replyTo: Messenger?) {
        if (!booted || stopping || path.isEmpty()) {
            sendStateReply(replyTo, false)
            return
        }
        val err = runCatching {
            File(path).parentFile?.mkdirs()
            NativeCoreActivity.nativeSaveState(path)
        }.getOrElse { it.message ?: "error" }
        val ok = err.isNullOrEmpty() && File(path).exists() && File(path).length() > 0L
        Log.i(TAG, "saveState($path) -> ok=$ok err='$err'")
        sendStateReply(replyTo, ok)
    }
}
