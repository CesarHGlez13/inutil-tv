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

  const ArcadeEmulatorScreen({
    super.key,
    required this.game,
    required this.romFile,
    this.autoOpenMultiplayer = false,
  });

  @override
  State<ArcadeEmulatorScreen> createState() => _ArcadeEmulatorScreenState();
}

class _ArcadeEmulatorScreenState extends State<ArcadeEmulatorScreen> {
  static const _kScaleKey = 'inutix_arcade_pad_scale_v1';
  static const _kOpacityKey = 'inutix_arcade_pad_opacity_v1';
  static const _kHapticsKey = 'inutix_arcade_pad_haptics_v1';
  static const _kAnalogKey = 'inutix_arcade_pad_analog_v1';
  static const _kPerfModeKey = 'inutix_arcade_perf_mode_v1';

  final _server = ArcadeLocalServer();
  final _mpHost = ArcadeMultiplayerHost();
  final Map<int, int> _lastSentInputs = {};
  WebViewController? _controller;
  bool _ready = false;
  bool _menuOpen = false;
  bool _landscape = true;
  bool _muted = false;
  bool _showTouchControls = true;
  bool _useAnalogStick = false;
  bool _hapticsEnabled = true;
  double _controlScale = 1.0;
  double _controlOpacity = 0.72;
  ArcadePerfMode _perfMode = ArcadePerfMode.auto;
  final ValueNotifier<String?> _toastNotifier = ValueNotifier<String?>(null);
  final ValueNotifier<String?> _perfBadgeNotifier = ValueNotifier<String?>(null);
  Timer? _toastTimer;
  String? _bootError;
  bool _autoOpenedMultiplayer = false;

  @override
  void initState() {
    super.initState();
    _showTouchControls = !TvModeService.instance.isTv;
    _useAnalogStick = widget.game.consoleId == 'n64';
    _mpHost.addListener(_onMultiplayerChanged);
    _applyImmersiveAndOrientation(landscape: true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _initAndBoot());
  }

  void _onMultiplayerChanged() {
    if (mounted) setState(() {});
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
      setState(() {
        _controlScale = (sp.getDouble(_kScaleKey) ?? 1.0).clamp(0.85, 1.2);
        _controlOpacity = (sp.getDouble(_kOpacityKey) ?? 0.72).clamp(0.38, 0.92);
        _hapticsEnabled = sp.getBool(_kHapticsKey) ?? true;
        _perfMode = ArcadePerfMode.fromId(sp.getString(_kPerfModeKey));
        if (widget.game.consoleId != 'n64') {
          _useAnalogStick = sp.getBool(_kAnalogKey) ?? false;
        }
      });
    } catch (_) {}
  }

  Future<void> _savePadPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setDouble(_kScaleKey, _controlScale);
      await sp.setDouble(_kOpacityKey, _controlOpacity);
      await sp.setBool(_kHapticsKey, _hapticsEnabled);
      await sp.setString(_kPerfModeKey, _perfMode.id);
      if (widget.game.consoleId != 'n64') {
        await sp.setBool(_kAnalogKey, _useAnalogStick);
      }
    } catch (_) {}
  }

  Future<void> _applyImmersiveAndOrientation({required bool landscape}) async {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      if (landscape) {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } else {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]);
      }
    } catch (_) {}
  }

  Future<void> _restoreSystemUi() async {
    try {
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
      final accentCss = _colorToHexCss(AppColors.accentFor(context));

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
            } else if (m.startsWith('mirror:')) {
              _mpHost.broadcastMirrorFrame(m.substring(7));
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

  void _sendInputBatch(List<List<int>> batch) {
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
    final ctrl = _controller;
    if (ctrl == null || batch.isEmpty) return;
    unawaited(
      ctrl.runJavaScript(
        'window.inutixPlayerBatch($playerSlot,${jsonEncode(batch)});',
      ),
    );
  }

  void _releaseRemotePlayer(int playerSlot) {
    final ctrl = _controller;
    if (ctrl != null) {
      unawaited(ctrl.runJavaScript('window.inutixReleasePlayer($playerSlot);'));
    }
    _showToast('Jugador ${playerSlot + 1} desconectado');
  }

  void _setMirrorActive(bool active) {
    final ctrl = _controller;
    if (ctrl == null) return;
    unawaited(
      ctrl.runJavaScript('window.inutixSetMirror(${active ? 'true' : 'false'});'),
    );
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
    var startingOnline = false;
    var startingLan = false;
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
            return AnimatedBuilder(
              animation: _mpHost,
              builder: (context, _) {
                final room = _mpHost.roomDescriptor;
                final players = _mpHost.connectedPlayers;
                final isOnline = _mpHost.isOnline;

                Future<void> launchOnline() async {
                  if (startingOnline || startingLan) return;
                  setSheetState(() {
                    startingOnline = true;
                    startErr = null;
                  });
                  final console =
                      ArcadeCatalogService.consoleById(widget.game.consoleId);
                  final hostName = ProfileService.instance.activeProfile.name;
                  final ok = await _mpHost.startOnline(
                    game: widget.game,
                    console: console,
                    hostName: hostName,
                    onInput: _sendRemotePlayerBatch,
                    onPlayerDisconnected: _releaseRemotePlayer,
                    onMirrorNeedChanged: _setMirrorActive,
                  );
                  if (!sheetCtx.mounted) return;
                  setSheetState(() {
                    startingOnline = false;
                    if (!ok) {
                      startErr = _mpHost.lastError ??
                          'No se pudo abrir la sala en línea';
                    }
                  });
                  if (ok) {
                    _showToast('Sala En Línea abierta · Código ${_mpHost.code}');
                  }
                }

                Future<void> launchLan() async {
                  if (startingOnline || startingLan) return;
                  setSheetState(() {
                    startingLan = true;
                    startErr = null;
                  });
                  final console =
                      ArcadeCatalogService.consoleById(widget.game.consoleId);
                  final hostName = ProfileService.instance.activeProfile.name;
                  final ok = await _mpHost.start(
                    game: widget.game,
                    console: console,
                    hostName: hostName,
                    onInput: _sendRemotePlayerBatch,
                    onPlayerDisconnected: _releaseRemotePlayer,
                    onMirrorNeedChanged: _setMirrorActive,
                  );
                  if (!sheetCtx.mounted) return;
                  setSheetState(() {
                    startingLan = false;
                    if (!ok) {
                      startErr = 'No se pudo abrir la sala Local Wi-Fi';
                    }
                  });
                  if (ok) {
                    _showToast('Sala Wi-Fi abierta · Código ${_mpHost.code}');
                  }
                }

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
                                            ? 'Multijugador En Línea (hasta 4J)'
                                            : 'Multijugador Local Wi-Fi (hasta 4J)')
                                        : 'Crear Sala Multijugador (hasta 4J)',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  Text(
                                    _mpHost.isRunning
                                        ? '${widget.game.title} · ${_mpHost.totalPlayers}/4 jugadores'
                                        : 'Elige jugar por Internet (4G/Wi-Fi) o en tu misma red Wi-Fi',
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

                        // Selector inicial: En Línea (Internet) vs Local Wi-Fi
                        if (!_mpHost.isRunning) ...[
                          Material(
                            color: accent.withValues(alpha: 0.14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(
                                color: accent.withValues(alpha: 0.55),
                              ),
                            ),
                            child: ListTile(
                              onTap: startingOnline ? null : launchOnline,
                              leading: CircleAvatar(
                                backgroundColor: accent.withValues(alpha: 0.22),
                                child: startingOnline
                                    ? SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: accent,
                                        ),
                                      )
                                    : Icon(Icons.public_rounded, color: accent),
                              ),
                              title: const Text(
                                'Sala En Línea (Internet)',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              subtitle: const Text(
                                'Juega con amigos en cualquier ciudad o 4G/5G usando un código de 6 letras.',
                                style: TextStyle(
                                  color: Color(0xFFCBD5E1),
                                  fontSize: 11.5,
                                ),
                              ),
                              trailing: Icon(
                                Icons.chevron_right_rounded,
                                color: accent,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Material(
                            color: Colors.white.withValues(alpha: 0.05),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                              side: BorderSide(
                                color: Colors.white.withValues(alpha: 0.14),
                              ),
                            ),
                            child: ListTile(
                              onTap: startingLan ? null : launchLan,
                              leading: CircleAvatar(
                                backgroundColor:
                                    Colors.white.withValues(alpha: 0.10),
                                child: startingLan
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.wifi_rounded,
                                        color: Colors.white,
                                      ),
                              ),
                              title: const Text(
                                'Sala Local Wi-Fi (<8 ms)',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              subtitle: const Text(
                                'Ideal para Smart TV o 2 celulares en casa (funciona incluso sin internet).',
                                style: TextStyle(
                                  color: Color(0xFF94A3B8),
                                  fontSize: 11.5,
                                ),
                              ),
                              trailing: const Icon(
                                Icons.chevron_right_rounded,
                                color: Colors.white54,
                              ),
                            ),
                          ),
                          if (startErr != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              startErr!,
                              style: const TextStyle(
                                color: AppColors.liveRed,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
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
                                              ? 'Servidor: api.inutix.com (TLS 1.3)'
                                              : 'Wi-Fi: ${_mpHost.addressLabel}',
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          isOnline
                                              ? 'Tu amigo entra en Arcade → Multijugador → En línea con este código.'
                                              : 'En el otro celular: Arcade → Multijugador → Local Wi-Fi.',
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
                          const Text(
                            'Jugadores conectados',
                            style: TextStyle(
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
                                  backgroundColor: const Color(0xFF10B981)
                                      .withValues(alpha: 0.22),
                                  child: Text(
                                    'J${p.playerNumber}',
                                    style: const TextStyle(
                                      color: Color(0xFF10B981),
                                      fontSize: 11,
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
                                  p.mirrorEnabled
                                      ? 'Mando + Pantalla espejo en vivo'
                                      : (isOnline
                                          ? 'Mando En Línea'
                                          : 'Mando inalámbrico TV (<8 ms)'),
                                  style: const TextStyle(
                                    color: Color(0xFF94A3B8),
                                    fontSize: 11,
                                  ),
                                ),
                                trailing: IconButton(
                                  icon: const Icon(
                                    Icons.person_remove_rounded,
                                    color: AppColors.liveRed,
                                    size: 18,
                                  ),
                                  onPressed: () =>
                                      unawaited(_mpHost.kickPlayer(p.slot)),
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
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    _toastNotifier.value = text;
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) _toastNotifier.value = null;
    });
  }

  Future<void> _saveState() async {
    final ctrl = _controller;
    if (ctrl == null) return;
    HapticFeedback.lightImpact();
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
    final ctrl = _controller;
    if (ctrl == null) return;
    HapticFeedback.lightImpact();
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
    final ctrl = _controller;
    if (ctrl == null) return;
    HapticFeedback.lightImpact();
    try {
      await ctrl.runJavaScript('window.inutixRestart()');
      _showToast('Juego reiniciado');
    } catch (_) {}
    if (mounted) setState(() => _menuOpen = false);
  }

  Future<void> _toggleMute() async {
    final ctrl = _controller;
    if (ctrl == null) return;
    HapticFeedback.selectionClick();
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
    Future.delayed(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      final ctrl = _controller;
      if (ctrl != null) {
        unawaited(ctrl.runJavaScript("window.dispatchEvent(new Event('resize'));"));
      }
    });
  }

  void _cycleScale() {
    HapticFeedback.selectionClick();
    setState(() {
      if (_controlScale < 0.95) {
        _controlScale = 1.0;
      } else if (_controlScale < 1.1) {
        _controlScale = 1.16;
      } else {
        _controlScale = 0.86;
      }
    });
    unawaited(_savePadPrefs());
    final label = _controlScale < 0.95
        ? 'Compacto'
        : (_controlScale > 1.1 ? 'Grande' : 'Normal');
    _showToast('Tamaño de controles: $label');
  }

  void _cycleOpacity() {
    HapticFeedback.selectionClick();
    setState(() {
      if (_controlOpacity < 0.5) {
        _controlOpacity = 0.72;
      } else if (_controlOpacity < 0.8) {
        _controlOpacity = 0.90;
      } else {
        _controlOpacity = 0.42;
      }
    });
    unawaited(_savePadPrefs());
    _showToast('Opacidad: ${(_controlOpacity * 100).round()}%');
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _toastNotifier.dispose();
    _perfBadgeNotifier.dispose();
    _mpHost.removeListener(_onMultiplayerChanged);
    unawaited(_mpHost.stop());
    _mpHost.dispose();
    unawaited(_server.stop());
    unawaited(_restoreSystemUi());
    super.dispose();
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
                      onInputBatch: _sendInputBatch,
                    ),
                  ),

            // ── Botón discreto HUD superior ───────────────────────────────
            Positioned(
              top: 8,
              left: 12,
              child: SafeArea(
                child: TvFocusable(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => setState(() => _menuOpen = !_menuOpen),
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
                        _HudActionChip(
                          icon: Icons.speed_rounded,
                          label: 'Modo: ${_perfMode.label}',
                          accent: _perfMode == ArcadePerfMode.performance
                              ? const Color(0xFF10B981)
                              : accent,
                          onTap: _cyclePerfMode,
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
                          icon: Icons.photo_size_select_large_rounded,
                          label: 'Tamaño',
                          accent: accent,
                          onTap: _cycleScale,
                        ),
                        _HudActionChip(
                          icon: Icons.opacity_rounded,
                          label: 'Opacidad',
                          accent: accent,
                          onTap: _cycleOpacity,
                        ),
                        _HudActionChip(
                          icon: Icons.vibration_rounded,
                          label: _hapticsEnabled ? 'Vibración: Sí' : 'Vibración: No',
                          accent: accent,
                          onTap: () {
                            setState(() => _hapticsEnabled = !_hapticsEnabled);
                            unawaited(_savePadPrefs());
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
