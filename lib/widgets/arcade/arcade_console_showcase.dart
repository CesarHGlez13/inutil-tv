import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/arcade_catalog_service.dart';
import '../../services/artwork_cache_service.dart';
import '../../theme/app_colors.dart';
import '../fast_artwork.dart';
import '../tv_focusable.dart';

/// Carrusel visual de consolas de Inutix Arcade alineado 100% a la paleta
/// editorial sobria de Inutix TV (superficies Carbon/Tema + imagen real de fondo
/// por consola, igual que las categorías de Películas en Buscar — cero colores neón).
class ArcadeConsoleShowcase extends StatelessWidget {
  final String selectedConsoleId;
  final ValueChanged<String> onSelectConsole;
  final List<ArcadeConsole>? consoles;

  const ArcadeConsoleShowcase({
    super.key,
    required this.selectedConsoleId,
    required this.onSelectConsole,
    this.consoles,
  });

  static IconData _iconFor(String id) {
    switch (id) {
      case 'wii':
      case 'wiiu':
        return Icons.sports_tennis_rounded;
      case 'gc':
        return Icons.widgets_rounded;
      case '3ds':
        return Icons.layers_rounded;
      case 'dc':
        return Icons.cyclone_rounded;
      case 'saturn':
        return Icons.public_rounded;
      case 'switch':
        return Icons.gamepad_rounded;
      case 'xbox':
      case 'xbox360':
      case 'xbox_one':
        return Icons.power_settings_new_rounded;
      case 'ps2':
        return Icons.album_rounded;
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

  static String? _badgeFor(ArcadeConsole c) {
    switch (c.id) {
      case 'xbox':
        return 'xemu VK';
      case 'xbox360':
        return 'Xendroid+';
      case 'wiiu':
        return 'Cemu VK';
      case 'switch':
        return 'Switch VK';
      case 'wii':
        return 'Dolphin';
      case 'gc':
        return '4J · 3D';
      case '3ds':
        return 'Citra';
      case 'dc':
        return 'Flycast';
      case 'saturn':
        return 'Saturn';
      case 'ps2':
        return 'AÑO NUEVO';
      case 'psp':
        return '2× HD';
      case 'ps1':
        return '2× HD';
      case 'arcade':
        return '2–4J';
      case 'nds':
        return 'Táctil';
      case 'n64':
        return '4J';
      default:
        return c.isHeavyPlatform ? c.statusBadge : null;
    }
  }

  /// Nombres Libretro verificados (HTTP 200 en Named_Boxarts y Named_Snaps)
  /// por consola para garantizar arte real en todas las tarjetas y Hubs.
  static const Map<String, (String repo, String name)> _verifiedConsoleArt = {
    'xbox': ('Microsoft_-_Xbox', 'Halo - Combat Evolved (USA)'),
    'xbox360': ('Microsoft_-_Xbox_360', 'Bayonetta (USA)'),
    'wiiu': ('Nintendo_-_Wii_U', 'Super Mario 3D World (USA)'),
    'wii': ('Nintendo_-_Wii', 'Mario Kart Wii (USA)'),
    'gc': ('Nintendo_-_GameCube', 'Super Smash Bros. Melee (USA) (En,Ja)'),
    '3ds': ('Nintendo_-_Nintendo_3DS', 'Mario Kart 7 (USA) (En,Fr,Es)'),
    'dc': ('Sega_-_Dreamcast', 'Sonic Adventure 2 (USA) (En,Ja,Fr,De,Es)'),
    'saturn': ('Sega_-_Saturn', 'Nights into Dreams... (USA, Brazil)'),
    'ps2': ('Sony_-_PlayStation_2', 'Grand Theft Auto - San Andreas (USA) (v1.03)'),
    'psp': ('Sony_-_PlayStation_Portable', 'God of War - Chains of Olympus (USA)'),
    'arcade': ('FBNeo_-_Arcade_Games', 'Metal Slug - Super Vehicle-001'),
    'ps1': ('Sony_-_PlayStation', 'Crash Bandicoot 2 - Cortex Strikes Back (USA)'),
    'snes': ('Nintendo_-_Super_Nintendo_Entertainment_System', 'Super Mario World (USA)'),
    'n64': ('Nintendo_-_Nintendo_64', 'Super Mario 64 (USA)'),
    'nds': ('Nintendo_-_Nintendo_DS', 'Pokemon - Platinum Version (USA)'),
    'gba': ('Nintendo_-_Game_Boy_Advance', 'Pokemon - Emerald Version (USA, Europe)'),
    'nes': ('Nintendo_-_Nintendo_Entertainment_System', 'Super Mario Bros. 3 (USA)'),
    'md': ('Sega_-_Mega_Drive_-_Genesis', 'Sonic The Hedgehog 2 (World)'),
    'gbc': ('Nintendo_-_Game_Boy_Color', 'Pokemon - Gold Version (USA, Europe) (SGB Enhanced) (GB Compatible)'),
    'gb': ('Nintendo_-_Game_Boy', 'Super Mario Land (World)'),
  };

  /// Devuelve el arte emblemático (`Named_Boxarts`) de cada consola
  /// para usarlo como fondo editorial (estilo categorías de Películas).
  static String? artworkUrlForConsole(String consoleId) {
    final curated = _verifiedConsoleArt[consoleId];
    if (curated != null) {
      return 'https://raw.githubusercontent.com/libretro-thumbnails/'
          '${curated.$1}/master/Named_Boxarts/${Uri.encodeComponent(curated.$2)}.png';
    }
    if (consoleId == 'switch') {
      return 'https://art.gametdb.com/switch/coverHQ/US/AABPA.jpg';
    }
    for (final g in ArcadeCatalogService.featuredClassics) {
      if (g.consoleId == consoleId && g.boxartUrl.isNotEmpty) {
        return g.boxartUrl;
      }
    }
    return null;
  }

  /// Devuelve la captura panorámica (`Named_Snaps`) emblemática para el Hub de consola.
  static String? backdropUrlForConsole(String consoleId) {
    final curated = _verifiedConsoleArt[consoleId];
    if (curated != null) {
      // Xbox 360 en libretro-thumbnails no siempre tiene Named_Snaps; usar Named_Boxarts verificado HTTP 200.
      final folder = consoleId == 'xbox360' ? 'Named_Boxarts' : 'Named_Snaps';
      return 'https://raw.githubusercontent.com/libretro-thumbnails/'
          '${curated.$1}/master/$folder/${Uri.encodeComponent(curated.$2)}.png';
    }
    for (final g in ArcadeCatalogService.featuredClassics) {
      if (g.consoleId == consoleId && g.backdropUrl.isNotEmpty) {
        return g.backdropUrl;
      }
    }
    return artworkUrlForConsole(consoleId);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final cardBg = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final radius = AppColors.cardRadiusFor(context);
    final items = consoles ?? ArcadeCatalogService.consoles;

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
                  color: cardBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: border, width: 0.8),
                ),
                child: Text(
                  '${items.length} sistemas',
                  style: TextStyle(
                    color: sub,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 98,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final c = items[index];
              final selected = selectedConsoleId == c.id;
              final badge = _badgeFor(c);
              final artUrl = artworkUrlForConsole(c.id);
              final metaLine = c.isHeavyPlatform
                  ? '${c.minRamGb} GB RAM · ${c.yearRange}'
                  : c.yearRange;

              return TvFocusable(
                borderRadius: BorderRadius.circular(radius),
                onTap: () {
                  HapticFeedback.selectionClick();
                  onSelectConsole(c.id);
                },
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: c.isHeavyPlatform ? 172 : 152,
                    decoration: BoxDecoration(
                      color: cardBg,
                      borderRadius: BorderRadius.circular(radius),
                      border: Border.all(
                        color: selected ? accent : border,
                        width: selected ? 1.5 : 0.9,
                      ),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        // Carátula real inclinada a la derecha (1:1 con categorías de Buscar Películas)
                        if (artUrl != null && artUrl.isNotEmpty)
                          Positioned(
                            right: -10,
                            top: -6,
                            bottom: -6,
                            width: 86,
                            child: Transform.rotate(
                              angle: 0.14,
                              child: Opacity(
                                opacity: isDark ? 0.56 : 0.45,
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: FastArtwork(
                                    url: artUrl,
                                    tier: ArtworkTier.thumbnail,
                                    cacheWidth: 220,
                                    fit: BoxFit.cover,
                                    errorWidget: const SizedBox.shrink(),
                                  ),
                                ),
                              ),
                            ),
                          )
                        else
                          Positioned(
                            right: -6,
                            bottom: -8,
                            child: Transform.rotate(
                              angle: -0.14,
                              child: Icon(
                                _iconFor(c.id),
                                size: 54,
                                color: heading.withValues(alpha: 0.10),
                              ),
                            ),
                          ),
                        // Degradado lateral del color de superficie del tema para máxima legibilidad
                        Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                                colors: [
                                  cardBg.withValues(alpha: 0.96),
                                  cardBg.withValues(alpha: 0.72),
                                  Colors.transparent,
                                ],
                                stops: const [0.0, 0.56, 1.0],
                              ),
                            ),
                          ),
                        ),
                        // Contenido editorial limpio
                        Padding(
                          padding: const EdgeInsets.all(11),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 26,
                                    height: 26,
                                    decoration: BoxDecoration(
                                      color: selected
                                          ? accent
                                          : heading.withValues(alpha: 0.10),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Icon(
                                      _iconFor(c.id),
                                      size: 15,
                                      color: selected ? onAccent : heading,
                                    ),
                                  ),
                                  const Spacer(),
                                  if (badge != null)
                                    Flexible(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: c.isHeavyPlatform
                                              ? (c.coreFile.isNotEmpty
                                                  ? const Color(0xCC78350F)
                                                  : const Color(0xCC7F1D1D))
                                              : Colors.black.withValues(
                                                  alpha: isDark ? 0.62 : 0.72),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                          border: Border.all(
                                            color: c.isHeavyPlatform
                                                ? (c.coreFile.isNotEmpty
                                                    ? const Color(0x99F59E0B)
                                                    : const Color(0x99EF4444))
                                                : Colors.white
                                                    .withValues(alpha: 0.14),
                                            width: 0.6,
                                          ),
                                        ),
                                        child: Text(
                                          badge,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 9.0,
                                            fontWeight: FontWeight.w800,
                                          ),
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
                                    metaLine,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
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
                      ],
                    ),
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
