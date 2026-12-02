import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';

/// Caché compartida del programa GLSL de refracción Liquid Glass (portado de
/// Inutix Music). Solo se carga en móvil cuando Impeller soporta
/// `ImageFilter.shader`; en TV Box nunca se reserva.
abstract final class _LiquidGlassProgramCache {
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

/// Superficie translúcida / Liquid Glass alineada con el lenguaje visual de
/// Inutix Music para la barra de navegación flotante, encabezados y HUD del
/// reproductor.
///
/// - **Móvil (`!isTv`)**: cuando `SurfaceBackgroundMode.liquidGlass` está
///   activo y el backend GPU soporta `ImageFilter.shader`, aplica refracción
///   óptica real con `shaders/liquid_glass_refraction.frag` sobre el desenfoque
///   de fondo (fallback silencioso a `ImageFilter.blur` en tests o GPUs sin
///   soporte).
/// - **Smart TV / TV Box (`isTv`)**: omite el shader y el `BackdropFilter`
///   pesado para conservar la fluidez de video en TV Box de gama baja,
///   renderizando una superficie sólida nítida con borde fino.
class GlassSurface extends StatefulWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double blurSigma;
  final Color? colorOverride;
  final Color? borderOverride;
  final bool forceGlass;

  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(24)),
    this.padding,
    this.blurSigma = 14,
    this.colorOverride,
    this.borderOverride,
    this.forceGlass = false,
  });

  @override
  State<GlassSurface> createState() => _GlassSurfaceState();
}

class _GlassSurfaceState extends State<GlassSurface> {
  ui.FragmentShader? _shader;
  bool _shaderFailed = false;

  @override
  void initState() {
    super.initState();
    _initShaderIfEligible();
  }

  @override
  void dispose() {
    _shader?.dispose();
    super.dispose();
  }

  void _initShaderIfEligible() {
    if (TvModeService.instance.isTv ||
        !ui.ImageFilter.isShaderFilterSupported) {
      return;
    }
    final cached = _LiquidGlassProgramCache.program;
    if (cached != null) {
      _attachProgram(cached);
      return;
    }
    _LiquidGlassProgramCache.ensureLoaded().then((program) {
      if (!mounted || program == null || TvModeService.instance.isTv) return;
      _attachProgram(program);
      if (mounted && _shader != null) setState(() {});
    });
  }

  void _attachProgram(ui.FragmentProgram program) {
    if (_shader != null || _shaderFailed) return;
    ui.FragmentShader? created;
    try {
      created = program.fragmentShader();
      // Validar compatibilidad temprana del runtime antes de usarlo en build.
      created.setFloat(17, 0);
      ui.ImageFilter.shader(created);
      _shader = created;
    } on Object {
      created?.dispose();
      _shaderFailed = true;
    }
  }

  ui.ImageFilter _buildFilter(
    BuildContext context,
    Size logicalSize,
    bool applyRefraction,
  ) {
    final blur = ui.ImageFilter.blur(
      sigmaX: widget.blurSigma,
      sigmaY: widget.blurSigma,
      tileMode: ui.TileMode.clamp,
    );
    if (!applyRefraction || _shaderFailed || _shader == null) return blur;
    if (logicalSize.width < 8 || logicalSize.height < 8) return blur;

    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return blur;

    try {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final origin = renderObject.localToGlobal(Offset.zero);
      final widthPx = logicalSize.width * dpr;
      final heightPx = logicalSize.height * dpr;
      final minPx = math.max(1.0, math.min(widthPx, heightPx));

      double normRadius(Radius r) =>
          ((r.x * dpr) / minPx).clamp(0.0, 0.5);

      final shader = _shader!;
      shader
        ..setFloat(2, widthPx)
        ..setFloat(3, heightPx)
        ..setFloat(4, origin.dx * dpr)
        ..setFloat(5, origin.dy * dpr)
        ..setFloat(6, 0.22)
        ..setFloat(7, 0.022)
        ..setFloat(8, 0.78)
        ..setFloat(9, 0.028)
        ..setFloat(10, normRadius(widget.borderRadius.topLeft))
        ..setFloat(11, normRadius(widget.borderRadius.topRight))
        ..setFloat(12, normRadius(widget.borderRadius.bottomRight))
        ..setFloat(13, normRadius(widget.borderRadius.bottomLeft))
        ..setFloat(14, 1.03)
        ..setFloat(15, 1.08)
        ..setFloat(16, 0)
        ..setFloat(17, 0)
        ..setFloat(18, 0);

      return ui.ImageFilter.compose(
        outer: ui.ImageFilter.shader(shader),
        inner: blur,
      );
    } on Object {
      _shaderFailed = true;
      return blur;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isTv = TvModeService.of(context);
    final mode = AppColors.surfaceBackgroundModeFor(context);
    final accent = AppColors.accentSeedFor(context);
    final visualBase = isDark
        ? AppColors.visualThemeFor(context).surfaceDark
        : Colors.white;

    // En TV Box evitamos BackdropFilter/shader para garantizar fluidez total.
    final useBlur = !isTv && (widget.forceGlass || mode.usesBackdrop);
    final useRefraction = !isTv && (widget.forceGlass || mode.isLiquidGlass);

    final Color bgColor;
    final Color borderColor;
    if (widget.colorOverride != null) {
      bgColor = widget.colorOverride!;
    } else if (isTv) {
      bgColor = Color.alphaBlend(
        accent.withValues(alpha: 0.06),
        visualBase,
      ).withValues(alpha: isDark ? 0.94 : 0.96);
    } else if (widget.forceGlass || mode.isLiquidGlass) {
      bgColor = (isDark ? visualBase : Colors.white)
          .withValues(alpha: isDark ? 0.64 : 0.74);
    } else if (mode == SurfaceBackgroundMode.transparent) {
      bgColor = Color.alphaBlend(
        accent.withValues(alpha: 0.06),
        (isDark ? visualBase : Colors.white)
            .withValues(alpha: isDark ? 0.54 : 0.68),
      );
    } else {
      bgColor = Color.alphaBlend(
        accent.withValues(alpha: 0.09),
        isDark ? visualBase : Colors.white,
      );
    }

    if (widget.borderOverride != null) {
      borderColor = widget.borderOverride!;
    } else if (!isTv && (widget.forceGlass || mode.isLiquidGlass)) {
      borderColor = (isDark ? Colors.white : Colors.black)
          .withValues(alpha: isDark ? 0.18 : 0.10);
    } else {
      borderColor = AppColors.cardBorderFor(context);
    }

    final box = Container(
      padding: widget.padding,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: widget.borderRadius,
        border: Border.all(color: borderColor, width: 0.9),
        gradient: (!isTv && (widget.forceGlass || mode.isLiquidGlass))
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: isDark ? 0.09 : 0.36),
                  Colors.transparent,
                  Colors.black.withValues(alpha: isDark ? 0.14 : 0.03),
                ],
              )
            : null,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.10),
            blurRadius: isTv ? 14 : 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: widget.child,
    );

    if (!useBlur) {
      return RepaintBoundary(
        child: ClipRRect(borderRadius: widget.borderRadius, child: box),
      );
    }

    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: widget.borderRadius,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest.isFinite
                ? constraints.biggest
                : Size.zero;
            return BackdropFilter(
              filter: _buildFilter(context, size, useRefraction),
              child: box,
            );
          },
        ),
      ),
    );
  }
}
