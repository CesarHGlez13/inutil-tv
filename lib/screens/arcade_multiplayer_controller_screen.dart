import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/arcade_catalog_service.dart';
import '../services/arcade_multiplayer_service.dart';
import '../theme/app_colors.dart';
import '../widgets/arcade_touch_gamepad.dart';

/// Mando Inalámbrico Multijugador (Jugador 2 / J3 / J4) para Inutix Arcade.
///
/// Soporta dos modos con 1 toque:
/// - **Mando TV (Horizontal):** control ergonómico a pantalla completa para
///   jugar mirando la Smart TV o tablet con <8 ms de latencia.
/// - **Pantalla Espejo (Vertical portátil):** muestra el juego del anfitrión
///   en vivo arriba y el gamepad portátil completo abajo (celular ↔ celular).
class ArcadeMultiplayerControllerScreen extends StatefulWidget {
  final ArcadeMultiplayerClient client;

  const ArcadeMultiplayerControllerScreen({
    super.key,
    required this.client,
  });

  @override
  State<ArcadeMultiplayerControllerScreen> createState() =>
      _ArcadeMultiplayerControllerScreenState();
}

class _ArcadeMultiplayerControllerScreenState
    extends State<ArcadeMultiplayerControllerScreen> {
  bool _useAnalogStick = false;
  bool _hapticsEnabled = true;
  double _controlScale = 1.0;

  @override
  void initState() {
    super.initState();
    _useAnalogStick = widget.client.consoleId == 'n64';
    widget.client.addListener(_onClientChanged);
    _applyOrientation(landscape: !widget.client.mirrorEnabled);
  }

  void _onClientChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _applyOrientation({required bool landscape}) async {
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

  void _toggleMirror() {
    HapticFeedback.selectionClick();
    final next = !widget.client.mirrorEnabled;
    widget.client.setMirrorEnabled(next);
    unawaited(_applyOrientation(landscape: !next));
  }

  @override
  void dispose() {
    widget.client.removeListener(_onClientChanged);
    widget.client.dispose();
    unawaited(_restoreSystemUi());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.client;
    final console = ArcadeCatalogService.consoleById(c.consoleId);
    final accent = Color(console.accentHex);
    final isMirror = c.mirrorEnabled;

    if (!c.isConnected) {
      return Scaffold(
        backgroundColor: AppColors.carbonScaffold,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.link_off_rounded, size: 52, color: accent),
                const SizedBox(height: 14),
                Text(
                  c.disconnectReason ?? 'Conexión finalizada',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Puedes volver a unirte en cualquier momento desde Multijugador.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFF8F96A3), fontSize: 13),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.arrow_back_rounded),
                  label: const Text('Volver a Arcade'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.carbonScaffold,
      body: SafeArea(
        child: Column(
          children: [
            // Barra superior compacta de estado multijugador
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: accent.withValues(alpha: 0.6)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                            color: Color(0xFF10B981),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'J${c.playerNumber} · ${console.shortName}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        if (c.latencyMs > 0) ...[
                          const SizedBox(width: 6),
                          Text(
                            '${c.latencyMs} ms',
                            style: const TextStyle(
                              color: Color(0xFF94A3B8),
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      c.gameTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  _MiniActionPill(
                    icon: isMirror
                        ? Icons.tv_rounded
                        : Icons.screen_share_rounded,
                    label: isMirror ? 'Solo mando' : 'Ver pantalla',
                    active: isMirror,
                    accent: accent,
                    onTap: _toggleMirror,
                  ),
                  const SizedBox(width: 6),
                  _MiniActionPill(
                    icon: _useAnalogStick
                        ? Icons.control_camera_rounded
                        : Icons.gamepad_rounded,
                    label: _useAnalogStick ? 'D-Pad' : 'Stick',
                    active: _useAnalogStick,
                    accent: accent,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _useAnalogStick = !_useAnalogStick);
                    },
                  ),
                  const SizedBox(width: 6),
                  _MiniActionPill(
                    icon: Icons.vibration_rounded,
                    label: _hapticsEnabled ? 'Vibra' : 'Sin vib',
                    active: _hapticsEnabled,
                    accent: accent,
                    onTap: () =>
                        setState(() => _hapticsEnabled = !_hapticsEnabled),
                  ),
                  const SizedBox(width: 6),
                  _MiniActionPill(
                    icon: Icons.close_rounded,
                    label: 'Salir',
                    active: false,
                    danger: true,
                    accent: AppColors.liveRed,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),

            // Pantalla espejo en vivo (solo cuando el invitado activa «Ver pantalla»)
            if (isMirror)
              Expanded(
                flex: 46,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      width: double.infinity,
                      color: Colors.black,
                      child: RepaintBoundary(
                        child: ValueListenableBuilder<Uint8List?>(
                          valueListenable: c.mirrorFrameNotifier,
                          builder: (context, bytes, _) {
                            if (bytes == null || bytes.isEmpty) {
                              return Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: CircularProgressIndicator(
                                        color: accent,
                                        strokeWidth: 2.2,
                                      ),
                                    ),
                                    const SizedBox(height: 10),
                                    const Text(
                                      'Recibiendo imagen del anfitrión…',
                                      style: TextStyle(
                                        color: Colors.white60,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }
                            return Image.memory(
                              bytes,
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                              filterQuality: FilterQuality.low,
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // Controlador táctil nativo Pro del Jugador 2/3/4
            Expanded(
              flex: isMirror ? 54 : 100,
              child: ArcadeTouchGamepad(
                consoleId: c.consoleId,
                accent: accent,
                landscape: !isMirror,
                useAnalogStick: _useAnalogStick,
                controlScale: _controlScale,
                opacity: 0.94,
                hapticsEnabled: _hapticsEnabled,
                onInputBatch: c.sendInputBatch,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniActionPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final bool danger;
  final Color accent;
  final VoidCallback onTap;

  const _MiniActionPill({
    required this.icon,
    required this.label,
    required this.active,
    required this.accent,
    required this.onTap,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    final fg = danger
        ? AppColors.liveRed
        : (active ? Colors.white : Colors.white70);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: danger
              ? AppColors.liveRed.withValues(alpha: 0.16)
              : (active
                  ? accent.withValues(alpha: 0.28)
                  : Colors.white.withValues(alpha: 0.08)),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: danger
                ? AppColors.liveRed.withValues(alpha: 0.45)
                : (active
                    ? accent.withValues(alpha: 0.65)
                    : Colors.white.withValues(alpha: 0.14)),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: fg),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
