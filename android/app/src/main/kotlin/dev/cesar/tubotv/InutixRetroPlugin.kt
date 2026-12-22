package dev.cesar.tubotv

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.Surface
import androidx.annotation.Keep
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.security.MessageDigest
import java.util.zip.ZipFile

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
    ): Boolean

    external fun nativeStop()
    external fun nativeSetInputMask(slot: Int, bitmask: Int)
    external fun nativeSetAnalog(slot: Int, lx: Int, ly: Int, rx: Int, ry: Int)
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
}

class InutixRetroPlugin(
    private val context: Context,
    private val textureRegistry: TextureRegistry,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val CHANNEL = "inutix_arcade/native_retro"
        private const val PACKET_EVENT_CHANNEL = "inutix_arcade/native_retro_packets"

        private val CONSOLE_CORES = mapOf(
            "snes" to "libretro_snes9x.so",
            "nes" to "libretro_fceumm.so",
            "md" to "libretro_genesis_plus_gx.so",
            "gba" to "libretro_mgba.so",
            "gbc" to "libretro_gambatte.so",
            "gb" to "libretro_gambatte.so",
            "ps1" to "libretro_pcsx_rearmed.so",
            "arcade" to "libretro_fbalpha2012.so",
            "nds" to "libretro_melonds.so",
            "n64" to "libretro_parallel_n64.so",
            "psp" to "libretro_ppsspp.so",
        )

        private val ROM_EXTENSIONS = setOf(
            "sfc", "smc", "fig", "swc",
            "nes", "fds", "unf",
            "md", "gen", "smd", "bin", "sms", "gg",
            "gba", "gbc", "gb",
            "n64", "z64", "v64",
            "nds",
            "chd", "pbp", "cso", "iso", "cue", "img",
        )

        fun register(
            messenger: BinaryMessenger,
            context: Context,
            textureRegistry: TextureRegistry,
        ): InutixRetroPlugin {
            val plugin = InutixRetroPlugin(context, textureRegistry)
            MethodChannel(messenger, CHANNEL).setMethodCallHandler(plugin)
            EventChannel(messenger, PACKET_EVENT_CHANNEL).setStreamHandler(plugin)
            return plugin
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile
    private var packetSink: EventChannel.EventSink? = null
    private var surfaceEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var activeSurface: Surface? = null
    private var lastConsoleId: String = "snes"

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
            "startSession" -> {
                val consoleId = call.argument<String>("consoleId") ?: ""
                val romPath = call.argument<String>("romPath") ?: ""
                val sramPath = call.argument<String>("sramPath") ?: ""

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
                val entry = textureRegistry.createSurfaceTexture()
                val (bufW, bufH) = when (lastConsoleId) {
                    "psp" -> 960 to 544
                    "nds" -> 512 to 768
                    else -> 960 to 720
                }
                entry.surfaceTexture().setDefaultBufferSize(bufW, bufH)
                val surface = Surface(entry.surfaceTexture())
                surfaceEntry = entry
                activeSurface = surface

                val sysDir = File(context.filesDir, "retro_system").apply { mkdirs() }
                val saveDir = File(context.filesDir, "retro_saves").apply { mkdirs() }
                val preparedRom = prepareRomPath(consoleId, romPath)

                val started = InutixRetroNative.nativeStart(
                    coreFile.absolutePath,
                    preparedRom,
                    sysDir.absolutePath,
                    saveDir.absolutePath,
                    sramPath,
                    surface,
                )
                if (!started) {
                    releaseSurface()
                    result.error("boot_failed", "No se pudo arrancar el núcleo nativo $consoleId", null)
                    return
                }
                val metrics = InutixRetroNative.nativeGetMetrics()
                result.success(
                    mapOf(
                        "textureId" to entry.id(),
                        "width" to (metrics.getOrNull(1) ?: 256),
                        "height" to (metrics.getOrNull(2) ?: 224),
                        "coreFile" to coreFile.name,
                        "rollbackReady" to true,
                    ),
                )
            }
            "stopSession" -> {
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeStop()
                }
                releaseSurface()
                result.success(true)
            }
            "setInputMask" -> {
                val slot = call.argument<Int>("slot") ?: 0
                val mask = call.argument<Int>("mask") ?: 0
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetInputMask(slot, mask)
                }
                result.success(true)
            }
            "setAnalog" -> {
                val slot = call.argument<Int>("slot") ?: 0
                val lx = call.argument<Int>("lx") ?: 0
                val ly = call.argument<Int>("ly") ?: 0
                val rx = call.argument<Int>("rx") ?: 0
                val ry = call.argument<Int>("ry") ?: 0
                if (InutixRetroNative.ensureLoaded()) {
                    InutixRetroNative.nativeSetAnalog(slot, lx, ly, rx, ry)
                }
                result.success(true)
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
            "stopRollback" -> {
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
                val (bufW, bufH) = when (lastConsoleId) {
                    "psp" -> 960 to 544
                    "nds" -> 512 to 768
                    else -> 960 to 720
                }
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
            else -> result.notImplemented()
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
