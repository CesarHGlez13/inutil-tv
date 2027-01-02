package dev.cesar.tubotv

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Message
import android.os.Messenger
import android.util.Log
import android.view.Surface
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Cliente en proceso principal para el motor nativo Xbox 360 embebido
 * (`Xendroid+` `libe.so` + Mesa Turnip A8xx / Banners-AIO en `InutixXbox360Service`).
 *
 * Mantiene el mismo contrato simple que [InutixSwitchEngine], sin requerir
 * ninguna app externa ni salir de la UI fullscreen de Inutix TV.
 */
object InutixXbox360Engine {
    private const val TAG = "InutixXbox360Engine"

    data class StartResult(
        val ok: Boolean,
        val errorCode: String = "",
    )

    @Volatile
    var isSessionActive: Boolean = false
        private set

    @Volatile
    private var appContext: Context? = null

    @Volatile
    private var serviceMessenger: Messenger? = null

    @Volatile
    private var serviceConnection: ServiceConnection? = null

    @Volatile
    private var lastFpsX10: Int = 0

    @Volatile
    private var lastFrameCount: Int = 0

    @Volatile
    private var lastGpuLabel: String = ""

    @Volatile
    private var lastDriverId: String = ""

    @Volatile
    private var lastRunning: Boolean = false

    @Volatile
    private var lastWidth: Int = 1280

    @Volatile
    private var lastHeight: Int = 720

    private val lock = Any()

    private val replyThread: HandlerThread by lazy {
        HandlerThread("InutixX360ClientReply").apply { start() }
    }

    @Volatile
    private var pendingStartLatch: CountDownLatch? = null
    private val pendingStartResult = AtomicReference<StartResult?>(null)

    @Volatile
    private var pendingStateLatch: CountDownLatch? = null
    private val pendingStateOk = AtomicBoolean(false)

    private val replyMessenger: Messenger by lazy {
        Messenger(
            object : Handler(replyThread.looper) {
                override fun handleMessage(msg: Message) {
                    val b = msg.data
                    when (msg.what) {
                        InutixXbox360Service.MSG_START_RESULT -> {
                            val ok = b.getBoolean(InutixXbox360Service.KEY_OK, false)
                            val err = b.getString(InutixXbox360Service.KEY_ERROR).orEmpty()
                            pendingStartResult.set(StartResult(ok, err))
                            pendingStartLatch?.countDown()
                        }
                        InutixXbox360Service.MSG_METRICS_UPDATE -> {
                            lastFpsX10 = b.getInt(InutixXbox360Service.KEY_FPS_X10, 0)
                            lastFrameCount = b.getInt(InutixXbox360Service.KEY_FRAME_COUNT, 0)
                            lastGpuLabel = b.getString(InutixXbox360Service.KEY_GPU_LABEL).orEmpty()
                            lastDriverId = b.getString(InutixXbox360Service.KEY_DRIVER_ID).orEmpty()
                            lastRunning = b.getBoolean(InutixXbox360Service.KEY_RUNNING, false)
                        }
                        InutixXbox360Service.MSG_STATE_OP_RESULT -> {
                            pendingStateOk.set(b.getBoolean(InutixXbox360Service.KEY_OK, false))
                            pendingStateLatch?.countDown()
                        }
                    }
                }
            },
        )
    }

    fun hasCoreBinary(context: Context): Boolean {
        val so = InutixCoreLocator.resolveCoreFile(context, "libe.so") ?: return false
        return so.exists() && so.length() > 1_000_000L
    }

    fun start(
        context: Context,
        romPath: String,
        surface: Surface,
        width: Int,
        height: Int,
        perfMode: String,
    ): StartResult {
        if (!hasCoreBinary(context)) {
            return StartResult(false, "xbox360_core_missing")
        }
        val romFile = File(romPath)
        if (!romFile.exists()) {
            return StartResult(false, "rom_not_found")
        }
        // Asegura que cualquier sesión previa de :x360 se detenga limpiamente.
        stop()

        val appCtx = context.applicationContext
        appContext = appCtx

        val bindLatch = CountDownLatch(1)
        val boundRef = AtomicReference<Messenger?>(null)
        val conn = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                val m = Messenger(service)
                serviceMessenger = m
                boundRef.set(m)
                bindLatch.countDown()
                Log.i(TAG, "Connected to InutixXbox360Service (:x360)")
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                Log.w(TAG, "InutixXbox360Service (:x360) disconnected")
                serviceMessenger = null
                isSessionActive = false
                lastRunning = false
                lastFpsX10 = 0
                pendingStartResult.compareAndSet(null, StartResult(false, "x360_service_died"))
                pendingStartLatch?.countDown()
                pendingStateLatch?.countDown()
                val deadConn = synchronized(lock) {
                    val c = serviceConnection
                    serviceConnection = null
                    c
                }
                if (deadConn != null) {
                    runCatching { appCtx.unbindService(deadConn) }
                }
            }
        }

        synchronized(lock) {
            serviceConnection = conn
        }

        val intent = Intent(appCtx, InutixXbox360Service::class.java)
        val bound = appCtx.bindService(intent, conn, Context.BIND_AUTO_CREATE or Context.BIND_IMPORTANT)
        if (!bound) {
            Log.e(TAG, "bindService(InutixXbox360Service) returned false")
            return StartResult(false, "x360_bind_failed")
        }

        if (!bindLatch.await(6L, TimeUnit.SECONDS)) {
            Log.e(TAG, "Timed out waiting for InutixXbox360Service bind")
            stop()
            return StartResult(false, "x360_bind_timeout")
        }

        val svc = boundRef.get() ?: return StartResult(false, "x360_no_messenger")
        lastFpsX10 = 0
        lastFrameCount = 0
        lastWidth = width.coerceAtLeast(320)
        lastHeight = height.coerceAtLeast(240)
        lastGpuLabel = ""
        lastDriverId = ""
        lastRunning = false

        val startLatch = CountDownLatch(1)
        pendingStartResult.set(null)
        pendingStartLatch = startLatch

        val msg = Message.obtain(null, InutixXbox360Service.MSG_START).apply {
            replyTo = replyMessenger
            data = Bundle().apply {
                putString(InutixXbox360Service.KEY_ROM_PATH, romPath)
                putString(InutixXbox360Service.KEY_PERF_MODE, perfMode)
                putParcelable(InutixXbox360Service.KEY_SURFACE, surface)
                putInt(InutixXbox360Service.KEY_WIDTH, width)
                putInt(InutixXbox360Service.KEY_HEIGHT, height)
            }
        }
        try {
            svc.send(msg)
        } catch (t: Throwable) {
            Log.e(TAG, "Failed sending MSG_START: ${t.message}", t)
            stop()
            return StartResult(false, "x360_ipc_failed")
        }

        if (!startLatch.await(20L, TimeUnit.SECONDS)) {
            Log.e(TAG, "Timed out waiting for Xendroid+ boot ack")
            stop()
            return StartResult(false, "x360_boot_timeout")
        }

        val res = pendingStartResult.get() ?: StartResult(false, "x360_boot_unknown")
        isSessionActive = res.ok
        if (!res.ok) {
            stop()
        }
        return res
    }

    fun stop() {
        val wasActive = isSessionActive
        isSessionActive = false
        lastRunning = false
        lastFpsX10 = 0
        val svc = serviceMessenger
        serviceMessenger = null
        if (svc != null) {
            runCatching {
                svc.send(Message.obtain(null, InutixXbox360Service.MSG_STOP))
            }
        }
        val conn = synchronized(lock) {
            val c = serviceConnection
            serviceConnection = null
            c
        }
        val ctx = appContext
        if (conn != null && ctx != null) {
            runCatching { ctx.unbindService(conn) }
        }
        if (wasActive) {
            // Breve pausa para permitir que :x360 cierre limpiamente antes de un re-lanzamiento inmediato.
            runCatching { Thread.sleep(160L) }
        }
    }

    fun setInputMask(slot: Int, bitmask: Int) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        runCatching {
            val msg = Message.obtain(null, InutixXbox360Service.MSG_INPUT_MASK).apply {
                data = Bundle().apply {
                    putInt(InutixXbox360Service.KEY_SLOT, slot)
                    putInt(InutixXbox360Service.KEY_MASK, bitmask)
                }
            }
            svc.send(msg)
        }
    }

    fun setAnalog(slot: Int, lx: Int, ly: Int, rx: Int, ry: Int, lt: Int = -1, rt: Int = -1) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        runCatching {
            val msg = Message.obtain(null, InutixXbox360Service.MSG_ANALOG).apply {
                data = Bundle().apply {
                    putInt(InutixXbox360Service.KEY_SLOT, slot)
                    putInt(InutixXbox360Service.KEY_LX, lx)
                    putInt(InutixXbox360Service.KEY_LY, ly)
                    putInt(InutixXbox360Service.KEY_RX, rx)
                    putInt(InutixXbox360Service.KEY_RY, ry)
                    putInt(InutixXbox360Service.KEY_LT, lt)
                    putInt(InutixXbox360Service.KEY_RT, rt)
                }
            }
            svc.send(msg)
        }
    }

    fun rebindSurface(surface: Surface, width: Int, height: Int) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        runCatching {
            val msg = Message.obtain(null, InutixXbox360Service.MSG_REBIND_SURFACE).apply {
                data = Bundle().apply {
                    putParcelable(InutixXbox360Service.KEY_SURFACE, surface)
                    putInt(InutixXbox360Service.KEY_WIDTH, width)
                    putInt(InutixXbox360Service.KEY_HEIGHT, height)
                }
            }
            svc.send(msg)
        }
    }

    fun setPaused(paused: Boolean) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        runCatching {
            val msg = Message.obtain(null, InutixXbox360Service.MSG_SET_PAUSED).apply {
                data = Bundle().apply { putBoolean(InutixXbox360Service.KEY_BOOL, paused) }
            }
            svc.send(msg)
        }
    }

    fun setMuted(muted: Boolean) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        runCatching {
            val msg = Message.obtain(null, InutixXbox360Service.MSG_SET_MUTED).apply {
                data = Bundle().apply { putBoolean(InutixXbox360Service.KEY_BOOL, muted) }
            }
            svc.send(msg)
        }
    }

    fun applyPerformanceProfile(tier: String) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        runCatching {
            val msg = Message.obtain(null, InutixXbox360Service.MSG_SET_PERF_TIER).apply {
                data = Bundle().apply { putString(InutixXbox360Service.KEY_PERF_MODE, tier) }
            }
            svc.send(msg)
        }
    }

    fun saveStateFile(path: String): Boolean {
        val svc = serviceMessenger ?: return false
        if (!isSessionActive) return false
        val latch = CountDownLatch(1)
        pendingStateOk.set(false)
        pendingStateLatch = latch
        return try {
            val msg = Message.obtain(null, InutixXbox360Service.MSG_SAVE_STATE).apply {
                replyTo = replyMessenger
                data = Bundle().apply { putString(InutixXbox360Service.KEY_PATH, path) }
            }
            svc.send(msg)
            latch.await(15L, TimeUnit.SECONDS) && pendingStateOk.get()
        } catch (_: Throwable) {
            false
        }
    }

    fun loadStateFile(path: String): Boolean {
        val svc = serviceMessenger ?: return false
        if (!isSessionActive) return false
        val latch = CountDownLatch(1)
        pendingStateOk.set(false)
        pendingStateLatch = latch
        return try {
            val msg = Message.obtain(null, InutixXbox360Service.MSG_LOAD_STATE).apply {
                replyTo = replyMessenger
                data = Bundle().apply { putString(InutixXbox360Service.KEY_PATH, path) }
            }
            svc.send(msg)
            latch.await(15L, TimeUnit.SECONDS) && pendingStateOk.get()
        } catch (_: Throwable) {
            false
        }
    }

    fun getMetricsMap(): Map<String, Any> {
        val fpsInt = if (lastFpsX10 > 0) (lastFpsX10 + 5) / 10 else 0
        return mapOf(
            "fps" to fpsInt,
            "fpsX10" to lastFpsX10,
            "width" to lastWidth,
            "height" to lastHeight,
            "currentFrame" to lastFrameCount,
            "confirmedFrame" to lastFrameCount,
            "frameCount" to lastFrameCount,
            "rollbackActive" to false,
            "rollbackFrames" to 0,
            "inputDelay" to 0,
            "pingMs" to 0,
            "gpuLabel" to lastGpuLabel,
            "driverId" to lastDriverId,
            "running" to lastRunning,
        )
    }
}
