import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import '../services/arcade_catalog_service.dart';
import '../services/arcade_local_server.dart';
import '../services/arcade_multiplayer_service.dart';
import '../services/arcade_native_retro_service.dart';
import '../services/device_control_service.dart';
import '../services/error_telemetry_service.dart';
import '../services/profile_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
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
  /// `-1` = Automático adaptativo (optimiza 1..5f según ping/jitter en datos móviles).
  int _rollbackDelay = -1;
  Timer? _nativeMetricsTimer;
  Timer? _rollbackPumpTimer;
  StreamSubscription<Uint8List>? _rbOutboundSub;
  StreamSubscription<Uint8List>? _rbPacketSub;
  StreamSubscription<({int frame, int delay, Uint8List data})>? _rbStateSub;
  StreamSubscription<Map<String, dynamic>>? _rbIceSub;
  int _localUdpPort = 0;
  String _lastSentUdpCandidate = '';
  String _lastPeerUdpCandidate = '';
  bool _resyncInFlight = false;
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
  bool _useAnalogStick = false;
  bool _hapticsEnabled = true;
  double _controlScale = 1.0;
  double _controlOpacity = 0.72;
  ArcadeControlConfig _ctrlCfg = const ArcadeControlConfig();
  bool _editingControls = false;
  int _saveSlot = 1;
  ArcadePerfMode _perfMode = ArcadePerfMode.auto;
  final ValueNotifier<String?> _toastNotifier = ValueNotifier<String?>(null);
  final ValueNotifier<String?> _perfBadgeNotifier = ValueNotifier<String?>(null);
  Timer? _toastTimer;
  String? _bootError;
  bool _autoOpenedMultiplayer = false;

  bool get _isNativeActive => _nativeSession != null;
  bool get _isRollbackGuest => widget.rollbackClient != null;
  int get _maxRollbackForConsole =>
      (widget.game.consoleId == 'psp' || widget.game.consoleId == 'n64')
          ? 12
          : 18;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _showTouchControls = !TvModeService.instance.isTv;
    _useAnalogStick =
        widget.game.consoleId == 'n64' || widget.game.consoleId == 'psp';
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

  void _handleNativeGamepadEvent(String type, int count) {
    if (!mounted) return;
    if (type == 'connected') {
      if (_showTouchControls) {
        setState(() => _showTouchControls = false);
      }
      _showToast(
        count > 1
            ? '$count mandos físicos conectados'
            : 'Mando físico conectado · Controles táctiles ocultos',
      );
    } else if (type == 'menu_toggle') {
      final next = !_menuOpen;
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
            unawaited(_nativeRetro.notifyPeerSilent(0));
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

  Future<void> _loadPadPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      if (!mounted) return;
      final rawCfg = sp.getString(_kControlConfigKey);
      final legacyScale = (sp.getDouble(_kScaleKey) ?? 1.0).clamp(0.75, 1.35);
      final legacyOpacity =
          (sp.getDouble(_kOpacityKey) ?? 0.72).clamp(0.18, 1.0);
      final legacyHaptics = sp.getBool(_kHapticsKey) ?? true;
      final loaded = rawCfg != null && rawCfg.isNotEmpty
          ? ArcadeControlConfig.decode(rawCfg)
          : ArcadeControlConfig(
              padScale: legacyScale,
              faceScale: legacyScale,
              opacity: legacyOpacity,
              hapticLevel: legacyHaptics ? 1 : 0,
            );
      setState(() {
        _ctrlCfg = loaded;
        _controlScale = loaded.padScale;
        _controlOpacity = loaded.opacity;
        _hapticsEnabled = loaded.hapticsEnabled;
        _perfMode = ArcadePerfMode.fromId(sp.getString(_kPerfModeKey));
        if (widget.game.consoleId != 'n64') {
          _useAnalogStick = sp.getBool(_kAnalogKey) ?? false;
        }
      });
      _syncNativeGamepadConfig();
    } catch (_) {}
  }

  Future<void> _savePadPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kControlConfigKey, _ctrlCfg.encode());
      await sp.setDouble(_kScaleKey, _ctrlCfg.padScale);
      await sp.setDouble(_kOpacityKey, _ctrlCfg.opacity);
      await sp.setBool(_kHapticsKey, _ctrlCfg.hapticsEnabled);
      await sp.setString(_kPerfModeKey, _perfMode.id);
      if (widget.game.consoleId != 'n64') {
        await sp.setBool(_kAnalogKey, _useAnalogStick);
      }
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
      await DeviceControlService.setScreenOrientation('auto');
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    } catch (_) {}
  }

  String _colorToHexCss(Color c) {
    final r = (c.r * 255).round().toRadixString(16).padLeft(2, '0');
    final g = (c.g * 255).round().toRadixString(16).padLeft(2, '0');
    final b = (c.b * 255).round().toRadixString(16).padLeft(2, '0');
    return '#$r$g$b';
  }

  Future<void> _bootEmulator() async {
    if (!mounted) return;
    try {
      final console = ArcadeCatalogService.consoleById(widget.game.consoleId);
      final saveFile =
          await ArcadeCatalogService.instance.saveStateFile(widget.game.id);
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
        await _server.stop();
        final sramPath = '${saveFile.path}.srm';
        final session = await _nativeRetro.startSession(
          consoleId: widget.game.consoleId,
          romPath: widget.romFile.path,
          sramPath: sramPath,
        );
        if (session != null && mounted) {
          setState(() {
            _nativeSession = session;
            _controller = null;
            _ready = true;
            _bootError = null;
          });
          _syncNativeGamepadConfig();
          _startNativeMetricsLoop();
          await ArcadeCatalogService.instance.markPlayed(widget.game);
          if (_isRollbackGuest) {
            _attachGuestRollbackSession();
          }
          return;
        }
        if (mounted) {
          setState(() {
            _bootError =
                'No se pudo abrir este juego. Intenta volver a descargarlo.';
          });
        }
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
              setState(() => _showTouchControls = false);
              _showToast('Mando físico conectado · Táctil oculto');
            } else if (m == 'gamepad:disconnected' &&
                !TvModeService.instance.isTv) {
              setState(() => _showTouchControls = true);
              _showToast('Mando desconectado · Controles táctiles activos');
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
        if (m.needsResync &&
            !_isRollbackGuest &&
            _mpHost.isRunning &&
            !_resyncInFlight) {
          unawaited(_triggerManualResync(silent: true));
        }
      } else {
        _perfBadgeNotifier.value = '${m.fps} FPS';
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
      const Duration(milliseconds: 60),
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
    _rbIceSub?.cancel();
    _rbIceSub = null;
    _localUdpPort = 0;
    _lastSentUdpCandidate = '';
    _lastPeerUdpCandidate = '';
    _rollbackActive = false;
  }

  /// Intercambia endpoint UDP público (STUN RFC 5389) + IP LAN a través del canal
  /// `rtc_ice` existente en `api.inutix.com` para NAT hole-punching P2P directo.
  void _scheduleUdpEndpointBroadcast({int? targetSlot}) {
    if (!_isNativeActive || _localUdpPort <= 0) return;
    Future<void> emitOnce() async {
      if (!mounted || !_isNativeActive || !_rollbackActive || _localUdpPort <= 0) {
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
    if (!candidate.startsWith('inutix-udp:') || !_isNativeActive) return;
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
    _rbIceSub?.cancel();
    _rbPacketSub = c.rollbackPackets.listen((pkt) {
      unawaited(_nativeRetro.feedRollbackPacket(pkt));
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
      await _nativeRetro.applyCompressedState(snap.data, snap.frame);
      if (!_rollbackActive) {
        final boundPort = await _nativeRetro.startRollback(
          localSlot: c.playerSlot,
          playerCount: 2,
          inputDelay: _rollbackDelay < 0 ? -1 : snap.delay,
          maxRollback: _maxRollbackForConsole,
          initialFrame: snap.frame,
        );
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
        _scheduleUdpEndpointBroadcast();
        c.reportTransport(ArcadeNetTransport.ggpoRollback);
        if (mounted) {
          _showToast('¡Conectado a la partida!');
          setState(() {});
        }
      } else {
        if (mounted) {
          debugPrint('[ArcadeMP] Resync aplicado en frame=${snap.frame}');
        }
      }
    });
    c.sendRollbackReady();
    _showToast('Uniéndote a la partida…');
  }

  Future<void> _handleHostRollbackReady(int slot, int udpPort) async {
    if (!_isNativeActive || !mounted) return;
    if (_rollbackActive) {
      // Si el invitado reconectó tras cambiar Wi-Fi <-> Datos o volver de segundo plano,
      // NO reiniciamos el contador de frames del anfitrión: enviamos snapshot en vivo.
      await _triggerManualResync(silent: true, targetSlot: slot);
      _lastSentUdpCandidate = '';
      _scheduleUdpEndpointBroadcast(targetSlot: slot);
      if (mounted) {
        _showToast('Jugador ${slot + 1} reconectado');
        setState(() {});
      }
      return;
    }
    final snap = await _nativeRetro.captureCompressedState();
    if (snap == null || snap.isEmpty) return;
    final total = _mpHost.totalPlayers.clamp(2, 4);
    final boundPort = await _nativeRetro.startRollback(
      localSlot: 0,
      playerCount: total,
      inputDelay: _rollbackDelay,
      maxRollback: _maxRollbackForConsole,
      initialFrame: 0,
    );
    _localUdpPort = boundPort;
    _rollbackActive = true;
    if (_mpHost.hasUdpRelay) {
      unawaited(_nativeRetro.setUdpRelay(
        host: _mpHost.udpRelayHost,
        port: _mpHost.udpRelayPort,
        token: _mpHost.udpToken,
      ));
    }
    _startRollbackPacketPump();
    _mpHost.sendRollbackState(
      snap,
      frame: 0,
      delay: _rollbackDelay < 0 ? 2 : _rollbackDelay,
      targetSlot: slot,
    );
    _scheduleUdpEndpointBroadcast(targetSlot: slot);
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
      final metrics = await _nativeRetro.getMetrics();
      final snap = await _nativeRetro.captureCompressedState();
      if (snap != null && snap.isNotEmpty) {
        _mpHost.sendRollbackState(
          snap,
          frame: metrics.currentFrame,
          delay: metrics.inputDelay.clamp(1, 5),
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
      if (_mpHost.totalPlayers <= 1 && _rollbackActive) {
        _stopRollbackTimers();
        unawaited(_nativeRetro.stopRollback());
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

  Future<void> _cyclePerfMode() async {
    HapticFeedback.selectionClick();
    final next = switch (_perfMode) {
      ArcadePerfMode.auto => ArcadePerfMode.performance,
      ArcadePerfMode.performance => ArcadePerfMode.quality,
      ArcadePerfMode.quality => ArcadePerfMode.auto,
    };
    setState(() {
      _perfMode = next;
      _menuOpen = false;
      _ready = false;
      _controller = null;
    });
    _lastSentInputs.clear();
    _perfBadgeNotifier.value = null;
    await _savePadPrefs();
    _showToast('Rendimiento: ${next.label} · Aplicando…');
    await _bootEmulator();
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

  String _nativeSlotPath(String basePath) =>
      _saveSlot == 1 ? '$basePath.native' : '$basePath.slot$_saveSlot.native';

  void _cycleSaveSlot() {
    HapticFeedback.selectionClick();
    setState(() => _saveSlot = (_saveSlot % 3) + 1);
    _showToast('Ranura de guardado $_saveSlot seleccionada');
  }

  Future<void> _saveState() async {
    HapticFeedback.lightImpact();
    if (_isNativeActive) {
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
    _nativeRetro.setGamepadEventHandler(null);
    unawaited(_nativeRetro.stopSession());
    unawaited(_server.stop());
    unawaited(_restoreSystemUi());
    super.dispose();
  }

  void _enterControlEditor() {
    HapticFeedback.selectionClick();
    setState(() {
      _menuOpen = false;
      _showTouchControls = true;
      _editingControls = true;
    });
    if (_isNativeActive && !_rollbackActive) {
      unawaited(_nativeRetro.setPaused(true));
    }
    _syncNativeGamepadConfig(forceCapture: false);
  }

  void _exitControlEditor({bool save = true}) {
    HapticFeedback.lightImpact();
    setState(() => _editingControls = false);
    if (save) {
      unawaited(_savePadPrefs());
      _showToast('Diseño de controles guardado');
    }
    if (_isNativeActive && !_rollbackActive && !_paused) {
      unawaited(_nativeRetro.setPaused(false));
    }
    _syncNativeGamepadConfig();
  }

  Future<void> _openControlsCustomizerSheet() async {
    HapticFeedback.selectionClick();
    final accent = AppColors.accentFor(context);
    final onAccent =
        accent.computeLuminance() > 0.55 ? Colors.black : Colors.white;
    setState(() => _menuOpen = false);
    _syncNativeGamepadConfig(forceCapture: false);
    if (_isNativeActive && !_rollbackActive) {
      unawaited(_nativeRetro.setPaused(true));
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            void applyCfg(ArcadeControlConfig next) {
              _updateControlConfig(next, persist: true);
              setSheetState(() {});
            }

            Widget presetChip(String label, ArcadeControlConfig preset, bool active) {
              return GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  applyCfg(
                    preset.copyWith(
                      showTurboButton: _ctrlCfg.showTurboButton,
                      showMacroAB: _ctrlCfg.showMacroAB,
                      swapAB: _ctrlCfg.swapAB,
                      aspectMode: _ctrlCfg.aspectMode,
                      hapticLevel: _ctrlCfg.hapticLevel,
                    ),
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: active
                        ? accent.withValues(alpha: 0.24)
                        : Colors.white.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: active ? accent : Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: active ? Colors.white : const Color(0xFFD0D5E0),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              );
            }

            Widget sliderRow({
              required String title,
              required String valueText,
              required double value,
              required double min,
              required double max,
              required ValueChanged<double> onChanged,
            }) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        valueText,
                        style: TextStyle(
                          color: accent,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                  SliderTheme(
                    data: SliderTheme.of(ctx).copyWith(
                      activeTrackColor: accent,
                      inactiveTrackColor: Colors.white.withValues(alpha: 0.14),
                      thumbColor: Colors.white,
                      overlayColor: accent.withValues(alpha: 0.18),
                      trackHeight: 3.5,
                    ),
                    child: Slider(
                      value: value.clamp(min, max),
                      min: min,
                      max: max,
                      onChanged: onChanged,
                    ),
                  ),
                ],
              );
            }

            Widget toggleRow({
              required IconData icon,
              required String title,
              required String subtitle,
              required bool value,
              required ValueChanged<bool> onChanged,
            }) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Icon(icon, size: 18, color: accent),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            subtitle,
                            style: const TextStyle(
                              color: Color(0xFF8F96A3),
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: value,
                      activeThumbColor: onAccent,
                      activeTrackColor: accent,
                      onChanged: (v) {
                        HapticFeedback.selectionClick();
                        onChanged(v);
                      },
                    ),
                  ],
                ),
              );
            }

            final maxH = MediaQuery.sizeOf(ctx).height * 0.84;
            return Container(
              constraints: BoxConstraints(maxHeight: maxH),
              decoration: BoxDecoration(
                color: const Color(0xF511131B),
                borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
                border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 10),
                    Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.24),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                      child: Row(
                        children: [
                          Icon(Icons.tune_rounded, color: accent, size: 20),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'Personalizar controles y pantalla',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              HapticFeedback.lightImpact();
                              applyCfg(const ArcadeControlConfig());
                              _showToast('Controles restablecidos');
                            },
                            child: const Text(
                              'Restablecer',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Botón principal: Editor visual arrastrable
                            if (_landscape)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 14),
                                child: SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: accent,
                                      foregroundColor: onAccent,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 11,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                    onPressed: () {
                                      Navigator.of(sheetCtx).pop();
                                      _enterControlEditor();
                                    },
                                    icon: const Icon(
                                      Icons.open_with_rounded,
                                      size: 18,
                                    ),
                                    label: const Text(
                                      'Mover botones libremente en pantalla',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                            // Presets rápidos
                            const Text(
                              'Diseños rápidos',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                presetChip(
                                  'Estándar',
                                  ArcadeControlConfig.standard,
                                  !_ctrlCfg.leftHanded &&
                                      (_ctrlCfg.padScale - 1.0).abs() < 0.05 &&
                                      !_ctrlCfg.hasCustomOffsets,
                                ),
                                presetChip(
                                  'Compacto',
                                  ArcadeControlConfig.compact,
                                  (_ctrlCfg.padScale - 0.85).abs() < 0.05,
                                ),
                                presetChip(
                                  'Dedos grandes',
                                  ArcadeControlConfig.large,
                                  (_ctrlCfg.padScale - 1.22).abs() < 0.05,
                                ),
                                presetChip(
                                  'Modo Zurdo',
                                  ArcadeControlConfig.leftHandedPreset,
                                  _ctrlCfg.leftHanded,
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),

                            // Sliders continuos
                            sliderRow(
                              title: 'Tamaño D-Pad / Stick',
                              valueText: '${(_ctrlCfg.padScale * 100).round()}%',
                              value: _ctrlCfg.padScale,
                              min: 0.75,
                              max: 1.35,
                              onChanged: (v) =>
                                  applyCfg(_ctrlCfg.copyWith(padScale: v)),
                            ),
                            sliderRow(
                              title: 'Tamaño Botones A/B/X/Y',
                              valueText: '${(_ctrlCfg.faceScale * 100).round()}%',
                              value: _ctrlCfg.faceScale,
                              min: 0.75,
                              max: 1.35,
                              onChanged: (v) =>
                                  applyCfg(_ctrlCfg.copyWith(faceScale: v)),
                            ),
                            sliderRow(
                              title: 'Transparencia / Opacidad',
                              valueText: '${(_ctrlCfg.opacity * 100).round()}%',
                              value: _ctrlCfg.opacity,
                              min: 0.18,
                              max: 1.0,
                              onChanged: (v) =>
                                  applyCfg(_ctrlCfg.copyWith(opacity: v)),
                            ),
                            sliderRow(
                              title: 'Zona muerta del Stick / D-Pad',
                              valueText: '${(_ctrlCfg.deadzone * 100).round()}%',
                              value: _ctrlCfg.deadzone,
                              min: 0.08,
                              max: 0.35,
                              onChanged: (v) =>
                                  applyCfg(_ctrlCfg.copyWith(deadzone: v)),
                            ),
                            const SizedBox(height: 8),

                            // Vibración graduada
                            const Text(
                              'Intensidad de vibración',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              children: [
                                for (final entry in const [
                                  (0, 'Apagada'),
                                  (1, 'Suave'),
                                  (2, 'Fuerte'),
                                ])
                                  ChoiceChip(
                                    label: Text(entry.$2),
                                    selected: _ctrlCfg.hapticLevel == entry.$1,
                                    selectedColor: accent.withValues(alpha: 0.28),
                                    backgroundColor:
                                        Colors.white.withValues(alpha: 0.06),
                                    labelStyle: TextStyle(
                                      color: _ctrlCfg.hapticLevel == entry.$1
                                          ? Colors.white
                                          : const Color(0xFFCBD5E1),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                    onSelected: (_) {
                                      HapticFeedback.selectionClick();
                                      applyCfg(_ctrlCfg.copyWith(
                                          hapticLevel: entry.$1));
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 14),

                            // Relación de pantalla
                            const Text(
                              'Relación de pantalla',
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              children: [
                                for (final entry in const [
                                  ('original', 'Original (4:3)'),
                                  ('wide', 'Ancha (16:9)'),
                                  ('stretch', 'Pantalla completa'),
                                ])
                                  ChoiceChip(
                                    label: Text(entry.$2),
                                    selected: _ctrlCfg.aspectMode == entry.$1,
                                    selectedColor: accent.withValues(alpha: 0.28),
                                    backgroundColor:
                                        Colors.white.withValues(alpha: 0.06),
                                    labelStyle: TextStyle(
                                      color: _ctrlCfg.aspectMode == entry.$1
                                          ? Colors.white
                                          : const Color(0xFFCBD5E1),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                    onSelected: (_) {
                                      HapticFeedback.selectionClick();
                                      applyCfg(_ctrlCfg.copyWith(
                                          aspectMode: entry.$1));
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 12),

                            // Switches avanzados
                            toggleRow(
                              icon: Icons.bolt_rounded,
                              title: 'Botón TURBO (Disparo rápido)',
                              subtitle:
                                  'Mantén pulsado para disparar automáticamente a 15 Hz',
                              value: _ctrlCfg.showTurboButton,
                              onChanged: (v) =>
                                  applyCfg(_ctrlCfg.copyWith(showTurboButton: v)),
                            ),
                            toggleRow(
                              icon: Icons.layers_rounded,
                              title: 'Botón combo A+B',
                              subtitle:
                                  'Presiona A y B al mismo tiempo con un solo dedo',
                              value: _ctrlCfg.showMacroAB,
                              onChanged: (v) =>
                                  applyCfg(_ctrlCfg.copyWith(showMacroAB: v)),
                            ),
                            toggleRow(
                              icon: Icons.swap_horiz_rounded,
                              title: 'Modo Zurdo',
                              subtitle:
                                  'Coloca el D-Pad/Stick a la derecha y botones a la izquierda',
                              value: _ctrlCfg.leftHanded,
                              onChanged: (v) =>
                                  applyCfg(_ctrlCfg.copyWith(leftHanded: v)),
                            ),
                            toggleRow(
                              icon: Icons.sports_esports_rounded,
                              title: 'Invertir botones A ↔ B / X ↔ Y',
                              subtitle:
                                  'Aplica al mando táctil y a controles Bluetooth/USB (Xbox/PS)',
                              value: _ctrlCfg.swapAB,
                              onChanged: (v) =>
                                  applyCfg(_ctrlCfg.copyWith(swapAB: v)),
                            ),
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.04),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.08),
                                ),
                              ),
                              child: const Row(
                                children: [
                                  Icon(
                                    Icons.tv_rounded,
                                    size: 16,
                                    color: Color(0xFF38BDF8),
                                  ),
                                  SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Mandos Bluetooth/USB y Android TV activos (hasta 4 jugadores). Pulsa SELECT + START o botón Menú para abrir este menú.',
                                      style: TextStyle(
                                        color: Color(0xFF94A3B8),
                                        fontSize: 11,
                                        height: 1.35,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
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
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Volver al catálogo'),
              ),
            ],
          ),
        ),
      );
    }
    if (_nativeSession != null) {
      final isTouchConsole = widget.game.consoleId == 'nds';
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
          }
          return view;
        },
      );
      final aspect = _ctrlCfg.aspectMode;
      final Widget framed = aspect == 'stretch'
          ? SizedBox.expand(child: textureBody)
          : AspectRatio(
              aspectRatio:
                  aspect == 'wide' ? (16.0 / 9.0) : _nativeSession!.aspectRatio,
              child: textureBody,
            );
      return Container(
        color: Colors.black,
        alignment: Alignment.center,
        child: framed,
      );
    }
    if (_controller != null) {
      return RepaintBoundary(child: WebViewWidget(controller: _controller!));
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: accent, strokeWidth: 2.6),
          const SizedBox(height: 14),
          Text(
            widget.game.title,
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
                        onInputBatch: _sendInputBatch,
                      ),
                    ),
                  ),

                // ── Modo Horizontal (overlay táctil ergonómico en los laterales) ──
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
                      onEditConfigChanged: (next) =>
                          _updateControlConfig(next, persist: false),
                      onInputBatch: _sendInputBatch,
                    ),
                  ),

                // ── Barra flotante del Editor Visual de Controles ─────────────
                if (_editingControls)
                  Positioned(
                    top: 10,
                    left: 0,
                    right: 0,
                    child: SafeArea(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xEB10121A),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: accent.withValues(alpha: 0.7),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.open_with_rounded,
                                  size: 16, color: accent),
                              const SizedBox(width: 8),
                              const Text(
                                'Arrastra los controles',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(width: 12),
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  foregroundColor: const Color(0xFFCBD5E1),
                                ),
                                onPressed: () => _updateControlConfig(
                                  _ctrlCfg.resetOffsets(),
                                  persist: false,
                                ),
                                child: const Text('Restablecer'),
                              ),
                              const SizedBox(width: 4),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  backgroundColor: accent,
                                  foregroundColor:
                                      accent.computeLuminance() > 0.55
                                          ? Colors.black
                                          : Colors.white,
                                ),
                                onPressed: () => _exitControlEditor(save: true),
                                child: const Text('Guardar'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

            // ── Botón discreto HUD superior ───────────────────────────────
            if (!_editingControls)
            Positioned(
              top: 8,
              left: 12,
              child: SafeArea(
                child: TvFocusable(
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
                        if (_isNativeActive)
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
                        if (!_isNativeActive)
                          _HudActionChip(
                            icon: Icons.speed_rounded,
                            label: 'Modo: ${_perfMode.label}',
                            accent: _perfMode == ArcadePerfMode.performance
                                ? const Color(0xFF10B981)
                                : accent,
                            onTap: _cyclePerfMode,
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
