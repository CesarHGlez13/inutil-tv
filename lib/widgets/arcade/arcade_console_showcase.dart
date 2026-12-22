import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/arcade_catalog_service.dart';
import '../../theme/app_colors.dart';
import '../tv_focusable.dart';

/// Carrusel visual de consolas de Inutix Arcade (PSP, Maquinitas, PS1, SNES,
/// N64, Nintendo DS, GBA, Genesis, NES, GBC) con estética de consola moderna.
class ArcadeConsoleShowcase extends StatelessWidget {
  final String selectedConsoleId;
  final ValueChanged<String> onSelectConsole;

  const ArcadeConsoleShowcase({
    super.key,
    required this.selectedConsoleId,
    required this.onSelectConsole,
  });

  static IconData _iconFor(String id) {
    switch (id) {
      case 'psp':
        return Icons.videogame_asset_rounded;
      case 'arcade':
        return Icons.sports_martial_arts_rounded;
      case 'ps1':
        return Icons.album_rounded;
      case 'n64':
        return Icons.view_in_ar_rounded;
      case 'nds':
        return Icons.splitscreen_rounded;
      case 'gba':
      case 'gbc':
      case 'gb':
        return Icons.smartphone_rounded;
      default:
        return Icons.sports_esports_rounded;
    }
  }

  static String? _badgeFor(String id) {
    switch (id) {
      case 'psp':
        return '3D HD';
      case 'arcade':
        return '2–4J';
      case 'nds':
        return 'Táctil';
      case 'ps1':
      case 'n64':
        return '3D';
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final cardBg = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
          child: Row(
            children: [
              Text(
                'Consolas',
                style: TextStyle(
                  color: heading,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.accentFor(context).withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${ArcadeCatalogService.consoles.length} sistemas',
                  style: TextStyle(
                    color: AppColors.accentFor(context),
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 92,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: ArcadeCatalogService.consoles.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final c = ArcadeCatalogService.consoles[index];
              final color = Color(c.accentHex);
              final selected = selectedConsoleId == c.id;
              final badge = _badgeFor(c.id);

              return TvFocusable(
                borderRadius: BorderRadius.circular(16),
                onTap: () {
                  HapticFeedback.selectionClick();
                  onSelectConsole(c.id);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: 132,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: selected
                          ? [
                              color.withValues(alpha: isDark ? 0.42 : 0.28),
                              color.withValues(alpha: isDark ? 0.16 : 0.10),
                            ]
                          : [
                              color.withValues(alpha: isDark ? 0.16 : 0.08),
                              cardBg,
                            ],
                    ),
                    border: Border.all(
                      color: selected
                          ? color
                          : (isDark
                              ? color.withValues(alpha: 0.28)
                              : border),
                      width: selected ? 1.6 : 1.0,
                    ),
                    boxShadow: selected
                        ? [
                            BoxShadow(
                              color: color.withValues(alpha: 0.25),
                              blurRadius: 14,
                              offset: const Offset(0, 4),
                            ),
                          ]
                        : null,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.22),
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Icon(
                              _iconFor(c.id),
                              size: 17,
                              color: isDark ? Colors.white : color,
                            ),
                          ),
                          const Spacer(),
                          if (badge != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.22),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                badge,
                                style: TextStyle(
                                  color: isDark ? Colors.white : color,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                        ],
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.shortName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: heading,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.2,
                            ),
                          ),
                          Text(
                            c.yearRange,
                            maxLines: 1,
                            style: TextStyle(
                              color: sub,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
