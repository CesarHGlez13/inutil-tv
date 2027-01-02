package dev.cesar.tubotv

import android.app.Service
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Message
import android.os.Messenger
import android.os.Process
import android.util.Log
import android.view.Surface
import xendroid.compose.Emulator
import xendroid.hardware.ProcessorInfo
import java.io.File
import java.io.FileOutputStream
import java.util.zip.ZipInputStream
import kotlin.math.abs

/**
 * Servicio aislado (`android:process=":x360"`) que ejecuta el motor nativo
 * Xendroid+ (`libe.so` + Mesa Turnip A8xx / Banners-AIO) directamente sobre la
 * SurfaceTexture de Inutix TV, sin requerir ninguna app externa.
 *
 * El aislamiento en proceso dedicado permite:
 * 1) Reiniciar y lanzar cualquier cantidad de juegos Xbox 360 en la misma sesión
 *    sin chocar con los singletons estáticos por proceso de Xenia/Xendroid+.
 * 2) Liberar el 100% de la RAM y memoria KGSL al cerrar el juego.
 * 3) Evitar que un fallo nativo de un título experimental tumbe Inutix TV.
 */
class InutixXbox360Service : Service() {

    companion object {
        private const val TAG = "InutixXbox360Svc"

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
        const val MSG_GET_METRICS = 11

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

        private const val KEY_VALUE_UNUSED = -1

        // RetroPad bit (0..15) -> Xendroid+ key_maps index (0..15).
        // RetroPad layout en Inutix Arcade para Xbox 360:
        // bit 0 = A (bottom), bit 1 = X (left), bit 2 = Back, bit 3 = Start,
        // bit 4..7 = Dpad U/D/L/R, bit 8 = B (right), bit 9 = Y (top),
        // bit 10 = LB, bit 11 = RB, bit 12 = LT, bit 13 = RT, bit 14 = L3, bit 15 = R3.
        private val RETRO_BIT_TO_XENDROID_KEY = intArrayOf(
            4,  // 0: A -> kXInputPadA
            6,  // 1: X -> kXInputPadX
            8,  // 2: Back -> kXInputPadBack
            9,  // 3: Start -> kXInputPadStart
            1,  // 4: DpadUp -> kXInputPadDpadUp
            3,  // 5: DpadDown -> kXInputPadDpadDown
            0,  // 6: DpadLeft -> kXInputPadDpadLeft
            2,  // 7: DpadRight -> kXInputPadDpadRight
            5,  // 8: B -> kXInputPadB
            7,  // 9: Y -> kXInputPadY
            10, // 10: LB -> kXInputPadLShoulder
            11, // 11: RB -> kXInputPadRShoulder
            14, // 12: LT -> kXInputPadLTrigger
            15, // 13: RT -> kXInputPadRTrigger
            12, // 14: L3 -> kXInputPadLThumbPress
            13, // 15: R3 -> kXInputPadRThumbPress
        )

        private const val KC_LTHUMB_LEFT = 16
        private const val KC_LTHUMB_UP = 17
        private const val KC_LTHUMB_RIGHT = 18
        private const val KC_LTHUMB_DOWN = 19
        private const val KC_RTHUMB_LEFT = 20
        private const val KC_RTHUMB_UP = 21
        private const val KC_RTHUMB_RIGHT = 22
        private const val KC_RTHUMB_DOWN = 23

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
    private var clientReplyMessenger: Messenger? = null

    private var activeSurface: Surface? = null
    private val lastMasks = IntArray(4)
    private val lastLX = IntArray(4)
    private val lastLY = IntArray(4)
    private val lastRX = IntArray(4)
    private val lastRY = IntArray(4)
    private val lastLT = IntArray(4) { -1 }
    private val lastRT = IntArray(4) { -1 }
    private val analogTriggerHeld = BooleanArray(8) // slot*2 + (0=LT, 1=RT)
    private var savedVolume = 100
    private var cachedGpuName: String = ""
    private var chosenTurnipPath: String = ""
    private var activeSlot0Xuid: String = ""
    private var lastAnsweredMsgBoxId: Long = -1L

    /**
     * Responde automáticamente diálogos XAM (`XamShowMessageBoxUI`) para evitar
     * bucles infinitos de Xbox LIVE offline (p. ej. Bayonetta: "No has iniciado
     * ninguna sesión en Xbox LIVE. ¿Quieres continuar?" donde `activeButton = 1`
     * apunta a "No / Iniciar sesión" en lugar de "Sí / Continuar").
     */
    private fun chooseSmartMsgBoxButton(req: Emulator.MessageBoxRequest): Int {
        val buttons = req.buttons
        if (buttons == null || buttons.isEmpty()) return 0
        val count = buttons.size
        val defaultIdx = req.activeButton.coerceIn(0, count - 1)
        if (count == 1) return 0

        fun norm(s: String?): String = (s ?: "")
            .lowercase()
            .replace('á', 'a')
            .replace('é', 'e')
            .replace('í', 'i')
            .replace('ó', 'o')
            .replace('ú', 'u')
            .replace('ü', 'u')
            .trim()

        val prompt = "${norm(req.title)} ${norm(req.text)}"
        val isOnlineOrSigninPrompt =
            prompt.contains("xbox live") ||
                prompt.contains("iniciar sesion") ||
                prompt.contains("iniciado ninguna sesion") ||
                prompt.contains("sign in") ||
                prompt.contains("signed in") ||
                prompt.contains("sin conexion") ||
                prompt.contains("offline") ||
                prompt.contains("marcadores") ||
                prompt.contains("leaderboards")

        val isStorageOrSavePrompt =
            prompt.contains("almacenamiento") ||
                prompt.contains("storage") ||
                prompt.contains("guardar") ||
                prompt.contains("save") ||
                prompt.contains("continuar") ||
                prompt.contains("continue")

        if (isOnlineOrSigninPrompt || isStorageOrSavePrompt) {
            val positiveTokens = listOf(
                "continuar sin",
                "continue without",
                "jugar sin",
                "play offline",
                "si",
                "yes",
                "continuar",
                "continue",
                "aceptar",
                "ok",
                "vale",
            )
            val avoidTokens = listOf(
                "iniciar sesion",
                "sign in",
                "xbox live",
                "cancelar",
                "cancel",
                "salir",
                "exit",
            )
            for (token in positiveTokens) {
                val idx = buttons.indexOfFirst { raw ->
                    val b = norm(raw)
                    val matches = b == token || b.startsWith("$token ") || b.contains(token)
                    matches && avoidTokens.none { a -> b.contains(a) }
                }
                if (idx >= 0) return idx
            }
            // Si el juego pre-enfocó botón 1 ("No" / "Iniciar sesión") en un diálogo binario de Xbox Live,
            // elegir botón 0 ("Sí" / "Continuar").
            if (isOnlineOrSigninPrompt && count == 2 && defaultIdx == 1) {
                return 0
            }
        }
        return defaultIdx
    }

    private val msgBoxPoller = object : Runnable {
        override fun run() {
            if (!booted || stopping) return
            val emu = Emulator.get
            if (emu != null) {
                val req = runCatching { emu.msgbox_request() }.getOrNull()
                if (req != null && req.id != lastAnsweredMsgBoxId) {
                    lastAnsweredMsgBoxId = req.id
                    val chosen = chooseSmartMsgBoxButton(req)
                    val labels = req.buttons?.joinToString(", ") ?: ""
                    Log.i(
                        TAG,
                        "Auto-answering XamShowMessageBoxUI id=${req.id} title='${req.title}' " +
                            "buttons=[$labels] active=${req.activeButton} -> chosen=$chosen",
                    )
                    runCatching { emu.msgbox_submit(req.id, chosen) }
                }
            }
            if (booted && !stopping) {
                workerHandler.postDelayed(this, 150L)
            }
        }
    }

    private val metricsPoller = object : Runnable {
        override fun run() {
            if (!booted || stopping) return
            val target = clientReplyMessenger
            val emu = Emulator.get
            if (target != null && emu != null) {
                try {
                    val avgFps = runCatching { emu.average_fps() }.getOrDefault(0.0)
                    val instFps = runCatching { emu.instant_fps() }.getOrDefault(0.0)
                    val fps = if (avgFps > 0.1) avgFps else instFps
                    val frames = runCatching { emu.host_present_submission_count() }.getOrDefault(0L)
                    val gpuLabel = runCatching { emu.active_gpu_label() }.getOrDefault("") ?: ""
                    val driverId = runCatching { emu.active_driver_identity() }.getOrDefault("") ?: ""
                    val running = runCatching { emu.is_running() }.getOrDefault(false)
                    val msg = Message.obtain(null, MSG_METRICS_UPDATE).apply {
                        data = Bundle().apply {
                            putInt(KEY_FPS_X10, (fps * 10.0).toInt().coerceIn(0, 2400))
                            putInt(KEY_FRAME_COUNT, frames.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
                            putString(KEY_GPU_LABEL, gpuLabel)
                            putString(KEY_DRIVER_ID, driverId)
                            putBoolean(KEY_RUNNING, running)
                        }
                    }
                    target.send(msg)
                } catch (_: Throwable) {
                    // Client disconnected.
                }
            }
            if (booted && !stopping) {
                workerHandler.postDelayed(this, 500L)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        workerThread = HandlerThread("InutixX360Worker").apply { start() }
        workerHandler = object : Handler(workerThread.looper) {
            override fun handleMessage(msg: Message) {
                handleCommand(msg)
            }
        }
        messenger = Messenger(workerHandler)
        Log.i(TAG, "Service created pid=${Process.myPid()}")
    }

    override fun onBind(intent: Intent?): IBinder = messenger.binder

    override fun onDestroy() {
        Log.i(TAG, "Service destroyed pid=${Process.myPid()}")
        stopping = true
        workerHandler.removeCallbacksAndMessages(null)
        runCatching {
            Emulator.get?.msgbox_cancel_all()
            Emulator.get?.setup_surface(null)
            Emulator.get?.quit()
        }
        runCatching { activeSurface?.release() }
        activeSurface = null
        workerThread.quitSafely()
        super.onDestroy()
        // Asegura que el proceso :x360 libere 100% de RAM y estado estático de Xenia.
        Process.killProcess(Process.myPid())
    }

    private fun handleCommand(msg: Message) {
        val data = msg.data
        data.classLoader = Surface::class.java.classLoader
        when (msg.what) {
            MSG_START -> handleStart(data, msg.replyTo)
            MSG_STOP -> handleStop()
            MSG_INPUT_MASK -> handleInputMask(
                slot = data.getInt(KEY_SLOT, 0),
                mask = data.getInt(KEY_MASK, 0),
            )
            MSG_ANALOG -> handleAnalog(
                slot = data.getInt(KEY_SLOT, 0),
                lx = data.getInt(KEY_LX, 0),
                ly = data.getInt(KEY_LY, 0),
                rx = data.getInt(KEY_RX, 0),
                ry = data.getInt(KEY_RY, 0),
                lt = data.getInt(KEY_LT, -1),
                rt = data.getInt(KEY_RT, -1),
            )
            MSG_REBIND_SURFACE -> handleRebindSurface(data)
            MSG_SET_PAUSED -> handleSetPaused(data.getBoolean(KEY_BOOL, false))
            MSG_SET_MUTED -> handleSetMuted(data.getBoolean(KEY_BOOL, false))
            MSG_SET_PERF_TIER -> handleSetPerfTier(data.getString(KEY_PERF_MODE) ?: "auto")
            MSG_SAVE_STATE -> handleSaveState(data.getString(KEY_PATH) ?: "", msg.replyTo)
            MSG_LOAD_STATE -> handleLoadState(data.getString(KEY_PATH) ?: "", msg.replyTo)
            MSG_GET_METRICS -> handleGetMetrics(msg.replyTo)
        }
    }

    private fun storageRootDir(): File =
        File(filesDir, "inutix_x360").apply {
            mkdirs()
            File(this, "cache").mkdirs()
            File(this, "cache0").mkdirs()
            File(this, "cache1").mkdirs()
            File(this, "content").mkdirs()
            File(this, "logs").mkdirs()
        }

    private fun extractBundledDefaultConfig(storageRoot: File) {
        val dst = File(storageRoot, "default_config.toml")
        if (dst.exists() && dst.length() > 10_000L) return
        try {
            assets.open("xendroid/default_config.toml").use { input ->
                FileOutputStream(dst).use { out -> input.copyTo(out) }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "default_config.toml extract warning: ${t.message}")
        }
    }

    private fun detectAndExtractTurnipDriver(): String {
        val kgsl = File("/dev/kgsl-3d0")
        if (!kgsl.exists()) {
            Log.i(TAG, "Non-KGSL GPU detected -> using system Vulkan driver")
            return ""
        }
        cachedGpuName = runCatching { ProcessorInfo.gpu_get_physical_device_name_vk() }.getOrNull().orEmpty()
        Log.i(TAG, "Detected Vulkan GPU: '$cachedGpuName'")

        val lower = cachedGpuName.lowercase()
        val isAdreno = lower.contains("adreno") || lower.contains("turnip") || lower.isEmpty()
        if (!isAdreno) {
            Log.i(TAG, "Non-Adreno GPU '$cachedGpuName' -> using system Vulkan driver")
            return ""
        }

        // Adreno 8xx (Snapdragon 8 Elite / 8 Gen 4 / SM8750 / SM8850 — e.g. Adreno 840 Honor Win)
        // usa Mesa Turnip A8xx dedicada; Adreno 6xx/7xx (e.g. Adreno 730 Xiaomi 12 Pro) usa Banners-AIO.
        val isAdreno8xx = lower.contains("adreno (tm) 8") || lower.contains("adreno 8")
        val assetZip = if (isAdreno8xx) "xendroid/turnip_a8xx.zip" else "xendroid/turnip_aio.zip"
        val variantDir = if (isAdreno8xx) "turnip_a8xx_$TURNIP_VERSION_STAMP" else "turnip_aio_$TURNIP_VERSION_STAMP"

        // Debe residir en almacenamiento interno (ext4) para permitir carga dlopen/executable.
        val driverDir = File(File(applicationInfo.dataDir, "inutix_x360_driver"), variantDir).apply {
            mkdirs()
        }
        val targetSo = File(driverDir, "libvulkan_freedreno.so")
        if (targetSo.exists() && targetSo.length() > 1_000_000L) {
            targetSo.setReadable(true, false)
            targetSo.setExecutable(true, false)
            Log.i(TAG, "Using cached Mesa Turnip ($variantDir): ${targetSo.absolutePath}")
            return targetSo.absolutePath
        }

        return try {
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
                            Log.i(TAG, "Extracted Mesa Turnip ($assetZip) -> ${targetSo.absolutePath} (${targetSo.length()} bytes)")
                            break
                        }
                        entry = zis.nextEntry
                    }
                }
            }
            if (targetSo.exists() && targetSo.length() > 1_000_000L) targetSo.absolutePath else ""
        } catch (t: Throwable) {
            Log.e(TAG, "Turnip extraction failed ($assetZip): ${t.message}", t)
            ""
        }
    }

    private fun writeOptimizedConfig(
        storageRoot: File,
        perfMode: String,
        turnipPath: String,
        slot0Xuid: String,
    ) {
        val cfg = File(storageRoot, "xenia-canary.config.toml")
        // Resolución interna óptima por perfil (1x = 1280x720 estándar Xbox 360).
        val resScale = 1
        val midFrameDraws = when (perfMode) {
            "ultra_low", "performance" -> 1000
            else -> 1300
        }
        val escapedDriver = turnipPath.replace("\\", "\\\\").replace("\"", "\\\"")
        val content = buildString {
            appendLine("[APU]")
            appendLine("apu = \"aaudio\"")
            appendLine("apu_performance_hint = true")
            appendLine()
            appendLine("[Content]")
            appendLine("license_mask = 1")
            appendLine()
            appendLine("[Display]")
            appendLine("show_debug_overlay = false")
            appendLine("postprocess_antialiasing = \"\"")
            appendLine("postprocess_dither = false")
            appendLine()
            appendLine("[GPU]")
            appendLine("gpu = \"vulkan\"")
            appendLine("draw_resolution_scale_x = $resScale")
            appendLine("draw_resolution_scale_y = $resScale")
            appendLine("render_target_path = \"performance\"")
            appendLine("readback_resolve = \"uma\"")
            appendLine("clear_memory_page_state = false")
            appendLine("gpu_allow_invalid_fetch_constants = true")
            appendLine("vsync = false")
            appendLine("vulkan_mid_frame_submission_draws = $midFrameDraws")
            appendLine("framerate_limit = 0")
            appendLine()
            appendLine("[HID]")
            appendLine("hid = \"android\"")
            appendLine("input_press_latch = true")
            appendLine()
            appendLine("[Profiles]")
            appendLine("logged_profile_slot_0_xuid = \"${slot0Xuid.uppercase()}\"")
            appendLine()
            appendLine("[Storage]")
            appendLine("mount_scratch = false")
            appendLine()
            appendLine("[UI]")
            appendLine("headless = true")
            appendLine("android_message_box = true")
            appendLine("android_soft_keyboard = false")
            appendLine("android_disc_swap = false")
            appendLine("storage_selection_dialog = false")
            appendLine()
            appendLine("[Vulkan]")
            appendLine("vulkan_lib_path = \"$escapedDriver\"")
            appendLine("turnip_debug = \"sysmem\"")
            appendLine("vulkan_pipeline_creation_threads = 4")
            appendLine("vulkan_dynamic_pipeline_state = true")
            appendLine("vulkan_avoid_geometry_shaders = true")
            appendLine("vulkan_async_skip_draws = true")
            appendLine("vulkan_allow_present_mode_mailbox = true")
            appendLine("vulkan_allow_present_mode_fifo_relaxed = true")
            appendLine("vulkan_allow_present_mode_immediate = false")
            appendLine()
            appendLine("[Console]")
            // Xbox 360 XLanguage: 1=en, 2=ja, 3=de, 4=fr, 5=es
            appendLine("user_language = 5")
            appendLine("user_country = 103")
        }
        cfg.writeText(content)
    }

    private fun ensureDefaultGamerProfile(emu: Emulator, storageRoot: File): String {
        return try {
            val contentRoot = File(storageRoot, "content").apply { mkdirs() }
            val existing = runCatching { emu.list_profiles(contentRoot.absolutePath) }.getOrNull()
            if (existing != null && existing.isNotEmpty()) {
                val first = existing.first()
                // Asegura idioma Español (5) en perfiles creados previamente con lang=4 (Francés).
                if (first.language != 5 && !first.xuid.isNullOrBlank()) {
                    runCatching {
                        emu.rename_profile(
                            contentRoot.absolutePath,
                            first.xuid,
                            first.gamertag ?: "InutixPlayer",
                            5,
                            103,
                        )
                    }
                }
                val xuid = first.xuid.orEmpty().trim().uppercase()
                Log.i(TAG, "Using existing Xbox 360 profile xuid=$xuid gamertag=${first.gamertag}")
                xuid
            } else {
                // XLanguage: 5 = Español, XOnlineCountry: 103 = US/LATAM
                val xuid = runCatching {
                    emu.create_profile(contentRoot.absolutePath, "InutixPlayer", 5, 103)
                }.getOrNull().orEmpty().trim().uppercase()
                Log.i(TAG, "Created default Xbox 360 profile xuid=$xuid")
                xuid
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Profile bootstrap skipped: ${t.message}")
            ""
        }
    }

    @Suppress("DEPRECATION")
    private fun handleStart(data: Bundle, replyTo: Messenger?) {
        clientReplyMessenger = replyTo
        if (booted) {
            sendStartReply(replyTo, false, "already_booted_in_process")
            return
        }
        val romPath = data.getString(KEY_ROM_PATH).orEmpty()
        val perfMode = data.getString(KEY_PERF_MODE) ?: "auto"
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
            val storageRoot = storageRootDir()
            extractBundledDefaultConfig(storageRoot)
            chosenTurnipPath = detectAndExtractTurnipDriver()

            if (Emulator.get == null) {
                val resolvedSo = InutixCoreLocator.resolveCoreFile(this, "libe.so")
                if (resolvedSo != null && !InutixCoreLocator.isBundledInNativeDir(this, resolvedSo)) {
                    Emulator.load_library(resolvedSo.absolutePath)
                    Log.i(TAG, "libe.so loaded dynamically from ${resolvedSo.absolutePath}")
                } else {
                    Emulator.load_library()
                }
            }
            val emu = Emulator.get ?: throw IllegalStateException("Emulator.get is null after load_library")

            emu.setup_context(applicationContext)
            val slot0Xuid = ensureDefaultGamerProfile(emu, storageRoot)
            activeSlot0Xuid = slot0Xuid
            writeOptimizedConfig(storageRoot, perfMode, chosenTurnipPath, slot0Xuid)

            val launchArgs = mutableListOf(
                "--storage_root=${storageRoot.absolutePath}",
                "--gpu=vulkan",
                "--apu=aaudio",
                "--hid=android",
                "--input_press_latch=true",
                "--readback_resolve=uma",
                "--turnip_debug=sysmem",
                "--headless=true",
                "--storage_selection_dialog=false",
                "--android_message_box=true",
                "--android_soft_keyboard=false",
                "--android_disc_swap=false",
                "--show_debug_overlay=false",
                "--license_mask=1",
                "--user_language=5",
                "--user_country=103",
            )
            if (slot0Xuid.isNotEmpty()) {
                launchArgs.add("--logged_profile_slot_0_xuid=$slot0Xuid")
            }
            if (chosenTurnipPath.isNotEmpty()) {
                launchArgs.add("--vulkan_lib_path=$chosenTurnipPath")
            }

            emu.setup_game_path(romPath)
            emu.setup_launch_args(launchArgs.toTypedArray())

            activeSurface?.release()
            activeSurface = surface
            emu.setup_surface(surface)
            emu.change_surface(width, height)

            Log.i(
                TAG,
                "Booting Xendroid+ rom=$romPath size=${width}x$height gpu='$cachedGpuName' " +
                    "turnip='${chosenTurnipPath.ifEmpty { "system" }}' perf=$perfMode",
            )
            emu.boot()
            booted = true

            // Espera breve para detectar fallo temprano de Vulkan / driver custom.
            var earlyFailure: String? = null
            for (i in 0 until 20) {
                Thread.sleep(100L)
                val fail = runCatching { emu.boot_failure() }.getOrNull()
                if (!fail.isNullOrEmpty()) {
                    earlyFailure = fail
                    break
                }
                if (runCatching { emu.is_running() }.getOrDefault(false)) {
                    break
                }
            }

            if (earlyFailure != null) {
                Log.e(TAG, "Xendroid+ early boot failure: $earlyFailure")
                booted = false
                sendStartReply(replyTo, false, "x360_boot_failed:$earlyFailure")
                return
            }

            val activeGpu = runCatching { emu.active_gpu_label() }.getOrNull().orEmpty()
            val activeDriver = runCatching { emu.active_driver_identity() }.getOrNull().orEmpty()
            Log.i(TAG, "Xendroid+ boot launched OK! activeGpu='$activeGpu' driver='$activeDriver'")
            sendStartReply(replyTo, true, "")
            workerHandler.postDelayed(metricsPoller, 500L)
            workerHandler.postDelayed(msgBoxPoller, 250L)
        } catch (t: Throwable) {
            Log.e(TAG, "Xendroid+ start exception: ${t.message}", t)
            booted = false
            sendStartReply(replyTo, false, "x360_exception:${t.message ?: t.javaClass.simpleName}")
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

    private fun handleStop() {
        stopping = true
        workerHandler.removeCallbacks(metricsPoller)
        workerHandler.removeCallbacks(msgBoxPoller)
        val emu = Emulator.get
        if (booted && emu != null) {
            Log.i(TAG, "Stopping Xendroid+ session...")
            runCatching { emu.msgbox_cancel_all() }
            runCatching { emu.setup_surface(null) }
            runCatching { emu.quit() }
        }
        booted = false
        runCatching { activeSurface?.release() }
        activeSurface = null
        stopSelf()
        workerHandler.postDelayed({
            Process.killProcess(Process.myPid())
        }, 120L)
    }

    private fun handleInputMask(slot: Int, mask: Int) {
        if (!booted || stopping || slot !in 0..3) return
        val emu = Emulator.get ?: return
        val prev = lastMasks[slot]
        if (prev == mask) return
        lastMasks[slot] = mask

        if (slot > 0) {
            runCatching { emu.set_slot_connected(slot, true, "Controller ${slot + 1}") }
        }

        val changed = prev xor mask
        for (bit in RETRO_BIT_TO_XENDROID_KEY.indices) {
            val bitMask = 1 shl bit
            if ((changed and bitMask) != 0) {
                val pressed = (mask and bitMask) != 0
                val kc = RETRO_BIT_TO_XENDROID_KEY[bit]
                // Si el gatillo analógico físico está activo en este slot, no sobrescribir con digital.
                if (kc == 14 && analogTriggerHeld[slot * 2]) continue
                if (kc == 15 && analogTriggerHeld[slot * 2 + 1]) continue
                val value = when (kc) {
                    14, 15 -> if (pressed) 255 else 0 // LT / RT analog triggers
                    else -> KEY_VALUE_UNUSED
                }
                if (slot == 0) {
                    emu.key_event(kc, pressed, value)
                } else {
                    emu.key_event_slot(slot, kc, pressed, value)
                }
            }
        }
    }

    private fun emitAxis(emu: Emulator, slot: Int, negKc: Int, posKc: Int, value: Int) {
        val deadzone = 1600
        val clamped = value.coerceIn(-32768, 32767)
        val send = { kc: Int, pressed: Boolean, v: Int ->
            if (slot == 0) emu.key_event(kc, pressed, v)
            else emu.key_event_slot(slot, kc, pressed, v)
        }
        val mag = abs(clamped)
        if (mag < deadzone) {
            send(negKc, false, 0)
            send(posKc, false, 0)
            return
        }
        // Re-escala suavemente [deadzone..32767] -> [1..32767] para precisión fina.
        val scaledMag = (((mag - deadzone).toFloat() / (32767f - deadzone)) * 32767f)
            .toInt()
            .coerceIn(1, 32767)
        if (clamped < 0) {
            send(posKc, false, 0)
            send(negKc, true, -scaledMag)
        } else {
            send(negKc, false, 0)
            send(posKc, true, scaledMag)
        }
    }

    private fun handleAnalog(slot: Int, lx: Int, ly: Int, rx: Int, ry: Int, lt: Int, rt: Int) {
        if (!booted || stopping || slot !in 0..3) return
        val emu = Emulator.get ?: return
        if (slot > 0) {
            runCatching { emu.set_slot_connected(slot, true, "Controller ${slot + 1}") }
        }
        // En RetroPad Y+ es abajo; en XInput thumb_ly+ es arriba -> invertimos Y.
        val xLx = lx.coerceIn(-32768, 32767)
        val xLy = (-ly).coerceIn(-32768, 32767)
        val xRx = rx.coerceIn(-32768, 32767)
        val xRy = (-ry).coerceIn(-32768, 32767)

        if (xLx != lastLX[slot]) {
            lastLX[slot] = xLx
            emitAxis(emu, slot, KC_LTHUMB_LEFT, KC_LTHUMB_RIGHT, xLx)
        }
        if (xLy != lastLY[slot]) {
            lastLY[slot] = xLy
            emitAxis(emu, slot, KC_LTHUMB_DOWN, KC_LTHUMB_UP, xLy)
        }
        if (xRx != lastRX[slot]) {
            lastRX[slot] = xRx
            emitAxis(emu, slot, KC_RTHUMB_LEFT, KC_RTHUMB_RIGHT, xRx)
        }
        if (xRy != lastRY[slot]) {
            lastRY[slot] = xRy
            emitAxis(emu, slot, KC_RTHUMB_DOWN, KC_RTHUMB_UP, xRy)
        }
        // Gatillos analógicos reales 0..255 desde mandos físicos (Xbox Wireless Controller, etc.)
        if (lt >= 0) {
            val cLt = lt.coerceIn(0, 255)
            val active = cLt > 10
            analogTriggerHeld[slot * 2] = active
            val eff = if (active) cLt else if ((lastMasks[slot] and (1 shl 12)) != 0) 255 else 0
            if (eff != lastLT[slot]) {
                lastLT[slot] = eff
                if (slot == 0) emu.key_event(14, eff > 0, eff)
                else emu.key_event_slot(slot, 14, eff > 0, eff)
            }
        }
        if (rt >= 0) {
            val cRt = rt.coerceIn(0, 255)
            val active = cRt > 10
            analogTriggerHeld[slot * 2 + 1] = active
            val eff = if (active) cRt else if ((lastMasks[slot] and (1 shl 13)) != 0) 255 else 0
            if (eff != lastRT[slot]) {
                lastRT[slot] = eff
                if (slot == 0) emu.key_event(15, eff > 0, eff)
                else emu.key_event_slot(slot, 15, eff > 0, eff)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun handleRebindSurface(data: Bundle) {
        if (!booted || stopping) return
        val emu = Emulator.get ?: return
        val surface = data.getParcelable<Surface>(KEY_SURFACE)
        val width = data.getInt(KEY_WIDTH, 1280).coerceAtLeast(320)
        val height = data.getInt(KEY_HEIGHT, 720).coerceAtLeast(240)
        if (surface != null && surface.isValid) {
            activeSurface?.release()
            activeSurface = surface
            runCatching {
                emu.setup_surface(surface)
                emu.change_surface(width, height)
            }
        }
    }

    private fun handleSetPaused(paused: Boolean) {
        if (!booted || stopping) return
        val emu = Emulator.get ?: return
        runCatching {
            if (paused) emu.pause() else emu.resume()
        }
    }

    private fun handleSetMuted(muted: Boolean) {
        if (!booted || stopping) return
        val emu = Emulator.get ?: return
        runCatching {
            if (muted) {
                val cur = emu.audio_volume()
                if (cur > 0) savedVolume = cur
                emu.set_audio_volume(0)
            } else {
                emu.set_audio_volume(savedVolume.coerceIn(10, 100))
            }
        }
    }

    private fun handleSetPerfTier(tier: String) {
        if (!booted || stopping) return
        val emu = Emulator.get ?: return
        runCatching {
            when (tier) {
                "ultra_low", "performance" -> emu.set_smart_30fps_lock(true)
                else -> emu.set_smart_30fps_lock(false)
            }
        }
    }

    private fun handleSaveState(path: String, replyTo: Messenger?) {
        val emu = Emulator.get
        val ok = if (booted && emu != null && path.isNotEmpty()) {
            // Xendroid+ valida que el archivo esté dentro de storage_root.
            val target = ensurePathInsideStorageRoot(path)
            val rc = runCatching { emu.xsav_save_file(target.absolutePath) }.getOrDefault(-1)
            val success = rc == Emulator.XSAV_OK && target.exists() && target.length() > 0L
            if (success && target.absolutePath != path) {
                runCatching { target.copyTo(File(path), overwrite = true) }
            }
            Log.i(TAG, "xsav_save_file rc=$rc path=${target.absolutePath} ok=$success")
            success
        } else {
            false
        }
        sendStateReply(replyTo, ok)
    }

    private fun handleLoadState(path: String, replyTo: Messenger?) {
        val emu = Emulator.get
        val ok = if (booted && emu != null && path.isNotEmpty()) {
            val src = File(path)
            val target = ensurePathInsideStorageRoot(path)
            if (src.exists() && src.absolutePath != target.absolutePath) {
                runCatching { src.copyTo(target, overwrite = true) }
            }
            val rc = if (target.exists()) {
                runCatching { emu.xsav_restore_file(target.absolutePath) }.getOrDefault(-1)
            } else {
                -1
            }
            val success = rc == Emulator.XSAV_OK
            Log.i(TAG, "xsav_restore_file rc=$rc path=${target.absolutePath} ok=$success")
            success
        } else {
            false
        }
        sendStateReply(replyTo, ok)
    }

    private fun ensurePathInsideStorageRoot(rawPath: String): File {
        val root = storageRootDir().canonicalFile
        val candidate = File(rawPath)
        val canon = runCatching { candidate.canonicalFile }.getOrDefault(candidate)
        if (canon.path.startsWith(root.path + File.separator)) {
            canon.parentFile?.mkdirs()
            return canon
        }
        val statesDir = File(root, "savestates").apply { mkdirs() }
        val safeName = candidate.name.replace(Regex("[^a-zA-Z0-9._-]"), "_").ifEmpty { "slot.xsav" }
        return File(statesDir, safeName)
    }

    private fun sendStateReply(replyTo: Messenger?, ok: Boolean) {
        if (replyTo == null) return
        runCatching {
            val msg = Message.obtain(null, MSG_STATE_OP_RESULT).apply {
                data = Bundle().apply { putBoolean(KEY_OK, ok) }
            }
            replyTo.send(msg)
        }
    }

    private fun handleGetMetrics(replyTo: Messenger?) {
        val target = replyTo ?: clientReplyMessenger ?: return
        val emu = Emulator.get ?: return
        runCatching {
            val avgFps = runCatching { emu.average_fps() }.getOrDefault(0.0)
            val instFps = runCatching { emu.instant_fps() }.getOrDefault(0.0)
            val fps = if (avgFps > 0.1) avgFps else instFps
            val frames = runCatching { emu.host_present_submission_count() }.getOrDefault(0L)
            val msg = Message.obtain(null, MSG_METRICS_UPDATE).apply {
                data = Bundle().apply {
                    putInt(KEY_FPS_X10, (fps * 10.0).toInt().coerceIn(0, 2400))
                    putInt(KEY_FRAME_COUNT, frames.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
                    putString(KEY_GPU_LABEL, runCatching { emu.active_gpu_label() }.getOrDefault("") ?: "")
                    putString(KEY_DRIVER_ID, runCatching { emu.active_driver_identity() }.getOrDefault("") ?: "")
                    putBoolean(KEY_RUNNING, runCatching { emu.is_running() }.getOrDefault(false))
                }
            }
            target.send(msg)
        }
    }
}
