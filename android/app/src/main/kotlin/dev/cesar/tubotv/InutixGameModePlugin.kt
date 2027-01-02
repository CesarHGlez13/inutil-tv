package dev.cesar.tubotv

import android.app.Activity
import android.app.GameManager
import android.app.GameState
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import android.view.Display
import android.view.View
import android.view.Window
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Integración nativa con el Modo Juego del sistema operativo y OEMs:
 * - Android 12+ GameManager (`GAME_MODE_STANDARD`, `GAME_MODE_PERFORMANCE`, `GAME_MODE_BATTERY`)
 * - Android 13+ GameState (`MODE_NONE`, `MODE_CONTENT`, `MODE_GAMEPLAY_INTERRUPTIBLE`, `isLoading`)
 *   para activar el Loading Boost y el perfil de baja latencia de Xiaomi Game Turbo /
 *   Samsung Game Booster / OnePlus HyperBoost / Pixel Game Dashboard.
 * - Android 7+ Sustained Performance Mode (anti-throttling térmico en sesiones largas).
 * - Android 10+ Thermal Status Listener en tiempo real.
 * - Sincronización de frecuencia de actualización del display (60 Hz / 120 Hz múltiplos de 60 FPS)
 *   durante partidas de emulador y restauración a automático (0) al volver a Películas/TV.
 */
class InutixGameModePlugin(
    private val appContext: Context,
    private val activityProvider: () -> Activity?,
    private val channel: MethodChannel,
) : MethodChannel.MethodCallHandler {

    companion object {
        private const val TAG = "InutixGameMode"
        private const val CHANNEL_NAME = "dev.cesar.tubotv/game_mode"

        fun register(
            messenger: BinaryMessenger,
            appContext: Context,
            activityProvider: () -> Activity?,
        ): InutixGameModePlugin {
            val channel = MethodChannel(messenger, CHANNEL_NAME)
            val plugin = InutixGameModePlugin(appContext, activityProvider, channel)
            channel.setMethodCallHandler(plugin)
            plugin.registerThermalListener()
            return plugin
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var currentSessionState: String = "none"
    private var currentIsLoading: Boolean = false
    private var currentTargetFps: Int = 60
    private var currentImmersive: Boolean = false
    private var sustainedActive: Boolean = false
    private var thermalListener: Any? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getGameModeState" -> {
                if (currentSessionState == "gameplay" || currentImmersive) {
                    applyWindowTuning(
                        state = currentSessionState,
                        targetFps = currentTargetFps,
                        keepScreenOn = currentSessionState == "gameplay" || currentSessionState == "loading",
                        immersive = currentImmersive,
                    )
                }
                result.success(buildStateMap())
            }
            "setGameSessionState" -> {
                val state = call.argument<String>("state") ?: "none"
                val isLoading = call.argument<Boolean>("isLoading") ?: false
                val targetFps = (call.argument<Number>("targetFps") ?: 60).toInt().coerceIn(30, 165)
                val keepScreenOn = call.argument<Boolean>("keepScreenOn") ?: false
                val immersive = call.argument<Boolean>("immersive")
                    ?: (state == "gameplay" || state == "loading")
                applySessionState(state, isLoading, targetFps, keepScreenOn, immersive)
                result.success(buildStateMap())
            }
            else -> result.notImplemented()
        }
    }

    fun onActivityResume() {
        if (currentSessionState != "none" || currentImmersive) {
            applySessionState(
                state = currentSessionState,
                isLoading = currentIsLoading,
                targetFps = currentTargetFps,
                keepScreenOn = currentSessionState == "gameplay" || currentSessionState == "loading",
                immersive = currentImmersive,
            )
        }
        emitStateUpdate()
    }

    fun dispose() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && thermalListener != null) {
                val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
                @Suppress("UNCHECKED_CAST")
                pm?.removeThermalStatusListener(
                    thermalListener as PowerManager.OnThermalStatusChangedListener,
                )
            }
        } catch (_: Throwable) {
        }
        thermalListener = null
        applySessionState("none", isLoading = false, targetFps = 60, keepScreenOn = false, immersive = false)
    }

    private fun registerThermalListener() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        try {
            val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            val listener = PowerManager.OnThermalStatusChangedListener { _ ->
                if (currentSessionState == "gameplay") {
                    // Re-evalúa Sustained Performance si sube la temperatura en caliente.
                    applyWindowTuning(
                        state = currentSessionState,
                        targetFps = currentTargetFps,
                        keepScreenOn = true,
                        immersive = currentImmersive,
                    )
                }
                emitStateUpdate()
            }
            pm.addThermalStatusListener(listener)
            thermalListener = listener
        } catch (t: Throwable) {
            Log.w(TAG, "Thermal listener unavailable: ${t.message}")
        }
    }

    private fun emitStateUpdate() {
        mainHandler.post {
            try {
                channel.invokeMethod("onGameModeChanged", buildStateMap())
            } catch (_: Throwable) {
            }
        }
    }

    private fun applySessionState(
        state: String,
        isLoading: Boolean,
        targetFps: Int,
        keepScreenOn: Boolean,
        immersive: Boolean,
    ) {
        currentSessionState = state
        currentIsLoading = isLoading
        currentTargetFps = targetFps
        currentImmersive = immersive

        // 1. Android 13+ GameManager.setGameState (Loading Boost + perfil Game Turbo / Booster)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            try {
                val gm = appContext.getSystemService(GameManager::class.java)
                if (gm != null) {
                    val modeInt = when (state) {
                        "gameplay", "loading" -> GameState.MODE_GAMEPLAY_INTERRUPTIBLE
                        "menu" -> GameState.MODE_CONTENT
                        else -> GameState.MODE_NONE
                    }
                    gm.setGameState(GameState(isLoading || state == "loading", modeInt))
                }
            } catch (t: Throwable) {
                Log.w(TAG, "setGameState skipped: ${t.message}")
            }
        }

        // 2. Ajustes de ventana: Immersive Fullscreen + Sustained Performance + Refresh Rate + KeepScreenOn
        applyWindowTuning(state, targetFps, keepScreenOn, immersive)
    }

    @Suppress("DEPRECATION")
    private fun applyImmersiveMode(win: Window, enable: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                win.setDecorFitsSystemWindows(false)
                val lp = win.attributes
                val desiredCutout = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                if (lp.layoutInDisplayCutoutMode != desiredCutout) {
                    lp.layoutInDisplayCutoutMode = desiredCutout
                    win.attributes = lp
                }
                val controller = win.insetsController
                if (controller != null) {
                    if (enable) {
                        controller.systemBarsBehavior =
                            WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                        controller.hide(
                            WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars(),
                        )
                    } else {
                        controller.show(
                            WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars(),
                        )
                    }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "WindowInsetsController error: ${t.message}")
            }
        } else {
            val decor = win.decorView
            if (enable) {
                decor.systemUiVisibility = (
                    View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
                        View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                        View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                        View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                        View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                        View.SYSTEM_UI_FLAG_FULLSCREEN
                    )
            } else {
                decor.systemUiVisibility = (
                    View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                        View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                        View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                    )
            }
        }
    }

    private fun applyWindowTuning(
        state: String,
        targetFps: Int,
        keepScreenOn: Boolean,
        immersive: Boolean,
    ) {
        val act = activityProvider() ?: return
        mainHandler.post {
            try {
                val win = act.window ?: return@post
                // Pantalla completa inmersiva (Modo Consola + Emulador) con reaplicación
                // automática tras paneles OEM (Honor Game Assistant / Xiaomi Game Turbo).
                if (state != "none" || immersive) {
                    applyImmersiveMode(win, immersive)
                } else {
                    applyImmersiveMode(win, false)
                }
                val gameMode = readGameModeKey()
                val thermalLevel = readThermalLevel()
                val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
                val sustainedSupported = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    pm?.isSustainedPerformanceModeSupported == true
                } else {
                    false
                }

                // Sustained Performance recorta frecuencias pico CPU/GPU (~55%) para ahorrar calor:
                // solo activarlo en modo batería o ante calentamiento severo (>=3), nunca cuando
                // el equipo está frío, para mantener 60+ FPS sostenidos en todos los emuladores.
                val wantSustained = sustainedSupported &&
                    state == "gameplay" &&
                    (gameMode == "battery" || thermalLevel >= 3)

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && sustainedSupported) {
                    try {
                        win.setSustainedPerformanceMode(wantSustained)
                        sustainedActive = wantSustained
                    } catch (_: Throwable) {
                        sustainedActive = false
                    }
                } else {
                    sustainedActive = false
                }

                // Keep screen on durante gameplay/carga; no interferir con reproductor de video
                // cuando state == "none".
                if (keepScreenOn && (state == "gameplay" || state == "loading")) {
                    win.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else if (state == "menu") {
                    win.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }

                // Frecuencia de refresco del display (60 / 120 Hz múltiplos exactos en gameplay)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    val display = getCurrentDisplay(act)
                    val lp = win.attributes
                    if (state == "gameplay" && display != null) {
                        val prevModeId = lp.preferredDisplayModeId
                        val prevHz = lp.preferredRefreshRate
                        val chosen = pickOptimalDisplayMode(display, targetFps, gameMode)
                        if (chosen != null) {
                            lp.preferredDisplayModeId = chosen.modeId
                            lp.preferredRefreshRate = chosen.refreshRate
                        } else {
                            lp.preferredDisplayModeId = 0
                            lp.preferredRefreshRate = targetFps.toFloat()
                        }
                        if (lp.preferredDisplayModeId != prevModeId || lp.preferredRefreshRate != prevHz) {
                            win.attributes = lp
                            mainHandler.postDelayed({ emitStateUpdate() }, 250L)
                        }
                    } else if (state == "none" || state == "menu") {
                        if (lp.preferredDisplayModeId != 0 || lp.preferredRefreshRate != 0f) {
                            lp.preferredDisplayModeId = 0
                            lp.preferredRefreshRate = 0f
                            win.attributes = lp
                        }
                    }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Window game tuning error: ${t.message}")
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun getCurrentDisplay(act: Activity): Display? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            act.display
        } else {
            act.windowManager?.defaultDisplay
        }
    }

    private fun pickOptimalDisplayMode(
        display: Display,
        targetFps: Int,
        gameMode: String,
    ): Display.Mode? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return null
        val active = display.mode ?: return null
        val sameResModes = display.supportedModes.filter {
            it.physicalWidth == active.physicalWidth &&
                it.physicalHeight == active.physicalHeight
        }
        if (sameResModes.isEmpty()) return null

        // En modo batería: fijar 60 Hz exacto para mínimo consumo LTPO sin judder.
        if (gameMode == "battery") {
            return sameResModes.minByOrNull { abs(it.refreshRate - targetFps.toFloat()) }
        }

        // En Performance y Estándar: desbloquear el modo de refresco más alto (120/144/165 Hz)
        // para permitir >60 FPS reales y reducir a la mitad la latencia táctil y de frame pacing.
        val doubleOrHigher = sameResModes
            .filter { it.refreshRate >= 118.0f }
            .maxByOrNull { it.refreshRate }
        if (doubleOrHigher != null) return doubleOrHigher

        val exact60 = sameResModes.firstOrNull { abs(it.refreshRate - targetFps.toFloat()) <= 2.0f }
        return exact60 ?: sameResModes.maxByOrNull { it.refreshRate }
    }

    private fun readGameModeKey(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return "unsupported"
        return try {
            val gm = appContext.getSystemService(GameManager::class.java)
            when (gm?.gameMode) {
                GameManager.GAME_MODE_PERFORMANCE -> "performance"
                GameManager.GAME_MODE_BATTERY -> "battery"
                GameManager.GAME_MODE_STANDARD -> "standard"
                else -> "unsupported"
            }
        } catch (_: Throwable) {
            "unsupported"
        }
    }

    private fun readThermalLevel(): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return 0
        return try {
            val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.currentThermalStatus ?: 0
        } catch (_: Throwable) {
            0
        }
    }

    private fun thermalLabel(level: Int): String = when (level) {
        0 -> "none"
        1 -> "light"
        2 -> "moderate"
        3 -> "severe"
        4 -> "critical"
        5 -> "emergency"
        else -> "shutdown"
    }

    private fun detectOemGameEngineLabel(): String {
        val mfr = (Build.MANUFACTURER ?: "").lowercase(Locale.ROOT)
        val brand = (Build.BRAND ?: "").lowercase(Locale.ROOT)
        return when {
            mfr.contains("honor") || brand.contains("honor") -> "GPU Turbo X"
            mfr.contains("huawei") || brand.contains("huawei") -> "GPU Turbo"
            mfr.contains("xiaomi") || brand.contains("xiaomi") ||
                brand.contains("redmi") || brand.contains("poco") -> "Game Turbo"
            mfr.contains("samsung") -> "Game Booster"
            mfr.contains("oneplus") || mfr.contains("oppo") ||
                brand.contains("realme") -> "HyperBoost"
            mfr.contains("nubia") || brand.contains("redmagic") -> "Game Space"
            mfr.contains("asus") -> "Armoury Crate"
            mfr.contains("motorola") -> "Gametime"
            mfr.contains("vivo") || brand.contains("iqoo") -> "Ultra Game Mode"
            else -> "Modo Juego"
        }
    }

    private fun buildStateMap(): Map<String, Any> {
        val gameMode = readGameModeKey()
        val thermalLevel = readThermalLevel()
        val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val sustainedSupported = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            pm?.isSustainedPerformanceModeSupported == true
        } else {
            false
        }
        var currentHz = 60
        var maxHz = 60
        try {
            val act = activityProvider()
            val disp = if (act != null) getCurrentDisplay(act) else null
            if (disp != null) {
                currentHz = disp.refreshRate.roundToInt().coerceAtLeast(30)
                maxHz = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    (disp.supportedModes.maxOfOrNull { it.refreshRate } ?: disp.refreshRate)
                        .roundToInt()
                        .coerceAtLeast(currentHz)
                } else {
                    currentHz
                }
            }
        } catch (_: Throwable) {
        }

        return mapOf(
            "gameMode" to gameMode,
            "supported" to (gameMode != "unsupported" || Build.VERSION.SDK_INT >= Build.VERSION_CODES.S),
            "oemLabel" to detectOemGameEngineLabel(),
            "thermalStatus" to thermalLabel(thermalLevel),
            "thermalLevel" to thermalLevel,
            "sustainedPerformanceSupported" to sustainedSupported,
            "sustainedPerformanceActive" to sustainedActive,
            "refreshRateHz" to currentHz,
            "maxRefreshRateHz" to maxHz,
            "sessionState" to currentSessionState,
            "sdkInt" to Build.VERSION.SDK_INT,
        )
    }
}
