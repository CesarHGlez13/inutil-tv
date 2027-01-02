package dev.cesar.tubotv

import android.app.Activity
import android.app.ActivityManager
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.hardware.input.InputManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.OpenableColumns
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import androidx.annotation.Keep
import io.flutter.FlutterInjector
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.zip.ZipFile
import kotlin.math.abs
import kotlin.math.roundToInt

object InutixRetroNative {
    @Volatile
    private var loaded = false

    fun ensureLoaded(): Boolean {
        if (loaded) return true
        return try {
            System.loadLibrary("inutix_retro")
            loaded = true
            true
        } catch (_: Throwable) {
            false
        }
    }

    external fun nativeStart(
        corePath: String,
        romPath: String,
        systemDir: String,
        saveDir: String,
        sramPath: String,
        surface: Surface,
        perfMode: String,
    ): Boolean

    external fun nativeStop()
    external fun nativeSetInputMask(slot: Int, bitmask: Int)
    external fun nativeSetAnalog(slot: Int, lx: Int, ly: Int, rx: Int, ry: Int)
    external fun nativeSetControllerPortDevice(port: Int, device: Int)
    external fun nativeSupportsCheats(): Boolean
    external fun nativeCheatReset(): Boolean
    external fun nativeCheatSet(index: Int, enabled: Boolean, code: String): Boolean
    external fun nativeSetPointer(x: Int, y: Int, pressed: Boolean)
    external fun nativeSetCrtFilter(enabled: Boolean)
    external fun nativeSetPaused(paused: Boolean)
    external fun nativeSetMuted(muted: Boolean)
    external fun nativeReset()
    external fun nativeSaveStateFile(path: String): Boolean
    external fun nativeLoadStateFile(path: String): Boolean
    external fun nativeCaptureCompressedState(): ByteArray?
    external fun nativeApplyCompressedState(data: ByteArray, syncFrame: Int): Boolean
    external fun nativeStartRollback(
        localSlot: Int,
        playerCount: Int,
        inputDelay: Int,
        maxRollback: Int,
        initialFrame: Int,
        udpLocalPort: Int,
        peerHost: String?,
        peerPort: Int,
    ): Int

    external fun nativeStopRollback()
    external fun nativeSetRollbackPlayerCount(playerCount: Int)
    external fun nativeSetRollbackDelay(delayFrames: Int)
    external fun nativeFeedRollbackPacket(packet: ByteArray)
    external fun nativeDrainOutboundPackets(): ByteArray?
    external fun nativeGetMetrics(): IntArray
    external fun nativeRegisterPacketSink(sink: Any?)
    external fun nativeRebindSurface(surface: Surface)
    external fun nativeNotifyPeerSilent(slot: Int)
    external fun nativeRequestResync()
    external fun nativeSetUdpPeers(pubHost: String?, pubPort: Int, localHost: String?, localPort: Int)
    external fun nativeGetPublicUdpEndpoint(): String
    external fun nativeSetUdpRelay(host: String?, port: Int, token: Long)
    external fun nativeSetFastForwardSpeed(multiplier: Float)
    external fun nativeSetPerfTier(tier: String)
    external fun nativeSetPs2Mods(
        widescreen: Boolean,
        hdTextures: Boolean,
        drawDistance: Boolean,
        fastBoot: Boolean,
    )
    external fun nativeGetGlRenderer(): String
    external fun nativeCaptureFrameRgba(): ByteArray?
}

class InutixRetroPlugin(
    private val context: Context,
    private val textureRegistry: TextureRegistry,
    private val activitySupplier: () -> Activity? = { null },
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val CHANNEL = "inutix_arcade/native_retro"
        private const val PACKET_EVENT_CHANNEL = "inutix_arcade/native_retro_packets"
        internal const val REQ_PICK_PS2_BIOS = 0x77
        private const val MAX_PS2_BIOS_BYTES = 16L * 1024L * 1024L

        private val CONSOLE_CORES = mapOf(
            "wii" to "libretro_dolphin.so",
            "gc" to "libretro_dolphin.so",
            "dc" to "libretro_flycast.so",
            "saturn" to "libretro_yabasanshiro.so",
            "3ds" to "libretro_citra.so",
            "snes" to "libretro_snes9x.so",
            "nes" to "libretro_fceumm.so",
            "md" to "libretro_genesis_plus_gx.so",
            "gba" to "libretro_mgba.so",
            "gbc" to "libretro_gambatte.so",
            "gb" to "libretro_gambatte.so",
            "ps1" to "libretro_pcsx_rearmed.so",
            "ps2" to "libretro_pcsx2.so",
            "arcade" to "libretro_fbneo.so",
            "nds" to "libretro_melonds.so",
            "n64" to "libretro_parallel_n64.so",
            "psp" to "libretro_ppsspp.so",
            // Cores Vulkan arm64-v8a (presentador Vulkan nativo en inutix_vk_renderer.cpp).
            "xbox" to "libretro_xemu.so",
            "xbox360" to "libretro_xenia_edge.so",
            "wiiu" to "libretro_cemu.so",
        )

        private val ROM_EXTENSIONS = setOf(
            "sfc", "smc", "fig", "swc",
            "nes", "fds", "unf",
            "md", "gen", "smd", "bin", "sms", "gg",
            "gba", "gbc", "gb",
            "n64", "z64", "v64",
            "nds",
            "3ds", "cci", "cxi",
            "rvz", "wbfs", "ciso", "gcm",
            "cdi", "gdi",
            "xiso", "xex",
            "wua", "wud", "wux",
            "nsp", "xci",
            "chd", "pbp", "cso", "iso", "cue", "img",
        )

        fun register(
            messenger: BinaryMessenger,
            context: Context,
            textureRegistry: TextureRegistry,
            activitySupplier: () -> Activity? = { null },
        ): InutixRetroPlugin {
            val plugin = InutixRetroPlugin(context, textureRegistry, activitySupplier)
            val channel = MethodChannel(messenger, CHANNEL)
            plugin.methodChannel = channel
            channel.setMethodCallHandler(plugin)
            EventChannel(messenger, PACKET_EVENT_CHANNEL).setStreamHandler(plugin)
            return plugin
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var methodChannel: MethodChannel? = null
    @Volatile
    private var packetSink: EventChannel.EventSink? = null
    private var surfaceEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var activeSurface: Surface? = null
    private var lastConsoleId: String = "snes"
    private var lastPerfMode: String = "auto"

    private fun surfaceBufferSizeFor(consoleId: String, perfMode: String): Pair<Int, Int> {
        val dm = context.resources.displayMetrics
        val screenW = maxOf(dm.widthPixels, dm.heightPixels).coerceAtLeast(320)
        val screenH = minOf(dm.widthPixels, dm.heightPixels).coerceAtLeast(240)
        return when (consoleId) {
            "ps2" -> when (perfMode) {
                "ultra_low" -> minOf(480, screenW) to minOf(360, screenH)
                "performance" -> minOf(640, screenW) to minOf(480, screenH)
                "quality" -> minOf(1280, screenW) to minOf(720, screenH)
                else -> minOf(854, screenW) to minOf(480, screenH)
            }
            "wii", "gc" -> when (perfMode) {
                "ultra_low", "performance" -> minOf(640, screenW) to minOf(528, screenH)
                else -> minOf(854, screenW) to minOf(528, screenH)
            }
            "dc", "saturn" -> when (perfMode) {
                "ultra_low", "performance" -> minOf(640, screenW) to minOf(480, screenH)
                else -> minOf(960, screenW) to minOf(720, screenH)
            }
            "xbox", "xbox360", "wiiu" -> when (perfMode) {
                "ultra_low", "performance" -> minOf(960, screenW) to minOf(540, screenH)
                else -> minOf(1280, screenW) to minOf(720, screenH)
            }
            "3ds" -> minOf(800, screenW) to minOf(480, screenH)
            "psp" -> when (perfMode) {
                "performance" -> 480 to 272
                "quality" -> 1440 to 816
                else -> 960 to 544
            }
            "nds" -> 512 to 768
            else -> 960 to 720
        }
    }

    // ── Soporte nativo multi-mando Bluetooth/USB (1–4J) + Control Remoto Android TV ──
    @Volatile
    private var sessionActive: Boolean = false
    @Volatile
    private var captureHardwareInput: Boolean = true
    @Volatile
    private var swapAB: Boolean = false
    @Volatile
    private var analogDeadzone: Float = 0.16f
    @Volatile
    private var rollbackLocalSlot: Int = -1
    private val touchMasks = IntArray(4)
    private val hwKeyMasks = IntArray(4)
    private val hwHatMasks = IntArray(4)
    private val hwTriggerMasks = IntArray(4)
    private val deviceToSlot = linkedMapOf<Int, Int>()
    private var announcedGamepadConnected: Boolean = false
    private val inputManager: InputManager? by lazy {
        context.getSystemService(Context.INPUT_SERVICE) as? InputManager
    }
    private var deviceListenerRegistered: Boolean = false
    private val inputDeviceListener = object : InputManager.InputDeviceListener {
        override fun onInputDeviceAdded(deviceId: Int) {
            syncConnectedGamepads(notifyIfZero = false)
        }

        override fun onInputDeviceRemoved(deviceId: Int) {
            val removedSlot = deviceToSlot.remove(deviceId)
            if (removedSlot != null && removedSlot in 0..3) {
                hwKeyMasks[removedSlot] = 0
                hwHatMasks[removedSlot] = 0
                hwTriggerMasks[removedSlot] = 0
                pushMergedMask(removedSlot)
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetAnalog(removedSlot, 0, 0, 0, 0)
                }
            }
            syncConnectedGamepads(notifyIfZero = true)
        }

        override fun onInputDeviceChanged(deviceId: Int) {
            syncConnectedGamepads(notifyIfZero = true)
        }
    }

    private fun connectedGamepadIds(): List<Int> {
        val ids = InputDevice.getDeviceIds() ?: return emptyList()
        val out = mutableListOf<Int>()
        for (id in ids) {
            if (id <= 0) continue
            val dev = InputDevice.getDevice(id) ?: continue
            if (!dev.isVirtual && isGamepadSource(dev.sources)) {
                out.add(id)
            }
        }
        return out
    }

    private fun syncConnectedGamepads(notifyIfZero: Boolean) {
        val count = connectedGamepadIds().size
        if (count > 0) {
            if (!announcedGamepadConnected) {
                announcedGamepadConnected = true
                emitGamepadEvent("connected", count)
            }
        } else if (announcedGamepadConnected || notifyIfZero) {
            announcedGamepadConnected = false
            emitGamepadEvent("disconnected", 0)
        }
    }

    private fun registerInputDeviceListenerIfNeeded() {
        if (deviceListenerRegistered) return
        runCatching {
            inputManager?.registerInputDeviceListener(inputDeviceListener, mainHandler)
            deviceListenerRegistered = true
        }
    }

    private fun unregisterInputDeviceListener() {
        if (!deviceListenerRegistered) return
        runCatching {
            inputManager?.unregisterInputDeviceListener(inputDeviceListener)
        }
        deviceListenerRegistered = false
    }
    private val customHwKeyMap = mutableMapOf<Int, Int>() // Android keyCode -> Libretro bit (0..15)
    @Volatile
    private var pendingKeyCaptureResult: MethodChannel.Result? = null
    @Volatile
    private var pendingPs2BiosResult: MethodChannel.Result? = null

    private fun pushMergedMask(slot: Int) {
        if (slot !in 0..3) return
        val combined = touchMasks[slot] or hwKeyMasks[slot] or hwHatMasks[slot] or hwTriggerMasks[slot]
        if (InutixRetroNative.ensureLoaded()) {
            InutixRetroNative.nativeSetInputMask(slot, combined)
        }
    }

    private fun slotForDevice(deviceId: Int, isGamepad: Boolean): Int {
        if (rollbackLocalSlot in 0..3) return rollbackLocalSlot
        if (!isGamepad) return 0
        deviceToSlot[deviceId]?.let { return it }
        val next = deviceToSlot.size.coerceAtMost(3)
        deviceToSlot[deviceId] = next
        if (!announcedGamepadConnected) {
            announcedGamepadConnected = true
            emitGamepadEvent("connected", deviceToSlot.size)
        }
        return next
    }

    private fun emitGamepadEvent(type: String, count: Int = deviceToSlot.size) {
        mainHandler.post {
            try {
                methodChannel?.invokeMethod(
                    "onGamepadEvent",
                    mapOf("type" to type, "count" to count),
                )
            } catch (_: Throwable) {}
        }
    }

    private fun isGamepadSource(source: Int): Boolean {
        return (source and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD ||
            (source and InputDevice.SOURCE_JOYSTICK) == InputDevice.SOURCE_JOYSTICK
    }

    private fun keyCodeToRetroBit(keyCode: Int, isGamepad: Boolean): Int? {
        // Prioridad 1: remapeo personalizado por el usuario para mandos Bluetooth/USB
        customHwKeyMap[keyCode]?.let { return it }
        // Libretro bits: 0=B, 1=Y, 2=SELECT, 3=START, 4=UP, 5=DOWN, 6=LEFT, 7=RIGHT,
        // 8=A, 9=X, 10=L, 11=R, 12=L2, 13=R2, 14=L3, 15=R3
        val bitA = if (swapAB) 0 else 8
        val bitB = if (swapAB) 8 else 0
        val bitX = if (swapAB) 1 else 9
        val bitY = if (swapAB) 9 else 1
        return when (keyCode) {
            KeyEvent.KEYCODE_DPAD_UP -> 4
            KeyEvent.KEYCODE_DPAD_DOWN -> 5
            KeyEvent.KEYCODE_DPAD_LEFT -> 6
            KeyEvent.KEYCODE_DPAD_RIGHT -> 7
            KeyEvent.KEYCODE_BUTTON_A -> bitB
            KeyEvent.KEYCODE_BUTTON_B -> bitA
            KeyEvent.KEYCODE_BUTTON_X -> bitY
            KeyEvent.KEYCODE_BUTTON_Y -> bitX
            KeyEvent.KEYCODE_BUTTON_L1 -> 10
            KeyEvent.KEYCODE_BUTTON_R1 -> 11
            KeyEvent.KEYCODE_BUTTON_L2 -> 12
            KeyEvent.KEYCODE_BUTTON_R2 -> 13
            KeyEvent.KEYCODE_BUTTON_THUMBL -> 14
            KeyEvent.KEYCODE_BUTTON_THUMBR -> 15
            KeyEvent.KEYCODE_BUTTON_SELECT -> 2
            KeyEvent.KEYCODE_BUTTON_START -> 3
            KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER -> if (!isGamepad) 8 else null
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> 3
            else -> null
        }
    }

    fun handleHardwareKeyEvent(event: KeyEvent): Boolean {
        val captureRes = pendingKeyCaptureResult
        if (captureRes != null) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                val kc = event.keyCode
                if (kc != KeyEvent.KEYCODE_VOLUME_UP &&
                    kc != KeyEvent.KEYCODE_VOLUME_DOWN &&
                    kc != KeyEvent.KEYCODE_POWER
                ) {
                    pendingKeyCaptureResult = null
                    mainHandler.post {
                        try {
                            captureRes.success(
                                mapOf(
                                    "keyCode" to kc,
                                    "label" to KeyEvent.keyCodeToString(kc)
                                        .removePrefix("KEYCODE_")
                                        .removePrefix("BUTTON_"),
                                ),
                            )
                        } catch (_: Throwable) {}
                    }
                    return true
                }
            }
            return true
        }
        if (!sessionActive || !captureHardwareInput) return false
        val keyCode = event.keyCode
        // No robar volumen ni encendido ni Back del sistema
        if (keyCode == KeyEvent.KEYCODE_VOLUME_UP ||
            keyCode == KeyEvent.KEYCODE_VOLUME_DOWN ||
            keyCode == KeyEvent.KEYCODE_VOLUME_MUTE ||
            keyCode == KeyEvent.KEYCODE_POWER ||
            keyCode == KeyEvent.KEYCODE_HOME
        ) {
            return false
        }
        val isGamepad = isGamepadSource(event.source)
        // Botón Menú / Guía abre/cierra el menú HUD del emulador en TV y móvil
        if (keyCode == KeyEvent.KEYCODE_BUTTON_MODE || keyCode == KeyEvent.KEYCODE_MENU) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                emitGamepadEvent("menu_toggle")
            }
            return true
        }
        val bit = keyCodeToRetroBit(keyCode, isGamepad) ?: return false
        val slot = slotForDevice(event.deviceId, isGamepad)
        val down = event.action == KeyEvent.ACTION_DOWN
        val prev = hwKeyMasks[slot]
        val next = if (down) (prev or (1 shl bit)) else (prev and (1 shl bit).inv())
        if (next != prev) {
            hwKeyMasks[slot] = next
            pushMergedMask(slot)
            // Atajo universal de mando físico: SELECT + START simultáneos abre el menú HUD
            if (down && (next and ((1 shl 2) or (1 shl 3))) == ((1 shl 2) or (1 shl 3))) {
                hwKeyMasks[slot] = next and ((1 shl 2) or (1 shl 3)).inv()
                pushMergedMask(slot)
                emitGamepadEvent("menu_toggle")
            }
        }
        return true
    }

    fun handleGenericMotionEvent(event: MotionEvent): Boolean {
        if (!sessionActive || !captureHardwareInput) return false
        if (!isGamepadSource(event.source)) return false
        if (event.action != MotionEvent.ACTION_MOVE) return false
        val slot = slotForDevice(event.deviceId, true)
        val dz = analogDeadzone.coerceIn(0.05f, 0.45f)

        fun cleanAxis(v: Float): Float = if (abs(v) < dz) 0f else v.coerceIn(-1f, 1f)

        val lx = cleanAxis(event.getAxisValue(MotionEvent.AXIS_X))
        val ly = cleanAxis(event.getAxisValue(MotionEvent.AXIS_Y))
        val rx = cleanAxis(event.getAxisValue(MotionEvent.AXIS_Z))
        val ry = cleanAxis(event.getAxisValue(MotionEvent.AXIS_RZ))

        val hatX = event.getAxisValue(MotionEvent.AXIS_HAT_X)
        val hatY = event.getAxisValue(MotionEvent.AXIS_HAT_Y)
        var hatMask = 0
        if (hatX < -0.5f) hatMask = hatMask or (1 shl 6)
        if (hatX > 0.5f) hatMask = hatMask or (1 shl 7)
        if (hatY < -0.5f) hatMask = hatMask or (1 shl 4)
        if (hatY > 0.5f) hatMask = hatMask or (1 shl 5)
        // En consolas 2D o durante multijugador GGPO rollback (que sincroniza máscara digital),
        // el stick izquierdo también mueve el D-Pad para evitar controles muertos o desync en PS1/N64/PSP.
        if (rollbackLocalSlot >= 0 || lastConsoleId !in setOf("n64", "ps1", "psp", "ps2")) {
            if (lx < -0.45f) hatMask = hatMask or (1 shl 6)
            if (lx > 0.45f) hatMask = hatMask or (1 shl 7)
            if (ly < -0.45f) hatMask = hatMask or (1 shl 4)
            if (ly > 0.45f) hatMask = hatMask or (1 shl 5)
        }

        val lTrig = maxOf(
            event.getAxisValue(MotionEvent.AXIS_LTRIGGER),
            event.getAxisValue(MotionEvent.AXIS_BRAKE),
        )
        val rTrig = maxOf(
            event.getAxisValue(MotionEvent.AXIS_RTRIGGER),
            event.getAxisValue(MotionEvent.AXIS_GAS),
        )
        var trigMask = 0
        if (lTrig > 0.35f) trigMask = trigMask or (1 shl 12)
        if (rTrig > 0.35f) trigMask = trigMask or (1 shl 13)

        if (hatMask != hwHatMasks[slot] || trigMask != hwTriggerMasks[slot]) {
            hwHatMasks[slot] = hatMask
            hwTriggerMasks[slot] = trigMask
            pushMergedMask(slot)
        }

        if (InutixRetroNative.ensureLoaded()) {
            InutixRetroNative.nativeSetAnalog(
                slot,
                (lx * 32767f).roundToInt(),
                (ly * 32767f).roundToInt(),
                (rx * 32767f).roundToInt(),
                (ry * 32767f).roundToInt(),
            )
        }
        return true
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        packetSink = events
        if (InutixRetroNative.ensureLoaded()) {
            InutixRetroNative.nativeRegisterPacketSink(this)
        }
    }

    override fun onCancel(arguments: Any?) {
        packetSink = null
        if (InutixRetroNative.ensureLoaded()) {
            InutixRetroNative.nativeRegisterPacketSink(null)
        }
    }

    @Keep
    @Suppress("unused")
    fun onNativeRollbackPacket(packet: ByteArray) {
        if (packetSink == null) return
        mainHandler.post {
            try {
                packetSink?.success(packet)
            } catch (_: Throwable) {}
        }
    }

    private fun resolveCoreFile(consoleId: String): File? {
        val libName = CONSOLE_CORES[consoleId.lowercase()] ?: return null
        val dir = context.applicationInfo.nativeLibraryDir ?: return null
        val file = File(dir, libName)
        return if (file.exists() && file.canRead()) file else null
    }

    private fun detectDeviceIsTv(): Boolean {
        val uiModeMgr = context.getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        if (uiModeMgr?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) {
            return true
        }
        val uiModeType = context.resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK
        if (uiModeType == Configuration.UI_MODE_TYPE_TELEVISION) {
            return true
        }
        val pm = context.packageManager
        if (pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
            pm.hasSystemFeature("android.software.live_tv") ||
            pm.hasSystemFeature("android.hardware.hdmi.cec") ||
            pm.hasSystemFeature("amazon.hardware.fire_tv")
        ) {
            return true
        }
        if (!pm.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)) {
            return true
        }
        if (!pm.hasSystemFeature(PackageManager.FEATURE_TELEPHONY)) {
            val sig = listOf(
                Build.HARDWARE,
                Build.BOARD,
                Build.BRAND,
                Build.MODEL,
                Build.DEVICE,
                Build.PRODUCT,
                Build.MANUFACTURER,
            ).joinToString(" ").lowercase()
            val tvBoxTokens = listOf(
                "amlogic", "meson", "gxl", "g12a", "g12b", "sc2", "s905", "s912", "s922",
                "rk322", "rk3318", "rk3328", "rk3528", "rk356", "allwinner", "h616", "h618", "h313",
                "androidtv", "googletv", "chromecast", "sabrina", "boreal", "onn_4k", "onn 4k",
                "mibox", "mibx", "fire tv", "aft", "shield", "bravia", "hisense", "skyworth",
                "mecool", "tanix", "beelink", "h96", "x96", "mxq", "tx3", "tx6", "tvbox", "tv_box",
            )
            if (tvBoxTokens.any { sig.contains(it) }) {
                return true
            }
        }
        return false
    }

    private fun prepareRomPath(consoleId: String, rawRomPath: String): String {
        val src = File(rawRomPath)
        if (!src.exists()) return rawRomPath
        // Arcade (FBAlpha/FBNeo) requiere el archivo .zip intacto sin descomprimir
        if (consoleId.equals("arcade", ignoreCase = true)) return rawRomPath
        if (!src.name.lowercase().endsWith(".zip")) return rawRomPath

        val cacheRoot = File(context.cacheDir, "inutix_retro_roms")
        if (!cacheRoot.exists()) cacheRoot.mkdirs()

        val key = sha1Short("${src.absolutePath}:${src.length()}:${src.lastModified()}")
        val outDir = File(cacheRoot, key)
        if (outDir.exists()) {
            val existing = outDir.listFiles()?.firstOrNull { it.isFile && it.length() > 0 }
            if (existing != null) return existing.absolutePath
        }
        outDir.mkdirs()

        return try {
            ZipFile(src).use { zip ->
                val entries = zip.entries().toList().filter { !it.isDirectory && it.size > 0 }
                val picked = entries.firstOrNull { entry ->
                    val ext = entry.name.substringAfterLast('.', "").lowercase()
                    ext in ROM_EXTENSIONS
                } ?: entries.maxByOrNull { it.size }
                if (picked != null) {
                    val safeName = File(picked.name).name.replace(Regex("[^A-Za-z0-9._-]"), "_")
                    val dst = File(outDir, safeName)
                    zip.getInputStream(picked).use { input ->
                        dst.outputStream().use { output -> input.copyTo(output) }
                    }
                    dst.absolutePath
                } else {
                    rawRomPath
                }
            }
        } catch (_: Throwable) {
            rawRomPath
        }
    }

    private fun sha1Short(input: String): String {
        val bytes = MessageDigest.getInstance("SHA-1").digest(input.toByteArray())
        return bytes.take(8).joinToString("") { "%02x".format(it) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isCoreSupported" -> {
                val consoleId = call.argument<String>("consoleId") ?: ""
                val ok = InutixRetroNative.ensureLoaded() && resolveCoreFile(consoleId) != null
                result.success(ok)
            }
            "getCoreExists" -> {
                val consoleId = call.argument<String>("consoleId") ?: ""
                result.success(resolveCoreFile(consoleId) != null)
            }
            "getDeviceKind" -> {
                val isTv = detectDeviceIsTv()
                val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                val memInfo = ActivityManager.MemoryInfo()
                am?.getMemoryInfo(memInfo)
                val totalRamGb = memInfo.totalMem.toDouble() / (1024.0 * 1024.0 * 1024.0)
                val supportsVulkan = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                    context.packageManager.hasSystemFeature(PackageManager.FEATURE_VULKAN_HARDWARE_VERSION)
                result.success(
                    mapOf(
                        "isTv" to isTv,
                        "totalRamGb" to totalRamGb,
                        "supportsVulkan" to supportsVulkan,
                        "apiLevel" to Build.VERSION.SDK_INT,
                    ),
                )
            }
            "startSession" -> {
                val consoleId = call.argument<String>("consoleId") ?: ""
                val romPath = call.argument<String>("romPath") ?: ""
                val sramPath = call.argument<String>("sramPath") ?: ""
                val perfMode = (call.argument<String>("perfMode") ?: "auto").lowercase()

                if (!InutixRetroNative.ensureLoaded()) {
                    result.error("native_load_failed", "No se pudo cargar libinutix_retro.so", null)
                    return
                }
                val coreFile = resolveCoreFile(consoleId)
                if (coreFile == null) {
                    result.error("core_missing", "Núcleo nativo no disponible para $consoleId", null)
                    return
                }

                releaseSurface()
                lastConsoleId = consoleId.lowercase()
                lastPerfMode = perfMode
                val entry = textureRegistry.createSurfaceTexture()
                val (bufW, bufH) = surfaceBufferSizeFor(lastConsoleId, lastPerfMode)
                entry.surfaceTexture().setDefaultBufferSize(bufW, bufH)
                val surface = Surface(entry.surfaceTexture())
                surfaceEntry = entry
                activeSurface = surface

                val sysDir = File(context.filesDir, "retro_system").apply { mkdirs() }
                val saveDir = File(context.filesDir, "retro_saves").apply { mkdirs() }
                val preparedRom = prepareRomPath(consoleId, romPath)
                // En Maquinitas (FBNeo), asegurar que los BIOS (neogeo.zip, qsound.zip, pgm.zip)
                // existan tanto junto a la ROM como dentro de systemDir/fbneo/
                if (lastConsoleId == "arcade") {
                    val romDir = File(preparedRom).parentFile
                    val fbneoSys = File(sysDir, "fbneo").apply { mkdirs() }
                    val biosNames = listOf("neogeo.zip", "qsound.zip", "pgm.zip", "skns.zip", "ym2608.zip")
                    for (b in biosNames) {
                        val srcBios = romDir?.let { File(it, b) }
                        if (srcBios != null && srcBios.exists() && srcBios.length() > 1024) {
                            val dstBios = File(fbneoSys, b)
                            if (!dstBios.exists() || dstBios.length() != srcBios.length()) {
                                runCatching { srcBios.copyTo(dstBios, overwrite = true) }
                            }
                        }
                    }
                } else if (lastConsoleId == "ps1" || lastConsoleId == "nds" || lastConsoleId == "xbox") {
                    ensureBundledBiosFromAssets(sysDir, lastConsoleId)
                } else if (lastConsoleId == "ps2") {
                    // Preparar estructura esperada por PCSX2-Libretro / LRPS2 / PCEE2.
                    val ps2Sys = File(sysDir, "pcsx2").apply { mkdirs() }
                    val biosDir = File(ps2Sys, "bios").apply { mkdirs() }
                    val resDir = File(ps2Sys, "resources").apply { mkdirs() }
                    File(ps2Sys, "cheats").mkdirs()
                    File(ps2Sys, "memcards").mkdirs()
                    File(saveDir, "pcsx2/memcards").mkdirs()
                    File(saveDir, "pcsx2/sstates").mkdirs()
                    File(ps2Sys, "textures/SLUS-20946/replacements").mkdirs()
                    val romDir = File(preparedRom).parentFile
                    romDir?.listFiles()?.forEach { f ->
                        val lower = f.name.lowercase()
                        if (f.isFile && lower.startsWith("scph") && lower.endsWith(".bin") && f.length() > 1024) {
                            val dst = File(biosDir, f.name)
                            if (!dst.exists() || dst.length() != f.length()) {
                                runCatching { f.copyTo(dst, overwrite = true) }
                            }
                        } else if (f.isFile && f.name.equals("GameIndex.yaml", ignoreCase = true)) {
                            val dst = File(resDir, "GameIndex.yaml")
                            if (!dst.exists() || dst.length() != f.length()) {
                                runCatching { f.copyTo(dst, overwrite = true) }
                            }
                        }
                    }
                    ensureBundledBiosFromAssets(sysDir, "ps2")
                    // No arrancar en silencio si falta una BIOS PS2 válida (scph*.bin).
                    val hasPs2Bios = biosDir.listFiles()?.any { f ->
                        val lower = f.name.lowercase()
                        f.isFile && lower.startsWith("scph") && lower.endsWith(".bin") && f.length() > 1024
                    } == true
                    if (!hasPs2Bios) {
                        releaseSurface()
                        result.error(
                            "ps2_bios_missing",
                            "Falta la BIOS de PlayStation 2 (scph*.bin) en retro_system/pcsx2/bios/ o junto a la ROM.",
                            null,
                        )
                        return
                    }
                } else if (lastConsoleId == "wiiu") {
                    // Cemu libretro usa `system/Cemu/` (mayúscula exacta en Android) y `saves/Cemu/mlc01/`.
                    // `otp.bin` (1024 B) y `seeprom.bin` (512 B) solo aplican a modo online; no crear dummies.
                    // `keys.txt` / `*.key` solo aplican a imágenes cifradas (.wud/.wux), no a .wua.
                    val cemuSys = File(sysDir, "Cemu").apply { mkdirs() }
                    File(cemuSys, "graphicPacks").mkdirs()
                    File(cemuSys, "shaderCache").mkdirs()
                    File(saveDir, "Cemu/mlc01").mkdirs()
                    val romDir = File(preparedRom).parentFile
                    romDir?.listFiles()?.forEach { f ->
                        val lower = f.name.lowercase()
                        val copyKey = lower == "keys.txt" || lower.endsWith(".key")
                        val copyOnlineBin = (lower == "otp.bin" && f.length() == 1024L) ||
                            (lower == "seeprom.bin" && f.length() == 512L)
                        if (f.isFile && (copyKey || copyOnlineBin)) {
                            val dst = File(cemuSys, f.name)
                            if (!dst.exists() || dst.length() != f.length()) {
                                runCatching { f.copyTo(dst, overwrite = true) }
                            }
                        }
                    }
                }

                val started = InutixRetroNative.nativeStart(
                    coreFile.absolutePath,
                    preparedRom,
                    sysDir.absolutePath,
                    saveDir.absolutePath,
                    sramPath,
                    surface,
                    lastPerfMode,
                )
                if (!started) {
                    releaseSurface()
                    result.error("boot_failed", "No se pudo arrancar el núcleo nativo $consoleId", null)
                    return
                }
                if ((lastConsoleId == "ps2" || lastConsoleId == "xbox" || lastConsoleId == "xbox360" || lastConsoleId == "wiiu") &&
                    InutixRetroNative.ensureLoaded()
                ) {
                    // DualShock / Xbox / GamePad analógico (RETRO_DEVICE_ANALOG = 5): stick izq. + der.
                    InutixRetroNative.nativeSetControllerPortDevice(0, 5)
                    InutixRetroNative.nativeSetControllerPortDevice(1, 5)
                }
                sessionActive = true
                captureHardwareInput = true
                rollbackLocalSlot = -1
                announcedGamepadConnected = false
                deviceToSlot.clear()
                touchMasks.fill(0)
                hwKeyMasks.fill(0)
                hwHatMasks.fill(0)
                hwTriggerMasks.fill(0)
                registerInputDeviceListenerIfNeeded()
                val initialGamepads = connectedGamepadIds().size
                if (initialGamepads > 0) {
                    announcedGamepadConnected = true
                    emitGamepadEvent("connected", initialGamepads)
                }
                val metrics = InutixRetroNative.nativeGetMetrics()
                result.success(
                    mapOf(
                        "textureId" to entry.id(),
                        "width" to (metrics.getOrNull(1) ?: 256),
                        "height" to (metrics.getOrNull(2) ?: 224),
                        "coreFile" to coreFile.name,
                        "rollbackReady" to true,
                        "connectedGamepads" to initialGamepads,
                    ),
                )
            }
            "stopSession" -> {
                sessionActive = false
                captureHardwareInput = false
                rollbackLocalSlot = -1
                announcedGamepadConnected = false
                unregisterInputDeviceListener()
                deviceToSlot.clear()
                touchMasks.fill(0)
                hwKeyMasks.fill(0)
                hwHatMasks.fill(0)
                hwTriggerMasks.fill(0)
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeStop()
                }
                releaseSurface()
                result.success(true)
            }
            "getConnectedGamepads" -> {
                result.success(connectedGamepadIds().size)
            }
            "setInputMask" -> {
                val slot = call.argument<Int>("slot") ?: 0
                val mask = call.argument<Int>("mask") ?: 0
                if (slot in 0..3) {
                    touchMasks[slot] = mask
                    pushMergedMask(slot)
                } else if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetInputMask(slot, mask)
                }
                result.success(true)
            }
            "setGamepadConfig" -> {
                call.argument<Boolean>("swapAB")?.let { swapAB = it }
                call.argument<Double>("deadzone")?.let { analogDeadzone = it.toFloat().coerceIn(0.05f, 0.45f) }
                call.argument<Boolean>("captureInput")?.let {
                    captureHardwareInput = it
                    if (!it) {
                        hwKeyMasks.fill(0)
                        hwHatMasks.fill(0)
                        hwTriggerMasks.fill(0)
                        for (s in 0..3) pushMergedMask(s)
                    }
                }
                result.success(true)
            }
            "setHardwareKeyMap" -> {
                val raw = call.argument<Map<*, *>>("map")
                customHwKeyMap.clear()
                if (raw != null) {
                    for ((k, v) in raw) {
                        val kc = (k as? Number)?.toInt() ?: k.toString().toIntOrNull()
                        val bit = (v as? Number)?.toInt() ?: v.toString().toIntOrNull()
                        if (kc != null && bit != null && bit in 0..15) {
                            customHwKeyMap[kc] = bit
                        }
                    }
                }
                result.success(true)
            }
            "captureNextHardwareKey" -> {
                pendingKeyCaptureResult?.let { prev ->
                    runCatching { prev.success(null) }
                }
                pendingKeyCaptureResult = result
            }
            "cancelHardwareKeyCapture" -> {
                pendingKeyCaptureResult?.let { prev ->
                    runCatching { prev.success(null) }
                }
                pendingKeyCaptureResult = null
                result.success(true)
            }
            "setFastForwardSpeed" -> {
                val mult = (call.argument<Number>("multiplier")?.toFloat()) ?: 2.0f
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetFastForwardSpeed(mult)
                }
                result.success(true)
            }
            "setPerfTier" -> {
                val tier = (call.argument<String>("tier") ?: "auto").lowercase()
                lastPerfMode = tier
                val (bufW, bufH) = surfaceBufferSizeFor(lastConsoleId, tier)
                runCatching { surfaceEntry?.surfaceTexture()?.setDefaultBufferSize(bufW, bufH) }
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetPerfTier(tier)
                }
                result.success(true)
            }
            "setPs2Mods" -> {
                val widescreen = call.argument<Boolean>("widescreen") ?: true
                val hdTextures = call.argument<Boolean>("hdTextures") ?: false
                val drawDistance = call.argument<Boolean>("drawDistance") ?: false
                val fastBoot = call.argument<Boolean>("fastBoot") ?: true
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetPs2Mods(
                        widescreen,
                        hdTextures,
                        drawDistance,
                        fastBoot,
                    )
                }
                result.success(true)
            }
            "pickPs2Bios" -> {
                pendingPs2BiosResult?.success(null)
                pendingPs2BiosResult = null
                val activity = activitySupplier()
                if (activity == null) {
                    result.error(
                        "no_activity",
                        "No hay una actividad activa para abrir el selector de archivos.",
                        null,
                    )
                    return
                }
                try {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        // Los archivos .bin no tienen un MIME uniforme en Android OEM.
                        type = "*/*"
                    }
                    pendingPs2BiosResult = result
                    @Suppress("DEPRECATION")
                    activity.startActivityForResult(intent, REQ_PICK_PS2_BIOS)
                } catch (t: Throwable) {
                    pendingPs2BiosResult = null
                    result.error(
                        "picker_failed",
                        t.message ?: "No se pudo abrir el selector de archivos.",
                        null,
                    )
                }
            }
            "getDeviceTier" -> {
                val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                val memInfo = ActivityManager.MemoryInfo()
                am?.getMemoryInfo(memInfo)
                val totalRamMb = (memInfo.totalMem / (1024L * 1024L)).toInt()
                val cpuCores = Runtime.getRuntime().availableProcessors()
                val bm = context.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
                val batteryPct = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
                val thermalStatus = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                    runCatching { pm?.currentThermalStatus ?: 0 }.getOrDefault(0)
                } else {
                    0
                }
                val isThermalThrottled = thermalStatus >= 3
                val glRenderer = if (InutixRetroNative.ensureLoaded()) {
                    runCatching { InutixRetroNative.nativeGetGlRenderer() }.getOrDefault("")
                } else {
                    ""
                }
                val gpuLower = glRenderer.lowercase()
                val isHighGpu = gpuLower.isEmpty() ||
                    Regex("mali-g7|mali-g61|immortalis|adreno\\s*[678]|dimensity|snapdragon\\s*8")
                        .containsMatchIn(gpuLower)
                val (tier, baseRecommended) = when {
                    totalRamMb >= 7500 && isHighGpu && cpuCores >= 6 -> "high" to "quality"
                    totalRamMb >= 3800 -> "mid" to "auto"
                    else -> "low" to "performance"
                }
                val lowBattery = batteryPct in 1..19
                val recommended = if (lowBattery || isThermalThrottled) "performance" else baseRecommended
                val ps2Recommended = if (lowBattery || isThermalThrottled || tier != "high") {
                    "performance"
                } else {
                    "auto"
                }
                result.success(
                    mapOf(
                        "tier" to tier,
                        "totalRamMb" to totalRamMb,
                        "cpuCores" to cpuCores,
                        "glRenderer" to glRenderer,
                        "batteryPct" to batteryPct,
                        "thermalStatus" to thermalStatus,
                        "isThermalThrottled" to isThermalThrottled,
                        "recommendedPerfMode" to recommended,
                        "ps2RecommendedPerfMode" to ps2Recommended,
                    ),
                )
            }
            "setAnalog" -> {
                val slot = (call.argument<Int>("slot") ?: 0).coerceIn(0, 3)
                val lx = (call.argument<Int>("lx") ?: 0).coerceIn(-32767, 32767)
                val ly = (call.argument<Int>("ly") ?: 0).coerceIn(-32767, 32767)
                val rx = (call.argument<Int>("rx") ?: 0).coerceIn(-32767, 32767)
                val ry = (call.argument<Int>("ry") ?: 0).coerceIn(-32767, 32767)
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetAnalog(slot, lx, ly, rx, ry)
                }
                result.success(true)
            }
            "setControllerPortDevice" -> {
                val port = (call.argument<Int>("port") ?: 0).coerceIn(0, 3)
                val device = call.argument<Int>("device") ?: 5 // RETRO_DEVICE_ANALOG
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetControllerPortDevice(port, device)
                }
                result.success(true)
            }
            "supportsCheats" -> {
                val ok = InutixRetroNative.ensureLoaded() && InutixRetroNative.nativeSupportsCheats()
                result.success(ok)
            }
            "resetCheats" -> {
                val ok = InutixRetroNative.ensureLoaded() && InutixRetroNative.nativeCheatReset()
                result.success(ok)
            }
            "setCheat" -> {
                val index = (call.argument<Int>("index") ?: 0).coerceAtLeast(0)
                val enabled = call.argument<Boolean>("enabled") ?: false
                val code = call.argument<String>("code") ?: ""
                val ok = InutixRetroNative.ensureLoaded() &&
                    InutixRetroNative.nativeCheatSet(index, enabled, code)
                result.success(ok)
            }
            "setPointer" -> {
                val x = call.argument<Int>("x") ?: 0
                val y = call.argument<Int>("y") ?: 0
                val pressed = call.argument<Boolean>("pressed") ?: false
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetPointer(x, y, pressed)
                }
                result.success(true)
            }
            "setCrtFilter" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetCrtFilter(enabled)
                }
                result.success(true)
            }
            "setPaused" -> {
                val paused = call.argument<Boolean>("paused") ?: false
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetPaused(paused)
                }
                result.success(true)
            }
            "setMuted" -> {
                val muted = call.argument<Boolean>("muted") ?: false
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetMuted(muted)
                }
                result.success(true)
            }
            "reset" -> {
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeReset()
                }
                result.success(true)
            }
            "saveState" -> {
                val path = call.argument<String>("path") ?: ""
                val ok = InutixRetroNative.ensureLoaded() && InutixRetroNative.nativeSaveStateFile(path)
                if (ok && path.isNotEmpty()) {
                    try {
                        val raw = InutixRetroNative.nativeCaptureFrameRgba()
                        if (raw != null && raw.size > 8) {
                            val hdr = ByteBuffer.wrap(raw, 0, 8).order(ByteOrder.LITTLE_ENDIAN)
                            val w = hdr.int
                            val h = hdr.int
                            if (w in 16..1024 && h in 16..1024 && raw.size >= 8 + w * h * 4) {
                                val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                                bmp.copyPixelsFromBuffer(ByteBuffer.wrap(raw, 8, w * h * 4))
                                FileOutputStream("$path.jpg").use { fos ->
                                    bmp.compress(Bitmap.CompressFormat.JPEG, 80, fos)
                                }
                                bmp.recycle()
                            }
                        }
                    } catch (_: Throwable) {
                    }
                }
                result.success(ok)
            }
            "loadState" -> {
                val path = call.argument<String>("path") ?: ""
                val ok = InutixRetroNative.ensureLoaded() && InutixRetroNative.nativeLoadStateFile(path)
                result.success(ok)
            }
            "captureCompressedState" -> {
                val bytes = if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeCaptureCompressedState()
                } else {
                    null
                }
                result.success(bytes)
            }
            "applyCompressedState" -> {
                val bytes = call.argument<ByteArray>("data")
                val syncFrame = call.argument<Int>("syncFrame") ?: 0
                val ok = bytes != null &&
                    InutixRetroNative.ensureLoaded() &&
                    InutixRetroNative.nativeApplyCompressedState(bytes, syncFrame)
                result.success(ok)
            }
            "startRollback" -> {
                val localSlot = call.argument<Int>("localSlot") ?: 0
                val playerCount = call.argument<Int>("playerCount") ?: 2
                val inputDelay = call.argument<Int>("inputDelay") ?: 1
                val maxRollback = call.argument<Int>("maxRollback") ?: 8
                val initialFrame = call.argument<Int>("initialFrame") ?: 0
                val udpLocalPort = call.argument<Int>("udpLocalPort") ?: 0
                val peerHost = call.argument<String>("peerHost")
                val peerPort = call.argument<Int>("peerPort") ?: 0
                rollbackLocalSlot = localSlot.coerceIn(0, 3)
                val boundPort = if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeStartRollback(
                        localSlot,
                        playerCount,
                        inputDelay,
                        maxRollback,
                        initialFrame,
                        udpLocalPort,
                        peerHost,
                        peerPort,
                    )
                } else {
                    0
                }
                result.success(boundPort)
            }
            "setRollbackPlayerCount" -> {
                val playerCount = call.argument<Int>("playerCount") ?: 2
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetRollbackPlayerCount(playerCount)
                }
                result.success(true)
            }
            "stopRollback" -> {
                rollbackLocalSlot = -1
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeStopRollback()
                }
                result.success(true)
            }
            "setRollbackDelay" -> {
                val delayFrames = call.argument<Int>("delayFrames") ?: 1
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetRollbackDelay(delayFrames)
                }
                result.success(true)
            }
            "feedRollbackPacket" -> {
                val pkt = call.argument<ByteArray>("packet")
                if (pkt != null && InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeFeedRollbackPacket(pkt)
                }
                result.success(true)
            }
            "drainOutboundPacket" -> {
                val pkt = if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeDrainOutboundPackets()
                } else {
                    null
                }
                result.success(pkt)
            }
            "notifyPeerSilent" -> {
                val slot = call.argument<Int>("slot") ?: 1
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeNotifyPeerSilent(slot)
                }
                result.success(true)
            }
            "requestResync" -> {
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeRequestResync()
                }
                result.success(true)
            }
            "setUdpPeers" -> {
                val pubHost = call.argument<String>("pubHost") ?: ""
                val pubPort = call.argument<Int>("pubPort") ?: 0
                val localHost = call.argument<String>("localHost") ?: ""
                val localPort = call.argument<Int>("localPort") ?: 0
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetUdpPeers(pubHost, pubPort, localHost, localPort)
                }
                result.success(true)
            }
            "getPublicUdpEndpoint" -> {
                val ep = if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeGetPublicUdpEndpoint()
                } else {
                    ""
                }
                result.success(ep)
            }
            "setUdpRelay" -> {
                val host = call.argument<String>("host") ?: ""
                val port = call.argument<Int>("port") ?: 0
                val token = (call.argument<Number>("token")?.toLong()) ?: 0L
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetUdpRelay(host, port, token)
                }
                result.success(true)
            }
            "rebindSurface" -> {
                if (!InutixRetroNative.ensureLoaded()) {
                    result.success(null)
                    return
                }
                val oldSurface = activeSurface
                val oldEntry = surfaceEntry
                val entry = textureRegistry.createSurfaceTexture()
                val (bufW, bufH) = surfaceBufferSizeFor(lastConsoleId, lastPerfMode)
                entry.surfaceTexture().setDefaultBufferSize(bufW, bufH)
                val surface = Surface(entry.surfaceTexture())
                surfaceEntry = entry
                activeSurface = surface
                InutixRetroNative.nativeRebindSurface(surface)
                mainHandler.postDelayed({
                    try { oldSurface?.release() } catch (_: Throwable) {}
                    try { oldEntry?.release() } catch (_: Throwable) {}
                }, 250L)
                result.success(entry.id())
            }
            "getMetrics" -> {
                val m = if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeGetMetrics()
                } else {
                    IntArray(15)
                }
                val flags = m.getOrNull(11) ?: 0
                result.success(
                    mapOf(
                        "fps" to (m.getOrNull(0) ?: 0),
                        "width" to (m.getOrNull(1) ?: 256),
                        "height" to (m.getOrNull(2) ?: 224),
                        "rollbackActive" to ((m.getOrNull(3) ?: 0) == 1),
                        "currentFrame" to (m.getOrNull(4) ?: 0),
                        "confirmedFrame" to (m.getOrNull(5) ?: 0),
                        "frameAdvantage" to (m.getOrNull(6) ?: 0),
                        "pingMs" to (m.getOrNull(7) ?: 0),
                        "rollbackCount" to (m.getOrNull(8) ?: 0),
                        "maxRollbackDepth" to (m.getOrNull(9) ?: 0),
                        "desyncCount" to (m.getOrNull(10) ?: 0),
                        "udpDirect" to ((flags and 1) != 0),
                        "needsResync" to ((flags and 2) != 0),
                        "peerStalled" to ((flags and 4) != 0),
                        "jitterMs" to (m.getOrNull(12) ?: 0),
                        "inputDelay" to (m.getOrNull(13) ?: 1),
                        "surfaceLost" to ((m.getOrNull(14) ?: 0) == 1),
                    ),
                )
            }
            "getInstalledExternalEmulator" -> {
                val consoleId = (call.argument<String>("consoleId") ?: "").lowercase()
                result.success(findInstalledExternalEmulator(consoleId))
            }
            "launchExternalEmulator" -> {
                val consoleId = (call.argument<String>("consoleId") ?: "").lowercase()
                val pkg = findInstalledExternalEmulator(consoleId)
                if (pkg == null) {
                    result.success(mapOf("launched" to false, "installed" to false, "package" to ""))
                } else {
                    val launchIntent = context.packageManager.getLaunchIntentForPackage(pkg)
                    if (launchIntent != null) {
                        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        val startedOk = runCatching {
                            context.startActivity(launchIntent)
                            true
                        }.getOrDefault(false)
                        result.success(mapOf("launched" to startedOk, "installed" to true, "package" to pkg))
                    } else {
                        result.success(mapOf("launched" to false, "installed" to true, "package" to pkg))
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun findInstalledExternalEmulator(consoleId: String): String? {
        if (consoleId != "switch") return null
        val candidates = listOf(
            "dev.eden.eden_emulator",
            "org.citron.citron_emu",
            "org.sudachi.sudachi_emu",
            "org.yuzu.yuzu_emu",
            "org.yuzu.yuzu_emu.ea",
            "org.kenjinx.android",
            "skyline.emu",
            "org.stratoemu.strato",
        )
        val pm = context.packageManager
        for (pkg in candidates) {
            val found = runCatching {
                pm.getLaunchIntentForPackage(pkg) != null
            }.getOrDefault(false)
            if (found) return pkg
        }
        return null
    }

    /** `MainActivity` reenvía aquí el resultado de `ACTION_OPEN_DOCUMENT`
     * (`REQ_PICK_PS2_BIOS`). Copia la BIOS `scph*.bin` seleccionada a un
     * directorio temporal en caché y devuelve su ruta a Dart para validarla e
     * instalarla con `ArcadeCatalogService.ensurePs2BiosIfNeeded`. */
    internal fun onPs2BiosPicked(resultCode: Int, data: Intent?) {
        val result = pendingPs2BiosResult ?: return
        pendingPs2BiosResult = null
        val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (uri == null) {
            result.success(null)
            return
        }
        Thread {
            var outFile: File? = null
            try {
                val rawName = resolveDocumentDisplayName(uri)
                val safeName = rawName.replace('\\', '/').substringAfterLast('/').trim()
                    .ifEmpty { "bios.bin" }
                val lower = safeName.lowercase()
                if (!lower.startsWith("scph") || !lower.endsWith(".bin")) {
                    mainHandler.post {
                        result.error(
                            "invalid_bios",
                            "El archivo seleccionado ($safeName) no es una BIOS de PS2 válida (scph*.bin).",
                            null,
                        )
                    }
                    return@Thread
                }
                val importDir = File(context.cacheDir, "ps2_bios_import").apply {
                    mkdirs()
                    listFiles()?.forEach { runCatching { it.delete() } }
                }
                val target = File(importDir, safeName)
                outFile = target
                val input = context.contentResolver.openInputStream(uri)
                    ?: throw IllegalStateException("No se pudo abrir el archivo seleccionado.")
                var totalBytes = 0L
                input.use { src ->
                    FileOutputStream(target).use { dst ->
                        val buf = ByteArray(64 * 1024)
                        while (true) {
                            val read = src.read(buf)
                            if (read <= 0) break
                            totalBytes += read
                            if (totalBytes > MAX_PS2_BIOS_BYTES) {
                                throw IllegalStateException(
                                    "El archivo seleccionado supera el tamaño máximo esperado para una BIOS de PS2 (16 MB).",
                                )
                            }
                            dst.write(buf, 0, read)
                        }
                    }
                }
                if (totalBytes <= 1024L) {
                    runCatching { target.delete() }
                    mainHandler.post {
                        result.error(
                            "invalid_bios",
                            "El archivo seleccionado ($safeName) está vacío o es demasiado pequeño.",
                            null,
                        )
                    }
                    return@Thread
                }
                val absPath = target.absolutePath
                mainHandler.post { result.success(absPath) }
            } catch (t: Throwable) {
                outFile?.let { runCatching { it.delete() } }
                mainHandler.post {
                    result.error(
                        "picker_failed",
                        t.message ?: "No se pudo copiar la BIOS seleccionada.",
                        null,
                    )
                }
            }
        }.start()
    }

    private fun resolveDocumentDisplayName(uri: Uri): String {
        runCatching {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val name = cursor.getString(idx)
                        if (!name.isNullOrBlank()) return name
                    }
                }
            }
        }
        return uri.lastPathSegment?.substringAfterLast(':')?.substringAfterLast('/')
            ?: "bios.bin"
    }

    /** Extrae de forma atómica (`.tmp -> rename`) las BIOS incluidas en `assets/bios/`
     * para `ps2`, `ps1` y `nds`. Nunca sobrescribe una BIOS válida del usuario (>1 KB). */
    private fun ensureBundledBiosFromAssets(sysDir: File, consoleId: String) {
        when (consoleId.lowercase()) {
            "ps2" -> {
                val biosDir = File(sysDir, "pcsx2/bios").apply { mkdirs() }
                val hasValid = biosDir.listFiles()?.any { f ->
                    val lower = f.name.lowercase()
                    f.isFile && lower.startsWith("scph") && lower.endsWith(".bin") && f.length() > 1024
                } == true
                if (!hasValid) {
                    extractAssetAtomically("assets/bios/scph30001r.bin", File(biosDir, "scph30001r.bin"))
                }
            }
            "ps1" -> {
                val hasValid = sysDir.listFiles()?.any { f ->
                    val lower = f.name.lowercase()
                    f.isFile && lower.startsWith("scph") && lower.endsWith(".bin") && f.length() > 1024
                } == true
                if (!hasValid) {
                    extractAssetAtomically("assets/bios/scph1001.bin", File(sysDir, "scph1001.bin"))
                }
            }
            "nds" -> {
                for (name in listOf("bios7.bin", "bios9.bin", "firmware.bin")) {
                    val dst = File(sysDir, name)
                    if (!dst.exists() || dst.length() <= 1024L) {
                        extractAssetAtomically("assets/bios/$name", dst)
                    }
                }
            }
            "xbox" -> {
                val xemuDir = File(sysDir, "xemu").apply { mkdirs() }
                val mcpx = File(xemuDir, "mcpx_1.0.bin")
                if (!mcpx.exists() || mcpx.length() < 512L) {
                    extractAssetAtomically("assets/bios/xemu/mcpx_1.0.bin", mcpx, minBytes = 256L)
                }
                val flash = File(xemuDir, "Complex_4627.bin")
                if (!flash.exists() || flash.length() <= 1024L) {
                    extractAssetAtomically("assets/bios/xemu/Complex_4627.bin", flash)
                }
                val hdd = File(xemuDir, "xbox_hdd.qcow2")
                if (!hdd.exists() || hdd.length() <= 1024L) {
                    val zipTmp = File(xemuDir, "xbox_hdd.qcow2.zip")
                    if (extractAssetAtomically("assets/bios/xemu/xbox_hdd.qcow2.zip", zipTmp)) {
                        runCatching {
                            ZipFile(zipTmp).use { zf ->
                                val entry = zf.entries().toList().firstOrNull { !it.isDirectory && it.name.lowercase().endsWith(".qcow2") }
                                if (entry != null) {
                                    val tmpOut = File("${hdd.absolutePath}.tmp")
                                    zf.getInputStream(entry).use { inp ->
                                        FileOutputStream(tmpOut).use { out -> inp.copyTo(out) }
                                    }
                                    if (tmpOut.length() > 1024L) {
                                        if (hdd.exists()) hdd.delete()
                                        tmpOut.renameTo(hdd)
                                    }
                                }
                            }
                        }
                        runCatching { zipTmp.delete() }
                    }
                }
            }
        }
    }

    private fun extractAssetAtomically(
        assetPath: String,
        target: File,
        minBytes: Long = 1024L,
    ): Boolean {
        val tmp = File("${target.absolutePath}.tmp")
        return try {
            target.parentFile?.mkdirs()
            val lookupKey = runCatching {
                FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(assetPath)
            }.getOrDefault("flutter_assets/$assetPath")
            val input = runCatching { context.assets.open(lookupKey) }
                .getOrElse { context.assets.open("flutter_assets/$assetPath") }
            var total = 0L
            input.use { src ->
                FileOutputStream(tmp).use { dst ->
                    val buf = ByteArray(32 * 1024)
                    while (true) {
                        val read = src.read(buf)
                        if (read <= 0) break
                        total += read
                        dst.write(buf, 0, read)
                    }
                }
            }
            if (total < minBytes) {
                runCatching { tmp.delete() }
                return false
            }
            if (target.exists()) runCatching { target.delete() }
            tmp.renameTo(target)
        } catch (_: Throwable) {
            runCatching { tmp.delete() }
            false
        }
    }

    private fun releaseSurface() {
        try {
            activeSurface?.release()
        } catch (_: Throwable) {}
        activeSurface = null
        try {
            surfaceEntry?.release()
        } catch (_: Throwable) {}
        surfaceEntry = null
    }
}
