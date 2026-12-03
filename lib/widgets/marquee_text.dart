import 'dart:async';
import 'package:flutter/material.dart';

import '../services/tv_mode_service.dart';
import 'frame_rate_ticker_provider.dart';

/// Título de una sola línea alineado con Inutix Music que se desplaza
/// suavemente solo cuando no cabe en el ancho disponible.
///
/// Cuando el texto sí cabe (o las animaciones del sistema están desactivadas),
/// se renderiza como un [Text] plano sin reservar ningún [AnimationController].
class MarqueeText extends StatefulWidget {
  const MarqueeText(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.pause = const Duration(milliseconds: 1400),
    this.pixelsPerSecond = 26,
    this.minTravel = const Duration(milliseconds: 4200),
  });

  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final Duration pause;
  final double pixelsPerSecond;
  final Duration minTravel;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText> {
  FrameRateTickerProvider? _tickerProvider;
  AnimationController? _controller;
  Timer? _pauseTimer;
  double _overflow = 0;

  @override
  void dispose() {
    _pauseTimer?.cancel();
    _controller?.dispose();
    _tickerProvider?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _pauseTimer?.cancel();
      _controller?.stop();
      _controller?.value = 0;
      _overflow = 0;
    }
  }

  void _ensureRunning(double overflow, bool disabled) {
    if (disabled || overflow <= 1.0) {
      _pauseTimer?.cancel();
      _controller?.stop();
      _overflow = 0;
      return;
    }
    if ((_overflow - overflow).abs() < 1.0 &&
        (_controller?.isAnimating == true || _pauseTimer?.isActive == true)) {
      return;
    }
    _overflow = overflow;
    final ms = (overflow / widget.pixelsPerSecond * 1000).ceil();
    final travel = Duration(
      milliseconds: ms < widget.minTravel.inMilliseconds
          ? widget.minTravel.inMilliseconds
          : ms,
    );
    final provider = _tickerProvider ??= FrameRateTickerProvider(
      maxFramesPerSecond: TvModeService.instance.isTv ? 24 : 60,
    );
    final ctrl = _controller ??= AnimationController(vsync: provider);
    ctrl.duration = travel;
    ctrl.stop();
    ctrl.value = 0;
    _pauseTimer?.cancel();
    _scheduleCycle(forward: true);
  }

  void _scheduleCycle({required bool forward}) {
    _pauseTimer?.cancel();
    _pauseTimer = Timer(widget.pause, () {
      if (!mounted) return;
      final ctrl = _controller;
      if (ctrl == null || _overflow <= 1.0) return;
      final future = forward
          ? ctrl.animateTo(1.0, curve: Curves.easeInOut)
          : ctrl.animateTo(0.0, curve: Curves.easeInOut);
      future.then((_) {
        if (!mounted) return;
        _scheduleCycle(forward: !forward);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final disabled = (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
        !TickerMode.valuesOf(context).enabled;
    final defaultStyle = DefaultTextStyle.of(context).style;
    final effectiveStyle = widget.style == null
        ? defaultStyle
        : (widget.style!.inherit
            ? defaultStyle.merge(widget.style)
            : widget.style!);
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        if (!maxWidth.isFinite || maxWidth <= 0 || widget.text.isEmpty) {
          return Text(
            widget.text,
            style: widget.style,
            textAlign: widget.textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        }

        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: effectiveStyle),
          textDirection: direction,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final textWidth = painter.width;
        final textHeight = painter.height;
        painter.dispose();

        final overflow = textWidth - maxWidth;
        if (overflow <= 1.0 || disabled) {
          if (_overflow > 0) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _ensureRunning(0, disabled);
            });
          }
          return Text(
            widget.text,
            style: widget.style,
            textAlign: widget.textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _ensureRunning(overflow, disabled);
        });

        final provider = _tickerProvider ??= FrameRateTickerProvider(
          maxFramesPerSecond: TvModeService.instance.isTv ? 24 : 60,
        );
        final ctrl = _controller ??= AnimationController(
          vsync: provider,
          duration: widget.minTravel,
        );

        return SizedBox(
          width: maxWidth,
          height: textHeight,
          child: ClipRect(
            child: AnimatedBuilder(
              animation: ctrl,
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: textWidth,
                maxWidth: textWidth,
                maxHeight: textHeight,
                child: Text(
                  widget.text,
                  style: effectiveStyle,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.visible,
                ),
              ),
              builder: (context, child) {
                return Transform.translate(
                  offset: Offset(-ctrl.value * overflow, 0),
                  child: child,
                );
              },
            ),
          ),
        );
      },
    );
  }
}
