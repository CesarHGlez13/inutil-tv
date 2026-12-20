import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/tv_mode_service.dart';
import 'liquid_glass_surface.dart';

export 'liquid_glass_surface.dart'
    show LiquidGlassRefractiveLens, LiquidGlassSurface;

/// Capa interactiva de selección con gota óptica Liquid Glass para la barra
/// inferior flotante de Inutix TV (móvil), portada 1:1 de Inutix Music.
///
/// Soporta toque normal (deslizamiento suave) y arrastre horizontal / presión
/// sostenida sobre las pestañas, inflando la gota lupa (`1.22×`) con refracción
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
  static const double _activeScale = 1.22;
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
      reverseDuration: const Duration(milliseconds: 180),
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
                      ? Colors.white.withValues(alpha: 0.11)
                      : Colors.black.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const SizedBox.expand(),
              );

        final lens = AnimatedOpacity(
          key: const ValueKey('bottom-navigation-selection-lens-opacity'),
          opacity: widget.selectedOrdinal >= 0 || _dragging ? 1 : 0,
          duration: travelDuration,
          curve: Curves.easeOutCubic,
          child: IgnorePointer(
            child: compatibleBlendMode
                ? RepaintBoundary(child: paintedLens)
                : paintedLens,
          ),
        );

        Widget refractedLens(Size base, double scale, Widget highlight) =>
            Stack(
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
                  alignment: const Alignment(0, 0.4),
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
              borderRadius: BorderRadius.circular(34),
              child: widget.child,
            ),
            if (widget.itemCount == 1)
              Positioned(
                key:
                    const ValueKey('bottom-navigation-selection-lens-position'),
                left: 3,
                top: 2,
                right: 3,
                bottom: 2,
                child: refractedLens(
                  Size(
                    math.max(0, constraints.maxWidth - 6),
                    math.max(0, constraints.maxHeight - 4),
                  ),
                  1,
                  lens,
                ),
              )
            else
              ValueListenableBuilder<double?>(
                valueListenable: _dragOrdinal,
                child: AnimatedBuilder(
                  animation: _pressGrowth,
                  child: lens,
                  builder: (context, child) => refractedLens(
                    Size(
                      math.max(0, slotWidth - 6),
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
                  key: const ValueKey(
                    'bottom-navigation-selection-lens-position',
                  ),
                  tween: Tween<double>(
                    end: slotWidth * (dragOrdinal ?? ordinal) + 3,
                  ),
                  duration:
                      dragOrdinal != null ? Duration.zero : travelDuration,
                  curve: Curves.easeOutQuart,
                  child: child,
                  builder: (context, left, child) => Positioned(
                    left: 0,
                    top: 2,
                    bottom: 2,
                    width: math.max(0, slotWidth - 6),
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
    final contrast = (highContrast ? 1.25 : 1.0) *
        LiquidGlassSurface.chromeOpacity *
        LiquidGlassSurface.chromeIntensity;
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
          alpha: ((dark ? 0.19 : 0.11) * contrast).clamp(0.0, 0.26),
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
            Colors.white.withValues(alpha: dark ? 0.15 : 0.2),
            Colors.transparent,
            Colors.black.withValues(alpha: dark ? 0.11 : 0.065),
            Colors.white.withValues(alpha: dark ? 0.075 : 0.1),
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
            accent.withValues(alpha: dark ? 0.14 : 0.1),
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
