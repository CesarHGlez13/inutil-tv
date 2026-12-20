import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import '../services/arcade_catalog_service.dart';
import '../services/arcade_local_server.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../widgets/tv_focusable.dart';

/// Pantalla de emulación fullscreen de Inutix Arcade.
///
/// Corre EmulatorJS (cores WASM bajo demanda) sobre un `HttpServer` local en
/// `127.0.0.1` sirviendo la ROM descargada directamente desde almacenamiento
/// local, con soporte de:
/// - Controles táctiles virtuales en móvil
/// - Mandos Bluetooth / USB en móvil y Smart TV (Gamepad API)
/// - Save States persistentes en disco (`inutix_arcade/saves/`)
/// - Rotación libre Horizontal ↔ Vertical y HUD retráctil minimalista
class ArcadeEmulatorScreen extends StatefulWidget {
  final ArcadeGame game;
  final File romFile;

  const ArcadeEmulatorScreen({
    super.key,
    required this.game,
    required this.romFile,
  });

  @override
  State<ArcadeEmulatorScreen> createState() => _ArcadeEmulatorScreenState();
}

class _ArcadeEmulatorScreenState extends State<ArcadeEmulatorScreen> {
  final _server = ArcadeLocalServer();
  WebViewController? _controller;
  bool _ready = false;
  bool _menuOpen = false;
  bool _landscape = true;
  bool _muted = false;
  String? _toastText;
  Timer? _toastTimer;
  String? _bootError;

  @override
  void initState() {
    super.initState();
    _applyImmersiveAndOrientation(landscape: true);
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootEmulator());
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

      final playUri = await _server.start(
        game: widget.game,
        console: console,
        romFile: widget.romFile,
        saveFile: saveFile,
        accentHexCss: accentCss,
      );

      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(AppColors.carbonScaffold)
        ..addJavaScriptChannel(
          'InutixBridge',
          onMessageReceived: (msg) {
            if (!mounted) return;
            if (msg.message == 'started') {
              setState(() => _ready = true);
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
          ),
        );

      // Permitir audio/video automático sin bloqueo de gesto en Android WebView.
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

  void _showToast(String text) {
    _toastTimer?.cancel();
    setState(() => _toastText = text);
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _toastText = null);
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
      if (s == 'saved') {
        _showToast('Partida guardada');
      } else {
        _showToast('Espera a que el juego termine de iniciar');
      }
    } catch (_) {
      _showToast('Usa el botón Guardar del menú inferior del emulador');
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
      _showToast('No se pudo cargar la partida guardada');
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
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    unawaited(_server.stop());
    unawaited(_restoreSystemUi());
    super.dispose();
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
        body: Stack(
          children: [
            // ── WebView Emulador ──────────────────────────────────────────
            if (_bootError != null)
              Center(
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
              )
            else if (_controller != null)
              Positioned.fill(
                child: WebViewWidget(controller: _controller!),
              )
            else
              Center(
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
              ),

            // ── Botón discreto HUD superior ───────────────────────────────
            Positioned(
              top: 10,
              left: 12,
              child: SafeArea(
                child: TvFocusable(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => setState(() => _menuOpen = !_menuOpen),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.62),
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
                          _menuOpen ? 'Cerrar' : console.shortName,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // ── Barra desplegable rápida de acciones ──────────────────────
            if (_menuOpen)
              Positioned(
                top: 52,
                left: 12,
                right: 12,
                child: SafeArea(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xEE101116),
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
                          icon: Icons.refresh_rounded,
                          label: 'Reiniciar',
                          accent: accent,
                          onTap: _restartGame,
                        ),
                        _HudActionChip(
                          icon: Icons.screen_rotation_rounded,
                          label: _landscape ? 'Vertical' : 'Horizontal',
                          accent: accent,
                          onTap: _toggleOrientation,
                        ),
                        _HudActionChip(
                          icon: _muted
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          label: _muted ? 'Activar audio' : 'Silenciar',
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

            // ── Toast flotante ────────────────────────────────────────────
            if (_toastText != null)
              Positioned(
                bottom: 24,
                left: 24,
                right: 24,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.82),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: accent.withValues(alpha: 0.4)),
                    ),
                    child: Text(
                      _toastText!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
          ],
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
