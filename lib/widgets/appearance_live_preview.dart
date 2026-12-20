import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_settings_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_ui.dart';
import 'tv_focusable.dart';

/// Selector visual superior con **vistas previas interactivas en vivo** para
/// *Ajustes → Apariencia* (paridad con Inutix Music `dc444b1` / `0eb516f`).
///
/// Permite previsualizar en tiempo real antes de salir de Ajustes:
/// - Los estilos de interfaz (`Inutix Original`, `Carbón`, `Negro Puro OLED`)
///   reflejando al instante el color de acento activo, el radio de tarjetas
///   (`AppShapeStyle`) y la superficie (`Liquid Glass` vs `Sólido`).
/// - En móvil (nunca en TV Box 2 GB RAM), una vista previa comparativa en vivo
///   de **Liquid Glass** (refracción cristalina calibrada para Modo Oscuro y
///   Modo Claro) frente a **Sólido**.
class AppearanceLivePreviewSelector extends StatelessWidget {
  const AppearanceLivePreviewSelector({
    super.key,
    required this.settings,
  });

  final AppSettingsService settings;

  @override
  Widget build(BuildContext context) {
    final isTv = TvModeService.of(context);
    final isLight = Theme.of(context).brightness == Brightness.light;
    final accent = AppColors.accentFor(context);
    final headingColor = AppColors.contentHeadingFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final cardRadius = settings.shapeStyle.cardRadius.clamp(4.0, 14.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Interfaz y vista previa en vivo',
                style: appListCardTitleStyle(context),
              ),
            ),
            Text(
              settings.visualTheme.labelEs,
              style: TextStyle(
                color: accent,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Toca un estilo para aplicarlo y ver la miniatura al instante',
          style: appListCardSubtitleStyle(context),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            for (final vt in AppVisualTheme.values)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                    right: vt == AppVisualTheme.values.last ? 0 : 10,
                  ),
                  child: _ThemeMiniatureCard(
                    theme: vt,
                    selected: settings.visualTheme == vt,
                    accent: accent,
                    isLight: isLight,
                    cardRadius: cardRadius,
                    useGlass: !isTv &&
                        settings.surfaceMode ==
                            SurfaceBackgroundMode.liquidGlass,
                    onTap: () {
                      if (!isTv) HapticFeedback.selectionClick();
                      settings.setVisualTheme(vt);
                    },
                  ),
                ),
              ),
          ],
        ),
        if (!isTv) ...[
          const SizedBox(height: 14),
          Text(
            'Superficies y barra flotante',
            style: appListCardTitleStyle(context),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (final mode in SurfaceBackgroundMode.values)
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: mode == SurfaceBackgroundMode.values.last ? 0 : 10,
                    ),
                    child: _SurfacePreviewCard(
                      mode: mode,
                      selected: settings.surfaceMode == mode,
                      accent: accent,
                      isLight: isLight,
                      headingColor: headingColor,
                      subColor: subColor,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        settings.setSurfaceMode(mode);
                      },
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _ThemeMiniatureCard extends StatelessWidget {
  const _ThemeMiniatureCard({
    required this.theme,
    required this.selected,
    required this.accent,
    required this.isLight,
    required this.cardRadius,
    required this.useGlass,
    required this.onTap,
  });

  final AppVisualTheme theme;
  final bool selected;
  final Color accent;
  final bool isLight;
  final double cardRadius;
  final bool useGlass;
  final VoidCallback onTap;

  Color get _bgColor {
    if (isLight) {
      return switch (theme) {
        AppVisualTheme.inutixOriginal => const Color(0xFFF4F6FA),
        AppVisualTheme.carbonNeutral => const Color(0xFFECEFF4),
        AppVisualTheme.pureBlackNeutral => const Color(0xFFFFFFFF),
      };
    }
    return theme.scaffoldDark;
  }

  Color get _cardColor {
    if (isLight) {
      return switch (theme) {
        AppVisualTheme.inutixOriginal => Colors.white,
        AppVisualTheme.carbonNeutral => const Color(0xFFE2E6EE),
        AppVisualTheme.pureBlackNeutral => const Color(0xFFF3F4F6),
      };
    }
    return theme.elevatedDark;
  }

  @override
  Widget build(BuildContext context) {
    final borderColor = selected
        ? accent
        : (isLight
            ? Colors.black.withValues(alpha: 0.10)
            : Colors.white.withValues(alpha: 0.12));
    final fg = isLight ? const Color(0xFF0F172A) : Colors.white;

    return TvFocusable(
      key: ValueKey('appearance-preview-${theme.code}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      focusScale: 1.04,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: _bgColor,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: borderColor,
            width: selected ? 2.0 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Micro-cabecera + badge activo
            Row(
              children: [
                Container(
                  width: 24,
                  height: 4,
                  decoration: BoxDecoration(
                    color: fg.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const Spacer(),
                if (selected)
                  Icon(Icons.check_circle_rounded, size: 14, color: accent)
                else
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: fg.withValues(alpha: 0.14),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            // Mini-Hero con gradiente de acento
            Container(
              height: 26,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(cardRadius * 0.6),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    accent.withValues(alpha: isLight ? 0.34 : 0.42),
                    _cardColor,
                  ],
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
              alignment: Alignment.bottomLeft,
              child: Container(
                width: 22,
                height: 6,
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(height: 5),
            // Mini-riel de 3 pósters
            Row(
              children: [
                for (var i = 0; i < 3; i++)
                  Expanded(
                    child: Container(
                      height: 18,
                      margin: EdgeInsets.only(right: i == 2 ? 0 : 3),
                      decoration: BoxDecoration(
                        color: _cardColor,
                        borderRadius: BorderRadius.circular(cardRadius * 0.45),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            // Mini barra flotante (Liquid Glass translúcida vs Sólida)
            Container(
              height: 10,
              decoration: BoxDecoration(
                color: useGlass
                    ? (isLight
                        ? Colors.white.withValues(alpha: 0.72)
                        : Colors.white.withValues(alpha: 0.14))
                    : _cardColor,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: useGlass
                      ? (isLight
                          ? Colors.black.withValues(alpha: 0.08)
                          : Colors.white.withValues(alpha: 0.22))
                      : Colors.transparent,
                  width: 0.6,
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    width: 10,
                    height: 4,
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Container(
                    width: 6,
                    height: 4,
                    decoration: BoxDecoration(
                      color: fg.withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Container(
                    width: 6,
                    height: 4,
                    decoration: BoxDecoration(
                      color: fg.withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 7),
            Text(
              theme.labelEs,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: selected ? accent : fg,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SurfacePreviewCard extends StatelessWidget {
  const _SurfacePreviewCard({
    required this.mode,
    required this.selected,
    required this.accent,
    required this.isLight,
    required this.headingColor,
    required this.subColor,
    required this.onTap,
  });

  final SurfaceBackgroundMode mode;
  final bool selected;
  final Color accent;
  final bool isLight;
  final Color headingColor;
  final Color subColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isGlass = mode == SurfaceBackgroundMode.liquidGlass;
    final isTransparent = mode == SurfaceBackgroundMode.transparent;
    final subtitle = switch (mode) {
      SurfaceBackgroundMode.liquidGlass => 'Cristal óptico',
      SurfaceBackgroundMode.transparent => 'Esmerilado',
      SurfaceBackgroundMode.accent => 'Color sólido',
    };
    final icon = switch (mode) {
      SurfaceBackgroundMode.liquidGlass => Icons.blur_on_rounded,
      SurfaceBackgroundMode.transparent => Icons.gradient_rounded,
      SurfaceBackgroundMode.accent => Icons.layers_rounded,
    };

    return TvFocusable(
      key: ValueKey('surface-preview-${mode.code}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: isLight ? 0.12 : 0.16)
              : (isLight
                  ? Colors.black.withValues(alpha: 0.03)
                  : Colors.white.withValues(alpha: 0.04)),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? accent
                : (isLight
                    ? Colors.black.withValues(alpha: 0.09)
                    : Colors.white.withValues(alpha: 0.10)),
            width: selected ? 1.8 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(9),
                    gradient: isGlass
                        ? LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: isLight
                                ? [
                                    Colors.white.withValues(alpha: 0.94),
                                    accent.withValues(alpha: 0.28),
                                  ]
                                : [
                                    Colors.white.withValues(alpha: 0.24),
                                    accent.withValues(alpha: 0.30),
                                  ],
                          )
                        : isTransparent
                            ? LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  headingColor.withValues(alpha: 0.12),
                                  headingColor.withValues(alpha: 0.04),
                                ],
                              )
                            : null,
                    color: (isGlass || isTransparent)
                        ? null
                        : accent.withValues(alpha: isLight ? 0.22 : 0.28),
                    border: Border.all(
                      color: isGlass
                          ? (isLight
                              ? Colors.black.withValues(alpha: 0.12)
                              : Colors.white.withValues(alpha: 0.32))
                          : Colors.transparent,
                      width: 0.8,
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: 16,
                    color: selected
                        ? accent
                        : headingColor.withValues(alpha: 0.82),
                  ),
                ),
                const Spacer(),
                if (selected)
                  Icon(Icons.check_circle_rounded, size: 14, color: accent),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              mode.labelEs,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: selected ? accent : headingColor,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: subColor,
                fontSize: 10,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
