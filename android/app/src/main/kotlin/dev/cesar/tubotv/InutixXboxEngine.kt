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
 * Cliente en proceso principal para el motor nativo Xbox clásico embebido
 * (`hakuX 1.3.0` `libhakuxcore.so` + shim `libSDL3.so` + Mesa Turnip en `InutixXboxService`).
 */
object InutixXboxEngine {
    private const val TAG = "InutixXboxEngine"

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
        HandlerThread("InutixXboxClientReply").apply { start() }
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
                        InutixXboxService.MSG_START_RESULT -> {
                            val ok = b.getBoolean(InutixXboxService.KEY_OK, false)
                            val err = b.getString(InutixXboxService.KEY_ERROR).orEmpty()
                            pendingStartResult.set(StartResult(ok, err))
                            pendingStartLatch?.countDown()
                        }
                        InutixXboxService.MSG_METRICS_UPDATE -> {
                            lastFpsX10 = b.getInt(InutixXboxService.KEY_FPS_X10, 0)
                            lastFrameCount = b.getInt(InutixXboxService.KEY_FRAME_COUNT, 0)
                            lastGpuLabel = b.getString(InutixXboxService.KEY_GPU_LABEL).orEmpty()
                            lastDriverId = b.getString(InutixXboxService.KEY_DRIVER_ID).orEmpty()
                            lastRunning = b.getBoolean(InutixXboxService.KEY_RUNNING, false)
                        }
                        InutixXboxService.MSG_STATE_OP_RESULT -> {
                            pendingStateOk.set(b.getBoolean(InutixXboxService.KEY_OK, false))
                            pendingStateLatch?.countDown()
                        }
                    }
                }
            },
        )
    }

    fun hasCoreBinary(context: Context): Boolean {
        val so = InutixCoreLocator.resolveCoreFile(context, "libhakuxcore.so") ?: return false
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
            return StartResult(false, "xbox_core_missing")
        }
        if (!File(romPath).exists()) {
            return StartResult(false, "rom_not_found")
        }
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
                Log.i(TAG, "Connected to InutixXboxService (:xbox)")
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                Log.w(TAG, "InutixXboxService (:xbox) disconnected")
                serviceMessenger = null
                isSessionActive = false
                lastRunning = false
                lastFpsX10 = 0
                pendingStartResult.compareAndSet(null, StartResult(false, "xbox_service_died"))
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

        val intent = Intent(appCtx, InutixXboxService::class.java)
        val bound = appCtx.bindService(intent, conn, Context.BIND_AUTO_CREATE or Context.BIND_IMPORTANT)
        if (!bound) {
            Log.e(TAG, "bindService(InutixXboxService) returned false")
            return StartResult(false, "xbox_bind_failed")
        }

        if (!bindLatch.await(6L, TimeUnit.SECONDS)) {
            Log.e(TAG, "Timed out waiting for InutixXboxService bind")
            stop()
            return StartResult(false, "xbox_bind_timeout")
        }

        val svc = boundRef.get() ?: return StartResult(false, "xbox_no_messenger")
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

        val msg = Message.obtain(null, InutixXboxService.MSG_START).apply {
            replyTo = replyMessenger
            data = Bundle().apply {
                putString(InutixXboxService.KEY_ROM_PATH, romPath)
                putString(InutixXboxService.KEY_PERF_MODE, perfMode)
                putParcelable(InutixXboxService.KEY_SURFACE, surface)
                putInt(InutixXboxService.KEY_WIDTH, width)
                putInt(InutixXboxService.KEY_HEIGHT, height)
            }
        }
        try {
            svc.send(msg)
        } catch (t: Throwable) {
            Log.e(TAG, "Failed sending MSG_START: ${t.message}", t)
            stop()
            return StartResult(false, "xbox_ipc_failed")
        }

        if (!startLatch.await(20L, TimeUnit.SECONDS)) {
            Log.e(TAG, "Timed out waiting for hakuX boot ack")
            stop()
            return StartResult(false, "xbox_boot_timeout")
        }

        val res = pendingStartResult.get() ?: StartResult(false, "xbox_unknown_error")
        if (res.ok) {
            isSessionActive = true
            lastRunning = true
            Log.i(TAG, "hakuX Xbox session active ($romPath)")
        } else {
            Log.e(TAG, "hakuX Xbox start failed: ${res.errorCode}")
            stop()
        }
        return res
    }

    fun stop() {
        val svc = serviceMessenger
        val conn = synchronized(lock) {
            val c = serviceConnection
            serviceConnection = null
            c
        }
        serviceMessenger = null
        isSessionActive = false
        lastRunning = false
        lastFpsX10 = 0
        if (svc != null) {
            runCatching { svc.send(Message.obtain(null, InutixXboxService.MSG_STOP)) }
        }
        val ctx = appContext
        if (ctx != null && conn != null) {
            runCatching { ctx.unbindService(conn) }
        }
    }

    fun setInputMask(slot: Int, mask: Int) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        val msg = Message.obtain(null, InutixXboxService.MSG_INPUT_MASK).apply {
            data = Bundle().apply {
                putInt(InutixXboxService.KEY_SLOT, slot)
                putInt(InutixXboxService.KEY_MASK, mask)
            }
        }
        runCatching { svc.send(msg) }
    }

    fun setAnalog(
        slot: Int,
        lx: Int,
        ly: Int,
        rx: Int,
        ry: Int,
        lt: Int = -1,
        rt: Int = -1,
    ) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        val msg = Message.obtain(null, InutixXboxService.MSG_ANALOG).apply {
            data = Bundle().apply {
                putInt(InutixXboxService.KEY_SLOT, slot)
                putInt(InutixXboxService.KEY_LX, lx)
                putInt(InutixXboxService.KEY_LY, ly)
                putInt(InutixXboxService.KEY_RX, rx)
                putInt(InutixXboxService.KEY_RY, ry)
                putInt(InutixXboxService.KEY_LT, lt)
                putInt(InutixXboxService.KEY_RT, rt)
            }
        }
        runCatching { svc.send(msg) }
    }

    fun rebindSurface(surface: Surface, width: Int, height: Int) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        lastWidth = width.coerceAtLeast(320)
        lastHeight = height.coerceAtLeast(240)
        val msg = Message.obtain(null, InutixXboxService.MSG_REBIND_SURFACE).apply {
            data = Bundle().apply {
                putParcelable(InutixXboxService.KEY_SURFACE, surface)
                putInt(InutixXboxService.KEY_WIDTH, lastWidth)
                putInt(InutixXboxService.KEY_HEIGHT, lastHeight)
            }
        }
        runCatching { svc.send(msg) }
    }

    fun setPaused(paused: Boolean) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        val msg = Message.obtain(null, InutixXboxService.MSG_SET_PAUSED).apply {
            data = Bundle().apply {
                putBoolean(InutixXboxService.KEY_BOOL, paused)
            }
        }
        runCatching { svc.send(msg) }
    }

    fun setMuted(muted: Boolean) {
        val svc = serviceMessenger ?: return
        if (!isSessionActive) return
        val msg = Message.obtain(null, InutixXboxService.MSG_SET_MUTED).apply {
            data = Bundle().apply {
                putBoolean(InutixXboxService.KEY_BOOL, muted)
            }
        }
        runCatching { svc.send(msg) }
    }

    fun saveState(path: String): Boolean {
        val svc = serviceMessenger ?: return false
        if (!isSessionActive) return false
        val latch = CountDownLatch(1)
        pendingStateOk.set(false)
        pendingStateLatch = latch
        val msg = Message.obtain(null, InutixXboxService.MSG_SAVE_STATE).apply {
            replyTo = replyMessenger
            data = Bundle().apply {
                putString(InutixXboxService.KEY_PATH, path)
            }
        }
        return try {
            svc.send(msg)
            latch.await(10L, TimeUnit.SECONDS) && pendingStateOk.get()
        } catch (_: Throwable) {
            false
        }
    }

    fun getMetricsMap(): Map<String, Any> {
        val fpsInt = if (lastFpsX10 > 0) (lastFpsX10 + 5) / 10 else if (lastRunning) 60 else 0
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
            "running" to (isSessionActive && lastRunning),
        )
    }
}
