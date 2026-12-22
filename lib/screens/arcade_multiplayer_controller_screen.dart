import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/arcade_catalog_service.dart';
import '../services/arcade_multiplayer_service.dart';
import '../services/device_control_service.dart';
import '../theme/app_colors.dart';
import '../widgets/arcade_guest_stream_view.dart';
import '../widgets/arcade_touch_gamepad.dart';

/// Mando Inalámbrico y Receptor P2P Multijugador (J2 / J3 / J4 / Espectador).
///
/// Basado en el flujo de los mejores emuladores online (Parsec / GGPO / RetroArch):
/// - **Horizontal Pantalla Completa (por defecto):** video P2P hardware + audio
///   Opus a pantalla completa con controles táctiles Pro translúcidos.
/// - **Portátil Vertical:** video arriba y consola portátil abajo sin tapar el juego.
/// - **Solo Mando TV:** gamepad ergonómico puro (<8 ms en Wi-Fi local).
/// - **Opciones Pro:** audio P2P, Input Delay (0–3f), D-Pad/Stick, escala/opacidad,
///   chat rápido y telemetría de ping + transporte en vivo.
class ArcadeMultiplayerControllerScreen extends StatefulWidget {
  final ArcadeMultiplayerClient client;
  final bool enableWebRtc;

  const ArcadeMultiplayerControllerScreen({
    super.key,
    required this.client,
    this.enableWebRtc = true,
  });

  @override
  State<ArcadeMultiplayerControllerScreen> createState() =>
      _ArcadeMultiplayerControllerScreenState();
}

class _ArcadeMultiplayerControllerScreenState
    extends State<ArcadeMultiplayerControllerScreen>
    with WidgetsBindingObserver {
  bool _landscape = true;
  bool _menuOpen = false;
  bool _audioMuted = false;
  bool _useAnalogStick = false;
  bool _hapticsEnabled = true;
  double _controlScale = 1.0;
  double _controlOpacity = 0.72;
  String? _toastText;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _useAnalogStick = widget.client.consoleId == 'n64';
    widget.client.addListener(_onClientChanged);
    widget.client.latestChatNotifier.addListener(_onIncomingChat);
    widget.client.onReconnected = () {
      if (mounted) _showToast('¡Reconectado a la partida!');
    };
    unawaited(DeviceControlService.setKeepScreenOn(true));
    unawaited(_applyOrientation(landscape: true));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(_applyOrientation(landscape: _landscape));
      widget.client.probeConnectionNow();
    }
  }

  void _onClientChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onIncomingChat() {
    final msg = widget.client.latestChatNotifier.value;
    if (msg != null && mounted) {
      _showToast('💬 ${msg.from}: ${msg.text}');
    }
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    if (!mounted) return;
    setState(() => _toastText = text);
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _toastText = null);
    });
  }

  Future<void> _applyOrientation({required bool landscape}) async {
    try {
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
  }

  Future<void> _restoreSystemUi() async {
    try {
      await DeviceControlService.setKeepScreenOn(false);
      await DeviceControlService.setScreenOrientation('auto');
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    } catch (_) {}
  }

  void _toggleOrientation() {
    HapticFeedback.selectionClick();
    final next = !_landscape;
    setState(() {
      _landscape = next;
      _menuOpen = false;
    });
    unawaited(_applyOrientation(landscape: next));
  }

  void _toggleMirror() {
    HapticFeedback.selectionClick();
    final next = !widget.client.mirrorEnabled;
    widget.client.setMirrorEnabled(next);
    setState(() => _menuOpen = false);
  }

  void _cycleInputDelay() {
    HapticFeedback.selectionClick();
    final next = (widget.client.inputDelayFrames + 1) % 4;
    widget.client.setInputDelayFrames(next);
    final label = switch (next) {
      0 => 'Instantánea',
      1 => 'Equilibrada',
      2 => 'Suave',
      _ => 'Muy suave',
    };
    _showToast('Respuesta del control: $label');
  }

  void _cycleScale() {
    HapticFeedback.selectionClick();
    setState(() {
      if (_controlScale < 0.95) {
        _controlScale = 1.0;
      } else if (_controlScale < 1.1) {
        _controlScale = 1.15;
      } else {
        _controlScale = 0.86;
      }
    });
  }

  void _cycleOpacity() {
    HapticFeedback.selectionClick();
    setState(() {
      if (_controlOpacity < 0.5) {
        _controlOpacity = 0.72;
      } else if (_controlOpacity < 0.82) {
        _controlOpacity = 0.90;
      } else {
        _controlOpacity = 0.42;
      }
    });
  }

  Color _pingColor(int ms) {
    if (ms <= 0) return const Color(0xFF94A3B8);
    if (ms <= 50) return const Color(0xFF10B981);
    if (ms <= 120) return const Color(0xFFF59E0B);
    return AppColors.liveRed;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _toastTimer?.cancel();
    widget.client.onReconnected = null;
    widget.client.latestChatNotifier.removeListener(_onIncomingChat);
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
    final isSpectator = c.isSpectator;

    if (!c.isConnected && !c.isReconnecting) {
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

    final isP2P = c.transport == ArcadeNetTransport.webrtcP2P;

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
            final portraitMirror = !_landscape && isMirror && !isSpectator;
            final deckHeight = box.maxHeight * 0.52;
            final safeTop = MediaQuery.paddingOf(context).top;

            return Stack(
              children: [
                // ── Video en vivo (mismo nodo del árbol al rotar Horizontal <-> Portátil) ──
                if (isMirror)
                  Positioned(
                    top: portraitMirror ? safeTop : 0,
                    left: 0,
                    right: 0,
                    bottom: portraitMirror ? deckHeight : 0,
                    child: ArcadeGuestStreamView(
                      client: c,
                      accent: accent,
                      audioMuted: _audioMuted,
                      enableWebRtc: widget.enableWebRtc,
                    ),
                  ),

                // ── Modo Portátil Vertical con espejo (mando abajo sin tapar el juego) ──
                if (portraitMirror)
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
                        consoleId: c.consoleId,
                        accent: accent,
                        landscape: false,
                        useAnalogStick: _useAnalogStick,
                        controlScale: _controlScale,
                        opacity: 0.94,
                        hapticsEnabled: _hapticsEnabled,
                        onInputBatch: c.sendInputBatch,
                      ),
                    ),
                  ),

                // ── Modo Horizontal Pantalla Completa (o Solo Mando TV) ──
                if (!portraitMirror && !isSpectator)
                  Positioned.fill(
                    child: SafeArea(
                      top: !isMirror,
                      bottom: false,
                      child: ArcadeTouchGamepad(
                        consoleId: c.consoleId,
                        accent: accent,
                        landscape: _landscape,
                        useAnalogStick: _useAnalogStick,
                        controlScale: _controlScale,
                        opacity: isMirror ? _controlOpacity : 0.94,
                        hapticsEnabled: _hapticsEnabled,
                        onInputBatch: c.sendInputBatch,
                      ),
                    ),
                  ),

                // ── HUD Superior Compacto: Rol + Transporte (P2P/Relay) + Ping + Menú ──
                Positioned(
                  top: 8,
                  left: 12,
                  right: 12,
                  child: SafeArea(
                    child: Row(
                      children: [
                        InkWell(
                          onTap: () => setState(() => _menuOpen = !_menuOpen),
                          borderRadius: BorderRadius.circular(20),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: (isP2P ? const Color(0xFF10B981) : accent)
                                    .withValues(alpha: 0.55),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _menuOpen
                                      ? Icons.close_rounded
                                      : (isP2P
                                          ? Icons.bolt_rounded
                                          : Icons.sports_esports_rounded),
                                  size: 15,
                                  color: isP2P
                                      ? const Color(0xFF10B981)
                                      : accent,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  _menuOpen
                                      ? 'Cerrar'
                                      : (c.isReconnecting
                                          ? '${c.roleLabel} · Reconectando…'
                                          : '${c.roleLabel} · ${c.transport.label}'),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                if (!_menuOpen && c.latencyMs > 0) ...[
                                  const SizedBox(width: 6),
                                  Text(
                                    '${c.latencyMs} ms',
                                    style: TextStyle(
                                      color: _pingColor(c.latencyMs),
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        const Spacer(),
                        // Accesos rápidos sin tapar juego: Audio + Rotar + Salir
                        if (isMirror)
                          _MiniActionPill(
                            icon: _audioMuted
                                ? Icons.volume_off_rounded
                                : Icons.volume_up_rounded,
                            label: _audioMuted ? 'Mute' : 'Audio',
                            active: !_audioMuted,
                            accent: accent,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _audioMuted = !_audioMuted);
                            },
                          ),
                        if (isMirror) const SizedBox(width: 6),
                        _MiniActionPill(
                          icon: Icons.screen_rotation_rounded,
                          label: _landscape ? 'Portátil' : 'Horizontal',
                          active: _landscape,
                          accent: accent,
                          onTap: _toggleOrientation,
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
                ),

                // ── Panel desplegable Pro (opciones completas estilo RetroArch/GGPO) ──
                if (_menuOpen)
                  Positioned(
                    top: 48,
                    left: 12,
                    right: 12,
                    child: SafeArea(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xF2101116),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${c.gameTitle} · ${console.shortName} · Anfitrión: ${c.hostName}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (!isSpectator)
                                  _MiniActionPill(
                                    icon: isMirror
                                        ? Icons.tv_rounded
                                        : Icons.screen_share_rounded,
                                    label: isMirror
                                        ? 'Solo mando TV'
                                        : 'Ver pantalla',
                                    active: isMirror,
                                    accent: accent,
                                    onTap: _toggleMirror,
                                  ),
                                _MiniActionPill(
                                  icon: Icons.screen_rotation_rounded,
                                  label: _landscape
                                      ? 'Modo portátil'
                                      : 'Horizontal',
                                  active: _landscape,
                                  accent: accent,
                                  onTap: _toggleOrientation,
                                ),
                                if (!isSpectator) ...[
                                  _MiniActionPill(
                                    icon: Icons.tune_rounded,
                                    label: c.inputDelayFrames == 0
                                        ? 'Respuesta: Rápida'
                                        : 'Respuesta: Suave',
                                    active: c.inputDelayFrames > 0,
                                    accent: accent,
                                    onTap: _cycleInputDelay,
                                  ),
                                  _MiniActionPill(
                                    icon: _useAnalogStick
                                        ? Icons.control_camera_rounded
                                        : Icons.gamepad_rounded,
                                    label:
                                        _useAnalogStick ? 'Usar D-Pad' : 'Usar Stick',
                                    active: _useAnalogStick,
                                    accent: accent,
                                    onTap: () {
                                      HapticFeedback.selectionClick();
                                      setState(
                                        () => _useAnalogStick = !_useAnalogStick,
                                      );
                                    },
                                  ),
                                  _MiniActionPill(
                                    icon: Icons.photo_size_select_large_rounded,
                                    label: 'Tamaño',
                                    active: false,
                                    accent: accent,
                                    onTap: _cycleScale,
                                  ),
                                  if (isMirror && _landscape)
                                    _MiniActionPill(
                                      icon: Icons.opacity_rounded,
                                      label:
                                          'Opacidad ${(_controlOpacity * 100).round()}%',
                                      active: false,
                                      accent: accent,
                                      onTap: _cycleOpacity,
                                    ),
                                  _MiniActionPill(
                                    icon: Icons.vibration_rounded,
                                    label: _hapticsEnabled
                                        ? 'Vibración: Sí'
                                        : 'Vibración: No',
                                    active: _hapticsEnabled,
                                    accent: accent,
                                    onTap: () => setState(
                                      () => _hapticsEnabled = !_hapticsEnabled,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 10),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  const Text(
                                    'Chat rápido:',
                                    style: TextStyle(
                                      color: Colors.white54,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  for (final quick in const [
                                    '¡Listo!',
                                    'GG! 🔥',
                                    '¡Revancha!',
                                    'Espera 1s',
                                  ])
                                    Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: _MiniActionPill(
                                        icon: Icons.chat_bubble_outline_rounded,
                                        label: quick,
                                        active: false,
                                        accent: accent,
                                        onTap: () {
                                          HapticFeedback.selectionClick();
                                          c.sendChat(quick);
                                          setState(() => _menuOpen = false);
                                        },
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // ── Toast flotante (chat / eventos de sala / delay) ──
                if (_toastText != null)
                  Positioned(
                    top: 52,
                    left: 24,
                    right: 24,
                    child: SafeArea(
                      child: IgnorePointer(
                        child: Align(
                          alignment: Alignment.topCenter,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(
                                color: accent.withValues(alpha: 0.5),
                              ),
                            ),
                            child: Text(
                              _toastText!,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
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
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(
          color: danger
              ? AppColors.liveRed.withValues(alpha: 0.16)
              : (active
                  ? accent.withValues(alpha: 0.28)
                  : Colors.black.withValues(alpha: 0.64)),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: danger
                ? AppColors.liveRed.withValues(alpha: 0.45)
                : (active
                    ? accent.withValues(alpha: 0.65)
                    : Colors.white.withValues(alpha: 0.16)),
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
