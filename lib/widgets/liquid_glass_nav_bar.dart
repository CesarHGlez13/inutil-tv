import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../services/tv_mode_service.dart';

abstract final class _NavLensShaderCache {
  static const String assetPath = 'shaders/liquid_glass_refraction.frag';
  static ui.FragmentProgram? _program;
  static Future<ui.FragmentProgram?>? _loading;
  static bool _failed = false;

  static ui.FragmentProgram? get program => _program;

  static Future<ui.FragmentProgram?> ensureLoaded() {
    if (_program != null) return Future.value(_program);
    if (_failed || !ui.ImageFilter.isShaderFilterSupported) {
      return Future.value(null);
    }
    return _loading ??= ui.FragmentProgram.fromAsset(assetPath).then(
      (p) {
        _program = p;
        return p;
      },
      onError: (_) {
        _failed = true;
        return null;
      },
    );
  }
}

/// Lente óptica Liquid Glass (portada 1:1 de Inutix Music) que refracta y
/// magnifica los iconos/etiquetas debajo de la gota flotante de navegación al
/// arrastrar o presionar la barra inferior en móvil.
class LiquidGlassRefractiveLens extends StatefulWidget {
  const LiquidGlassRefractiveLens({
    super.key,
    required this.baseSize,
    required this.scale,
    this.maxScale = 1.24,
    this.enabled = true,
  }) : assert(scale >= 1 && scale <= maxScale);

  static const backdropKey = ValueKey('liquid-glass-refractive-selection');
  final Size baseSize;
  final double scale;
  final double maxScale;
  final bool enabled;

  @override
  State<LiquidGlassRefractiveLens> createState() =>
      _LiquidGlassRefractiveLensState();
}

class _LiquidGlassRefractiveLensState extends State<LiquidGlassRefractiveLens> {
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    if (TvModeService.instance.isTv) return;
    final program = _NavLensShaderCache.program;
    if (program != null) {
      _prepare(program);
    } else {
      _NavLensShaderCache.ensureLoaded().then((program) {
        if (!mounted || program == null || TvModeService.instance.isTv) return;
        setState(() => _prepare(program));
      });
    }
  }

  void _prepare(ui.FragmentProgram program) {
    ui.FragmentShader? shader;
    try {
      shader = program.fragmentShader();
      shader
        ..setFloat(6, 0.23)
        ..setFloat(7, 0.025)
        ..setFloat(8, 0.86)
        ..setFloat(9, 0.035)
        ..setFloat(10, 0.5)
        ..setFloat(11, 0.5)
        ..setFloat(12, 0.5)
        ..setFloat(13, 0.5)
        ..setFloat(14, 1.02)
        ..setFloat(15, 1.12)
        ..setFloat(16, 0)
        ..setFloat(17, 1)
        ..setFloat(18, 0);
      ui.ImageFilter.shader(shader);
      _shader = shader;
    } on Object {
      shader?.dispose();
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    if (!widget.enabled ||
        TvModeService.of(context) ||
        shader == null ||
        widget.baseSize.isEmpty) {
      return const SizedBox.expand();
    }
    return _RefractiveLensHost(
      key: LiquidGlassRefractiveLens.backdropKey,
      shader: shader,
      baseSize: widget.baseSize,
      scale: widget.scale,
      maxScale: widget.maxScale,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
  }
}

class _RefractiveLensHost extends LeafRenderObjectWidget {
  const _RefractiveLensHost({
    super.key,
    required this.shader,
    required this.baseSize,
    required this.scale,
    required this.maxScale,
    required this.devicePixelRatio,
  });

  final ui.FragmentShader shader;
  final Size baseSize;
  final double scale;
  final double maxScale;
  final double devicePixelRatio;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRefractiveLens()..update(this);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderRefractiveLens renderObject,
  ) =>
      renderObject.update(this);
}

class _RenderRefractiveLens extends RenderBox {
  _RefractiveLensHost? _configuration;
  final _composition = LayerHandle<_RefractiveLensCompositionLayer>();
  final _clip = LayerHandle<_RefractiveLensClipLayer>();
  final _backdrop = LayerHandle<BackdropFilterLayer>();
  Rect? _lastBounds;

  void update(_RefractiveLensHost configuration) {
    final previous = _configuration;
    if (previous != null &&
        previous.shader == configuration.shader &&
        previous.baseSize == configuration.baseSize &&
        previous.scale == configuration.scale &&
        previous.maxScale == configuration.maxScale &&
        previous.devicePixelRatio == configuration.devicePixelRatio) {
      return;
    }
    _configuration = configuration;
    _lastBounds = null;
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void performLayout() => size = constraints.constrain(
        Size(
          _configuration!.baseSize.width * _configuration!.maxScale + 2,
          _configuration!.baseSize.height * _configuration!.maxScale + 2,
        ),
      );

  void _resolve() {
    if (!attached || !hasSize || size.isEmpty) return;
    final config = _configuration!;
    final base = config.baseSize;
    final local = Rect.fromLTWH(
      1 + base.width * (config.maxScale - config.scale) / 2,
      1 + base.height * (config.maxScale - config.scale) * 0.7,
      base.width * config.scale,
      base.height * config.scale,
    );
    final logical = MatrixUtils.transformRect(getTransformTo(null), local);
    final bounds = Rect.fromLTRB(
      logical.left * config.devicePixelRatio,
      logical.top * config.devicePixelRatio,
      logical.right * config.devicePixelRatio,
      logical.bottom * config.devicePixelRatio,
    );
    if (bounds == _lastBounds) return;
    _lastBounds = bounds;
    try {
      final activity = config.maxScale > 1
          ? ((config.scale - 1) / (config.maxScale - 1)).clamp(0.0, 1.0)
          : 0.0;
      config.shader
        ..setFloat(2, bounds.width)
        ..setFloat(3, bounds.height)
        ..setFloat(4, bounds.left)
        ..setFloat(5, bounds.top)
        ..setFloat(7, 0.025 + 0.155 * activity)
        ..setFloat(18, 0.025 + 0.275 * activity);
      _backdrop.layer!.filter = ui.ImageFilter.shader(config.shader);
    } on Object {
      _backdrop.layer!.filter = const ui.ColorFilter.mode(
        Color(0x00000000),
        BlendMode.src,
      );
    }
    _clip.layer!.invalidateResolvedChild();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _composition.layer ??= _RefractiveLensCompositionLayer(_resolve);
    _clip.layer ??= _RefractiveLensClipLayer();
    _clip.layer!.clipRect = offset & size;
    _backdrop.layer ??= BackdropFilterLayer(
      filter: const ui.ColorFilter.mode(Color(0x00000000), BlendMode.src),
    );
    context.pushLayer(_composition.layer!, (context, offset) {
      context.pushLayer(_clip.layer!, (context, offset) {
        context.pushLayer(_backdrop.layer!, (context, offset) {}, offset);
      }, offset);
    }, offset);
  }

  @override
  void dispose() {
    _composition.layer?.resolve = null;
    _composition.layer = null;
    _clip.layer = null;
    _backdrop.layer = null;
    super.dispose();
  }
}

class _RefractiveLensCompositionLayer extends ContainerLayer {
  _RefractiveLensCompositionLayer(this.resolve);
  VoidCallback? resolve;

  @override
  bool get alwaysNeedsAddToScene => true;

  @override
  void addToScene(ui.SceneBuilder builder) {
    resolve?.call();
    addChildrenToScene(builder);
  }
}

class _RefractiveLensClipLayer extends ClipRectLayer {
  void invalidateResolvedChild() => markNeedsAddToScene();
}

/// Capa interactiva de selección con gota óptica Liquid Glass para la barra
/// inferior flotante de Inutix TV (móvil).
///
/// Soporta toque normal (deslizamiento suave) y arrastre horizontal / presión
/// sostenida sobre las pestañas, inflando la gota lupa (`1.24×`) con refracción
/// GPU real sobre los iconos y textos mientras se desliza el dedo.
class LiquidGlassNavSelectionLayer extends StatefulWidget {
  const LiquidGlassNavSelectionLayer({
    super.key,
    required this.selectedOrdinal,
    required this.itemCount,
    required this.child,
    this.useGlassMaterial = true,
    this.onOrdinalSelected,
  });

  final int selectedOrdinal;
  final int itemCount;
  final Widget child;
  final bool useGlassMaterial;
  final ValueChanged<int>? onOrdinalSelected;

  @override
  State<LiquidGlassNavSelectionLayer> createState() =>
      _LiquidGlassNavSelectionLayerState();
}

class _LiquidGlassNavSelectionLayerState
    extends State<LiquidGlassNavSelectionLayer>
    with SingleTickerProviderStateMixin {
  static const double _activeScale = 1.24;
  late int _lastVisibleOrdinal;
  late final AnimationController _pressGrowth;
  final ValueNotifier<double?> _dragOrdinal = ValueNotifier<double?>(null);
  int? _pointer;
  int? _lastHapticSlot;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    _lastVisibleOrdinal = math.max(0, widget.selectedOrdinal);
    _pressGrowth = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
      reverseDuration: const Duration(milliseconds: 200),
    );
  }

  @override
  void didUpdateWidget(LiquidGlassNavSelectionLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedOrdinal >= 0) {
      _lastVisibleOrdinal = widget.selectedOrdinal;
    }
    if (widget.itemCount != oldWidget.itemCount ||
        widget.onOrdinalSelected == null) {
      _pointer = null;
      _lastHapticSlot = null;
      _dragging = false;
      _dragOrdinal.value = null;
      _pressGrowth.value = 0;
    }
  }

  @override
  void dispose() {
    _pressGrowth.dispose();
    _dragOrdinal.dispose();
    super.dispose();
  }

  void _beginInteraction(PointerDownEvent event) {
    if (_pointer != null ||
        widget.onOrdinalSelected == null ||
        event.buttons != kPrimaryButton) {
      return;
    }
    _pointer = event.pointer;
  }

  void _updateDrag(Offset position, double slotWidth) {
    if (slotWidth <= 0) return;
    if (!_dragging) {
      setState(() => _dragging = true);
      _pressGrowth.forward();
    }
    final ordinal = (position.dx / slotWidth - 0.5).clamp(
      0.0,
      widget.itemCount - 1.0,
    );
    _dragOrdinal.value = ordinal;
    final rounded = ordinal.round();
    if (_lastHapticSlot != rounded) {
      _lastHapticSlot = rounded;
      if (!TvModeService.instance.isTv) {
        HapticFeedback.selectionClick();
      }
    }
  }

  void _endInteraction({bool commit = false}) {
    _pointer = null;
    _lastHapticSlot = null;
    if (!_dragging) return;
    final ordinal = commit ? _dragOrdinal.value?.round() : null;
    setState(() {
      _dragging = false;
      _dragOrdinal.value = null;
    });
    _pressGrowth.reverse();
    if (ordinal != null &&
        ordinal >= 0 &&
        ordinal < widget.itemCount &&
        ordinal != widget.selectedOrdinal) {
      widget.onOrdinalSelected?.call(ordinal);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.itemCount <= 0) return widget.child;
    final reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final travelDuration =
        reducedMotion ? Duration.zero : const Duration(milliseconds: 220);
    final colors = Theme.of(context).colorScheme;
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final isTv = TvModeService.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final slotWidth = constraints.maxWidth / widget.itemCount;
        final ordinal = _lastVisibleOrdinal.clamp(0, widget.itemCount - 1);
        final compatibleBlendMode = switch (Theme.of(context).platform) {
          TargetPlatform.android || TargetPlatform.windows => true,
          _ => false,
        };

        final paintedLens = widget.useGlassMaterial && !isTv
            ? CustomPaint(
                key: const ValueKey('bottom-navigation-selection-lens'),
                painter: _LiquidNavigationSelectionPainter(
                  brightness: colors.brightness,
                  accent: colors.primary,
                  highContrast: highContrast,
                  useCompatibleBlendMode: compatibleBlendMode,
                ),
                child: const SizedBox.expand(),
              )
            : DecoratedBox(
                key: const ValueKey('bottom-navigation-selection-lens'),
                decoration: BoxDecoration(
                  color: colors.brightness == Brightness.dark
                      ? Colors.white.withValues(alpha: 0.12)
                      : Colors.black.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const SizedBox.expand(),
              );

        final lens = IgnorePointer(
          child: compatibleBlendMode
              ? RepaintBoundary(child: paintedLens)
              : paintedLens,
        );

        Widget refractedLens(Size base, double scale, Widget highlight) => Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: -base.width * (_activeScale - 1) / 2 - 1,
                  top: -base.height * (_activeScale - 1) * 0.7 - 1,
                  width: base.width * _activeScale + 2,
                  height: base.height * _activeScale + 2,
                  child: IgnorePointer(
                    child: LiquidGlassRefractiveLens(
                      baseSize: base,
                      scale: scale,
                      maxScale: _activeScale,
                      enabled: !isTv &&
                          widget.useGlassMaterial &&
                          !reducedMotion &&
                          (_dragging || _pressGrowth.value > 0),
                    ),
                  ),
                ),
                Transform.scale(
                  key: const ValueKey('bottom-navigation-selection-lens-scale'),
                  scale: scale,
                  alignment: const Alignment(0, 0.35),
                  child: highlight,
                ),
              ],
            );

        final selection = Stack(
          key: const ValueKey('bottom-navigation-selection-stack'),
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            ClipRRect(
              key: const ValueKey('bottom-navigation-refracted-controls'),
              borderRadius: BorderRadius.circular(30),
              child: widget.child,
            ),
            ValueListenableBuilder<double?>(
              valueListenable: _dragOrdinal,
              child: AnimatedBuilder(
                animation: _pressGrowth,
                child: lens,
                builder: (context, child) => refractedLens(
                  Size(
                    math.max(0, slotWidth - 4),
                    math.max(0, constraints.maxHeight - 4),
                  ),
                  1 +
                      Curves.easeOutCubic.transform(_pressGrowth.value) *
                          (_activeScale - 1),
                  child!,
                ),
              ),
              builder: (context, dragOrdinal, child) =>
                  TweenAnimationBuilder<double>(
                key: const ValueKey('bottom-navigation-selection-lens-position'),
                tween: Tween<double>(
                  end: slotWidth * (dragOrdinal ?? ordinal) + 2,
                ),
                duration: dragOrdinal != null ? Duration.zero : travelDuration,
                curve: Curves.easeOutQuart,
                child: child,
                builder: (context, left, child) => Positioned(
                  left: 0,
                  top: 2,
                  bottom: 2,
                  width: math.max(0, slotWidth - 4),
                  child: Transform.translate(
                    offset: Offset(left, 0),
                    child: child,
                  ),
                ),
              ),
            ),
          ],
        );

        if (widget.onOrdinalSelected == null || slotWidth <= 0 || isTv) {
          return selection;
        }

        return Listener(
          onPointerDown: _beginInteraction,
          onPointerUp: (event) {
            if (_pointer != null && event.pointer != _pointer) return;
            _endInteraction(
              commit: event.localPosition.dy >= -18 &&
                  event.localPosition.dy <= constraints.maxHeight + 18,
            );
          },
          onPointerCancel: (event) {
            if (_pointer == null || event.pointer == _pointer) {
              _endInteraction();
            }
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: (d) =>
                _updateDrag(d.localPosition, slotWidth),
            onHorizontalDragUpdate: (d) =>
                _updateDrag(d.localPosition, slotWidth),
            onHorizontalDragEnd: (_) => _endInteraction(commit: true),
            onHorizontalDragCancel: _endInteraction,
            onLongPressStart: (d) => _updateDrag(d.localPosition, slotWidth),
            onLongPressMoveUpdate: (d) =>
                _updateDrag(d.localPosition, slotWidth),
            onLongPressEnd: (_) => _endInteraction(commit: true),
            child: selection,
          ),
        );
      },
    );
  }
}

class _LiquidNavigationSelectionPainter extends CustomPainter {
  const _LiquidNavigationSelectionPainter({
    required this.brightness,
    required this.accent,
    required this.highContrast,
    required this.useCompatibleBlendMode,
  });

  final Brightness brightness;
  final Color accent;
  final bool highContrast;
  final bool useCompatibleBlendMode;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final dark = brightness == Brightness.dark;
    final contrast = highContrast ? 1.25 : 1.0;
    final opticalBlendMode =
        useCompatibleBlendMode ? BlendMode.srcOver : BlendMode.softLight;
    final bounds = (Offset.zero & size).deflate(0.75);
    final radius = BorderRadius.circular(bounds.height / 2);
    final shape = radius.toRSuperellipse(bounds);
    final shadowBounds = bounds.shift(const Offset(0, 1.5));

    canvas.drawRSuperellipse(
      radius.toRSuperellipse(shadowBounds),
      Paint()
        ..color = Colors.black.withValues(
          alpha: ((dark ? 0.22 : 0.12) * contrast).clamp(0.0, 0.28),
        )
        ..maskFilter = const MaskFilter.blur(BlurStyle.outer, 4.5),
    );
    canvas.drawRSuperellipse(
      shape,
      Paint()
        ..blendMode = opticalBlendMode
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: dark ? 0.18 : 0.24),
            Colors.transparent,
            Colors.black.withValues(alpha: dark ? 0.12 : 0.065),
            Colors.white.withValues(alpha: dark ? 0.09 : 0.12),
          ],
          stops: const [0, 0.3, 0.72, 1],
        ).createShader(bounds),
    );
    canvas.drawRSuperellipse(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = highContrast ? 1.35 : 1.0
        ..blendMode = opticalBlendMode
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: dark ? 0.66 : 0.74),
            accent.withValues(alpha: dark ? 0.16 : 0.10),
            Colors.white.withValues(alpha: dark ? 0.42 : 0.52),
          ],
          stops: const [0, 0.5, 1],
        ).createShader(bounds),
    );
    final innerBounds = bounds.deflate(1.5);
    if (!innerBounds.isEmpty) {
      canvas.drawRSuperellipse(
        BorderRadius.circular(innerBounds.height / 2)
            .toRSuperellipse(innerBounds),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.65
          ..blendMode = opticalBlendMode
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black.withValues(alpha: dark ? 0.18 : 0.12),
              Colors.transparent,
              Colors.black.withValues(alpha: dark ? 0.13 : 0.08),
            ],
            stops: const [0, 0.56, 1],
          ).createShader(innerBounds),
      );
    }
  }

  @override
  bool shouldRepaint(_LiquidNavigationSelectionPainter oldDelegate) =>
      oldDelegate.brightness != brightness ||
      oldDelegate.accent != accent ||
      oldDelegate.highContrast != highContrast ||
      oldDelegate.useCompatibleBlendMode != useCompatibleBlendMode;
}
