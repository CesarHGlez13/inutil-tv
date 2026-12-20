import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/tv_mode_service.dart';
import '../theme/inutil_icons.dart';
import 'tv_focusable.dart';

/// Recorrido guiado interactivo de bienvenida de Inutix TV v3.3.70
/// (adaptado a Móvil y Solo TV, repetible desde Ajustes → Acerca de).
class InutilOnboardingTour extends StatefulWidget {
  const InutilOnboardingTour({this.inactivityDays = 15, super.key});

  final int inactivityDays;

  static const String prefsKey = 'inutiltv_onboarding_completed_v1';

  static Future<bool> shouldShow() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(prefsKey) != true;
  }

  static Future<void> markCompleted() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(prefsKey, true);
  }

  static Future<void> show(
    BuildContext context, {
    int inactivityDays = 15,
  }) async {
    await Navigator.of(context, rootNavigator: true).push<void>(
      PageRouteBuilder<void>(
        opaque: true,
        transitionDuration: const Duration(milliseconds: 520),
        reverseTransitionDuration: const Duration(milliseconds: 360),
        pageBuilder: (_, __, ___) =>
            InutilOnboardingTour(inactivityDays: inactivityDays),
        transitionsBuilder: (_, animation, __, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: 1.03, end: 1).animate(curved),
              child: child,
            ),
          );
        },
      ),
    );
    await markCompleted();
  }

  @override
  State<InutilOnboardingTour> createState() => _InutilOnboardingTourState();
}

class _TourStep {
  const _TourStep({
    required this.accent,
    required this.eyebrow,
    required this.title,
    required this.body,
    required this.demo,
  });

  final Color accent;
  final String eyebrow;
  final String title;
  final String body;
  final WidgetBuilder demo;
}

class _InutilOnboardingTourState extends State<InutilOnboardingTour> {
  final PageController _pages = PageController();
  int _index = 0;

  bool get _isTv => TvModeService.instance.isTv;

  late final List<_TourStep> _steps = _buildSteps();

  List<_TourStep> _buildSteps() {
    final isTv = _isTv;
    return <_TourStep>[
      _TourStep(
        accent: const Color(0xFFF5F7F5),
        eyebrow: 'BIENVENIDO',
        title: 'Hola, esto es\nInutix TV',
        body: isTv
            ? 'TV en vivo verificada, cine, series y anime diseñados para tu '
                'Smart TV con respaldo automático en tu cuenta de la Familia Inutix.'
            : 'TV en vivo verificada, cine, series y anime en un solo lugar '
                'con la misma estética minimalista de Inutix Music. Prueba las demos.',
        demo: (_) => const _WelcomeTvDemo(),
      ),
      if (!isTv)
        _TourStep(
          accent: const Color(0xFF22D3EE),
          eyebrow: 'REDES RESTRINGIDAS · MODO VPN',
          title: 'Ve sin bloqueos en\ntrabajo, escuela u hotel',
          body:
              '¿El Wi-Fi restringido bloquea el catálogo o el video? Activa el '
              'Modo VPN Inutix en Ajustes: cifra solo el tráfico de esta app '
              '(HTTP/3 y respaldo en la nube) sin afectar WhatsApp ni instalar nada externo.',
          demo: (_) => const _VpnTunnelDemo(accent: Color(0xFF22D3EE)),
        ),
      _TourStep(
        accent: const Color(0xFFF472B6),
        eyebrow: 'SALAS DE CINE · WATCH PARTY',
        title: 'Ve películas en vivo\ncon tus amigos',
        body:
            'Crea una Sala de Cine con código TVxxxx desde cualquier película '
            'o serie y sincroniza Play, Pausa y capítulos entre celular y TV '
            'con reacciones flotantes en pantalla.',
        demo: (_) => const _WatchPartyDemo(accent: Color(0xFFF472B6)),
      ),
      _TourStep(
        accent: const Color(0xFF38BDF8),
        eyebrow: 'CONTROL INALÁMBRICO',
        title: 'Tu celular controla\ny escribe en tu TV',
        body: isTv
            ? 'Vincula tu celular escaneando el QR y úsalo como D-pad, '
                'trackpad, volumen y teclado universal para escribir en Salas '
                'de Cine, Buscador o Ajustes.'
            : 'Vincula tu Smart TV o TV Box por código QR y contrólala por '
                'Wi-Fi al instante: D-pad, trackpad, volumen y teclado universal '
                'para escribir en cualquier campo de la TV.',
        demo: (_) => const _TvRemoteDemo(accent: Color(0xFF38BDF8)),
      ),
      _TourStep(
        accent: const Color(0xFFC084FC),
        eyebrow: 'REPRODUCTOR INTELIGENTE',
        title: 'Omitir intro inteligente\ny Modo Noche',
        body: isTv
            ? 'Omitir intro detecta capítulos reales, openings de Anime y '
                'aprende por serie. Además: Nivelación de diálogos (Modo Noche), '
                'precarga del siguiente episodio y Temporizador de sueño.'
            : 'Omitir intro detecta capítulos reales, openings de Anime y '
                'aprende por serie. Además: Nivelación de diálogos (Modo Noche), '
                'precarga instantánea, gestos ±10s y Temporizador de sueño.',
        demo: (_) => const _PlayerGesturesDemo(accent: Color(0xFFC084FC)),
      ),
      _TourStep(
        accent: const Color(0xFF34D399),
        eyebrow: 'TV EN VIVO VERIFICADA',
        title: '+1,000 canales en vivo\nsiempre al día',
        body: 'Deportes (Liga MX, Champions, ESPN, F1), cine, noticias y '
            'entretenimiento con verificación diaria de video real y búsqueda '
            'por categoría sin límites.',
        demo: (_) => const _LiveTvDemo(accent: Color(0xFF34D399)),
      ),
      _TourStep(
        accent: const Color(0xFFFBBF24),
        eyebrow: isTv ? 'HAZLA TUYA EN TV' : 'DESCARGAS, STORIES Y ESTILO',
        title: isTv
            ? '18 colores, Carbón\ny Negro OLED'
            : 'Descargas, Stories 9:16\ny 18 colores',
        body: isTv
            ? 'Personaliza el color de acento, elige tema Carbón o Negro Puro '
                'OLED, busca cualquier ajuste al instante y consulta tu Resumen del Año.'
            : 'Descarga películas sin conexión, comparte tarjetas Story 9:16 '
                'en Instagram o WhatsApp, busca cualquier opción en Ajustes y '
                'personaliza 18 colores + Liquid Glass.',
        demo: (_) => const _AccentPickerDemo(),
      ),
      _TourStep(
        accent: const Color(0xFF8B9CFF),
        eyebrow: 'TU CUENTA INUTIX',
        title: 'Tu acceso gratuito\nse cuida solo',
        body:
            'Tu Lista e historial se respaldan en la nube de la Familia Inutix. '
            'Los cupos gratuitos son limitados: si no abres la app durante '
            '${widget.inactivityDays} días, tu acceso se pausa automáticamente.',
        demo: (_) => _InactivityInfoDemo(
          accent: const Color(0xFF8B9CFF),
          days: widget.inactivityDays,
        ),
      ),
    ];
  }

  bool get _isLast => _index == _steps.length - 1;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _goTo(int index) {
    HapticFeedback.selectionClick();
    _pages.animateToPage(
      index,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
    );
  }

  void _next() {
    if (_isLast) {
      _finish();
    } else {
      _goTo(_index + 1);
    }
  }

  void _finish() {
    HapticFeedback.mediumImpact();
    unawaited(InutilOnboardingTour.markCompleted());
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final step = _steps[_index];
    final compact = MediaQuery.of(context).size.height < 700;
    final isTv = _isTv;

    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _index > 0) _goTo(_index - 1);
      },
      child: Scaffold(
        key: const ValueKey('onboarding-tour'),
        backgroundColor: const Color(0xFF070709),
        body: AnimatedContainer(
          duration: const Duration(milliseconds: 550),
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(0, -0.75),
              radius: 1.25,
              colors: [
                Color.alphaBlend(
                  step.accent.withValues(alpha: 0.12),
                  const Color(0xFF070709),
                ),
                const Color(0xFF070709),
              ],
            ),
          ),
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 10, 10, 0),
                  child: Row(
                    children: [
                      Text(
                        '${_index + 1} de ${_steps.length}',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.55),
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      ExcludeFocus(
                        excluding: _isLast,
                        child: IgnorePointer(
                          ignoring: _isLast,
                          child: AnimatedOpacity(
                            duration: const Duration(milliseconds: 220),
                            opacity: _isLast ? 0 : 1,
                            child: TvFocusable(
                              descendantsAreFocusable: false,
                              descendantsAreTraversable: false,
                              borderRadius: BorderRadius.circular(12),
                              focusColor: step.accent,
                              onTap: _isLast ? null : _finish,
                              child: TextButton(
                                key: const ValueKey('onboarding-skip'),
                                onPressed: _isLast ? null : _finish,
                                child: Text(
                                  'Saltar',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.78),
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: PageView.builder(
                    controller: _pages,
                    itemCount: _steps.length,
                    onPageChanged: (i) => setState(() => _index = i),
                    itemBuilder: (context, i) => _TourPage(
                      key: ValueKey('onboarding-page-$i'),
                      step: _steps[i],
                      compact: compact,
                    ),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < _steps.length; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutCubic,
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        width: i == _index ? 22 : 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: i == _index
                              ? step.accent
                              : Colors.white.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
                  child: Row(
                    children: [
                      if (_index > 0)
                        Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: TvFocusable(
                            descendantsAreFocusable: false,
                            descendantsAreTraversable: false,
                            borderRadius: BorderRadius.circular(16),
                            focusColor: step.accent,
                            onTap: () => _goTo(_index - 1),
                            child: IconButton.outlined(
                              key: const ValueKey('onboarding-back'),
                              onPressed: () => _goTo(_index - 1),
                              icon: const Icon(
                                Icons.arrow_back_rounded,
                                color: Colors.white,
                              ),
                              style: IconButton.styleFrom(
                                side: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.2),
                                ),
                                minimumSize: const Size(54, 54),
                              ),
                            ),
                          ),
                        ),
                      Expanded(
                        child: TvFocusable(
                          autofocus: isTv,
                          descendantsAreFocusable: false,
                          descendantsAreTraversable: false,
                          borderRadius: BorderRadius.circular(16),
                          focusColor: Colors.white,
                          onTap: _next,
                          child: SizedBox(
                            height: 54,
                            child: FilledButton(
                              key: ValueKey(
                                _isLast
                                    ? 'onboarding-finish'
                                    : 'onboarding-next',
                              ),
                              onPressed: _next,
                              style: FilledButton.styleFrom(
                                backgroundColor: step.accent,
                                foregroundColor: const Color(0xFF070709),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                textStyle: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              child: Text(
                                _isLast ? '¡Empezar a ver!' : 'Siguiente',
                              ),
                            ),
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
      ),
    );
  }
}

class _TourPage extends StatelessWidget {
  const _TourPage({required this.step, required this.compact, super.key});

  final _TourStep step;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final demoMinHeight = math.min(
          constraints.maxHeight * (compact ? 0.34 : 0.4),
          240.0,
        );
        return SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 26),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(minHeight: demoMinHeight),
                  child: Center(child: step.demo(context)),
                ),
                SizedBox(height: compact ? 18 : 26),
                Text(
                  step.eyebrow,
                  style: TextStyle(
                    color: step.accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.4,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  step.title,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: compact ? 26 : 30,
                    height: 1.12,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.8,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  step.body,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.72),
                    fontSize: 15,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DemoCard extends StatelessWidget {
  const _DemoCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxWidth: 370),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: child,
    );
  }
}

class _WelcomeTvDemo extends StatefulWidget {
  const _WelcomeTvDemo();

  @override
  State<_WelcomeTvDemo> createState() => _WelcomeTvDemoState();
}

class _WelcomeTvDemoState extends State<_WelcomeTvDemo>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 9),
  )..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _spin,
      builder: (_, __) {
        final pulse = (math.sin(_spin.value * math.pi * 4) + 1) / 2;
        return SizedBox(
          width: 196,
          height: 196,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Transform.rotate(
                angle: _spin.value * math.pi * 2,
                child: Container(
                  width: 186,
                  height: 186,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: SweepGradient(
                      colors: [
                        Colors.white.withValues(alpha: 0),
                        Colors.white.withValues(alpha: 0.55),
                        const Color(0xFF38BDF8).withValues(alpha: 0.45),
                        Colors.white.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
              Container(
                width: 166,
                height: 166,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Color(0xFF070709),
                ),
              ),
              Container(
                width: 112 + 8 * pulse,
                height: 112 + 8 * pulse,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                  boxShadow: [
                    BoxShadow(
                      color:
                          Colors.white.withValues(alpha: 0.22 + 0.14 * pulse),
                      blurRadius: 34,
                      spreadRadius: 2,
                    ),
                  ],
                ),
                child: const Center(
                  child: InutilIcon(
                    InutilGlyph.liveTv,
                    size: 50,
                    color: Color(0xFF070709),
                    filled: true,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Demo interactiva del Modo VPN Inutix para redes restringidas (oficina/escuela/hotel).
class _VpnTunnelDemo extends StatefulWidget {
  const _VpnTunnelDemo({required this.accent});
  final Color accent;

  @override
  State<_VpnTunnelDemo> createState() => _VpnTunnelDemoState();
}

class _VpnTunnelDemoState extends State<_VpnTunnelDemo> {
  bool _vpnOn = false;

  @override
  Widget build(BuildContext context) {
    final accent = widget.accent;
    final activeColor =
        _vpnOn ? const Color(0xFF18C75A) : const Color(0xFFF59E0B);
    return _DemoCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 240),
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: activeColor.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(14),
                  border:
                      Border.all(color: activeColor.withValues(alpha: 0.55)),
                ),
                child: Icon(
                  _vpnOn ? Icons.vpn_lock_rounded : Icons.wifi_lock_rounded,
                  color: activeColor,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _vpnOn
                          ? 'Modo VPN Inutix conectado'
                          : 'Wi-Fi restringido detectado',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _vpnOn
                          ? 'Túnel HTTP/3 cifrado · solo esta app'
                          : 'Trabajo / escuela bloquea el streaming',
                      style: TextStyle(
                        color:
                            _vpnOn ? const Color(0xFF86EFAC) : Colors.white60,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () {
                HapticFeedback.lightImpact();
                setState(() => _vpnOn = !_vpnOn);
              },
              style: FilledButton.styleFrom(
                backgroundColor: _vpnOn ? const Color(0xFF18C75A) : accent,
                foregroundColor: const Color(0xFF070709),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: Icon(
                _vpnOn ? Icons.verified_user_rounded : Icons.shield_outlined,
                size: 18,
              ),
              label: Text(
                _vpnOn
                    ? 'Protegido · Desbloquear catálogo ✓'
                    : 'Probar Modo VPN Inutix',
                style: const TextStyle(
                    fontWeight: FontWeight.w800, fontSize: 12.5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Demo interactiva de Salas de Cine (Watch Party) con código TVxxxx y reacciones.
class _WatchPartyDemo extends StatefulWidget {
  const _WatchPartyDemo({required this.accent});
  final Color accent;

  @override
  State<_WatchPartyDemo> createState() => _WatchPartyDemoState();
}

class _WatchPartyDemoState extends State<_WatchPartyDemo> {
  String _lastEmoji = '🍿';
  int _burst = 0;

  @override
  Widget build(BuildContext context) {
    final accent = widget.accent;
    return _DemoCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: accent.withValues(alpha: 0.5)),
                ),
                child: Text(
                  'TV8K4M',
                  style: TextStyle(
                    color: accent,
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.6,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  '3 conectados · Sincronizado',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                child: Text(
                  _lastEmoji,
                  key: ValueKey('$_lastEmoji-$_burst'),
                  style: const TextStyle(fontSize: 22),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final emoji in const ['🍿', '😂', '🔥', '😱', '❤️'])
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _lastEmoji = emoji;
                          _burst++;
                        });
                      },
                      child: Container(
                        height: 38,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: _lastEmoji == emoji
                              ? accent.withValues(alpha: 0.22)
                              : Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _lastEmoji == emoji
                                ? accent.withValues(alpha: 0.65)
                                : Colors.white12,
                          ),
                        ),
                        child:
                            Text(emoji, style: const TextStyle(fontSize: 18)),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Demo interactiva del Control Inalámbrico y Teclado universal para TV.
class _TvRemoteDemo extends StatefulWidget {
  const _TvRemoteDemo({required this.accent});
  final Color accent;

  @override
  State<_TvRemoteDemo> createState() => _TvRemoteDemoState();
}

class _TvRemoteDemoState extends State<_TvRemoteDemo> {
  String _status = 'LAN directo <5 ms · toca un botón';

  @override
  Widget build(BuildContext context) {
    final accent = widget.accent;
    return _DemoCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.settings_remote_rounded, color: accent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _remoteBtn(Icons.arrow_back_rounded, 'Atrás', accent, () {
                setState(() => _status = 'Atrás enviado a la TV ✓');
              }),
              _remoteBtn(Icons.check_circle_outline_rounded, 'OK', accent, () {
                setState(() => _status = 'Seleccionar (OK) en TV ✓');
              }),
              _remoteBtn(Icons.keyboard_rounded, 'Teclado', accent, () {
                setState(() => _status = 'Escribiendo en campo activo ✓');
              }),
            ],
          ),
        ],
      ),
    );
  }

  Widget _remoteBtn(
    IconData icon,
    String label,
    Color accent,
    VoidCallback onTap,
  ) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: accent.withValues(alpha: 0.4)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: accent, size: 20),
            const SizedBox(height: 4),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveTvDemo extends StatelessWidget {
  const _LiveTvDemo({required this.accent});
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return _DemoCard(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFE53935).withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  '● EN VIVO',
                  style: TextStyle(
                    color: Color(0xFFFF6B6B),
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '+1,000 canales · video verificado',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final tag in const [
                'Liga MX',
                'Champions',
                'ESPN · Fox',
                'Cine · Series',
                'F1 · Motor',
              ])
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: accent.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    tag,
                    style: TextStyle(
                      color: accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlayerGesturesDemo extends StatefulWidget {
  const _PlayerGesturesDemo({required this.accent});
  final Color accent;

  @override
  State<_PlayerGesturesDemo> createState() => _PlayerGesturesDemoState();
}

class _PlayerGesturesDemoState extends State<_PlayerGesturesDemo> {
  bool _sleepOn = false;
  bool _nightAudio = true;
  bool _introSkipped = false;

  @override
  Widget build(BuildContext context) {
    final accent = widget.accent;
    return _DemoCard(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          _togglePill(
            icon: Icons.fast_forward_rounded,
            label: _introSkipped ? 'Saltada ✓' : 'Omitir intro',
            active: _introSkipped,
            accent: accent,
            onTap: () => setState(() => _introSkipped = !_introSkipped),
          ),
          _togglePill(
            icon: Icons.graphic_eq_rounded,
            label: _nightAudio ? 'Modo Noche' : 'Audio normal',
            active: _nightAudio,
            accent: accent,
            onTap: () => setState(() => _nightAudio = !_nightAudio),
          ),
          _togglePill(
            icon: Icons.bedtime_rounded,
            label: _sleepOn ? '30m activo' : 'Sueño',
            active: _sleepOn,
            accent: accent,
            onTap: () => setState(() => _sleepOn = !_sleepOn),
          ),
        ],
      ),
    );
  }

  Widget _togglePill({
    required IconData icon,
    required String label,
    required bool active,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
        decoration: BoxDecoration(
          color: active
              ? accent.withValues(alpha: 0.24)
              : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active ? accent : Colors.white24,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: active ? accent : Colors.white, size: 20),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                color: active ? accent : Colors.white70,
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

class _AccentPickerDemo extends StatefulWidget {
  const _AccentPickerDemo();

  @override
  State<_AccentPickerDemo> createState() => _AccentPickerDemoState();
}

class _AccentPickerDemoState extends State<_AccentPickerDemo> {
  static const _swatches = [
    Color(0xFFF5F7F5),
    Color(0xFF1DB954),
    Color(0xFF38BDF8),
    Color(0xFFA78BFA),
    Color(0xFFF472B6),
    Color(0xFFFBBF24),
  ];
  int _sel = 0;

  @override
  Widget build(BuildContext context) {
    return _DemoCard(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (var i = 0; i < _swatches.length; i++)
            GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                setState(() => _sel = i);
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: _sel == i ? 36 : 30,
                height: _sel == i ? 36 : 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _swatches[i],
                  border: Border.all(
                    color: _sel == i ? Colors.white : Colors.white24,
                    width: _sel == i ? 2.6 : 1,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _InactivityInfoDemo extends StatelessWidget {
  const _InactivityInfoDemo({required this.accent, required this.days});
  final Color accent;
  final int days;

  @override
  Widget build(BuildContext context) {
    return _DemoCard(
      child: Row(
        children: [
          Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: accent.withValues(alpha: 0.16),
              border: Border.all(color: accent.withValues(alpha: 0.45)),
            ),
            child: Center(
              child: InutilIcon(InutilGlyph.shield, size: 24, color: accent),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              'Usa Inutix TV al menos una vez cada $days días para mantener '
              'tu cupo gratuito activo de forma automática.',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                height: 1.4,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
