import 'package:flutter/material.dart';

import 'app_colors.dart';

/// Métricas editoriales y tipografía compartidas con Inútil Music.
const double appPagePaddingHorizontal = 16.0;
const double appSectionGap = 20.0;
const double appSectionTitleGap = 10.0;
const double appCardRadius = 16.0;
const double appArtworkRadius = 12.0;
const double appNavPillRadius = 28.0;
const double appListCardIconSize = 44.0;
const double appListCardIconRadius = 14.0;

/// Acento efectivo seguro por brillo (equivalente a `appAccentFor` de Music):
/// - En Modo Oscuro usa el color semilla vibrante (o blanco `#F5F7F5` en Blanco Puro).
/// - En Modo Claro usa la variante oscura con contraste AA/AAA (tinta carbón
///   `#181B20` en Blanco Puro), evitando jamás pintar texto, iconos, badges o
///   pills blancos sobre fondos claros.
Color appAccentFor(BuildContext context) => AppColors.accentFor(context);

/// Color de primer plano (texto/icono) legible sobre [appAccentFor].
Color appOnAccentFor(BuildContext context) => AppColors.onAccentFor(context);

TextStyle appTabTitleStyle(BuildContext context) {
  return Theme.of(context).textTheme.headlineSmall!.copyWith(
        fontWeight: FontWeight.w800,
        letterSpacing: -0.65,
        color: AppColors.contentHeadingFor(context),
      );
}

TextStyle appSectionTitleStyle(BuildContext context) {
  return Theme.of(context).textTheme.titleMedium!.copyWith(
        fontSize: 17.5,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.35,
        color: AppColors.contentHeadingFor(context),
      );
}

TextStyle appListCardTitleStyle(BuildContext context) {
  return Theme.of(context).textTheme.titleSmall!.copyWith(
        fontSize: 14.5,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.15,
        color: AppColors.contentHeadingFor(context),
      );
}

TextStyle appListCardSubtitleStyle(BuildContext context) {
  return Theme.of(context).textTheme.bodySmall!.copyWith(
        fontSize: 12,
        color: AppColors.contentSubtitleFor(context),
        height: 1.3,
      );
}
