package dev.cesar.tubotv

import android.app.PictureInPictureParams
import android.app.UiModeManager
import android.content.ClipData
import android.content.ContentValues
import android.content.ComponentCallbacks2
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.Spatializer
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.util.Rational
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.WindowManager
import androidx.browser.customtabs.CustomTabsIntent
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.renderer.FlutterRenderer
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.zip.ZipFile

class MainActivity : FlutterActivity() {
    companion object {
        private const val TAG = "InutilTvMainActivity"
        private const val APP_UPDATE_CHANNEL = "inutil_tv/app_update"
        private const val DEVICE_CHANNEL = "inutil_tv/device"
        private const val NETWORK_CHANNEL = "inutil_tv/network"
        private const val CHROME_PACKAGE = "com.android.chrome"
    }

    private var deviceChannel: MethodChannel? = null
    private var networkChannel: MethodChannel? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var retroPlugin: InutixRetroPlugin? = null
    private var gameModePlugin: InutixGameModePlugin? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingNetworkDispatch: Runnable? = null
    private var lastEmittedTransport: String = ""
    private var lastEmittedNetworkId: String = ""
    private var pipAutoEnterEnabled: Boolean = false
    private var mediaSession: MediaSession? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private var hasAudioFocus: Boolean = false

    private val audioFocusChangeListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_LOSS,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                hasAudioFocus = false
                runOnUiThread {
                    deviceChannel?.invokeMethod("onMediaAction", "pause")
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            }
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (retroPlugin?.handleHardwareKeyEvent(event) == true) {
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        if (retroPlugin?.handleGenericMotionEvent(event) == true) {
            return true
        }
        return super.dispatchGenericMotionEvent(event)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        if (detectAndroidTv()) {
            // En Android TV / TV Box (incluidas cajas AOSP económicas Amlogic/Rockchip),
            // forzamos SurfaceTexture sobre Impeller OpenGLES para video hardware
            // zero-copy (MediaCodec) fluido (~5% CPU) sin bloqueos de ImageReader.
            FlutterRenderer.debugForceSurfaceProducerGlTextures = true
            Log.i(TAG, "Android TV detected: SurfaceTexture zero-copy enabled for MediaCodec")
        }
        super.configureFlutterEngine(flutterEngine)

        InutixAppIntegrityPlugin.register(
            flutterEngine.dartExecutor.binaryMessenger,
            applicationContext,
        )

        InutixTunnelVpnPlugin.register(
            flutterEngine.dartExecutor.binaryMessenger,
            applicationContext,
            { this },
        )

        InutixBackgroundDownloadPlugin.register(
            flutterEngine.dartExecutor.binaryMessenger,
            applicationContext,
            { this },
        )

        retroPlugin = InutixRetroPlugin.register(
            flutterEngine.dartExecutor.binaryMessenger,
            applicationContext,
            flutterEngine.renderer,
            { this },
        )

        gameModePlugin = InutixGameModePlugin.register(
            flutterEngine.dartExecutor.binaryMessenger,
            applicationContext,
            { this },
        )

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            APP_UPDATE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "primaryAbi" -> result.success(primaryInstallAbi())
                "supportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
                "canRequestPackageInstalls" -> result.success(canRequestPackageInstalls())
                "openInstallUnknownAppsSettings" -> openInstallUnknownAppsSettings(result)
                "verifyPackage" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("invalid_path", "Falta la ruta del APK.", null)
                        return@setMethodCallHandler
                    }
                    val file = File(path)
                    if (!file.exists()) {
                        result.error("missing_file", "El archivo no existe.", null)
                        return@setMethodCallHandler
                    }
                    result.success(verifyPackageDetails(file))
                }
                "installPackage" -> installDownloadedPackage(call, result)
                else -> result.notImplemented()
            }
        }

        val devChan = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DEVICE_CHANNEL,
        )
        deviceChannel = devChan
        devChan.setMethodCallHandler { call, result ->
            when (call.method) {
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                    }
                    result.success(true)
                }
                "getBrightness" -> {
                    val lp = window.attributes
                    val current = if (lp.screenBrightness >= 0f) {
                        lp.screenBrightness.toDouble()
                    } else {
                        try {
                            val sys = Settings.System.getInt(
                                contentResolver,
                                Settings.System.SCREEN_BRIGHTNESS,
                            )
                            (sys.toDouble() / 255.0).coerceIn(0.05, 1.0)
                        } catch (_: Exception) {
                            0.5
                        }
                    }
                    result.success(current)
                }
                "setBrightness" -> {
                    val value = (call.argument<Double>("value") ?: 0.5).toFloat().coerceIn(0.02f, 1.0f)
                    runOnUiThread {
                        val lp = window.attributes
                        lp.screenBrightness = value
                        window.attributes = lp
                    }
                    result.success(true)
                }
                "resetBrightness" -> {
                    runOnUiThread {
                        val lp = window.attributes
                        lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        window.attributes = lp
                    }
                    result.success(true)
                }
                "isAndroidTv" -> result.success(detectAndroidTv())
                "getSystemProxy" -> result.success(readSystemHttpProxy())
                "shareImageFile" -> {
                    val path = call.argument<String>("path")
                    val text = call.argument<String>("text") ?: ""
                    if (path.isNullOrEmpty()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    result.success(shareImageFile(File(path), text))
                }
                "setPipEnabled" -> {
                    pipAutoEnterEnabled = call.argument<Boolean>("enabled") ?: false
                    result.success(true)
                }
                "enterPipMode" -> {
                    val w = call.argument<Int>("aspectW") ?: 16
                    val h = call.argument<Int>("aspectH") ?: 9
                    result.success(tryEnterPipMode(w, h))
                }
                "updateMediaSession" -> {
                    val active = call.argument<Boolean>("active") ?: false
                    val title = call.argument<String>("title") ?: "Inutix TV"
                    val subtitle = call.argument<String>("subtitle") ?: ""
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: false
                    val positionMs = (call.argument<Number>("positionMs") ?: 0L).toLong()
                    val durationMs = (call.argument<Number>("durationMs") ?: 0L).toLong()
                    updateNativeMediaSession(active, title, subtitle, isPlaying, positionMs, durationMs)
                    result.success(true)
                }
                "publishTvWatchNext" -> {
                    val internalId = call.argument<String>("internalId") ?: ""
                    val title = call.argument<String>("title") ?: ""
                    val subtitle = call.argument<String>("subtitle") ?: ""
                    val posterUrl = call.argument<String>("posterUrl") ?: ""
                    val positionMs = (call.argument<Number>("positionMs") ?: 0L).toLong()
                    val durationMs = (call.argument<Number>("durationMs") ?: 0L).toLong()
                    val isEpisode = call.argument<Boolean>("isEpisode") ?: false
                    result.success(
                        publishAndroidTvWatchNext(
                            internalId,
                            title,
                            subtitle,
                            posterUrl,
                            positionMs,
                            durationMs,
                            isEpisode,
                        ),
                    )
                }
                "castExternalVideo" -> {
                    val url = call.argument<String>("url") ?: ""
                    val title = call.argument<String>("title") ?: "Inutix TV"
                    result.success(openExternalCastIntent(url, title))
                }
                "getSpatialAudioStatus" -> result.success(readSpatialAudioStatus())
                "openSoundSettings" -> {
                    result.success(openSystemSoundSettings())
                }
                "openCheckoutChromeCustomTab" -> {
                    val url = call.argument<String>("url")?.trim().orEmpty()
                    result.success(openCheckoutInChromeCustomTab(url))
                }
                "setScreenOrientation" -> {
                    val mode = (call.argument<String>("mode") ?: "auto").lowercase()
                    runOnUiThread {
                        requestedOrientation = when (mode) {
                            "landscape" -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                            "portrait" -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                            else -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                        }
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        val netChan = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NETWORK_CHANNEL,
        )
        networkChannel = netChan
        netChan.setMethodCallHandler { call, result ->
            when (call.method) {
                "getNetworkTransport" -> result.success(readCurrentNetworkSnapshot())
                else -> result.notImplemented()
            }
        }
        registerNetworkTransportMonitor()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (pipAutoEnterEnabled && !detectAndroidTv()) {
            tryEnterPipMode(16, 9)
        }
    }

    @Suppress("DEPRECATION")
    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        deviceChannel?.invokeMethod("onPipChanged", isInPictureInPictureMode)
    }

    override fun onResume() {
        super.onResume()
        gameModePlugin?.onActivityResume()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            gameModePlugin?.onActivityResume()
        }
    }

    override fun onDestroy() {
        gameModePlugin?.dispose()
        unregisterNetworkTransportMonitor()
        releaseNativeMediaSession()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN ||
            level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW
        ) {
            runOnUiThread {
                try {
                    deviceChannel?.invokeMethod("onMemoryPressure", level)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun readSpatialAudioStatus(): Map<String, Any> {
        val audio = getSystemService(AUDIO_SERVICE) as? AudioManager
            ?: return mapOf(
                "spatialSupported" to false,
                "spatialEnabled" to false,
                "spatialAvailable" to false,
                "spatialActive" to false,
                "headTrackerAvailable" to false,
                "dolbyAtmosOutputSupported" to false,
                "headphonesConnected" to false,
            )
        var spatialSupported = false
        var spatialEnabled = false
        var spatialAvailable = false
        var headTrackerAvailable = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S_V2) {
            runCatching {
                val sp = audio.spatializer
                spatialSupported =
                    sp.immersiveAudioLevel != Spatializer.SPATIALIZER_IMMERSIVE_LEVEL_NONE
                spatialEnabled = sp.isEnabled
                spatialAvailable = sp.isAvailable
                headTrackerAvailable = sp.isHeadTrackerAvailable
            }
        }
        var dolbyAtmosSupported = false
        var headphonesConnected = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            runCatching {
                val outputs = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                for (dev in outputs) {
                    val t = dev.type
                    if (t == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                        t == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                        t == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                        t == AudioDeviceInfo.TYPE_USB_HEADSET ||
                        (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                            t == AudioDeviceInfo.TYPE_BLE_HEADSET)
                    ) {
                        headphonesConnected = true
                    }
                    val encs = dev.encodings
                    if (encs.any { enc ->
                            enc == AudioFormat.ENCODING_E_AC3_JOC ||
                                enc == AudioFormat.ENCODING_AC4 ||
                                enc == AudioFormat.ENCODING_DOLBY_TRUEHD
                        }
                    ) {
                        dolbyAtmosSupported = true
                    }
                }
            }
        }
        return mapOf(
            "spatialSupported" to spatialSupported,
            "spatialEnabled" to spatialEnabled,
            "spatialAvailable" to spatialAvailable,
            "spatialActive" to (spatialSupported && spatialEnabled && spatialAvailable),
            "headTrackerAvailable" to headTrackerAvailable,
            "dolbyAtmosOutputSupported" to dolbyAtmosSupported,
            "headphonesConnected" to headphonesConnected,
        )
    }

    private fun openSystemSoundSettings(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_SOUND_SETTINGS)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
        } catch (e: Exception) {
            Log.w(TAG, "openSystemSoundSettings failed", e)
            false
        }
    }

    private fun isPackageInstalledAndEnabled(pkg: String): Boolean {
        return try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getApplicationInfo(
                    pkg,
                    PackageManager.ApplicationInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getApplicationInfo(pkg, 0)
            }
            info.enabled
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Abre Mercado Pago Checkout Pro forzando Google Chrome (`com.android.chrome`)
     * en Custom Tabs cuando está instalado y habilitado. Esto evita que navegadores
     * OEM por defecto (como Mi Browser) fallen con `net::ERR_UNKNOWN_URL_SCHEME` al
     * recibir `mercadopago://webview2/`. Si Chrome no está disponible, usa
     * `Intent(ACTION_VIEW, uri)` como fallback al navegador externo.
     */
    private fun openCheckoutInChromeCustomTab(url: String): Boolean {
        val uri = try {
            Uri.parse(url)
        } catch (_: Exception) {
            return false
        }
        if (!uri.scheme.equals("https", ignoreCase = true) || uri.host.isNullOrBlank()) {
            return false
        }

        if (isPackageInstalledAndEnabled(CHROME_PACKAGE)) {
            try {
                val customTabsIntent = CustomTabsIntent.Builder()
                    .setShowTitle(true)
                    .build()
                customTabsIntent.intent.setPackage(CHROME_PACKAGE)
                customTabsIntent.launchUrl(this, uri)
                Log.i(TAG, "[Checkout] Launched via Chrome Custom Tabs ($CHROME_PACKAGE)")
                return true
            } catch (e: Exception) {
                Log.w(TAG, "[Checkout] Chrome Custom Tabs failed, falling back to ACTION_VIEW", e)
            }
        }

        return try {
            val fallback = Intent(Intent.ACTION_VIEW, uri).apply {
                addCategory(Intent.CATEGORY_BROWSABLE)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(fallback)
            Log.i(TAG, "[Checkout] Chrome unavailable; launched via external ACTION_VIEW")
            true
        } catch (e: Exception) {
            Log.w(TAG, "[Checkout] External ACTION_VIEW fallback failed", e)
            false
        }
    }

    private fun resolveTransportName(caps: NetworkCapabilities?): String {
        if (caps == null) return "none"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> {
                // Cuando hay VPN activa sobre celular o Wi-Fi, clasificar según el
                // transporte subyacente si está presente en capabilities.
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) "cellular"
                else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) "wifi"
                else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) "ethernet"
                else "wifi"
            }
            else -> "unknown"
        }
    }

    private fun readCurrentNetworkSnapshot(): Map<String, Any> {
        val cm = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager
        if (cm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                val active = cm.activeNetwork
                val caps = if (active != null) cm.getNetworkCapabilities(active) else null
                val transport = resolveTransportName(caps)
                val netId = active?.toString() ?: ""
                return mapOf(
                    "transport" to transport,
                    "networkId" to netId,
                    "systemProxy" to readSystemHttpProxy(),
                )
            } catch (e: Exception) {
                Log.w(TAG, "readCurrentNetworkSnapshot failed", e)
            }
        }
        return mapOf(
            "transport" to "unknown",
            "networkId" to "",
            "systemProxy" to readSystemHttpProxy(),
        )
    }

    private fun scheduleNetworkTransportDispatch() {
        pendingNetworkDispatch?.let { mainHandler.removeCallbacks(it) }
        val task = Runnable {
            val snap = readCurrentNetworkSnapshot()
            val transport = snap["transport"] as? String ?: "unknown"
            val netId = snap["networkId"] as? String ?: ""
            if (transport == lastEmittedTransport && netId == lastEmittedNetworkId) {
                return@Runnable
            }
            lastEmittedTransport = transport
            lastEmittedNetworkId = netId
            Log.i(TAG, "[NetHandoff] transport=$transport netId=$netId")
            try {
                networkChannel?.invokeMethod("onNetworkTransportChanged", snap)
            } catch (e: Exception) {
                Log.w(TAG, "Failed to dispatch onNetworkTransportChanged", e)
            }
        }
        pendingNetworkDispatch = task
        mainHandler.postDelayed(task, 180L)
    }

    private fun registerNetworkTransportMonitor() {
        unregisterNetworkTransportMonitor()
        val cm = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        val initial = readCurrentNetworkSnapshot()
        lastEmittedTransport = initial["transport"] as? String ?: ""
        lastEmittedNetworkId = initial["networkId"] as? String ?: ""
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                scheduleNetworkTransportDispatch()
            }

            override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                scheduleNetworkTransportDispatch()
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                scheduleNetworkTransportDispatch()
            }

            override fun onLost(network: Network) {
                scheduleNetworkTransportDispatch()
            }
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                cm.registerDefaultNetworkCallback(cb)
            } else {
                val req = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                cm.registerNetworkCallback(req, cb)
            }
            networkCallback = cb
        } catch (e: Exception) {
            Log.w(TAG, "registerNetworkTransportMonitor failed", e)
        }
    }

    private fun unregisterNetworkTransportMonitor() {
        pendingNetworkDispatch?.let { mainHandler.removeCallbacks(it) }
        pendingNetworkDispatch = null
        val cb = networkCallback ?: return
        networkCallback = null
        try {
            val cm = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager
            cm?.unregisterNetworkCallback(cb)
        } catch (_: Exception) {
        }
    }

    private fun tryEnterPipMode(aspectW: Int, aspectH: Int): Boolean {
        if (detectAndroidTv() || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            return false
        }
        return try {
            val safeW = aspectW.coerceIn(1, 239)
            val safeH = aspectH.coerceIn(1, 239)
            val params = PictureInPictureParams.Builder()
                .setAspectRatio(Rational(safeW, safeH))
                .build()
            enterPictureInPictureMode(params)
        } catch (e: Exception) {
            Log.w(TAG, "enterPipMode failed", e)
            false
        }
    }

    private fun requestNativeAudioFocus() {
        if (hasAudioFocus) return
        val am = getSystemService(AUDIO_SERVICE) as? AudioManager ?: return
        try {
            val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                            .build(),
                    )
                    .setOnAudioFocusChangeListener(audioFocusChangeListener)
                    .build()
                audioFocusRequest = req
                am.requestAudioFocus(req) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            } else {
                @Suppress("DEPRECATION")
                am.requestAudioFocus(
                    audioFocusChangeListener,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN,
                ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            }
            hasAudioFocus = granted
        } catch (_: Exception) {
        }
    }

    private fun abandonNativeAudioFocus() {
        if (!hasAudioFocus) return
        val am = getSystemService(AUDIO_SERVICE) as? AudioManager ?: return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                audioFocusRequest?.let { am.abandonAudioFocusRequest(it) }
            } else {
                @Suppress("DEPRECATION")
                am.abandonAudioFocus(audioFocusChangeListener)
            }
        } catch (_: Exception) {
        }
        hasAudioFocus = false
    }

    private fun updateNativeMediaSession(
        active: Boolean,
        title: String,
        subtitle: String,
        isPlaying: Boolean,
        positionMs: Long,
        durationMs: Long,
    ) {
        if (!active) {
            releaseNativeMediaSession()
            return
        }
        try {
            if (mediaSession == null) {
                val session = MediaSession(this, "InutixTvPlayer")
                session.setCallback(
                    object : MediaSession.Callback() {
                        override fun onPlay() {
                            deviceChannel?.invokeMethod("onMediaAction", "play")
                        }

                        override fun onPause() {
                            deviceChannel?.invokeMethod("onMediaAction", "pause")
                        }

                        override fun onSkipToNext() {
                            deviceChannel?.invokeMethod("onMediaAction", "next")
                        }

                        override fun onSkipToPrevious() {
                            deviceChannel?.invokeMethod("onMediaAction", "prev")
                        }

                        override fun onStop() {
                            deviceChannel?.invokeMethod("onMediaAction", "pause")
                        }
                    },
                )
                mediaSession = session
            }
            if (isPlaying) {
                requestNativeAudioFocus()
            }
            val session = mediaSession ?: return
            session.setMetadata(
                MediaMetadata.Builder()
                    .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                    .putString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE, subtitle)
                    .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs.coerceAtLeast(0L))
                    .build(),
            )
            val actions = PlaybackState.ACTION_PLAY or
                PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_PLAY_PAUSE or
                PlaybackState.ACTION_SKIP_TO_NEXT or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                PlaybackState.ACTION_STOP
            val state = if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
            session.setPlaybackState(
                PlaybackState.Builder()
                    .setActions(actions)
                    .setState(state, positionMs.coerceAtLeast(0L), if (isPlaying) 1.0f else 0.0f)
                    .build(),
            )
            session.isActive = true
        } catch (e: Exception) {
            Log.w(TAG, "updateNativeMediaSession failed", e)
        }
    }

    private fun releaseNativeMediaSession() {
        try {
            mediaSession?.isActive = false
            mediaSession?.release()
        } catch (_: Exception) {
        }
        mediaSession = null
        abandonNativeAudioFocus()
    }

    private fun publishAndroidTvWatchNext(
        internalId: String,
        title: String,
        subtitle: String,
        posterUrl: String,
        positionMs: Long,
        durationMs: Long,
        isEpisode: Boolean,
    ): Boolean {
        if (!detectAndroidTv() || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (internalId.isEmpty() || title.isEmpty()) return false
        return try {
            val watchNextUri = Uri.parse("content://android.media.tv/watch_next_program")
            val values = ContentValues().apply {
                put("internal_provider_id", internalId)
                put("title", title)
                if (subtitle.isNotEmpty()) put("short_description", subtitle)
                if (posterUrl.startsWith("http")) put("poster_art_uri", posterUrl)
                put("type", if (isEpisode) 3 else 0) // TYPE_TV_EPISODE=3, TYPE_MOVIE=0
                put("watch_next_type", 0) // WATCH_NEXT_TYPE_CONTINUE=0
                put("last_engagement_time_utc_millis", System.currentTimeMillis())
                if (durationMs > 0L) {
                    put("duration_millis", durationMs.toInt())
                    put("last_playback_position_millis", positionMs.coerceIn(0L, durationMs).toInt())
                }
                put("intent_uri", "inutixtv://open/$internalId")
                put("package_name", packageName)
            }
            contentResolver.delete(
                watchNextUri,
                "internal_provider_id = ?",
                arrayOf(internalId),
            )
            contentResolver.insert(watchNextUri, values) != null
        } catch (_: Exception) {
            // Algunas TV Box AOSP no exponen TvProvider Watch Next; ignorar sin ruido.
            false
        }
    }

    private fun openExternalCastIntent(url: String, title: String): Boolean {
        if (!url.startsWith("http")) return false
        return try {
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(Uri.parse(url), "video/*")
                putExtra("title", title)
                putExtra("android.intent.extra.TITLE", title)
            }
            val chooser = Intent.createChooser(intent, "Transmitir / Abrir en app externa")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(chooser)
            true
        } catch (e: Exception) {
            Log.w(TAG, "openExternalCastIntent failed", e)
            false
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        // El plugin del tunel levanta el dialogo de consentencia con
        // `startActivityForResult` porque las ROMs de HONOR/MIUI lo terminan
        // solas en ~1 ms (medido 2026-11-30) y el resultado solo llega por aqui.
        if (requestCode == InutixTunnelVpnPlugin.REQ_CONSENT) {
            InutixTunnelVpnPlugin.instance?.onConsentResult(resultCode)
        } else if (requestCode == InutixRetroPlugin.REQ_PICK_PS2_BIOS) {
            retroPlugin?.onPs2BiosPicked(resultCode, data)
        } else if (requestCode == InutixRetroPlugin.REQ_PICK_SWITCH_KEYS) {
            retroPlugin?.onSwitchKeysPicked(resultCode, data)
        } else if (requestCode == InutixRetroPlugin.REQ_PICK_SWITCH_FIRMWARE) {
            retroPlugin?.onSwitchFirmwarePicked(resultCode, data)
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun primaryInstallAbi(): String = Build.SUPPORTED_ABIS.firstOrNull() ?: ""

    private fun shareImageFile(file: File, text: String): Boolean {
        if (!file.exists() || file.length() <= 0L) return false
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val sendIntent = Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, uri)
                if (text.isNotEmpty()) {
                    putExtra(Intent.EXTRA_TEXT, text)
                }
                clipData = ClipData.newRawUri("story", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(sendIntent, "Compartir en Stories")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(chooser)
            true
        } catch (e: Exception) {
            Log.w(TAG, "shareImageFile failed", e)
            false
        }
    }

    private fun readSystemHttpProxy(): String {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val cm = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager
                val proxyInfo = cm?.defaultProxy
                val host = proxyInfo?.host?.trim().orEmpty()
                val port = proxyInfo?.port ?: -1
                if (host.isNotEmpty() && port in 1..65535) {
                    return "$host:$port"
                }
            }
        } catch (_: Exception) {
        }
        return try {
            val host = System.getProperty("http.proxyHost")?.trim().orEmpty()
            val portStr = System.getProperty("http.proxyPort")?.trim().orEmpty()
            val port = portStr.toIntOrNull() ?: 3128
            if (host.isNotEmpty() && port in 1..65535) "$host:$port" else ""
        } catch (_: Exception) {
            ""
        }
    }

    private fun detectAndroidTv(): Boolean {
        val uiMode = getSystemService(UI_MODE_SERVICE) as? UiModeManager
        if (uiMode?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION) {
            return true
        }
        val pm = packageManager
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
        // Detección para TV Boxes Android AOSP económicas (MXQ, H96, X96, TX3,
        // Tanix, Mecool, Beelink, Amlogic/Rockchip/Allwinner) sin leanback.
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

    private fun canRequestPackageInstalls(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        return packageManager.canRequestPackageInstalls()
    }

    private fun openInstallUnknownAppsSettings(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.success(true)
            return
        }
        val intent = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:$packageName"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            startActivity(intent)
            result.success(true)
        } catch (error: Exception) {
            Log.w(TAG, "Unknown-sources settings unavailable", error)
            result.success(false)
        }
    }

    private fun getCertificateDigests(signatures: Array<android.content.pm.Signature>?): List<String> {
        if (signatures == null || signatures.isEmpty()) return emptyList()
        val md = MessageDigest.getInstance("SHA-256")
        return signatures.map { sig ->
            md.reset()
            val digest = md.digest(sig.toByteArray())
            digest.joinToString("") { "%02x".format(it) }
        }
    }

    private fun getInstalledSignatures(): List<String> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val pi = packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                val signingInfo = pi.signingInfo
                if (signingInfo != null) {
                    val sigs = if (signingInfo.hasMultipleSigners()) {
                        signingInfo.apkContentsSigners
                    } else {
                        signingInfo.signingCertificateHistory
                    }
                    getCertificateDigests(sigs)
                } else emptyList()
            } else {
                @Suppress("DEPRECATION")
                val pi = packageManager.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
                getCertificateDigests(pi.signatures)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error reading installed app signatures", e)
            emptyList()
        }
    }

    private fun getApkSignatures(file: File): List<String> {
        return try {
            val pi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                packageManager.getPackageArchiveInfo(
                    file.absolutePath,
                    PackageManager.GET_SIGNING_CERTIFICATES,
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageArchiveInfo(file.absolutePath, PackageManager.GET_SIGNATURES)
            }
            if (pi == null) return emptyList()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val signingInfo = pi.signingInfo
                if (signingInfo != null) {
                    val sigs = if (signingInfo.hasMultipleSigners()) {
                        signingInfo.apkContentsSigners
                    } else {
                        signingInfo.signingCertificateHistory
                    }
                    getCertificateDigests(sigs)
                } else {
                    @Suppress("DEPRECATION")
                    getCertificateDigests(pi.signatures)
                }
            } else {
                @Suppress("DEPRECATION")
                getCertificateDigests(pi.signatures)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error reading APK signatures", e)
            emptyList()
        }
    }

    private fun getApkSupportedAbis(file: File): Set<String> {
        val abis = mutableSetOf<String>()
        try {
            ZipFile(file).use { zip ->
                val entries = zip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    val name = entry.name
                    if (name.startsWith("lib/") && name.endsWith(".so")) {
                        val parts = name.split("/")
                        if (parts.size >= 2 && parts[1].isNotEmpty()) {
                            abis.add(parts[1])
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error reading APK zip entries for ABIs", e)
        }
        return abis
    }

    private fun verifyPackageDetails(file: File): Map<String, Any?> {
        val archiveInfo: PackageInfo? = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageArchiveInfo(
                    file.absolutePath,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageArchiveInfo(file.absolutePath, 0)
            }
        } catch (error: Exception) {
            Log.w(TAG, "Error pre-validating APK archive", error)
            null
        }

        if (archiveInfo == null) {
            return mapOf(
                "valid" to false,
                "errorCode" to "corrupt_apk",
                "errorMessage" to "El paquete descargado está dañado o incompleto.",
            )
        }

        if (archiveInfo.packageName != packageName) {
            return mapOf(
                "valid" to false,
                "errorCode" to "wrong_package",
                "errorMessage" to "El paquete (${archiveInfo.packageName}) no corresponde a esta app ($packageName).",
            )
        }

        val apkAbis = getApkSupportedAbis(file)
        val deviceAbis = Build.SUPPORTED_ABIS.toList()
        val isAbiCompatible = apkAbis.isEmpty() || apkAbis.any { it in deviceAbis }

        if (!isAbiCompatible) {
            return mapOf(
                "valid" to false,
                "errorCode" to "incompatible_abi",
                "errorMessage" to "El paquete está compilado para (${apkAbis.joinToString()}) y este dispositivo requiere (${deviceAbis.joinToString()}).",
                "apkAbis" to apkAbis.toList(),
                "deviceAbis" to deviceAbis,
            )
        }

        val installedSignatures = getInstalledSignatures()
        val apkSignatures = getApkSignatures(file)
        val signaturesMatch = installedSignatures.isEmpty() || apkSignatures.isEmpty() ||
            installedSignatures.any { it in apkSignatures }

        if (!signaturesMatch) {
            return mapOf(
                "valid" to false,
                "errorCode" to "signature_mismatch",
                "errorMessage" to "La clave de firma del paquete no coincide con la versión instalada en el dispositivo.",
                "installedSignatures" to installedSignatures,
                "apkSignatures" to apkSignatures,
            )
        }

        val installedVersionCode = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                packageManager.getPackageInfo(packageName, 0).longVersionCode
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageInfo(packageName, 0).versionCode.toLong()
            }
        } catch (_: Exception) {
            -1L
        }

        val apkVersionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            archiveInfo.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            archiveInfo.versionCode.toLong()
        }

        val isDowngrade = installedVersionCode > 0L && apkVersionCode < installedVersionCode
        val isSameVersion = installedVersionCode > 0L && apkVersionCode == installedVersionCode
        val isUpgrade = installedVersionCode > 0L && apkVersionCode > installedVersionCode

        if (isDowngrade) {
            return mapOf(
                "valid" to false,
                "errorCode" to "downgrade_rejected",
                "errorMessage" to "No se puede degradar la versión: el paquete (code $apkVersionCode) es inferior a la versión instalada ($installedVersionCode).",
                "apkVersionCode" to apkVersionCode,
                "installedVersionCode" to installedVersionCode,
            )
        }

        return mapOf(
            "valid" to true,
            "packageName" to archiveInfo.packageName,
            "versionName" to (archiveInfo.versionName ?: ""),
            "versionCode" to apkVersionCode,
            "installedVersionCode" to installedVersionCode,
            "isSameVersion" to isSameVersion,
            "isUpgrade" to isUpgrade,
            "isDowngrade" to isDowngrade,
            "apkAbis" to apkAbis.toList(),
            "deviceAbis" to deviceAbis,
            "isAbiCompatible" to true,
            "signaturesMatch" to true,
        )
    }

    private fun installDownloadedPackage(
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val path = call.argument<String>("path")
        if (path.isNullOrEmpty()) {
            result.error("invalid_path", "Falta la ruta del APK.", null)
            return
        }
        val file = File(path)
        if (!file.exists() || file.length() <= 0L) {
            result.error(
                "missing_file",
                "El paquete descargado ya no existe en el almacenamiento.",
                null,
            )
            return
        }

        val verification = verifyPackageDetails(file)
        val isValid = verification["valid"] as? Boolean ?: false
        if (!isValid) {
            val code = verification["errorCode"] as? String ?: "invalid_package"
            val msg = verification["errorMessage"] as? String ?: "El paquete no es válido para este dispositivo."
            runCatching { file.delete() }
            result.error(code, msg, verification)
            return
        }

        val apkUri = try {
            FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        } catch (error: IllegalArgumentException) {
            result.error(
                "unshared_path",
                "El paquete descargado está fuera de las carpetas compartidas con el instalador.",
                null,
            )
            return
        }
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(apkUri, "application/vnd.android.package-archive")
            .apply {
                clipData = ClipData.newRawUri("", apkUri)
            }
            .addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        try {
            startActivity(intent)
            result.success(true)
        } catch (error: Exception) {
            Log.w(TAG, "Package installer unavailable", error)
            result.error(
                "no_installer",
                "No hay ninguna aplicación que pueda instalar este paquete.",
                null,
            )
        }
    }
}
