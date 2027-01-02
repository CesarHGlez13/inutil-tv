import 'package:flutter/material.dart';

import '../services/arcade_boxart_index.dart';
import '../services/arcade_catalog_service.dart';
import '../services/artwork_cache_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import 'dynamic_poster_canvas.dart';
import 'fast_artwork.dart';
import 'tv_focusable.dart';

/// Renderiza la carátula oficial HD de un juego retro respetando su proporción:
/// - Consolas de caja apaisada (`snes`, `n64`): fondo ambiental difuminado +
///   viñeta + carátula completa nítida centrada (nunca recorta el título ni el arte).
/// - Consolas de caja vertical/cuadrada (`gba`, `gbc`, `gb`, `nes`, `md`):
///   portada editorial `BoxFit.cover` a sangre completa.
class ArcadeBoxartCanvas extends StatelessWidget {
  final ArcadeGame game;
  final Color consoleColor;
  final String consoleShort;
  final bool preferBackdrop;
  final bool showFallbackTitle;

  const ArcadeBoxartCanvas({
    super.key,
    required this.game,
    required this.consoleColor,
    required this.consoleShort,
    this.preferBackdrop = false,
    this.showFallbackTitle = true,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ArcadeBoxartIndex.instance,
      builder: (context, _) => _buildArtwork(context),
    );
  }

  Widget _buildFallbackChain(
    String titleUrl,
    String? archiveThumb,
    Widget typographic,
    BoxFit fit,
  ) {
    Widget tail = typographic;
    if (archiveThumb != null && archiveThumb.isNotEmpty) {
      tail = FastArtwork(
        url: archiveThumb,
        tier: ArtworkTier.poster,
        cacheWidth: 320,
        fit: fit,
        placeholder: typographic,
        errorWidget: typographic,
      );
    }
    if (titleUrl.isNotEmpty) {
      return FastArtwork(
        url: titleUrl,
        tier: ArtworkTier.poster,
        cacheWidth: 320,
        fit: fit,
        placeholder: typographic,
        errorWidget: tail,
      );
    }
    return tail;
  }

  Widget _buildArtwork(BuildContext context) {
    final fallback = _buildTypographicFallback();
    final idx = ArcadeBoxartIndex.instance;
    // Espera a que el índice local comprimido cargue (en isolate) solo para ROMs
    // dinámicas o sin URL curada, evitando 404 innecesarios y sin dejar en blanco
    // los destacados ya verificados al entrar a Arcade.
    if (!idx.isLoaded && idx.isLoading && (!game.isFeatured || game.boxartUrl.isEmpty)) {
      return fallback;
    }
    final boxartUrl = idx.isLoaded
        ? idx.resolveVerifiedBoxartUrl(game)
        : game.boxartUrl;
    final backdropUrl = boxartUrl.isNotEmpty
        ? boxartUrl.replaceFirst('/Named_Boxarts/', '/Named_Snaps/')
        : '';
    final titleUrl = boxartUrl.isNotEmpty
        ? boxartUrl.replaceFirst('/Named_Boxarts/', '/Named_Titles/')
        : '';
    final archiveThumb = ArcadeBoxartIndex.archiveFallbackThumbUrl(game);

    if (boxartUrl.isEmpty) {
      return _buildFallbackChain(
        '',
        archiveThumb,
        fallback,
        BoxFit.cover,
      );
    }

    if (preferBackdrop) {
      return FastArtwork(
        url: backdropUrl,
        tier: ArtworkTier.backdrop,
        fit: BoxFit.cover,
        placeholder: fallback,
        errorWidget: FastArtwork(
          url: boxartUrl,
          tier: ArtworkTier.poster,
          fit: BoxFit.cover,
          placeholder: fallback,
          errorWidget: _buildFallbackChain(
            titleUrl,
            archiveThumb,
            fallback,
            BoxFit.cover,
          ),
        ),
      );
    }

    if (game.hasLandscapeBoxart) {
      final ambientFallback = DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              consoleColor.withValues(alpha: 0.42),
              const Color(0xFF0E1017),
            ],
          ),
        ),
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          // Capa ambiental de fondo sin blur GPU costoso (mantiene la paleta real del juego sin saveLayer jank)
          Opacity(
            opacity: 0.24,
            child: Transform.scale(
              scale: 1.18,
              child: FastArtwork(
                url: boxartUrl,
                tier: ArtworkTier.thumbnail,
                cacheWidth: 160,
                fit: BoxFit.cover,
                placeholder: ambientFallback,
                errorWidget: ambientFallback,
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.42),
                  Colors.black.withValues(alpha: 0.28),
                  Colors.black.withValues(alpha: 0.62),
                ],
              ),
            ),
          ),
          // Carátula oficial completa y nítida sin recortar logos ni títulos
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 14),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(7),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.58),
                      blurRadius: 14,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: FastArtwork(
                  url: boxartUrl,
                  tier: ArtworkTier.poster,
                  cacheWidth: 340,
                  fit: BoxFit.contain,
                  placeholder: fallback,
                  errorWidget: _buildFallbackChain(
                    titleUrl,
                    archiveThumb,
                    fallback,
                    BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return FastArtwork(
      url: boxartUrl,
      tier: ArtworkTier.poster,
      cacheWidth: 340,
      fit: BoxFit.cover,
      placeholder: fallback,
      errorWidget: _buildFallbackChain(
        titleUrl,
        archiveThumb,
        fallback,
        BoxFit.cover,
      ),
    );
  }

  Widget _buildTypographicFallback() {
    if (!showFallbackTitle) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              consoleColor.withValues(alpha: 0.44),
              const Color(0xFF141824),
              const Color(0xFF0A0B0F),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxHeight < 100 || box.maxWidth < 80;
        return Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                consoleColor.withValues(alpha: 0.46),
                const Color(0xFF14161F),
                const Color(0xFF0A0B0F),
              ],
            ),
          ),
          padding: EdgeInsets.all(compact ? 6 : 10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.sports_esports_rounded,
                size: compact ? 18 : 26,
                color: Colors.white.withValues(alpha: 0.72),
              ),
              SizedBox(height: compact ? 4 : 8),
              Flexible(
                child: Text(
                  game.title,
                  maxLines: compact ? 2 : 3,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: compact ? 9.5 : 11,
                    fontWeight: FontWeight.w800,
                    height: 1.15,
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

/// Tarjeta editorial de póster vertical 2:3 para Inutix Arcade —
/// hermana gemela de `PosterCard` (Películas, Series y Anime):
/// - Póster limpio con `appArtworkRadius`, degradado sutil y `PosterCanvasGlassOverlay`.
/// - Sin caja envolvente alrededor del título; texto directo sobre el fondo.
/// - Badge discreto de consola en vidrio oscuro abajo-izquierda y check offline arriba-derecha.
class ArcadePosterCard extends StatefulWidget {
  final ArcadeGame game;
  final bool downloaded;
  final ArcadeDownloadState downloadState;
  final VoidCallback onTap;
  final double? width;
  final double? height;
  final bool expandInGrid;

  const ArcadePosterCard({
    super.key,
    required this.game,
    required this.downloaded,
    required this.downloadState,
    required this.onTap,
    this.width,
    this.height,
    this.expandInGrid = false,
  });

  @override
  State<ArcadePosterCard> createState() => _ArcadePosterCardState();
}

class _ArcadePosterCardState extends State<ArcadePosterCard> {
  bool _pressed = false;

  String _subtitleText() {
    final parts = <String>[];
    if (widget.game.year.isNotEmpty) {
      parts.add(widget.game.year);
    }
    if (widget.game.genre.isNotEmpty) {
      parts.add(widget.game.genre);
    }
    if (parts.length < 2 && widget.game.sizeLabel.isNotEmpty) {
      parts.add(widget.game.sizeLabel);
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final isTv = TvModeService.of(context);
    final accent = AppColors.accentFor(context);
    final titleColor = AppColors.contentHeadingFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final console = ArcadeCatalogService.consoleById(widget.game.consoleId);
    final consoleColor = Color(console.accentHex);
    final radius = BorderRadius.circular(appArtworkRadius);
    final sub = _subtitleText();

    final posterArtwork = Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        color: AppColors.cardSurfaceFor(context),
        boxShadow: isTv
            ? null
            : [
                if (_pressed)
                  BoxShadow(
                    color: accent.withValues(alpha: 0.32),
                    blurRadius: 14,
                    blurStyle: BlurStyle.outer,
                  )
                else
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.28),
                    blurRadius: 10,
                    spreadRadius: -2,
                    offset: const Offset(0, 4),
                  ),
              ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ArcadeBoxartCanvas(
              game: widget.game,
              consoleColor: consoleColor,
              consoleShort: console.shortName,
            ),

            // Viñeta editorial superior/inferior igual a PosterCard
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0x2E000000),
                      Color(0x00000000),
                      Color(0x00000000),
                      Color(0x94000000),
                    ],
                    stops: [0.0, 0.22, 0.70, 1.0],
                  ),
                ),
              ),
            ),

            if (!isTv)
              Positioned.fill(
                child: PosterCanvasGlassOverlay(
                  accent: consoleColor,
                  highlighted: _pressed,
                ),
              ),

            // Badges arriba-izquierda: Favorito ❤️ y "ESP"
            if (widget.game.isSpanish ||
                ArcadeCatalogService.instance.isFavorite(widget.game.id))
              Positioned(
                left: 6,
                top: 6,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (ArcadeCatalogService.instance
                        .isFavorite(widget.game.id)) ...[
                      Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: const Color(0xE0EF4444),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.45),
                            width: 0.6,
                          ),
                        ),
                        child: const Icon(
                          Icons.favorite_rounded,
                          size: 8.5,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    if (widget.game.isSpanish)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5.5,
                          vertical: 2.2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xD9059669),
                          borderRadius: BorderRadius.circular(5.5),
                          border: Border.all(
                            color: const Color(0x996EE7B7),
                            width: 0.6,
                          ),
                        ),
                        child: const Text(
                          'ESP',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 8.2,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.3,
                            height: 1.0,
                          ),
                        ),
                      ),
                  ],
                ),
              ),

            // Badge sobrio de consola abajo-izquierda (igual que "ANIME" en PosterCard)
            Positioned(
              left: 6,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 2.5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xBA000000),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: const Color(0x2BFFFFFF),
                    width: 0.6,
                  ),
                ),
                child: Text(
                  console.shortName,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.3,
                    height: 1.0,
                  ),
                ),
              ),
            ),

            // Badge discreto 2J / 4J abajo-derecha en juegos Multijugador reales
            if (widget.game.isMultiplayer)
              Positioned(
                right: 6,
                bottom: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: widget.game.maxPlayers >= 4
                        ? const Color(0xE04F46E5)
                        : const Color(0xDC0F172A),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: widget.game.maxPlayers >= 4
                          ? const Color(0xB3A5B4FC)
                          : const Color(0x9938BDF8),
                      width: 0.7,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.groups_rounded,
                        size: 9.5,
                        color: widget.game.maxPlayers >= 4
                            ? Colors.white
                            : const Color(0xFF7DD3FC),
                      ),
                      const SizedBox(width: 2.5),
                      Text(
                        widget.game.playersBadge,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 8.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.2,
                          height: 1.0,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // Indicador discreto Offline arriba-derecha si ya está descargada,
            // o badge honesto en consolas pesadas / ROM pendiente.
            if (widget.downloaded)
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xDC062E22),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: const Color(0xB310B981),
                      width: 0.7,
                    ),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.check_rounded,
                        size: 9.5,
                        color: Color(0xFF34D399),
                      ),
                      SizedBox(width: 2),
                      Text(
                        'OFFLINE',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 7.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.2,
                          height: 1.0,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else if (widget.game.isPendingRom || widget.game.badge.isNotEmpty)
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 96),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: widget.game.isPendingRom
                        ? const Color(0xE078350F)
                        : const Color(0xE01E293B),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: widget.game.isPendingRom
                          ? const Color(0xB3F59E0B)
                          : const Color(0x66FFFFFF),
                      width: 0.7,
                    ),
                  ),
                  child: Text(
                    widget.game.isPendingRom
                        ? 'ROM pendiente'
                        : widget.game.badge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 7.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.15,
                      height: 1.0,
                    ),
                  ),
                ),
              ),

            if (widget.downloadState.isDownloading)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ValueListenableBuilder<int>(
                  valueListenable:
                      ArcadeCatalogService.instance.downloadProgressNotifier,
                  builder: (_, __, ___) {
                    final live = ArcadeCatalogService.instance
                        .downloadStateOf(widget.game.id);
                    final p = live.isDownloading
                        ? live.progress
                        : widget.downloadState.progress;
                    return LinearProgressIndicator(
                      value: p > 0 ? p : null,
                      minHeight: 3.5,
                      backgroundColor: Colors.black54,
                      color: accent,
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );

    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: widget.expandInGrid ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (widget.expandInGrid)
          Expanded(child: posterArtwork)
        else if (widget.height != null)
          SizedBox(
            height: widget.height,
            width: double.infinity,
            child: posterArtwork,
          )
        else
          AspectRatio(aspectRatio: 2 / 3, child: posterArtwork),
        const SizedBox(height: 7),
        Text(
          widget.game.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: _pressed ? accent : titleColor,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.15,
            height: 1.15,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          sub.isNotEmpty ? sub : console.fullName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: subColor,
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            height: 1.15,
          ),
        ),
      ],
    );

    final wrapped = widget.width != null
        ? SizedBox(width: widget.width, child: column)
        : column;

    return RepaintBoundary(
      child: TvFocusable(
        onTap: widget.onTap,
        borderRadius: radius,
        focusScale: 1.04,
        onFocusChange: (f) {
          if (mounted && _pressed != f) setState(() => _pressed = f);
        },
        child: Listener(
          onPointerDown: (_) {
            if (mounted && !_pressed) setState(() => _pressed = true);
          },
          onPointerUp: (_) {
            if (mounted && _pressed) setState(() => _pressed = false);
          },
          onPointerCancel: (_) {
            if (mounted && _pressed) setState(() => _pressed = false);
          },
          child: wrapped,
        ),
      ),
    );
  }
}
