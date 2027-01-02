import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import '../services/arcade_catalog_service.dart';
import '../services/arcade_cheats_service.dart';
import '../services/arcade_console_profiles.dart';
import '../services/arcade_daily_usage_service.dart';
import '../services/arcade_game_mode_service.dart';
import '../services/arcade_local_server.dart';
import '../services/arcade_mod_store_service.dart';
import '../services/arcade_multiplayer_service.dart';
import '../services/arcade_native_retro_service.dart';
import '../services/arcade_ps2_mods_service.dart';
import '../services/device_control_service.dart';
import '../services/error_telemetry_service.dart';
import '../services/profile_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../widgets/arcade/arcade_mod_download_pill.dart';
import '../widgets/arcade_controls_studio_sheet.dart';
import '../widgets/arcade_touch_gamepad.dart';
import '../widgets/tv_focusable.dart';

/// Pantalla de emulación fullscreen de Inutix Arcade con Controlador Táctil Pro.
///
/// - En Horizontal: pantalla de juego centrada + controles táctiles multi-touch
///   ergonómicos en los laterales (D-Pad Pro 8 direcciones con Thumb-Roll o
///   Joystick Analógico + botones con Roll-Over para correr y saltar con 1 dedo).
/// - En Vertical: pantalla de juego arriba y consola portátil completa abajo
///   sin tapar ni un píxel del juego.
/// - Auto-oculta el táctil si detecta un mando Bluetooth/USB físico (y siempre
///   puedes mostrarlo/ocultarlo o ajustar tamaño/opacidad/vibración en vivo).
class ArcadeEmulatorScreen extends StatefulWidget {
  final ArcadeGame game;
  final File romFile;
  final bool autoOpenMultiplayer;

  /// Si se proporciona, la pantalla arranca como **Invitado GGPO Rollback**
  /// (ambos teléfonos ejecutan el núcleo nativo C++ a 60 FPS intercambiando
  /// solo paquetes de 38 bytes con rollback determinista, estilo Fightcade/GGPOZ).
  final ArcadeMultiplayerClient? rollbackClient;

  const ArcadeEmulatorScreen({
    super.key,
    required this.game,
    required this.romFile,
    this.autoOpenMultiplayer = false,
    this.rollbackClient,
  });

  @override
  State<ArcadeEmulatorScreen> createState() => _ArcadeEmulatorScreenState();
}

class _ArcadeEmulatorScreenState extends State<ArcadeEmulatorScreen>
    with WidgetsBindingObserver {
  static const _kScaleKey = 'inutix_arcade_pad_scale_v1';
  static const _kOpacityKey = 'inutix_arcade_pad_opacity_v1';
  static const _kHapticsKey = 'inutix_arcade_pad_haptics_v1';
  static const _kAnalogKey = 'inutix_arcade_pad_analog_v1';
  static const _kPerfModeKey = 'inutix_arcade_perf_mode_v1';
  static const _kControlConfigKey = 'inutix_arcade_ctrl_cfg_v2';

  final _server = ArcadeLocalServer();
  final _mpHost = ArcadeMultiplayerHost();
  final _nativeRetro = ArcadeNativeRetroService();
  final Map<int, int> _lastSentInputs = {};
  WebViewController? _controller;
  ArcadeNativeSessionInfo? _nativeSession;
  bool _rollbackActive = false;
  DateTime? _lastHostResyncAt;
  int _rollbackPlayerCount = 2;
  /// `-1` = Automático adaptativo (optimiza 1..5f según ping/jitter en datos móviles).
  int _rollbackDelay = -1;
  Timer? _nativeMetricsTimer;
  Timer? _rollbackPumpTimer;
  ArcadeFpsGovernor? _fpsGovernor;
  String _activePerfTier = 'auto';
  StreamSubscription<Uint8List>? _rbOutboundSub;
  StreamSubscription<Uint8List>? _rbPacketSub;
  StreamSubscription<({int frame, int delay, Uint8List data})>? _rbStateSub;
  StreamSubscription<({int frame, int delay, int playerCount})>? _rbSyncSub;
  StreamSubscription<Map<String, dynamic>>? _rbIceSub;
  int _localUdpPort = 0;
  String _lastSentUdpCandidate = '';
  String _lastPeerUdpCandidate = '';
  bool _resyncInFlight = false;
  DateTime? _lastGuestResyncReqAt;
  bool _recoveringSurface = false;
  bool _lifecyclePaused = false;
  bool _notifiedGuestReconnecting = false;
  bool _notifiedHostReconnecting = false;
  bool _ready = false;
  bool _menuOpen = false;
  bool _landscape = true;
  bool _muted = false;
  bool _paused = false;
  bool _crtFilter = false;
  bool _showTouchControls = true;
  bool _hasPhysicalGamepad = false;
  int? _canvasCamPointer;
  Offset? _canvasCamOrigin;
  int _canvasLastCamRx = 0;
  int _canvasLastCamRy = 0;
  bool _useAnalogStick = false;
  bool _hapticsEnabled = true;
  double _controlScale = 1.0;
  double _controlOpacity = 0.72;
  ArcadeControlConfig _ctrlCfg = const ArcadeControlConfig();
  ArcadeControlProfileScope _controlScope = ArcadeControlProfileScope.console;
  bool _editingControls = false;
  String? _selectedEditElement;
  double _selectedEditNormY = 0.72;
  int _saveSlot = 1;
  String _saveBasePath = '';
  ArcadePerfMode _perfMode = ArcadePerfMode.auto;
  final ValueNotifier<String?> _toastNotifier = ValueNotifier<String?>(null);
  final ValueNotifier<String?> _perfBadgeNotifier = ValueNotifier<String?>(null);
  Timer? _toastTimer;
  Timer? _ps2BootOverlayTimer;
  bool _showPs2BootOverlay = false;
  String? _bootError;
  bool _ps2BiosMissing = false;
  bool _biosMissing = false;
  bool _pickingPs2Bios = false;
  bool _ps2BiosDialogShown = false;
  bool _switchKeysMissing = false;
  bool _pickingSwitchKeys = false;
  bool _pickingSwitchFirmware = false;
  bool _autoOpenedMultiplayer = false;
  bool _injectingCheat = false;
  int _activeMemoryCheatsCount = 0;
  bool _supportsMemoryCheats = false;
  String? _activeModdedRomLabel;

  bool get _isNativeActive => _nativeSession != null;
  bool get _isRollbackGuest => widget.rollbackClient != null;
  bool get _isPs2 => widget.game.consoleId == 'ps2';
  bool get _isSwitch => widget.game.consoleId == 'switch';
  bool get _isGtaSa => widget.game.id == 'ps2_gta_sa';
  bool get _isHeavy3dConsole =>
      widget.game.consoleId == 'ps1' ||
      widget.game.consoleId == 'ps2' ||
      widget.game.consoleId == 'psp' ||
      widget.game.consoleId == 'n64' ||
      widget.game.consoleId == 'wii' ||
      widget.game.consoleId == 'gc' ||
      widget.game.consoleId == 'dc' ||
      widget.game.consoleId == 'saturn' ||
      widget.game.consoleId == '3ds' ||
      widget.game.consoleId == 'xbox' ||
      widget.game.consoleId == 'xbox360' ||
      widget.game.consoleId == 'wiiu' ||
      widget.game.consoleId == 'switch';
  // PS1/N64/PSP/PS2/Wii/GC/DC/Saturn/3DS/Xbox/Wii U/Switch: 12 cubre RTT ~120 ms sin snapshot periódico.
  int get _maxRollbackForConsole => _isHeavy3dConsole ? 12 : 18;

  bool get _defaultAnalogForConsole =>
      widget.game.consoleId == 'n64' ||
      widget.game.consoleId == 'psp' ||
      widget.game.consoleId == 'ps2' ||
      widget.game.consoleId == 'wii' ||
      widget.game.consoleId == 'gc' ||
      widget.game.consoleId == 'dc' ||
      widget.game.consoleId == '3ds' ||
      widget.game.consoleId == 'xbox' ||
      widget.game.consoleId == 'xbox360' ||
      widget.game.consoleId == 'wiiu' ||
      widget.game.consoleId == 'switch';

  String get _consoleAnalogKey => '${_kAnalogKey}_${widget.game.consoleId}';

  @override
  void initState() {
    super.initState();
    ArcadeDailyUsageService.instance.notePlay();
    WidgetsBinding.instance.addObserver(this);
    _showTouchControls = !TvModeService.instance.isTv;
    _useAnalogStick = _defaultAnalogForConsole;
    _mpHost.addListener(_onMultiplayerChanged);
    _mpHost.setProCallbacks(
      onRtcSignal: _handleHostRtcSignal,
      onPeerMirrorChanged: _handlePeerMirrorChanged,
      onMirrorAck: _handleHostMirrorAck,
      onRollbackPacket: _handleHostRollbackPacket,
      onRollbackReady: _handleHostRollbackReady,
      onResyncRequested: (slot) {
        unawaited(_triggerManualResync(silent: true, targetSlot: slot));
      },
      onReconnected: () {
        _notifiedHostReconnecting = false;
        if (mounted) _showToast('Conexión de sala restablecida');
        if (_rollbackActive) {
          if (_mpHost.hasUdpRelay) {
            unawaited(_nativeRetro.setUdpRelay(
              host: _mpHost.udpRelayHost,
              port: _mpHost.udpRelayPort,
              token: _mpHost.udpToken,
            ));
          }
          unawaited(_triggerManualResync(silent: true));
        }
      },
      onChatMessage: (msg) {
        if (mounted) _showToast('💬 ${msg.from}: ${msg.text}');
      },
    );
    final rbClient = widget.rollbackClient;
    if (rbClient != null) {
      rbClient.addListener(_onRollbackClientChanged);
      rbClient.latestChatNotifier.addListener(_onGuestChat);
      rbClient.onReconnected = _onGuestReconnected;
    }
    unawaited(DeviceControlService.setKeepScreenOn(true));
    unawaited(_applyImmersiveAndOrientation(landscape: true));
    _nativeRetro.setGamepadEventHandler(_handleNativeGamepadEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) => _initAndBoot());
  }

  void _releaseCanvasTouchCamera() {
    _canvasCamPointer = null;
    _canvasCamOrigin = null;
    if (_canvasLastCamRx != 0 || _canvasLastCamRy != 0) {
      _canvasLastCamRx = 0;
      _canvasLastCamRy = 0;
      if (_isNativeActive) {
        final localSlot =
            _isRollbackGuest ? widget.rollbackClient!.playerSlot : 0;
        _nativeRetro.setRightAnalog(slot: localSlot, rx: 0, ry: 0);
      }
    }
  }

  Future<void> _syncPhysicalGamepadCount() async {
    final gpCount = await _nativeRetro.getConnectedGamepadCount();
    if (!mounted) return;
    final hasGp = gpCount > 0;
    if (hasGp != _hasPhysicalGamepad || (hasGp && _showTouchControls)) {
      if (hasGp) _releaseCanvasTouchCamera();
      setState(() {
        _hasPhysicalGamepad = hasGp;
        if (hasGp) {
          _showTouchControls = false;
        } else if (!TvModeService.instance.isTv) {
          _showTouchControls = true;
        }
      });
    }
  }

  void _handleNativeGamepadEvent(String type, int count) {
    if (!mounted) return;
    if (type == 'connected') {
      _releaseCanvasTouchCamera();
      if (!_hasPhysicalGamepad || _showTouchControls) {
        setState(() {
          _hasPhysicalGamepad = true;
          _showTouchControls = false;
        });
      }
      _showToast(
        count > 1
            ? '$count mandos físicos conectados · Stick R físico activo'
            : 'Mando físico conectado · Stick R físico activo',
      );
    } else if (type == 'disconnected' && count <= 0) {
      setState(() {
        _hasPhysicalGamepad = false;
        if (!TvModeService.instance.isTv) {
          _showTouchControls = true;
        }
      });
      _showToast('Mando desconectado · Controles y cámara táctil activos');
    } else if (type == 'menu_toggle') {
      final next = !_menuOpen;
      if (next) _releaseCanvasTouchCamera();
      setState(() => _menuOpen = next);
      _syncNativeGamepadConfig();
    }
  }

  void _syncNativeGamepadConfig({bool? forceCapture}) {
    if (!_isNativeActive) return;
    final capture = forceCapture ?? (!_menuOpen && !_editingControls);
    unawaited(
      _nativeRetro.setGamepadConfig(
        swapAB: _ctrlCfg.swapAB,
        deadzone: _ctrlCfg.deadzone,
        captureInput: capture,
      ),
    );
    unawaited(_nativeRetro.setHardwareKeyMap(_ctrlCfg.hwKeyMap));
    unawaited(_nativeRetro.setFastForwardSpeed(_ctrlCfg.fastForwardSpeed));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.inactive) {
      if (_isNativeActive) {
        final localSlot =
            _isRollbackGuest ? widget.rollbackClient!.playerSlot : 0;
        _nativeRetro.releaseSlot(localSlot);
      }
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _lifecyclePaused = true;
      if (_isNativeActive) {
        // Pausar antes de que Android desacople el SurfaceTexture evita bloqueo de eglSwapBuffers
        unawaited(_nativeRetro.setPaused(true));
      }
      return;
    }
    if (state == AppLifecycleState.resumed) {
      final wasBackgrounded = _lifecyclePaused;
      _lifecyclePaused = false;
      unawaited(_applyImmersiveAndOrientation(landscape: _landscape));
      unawaited(_syncPhysicalGamepadCount());
      if (_isNativeActive && wasBackgrounded) {
        if (!_paused) {
          unawaited(_nativeRetro.setPaused(false));
        }
        // Verificar que la superficie EGL volvió viva y reenlazar si MIUI/Android la invalidó
        Future.delayed(const Duration(milliseconds: 160), () async {
          if (!mounted || !_isNativeActive || _lifecyclePaused) return;
          final m = await _nativeRetro.getMetrics();
          if (!mounted || _lifecyclePaused) return;
          if (m.surfaceLost || (!_paused && m.fps == 0)) {
            await _recoverNativeSurface();
          }
        });
        // Comprobar conexión multijugador y sincronizar al instante sin congelar
        if (_isRollbackGuest) {
          final c = widget.rollbackClient;
          if (c != null) {
            c.probeConnectionNow();
            if (c.isConnected) {
              if (_rollbackActive) {
                unawaited(_nativeRetro.requestResync());
                c.requestRollbackResync();
              } else {
                c.sendRollbackReady();
              }
            }
          }
        } else if (_mpHost.isRunning) {
          _mpHost.probeConnectionNow();
          if (_rollbackActive && _mpHost.totalPlayers > 1) {
            Future.delayed(const Duration(milliseconds: 220), () {
              if (mounted && _rollbackActive && _mpHost.isRunning) {
                unawaited(_triggerManualResync(silent: true));
              }
            });
          }
        }
      }
    }
  }

  Future<void> _recoverNativeSurface() async {
    if (_recoveringSurface || !_isNativeActive || !mounted) return;
    _recoveringSurface = true;
    try {
      final newTexId = await _nativeRetro.rebindSurface();
      if (newTexId != null && newTexId >= 0 && mounted && _nativeSession != null) {
        setState(() {
          _nativeSession = ArcadeNativeSessionInfo(
            textureId: newTexId,
            width: _nativeSession!.width,
            height: _nativeSession!.height,
            coreFile: _nativeSession!.coreFile,
            rollbackReady: _nativeSession!.rollbackReady,
          );
        });
      }
    } finally {
      _recoveringSurface = false;
    }
  }

  void _onGuestReconnected() {
    _notifiedGuestReconnecting = false;
    final c = widget.rollbackClient;
    if (!mounted || c == null || !_isNativeActive) return;
    if (_rollbackActive) {
      if (c.hasUdpRelay) {
        unawaited(_nativeRetro.setUdpRelay(
          host: c.udpRelayHost,
          port: c.udpRelayPort,
          token: c.udpToken,
        ));
      }
      unawaited(_nativeRetro.requestResync());
      c.requestRollbackResync();
      // Respaldo compatible si el servidor en línea aún no reenvía `rb_resync_req`
      c.sendRollbackReady();
    } else {
      c.sendRollbackReady();
    }
    _showToast('¡Reconectado a la partida!');
  }

  void _onRollbackClientChanged() {
    if (!mounted) return;
    final c = widget.rollbackClient;
    if (c != null) {
      if (c.isReconnecting) {
        if (!_notifiedGuestReconnecting) {
          _notifiedGuestReconnecting = true;
          if (_isNativeActive) {
            for (var s = 0; s < _rollbackPlayerCount; s++) {
              if (s != c.playerSlot) {
                unawaited(_nativeRetro.notifyPeerSilent(s));
              }
            }
          }
          _showToast('Reconectando a la partida…');
        }
      } else if (!c.isConnected) {
        _notifiedGuestReconnecting = false;
        _stopRollbackTimers();
        unawaited(_nativeRetro.stopRollback());
        _showToast(c.disconnectReason ?? 'La partida en línea finalizó');
      } else {
        _notifiedGuestReconnecting = false;
      }
    }
    setState(() {});
  }

  void _onGuestChat() {
    final msg = widget.rollbackClient?.latestChatNotifier.value;
    if (msg != null && mounted) {
      _showToast('💬 ${msg.from}: ${msg.text}');
    }
  }

  void _onMultiplayerChanged() {
    if (!mounted) return;
    if (_mpHost.isReconnecting && !_notifiedHostReconnecting) {
      _notifiedHostReconnecting = true;
      _showToast('Reconectando sala…');
    } else if (!_mpHost.isReconnecting) {
      _notifiedHostReconnecting = false;
    }
    setState(() {});
  }

  Future<void> _initAndBoot() async {
    await _loadPadPrefs();
    if (!mounted) return;
    await _bootEmulator();
    if (widget.autoOpenMultiplayer &&
        !_autoOpenedMultiplayer &&
        mounted &&
        _bootError == null) {
      _autoOpenedMultiplayer = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_openMultiplayerSheet());
      });
    }
  }

  String get _consoleCfgKey =>
      'inutix_arcade_ctrl_cfg_console_${widget.game.consoleId}';
  String get _gameCfgKey => 'inutix_arcade_ctrl_cfg_game_${widget.game.id}';

  String _defaultArcadeLayoutForGame() {
    final fn = widget.game.fileName.toLowerCase();
    final t = widget.game.title.toLowerCase();
    if (fn.contains('/neogeo/') ||
        fn.contains('mslug') ||
        fn.contains('kof') ||
        fn.contains('samsho') ||
        fn.contains('fatfury') ||
        fn.contains('garou') ||
        t.contains('king of fighters') ||
        t.contains('metal slug') ||
        t.contains('samurai shodown') ||
        t.contains('fatal fury') ||
        t.contains('garou') ||
        t.contains('art of fighting') ||
        t.contains('last blade') ||
        t.contains('blazing star') ||
        t.contains('shock troopers') ||
        t.contains('sengoku') ||
        t.contains('windjammers') ||
        t.contains('super sidekicks') ||
        t.contains('real bout')) {
      return 'neogeo';
    }
    return 'capcom6';
  }

  Future<void> _loadPadPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      if (!mounted) return;
      final gameRaw = sp.getString(_gameCfgKey);
      final consoleRaw = sp.getString(_consoleCfgKey);
      final globalRaw = sp.getString(_kControlConfigKey);

      ArcadeControlProfileScope detectedScope = ArcadeControlProfileScope.console;
      String? pickedRaw;
      if (gameRaw != null && gameRaw.isNotEmpty) {
        pickedRaw = gameRaw;
        detectedScope = ArcadeControlProfileScope.game;
      } else if (consoleRaw != null && consoleRaw.isNotEmpty) {
        pickedRaw = consoleRaw;
        detectedScope = ArcadeControlProfileScope.console;
      } else if (globalRaw != null && globalRaw.isNotEmpty) {
        pickedRaw = globalRaw;
        detectedScope = ArcadeControlProfileScope.global;
      }

      final legacyScale = (sp.getDouble(_kScaleKey) ?? 1.0).clamp(0.75, 1.35);
      final legacyOpacity =
          (sp.getDouble(_kOpacityKey) ?? 0.72).clamp(0.18, 1.0);
      final legacyHaptics = sp.getBool(_kHapticsKey) ?? true;
      var loaded = pickedRaw != null
          ? ArcadeControlConfig.decode(pickedRaw)
          : ArcadeControlConfig(
              padScale: legacyScale,
              faceScale: legacyScale,
              opacity: legacyOpacity,
              hapticLevel: legacyHaptics ? 1 : 0,
              arcadeLayout: _defaultArcadeLayoutForGame(),
            );
      // En Maquinitas, auto-detectar Neo Geo (4 botones A/B/C/D) vs Capcom (6 botones)
      // salvo que exista un perfil personalizado específico para este juego.
      if (widget.game.consoleId == 'arcade' &&
          detectedScope != ArcadeControlProfileScope.game) {
        loaded = loaded.copyWith(arcadeLayout: _defaultArcadeLayoutForGame());
      }

      setState(() {
        _controlScope = detectedScope;
        _ctrlCfg = loaded;
        _controlScale = loaded.padScale;
        _controlOpacity = loaded.opacity;
        _hapticsEnabled = loaded.hapticsEnabled;
        _perfMode = ArcadePerfMode.fromId(sp.getString(_kPerfModeKey));
        _useAnalogStick =
            sp.getBool(_consoleAnalogKey) ?? _defaultAnalogForConsole;
      });
      _syncNativeGamepadConfig();
    } catch (_) {}
  }

  Future<void> _savePadPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final encoded = _ctrlCfg.encode();
      switch (_controlScope) {
        case ArcadeControlProfileScope.game:
          await sp.setString(_gameCfgKey, encoded);
          break;
        case ArcadeControlProfileScope.console:
          await sp.setString(_consoleCfgKey, encoded);
          break;
        case ArcadeControlProfileScope.global:
          await sp.setString(_kControlConfigKey, encoded);
          break;
      }
      await sp.setDouble(_kScaleKey, _ctrlCfg.padScale);
      await sp.setDouble(_kOpacityKey, _ctrlCfg.opacity);
      await sp.setBool(_kHapticsKey, _ctrlCfg.hapticsEnabled);
      await sp.setString(_kPerfModeKey, _perfMode.id);
      await sp.setBool(_consoleAnalogKey, _useAnalogStick);
      _syncNativeGamepadConfig();
    } catch (_) {}
  }

  void _updateControlConfig(ArcadeControlConfig next, {bool persist = true}) {
    setState(() {
      _ctrlCfg = next;
      _controlScale = next.padScale;
      _controlOpacity = next.opacity;
      _hapticsEnabled = next.hapticsEnabled;
    });
    if (persist) {
      unawaited(_savePadPrefs());
    } else {
      _syncNativeGamepadConfig();
    }
  }

  Future<void> _applyImmersiveAndOrientation({required bool landscape}) async {
    try {
      // Fuerza la orientación nativa de Android (`SENSOR_LANDSCAPE` / `PORTRAIT`)
      // ignorando el bloqueo de rotación del sistema (MIUI/HyperOS/ColorOS).
      await DeviceControlService.setScreenOrientation(
        landscape ? 'landscape' : 'portrait',
      );
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      if (landscape) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } else {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
        ]);
      }
    } catch (_) {}
    // Reajusta el canvas WebView tras completar la transición de Activity.
    Future.delayed(const Duration(milliseconds: 240), () {
      if (!mounted) return;
      final ctrl = _controller;
      if (ctrl != null) {
        unawaited(ctrl.runJavaScript('window.inutixResize && window.inutixResize();'));
      }
    });
  }

  Future<void> _restoreSystemUi() async {
    try {
      await DeviceControlService.setKeepScreenOn(false);
      final keepImmersive = ArcadeGameModeService.instance.isImmersiveActive;
      if (keepImmersive) {
        await SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.immersiveSticky,
        );
        await DeviceControlService.setScreenOrientation('auto');
        await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
        return;
      }
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      if (!TvModeService.instance.isTv) {
        // Vuelve primero a vertical para que Arcade/Inicio no quede atascado en landscape,
        // y luego libera la rotación automática del usuario.
        await DeviceControlService.setScreenOrientation('portrait');
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
        ]);
        Future<void>.delayed(const Duration(milliseconds: 360), () {
          unawaited(DeviceControlService.setScreenOrientation('auto'));
          unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
        });
      } else {
        await DeviceControlService.setScreenOrientation('auto');
        await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      }
    } catch (_) {}
  }

  String _colorToHexCss(Color c) {
    final r = (c.r * 255).round().toRadixString(16).padLeft(2, '0');
    final g = (c.g * 255).round().toRadixString(16).padLeft(2, '0');
    final b = (c.b * 255).round().toRadixString(16).padLeft(2, '0');
    return '#$r$g$b';
  }

  Future<void> _promptPs2BiosPicker() async {
    if (!mounted || _ps2BiosDialogShown) return;
    _ps2BiosDialogShown = true;
    final shouldPick = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Falta la BIOS de PS2'),
        content: const Text(
          'Para iniciar juegos de PlayStation 2 necesitas tu archivo BIOS '
          '(scph*.bin). Selecciónalo desde tu dispositivo para copiarlo a '
          'retro_system/pcsx2/bios/ y reintentar el arranque.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            icon: const Icon(Icons.folder_open_rounded, size: 18),
            label: const Text('Seleccionar BIOS (scph*.bin)'),
          ),
        ],
      ),
    );
    if (shouldPick == true && mounted) {
      await _pickAndInstallPs2Bios();
    }
  }

  Future<void> _pickAndInstallPs2Bios() async {
    if (_pickingPs2Bios || !mounted) return;
    setState(() => _pickingPs2Bios = true);
    String? pickedPath;
    try {
      pickedPath = await _nativeRetro.pickPs2Bios();
      if (!mounted || pickedPath == null) return;
      final supportDir = await getApplicationSupportDirectory();
      final systemDir = Directory('${supportDir.path}/retro_system');
      final ok = await ArcadeCatalogService.instance.ensurePs2BiosIfNeeded(
        widget.game,
        romDir: widget.romFile.parent,
        systemDir: systemDir,
        filePath: pickedPath,
      );
      if (!mounted) return;
      if (!ok) {
        setState(() {
          _ps2BiosMissing = true;
          _bootError =
              'El archivo seleccionado no es una BIOS de PS2 válida '
              '(scph*.bin mayor a 1 KB).';
        });
        return;
      }
      setState(() {
        _ps2BiosMissing = false;
        _bootError = null;
      });
      await _bootEmulator();
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _ps2BiosMissing = true;
        _bootError = e.message?.trim().isNotEmpty == true
            ? e.message!
            : 'No se pudo importar la BIOS de PlayStation 2 (scph*.bin).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _ps2BiosMissing = true;
        _bootError = 'No se pudo importar la BIOS: $e';
      });
    } finally {
      if (pickedPath != null) {
        try {
          final tmp = File(pickedPath);
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
      if (mounted) {
        setState(() => _pickingPs2Bios = false);
      }
    }
  }

  Future<void> _pickAndInstallSwitchKeys() async {
    if (_pickingSwitchKeys || !mounted) return;
    setState(() => _pickingSwitchKeys = true);
    try {
      final res = await ArcadeNativeRetroService.pickSwitchKeys();
      if (!mounted || res['cancelled'] == true) return;
      final ok = res['ok'] == true || res['keysPresent'] == true;
      if (!ok) {
        setState(() {
          _switchKeysMissing = true;
          _bootError =
              'No se encontraron llaves válidas en el archivo seleccionado. Selecciona prod.keys.';
        });
        return;
      }
      setState(() {
        _switchKeysMissing = false;
        _bootError = null;
      });
      await _bootEmulator();
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _switchKeysMissing = true;
        _bootError = e.message?.trim().isNotEmpty == true
            ? e.message!
            : 'No se pudieron importar las llaves prod.keys.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _switchKeysMissing = true;
        _bootError = 'Error al importar prod.keys: $e';
      });
    } finally {
      if (mounted) setState(() => _pickingSwitchKeys = false);
    }
  }

  Future<void> _pickAndInstallSwitchFirmware() async {
    if (_pickingSwitchFirmware || !mounted) return;
    setState(() => _pickingSwitchFirmware = true);
    try {
      final res = await ArcadeNativeRetroService.pickSwitchFirmware();
      if (!mounted || res['cancelled'] == true) return;
      final ok = res['ok'] == true;
      if (!ok) {
        final err = (res['error'] ?? '').toString().trim();
        _showToast(err.isNotEmpty ? err : 'No se pudo instalar el firmware.');
        return;
      }
      final fwVer = (res['firmwareVersion'] ?? '').toString();
      _showToast(
        fwVer.isNotEmpty
            ? 'Firmware Switch instalado ($fwVer)'
            : 'Firmware Switch instalado',
      );
      if (!_switchKeysMissing) {
        setState(() => _bootError = null);
        await _bootEmulator();
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      _showToast(e.message ?? 'Error al importar firmware.');
    } finally {
      if (mounted) setState(() => _pickingSwitchFirmware = false);
    }
  }

  Future<void> _bootEmulator() async {
    if (!mounted) return;
    unawaited(ArcadeGameModeService.instance.enterLoading(targetFps: 60));
    try {
      final console = ArcadeCatalogService.consoleById(widget.game.consoleId);
      final saveFile =
          await ArcadeCatalogService.instance.saveStateFile(widget.game.id);
      _saveBasePath = saveFile.path;
      if (!mounted) return;

      // ── LIGA 2: Motor Nativo C++ Libretro (Android NDK + GGPO Rollback) ──
      // Arranque <250 ms, 60 FPS bloqueados en MediaTek/Mali, audio OpenSL ES
      // de baja latencia y rollback real <0.3 ms por estado.
      final supported =
          await ArcadeNativeRetroService.isCoreSupported(widget.game.consoleId);
      if (supported && mounted) {
        if (widget.game.consoleId == 'arcade') {
          await ArcadeCatalogService.instance
              .ensureArcadeBiosIfNeeded(widget.game);
        }
        final rawTierInfo = await _nativeRetro.getDeviceTier();
        await ArcadeGameModeService.instance.refresh();
        final tierInfo =
            ArcadeGameModeService.instance.applyToDeviceTier(rawTierInfo);
        final effectivePerfMode = ArcadeConsoleProfiles.perfTierForConsole(
          widget.game.consoleId,
          tierInfo,
        );
        _activePerfTier = effectivePerfMode;
        _biosMissing = false;
        final supportDir = await getApplicationSupportDirectory();
        final systemDir = Directory('${supportDir.path}/retro_system');
        if (_isPs2) {
          _fpsGovernor = ArcadeFpsGovernor(
            initialTier: effectivePerfMode,
            forcePerformance: tierInfo.shouldForcePerformance,
            lowSamplesRequired: 2,
            lowFpsThreshold: 45,
          );
          final mods = ArcadePs2ModsService.instance;
          await mods.ensureLoaded();
          mods.setDeviceTier(tierInfo);
          var hasPs2Bios =
              await ArcadeCatalogService.instance.ensurePs2BiosIfNeeded(
            widget.game,
            romDir: widget.romFile.parent,
            systemDir: systemDir,
          );
          if (!hasPs2Bios) {
            hasPs2Bios = await ArcadeCatalogService.instance
                .ensureBundledPs2BiosIfNeeded(
              widget.game,
              systemDir: systemDir,
            );
          }
          if (!hasPs2Bios) {
            if (mounted) {
              setState(() {
                _ps2BiosMissing = true;
                _bootError =
                    'Falta la BIOS de PlayStation 2 (scph*.bin). Copia el archivo '
                    'en retro_system/pcsx2/bios/ o junto a la ROM y vuelve a intentar.';
              });
              await _promptPs2BiosPicker();
            }
            return;
          }
          _ps2BiosMissing = false;
          await mods.applyModsToRomDir(
            romDir: widget.romFile.parent,
            systemDir: systemDir,
          );
          await _nativeRetro.setPs2Mods(
            widescreen: mods.widescreenEnabled,
            hdTextures: mods.hdTexturesEnabled,
            drawDistance: mods.drawDistanceEnabled,
            fastBoot: mods.noLoadingScreensEnabled,
          );
        } else {
          final consoleProfile = ArcadeConsoleProfiles.byId(widget.game.consoleId);
          if (consoleProfile.isHeavy3d) {
            _fpsGovernor = ArcadeFpsGovernor(
              initialTier: effectivePerfMode,
              forcePerformance: tierInfo.shouldForcePerformance,
              lowSamplesRequired: 2,
              lowFpsThreshold: 48,
            );
          }
          if (consoleProfile.biosRequired) {
            final hasBios = await ArcadeCatalogService.instance
                .ensureBundledBiosIfNeeded(widget.game, systemDir: systemDir);
            _biosMissing = !hasBios;
          }
        }
        await _server.stop();
        String effectiveRomPath = widget.romFile.path;
        _activeModdedRomLabel = null;
        if (_isGtaSa) {
          final store = ArcadeModStoreService.instance;
          await store.ensureLoaded();
          final moddedRom =
              await store.resolveActiveModdedRomPath(systemDir: systemDir);
          if (moddedRom != null && moddedRom.isNotEmpty) {
            effectiveRomPath = moddedRom;
            _activeModdedRomLabel = store.activeModdedRomItem?.name;
          }
        }
        final sramPath = '${saveFile.path}.srm';
        final session = await _nativeRetro.startSession(
          consoleId: widget.game.consoleId,
          romPath: effectiveRomPath,
          sramPath: sramPath,
          perfMode: effectivePerfMode,
        );
        if (session != null && mounted) {
          if (_isPs2) {
            // DualShock 2 (5 = RETRO_DEVICE_ANALOG): habilita movimiento + cámara.
            unawaited(_nativeRetro.setControllerPortDevice(0, 5));
            _ps2BootOverlayTimer?.cancel();
            _showPs2BootOverlay = true;
            _ps2BootOverlayTimer = Timer(const Duration(seconds: 6), () {
              if (mounted) setState(() => _showPs2BootOverlay = false);
            });
            if (_activeModdedRomLabel != null) {
              _showToast('Edición Mod activa: $_activeModdedRomLabel');
            }
          }
          setState(() {
            _nativeSession = session;
            _controller = null;
            _ready = true;
            _bootError = null;
          });
          unawaited(ArcadeGameModeService.instance.enterGameplay(targetFps: 60));
          _syncNativeGamepadConfig();
          unawaited(_syncPhysicalGamepadCount());
          unawaited(_initCheatsForSession());
          _startNativeMetricsLoop();
          await ArcadeCatalogService.instance.markPlayed(widget.game);
          if (_isRollbackGuest) {
            _attachGuestRollbackSession();
          }
          return;
        }
        if (mounted) {
          final errCode = _nativeRetro.lastStartErrorCode ?? '';
          final errMsg = (_nativeRetro.lastStartErrorMessage ?? '').trim();
          setState(() {
            _switchKeysMissing = errCode == 'switch_keys_missing';
            if (_switchKeysMissing) {
              _bootError = errMsg.isNotEmpty
                  ? errMsg
                  : 'Este juego cifrado de Nintendo Switch necesita tu archivo prod.keys. '
                      'Impórtalo una sola vez para ejecutarlo directo en Inutix TV.';
            } else if (_isSwitch && errMsg.isNotEmpty) {
              _bootError = errMsg;
            } else {
              _bootError =
                  'No se pudo abrir este juego. Intenta volver a descargarlo.';
            }
          });
        }
        return;
      }

      if (!mounted) return;
      if (console.isHeavyPlatform) {
        setState(() {
          _bootError = console.coreFile.isEmpty
              ? 'Core no instalado — ${console.shortName} aún no tiene core libretro arm64 estable.'
              : 'Core no instalado (${console.coreFile}). ${console.capacityNote}';
        });
        return;
      }
      final accentCss = _colorToHexCss(AppColors.accentFor(context));

      await _nativeRetro.stopSession();
      _nativeSession = null;
      await _server.stop();
      final playUri = await _server.start(
        game: widget.game,
        console: console,
        romFile: widget.romFile,
        saveFile: saveFile,
        accentHexCss: accentCss,
        perfMode: _perfMode,
      );

      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(AppColors.carbonScaffold)
        ..addJavaScriptChannel(
          'InutixBridge',
          onMessageReceived: (msg) {
            if (!mounted) return;
            final m = msg.message;
            if (m == 'started' || m.startsWith('started:')) {
              setState(() => _ready = true);
              if (m.startsWith('started:low|')) {
                _showToast('Modo Fluido activo (optimizado MediaTek/Mali)');
              }
            } else if (m.startsWith('perf:')) {
              final parts = m.substring(5).split('|');
              if (parts.length >= 2) {
                final fps = parts[0];
                final tier = parts[1] == 'low' ? 'Fluido' : 'Calidad';
                _perfBadgeNotifier.value = '$fps FPS · $tier';
              }
            } else if (m.startsWith('mirror2:')) {
              final raw = m.substring(8);
              final p1 = raw.indexOf('|');
              final p2 = p1 == -1 ? -1 : raw.indexOf('|', p1 + 1);
              if (p1 > 0 && p2 > p1) {
                final seq = int.tryParse(raw.substring(0, p1)) ?? 0;
                final mime = raw.substring(p1 + 1, p2);
                final b64 = raw.substring(p2 + 1);
                _mpHost.broadcastMirrorFrame(b64, seq: seq, mime: mime);
              }
            } else if (m.startsWith('mirror:')) {
              _mpHost.broadcastMirrorFrame(m.substring(7));
            } else if (m.startsWith('rtc_sig:')) {
              try {
                final map = jsonDecode(m.substring(8));
                if (map is Map<String, dynamic>) {
                  final slot = (map['slot'] as num?)?.toInt();
                  if (slot != null) {
                    _mpHost.sendRtcSignal(slot, map);
                  }
                }
              } catch (_) {}
            } else if (m.startsWith('rtc_state:')) {
              final parts = m.substring(10).split('|');
              if (parts.length >= 2) {
                final slot = int.tryParse(parts[0]) ?? 1;
                final st = parts[1];
                if (st == 'connected') {
                  final label = slot >= 100 ? 'Espectador' : 'Jugador ${slot + 1}';
                  _showToast('$label conectado');
                }
              }
            } else if (m == 'gamepad:connected') {
              _releaseCanvasTouchCamera();
              setState(() {
                _hasPhysicalGamepad = true;
                _showTouchControls = false;
              });
              _showToast('Mando físico conectado · Stick R físico activo');
            } else if (m == 'gamepad:disconnected' &&
                !TvModeService.instance.isTv) {
              setState(() {
                _hasPhysicalGamepad = false;
                _showTouchControls = true;
              });
              _showToast('Mando desconectado · Controles y cámara táctil activos');
            }
          },
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) {
              if (mounted && !_ready) {
                setState(() => _ready = true);
              }
            },
            onWebResourceError: (err) {
              debugPrint(
                '[ArcadeWebView] resource error (${err.errorCode}): '
                '${err.description} · url=${err.url}',
              );
              ErrorTelemetryService.instance.recordNonFatal(
                'arcade_webview',
                '${err.errorCode}: ${err.description}',
                context: widget.game.consoleId,
              );
            },
          ),
        );

      final platform = ctrl.platform;
      if (platform is AndroidWebViewController) {
        await platform.setMediaPlaybackRequiresUserGesture(false);
      }

      await ctrl.loadRequest(playUri);
      await ArcadeCatalogService.instance.markPlayed(widget.game);

      if (!mounted) return;
      setState(() => _controller = ctrl);

      if (TvModeService.instance.isTv) {
        _showToast('Conecta un mando Bluetooth/USB · Pulsa Atrás para menú');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _bootError = 'No se pudo iniciar el emulador: $e');
    }
  }

  void _startNativeMetricsLoop() {
    _nativeMetricsTimer?.cancel();
    _nativeMetricsTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted || !_isNativeActive || _lifecyclePaused) return;
      final m = await _nativeRetro.getMetrics();
      if (!mounted || _lifecyclePaused) return;
      if (m.surfaceLost) {
        unawaited(_recoverNativeSurface());
      }
      if (_isPs2 && !_paused) {
        final nextTier = _fpsGovernor?.recordSample(m.fps);
        if (nextTier != null && nextTier != _activePerfTier) {
          _activePerfTier = nextTier;
          unawaited(_nativeRetro.setPerfTier(nextTier));
          _showToast('PS2 auto FPS: $nextTier');
        }
      }
      if (m.rollbackActive) {
        final reconnecting = _isRollbackGuest
            ? (widget.rollbackClient?.isReconnecting ?? false)
            : _mpHost.isReconnecting;
        final ping = m.pingMs > 0
            ? m.pingMs
            : (widget.rollbackClient?.latencyMs ?? 0);
        if (reconnecting) {
          _perfBadgeNotifier.value = 'Reconectando… · ${m.fps} FPS';
        } else if (m.peerStalled) {
          _perfBadgeNotifier.value = 'Sincronizando… · ${m.fps} FPS';
        } else {
          final prefix = m.udpDirect ? '⚡ ' : '';
          _perfBadgeNotifier.value = ping > 0
              ? '$prefix$ping ms · ${m.fps} FPS'
              : 'En línea · ${m.fps} FPS';
        }
        if (m.needsResync) {
          if (!_isRollbackGuest && _mpHost.isRunning && !_resyncInFlight) {
            final now = DateTime.now();
            if (_lastHostResyncAt == null ||
                now.difference(_lastHostResyncAt!) >=
                    const Duration(seconds: 8)) {
              _lastHostResyncAt = now;
              unawaited(_triggerManualResync(silent: true));
            }
          } else if (_isRollbackGuest) {
            final now = DateTime.now();
            if (_lastGuestResyncReqAt == null ||
                now.difference(_lastGuestResyncReqAt!) >
                    const Duration(seconds: 6)) {
              _lastGuestResyncReqAt = now;
              widget.rollbackClient?.requestRollbackResync();
            }
          }
        }
      } else {
        _perfBadgeNotifier.value =
            _isPs2 ? '${m.fps} FPS · $_activePerfTier' : '${m.fps} FPS';
      }
    });
  }

  void _dispatchOutboundRollbackPacket(Uint8List pkt) {
    if (!mounted || !_isNativeActive || !_rollbackActive || pkt.isEmpty) return;
    if (_isRollbackGuest) {
      widget.rollbackClient?.sendRollbackPacket(pkt);
    } else if (_mpHost.isRunning) {
      _mpHost.sendRollbackPacket(pkt);
    }
  }

  void _startRollbackPacketPump() {
    _rbOutboundSub?.cancel();
    _rbOutboundSub = _nativeRetro.outboundRollbackPackets.listen(
      _dispatchOutboundRollbackPacket,
      onError: (_) {},
    );
    // Respaldo de baja frecuencia por si EventChannel aún no entrega paquetes
    _rollbackPumpTimer?.cancel();
    _rollbackPumpTimer = Timer.periodic(
      const Duration(milliseconds: 16),
      (_) async {
        if (!mounted || !_isNativeActive || !_rollbackActive) return;
        final pkt = await _nativeRetro.drainOutboundPacket();
        if (pkt != null && pkt.isNotEmpty) {
          _dispatchOutboundRollbackPacket(pkt);
        }
      },
    );
  }

  void _stopRollbackTimers() {
    _rbOutboundSub?.cancel();
    _rbOutboundSub = null;
    _rollbackPumpTimer?.cancel();
    _rollbackPumpTimer = null;
    _rbPacketSub?.cancel();
    _rbPacketSub = null;
    _rbStateSub?.cancel();
    _rbStateSub = null;
    _rbSyncSub?.cancel();
    _rbSyncSub = null;
    _rbIceSub?.cancel();
    _rbIceSub = null;
    _localUdpPort = 0;
    _lastSentUdpCandidate = '';
    _lastPeerUdpCandidate = '';
    _rollbackActive = false;
    _rollbackPlayerCount = 2;
    _lastGuestResyncReqAt = null;
  }

  /// Intercambia endpoint UDP público (STUN RFC 5389) + IP LAN a través del canal
  /// `rtc_ice` existente en `api.inutix.com` para NAT hole-punching P2P directo.
  void _scheduleUdpEndpointBroadcast({int? targetSlot}) {
    // P2P 1-a-1 directo solo aplica a sesiones de 2 jugadores; en 3-4J se usa Direct UDP Relay (star) o WS.
    if (!_isNativeActive || _localUdpPort <= 0 || _rollbackPlayerCount > 2) return;
    Future<void> emitOnce() async {
      if (!mounted ||
          !_isNativeActive ||
          !_rollbackActive ||
          _localUdpPort <= 0 ||
          _rollbackPlayerCount > 2) {
        return;
      }
      final pub = await _nativeRetro.getPublicUdpEndpoint();
      final lanIp = await ArcadeMultiplayerHost.resolveLocalLanIp();
      final lanEp = (lanIp.isNotEmpty && lanIp != '127.0.0.1')
          ? '$lanIp:$_localUdpPort'
          : '';
      final cand = 'inutix-udp:$pub|$lanEp';
      if (cand == 'inutix-udp:|' || cand == _lastSentUdpCandidate) return;
      _lastSentUdpCandidate = cand;
      final sig = {'t': 'rtc_ice', 'candidate': cand};
      if (_isRollbackGuest) {
        widget.rollbackClient?.sendRtcSignal(sig);
      } else if (_mpHost.isRunning) {
        if (targetSlot != null) {
          _mpHost.sendRtcSignal(targetSlot, sig);
        } else {
          for (final p in _mpHost.connectedPlayers) {
            if (!p.isSpectator) _mpHost.sendRtcSignal(p.slot, sig);
          }
        }
      }
    }

    unawaited(emitOnce());
    for (final ms in const [250, 750, 1800]) {
      Future.delayed(Duration(milliseconds: ms), () => unawaited(emitOnce()));
    }
  }

  void _handleUdpIceCandidate(String candidate) {
    if (!candidate.startsWith('inutix-udp:') ||
        !_isNativeActive ||
        _rollbackPlayerCount > 2) {
      return;
    }
    final body = candidate.substring('inutix-udp:'.length);
    final parts = body.split('|');
    (String, int) parseEp(String ep) {
      final idx = ep.lastIndexOf(':');
      if (idx <= 0) return ('', 0);
      final h = ep.substring(0, idx).trim();
      final p = int.tryParse(ep.substring(idx + 1).trim()) ?? 0;
      return (h, p);
    }

    final (pubH, pubP) = parts.isNotEmpty ? parseEp(parts[0]) : ('', 0);
    final (locH, locP) = parts.length > 1 ? parseEp(parts[1]) : ('', 0);
    if ((pubH.isNotEmpty && pubP > 0) || (locH.isNotEmpty && locP > 0)) {
      debugPrint('[ArcadeP2P] Peer UDP endpoints: pub=$pubH:$pubP loc=$locH:$locP');
      unawaited(_nativeRetro.setUdpPeers(
        pubHost: pubH,
        pubPort: pubP,
        localHost: locH,
        localPort: locP,
      ));
    }
  }

  void _attachGuestRollbackSession() {
    final c = widget.rollbackClient;
    if (c == null || !_isNativeActive) return;
    _rbPacketSub?.cancel();
    _rbStateSub?.cancel();
    _rbSyncSub?.cancel();
    _rbIceSub?.cancel();
    _rollbackPlayerCount = max(
      _rollbackPlayerCount,
      max(c.rollbackPlayerCount, c.playerSlot + 1),
    ).clamp(2, 4);
    _rbPacketSub = c.rollbackPackets.listen((pkt) {
      unawaited(_nativeRetro.feedRollbackPacket(pkt));
    });
    _rbSyncSub = c.rollbackSyncEvents.listen((ev) {
      final nextCount = max(
        _rollbackPlayerCount,
        max(ev.playerCount, c.playerSlot + 1),
      ).clamp(2, 4);
      if (nextCount != _rollbackPlayerCount) {
        _rollbackPlayerCount = nextCount;
        if (_rollbackActive) {
          unawaited(_nativeRetro.setRollbackPlayerCount(_rollbackPlayerCount));
        }
        if (mounted) setState(() {});
      }
    });
    _rbIceSub = c.rtcSignals.listen((sig) {
      if (sig['t'] == 'rtc_ice') {
        final cand = (sig['candidate'] ?? '').toString();
        if (cand.startsWith('inutix-udp:')) {
          _handleUdpIceCandidate(cand);
        }
      }
    });
    _rbStateSub = c.rollbackStates.listen((snap) async {
      final targetCount = max(
        _rollbackPlayerCount,
        max(c.rollbackPlayerCount, c.playerSlot + 1),
      ).clamp(2, 4);
      _rollbackPlayerCount = targetCount;
      if (!_rollbackActive) {
        final boundPort = await _nativeRetro.startRollback(
          localSlot: c.playerSlot,
          playerCount: targetCount,
          inputDelay: _rollbackDelay < 0 ? -1 : snap.delay,
          maxRollback: _maxRollbackForConsole,
          initialFrame: snap.frame,
        );
        await _nativeRetro.applyCompressedState(snap.data, snap.frame);
        _localUdpPort = boundPort;
        _rollbackActive = true;
        if (c.hasUdpRelay) {
          unawaited(_nativeRetro.setUdpRelay(
            host: c.udpRelayHost,
            port: c.udpRelayPort,
            token: c.udpToken,
          ));
        }
        _startRollbackPacketPump();
        if (targetCount <= 2) {
          _scheduleUdpEndpointBroadcast();
        }
        c.reportTransport(ArcadeNetTransport.ggpoRollback);
        if (mounted) {
          _showToast('¡Conectado como Jugador ${c.playerSlot + 1}!');
          setState(() {});
        }
      } else {
        await _nativeRetro.setRollbackPlayerCount(targetCount);
        await _nativeRetro.applyCompressedState(snap.data, snap.frame);
        if (mounted) {
          debugPrint('[ArcadeMP] Resync aplicado en frame=${snap.frame} (${targetCount}J)');
        }
      }
    });
    c.sendRollbackReady();
    _showToast('Uniéndote a la partida…');
  }

  Future<void> _handleHostRollbackReady(int slot, int udpPort) async {
    if (!_isNativeActive || !mounted) return;
    final requiredCount = max(
      _mpHost.requiredRollbackPlayerCount,
      slot + 1,
    ).clamp(2, 4);
    if (_rollbackActive) {
      // Throttle: un rb_ready por reconexión no debe recapturar snapshot
      // (SyncHold 2200 ms) más de una vez cada 8 s, salvo que crezca el
      // número de jugadores. Sin esto, el watchdog del guest (cada ~6 s)
      // mantenía al host congelado en frame=1 para siempre.
      final now = DateTime.now();
      if (_lastHostResyncAt != null &&
          now.difference(_lastHostResyncAt!) <
              const Duration(milliseconds: 8000) &&
          requiredCount <= _rollbackPlayerCount) {
        return;
      }
      _lastHostResyncAt = now;
      final countGrew = requiredCount > _rollbackPlayerCount;
      if (countGrew) {
        _rollbackPlayerCount = requiredCount;
        await _nativeRetro.setRollbackPlayerCount(_rollbackPlayerCount);
      }
      final metrics = await _nativeRetro.getMetrics();
      _mpHost.sendRollbackSync(
        frame: metrics.currentFrame,
        delay: metrics.inputDelay.clamp(1, 5),
        playerCount: _rollbackPlayerCount,
        targetSlot: countGrew ? null : slot,
      );
      // Si se unió J3/J4 (creció el número de jugadores), sincronizamos a TODOS
      // para que J1, J2 y J3 compartan exactamente el mismo frame y puertos Multitap.
      // Si solo reconectó un jugador existente, enviamos snapshot dirigido.
      await _triggerManualResync(
        silent: true,
        targetSlot: countGrew ? null : slot,
      );
      if (_rollbackPlayerCount <= 2) {
        _lastSentUdpCandidate = '';
        _scheduleUdpEndpointBroadcast(targetSlot: slot);
      }
      if (mounted) {
        _showToast(
          countGrew
              ? 'Jugador ${slot + 1} se unió (${_rollbackPlayerCount}J activos)'
              : 'Jugador ${slot + 1} reconectado',
        );
        setState(() {});
      }
      return;
    }
    _rollbackPlayerCount = requiredCount;
    final boundPort = await _nativeRetro.startRollback(
      localSlot: 0,
      playerCount: requiredCount,
      inputDelay: _rollbackDelay,
      maxRollback: _maxRollbackForConsole,
      initialFrame: 0,
    );
    _localUdpPort = boundPort;
    _rollbackActive = true;
    final snap = await _nativeRetro.captureCompressedState();
    if (snap == null || snap.isEmpty) return;
    final startMetrics = await _nativeRetro.getMetrics();
    final syncFrame = startMetrics.currentFrame;
    if (_mpHost.hasUdpRelay) {
      unawaited(_nativeRetro.setUdpRelay(
        host: _mpHost.udpRelayHost,
        port: _mpHost.udpRelayPort,
        token: _mpHost.udpToken,
      ));
    }
    _startRollbackPacketPump();
    final initialDelay = _rollbackDelay < 0
        ? (_isHeavy3dConsole ? 3 : 2)
        : _rollbackDelay;
    _mpHost.sendRollbackSync(
      frame: syncFrame,
      delay: initialDelay,
      playerCount: requiredCount,
      targetSlot: slot,
    );
    _mpHost.sendRollbackState(
      snap,
      frame: syncFrame,
      delay: initialDelay,
      playerCount: requiredCount,
      targetSlot: slot,
    );
    if (requiredCount <= 2) {
      _scheduleUdpEndpointBroadcast(targetSlot: slot);
    }
    if (mounted) {
      _showToast('Jugador ${slot + 1} se unió a la partida');
      setState(() {});
    }
  }

  void _handleHostRollbackPacket(int slot, Uint8List packet) {
    if (!_isNativeActive) return;
    unawaited(_nativeRetro.feedRollbackPacket(packet));
  }

  Future<void> _triggerManualResync({
    bool silent = false,
    int? targetSlot,
  }) async {
    if (!_isNativeActive || _isRollbackGuest || !_mpHost.isRunning) return;
    if (_resyncInFlight) return;
    _resyncInFlight = true;
    try {
      final snap = await _nativeRetro.captureCompressedState();
      final metrics = await _nativeRetro.getMetrics();
      if (snap != null && snap.isNotEmpty) {
        _mpHost.sendRollbackState(
          snap,
          frame: metrics.currentFrame,
          delay: metrics.inputDelay.clamp(1, 5),
          playerCount: _rollbackPlayerCount,
          targetSlot: targetSlot,
        );
        if (!silent && mounted) {
          _showToast('Partida sincronizada con todos');
        }
      }
    } finally {
      _resyncInFlight = false;
    }
  }

  Future<void> _cycleRollbackDelay() async {
    HapticFeedback.selectionClick();
    // Ciclo: Auto (-1) -> 1 -> 2 -> 3 -> 4 -> Auto (-1)
    final next = _rollbackDelay < 0
        ? 1
        : (_rollbackDelay >= 4 ? -1 : _rollbackDelay + 1);
    setState(() => _rollbackDelay = next);
    await _nativeRetro.setRollbackDelay(next);
    final label = switch (next) {
      -1 => 'Automática (ideal datos móviles)',
      1 => 'Rápida (Wi-Fi)',
      2 => 'Equilibrada',
      3 => 'Suave (4G)',
      _ => 'Muy suave (datos débiles)',
    };
    _showToast('Respuesta en línea: $label');
  }

  void _sendInputBatch(List<List<int>> batch) {
    if (_isNativeActive) {
      final localSlot = _isRollbackGuest ? widget.rollbackClient!.playerSlot : 0;
      _nativeRetro.applyInputBatch(localSlot, batch);
      return;
    }
    final ctrl = _controller;
    if (ctrl == null || batch.isEmpty) return;
    // Deduplica eventos idénticos o micro-vibración analógica para no saturar
    // el puente JS único en chips MediaTek/Mali.
    final changed = <List<int>>[];
    for (final pair in batch) {
      if (pair.length < 2) continue;
      final idx = pair[0];
      final val = pair[1];
      final prev = _lastSentInputs[idx];
      if (prev == val) continue;
      if (idx >= 16 && prev != null && val != 0 && (prev - val).abs() < 1600) {
        continue;
      }
      _lastSentInputs[idx] = val;
      changed.add([idx, val]);
    }
    if (changed.isEmpty) return;
    unawaited(ctrl.runJavaScript('window.inutixBatch(${jsonEncode(changed)});'));
  }

  void _sendRemotePlayerBatch(int playerSlot, List<List<int>> batch) {
    if (_isNativeActive) {
      if (!_rollbackActive) {
        _nativeRetro.applyInputBatch(playerSlot, batch);
      }
      return;
    }
    final ctrl = _controller;
    if (ctrl == null || batch.isEmpty) return;
    unawaited(
      ctrl.runJavaScript(
        'window.inutixPlayerBatch($playerSlot,${jsonEncode(batch)});',
      ),
    );
  }

  void _releaseRemotePlayer(int playerSlot) {
    if (_isNativeActive) {
      if (playerSlot < 100) {
        _nativeRetro.releaseSlot(playerSlot);
        unawaited(_nativeRetro.notifyPeerSilent(playerSlot));
      }
      // No detener el rollback: si el guest se desconecta momentáneamente
      // (watchdog/reconexión), _handleHostRollbackReady lo re-sincroniza
      // vía _triggerManualResync. Detenerlo reiniciaba el timeline a 0
      // y el guest aplicaba snapshots de frame 0 en bucle.
      if (_mpHost.totalPlayers <= 1 && _rollbackActive) {
        unawaited(_nativeRetro.notifyPeerSilent(playerSlot));
      }
    }
    final ctrl = _controller;
    if (ctrl != null) {
      if (playerSlot < 100) {
        unawaited(ctrl.runJavaScript('window.inutixReleasePlayer($playerSlot);'));
      }
      unawaited(ctrl.runJavaScript('window.inutixRtcClosePeer($playerSlot);'));
    }
    final label = playerSlot >= 100 ? 'Espectador' : 'Jugador ${playerSlot + 1}';
    _showToast('$label desconectado');
  }

  void _setMirrorActive(bool active) {
    final ctrl = _controller;
    if (ctrl == null) return;
    unawaited(
      ctrl.runJavaScript('window.inutixSetMirror(${active ? 'true' : 'false'});'),
    );
  }

  void _handlePeerMirrorChanged(int slot, bool enabled) {
    final ctrl = _controller;
    if (ctrl == null) return;
    if (enabled && _mpHost.supportsWebRtcSignaling) {
      unawaited(
        ctrl.runJavaScript(
          'window.inutixConfigureStream(${jsonEncode(_mpHost.streamQuality.id)}, ${_mpHost.streamAudioEnabled ? 'true' : 'false'});'
          'window.inutixRtcStartPeer($slot);',
        ),
      );
    } else if (!enabled) {
      unawaited(ctrl.runJavaScript('window.inutixRtcClosePeer($slot);'));
    }
  }

  void _handleHostRtcSignal(int slot, Map<String, dynamic> sig) {
    final t = sig['t'];
    if (t == 'rtc_ice') {
      final candStr = (sig['candidate'] ?? '').toString();
      if (candStr.startsWith('inutix-udp:')) {
        final isNew = candStr != _lastPeerUdpCandidate;
        _lastPeerUdpCandidate = candStr;
        _handleUdpIceCandidate(candStr);
        if (isNew) {
          // Responder una sola vez con nuestro endpoint STUN/LAN (sin bucle infinito)
          _lastSentUdpCandidate = '';
          _scheduleUdpEndpointBroadcast(targetSlot: slot);
        }
        return;
      }
    }
    final ctrl = _controller;
    if (ctrl == null) return;
    if (t == 'rtc_answer') {
      final sdp = (sig['sdp'] ?? '').toString();
      if (sdp.isNotEmpty) {
        unawaited(
          ctrl.runJavaScript(
            'window.inutixRtcHandleAnswer($slot, ${jsonEncode(sdp)});',
          ),
        );
      }
    } else if (t == 'rtc_ice') {
      final cand = {
        'candidate': sig['candidate'],
        'sdpMid': sig['sdpMid'],
        'sdpMLineIndex': sig['sdpMLineIndex'],
      };
      unawaited(
        ctrl.runJavaScript(
          'window.inutixRtcHandleIce($slot, ${jsonEncode(cand)});',
        ),
      );
    }
  }

  void _handleHostMirrorAck(int seq) {
    final ctrl = _controller;
    if (ctrl == null) return;
    unawaited(ctrl.runJavaScript('window.inutixMirrorAck($seq);'));
  }

  void _applyHostStreamSettings({
    ArcadeStreamQuality? quality,
    bool? audioEnabled,
  }) {
    _mpHost.configureStream(quality: quality, audioEnabled: audioEnabled);
    final ctrl = _controller;
    if (ctrl != null) {
      unawaited(
        ctrl.runJavaScript(
          'window.inutixConfigureStream(${jsonEncode(_mpHost.streamQuality.id)}, ${_mpHost.streamAudioEnabled ? 'true' : 'false'});',
        ),
      );
    }
    _mpHost.sendRoomEvent('quality', value: _mpHost.streamQuality.id);
  }

  Future<void> _togglePause() async {
    HapticFeedback.selectionClick();
    final next = !_paused;
    if (_isNativeActive) {
      await _nativeRetro.setPaused(next);
      setState(() => _paused = next);
      if (_mpHost.isRunning) {
        _mpHost.sendRoomEvent(next ? 'pause' : 'resume');
      }
      _showToast(next ? 'Partida en pausa' : 'Partida reanudada');
      return;
    }
    final ctrl = _controller;
    if (ctrl == null) return;
    try {
      await ctrl.runJavaScript('window.inutixSetPaused(${next ? 'true' : 'false'});');
      setState(() => _paused = next);
      if (_mpHost.isRunning) {
        _mpHost.sendRoomEvent(next ? 'pause' : 'resume');
      }
      _showToast(next ? 'Partida en pausa' : 'Partida reanudada');
    } catch (_) {}
  }

  Widget _buildPs2ModTile(
    ArcadePs2ModsService mods,
    ArcadeModStoreService store,
    ArcadePs2ModItem mod,
  ) {
    final st = mods.statusForMod(mod.id);
    final storeDownload =
        (!mod.isCoreOnly && !mods.isAssetModInstalled(mod.id))
            ? store.findDownloadForLinkedMod(mod.id)
            : null;
    final storeState =
        storeDownload != null ? store.stateFor(storeDownload) : null;
    final (badgeText, badgeBg, badgeFg) = switch (st) {
      ArcadePs2ModStatus.appliedCore => (
          'ACTIVO',
          const Color(0xFF10B981).withValues(alpha: 0.2),
          const Color(0xFF6EE7B7),
        ),
      ArcadePs2ModStatus.appliedFile => (
          'INSTALADO ✓',
          const Color(0xFF3B82F6).withValues(alpha: 0.22),
          const Color(0xFF93C5FD),
        ),
      ArcadePs2ModStatus.coreActiveFilePending => (
          'ACTIVO',
          const Color(0xFF10B981).withValues(alpha: 0.2),
          const Color(0xFF6EE7B7),
        ),
      ArcadePs2ModStatus.pendingFile => (
          'DISPONIBLE',
          const Color(0xFF3B82F6).withValues(alpha: 0.2),
          const Color(0xFF93C5FD),
        ),
      ArcadePs2ModStatus.disabled => mod.isCoreOnly
          ? (
              'MOTOR',
              const Color(0xFF10B981).withValues(alpha: 0.14),
              const Color(0xFF6EE7B7),
            )
          : mod.hasCoreOptions
              ? (
                  'MOTOR + PACK',
                  Colors.white.withValues(alpha: 0.08),
                  Colors.white70,
                )
              : (
                  'PACK',
                  const Color(0xFF3B82F6).withValues(alpha: 0.14),
                  const Color(0xFF93C5FD),
                ),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          dense: true,
          contentPadding: EdgeInsets.zero,
          activeTrackColor: const Color(0xFF3B82F6),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  mod.title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  badgeText,
                  style: TextStyle(
                    color: badgeFg,
                    fontSize: 8.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          subtitle: Text(
            mod.description,
            style: const TextStyle(color: Colors.white60, fontSize: 11.5),
          ),
          value: mods.isEnabled(mod.id),
          onChanged: (v) => unawaited(mods.setModEnabled(mod.id, v)),
        ),
        if (storeDownload != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                  foregroundColor: const Color(0xFF93C5FD),
                  backgroundColor:
                      const Color(0xFF3B82F6).withValues(alpha: 0.14),
                ),
                onPressed: storeState == ArcadeModStoreInstallState.downloading
                    ? null
                    : () => _installStoreModAndSync(store, mods, storeDownload),
                icon: storeState == ArcadeModStoreInstallState.downloading
                    ? const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : const Icon(Icons.download_rounded, size: 14),
                label: Text(
                  storeState == ArcadeModStoreInstallState.downloading
                      ? store.statusLabelFor(storeDownload)
                      : 'Descargar (${storeDownload.sizeLabel})',
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _installStoreModAndSync(
    ArcadeModStoreService store,
    ArcadePs2ModsService mods,
    ArcadeModStoreItem item,
  ) {
    store.startBackgroundInstall(
      item,
      onComplete: (res) {
        if (!mounted) return;
        if (res.success) {
          if (_isNativeActive && res.appliedCoreOptions.isNotEmpty) {
            unawaited(
              _nativeRetro.setPs2Mods(
                widescreen: mods.widescreenEnabled,
                hdTextures: mods.hdTexturesEnabled,
                drawDistance: mods.drawDistanceEnabled,
                fastBoot: mods.noLoadingScreensEnabled,
              ),
            );
          }
          _showToast('Instalado: ${item.name}');
        } else {
          _showToast(res.error ?? 'No se pudo instalar ${item.name}');
        }
      },
    );
  }

  Widget _buildStoreModTile(
    ArcadeModStoreService store,
    ArcadePs2ModsService mods,
    ArcadeModStoreItem item, {
    VoidCallback? onActivateEdition,
  }) {
    final st = store.stateFor(item);
    final isActiveEdition =
        item.isDirectlyBootableRomEdition && store.activeModdedRomId == item.id;
    final statusLabel = isActiveEdition
        ? 'Edición activa ✓'
        : store.statusLabelFor(item);
    final (badgeBg, badgeFg) = switch (st) {
      ArcadeModStoreInstallState.installed => (
          const Color(0xFF10B981).withValues(alpha: 0.22),
          const Color(0xFF6EE7B7),
        ),
      ArcadeModStoreInstallState.downloading => (
          const Color(0xFF3B82F6).withValues(alpha: 0.22),
          const Color(0xFF93C5FD),
        ),
      ArcadeModStoreInstallState.pending => (
          const Color(0xFFF59E0B).withValues(alpha: 0.2),
          const Color(0xFFFCD34D),
        ),
      ArcadeModStoreInstallState.reference => (
          Colors.white.withValues(alpha: 0.1),
          Colors.white70,
        ),
      ArcadeModStoreInstallState.error => (
          const Color(0xFFEF4444).withValues(alpha: 0.2),
          const Color(0xFFFCA5A5),
        ),
      ArcadeModStoreInstallState.available => (
          const Color(0xFF2563EB).withValues(alpha: 0.2),
          const Color(0xFF93C5FD),
        ),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${item.category} · ${item.sizeLabel}',
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 10.5,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  item.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white60,
                    fontSize: 10.8,
                  ),
                ),
                const SizedBox(height: 4),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    statusLabel,
                    style: TextStyle(
                      color: badgeFg,
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (st == ArcadeModStoreInstallState.downloading) ...[
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: store.progressFor(item.id) > 0
                          ? store.progressFor(item.id)
                          : null,
                      minHeight: 3,
                      backgroundColor: Colors.white.withValues(alpha: 0.12),
                      color: const Color(0xFF3B82F6),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (st == ArcadeModStoreInstallState.installed)
            if (item.isDirectlyBootableRomEdition && !isActiveEdition && onActivateEdition != null)
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  backgroundColor: const Color(0xFF10B981).withValues(alpha: 0.25),
                  foregroundColor: const Color(0xFF6EE7B7),
                ),
                onPressed: onActivateEdition,
                icon: const Icon(Icons.play_arrow_rounded, size: 15),
                label: const Text('Usar', style: TextStyle(fontSize: 10.5)),
              )
            else
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Icon(
                  Icons.check_circle_rounded,
                  color: Color(0xFF10B981),
                  size: 20,
                ),
              )
          else if (st == ArcadeModStoreInstallState.pending)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Icon(
                Icons.schedule_rounded,
                color: Color(0xFFFCD34D),
                size: 18,
              ),
            )
          else if (st == ArcadeModStoreInstallState.reference)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                foregroundColor: Colors.white70,
              ),
              onPressed: () => unawaited(
                launchUrl(
                  Uri.parse(item.sourceUrl),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              child: const Text('Ver', style: TextStyle(fontSize: 10.5)),
            )
          else
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                backgroundColor:
                    const Color(0xFF2563EB).withValues(alpha: 0.35),
                foregroundColor: Colors.white,
              ),
              onPressed: st == ArcadeModStoreInstallState.downloading
                  ? null
                  : () => _installStoreModAndSync(store, mods, item),
              icon: st == ArcadeModStoreInstallState.downloading
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 1.8),
                    )
                  : const Icon(Icons.download_rounded, size: 14),
              label: Text(
                st == ArcadeModStoreInstallState.downloading
                    ? '${(store.progressFor(item.id) * 100).round()}%'
                    : 'Descargar',
                style: const TextStyle(fontSize: 10.5),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _initCheatsForSession() async {
    if (!_isNativeActive) return;
    final supports = await _nativeRetro.supportsCheats();
    final applied = supports
        ? await ArcadeCheatsService.applyActiveMemoryCheats(
            game: widget.game,
            native: _nativeRetro,
          )
        : 0;
    if (!mounted) return;
    setState(() {
      _supportsMemoryCheats = supports;
      _activeMemoryCheatsCount = applied;
    });
    if (applied > 0) {
      _showToast('$applied truco${applied == 1 ? '' : 's'} activo${applied == 1 ? '' : 's'}');
    }
  }

  String _aspectModeLabel(String mode) {
    switch (mode) {
      case 'stretch':
        return 'Completa';
      case 'wide':
        return '16:9';
      default:
        return 'Original';
    }
  }

  void _cycleAspectMode() {
    HapticFeedback.selectionClick();
    final next = switch (_ctrlCfg.aspectMode) {
      'stretch' => 'wide',
      'wide' => 'original',
      _ => 'stretch',
    };
    _updateControlConfig(_ctrlCfg.copyWith(aspectMode: next));
    _showToast('Pantalla: ${_aspectModeLabel(next)}');
  }

  Future<void> _injectCheatSequence(ArcadeCheatEntry cheat) async {
    if (!_isNativeActive || _injectingCheat || cheat.sequence.isEmpty) return;
    _injectingCheat = true;
    _showToast('Activando: ${cheat.title}…');
    try {
      // Asegurar que el juego esté activo (sin pausa) y el stick en reposo.
      await _nativeRetro.setPaused(false);
      _nativeRetro.setAnalog(slot: 0, lx: 0, ly: 0, rx: 0, ry: 0);
      await _nativeRetro.setDirectInputMask(0, 0);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      for (final btnIdx in cheat.sequence) {
        if (!mounted || !_isNativeActive) break;
        await _nativeRetro.setDirectInputMask(0, 1 << btnIdx);
        await Future<void>.delayed(const Duration(milliseconds: 75));
        await _nativeRetro.setDirectInputMask(0, 0);
        await Future<void>.delayed(const Duration(milliseconds: 75));
      }
      if (mounted) {
        await _nativeRetro.setDirectInputMask(0, 0);
        _showToast('Truco enviado: ${cheat.title}');
      }
    } finally {
      _injectingCheat = false;
    }
  }

  Future<void> _openUniversalCheatsSheet() async {
    HapticFeedback.selectionClick();
    setState(() => _menuOpen = false);
    if (_isNativeActive && !_rollbackActive) {
      unawaited(_nativeRetro.setPaused(true));
    }
    final curated = ArcadeCheatsService.curatedCheatsForGame(widget.game);
    var custom = await ArcadeCheatsService.loadCustomCheats(widget.game.id);
    final enabledIds =
        await ArcadeCheatsService.loadEnabledMemoryCheatIds(widget.game.id);
    if (!mounted) return;

    ArcadeCheatEntry? selectedSequenceCheat;
    String searchQuery = '';
    String selectedCategory = 'Todos';
    bool showAddForm = false;
    final titleCtrl = TextEditingController();
    final codeCtrl = TextEditingController();
    final console = ArcadeCatalogService.consoleById(widget.game.consoleId);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF101218),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final allCheats = [...curated, ...custom];
            final categories = <String>{
              'Todos',
              ...allCheats.map((c) => c.category),
              if (custom.isNotEmpty) 'Mis códigos',
            }.toList(growable: false);
            if (!categories.contains(selectedCategory)) {
              selectedCategory = 'Todos';
            }
            final q = searchQuery.trim().toLowerCase();
            final filtered = allCheats.where((c) {
              if (selectedCategory == 'Mis códigos' && !c.isCustom) {
                return false;
              } else if (selectedCategory != 'Todos' &&
                  selectedCategory != 'Mis códigos' &&
                  c.category != selectedCategory) {
                return false;
              }
              if (q.isEmpty) return true;
              return c.title.toLowerCase().contains(q) ||
                  c.subtitle.toLowerCase().contains(q) ||
                  c.category.toLowerCase().contains(q) ||
                  c.code.toLowerCase().contains(q);
            }).toList(growable: false);

            Future<void> syncMemoryCheats() async {
              await ArcadeCheatsService.saveEnabledMemoryCheatIds(
                widget.game.id,
                enabledIds,
              );
              final applied = _isNativeActive
                  ? await ArcadeCheatsService.applyActiveMemoryCheats(
                      game: widget.game,
                      native: _nativeRetro,
                      enabledOverride: enabledIds,
                      customOverride: custom,
                    )
                  : enabledIds.length;
              if (mounted) {
                setState(() => _activeMemoryCheatsCount = applied);
              }
            }

            final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 16 + bottomInset),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.bolt_rounded,
                          color: Color(0xFFF59E0B),
                          size: 22,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Trucos · ${widget.game.title}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              Text(
                                '${console.shortName} · ${allCheats.length} disponibles'
                                '${_activeMemoryCheatsCount > 0 ? ' · $_activeMemoryCheatsCount activos' : ''}',
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () {
                            setModalState(() => showAddForm = !showAddForm);
                          },
                          style: TextButton.styleFrom(
                            foregroundColor: const Color(0xFFFCD34D),
                            backgroundColor:
                                const Color(0xFFF59E0B).withValues(alpha: 0.16),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          icon: Icon(
                            showAddForm
                                ? Icons.close_rounded
                                : Icons.add_rounded,
                            size: 16,
                          ),
                          label: Text(
                            showAddForm ? 'Cancelar' : 'Código',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          onPressed: () => Navigator.of(sheetCtx).pop(),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                    if (showAddForm) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: const Color(0xFFF59E0B).withValues(alpha: 0.4),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              'Agregar código personalizado (${console.shortName})',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: titleCtrl,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                              ),
                              decoration: InputDecoration(
                                hintText: 'Nombre (ej. Vidas infinitas)',
                                hintStyle: const TextStyle(color: Colors.white38),
                                filled: true,
                                fillColor: Colors.black38,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: codeCtrl,
                              style: const TextStyle(
                                color: Color(0xFF93C5FD),
                                fontSize: 13,
                                fontFamily: 'monospace',
                              ),
                              decoration: InputDecoration(
                                hintText: ArcadeCheatsService.codeHintForConsole(
                                  widget.game.consoleId,
                                ),
                                hintStyle: const TextStyle(color: Colors.white38),
                                filled: true,
                                fillColor: Colors.black38,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(10),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            FilledButton.icon(
                              onPressed: () async {
                                final rawCode = codeCtrl.text.trim();
                                if (rawCode.isEmpty) return;
                                final name = titleCtrl.text.trim().isEmpty
                                    ? 'Código ${custom.length + 1}'
                                    : titleCtrl.text.trim();
                                final entry = ArcadeCheatEntry(
                                  id: 'custom_${DateTime.now().millisecondsSinceEpoch}',
                                  title: name,
                                  subtitle: 'Código personalizado · ${console.shortName}',
                                  category: 'Mis códigos',
                                  kind: ArcadeCheatKind.memoryCode,
                                  code: rawCode,
                                  isCustom: true,
                                );
                                custom = [...custom, entry];
                                enabledIds.add(entry.id);
                                await ArcadeCheatsService.saveCustomCheats(
                                  widget.game.id,
                                  custom,
                                );
                                await syncMemoryCheats();
                                titleCtrl.clear();
                                codeCtrl.clear();
                                setModalState(() {
                                  showAddForm = false;
                                  selectedCategory = 'Todos';
                                });
                              },
                              icon: const Icon(Icons.check_rounded, size: 16),
                              label: const Text('Guardar y activar código'),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    // Buscador instantáneo
                    TextField(
                      onChanged: (v) => setModalState(() => searchQuery = v),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(
                          Icons.search_rounded,
                          color: Colors.white54,
                          size: 18,
                        ),
                        hintText: 'Buscar truco (jetpack, vidas, armas, dinero…)',
                        hintStyle: const TextStyle(
                          color: Colors.white38,
                          fontSize: 12.5,
                        ),
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.06),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    if (categories.length > 2) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 30,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: categories.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 6),
                          itemBuilder: (_, idx) {
                            final cat = categories[idx];
                            final active = cat == selectedCategory;
                            return ChoiceChip(
                              label: Text(
                                cat,
                                style: TextStyle(
                                  color: active ? Colors.black : Colors.white70,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              selected: active,
                              selectedColor: const Color(0xFFFCD34D),
                              backgroundColor: Colors.white.withValues(alpha: 0.07),
                              side: BorderSide.none,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setModalState(() => selectedCategory = cat),
                            );
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.of(context).size.height * 0.46,
                      ),
                      child: filtered.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.code_rounded,
                                      color: Colors.white38,
                                      size: 32,
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      searchQuery.isNotEmpty
                                          ? 'Sin resultados para "$searchQuery"'
                                          : 'Aún no hay trucos preinstalados para este título.',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    const Text(
                                      'Toca "+ Código" arriba para agregar cualquier código GameShark, Action Replay o Game Genie.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: Colors.white54,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : ListView.separated(
                              shrinkWrap: true,
                              itemCount: filtered.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 6),
                              itemBuilder: (_, idx) {
                                final cheat = filtered[idx];
                                final isMemEnabled =
                                    enabledIds.contains(cheat.id);
                                return InkWell(
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: () async {
                                    if (cheat.isSequence) {
                                      selectedSequenceCheat = cheat;
                                      Navigator.of(sheetCtx).pop();
                                    } else {
                                      HapticFeedback.selectionClick();
                                      if (isMemEnabled) {
                                        enabledIds.remove(cheat.id);
                                      } else {
                                        enabledIds.add(cheat.id);
                                      }
                                      setModalState(() {});
                                      await syncMemoryCheats();
                                    }
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 9,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isMemEnabled
                                          ? const Color(0xFF10B981)
                                              .withValues(alpha: 0.14)
                                          : Colors.white.withValues(alpha: 0.05),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: isMemEnabled
                                            ? const Color(0xFF34D399)
                                                .withValues(alpha: 0.5)
                                            : Colors.white
                                                .withValues(alpha: 0.1),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Flexible(
                                                    child: Text(
                                                      cheat.title,
                                                      style: const TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 13,
                                                        fontWeight:
                                                            FontWeight.w800,
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Container(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 1.5,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: (cheat.isSequence
                                                              ? const Color(
                                                                  0xFFF59E0B)
                                                              : const Color(
                                                                  0xFF10B981))
                                                          .withValues(
                                                              alpha: 0.18),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              6),
                                                    ),
                                                    child: Text(
                                                      cheat.category,
                                                      style: TextStyle(
                                                        color: cheat.isSequence
                                                            ? const Color(
                                                                0xFFFCD34D)
                                                            : const Color(
                                                                0xFF6EE7B7),
                                                        fontSize: 9.5,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              if (cheat.subtitle.isNotEmpty) ...[
                                                const SizedBox(height: 2),
                                                Text(
                                                  cheat.subtitle,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    color: Colors.white60,
                                                    fontSize: 11,
                                                  ),
                                                ),
                                              ],
                                              const SizedBox(height: 2),
                                              Text(
                                                cheat.isSequence
                                                    ? cheat.comboDisplay
                                                    : cheat.code,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  color: Color(0xFF93C5FD),
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w600,
                                                  fontFamily: 'monospace',
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        if (cheat.isCustom)
                                          IconButton(
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: () async {
                                              custom = custom
                                                  .where(
                                                      (e) => e.id != cheat.id)
                                                  .toList(growable: false);
                                              enabledIds.remove(cheat.id);
                                              await ArcadeCheatsService
                                                  .saveCustomCheats(
                                                widget.game.id,
                                                custom,
                                              );
                                              await syncMemoryCheats();
                                              setModalState(() {});
                                            },
                                            icon: const Icon(
                                              Icons.delete_outline_rounded,
                                              color: Colors.redAccent,
                                              size: 18,
                                            ),
                                          ),
                                        if (cheat.isSequence)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 6,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFF2563EB),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: const Text(
                                              'Activar',
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                          )
                                        else
                                          Switch.adaptive(
                                            value: isMemEnabled,
                                            activeTrackColor:
                                                const Color(0xFF10B981),
                                            onChanged: (val) async {
                                              HapticFeedback.selectionClick();
                                              if (val) {
                                                enabledIds.add(cheat.id);
                                              } else {
                                                enabledIds.remove(cheat.id);
                                              }
                                              setModalState(() {});
                                              await syncMemoryCheats();
                                            },
                                          ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                    if (!_supportsMemoryCheats &&
                        allCheats.any((c) => c.isMemory)) ...[
                      const SizedBox(height: 6),
                      const Text(
                        'Nota: los códigos de memoria se aplican en núcleos Libretro compatibles.',
                        style: TextStyle(color: Colors.white38, fontSize: 10.5),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );

    titleCtrl.dispose();
    codeCtrl.dispose();

    if (mounted && _isNativeActive && !_rollbackActive && !_paused) {
      unawaited(_nativeRetro.setPaused(false));
    }
    if (selectedSequenceCheat != null && mounted) {
      unawaited(_injectCheatSequence(selectedSequenceCheat!));
    }
  }

  Future<void> _openPs2ModsSheet() async {
    HapticFeedback.selectionClick();
    setState(() => _menuOpen = false);
    final mods = ArcadePs2ModsService.instance;
    final store = ArcadeModStoreService.instance;
    await Future.wait([mods.ensureLoaded(), store.ensureLoaded()]);
    if (_isNativeActive && !_rollbackActive) {
      unawaited(_nativeRetro.setPaused(true));
    }
    if (!mounted) return;
    final searchCtrl = TextEditingController();
    Timer? debounce;
    var debouncedQuery = '';
    var selectedCategory = 'Todos';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF101218),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return ListenableBuilder(
              listenable: Listenable.merge([mods, store]),
              builder: (context, _) {
                final recommendedPreset =
                    ArcadePs2ModsService.recommendedPresetForTier(mods.deviceTier);
                final baseMods = mods.baseMods;
                final fileMods = mods.fileAndHybridMods;
                final storeResults = store
                    .search(
                      query: debouncedQuery,
                      category: selectedCategory,
                    )
                    .where(
                      (item) =>
                          !item.isReference &&
                          !item.targetFile.toLowerCase().endsWith('.cpp') &&
                          !item.targetFile.toLowerCase().endsWith('.md'),
                    )
                    .toList();
                final categories = <String>['Todos', ...store.categories];
                final screenH = MediaQuery.of(context).size.height;
                final viewInsetsBottom = MediaQuery.of(context).viewInsets.bottom;
                return SafeArea(
                  child: SizedBox(
                    height: (screenH * 0.90).clamp(260.0, screenH),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        18,
                        12,
                        18,
                        12 + viewInsetsBottom,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 32,
                                height: 32,
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: const Color(0xFF3B82F6)
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                child: Image.asset(
                                  'assets/logo.png',
                                  fit: BoxFit.contain,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Text(
                                          'INUTIX',
                                          style: TextStyle(
                                            color: Color(0xFF60A5FA),
                                            fontSize: 10,
                                            fontWeight: FontWeight.w900,
                                            letterSpacing: 1.8,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF3B82F6)
                                                .withValues(alpha: 0.2),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            '${mods.mods.where((m) => mods.isEnabled(m.id)).length}/${mods.mods.length} activos',
                                            style: const TextStyle(
                                              color: Color(0xFF93C5FD),
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const Text(
                                      'Mods GTA San Andreas (PS2)',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: 'Restablecer mods',
                                onPressed: () =>
                                    unawaited(mods.resetDefaults()),
                                icon: const Icon(
                                  Icons.restart_alt_rounded,
                                  color: Colors.white70,
                                  size: 20,
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                onPressed: () => Navigator.of(sheetCtx).pop(),
                                icon: const Icon(
                                  Icons.close_rounded,
                                  color: Colors.white70,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Expanded(
                            child: ListView(
                              children: [
                                TextField(
                                  controller: searchCtrl,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                  ),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    hintText:
                                        'Buscar mods (ej. GTA V, Dragon Ball, 60 FPS)...',
                                    hintStyle: const TextStyle(
                                      color: Colors.white38,
                                      fontSize: 12.2,
                                    ),
                                    prefixIcon: const Icon(
                                      Icons.search_rounded,
                                      color: Colors.white54,
                                      size: 18,
                                    ),
                                    suffixIcon: searchCtrl.text.isEmpty
                                        ? null
                                        : IconButton(
                                            icon: const Icon(
                                              Icons.clear_rounded,
                                              color: Colors.white54,
                                              size: 16,
                                            ),
                                            onPressed: () {
                                              debounce?.cancel();
                                              searchCtrl.clear();
                                              setSheetState(
                                                () => debouncedQuery = '',
                                              );
                                            },
                                          ),
                                    filled: true,
                                    fillColor:
                                        Colors.white.withValues(alpha: 0.06),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      borderSide: BorderSide(
                                        color: Colors.white
                                            .withValues(alpha: 0.12),
                                      ),
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      borderSide: BorderSide(
                                        color: Colors.white
                                            .withValues(alpha: 0.12),
                                      ),
                                    ),
                                  ),
                                  onChanged: (val) {
                                    debounce?.cancel();
                                    debounce = Timer(
                                      const Duration(milliseconds: 180),
                                      () {
                                        if (sheetCtx.mounted) {
                                          setSheetState(
                                            () => debouncedQuery = val,
                                          );
                                        }
                                      },
                                    );
                                  },
                                ),
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 30,
                                  child: ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: categories.length,
                                    separatorBuilder: (_, __) =>
                                        const SizedBox(width: 6),
                                    itemBuilder: (_, idx) {
                                      final cat = categories[idx];
                                      final selected = selectedCategory == cat;
                                      return ChoiceChip(
                                        visualDensity: VisualDensity.compact,
                                        label: Text(
                                          cat,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: selected
                                                ? Colors.white
                                                : Colors.white70,
                                          ),
                                        ),
                                        selected: selected,
                                        selectedColor: const Color(0xFF2563EB),
                                        backgroundColor: Colors.white
                                            .withValues(alpha: 0.06),
                                        showCheckmark: false,
                                        onSelected: (_) => setSheetState(
                                          () => selectedCategory = cat,
                                        ),
                                      );
                                    },
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    for (final p
                                        in ArcadePs2ModPreset.values) ...[
                                      Expanded(
                                        child: Padding(
                                          padding: EdgeInsets.only(
                                            right: p !=
                                                    ArcadePs2ModPreset
                                                        .hyperrealistic
                                                ? 6
                                                : 0,
                                          ),
                                          child: ChoiceChip(
                                            label: Center(
                                              child: Text(
                                                p.label,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: mods.preset == p
                                                      ? Colors.white
                                                      : Colors.white70,
                                                ),
                                              ),
                                            ),
                                            selected: mods.preset == p,
                                            selectedColor:
                                                const Color(0xFF2563EB),
                                            backgroundColor: Colors.white
                                                .withValues(alpha: 0.06),
                                            side: BorderSide(
                                              color: p == recommendedPreset
                                                  ? const Color(0xFF10B981)
                                                      .withValues(alpha: 0.65)
                                                  : Colors.white
                                                      .withValues(alpha: 0.12),
                                            ),
                                            showCheckmark: false,
                                            onSelected: (_) =>
                                                unawaited(mods.setPreset(p)),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF10B981)
                                            .withValues(alpha: 0.18),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        'RECOMENDADO: ${recommendedPreset.label.toUpperCase()}',
                                        style: const TextStyle(
                                          color: Color(0xFF6EE7B7),
                                          fontSize: 9,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    if (mods.isHyperOnLowTier)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFF59E0B)
                                              .withValues(alpha: 0.22),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: const Text(
                                          'GAMA BAJA: DRAW DISTANCE Y UPSCALE LIMITADOS',
                                          style: TextStyle(
                                            color: Color(0xFFFCD34D),
                                            fontSize: 9,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  mods.preset.description,
                                  style: const TextStyle(
                                    color: Colors.white60,
                                    fontSize: 11.2,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                if (store
                                    .installedModdedRomEditions.isNotEmpty) ...[
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 10),
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF1D4ED8)
                                          .withValues(alpha: 0.16),
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: const Color(0xFF60A5FA)
                                            .withValues(alpha: 0.4),
                                      ),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'EDICIÓN ACTIVA DE GTA SA',
                                          style: TextStyle(
                                            color: Color(0xFF93C5FD),
                                            fontSize: 10,
                                            fontWeight: FontWeight.w900,
                                            letterSpacing: 0.8,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 6,
                                          children: [
                                            ChoiceChip(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              label: const Text(
                                                'Original (San Andreas)',
                                                style: TextStyle(fontSize: 11),
                                              ),
                                              selected:
                                                  store.activeModdedRomId ==
                                                      null,
                                              selectedColor:
                                                  const Color(0xFF2563EB),
                                              showCheckmark: false,
                                              onSelected: (_) async {
                                                await store.setActiveModdedRom(
                                                  null,
                                                );
                                                if (sheetCtx.mounted) {
                                                  Navigator.of(sheetCtx).pop();
                                                }
                                                await _bootEmulator();
                                              },
                                            ),
                                            for (final ed in store
                                                .installedModdedRomEditions)
                                              ChoiceChip(
                                                visualDensity:
                                                    VisualDensity.compact,
                                                label: Text(
                                                  ed.name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                  ),
                                                ),
                                                selected:
                                                    store.activeModdedRomId ==
                                                        ed.id,
                                                selectedColor:
                                                    const Color(0xFF10B981),
                                                showCheckmark: false,
                                                onSelected: (_) async {
                                                  await store
                                                      .setActiveModdedRom(
                                                    ed.id,
                                                  );
                                                  if (sheetCtx.mounted) {
                                                    Navigator.of(sheetCtx)
                                                        .pop();
                                                  }
                                                  await _bootEmulator();
                                                },
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                Padding(
                                  padding:
                                      const EdgeInsets.only(top: 2, bottom: 6),
                                  child: Text(
                                    'TIENDA DE MODS · ${storeResults.length} disponibles',
                                    style: const TextStyle(
                                      color: Color(0xFF93C5FD),
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.8,
                                    ),
                                  ),
                                ),
                                if (storeResults.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.only(bottom: 10),
                                    child: Text(
                                      'Sin mods coincidentes para tu búsqueda.',
                                      style: TextStyle(
                                        color: Colors.white54,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  )
                                else
                                  for (final item in storeResults)
                                    _buildStoreModTile(
                                      store,
                                      mods,
                                      item,
                                      onActivateEdition:
                                          item.isDirectlyBootableRomEdition
                                              ? () async {
                                                  await store
                                                      .setActiveModdedRom(
                                                    item.id,
                                                  );
                                                  if (sheetCtx.mounted) {
                                                    Navigator.of(sheetCtx)
                                                        .pop();
                                                  }
                                                  await _bootEmulator();
                                                }
                                              : null,
                                    ),
                                const Divider(
                                  color: Colors.white12,
                                  height: 18,
                                ),
                                Padding(
                                  padding:
                                      const EdgeInsets.only(top: 4, bottom: 2),
                                  child: Text(
                                    'MEJORAS DEL MOTOR · ${baseMods.length} instantáneas',
                                    style: const TextStyle(
                                      color: Color(0xFF6EE7B7),
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.8,
                                    ),
                                  ),
                                ),
                                for (final mod in baseMods)
                                  _buildPs2ModTile(mods, store, mod),
                                const Divider(
                                  color: Colors.white12,
                                  height: 18,
                                ),
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 2),
                                  child: Text(
                                    'PACKS Y PARCHES AVANZADOS · ${fileMods.length} disponibles',
                                    style: const TextStyle(
                                      color: Color(0xFF93C5FD),
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.8,
                                    ),
                                  ),
                                ),
                                for (final mod in fileMods)
                                  _buildPs2ModTile(mods, store, mod),
                              ],
                            ),
                          ),
                          if (mods.lastError != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              mods.lastError!,
                              style: const TextStyle(
                                color: Color(0xFFFCA5A5),
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              if (mods.modPackUrl.isNotEmpty) ...[
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: mods.isDownloading
                                        ? null
                                        : () =>
                                            unawaited(mods.downloadModPack()),
                                    icon: mods.isDownloading
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.download_rounded,
                                            size: 18,
                                          ),
                                    label: Text(
                                      mods.isDownloading
                                          ? '${(mods.downloadProgress * 100).round()}%'
                                          : 'Descargar pack',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                              ],
                              Expanded(
                                child: FilledButton.icon(
                                  onPressed: () async {
                                    final supportDir =
                                        await getApplicationSupportDirectory();
                                    await mods.applyModsToRomDir(
                                      romDir: widget.romFile.parent,
                                      systemDir: Directory(
                                        '${supportDir.path}/retro_system',
                                      ),
                                    );
                                    if (_isNativeActive) {
                                      await _nativeRetro.setPs2Mods(
                                        widescreen: mods.widescreenEnabled,
                                        hdTextures: mods.hdTexturesEnabled,
                                        drawDistance: mods.drawDistanceEnabled,
                                        fastBoot: mods.noLoadingScreensEnabled,
                                      );
                                    }
                                    if (sheetCtx.mounted) {
                                      Navigator.of(sheetCtx).pop();
                                    }
                                    _showToast('Mods aplicados');
                                  },
                                  icon:
                                      const Icon(Icons.check_rounded, size: 18),
                                  label: const Text('Aplicar'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
    debounce?.cancel();
    searchCtrl.dispose();
    if (mounted && _isNativeActive && !_rollbackActive && !_paused) {
      unawaited(_nativeRetro.setPaused(false));
    }
  }

  Future<void> _openMultiplayerSheet() async {
    HapticFeedback.selectionClick();
    if (!mounted) return;
    setState(() => _menuOpen = false);
    final accent = AppColors.accentFor(context);
    var starting = false;
    var autoTriggered = false;
    String? startErr;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF101218),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            Future<void> launchUnified({bool forceLan = false}) async {
              if (starting) return;
              setSheetState(() {
                starting = true;
                startErr = null;
              });
              final console =
                  ArcadeCatalogService.consoleById(widget.game.consoleId);
              final hostName = ProfileService.instance.activeProfile.name;

              var ok = false;
              final npMode = _isNativeActive ? 'rollback' : 'stream';
              if (!forceLan) {
                ok = await _mpHost.startOnline(
                  game: widget.game,
                  console: console,
                  hostName: hostName,
                  netplayMode: npMode,
                  onInput: _sendRemotePlayerBatch,
                  onPlayerDisconnected: _releaseRemotePlayer,
                  onMirrorNeedChanged: _setMirrorActive,
                );
                // Respaldo automático a Wi-Fi Local si no hay internet ahora
                if (!ok) {
                  final onlineErr = _mpHost.lastError;
                  final lanOk = await _mpHost.start(
                    game: widget.game,
                    console: console,
                    hostName: hostName,
                    netplayMode: npMode,
                    onInput: _sendRemotePlayerBatch,
                    onPlayerDisconnected: _releaseRemotePlayer,
                    onMirrorNeedChanged: _setMirrorActive,
                  );
                  if (lanOk) {
                    ok = true;
                    _showToast(
                      'Sin internet · Sala Wi-Fi local lista (${_mpHost.code})',
                    );
                  } else {
                    startErr = onlineErr ??
                        'No se pudo abrir la sala Multijugador';
                  }
                } else {
                  _showToast('Sala lista · Código ${_mpHost.code}');
                }
              } else {
                ok = await _mpHost.start(
                  game: widget.game,
                  console: console,
                  hostName: hostName,
                  netplayMode: npMode,
                  onInput: _sendRemotePlayerBatch,
                  onPlayerDisconnected: _releaseRemotePlayer,
                  onMirrorNeedChanged: _setMirrorActive,
                );
                if (ok) {
                  _showToast('Sala Wi-Fi local lista · Código ${_mpHost.code}');
                } else {
                  startErr = 'No se pudo abrir la sala en Wi-Fi local';
                }
              }

              if (!sheetCtx.mounted) return;
              setSheetState(() => starting = false);
            }

            if (!_mpHost.isRunning && !autoTriggered && !starting) {
              autoTriggered = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (sheetCtx.mounted && !_mpHost.isRunning) {
                  unawaited(launchUnified());
                }
              });
            }

            return AnimatedBuilder(
              animation: _mpHost,
              builder: (context, _) {
                final room = _mpHost.roomDescriptor;
                final players = _mpHost.connectedPlayers;
                final isOnline = _mpHost.isOnline;

                return SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Icon(
                              isOnline
                                  ? Icons.public_rounded
                                  : Icons.groups_rounded,
                              color: accent,
                              size: 22,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _mpHost.isRunning
                                        ? (isOnline
                                            ? 'Sala Multijugador En Línea'
                                            : 'Sala Multijugador Wi-Fi Local')
                                        : 'Sala Multijugador',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  Text(
                                    _mpHost.isRunning
                                        ? '${widget.game.title} · ${_mpHost.totalPlayers}/4 jugadores'
                                        : 'Conectando sala para hasta 4 jugadores…',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFF94A3B8),
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_mpHost.isRunning)
                              TextButton(
                                onPressed: () async {
                                  final ctrl = _controller;
                                  if (ctrl != null) {
                                    unawaited(ctrl.runJavaScript(
                                      'window.inutixRtcCloseAll && window.inutixRtcCloseAll();'
                                      'window.inutixSetMirror && window.inutixSetMirror(false);',
                                    ));
                                  }
                                  await _mpHost.stop();
                                  if (sheetCtx.mounted) {
                                    Navigator.of(sheetCtx).pop();
                                  }
                                  _showToast('Sala Multijugador cerrada');
                                },
                                child: const Text(
                                  'Cerrar sala',
                                  style: TextStyle(
                                    color: AppColors.liveRed,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (!widget.game.isMultiplayer)
                          Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0x22F59E0B),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: const Color(0x66F59E0B),
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(
                                  Icons.info_outline_rounded,
                                  color: Color(0xFFFBBF24),
                                  size: 18,
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Text(
                                    'Este título es de 1 jugador (${ArcadeCatalogService.consoleById(widget.game.consoleId).shortName}). Puedes abrir la sala para compartir la Pantalla Espejo o turnarse el control.',
                                    style: const TextStyle(
                                      color: Color(0xFFFDE68A),
                                      fontSize: 11.5,
                                      height: 1.35,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        else
                          Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0x224F46E5),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: const Color(0x666366F1),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.verified_rounded,
                                  color: Color(0xFFA5B4FC),
                                  size: 17,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Compatible hasta ${widget.game.maxPlayers} jugadores'
                                    '${widget.game.multiplayerNote.isNotEmpty ? ' · ${widget.game.multiplayerNote}' : ''}',
                                    style: const TextStyle(
                                      color: Color(0xFFE0E7FF),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),

                        // Estado unificado: auto-crea sala sin abrumar con menús
                        if (!_mpHost.isRunning) ...[
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 20,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.05),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.12),
                              ),
                            ),
                            child: starting
                                ? Column(
                                    children: [
                                      SizedBox(
                                        width: 26,
                                        height: 26,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.5,
                                          color: accent,
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      const Text(
                                        'Creando sala Multijugador…',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  )
                                : Column(
                                    children: [
                                      if (startErr != null)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(bottom: 12),
                                          child: Text(
                                            startErr!,
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                              color: AppColors.liveRed,
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      FilledButton.icon(
                                        onPressed: () => launchUnified(),
                                        icon: const Icon(Icons.refresh_rounded),
                                        label: const Text(
                                          'Reintentar crear sala',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ] else ...[
                          if (room != null)
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.05),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.4),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(6),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: QrImageView(
                                      data: room.toQrPayload(isOnline: isOnline),
                                      size: 88,
                                      padding: EdgeInsets.zero,
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          isOnline
                                              ? 'CÓDIGO EN LÍNEA'
                                              : 'CÓDIGO LOCAL WI-FI',
                                          style: const TextStyle(
                                            color: Color(0xFF94A3B8),
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 1.0,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Row(
                                          children: [
                                            Text(
                                              _mpHost.code,
                                              style: TextStyle(
                                                color: accent,
                                                fontSize: isOnline ? 24 : 28,
                                                fontWeight: FontWeight.w900,
                                                letterSpacing: 3,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            IconButton(
                                              tooltip: 'Copiar código',
                                              icon: const Icon(
                                                Icons.copy_rounded,
                                                size: 18,
                                                color: Colors.white70,
                                              ),
                                              onPressed: () {
                                                Clipboard.setData(
                                                  ClipboardData(
                                                      text: _mpHost.code),
                                                );
                                                _showToast(
                                                  'Código ${_mpHost.code} copiado',
                                                );
                                              },
                                            ),
                                          ],
                                        ),
                                        Text(
                                          isOnline
                                              ? 'En línea · Listo para jugar'
                                              : 'Wi-Fi local · ${_mpHost.addressLabel}',
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          isOnline
                                              ? 'Tu amigo abre Arcade → ícono 👥 y escanea este QR o ingresa el código.'
                                              : 'Modo Wi-Fi local (<8 ms). Tu amigo escanea el QR o toca tu sala en Arcade.',
                                          style: const TextStyle(
                                            color: Color(0xFF94A3B8),
                                            fontSize: 11,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          const SizedBox(height: 14),
                          // ── Opciones Pro de Red (estilo Parsec / GGPO / RetroArch) ──
                          const Text(
                            'Opciones de partida',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final q in ArcadeStreamQuality.values)
                                ChoiceChip(
                                  selected: _mpHost.streamQuality == q,
                                  label: Text(
                                    q.label,
                                    style: TextStyle(
                                      color: _mpHost.streamQuality == q
                                          ? Colors.white
                                          : const Color(0xFFCBD5E1),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  selectedColor: accent.withValues(alpha: 0.35),
                                  backgroundColor:
                                      Colors.white.withValues(alpha: 0.06),
                                  side: BorderSide(
                                    color: _mpHost.streamQuality == q
                                        ? accent
                                        : Colors.white.withValues(alpha: 0.14),
                                  ),
                                  onSelected: (_) {
                                    HapticFeedback.selectionClick();
                                    _applyHostStreamSettings(quality: q);
                                    _showToast('Calidad: ${q.label} (${q.detail})');
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              ActionChip(
                                avatar: Icon(
                                  _mpHost.streamAudioEnabled
                                      ? Icons.volume_up_rounded
                                      : Icons.volume_off_rounded,
                                  size: 15,
                                  color: _mpHost.streamAudioEnabled
                                      ? const Color(0xFF10B981)
                                      : Colors.white54,
                                ),
                                label: Text(
                                  _mpHost.streamAudioEnabled
                                      ? 'Audio compartido: Sí'
                                      : 'Audio compartido: No',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                backgroundColor:
                                    Colors.white.withValues(alpha: 0.07),
                                side: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.14),
                                ),
                                onPressed: () {
                                  HapticFeedback.selectionClick();
                                  _applyHostStreamSettings(
                                    audioEnabled: !_mpHost.streamAudioEnabled,
                                  );
                                },
                              ),
                              ActionChip(
                                avatar: Icon(
                                  _paused
                                      ? Icons.play_arrow_rounded
                                      : Icons.pause_rounded,
                                  size: 15,
                                  color: accent,
                                ),
                                label: Text(
                                  _paused ? 'Reanudar' : 'Pausar',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                backgroundColor:
                                    Colors.white.withValues(alpha: 0.07),
                                side: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.14),
                                ),
                                onPressed: () async {
                                  await _togglePause();
                                  if (sheetCtx.mounted) setSheetState(() {});
                                },
                              ),
                              ActionChip(
                                avatar: const Icon(
                                  Icons.replay_rounded,
                                  size: 15,
                                  color: Color(0xFFFBBF24),
                                ),
                                label: const Text(
                                  'Revancha',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                backgroundColor:
                                    Colors.white.withValues(alpha: 0.07),
                                side: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.14),
                                ),
                                onPressed: () async {
                                  await _restartGame();
                                  _mpHost.sendRoomEvent('rematch');
                                  _mpHost.sendChat('🔄 ¡Revancha iniciada!');
                                  if (sheetCtx.mounted) {
                                    Navigator.of(sheetCtx).pop();
                                  }
                                },
                              ),
                              ActionChip(
                                avatar: Icon(
                                  isOnline
                                      ? Icons.wifi_rounded
                                      : Icons.public_rounded,
                                  size: 15,
                                  color: const Color(0xFF38BDF8),
                                ),
                                label: Text(
                                  isOnline ? 'Usar Wi-Fi local' : 'Usar En línea',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                backgroundColor:
                                    Colors.white.withValues(alpha: 0.07),
                                side: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.14),
                                ),
                                onPressed: () async {
                                  HapticFeedback.selectionClick();
                                  await _mpHost.stop();
                                  await launchUnified(forceLan: isOnline);
                                },
                              ),
                              if (_isNativeActive && _rollbackActive)
                                ActionChip(
                                  avatar: const Icon(
                                    Icons.sync_rounded,
                                    size: 15,
                                    color: Color(0xFF34D399),
                                  ),
                                  label: const Text(
                                    'Sincronizar',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  backgroundColor:
                                      Colors.white.withValues(alpha: 0.07),
                                  side: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.14),
                                  ),
                                  onPressed: () async {
                                    HapticFeedback.selectionClick();
                                    await _triggerManualResync();
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final quick in const [
                                  '¡Listo!',
                                  'GG! 🔥',
                                  '¡Revancha!',
                                  'Espera 1s',
                                ])
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: ActionChip(
                                      label: Text(
                                        quick,
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      backgroundColor:
                                          Colors.white.withValues(alpha: 0.05),
                                      side: BorderSide(
                                        color:
                                            Colors.white.withValues(alpha: 0.12),
                                      ),
                                      onPressed: () {
                                        HapticFeedback.selectionClick();
                                        _mpHost.sendChat(quick);
                                      },
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            _mpHost.spectatorCount > 0
                                ? 'Jugadores (${_mpHost.totalPlayers}/4) · Espectadores (${_mpHost.spectatorCount})'
                                : 'Jugadores conectados',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 8),
                          ListTile(
                            dense: true,
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 8),
                            leading: CircleAvatar(
                              radius: 15,
                              backgroundColor: accent.withValues(alpha: 0.25),
                              child: Text(
                                'J1',
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            title: const Text(
                              'Tú (Anfitrión)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            trailing: const Text(
                              'Conectado',
                              style: TextStyle(
                                color: Color(0xFF10B981),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (players.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                isOnline
                                    ? 'Esperando amigos en línea con el código ${_mpHost.code}…'
                                    : 'Esperando a Jugador 2, 3 o 4 en tu misma red Wi-Fi…',
                                style: const TextStyle(
                                  color: Color(0xFF94A3B8),
                                  fontSize: 12,
                                ),
                              ),
                            )
                          else
                            for (final p in players)
                              ListTile(
                                dense: true,
                                contentPadding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                                leading: CircleAvatar(
                                  radius: 15,
                                  backgroundColor: (p.isSpectator
                                          ? const Color(0xFF818CF8)
                                          : const Color(0xFF10B981))
                                      .withValues(alpha: 0.22),
                                  child: Text(
                                    p.roleLabel,
                                    style: TextStyle(
                                      color: p.isSpectator
                                          ? const Color(0xFFA5B4FC)
                                          : const Color(0xFF10B981),
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                                title: Text(
                                  p.name,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                subtitle: Text(
                                  [
                                    if (p.isSpectator)
                                      'Viendo la partida'
                                    else if (isOnline)
                                      'Conectado en línea'
                                    else
                                      'Conectado por Wi-Fi',
                                    if (p.latencyMs > 0) '${p.latencyMs} ms',
                                  ].join(' · '),
                                  style: const TextStyle(
                                    color: Color(0xFF94A3B8),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    PopupMenuButton<int>(
                                      tooltip: 'Cambiar puerto/rol',
                                      color: const Color(0xFF1A1D26),
                                      icon: const Icon(
                                        Icons.swap_horiz_rounded,
                                        color: Colors.white70,
                                        size: 18,
                                      ),
                                      onSelected: (targetSlot) {
                                        _mpHost.swapPlayerSlot(
                                            p.slot, targetSlot);
                                      },
                                      itemBuilder: (_) => const [
                                        PopupMenuItem(
                                          value: 1,
                                          child: Text('Jugador 2 (J2)',
                                              style: TextStyle(
                                                  color: Colors.white)),
                                        ),
                                        PopupMenuItem(
                                          value: 2,
                                          child: Text('Jugador 3 (J3)',
                                              style: TextStyle(
                                                  color: Colors.white)),
                                        ),
                                        PopupMenuItem(
                                          value: 3,
                                          child: Text('Jugador 4 (J4)',
                                              style: TextStyle(
                                                  color: Colors.white)),
                                        ),
                                        PopupMenuItem(
                                          value: 100,
                                          child: Text('Mover a Espectador',
                                              style: TextStyle(
                                                  color: Color(0xFFA5B4FC))),
                                        ),
                                      ],
                                    ),
                                    IconButton(
                                      icon: const Icon(
                                        Icons.person_remove_rounded,
                                        color: AppColors.liveRed,
                                        size: 18,
                                      ),
                                      onPressed: () =>
                                          unawaited(_mpHost.kickPlayer(p.slot)),
                                    ),
                                  ],
                                ),
                              ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
    // Reafirma la orientación nativa al cerrar el sheet (MIUI/HyperOS puede
    // intentar volver a vertical tras mostrar un modal).
    if (mounted) {
      unawaited(_applyImmersiveAndOrientation(landscape: _landscape));
    }
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    _toastNotifier.value = text;
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) _toastNotifier.value = null;
    });
  }

  String _nativeSlotPath(String basePath, [int? slotOverride]) {
    final s = slotOverride ?? _saveSlot;
    return s == 1 ? '$basePath.native' : '$basePath.slot$s.native';
  }

  void _cycleSaveSlot() {
    HapticFeedback.selectionClick();
    setState(() => _saveSlot = (_saveSlot % 5) + 1);
    _showToast('Ranura de guardado $_saveSlot seleccionada');
  }

  Future<void> _saveToSlot(int slot) async {
    if (!_isNativeActive) return;
    HapticFeedback.lightImpact();
    final base = _saveBasePath.isNotEmpty
        ? _saveBasePath
        : (await ArcadeCatalogService.instance.saveStateFile(widget.game.id))
            .path;
    final ok = await _nativeRetro.saveState(_nativeSlotPath(base, slot));
    _showToast(
      ok ? 'Partida guardada (Ranura $slot)' : 'No se pudo guardar',
    );
  }

  Future<void> _loadFromSlot(int slot) async {
    if (!_isNativeActive) return;
    HapticFeedback.lightImpact();
    final base = _saveBasePath.isNotEmpty
        ? _saveBasePath
        : (await ArcadeCatalogService.instance.saveStateFile(widget.game.id))
            .path;
    final f = File(_nativeSlotPath(base, slot));
    if (!await f.exists()) {
      _showToast('No hay partida guardada en la Ranura $slot');
      return;
    }
    final ok = await _nativeRetro.loadState(f.path);
    _showToast(
      ok ? 'Partida cargada (Ranura $slot)' : 'No se pudo cargar la partida',
    );
  }

  Future<void> _saveState() async {
    HapticFeedback.lightImpact();
    if (_isNativeActive) {
      if (_isHeavy3dConsole) {
        _showToast('Guardando partida (Ranura $_saveSlot)…');
      }
      final saveFile =
          await ArcadeCatalogService.instance.saveStateFile(widget.game.id);
      final ok = await _nativeRetro.saveState(_nativeSlotPath(saveFile.path));
      _showToast(ok
          ? 'Partida guardada (Ranura $_saveSlot)'
          : 'No se pudo guardar');
      if (mounted) {
        setState(() => _menuOpen = false);
        _syncNativeGamepadConfig();
      }
      return;
    }
    final ctrl = _controller;
    if (ctrl == null) return;
    try {
      final res =
          await ctrl.runJavaScriptReturningResult('window.inutixSaveState()');
      final s = res.toString().replaceAll('"', '');
      _showToast(s == 'saved'
          ? 'Partida guardada'
          : 'Espera a que el juego termine de iniciar');
    } catch (_) {
      _showToast('No se pudo guardar la partida');
    }
    if (mounted) setState(() => _menuOpen = false);
  }

  Future<void> _loadState() async {
    HapticFeedback.lightImpact();
    if (_isNativeActive) {
      final saveFile =
          await ArcadeCatalogService.instance.saveStateFile(widget.game.id);
      final f = File(_nativeSlotPath(saveFile.path));
      if (!await f.exists()) {
        _showToast('No hay partida guardada en la Ranura $_saveSlot');
      } else {
        final ok = await _nativeRetro.loadState(f.path);
        _showToast(ok
            ? 'Partida cargada (Ranura $_saveSlot)'
            : 'No se pudo cargar la partida');
      }
      if (mounted) {
        setState(() => _menuOpen = false);
        _syncNativeGamepadConfig();
      }
      return;
    }
    final ctrl = _controller;
    if (ctrl == null) return;
    try {
      final res =
          await ctrl.runJavaScriptReturningResult('window.inutixLoadState()');
      final s = res.toString().replaceAll('"', '');
      if (s == 'loaded') {
        _showToast('Partida cargada');
      } else if (s == 'no_save') {
        _showToast('Aún no tienes una partida guardada de este juego');
      } else {
        _showToast('Espera a que el juego termine de iniciar');
      }
    } catch (_) {
      _showToast('No se pudo cargar la partida');
    }
    if (mounted) setState(() => _menuOpen = false);
  }

  Future<void> _restartGame() async {
    HapticFeedback.lightImpact();
    if (_isNativeActive) {
      await _nativeRetro.reset();
      if (_rollbackActive && !_isRollbackGuest) {
        unawaited(
          Future.delayed(
            const Duration(milliseconds: 180),
            () => _triggerManualResync(silent: true),
          ),
        );
      }
      _showToast('Juego reiniciado');
      if (mounted) setState(() => _menuOpen = false);
      return;
    }
    final ctrl = _controller;
    if (ctrl == null) return;
    try {
      await ctrl.runJavaScript('window.inutixRestart()');
      _showToast('Juego reiniciado');
    } catch (_) {}
    if (mounted) setState(() => _menuOpen = false);
  }

  Future<void> _toggleMute() async {
    HapticFeedback.selectionClick();
    if (_isNativeActive) {
      final next = !_muted;
      await _nativeRetro.setMuted(next);
      setState(() => _muted = next);
      return;
    }
    final ctrl = _controller;
    if (ctrl == null) return;
    try {
      await ctrl.runJavaScript('window.inutixToggleMute()');
      setState(() => _muted = !_muted);
    } catch (_) {}
  }

  Future<void> _toggleOrientation() async {
    HapticFeedback.selectionClick();
    final next = !_landscape;
    setState(() {
      _landscape = next;
      _menuOpen = false;
    });
    await _applyImmersiveAndOrientation(landscape: next);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _toastTimer?.cancel();
    _ps2BootOverlayTimer?.cancel();
    _nativeMetricsTimer?.cancel();
    _stopRollbackTimers();
    _toastNotifier.dispose();
    _perfBadgeNotifier.dispose();
    final rbClient = widget.rollbackClient;
    if (rbClient != null) {
      rbClient.onReconnected = null;
      rbClient.removeListener(_onRollbackClientChanged);
      rbClient.latestChatNotifier.removeListener(_onGuestChat);
      rbClient.dispose();
    }
    _mpHost.removeListener(_onMultiplayerChanged);
    unawaited(_mpHost.stop());
    _mpHost.dispose();
    if (_ctrlCfg.autoSaveOnExit &&
        _isNativeActive &&
        _saveBasePath.isNotEmpty &&
        !_rollbackActive) {
      unawaited(_nativeRetro.saveState(_nativeSlotPath(_saveBasePath)));
    }
    _nativeRetro.setGamepadEventHandler(null);
    unawaited(_nativeRetro.stopSession());
    unawaited(_server.stop());
    unawaited(ArcadeGameModeService.instance.exitArcade(decrementDepth: false));
    unawaited(_restoreSystemUi());
    super.dispose();
  }

  void _enterControlEditor() {
    HapticFeedback.selectionClick();
    final face = ArcadeTouchGamepad.faceButtonsFor(
      widget.game.consoleId,
      arcadeLayout: _ctrlCfg.arcadeLayout,
    );
    final initialId = face.isNotEmpty ? 'face_${face.first.label}' : 'dpad';
    setState(() {
      _menuOpen = false;
      _showTouchControls = true;
      _editingControls = true;
      _selectedEditElement = initialId;
      _selectedEditNormY = 0.72;
    });
    if (_isNativeActive && !_rollbackActive) {
      unawaited(_nativeRetro.setPaused(true));
    }
    _syncNativeGamepadConfig(forceCapture: false);
  }

  void _exitControlEditor({bool save = true}) {
    HapticFeedback.lightImpact();
    setState(() {
      _editingControls = false;
      _selectedEditElement = null;
    });
    if (save) {
      unawaited(_savePadPrefs());
      _showToast('Diseño de controles guardado');
    }
    if (_isNativeActive && !_rollbackActive && !_paused) {
      unawaited(_nativeRetro.setPaused(false));
    }
    _syncNativeGamepadConfig();
  }

  void _setSelectedElementScale(double nextScale) {
    final id = _selectedEditElement;
    if (id == null) return;
    final nextMap = Map<String, double>.from(_ctrlCfg.elementScales)
      ..[id] = nextScale.clamp(0.55, 1.75);
    _updateControlConfig(_ctrlCfg.copyWith(elementScales: nextMap), persist: false);
  }

  void _adjustSelectedElementScale(double delta) {
    final id = _selectedEditElement;
    if (id == null) return;
    HapticFeedback.selectionClick();
    _setSelectedElementScale(_ctrlCfg.scaleForElement(id) + delta);
  }

  void _toggleSelectedElementHidden() {
    final id = _selectedEditElement;
    if (id == null) return;
    HapticFeedback.selectionClick();
    final nextHidden = Set<String>.from(_ctrlCfg.hiddenElements);
    if (!nextHidden.add(id)) {
      nextHidden.remove(id);
    }
    _updateControlConfig(_ctrlCfg.copyWith(hiddenElements: nextHidden), persist: false);
  }

  void _resetSelectedElement() {
    final id = _selectedEditElement;
    if (id == null) return;
    HapticFeedback.selectionClick();
    _updateControlConfig(
      _ctrlCfg.resetElement(id, landscape: _landscape),
      persist: false,
    );
  }

  Future<void> _openControlsCustomizerSheet() async {
    HapticFeedback.selectionClick();
    final console = ArcadeCatalogService.consoleById(widget.game.consoleId);
    setState(() => _menuOpen = false);
    _syncNativeGamepadConfig(forceCapture: false);
    if (_isNativeActive && !_rollbackActive) {
      unawaited(_nativeRetro.setPaused(true));
    }
    if (_saveBasePath.isEmpty) {
      final f = await ArcadeCatalogService.instance.saveStateFile(widget.game.id);
      _saveBasePath = f.path;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ArcadeControlsStudioSheet(
        consoleId: widget.game.consoleId,
        consoleShortName: console.shortName,
        gameTitle: widget.game.title,
        saveBasePath: _saveBasePath,
        landscape: _landscape,
        isNativeActive: _isNativeActive,
        initialConfig: _ctrlCfg,
        initialScope: _controlScope,
        useAnalogStick: _useAnalogStick,
        crtFilter: _crtFilter,
        activeSaveSlot: _saveSlot,
        nativeRetro: _nativeRetro,
        onConfigChanged: (next) => _updateControlConfig(next, persist: true),
        onScopeChanged: (sc) {
          setState(() => _controlScope = sc);
          unawaited(_savePadPrefs());
        },
        onUseAnalogChanged: (useAnalog) {
          setState(() => _useAnalogStick = useAnalog);
          unawaited(_savePadPrefs());
        },
        onCrtChanged: (enabled) {
          setState(() => _crtFilter = enabled);
          if (_isNativeActive) unawaited(_nativeRetro.setCrtFilter(enabled));
        },
        onSaveSlotSelected: (s) => setState(() => _saveSlot = s),
        onSaveToSlot: _saveToSlot,
        onLoadFromSlot: _loadFromSlot,
        onOpenVisualEditor: _enterControlEditor,
        onResetAll: () {
          _updateControlConfig(
            ArcadeControlConfig(arcadeLayout: _defaultArcadeLayoutForGame()),
            persist: true,
          );
          _showToast('Controles restablecidos');
        },
      ),
    );
    if (!mounted) return;
    if (!_editingControls) {
      if (_isNativeActive && !_rollbackActive && !_paused) {
        unawaited(_nativeRetro.setPaused(false));
      }
      _syncNativeGamepadConfig();
    }
  }

  Widget _buildGameCanvas(Color accent, ArcadeConsole console) {
    if (_bootError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded,
                  color: AppColors.liveRed, size: 46),
              const SizedBox(height: 12),
              Text(
                _bootError!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (_ps2BiosMissing || _biosMissing)
                    FilledButton.icon(
                      onPressed: _pickingPs2Bios ? null : _pickAndInstallPs2Bios,
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: Text(
                        _pickingPs2Bios
                            ? 'Importando BIOS...'
                            : 'Seleccionar BIOS',
                      ),
                    ),
                  if (_switchKeysMissing || _isSwitch)
                    FilledButton.icon(
                      onPressed: _pickingSwitchKeys
                          ? null
                          : _pickAndInstallSwitchKeys,
                      icon: const Icon(Icons.vpn_key_rounded, size: 18),
                      label: Text(
                        _pickingSwitchKeys
                            ? 'Importando prod.keys...'
                            : 'Importar prod.keys',
                      ),
                    ),
                  if (_isSwitch)
                    OutlinedButton.icon(
                      onPressed: _pickingSwitchFirmware
                          ? null
                          : _pickAndInstallSwitchFirmware,
                      icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                      label: Text(
                        _pickingSwitchFirmware
                            ? 'Instalando firmware...'
                            : 'Firmware (.zip)',
                      ),
                    ),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Volver al catálogo'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (_nativeSession != null) {
      final isTouchConsole = widget.game.consoleId == 'nds' ||
          widget.game.consoleId == '3ds' ||
          widget.game.consoleId == 'switch';
      final Widget textureBody = LayoutBuilder(
        builder: (context, constraints) {
          Widget view = RepaintBoundary(
            child: Texture(
              textureId: _nativeSession!.textureId,
              filterQuality: FilterQuality.none,
            ),
          );
          if (isTouchConsole) {
            view = Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (ev) {
                final w = constraints.maxWidth;
                final h = constraints.maxHeight;
                if (w > 0 && h > 0) {
                  _nativeRetro.setPointer(
                    ev.localPosition.dx / w,
                    ev.localPosition.dy / h,
                    pressed: true,
                  );
                }
              },
              onPointerMove: (ev) {
                final w = constraints.maxWidth;
                final h = constraints.maxHeight;
                if (w > 0 && h > 0) {
                  _nativeRetro.setPointer(
                    ev.localPosition.dx / w,
                    ev.localPosition.dy / h,
                    pressed: true,
                  );
                }
              },
              onPointerUp: (ev) {
                final w = constraints.maxWidth;
                final h = constraints.maxHeight;
                if (w > 0 && h > 0) {
                  _nativeRetro.setPointer(
                    ev.localPosition.dx / w,
                    ev.localPosition.dy / h,
                    pressed: false,
                  );
                }
              },
              onPointerCancel: (_) {
                _nativeRetro.setPointer(0.5, 0.5, pressed: false);
              },
              child: view,
            );
          } else if (_isPs2 &&
              !_hasPhysicalGamepad &&
              !_editingControls &&
              !_menuOpen &&
              (!_landscape || !_showTouchControls)) {
            // En PS2 vertical o con overlay oculto sin mando físico, arrastrar sobre
            // el área de video (fuera del minimapa) controla la cámara (analogRX/RY).
            view = Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (ev) {
                if (_canvasCamPointer != null) return;
                final w = constraints.maxWidth;
                final h = constraints.maxHeight;
                if (ArcadeTouchGamepad.isInMinimapExclusionZone(
                  ev.localPosition,
                  w,
                  h,
                  landscape: _landscape,
                  leftHanded: _ctrlCfg.leftHanded,
                )) {
                  return;
                }
                _canvasCamPointer = ev.pointer;
                _canvasCamOrigin = ev.localPosition;
              },
              onPointerMove: (ev) {
                if (ev.pointer != _canvasCamPointer || _canvasCamOrigin == null) {
                  return;
                }
                final axes = ArcadeTouchGamepad.computeTouchCameraAxes(
                  ev.localPosition - _canvasCamOrigin!,
                  deadzone: _ctrlCfg.deadzone,
                );
                if (axes.rx != _canvasLastCamRx || axes.ry != _canvasLastCamRy) {
                  _canvasLastCamRx = axes.rx;
                  _canvasLastCamRy = axes.ry;
                  final localSlot =
                      _isRollbackGuest ? widget.rollbackClient!.playerSlot : 0;
                  _nativeRetro.setRightAnalog(
                    slot: localSlot,
                    rx: axes.rx,
                    ry: axes.ry,
                  );
                }
              },
              onPointerUp: (ev) {
                if (ev.pointer == _canvasCamPointer) {
                  _releaseCanvasTouchCamera();
                }
              },
              onPointerCancel: (ev) {
                if (ev.pointer == _canvasCamPointer) {
                  _releaseCanvasTouchCamera();
                }
              },
              child: view,
            );
          }
          return view;
        },
      );
      final aspect = _ctrlCfg.aspectMode;
      // Arcade vertical (FBNeo 240x320, aspect < 1.0): el SurfaceTexture debe ser
      // vertical y centrado, NUNCA forzado a 4:3 ni 16:9 (causaba el estiramiento).
      final double frameAspect;
      if (aspect == 'wide') {
        frameAspect = 16.0 / 9.0;
      } else if (aspect == 'stretch') {
        frameAspect = _nativeSession!.aspectRatio;
      } else {
        // Vertical (aspect < 1): el GL rota 90°, así que la superficie
        // debe ser horizontal (aspect invertido), no una columna vertical.
        final nativeAspect = _nativeSession!.aspectRatio;
        frameAspect = nativeAspect < 1.0 ? 1.0 / nativeAspect : nativeAspect;
      }
      final Widget framed = aspect == 'stretch'
          ? SizedBox.expand(child: textureBody)
          : AspectRatio(aspectRatio: frameAspect, child: textureBody);
      return Container(
        color: Colors.black,
        alignment: Alignment.center,
        child: framed,
      );
    }
    if (_controller != null) {
      return RepaintBoundary(child: WebViewWidget(controller: _controller!));
    }
    return Container(
      color: AppColors.carbonScaffold,
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: _isPs2 ? 96 : 76,
            height: _isPs2 ? 96 : 76,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: accent.withValues(alpha: 0.45),
                width: 1.4,
              ),
              boxShadow: [
                BoxShadow(
                  color: accent.withValues(alpha: 0.25),
                  blurRadius: 24,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Image.asset('assets/logo.png', fit: BoxFit.contain),
          ),
          const SizedBox(height: 12),
          Text(
            'INUTIX',
            style: TextStyle(
              color: Colors.white,
              fontSize: _isPs2 ? 28 : 22,
              fontWeight: FontWeight.w900,
              letterSpacing: _isPs2 ? 6.5 : 5.0,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'ARCADE · ${console.fullName.toUpperCase()}',
            style: TextStyle(
              color: accent,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 2.0,
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(color: accent, strokeWidth: 2.4),
          ),
          const SizedBox(height: 12),
          Text(
            widget.game.title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Preparando ${console.fullName}…',
            style: const TextStyle(
              color: Color(0xFF8F96A3),
              fontSize: 12.5,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final console = ArcadeCatalogService.consoleById(widget.game.consoleId);

    return PopScope(
      canPop: _menuOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          setState(() => _menuOpen = true);
        }
      },
      child: Scaffold(
        backgroundColor: AppColors.carbonScaffold,
        body: LayoutBuilder(
          builder: (context, box) {
            final portraitDeck =
                !_landscape && _showTouchControls && _bootError == null;
            final deckHeight = box.maxHeight * 0.48;
            final safeTop = MediaQuery.paddingOf(context).top;

            return Stack(
              children: [
                // ── Canvas del emulador (siempre en el mismo nodo del árbol
                //    para no recrear el WebView al girar Horizontal <-> Portátil) ──
                Positioned(
                  top: portraitDeck ? safeTop : 0,
                  left: 0,
                  right: 0,
                  bottom: portraitDeck ? deckHeight : 0,
                  child: _buildGameCanvas(accent, console),
                ),

                // ── Overlay de marca INUTIX durante carga inicial PS2 (BIOS / loading screens) ──
                if (_isPs2 &&
                    _nativeSession != null &&
                    _showPs2BootOverlay &&
                    _bootError == null)
                  Positioned(
                    top: portraitDeck ? safeTop + 12 : 12,
                    right: 14,
                    child: IgnorePointer(
                      child: SafeArea(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: accent.withValues(alpha: 0.55),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: accent.withValues(alpha: 0.25),
                                blurRadius: 16,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Image.asset(
                                'assets/logo.png',
                                width: 26,
                                height: 26,
                                fit: BoxFit.contain,
                              ),
                              const SizedBox(width: 8),
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'INUTIX',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 3.0,
                                    ),
                                  ),
                                  Text(
                                    _activeModdedRomLabel != null
                                        ? 'MOD: ${_activeModdedRomLabel!}'
                                        : 'INICIANDO PS2…',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFF93C5FD),
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 1.0,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // ── Modo Portátil Vertical (consola abajo sin tapar el juego) ──
                if (portraitDeck)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: deckHeight,
                    child: Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFF0A0B0F),
                        border: Border(
                          top: BorderSide(
                            color: Colors.white.withValues(alpha: 0.09),
                          ),
                        ),
                      ),
                      child: ArcadeTouchGamepad(
                        consoleId: widget.game.consoleId,
                        accent: accent,
                        landscape: false,
                        useAnalogStick: _useAnalogStick,
                        controlScale: _controlScale,
                        opacity: _controlOpacity,
                        hapticsEnabled: _hapticsEnabled,
                        config: _ctrlCfg,
                        editMode: _editingControls,
                        selectedEditElement: _selectedEditElement,
                        onSelectEditElement: (id) =>
                            setState(() => _selectedEditElement = id),
                        onSelectedElementNormY: (ny) {
                          if ((ny - _selectedEditNormY).abs() > 0.08) {
                            setState(() => _selectedEditNormY = ny);
                          }
                        },
                        onEditConfigChanged: (next) =>
                            _updateControlConfig(next, persist: false),
                        onInputBatch: _sendInputBatch,
                      ),
                    ),
                  ),

                // ── Modo Horizontal (overlay táctil libre botón por botón) ──
                if (_landscape && _showTouchControls && _bootError == null)
                  Positioned.fill(
                    child: ArcadeTouchGamepad(
                      consoleId: widget.game.consoleId,
                      accent: accent,
                      landscape: true,
                      useAnalogStick: _useAnalogStick,
                      controlScale: _controlScale,
                      opacity: _controlOpacity,
                      hapticsEnabled: _hapticsEnabled,
                      config: _ctrlCfg,
                      editMode: _editingControls,
                      selectedEditElement: _selectedEditElement,
                      onSelectEditElement: (id) =>
                          setState(() => _selectedEditElement = id),
                      onSelectedElementNormY: (ny) {
                        if ((ny - _selectedEditNormY).abs() > 0.08) {
                          setState(() => _selectedEditNormY = ny);
                        }
                      },
                      onEditConfigChanged: (next) =>
                          _updateControlConfig(next, persist: false),
                      touchCameraEnabled: (_isPs2 ||
                              widget.game.consoleId == 'xbox360' ||
                              widget.game.consoleId == 'xbox' ||
                              widget.game.consoleId == 'switch') &&
                          _landscape &&
                          !_hasPhysicalGamepad &&
                          !_editingControls &&
                          !_menuOpen,
                      onInputBatch: _sendInputBatch,
                    ),
                  ),

                // ── Barra flotante inteligente del Editor Libre (estilo PPSSPP / DuckStation) ──
                if (_editingControls)
                  Positioned(
                    top: (_landscape && _selectedEditNormY < 0.34) ? null : 8,
                    bottom: (_landscape && _selectedEditNormY < 0.34) ? 10 : null,
                    left: 8,
                    right: 8,
                    child: SafeArea(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xF20D1018),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: const Color(0xFF38BDF8)
                                  .withValues(alpha: 0.65),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.55),
                                blurRadius: 16,
                              ),
                            ],
                          ),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.tune_rounded,
                                    size: 15, color: Color(0xFF38BDF8)),
                                const SizedBox(width: 6),
                                Text(
                                  _selectedEditElement != null
                                      ? '${ArcadeTouchGamepad.displayNameForElement(_selectedEditElement!, consoleId: widget.game.consoleId)} · ${(_ctrlCfg.scaleForElement(_selectedEditElement!) * 100).round()}%'
                                      : 'Toca cualquier botón',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                if (_selectedEditElement != null) ...[
                                  const SizedBox(width: 6),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    icon: const Icon(
                                      Icons.remove_circle_outline_rounded,
                                      size: 18,
                                      color: Colors.white,
                                    ),
                                    onPressed: () =>
                                        _adjustSelectedElementScale(-0.08),
                                  ),
                                  SizedBox(
                                    width: 96,
                                    height: 26,
                                    child: SliderTheme(
                                      data: SliderTheme.of(context).copyWith(
                                        trackHeight: 2.6,
                                        thumbShape: const RoundSliderThumbShape(
                                          enabledThumbRadius: 6,
                                        ),
                                        overlayShape:
                                            const RoundSliderOverlayShape(
                                          overlayRadius: 11,
                                        ),
                                      ),
                                      child: Slider(
                                        value: _ctrlCfg.scaleForElement(
                                            _selectedEditElement!),
                                        min: 0.55,
                                        max: 1.75,
                                        activeColor: const Color(0xFF38BDF8),
                                        inactiveColor: Colors.white24,
                                        onChanged: _setSelectedElementScale,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    icon: const Icon(
                                      Icons.add_circle_outline_rounded,
                                      size: 18,
                                      color: Colors.white,
                                    ),
                                    onPressed: () =>
                                        _adjustSelectedElementScale(0.08),
                                  ),
                                  TextButton.icon(
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6),
                                      foregroundColor: const Color(0xFF7DD3FC),
                                    ),
                                    onPressed: _toggleSelectedElementHidden,
                                    icon: Icon(
                                      _ctrlCfg.isElementHidden(
                                              _selectedEditElement!)
                                          ? Icons.visibility_rounded
                                          : Icons.visibility_off_rounded,
                                      size: 14,
                                    ),
                                    label: Text(
                                      _ctrlCfg.isElementHidden(
                                              _selectedEditElement!)
                                          ? 'Mostrar'
                                          : 'Ocultar',
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Restablecer este botón',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    icon: const Icon(
                                      Icons.undo_rounded,
                                      size: 16,
                                      color: Color(0xFFCBD5E1),
                                    ),
                                    onPressed: _resetSelectedElement,
                                  ),
                                ],
                                const SizedBox(width: 2),
                                IconButton(
                                  tooltip: 'Cuadrícula magnética',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 28,
                                    minHeight: 28,
                                  ),
                                  icon: Icon(
                                    _ctrlCfg.snapToGrid
                                        ? Icons.grid_on_rounded
                                        : Icons.grid_off_rounded,
                                    size: 16,
                                    color: _ctrlCfg.snapToGrid
                                        ? const Color(0xFF38BDF8)
                                        : Colors.white54,
                                  ),
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    _updateControlConfig(
                                      _ctrlCfg.copyWith(
                                        snapToGrid: !_ctrlCfg.snapToGrid,
                                      ),
                                      persist: false,
                                    );
                                  },
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6),
                                    foregroundColor: const Color(0xFFCBD5E1),
                                  ),
                                  onPressed: () => _updateControlConfig(
                                    _ctrlCfg.resetOffsets(),
                                    persist: false,
                                  ),
                                  child: const Text(
                                    'Todo',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12),
                                    backgroundColor: accent,
                                    foregroundColor:
                                        accent.computeLuminance() > 0.55
                                            ? Colors.black
                                            : Colors.white,
                                  ),
                                  onPressed: () =>
                                      _exitControlEditor(save: true),
                                  child: const Text(
                                    'Guardar',
                                    style: TextStyle(fontSize: 11.5),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

            // ── Botón discreto HUD superior (+ accesos rápidos PS2: Cruceta / Trucos) ──
            if (!_editingControls)
            Positioned(
              top: 8,
              left: 12,
              child: SafeArea(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TvFocusable(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () {
                        setState(() => _menuOpen = !_menuOpen);
                        _syncNativeGamepadConfig();
                      },
                      child: Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.16),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _menuOpen
                                  ? Icons.close_rounded
                                  : Icons.sports_esports_rounded,
                              color: accent,
                              size: 16,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _menuOpen
                                  ? 'Cerrar'
                                  : (_mpHost.isRunning
                                      ? '${console.shortName} · ${_mpHost.totalPlayers}J'
                                      : console.shortName),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            if (!_menuOpen)
                              ValueListenableBuilder<String?>(
                                valueListenable: _perfBadgeNotifier,
                                builder: (context, badge, _) {
                                  if (badge == null) return const SizedBox.shrink();
                                  return Padding(
                                    padding: const EdgeInsets.only(left: 7),
                                    child: Text(
                                      badge,
                                      style: const TextStyle(
                                        color: Color(0xFF94A3B8),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (!_menuOpen && _isPs2 && _showTouchControls) ...[
                      const SizedBox(width: 6),
                      TvFocusable(
                        key: const ValueKey('ps2-quick-dpad-toggle'),
                        borderRadius: BorderRadius.circular(20),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() => _useAnalogStick = !_useAnalogStick);
                          unawaited(_savePadPrefs());
                          _showToast(_useAnalogStick
                              ? 'Stick izquierdo analógico activo'
                              : 'Cruceta digital activa (lista para trucos)');
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: !_useAnalogStick
                                ? const Color(0xFF2563EB).withValues(alpha: 0.85)
                                : Colors.black.withValues(alpha: 0.62),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: !_useAnalogStick
                                  ? const Color(0xFF93C5FD)
                                  : Colors.white.withValues(alpha: 0.16),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _useAnalogStick
                                    ? Icons.control_camera_rounded
                                    : Icons.gamepad_rounded,
                                color: Colors.white,
                                size: 14,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _useAnalogStick ? 'Cruceta' : 'Stick',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (!_menuOpen && _isNativeActive && !_isRollbackGuest) ...[
                      const SizedBox(width: 6),
                      TvFocusable(
                        key: const ValueKey('arcade-quick-cheats-btn'),
                        borderRadius: BorderRadius.circular(20),
                        onTap: _openUniversalCheatsSheet,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: _activeMemoryCheatsCount > 0
                                ? const Color(0xCC064E3B)
                                : const Color(0xB80B0D14),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: _activeMemoryCheatsCount > 0
                                  ? const Color(0xFF34D399)
                                  : const Color(0xFFF59E0B),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.bolt_rounded,
                                color: _activeMemoryCheatsCount > 0
                                    ? const Color(0xFF6EE7B7)
                                    : const Color(0xFFFCD34D),
                                size: 14,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                _activeMemoryCheatsCount > 0
                                    ? 'Trucos ($_activeMemoryCheatsCount)'
                                    : 'Trucos',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),

            // ── Menú desplegable de partida y personalización táctil ──────
            if (_menuOpen)
              Positioned(
                top: 48,
                left: 12,
                right: 12,
                child: SafeArea(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xF0101116),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (!_isRollbackGuest)
                          _HudActionChip(
                            icon: Icons.groups_rounded,
                            label: _mpHost.isRunning
                                ? 'Sala ${_mpHost.code} (${_mpHost.totalPlayers}J)'
                                : 'Multijugador',
                            accent: _mpHost.isRunning
                                ? const Color(0xFF10B981)
                                : accent,
                            onTap: _openMultiplayerSheet,
                          ),
                        if (_rollbackActive) ...[
                          _HudActionChip(
                            icon: Icons.tune_rounded,
                            label: _rollbackDelay < 0
                                ? 'Respuesta: Auto'
                                : (_rollbackDelay <= 1
                                    ? 'Respuesta: Rápida'
                                    : 'Respuesta: Suave'),
                            accent: const Color(0xFF10B981),
                            onTap: _cycleRollbackDelay,
                          ),
                          if (!_isRollbackGuest)
                            _HudActionChip(
                              icon: Icons.sync_rounded,
                              label: 'Sincronizar',
                              accent: const Color(0xFF38BDF8),
                              onTap: () => unawaited(_triggerManualResync()),
                            ),
                        ],
                        if (_isNativeActive) ...[
                          ListenableBuilder(
                            listenable: ArcadeGameModeService.instance,
                            builder: (_, __) {
                              final gm = ArcadeGameModeService.instance.state;
                              final gmIcon = gm.isPerformance
                                  ? Icons.speed_rounded
                                  : (gm.isBattery
                                      ? Icons.battery_saver_rounded
                                      : Icons.sports_esports_rounded);
                              final gmAccent = gm.isPerformance
                                  ? const Color(0xFF38BDF8)
                                  : (gm.isBattery
                                      ? const Color(0xFFF59E0B)
                                      : const Color(0xFF10B981));
                              return _HudActionChip(
                                icon: gmIcon,
                                label: '${gm.oemLabel}: ${gm.modeLabel}',
                                accent: gmAccent,
                                onTap: () async {
                                  final fresh = await ArcadeGameModeService
                                      .instance
                                      .refresh();
                                  _showToast(
                                    '${fresh.hudSummary} · Temp: ${fresh.thermalLabelEs}',
                                  );
                                },
                              );
                            },
                          ),
                          _HudActionChip(
                            icon: Icons.aspect_ratio_rounded,
                            label: 'Aspecto: ${_aspectModeLabel(_ctrlCfg.aspectMode)}',
                            accent: _ctrlCfg.aspectMode == 'stretch'
                                ? const Color(0xFF38BDF8)
                                : accent,
                            onTap: _cycleAspectMode,
                          ),
                          _HudActionChip(
                            icon: Icons.tv_rounded,
                            label: _crtFilter ? 'Pantalla: Retro' : 'Pantalla: Nítida',
                            accent: _crtFilter ? const Color(0xFF10B981) : accent,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              final next = !_crtFilter;
                              setState(() => _crtFilter = next);
                              unawaited(_nativeRetro.setCrtFilter(next));
                              _showToast(next
                                  ? 'Filtro Retro activado'
                                  : 'Pantalla nítida activada');
                            },
                          ),
                        ],
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.16),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.speed_rounded,
                                size: 14,
                                color: Color(0xFF10B981),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Rendimiento automático: ${ArcadeConsoleProfiles.perfTierLabel(_activePerfTier)}',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (_isPs2 || _isGtaSa)
                          _HudActionChip(
                            icon: Icons.extension_rounded,
                            label: 'Mods GTA SA',
                            accent: const Color(0xFF3B82F6),
                            onTap: _openPs2ModsSheet,
                          ),
                        if (_isNativeActive && !_isRollbackGuest)
                          _HudActionChip(
                            icon: Icons.bolt_rounded,
                            label: _isGtaSa
                                ? 'Trucos GTA SA (${ArcadeCheatsService.gtaSaPs2AllCheats.length})'
                                : (_activeMemoryCheatsCount > 0
                                    ? 'Trucos ($_activeMemoryCheatsCount)'
                                    : 'Trucos'),
                            accent: const Color(0xFFF59E0B),
                            onTap: _openUniversalCheatsSheet,
                          ),
                        _HudActionChip(
                          icon: Icons.tune_rounded,
                          label: 'Controles',
                          accent: const Color(0xFF38BDF8),
                          onTap: _openControlsCustomizerSheet,
                        ),
                        if (_landscape)
                          _HudActionChip(
                            icon: Icons.open_with_rounded,
                            label: 'Mover botones',
                            accent: accent,
                            onTap: _enterControlEditor,
                          ),
                        if (_isNativeActive)
                          _HudActionChip(
                            icon: Icons.bookmark_rounded,
                            label: 'Ranura $_saveSlot',
                            accent: accent,
                            onTap: _cycleSaveSlot,
                          ),
                        _HudActionChip(
                          icon: Icons.save_rounded,
                          label: 'Guardar',
                          accent: accent,
                          onTap: _saveState,
                        ),
                        _HudActionChip(
                          icon: Icons.restore_rounded,
                          label: 'Cargar',
                          accent: accent,
                          onTap: _loadState,
                        ),
                        _HudActionChip(
                          icon: _useAnalogStick
                              ? Icons.control_camera_rounded
                              : Icons.gamepad_rounded,
                          label: _useAnalogStick ? 'Usar D-Pad' : 'Usar Stick',
                          accent: accent,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _useAnalogStick = !_useAnalogStick);
                            unawaited(_savePadPrefs());
                            _showToast(_useAnalogStick
                                ? 'Joystick analógico activado'
                                : 'D-Pad Pro 8 direcciones activado');
                          },
                        ),
                        _HudActionChip(
                          icon: _showTouchControls
                              ? Icons.visibility_off_rounded
                              : Icons.visibility_rounded,
                          label: _showTouchControls
                              ? 'Ocultar táctil'
                              : 'Mostrar táctil',
                          accent: accent,
                          onTap: () => setState(
                              () => _showTouchControls = !_showTouchControls),
                        ),
                        _HudActionChip(
                          icon: Icons.screen_rotation_rounded,
                          label: _landscape ? 'Modo portátil' : 'Horizontal',
                          accent: accent,
                          onTap: _toggleOrientation,
                        ),
                        _HudActionChip(
                          icon: Icons.refresh_rounded,
                          label: 'Reiniciar',
                          accent: accent,
                          onTap: _restartGame,
                        ),
                        _HudActionChip(
                          icon: _muted
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          label: _muted ? 'Audio' : 'Silenciar',
                          accent: accent,
                          onTap: _toggleMute,
                        ),
                        _HudActionChip(
                          icon: Icons.exit_to_app_rounded,
                          label: 'Salir',
                          accent: AppColors.liveRed,
                          danger: true,
                          onTap: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // ── Píldora flotante global de descargas de mods (arriba-derecha para no tapar SELECT/START) ──
            const Positioned(
              top: 10,
              right: 12,
              child: SafeArea(
                child: ArcadeModDownloadPill(),
              ),
            ),

            // ── Toast flotante (aislado con ValueNotifier para cero rebuilds) ──
            Positioned(
              top: 12,
              left: 96,
              right: 24,
              child: SafeArea(
                child: ValueListenableBuilder<String?>(
                  valueListenable: _toastNotifier,
                  builder: (context, toastText, _) {
                    if (toastText == null) return const SizedBox.shrink();
                    return Align(
                      alignment: Alignment.topCenter,
                      child: RepaintBoundary(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.84),
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(
                                color: accent.withValues(alpha: 0.45)),
                          ),
                          child: Text(
                            toastText,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        );
          },
        ),
      ),
    );
  }
}

class _HudActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accent;
  final bool danger;
  final VoidCallback onTap;

  const _HudActionChip({
    required this.icon,
    required this.label,
    required this.accent,
    required this.onTap,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: danger
              ? AppColors.liveRed.withValues(alpha: 0.16)
              : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: danger
                ? AppColors.liveRed.withValues(alpha: 0.45)
                : Colors.white.withValues(alpha: 0.12),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: danger ? AppColors.liveRed : accent),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
