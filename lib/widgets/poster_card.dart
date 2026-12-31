import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/artwork_cache_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import 'dynamic_poster_canvas.dart';
import 'fast_artwork.dart';
import 'live_canvas_preview.dart';
import 'tv_focusable.dart';

/// Tarjeta editorial de póster vertical (relación estricta 2:3) de InútilTV v3.2.1.
///
/// Optimizada para 60–120 FPS en cuadrículas y rieles:
/// - Aislada en [RepaintBoundary] y sin `AnimationController` por tarjeta.
/// - Usa [FastArtwork] (RAM LRU + Disco persistente LRU + TMDB `w342` +
///   decodificación acotada a 320px).
/// - Evita `LayoutBuilder` cuando `expandInGrid` o `height` están definidos.
/// - CERO empalmes ni desbordamientos en cuadrícula.
class PosterCard extends StatefulWidget {
  final VodItem item;
  final VoidCallback onTap;

  /// Ancho fijo cuando se usa dentro de un riel horizontal (`ContentRail`).
  /// Si es `null` o [expandInGrid] es `true`, ocupa el 100% de la celda del grid.
  final double? width;

  /// Alto fijo del póster (solo cuando se usa fuera de un GridView).
  final double? height;

  /// En `GridView` se adapta automáticamente a la altura de la celda (cero empalmes).
  final bool expandInGrid;

  /// Progreso de reproducción 0.0 – 1.0 (opcional).
  final double progress;

  /// Subtítulo alternativo opcional.
  final String? subtitleOverride;

  const PosterCard({
    super.key,
    required this.item,
    required this.onTap,
    this.width,
    this.height,
    this.expandInGrid = false,
    this.progress = 0,
    this.subtitleOverride,
  });

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  // unicode: true evita que Dart trate los emojis suplementarios como pares de
  // surrogates UTF-16 sueltos (lo que antes partía '🎮' dejando un rombo '').
  static final _emojiPrefixRe = RegExp(
    // ignore: valid_regexps
    r'^[\p{Extended_Pictographic}\p{Emoji_Presentation}\uFE0E\uFE0F\u200D]+\s*',
    unicode: true,
  );
  bool _pressed = false;

  /// Activado manteniendo pulsado en el teléfono (en TV manda el foco del
  /// mando, que ya llega por [_pressed]).
  bool _liveHold = false;

  bool get _hasGenuineRating {
    final r = widget.item.rating.trim();
    if (r.isEmpty || r == '0.0' || r == '0') return false;
    if (widget.item.provider == 'pelisflix' && r == '8.5') return false;
    if (widget.item.provider == 'jkanime' && r == '8.8') return false;
    final val = double.tryParse(r);
    return val != null && val > 0 && val <= 10;
  }

  String _cleanSubtitle() {
    if (widget.subtitleOverride != null &&
        widget.subtitleOverride!.isNotEmpty) {
      return widget.subtitleOverride!;
    }
    final item = widget.item;
    final cleanGenre =
        item.genre.replaceAll(_emojiPrefixRe, '').split('·').first.trim();
    final audio = item.audioTag;
    final parts = <String>[];
    if (item.year.isNotEmpty) {
      parts.add(item.year);
    } else if (cleanGenre.isNotEmpty) {
      parts.add(cleanGenre);
    }
    if (audio.isNotEmpty) {
      parts.add(audio);
    } else if (item.year.isNotEmpty && cleanGenre.isNotEmpty) {
      parts.add(cleanGenre);
    }
    return parts.join(' · ');
  }

  Widget _buildColumn(
    BuildContext context,
    Color accent,
    Color titleColor,
    Color subColor,
    String sub, {
    required bool useExpanded,
  }) {
    final posterBox = _buildPosterArtwork(context, accent);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: useExpanded ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (useExpanded)
          Expanded(child: posterBox)
        else if (widget.height != null)
          SizedBox(
            height: widget.height,
            width: double.infinity,
            child: posterBox,
          )
        else
          AspectRatio(aspectRatio: 2 / 3, child: posterBox),
        const SizedBox(height: 7),
        Text(
          widget.item.title,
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
          sub.isNotEmpty ? sub : (widget.item.isSeries ? 'Serie' : 'Película'),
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
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final titleColor = AppColors.contentHeadingFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final sub = _cleanSubtitle();

    // Ruta rápida sin LayoutBuilder para el 99% de los casos (GridView y ContentRail)
    Widget body;
    if (widget.expandInGrid) {
      body = _buildColumn(
        context,
        accent,
        titleColor,
        subColor,
        sub,
        useExpanded: true,
      );
    } else if (widget.height != null) {
      body = _buildColumn(
        context,
        accent,
        titleColor,
        subColor,
        sub,
        useExpanded: false,
      );
    } else {
      body = LayoutBuilder(
        builder: (context, constraints) {
          final hasBoundedHeight =
              constraints.hasBoundedHeight && constraints.maxHeight.isFinite;
          return _buildColumn(
            context,
            accent,
            titleColor,
            subColor,
            sub,
            useExpanded: hasBoundedHeight,
          );
        },
      );
    }

    final posterRadius = AppColors.posterRadiusFor(context);
    return RepaintBoundary(
      child: TvFocusable(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(posterRadius),
        focusScale: 1.045,
        pressScale: 0.96,
        showFocusBorder: false,
        onLongPress: () {
          if (!_liveHold) setState(() => _liveHold = true);
        },
        onFocusChange: (hasFocus) {
          if (_pressed != hasFocus) {
            setState(() => _pressed = hasFocus);
          }
          if (!hasFocus && _liveHold) {
            // Al salir de foco se apaga la rotación: sólo anima lo enfocado.
            setState(() => _liveHold = false);
          }
        },
        child: widget.width != null
            ? SizedBox(width: widget.width, child: body)
            : body,
      ),
    );
  }

  Widget _buildPosterArtwork(BuildContext context, Color accent) {
    final item = widget.item;
    final cardSurface = AppColors.elevatedSurfaceFor(context);
    final canvasAccent = DynamicPosterCanvas.accentForTitle(item.title);
    final totalSeasons = item.seasons.length;
    final isTv = TvModeService.instance.isTv;
    final placeholderCanvas =
        isTv ? ColoredBox(color: cardSurface) : _buildPlaceholder(context);
    final errorCanvas = _buildPlaceholder(context);

    // Canvas en vivo (v3.3.18): en TV al enfocar la tarjeta, en el teléfono
    // manteniendo pulsado. Sin stills reales => se queda la carátula de siempre.
    final live = (_pressed || _liveHold) && item.highlightStills.length >= 2;
    final radius = BorderRadius.circular(AppColors.posterRadiusFor(context));

    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
          color: _pressed ? accent : AppColors.cardBorderFor(context),
          width: _pressed ? 2.6 : 0.75,
        ),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          color: cardSurface,
          // En Smart TV / TV Box 2 GB (Mali-G31) omitimos BoxShadow con
          // BlurStyle.outer: el borde sólido de 2.6px da foco nítido sin
          // pases gaussianos fuera de pantalla en cada pulsación del D-pad.
          boxShadow: isTv
              ? null
              : [
                  if (_pressed)
                    BoxShadow(
                      color: accent.withValues(alpha: 0.32),
                      blurRadius: 14,
                      spreadRadius: 0,
                      blurStyle: BlurStyle.outer,
                    )
                  else
                    BoxShadow(
                      color: canvasAccent.withValues(alpha: 0.12),
                      blurRadius: 8,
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
              if (live)
                LiveCanvasPreview(
                  title: item.title,
                  posterUrl: item.poster,
                  backdropUrl: item.backdrop,
                  stills: item.highlightStills,
                  // v3.3.20 — Cesar frena la rotación: los stills son `w300` y a
                  // este tamaño se ven borrosos. Queda el lienzo base estático
                  // (póster `poster`, nitidez nativa) con su velo de vidrio.
                  active: false,
                  // El velo de vidrio de la tarjeta va encima: que no lo pinte dos.
                  showOverlay: false,
                  radius: appArtworkRadius - 0.5,
                )
              else
                FastArtwork(
                  url: item.poster,
                  tier: ArtworkTier.poster,
                  // En TV 1080p (960dp a 2x) cada tarjeta mide ~270px físicos:
                  // 280px ahorra ~55% de VRAM y decode frente a 420px en TV Box 2 GB
                  // manteniendo nitidez 1:1 en pantalla.
                  cacheWidth: isTv ? 280 : 340,
                  fit: BoxFit.cover,
                  placeholder: placeholderCanvas,
                  errorWidget: errorCanvas,
                ),

              // Sutil degradado para legibilidad (versión ligera 2-stop en TV)
              if (isTv)
                const Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 46,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0x99000000)],
                      ),
                    ),
                  ),
                )
              else ...[
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0x38000000),
                          Color(0x00000000),
                          Color(0x00000000),
                          Color(0x8C000000),
                        ],
                        stops: [0.0, 0.22, 0.72, 1.0],
                      ),
                    ),
                  ),
                ),
                // Acabado de canvas dinámico en móvil (omitido en TV GPU-Lite para 60 FPS)
                Positioned.fill(
                  child: PosterCanvasGlassOverlay(
                    accent: canvasAccent,
                    highlighted: _pressed,
                  ),
                ),
              ],

              // Rating real en vidrio sobrio (solo si proviene de TMDB/fuente real)
              if (_hasGenuineRating)
                Positioned(
                  top: 6,
                  left: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xAD000000),
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: const Color(0x24FFFFFF),
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.star_rounded,
                          size: 10.5,
                          color: AppColors.ratingGold,
                        ),
                        const SizedBox(width: 2.5),
                        Text(
                          item.rating,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            height: 1.0,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // Indicador de emisión activa (animes/series con temporada en curso)
              if (item.isAiring)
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
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: Color(0xFF34D399),
                            shape: BoxShape.circle,
                          ),
                          child: SizedBox(width: 5, height: 5),
                        ),
                        SizedBox(width: 3.5),
                        Text(
                          'EMISIÓN',
                          style: TextStyle(
                            color: Color(0xFFECFDF5),
                            fontSize: 7.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.4,
                            height: 1.0,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // Etiqueta minimalista de tipo para Anime en resultados mixtos
              if (item.isAnime)
                Positioned(
                  bottom: 7,
                  left: 7,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xB8000000),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: const Color(0x29FFFFFF),
                        width: 0.6,
                      ),
                    ),
                    child: const Text(
                      'ANIME',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 8,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                ),

              // Etiqueta de temporadas agrupadas en esquina inferior derecha
              if (totalSeasons > 1)
                Positioned(
                  bottom: 7,
                  right: 7,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xC2000000),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: canvasAccent.withValues(alpha: 0.55),
                        width: 0.7,
                      ),
                    ),
                    child: Text(
                      '$totalSeasons Temp.',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 8,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ),

              // Indicador de reproducción al presionar
              if (_pressed)
                Container(
                  color: const Color(0x52000000),
                  alignment: Alignment.center,
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.playbackPrimaryBackground,
                    ),
                    child: const Icon(
                      Icons.play_arrow_rounded,
                      color: AppColors.playbackPrimaryForeground,
                      size: 24,
                    ),
                  ),
                ),

              // Barra de progreso "Seguir viendo"
              if (widget.progress > 0)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 3,
                  child: ColoredBox(
                    color: Colors.black54,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: widget.progress.clamp(0.0, 1.0),
                        child: ColoredBox(color: accent),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPlaceholder(BuildContext context) {
    // T3 (v3.3.16): canvas dinámico determinista en vez del placeholder plano.
    return DynamicPosterCanvas(
      title: widget.item.title,
      subtitle: _cleanSubtitle(),
    );
  }
}
