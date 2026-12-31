part of 'vod_detail_modal.dart';

extension _VodDetailTvLayout on _VodDetailModalState {
  /// Layout cinematográfico inmersivo 10-foot para Smart TV / Android TV
  /// estilo Crunchyroll 2026: Pantalla completa panorámica, fondo con degradado
  /// de alto contraste a la izquierda, carrusel horizontal de episodios 16:9 y
  /// navegación 100% optimizada para control remoto D-pad.
  Widget _buildTvLayout(
    BuildContext context, {
    required VodItem item,
    required String image,
    required Color sheetBg,
    required Color surface,
    required Color border,
    required Color headingColor,
    required Color subColor,
    required Color accent,
    required Color onAccent,
    required bool hasRealRating,
    required bool inMyList,
    required WatchProgress? saved,
    required bool canResume,
    required OfflineDownloadItem? movieDl,
    required List<int> seasons,
    required List<VodEpisode> seasonEpisodes,
    required int totalChunks,
    required int safeChunk,
    required List<VodEpisode> visibleEpisodes,
  }) {
    final size = MediaQuery.sizeOf(context);
    final brandAccent = accent;

    return Scaffold(
      backgroundColor: sheetBg,
      body: Stack(
        children: [
          // 1. Imagen Backdrop en pantalla completa hacia la derecha
          Positioned(
            top: 0,
            right: 0,
            bottom: 0,
            width: size.width * 0.72,
            child: _revealed(
              context,
              image.isNotEmpty
                  ? FastArtwork(
                      url: image,
                      tier: ArtworkTier.backdrop,
                      cacheWidth: 1280,
                      fit: BoxFit.cover,
                      errorWidget: ColoredBox(color: sheetBg),
                    )
                  : ColoredBox(color: sheetBg),
            ),
          ),

          // 2. Viñeta degradada horizontal (Izquierda a Derecha)
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    sheetBg,
                    sheetBg,
                    sheetBg.withValues(alpha: 0.96),
                    sheetBg.withValues(alpha: 0.75),
                    sheetBg.withValues(alpha: 0.25),
                    Colors.transparent,
                  ],
                  stops: const [0.0, 0.30, 0.45, 0.62, 0.80, 1.0],
                ),
              ),
            ),
          ),

          // 3. Viñeta degradada inferior (Abajo a Arriba)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 380,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    sheetBg.withValues(alpha: 0.65),
                    sheetBg.withValues(alpha: 0.95),
                    sheetBg,
                  ],
                  stops: const [0.0, 0.40, 0.75, 1.0],
                ),
              ),
            ),
          ),

          // 4. Viñeta superior para la barra de navegación
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 90,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.65),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          // 5. Contenido interactivo desplazable (10-foot UI para Smart TV)
          Positioned.fill(
            child: SingleChildScrollView(
              controller: _tvScrollController,
              padding: const EdgeInsets.symmetric(horizontal: 48, vertical: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Barra de navegación superior TV
                  Row(
                    children: [
                      TvFocusable(
                        ensureVisible: false,
                        onTap: () => Navigator.of(context).pop(),
                        borderRadius: BorderRadius.circular(24),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.2),
                              width: 0.8,
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.arrow_back_rounded,
                                color: Colors.white,
                                size: 20,
                              ),
                              SizedBox(width: 8),
                              Text(
                                'Volver',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Text(
                        item.isAnime
                            ? 'ANIME'
                            : (item.isSeries ? 'SERIE' : 'PELÍCULA'),
                        style: TextStyle(
                          color: brandAccent,
                          fontWeight: FontWeight.w900,
                          fontSize: 13,
                          letterSpacing: 1.5,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Columna izquierda de Hero Info (máximo 60% del ancho)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (size.width * 0.60).clamp(480.0, 850.0),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Título principal en estilo display o Logo PNG Crunchyroll (v3.3.28)
                        if (_titleLogoUrl != null &&
                            _titleLogoUrl!.isNotEmpty) ...[
                          ConstrainedBox(
                            constraints: const BoxConstraints(
                              maxHeight: 70,
                              maxWidth: 360,
                            ),
                            child: FastArtwork(
                              url: _titleLogoUrl!,
                              tier: ArtworkTier.poster,
                              fit: BoxFit.contain,
                              alignment: Alignment.centerLeft,
                              errorWidget: Text(
                                item.title,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 30,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.8,
                                  height: 1.15,
                                  shadows: [
                                    Shadow(
                                      blurRadius: 24,
                                      color: Colors.black87,
                                      offset: Offset(0, 3),
                                    ),
                                    Shadow(
                                      blurRadius: 10,
                                      color: Colors.black54,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ] else ...[
                          Text(
                            item.title,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 30,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.8,
                              height: 1.15,
                              shadows: [
                                Shadow(
                                  blurRadius: 24,
                                  color: Colors.black87,
                                  offset: Offset(0, 3),
                                ),
                                Shadow(
                                  blurRadius: 10,
                                  color: Colors.black54,
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),

                        // Badges y metadatos TV
                        Wrap(
                          spacing: 10,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: brandAccent,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                item.isAnime
                                    ? 'SUB | DUB'
                                    : (item.isSeries ? 'SERIE' : 'HD'),
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            if (item.isAiring)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xE0062E22),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: const Color(0xCC10B981),
                                    width: 0.9,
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
                                      child: SizedBox(width: 7, height: 7),
                                    ),
                                    SizedBox(width: 6),
                                    Text(
                                      'EN EMISIÓN',
                                      style: TextStyle(
                                        color: Color(0xFFECFDF5),
                                        fontWeight: FontWeight.w900,
                                        fontSize: 11.5,
                                        letterSpacing: 0.6,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            if (_credits?.hasRecentEpisode == true)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: brandAccent.withValues(alpha: 0.22),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: brandAccent,
                                    width: 0.9,
                                  ),
                                ),
                                child: const Text(
                                  'NUEVO EPISODIO',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 11.5,
                                    letterSpacing: 0.6,
                                  ),
                                ),
                              ),
                            if (hasRealRating) ...[
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.star_rounded,
                                    color: Color(0xFFFFB800),
                                    size: 22,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '${item.rating} / 10',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 14,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                            if (item.year.isNotEmpty) _tvMetaBadge(item.year),
                            if (item.duration.isNotEmpty)
                              _tvMetaBadge(item.duration),
                            if (item.isSeries && _episodes.isNotEmpty)
                              _tvMetaBadge('${_episodes.length} episodios'),
                            if (item.genre.isNotEmpty)
                              Text(
                                item.genre.replaceAll(
                                  RegExp(
                                    // ignore: valid_regexps
                                    r'^[\p{Extended_Pictographic}\p{Emoji_Presentation}\uFE0E\uFE0F\u200D]+\s*',
                                    unicode: true,
                                  ),
                                  '',
                                ),
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.72),
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13.5,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 8),

                        // Sinopsis legible para TV
                        Text(
                          item.overview.isNotEmpty
                              ? item.overview
                              : 'Título disponible en alta definición con cambio automático de servidor en Inutix TV.',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.86),
                            fontSize: 13.5,
                            height: 1.35,
                            shadows: const [
                              Shadow(
                                blurRadius: 10,
                                color: Colors.black87,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        // Fila de botones de acción TV (Enfocables con control remoto D-pad;
                        // Wrap evita overflow horizontal +31px en TV Box 720p/1080p)
                        Wrap(
                          spacing: 12,
                          runSpacing: 10,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            // Botón Primario: REPRODUCIR (Autofocus: true, ensureVisible: false para no desplazar ni ocultar el logo)
                            TvFocusable(
                              autofocus: true,
                              ensureVisible: false,
                              onFocusChange: (focused) {
                                if (focused &&
                                    _tvScrollController.hasClients &&
                                    _tvScrollController.offset > 0) {
                                  _tvScrollController.animateTo(
                                    0.0,
                                    duration: const Duration(milliseconds: 150),
                                    curve: Curves.easeOutCubic,
                                  );
                                }
                              },
                              onTap: _playMainAction,
                              borderRadius: BorderRadius.circular(24),
                              focusScale: 1.05,
                              focusColor: accent,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.playbackPrimaryBackground,
                                  borderRadius: BorderRadius.circular(24),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      TvRemoteService.instance.playOnTv
                                          ? Icons.cast_connected_rounded
                                          : Icons.play_arrow_rounded,
                                      color:
                                          AppColors.playbackPrimaryForeground,
                                      size: 22,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      _mainActionButtonLabel(
                                        item,
                                        saved,
                                        canResume,
                                      ),
                                      style: const TextStyle(
                                        color:
                                            AppColors.playbackPrimaryForeground,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),

                            // Botón Secundario: Mi Lista
                            TvFocusable(
                              ensureVisible: false,
                              onTap: () async {
                                final added = await _myList.toggle(item);
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        added
                                            ? 'Agregado a Mi Lista'
                                            : 'Quitado de Mi Lista',
                                      ),
                                      duration: const Duration(seconds: 1),
                                    ),
                                  );
                                }
                              },
                              borderRadius: BorderRadius.circular(24),
                              focusScale: 1.05,
                              focusColor: accent,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: inMyList
                                      ? Colors.white.withValues(alpha: 0.22)
                                      : Colors.white.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(
                                    color: inMyList
                                        ? Colors.white.withValues(alpha: 0.35)
                                        : Colors.white.withValues(alpha: 0.2),
                                    width: 0.8,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      inMyList
                                          ? Icons.bookmark_added_rounded
                                          : Icons.bookmark_add_outlined,
                                      color: Colors.white,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      inMyList ? 'En Mi Lista' : 'Mi Lista',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            // Botón Terciario TV: Sala de Cine (Watch Party)
                            if (AppRemoteConfigService
                                .instance.featureFlags.liveRoomsEnabled)
                              TvFocusable(
                              ensureVisible: false,
                              onTap: () => WatchPartySheet.show(
                                context,
                                initialItem: item,
                                initialEpisode: _episodes.isNotEmpty
                                    ? _episodes.first
                                    : null,
                              ),
                              borderRadius: BorderRadius.circular(24),
                              focusScale: 1.05,
                              focusColor: accent,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.2),
                                    width: 0.8,
                                  ),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.groups_rounded,
                                      color: Colors.white,
                                      size: 18,
                                    ),
                                    SizedBox(width: 6),
                                    Text(
                                      'Sala de Cine',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            // Botón Tráiler oficial in-app (1080p sin anuncios) en Smart TV
                            TvFocusable(
                              ensureVisible: false,
                              descendantsAreFocusable: false,
                              descendantsAreTraversable: false,
                              onTap: () => _playTrailerInApp(context, item),
                              borderRadius: BorderRadius.circular(24),
                              focusScale: 1.05,
                              focusColor: accent,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.2),
                                    width: 0.8,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      _loadingTrailer
                                          ? Icons.hourglass_top_rounded
                                          : Icons.ondemand_video_rounded,
                                      color: Colors.white,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      _loadingTrailer
                                          ? 'Cargando...'
                                          : 'Tráiler',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            // Valoración explícita 👍 / 👎 en Smart TV
                            TvFocusable(
                              ensureVisible: false,
                              onTap: () => TvTasteProfileService.instance
                                  .toggleExplicitFeedback(item, liked: true),
                              borderRadius: BorderRadius.circular(24),
                              focusScale: 1.05,
                              focusColor: accent,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 13,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: TvTasteProfileService.instance
                                          .isLiked(item.id)
                                      ? accent.withValues(alpha: 0.28)
                                      : Colors.white.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(
                                    color: TvTasteProfileService.instance
                                            .isLiked(item.id)
                                        ? accent
                                        : Colors.white.withValues(alpha: 0.2),
                                    width: 0.8,
                                  ),
                                ),
                                child: Icon(
                                  TvTasteProfileService.instance
                                          .isLiked(item.id)
                                      ? Icons.thumb_up_rounded
                                      : Icons.thumb_up_outlined,
                                  color: Colors.white,
                                  size: 18,
                                ),
                              ),
                            ),
                            TvFocusable(
                              ensureVisible: false,
                              onTap: () => TvTasteProfileService.instance
                                  .toggleExplicitFeedback(item, liked: false),
                              borderRadius: BorderRadius.circular(24),
                              focusScale: 1.05,
                              focusColor: accent,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 13,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: TvTasteProfileService.instance
                                          .isDisliked(item.id)
                                      ? const Color(0xFFEF4444)
                                          .withValues(alpha: 0.28)
                                      : Colors.white.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(
                                    color: TvTasteProfileService.instance
                                            .isDisliked(item.id)
                                        ? const Color(0xFFEF4444)
                                        : Colors.white.withValues(alpha: 0.2),
                                    width: 0.8,
                                  ),
                                ),
                                child: Icon(
                                  TvTasteProfileService.instance
                                          .isDisliked(item.id)
                                      ? Icons.thumb_down_rounded
                                      : Icons.thumb_down_outlined,
                                  color: Colors.white,
                                  size: 18,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  // Sección de Episodios para TV (Carrusel horizontal 16:9)
                  if (item.isSeries) ...[
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        const Text(
                          'Episodios',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(width: 14),
                        if (_loadingEpisodes)
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              color: brandAccent,
                              strokeWidth: 2,
                            ),
                          ),
                        const Spacer(),
                        if (seasonEpisodes.length > 1)
                          TvFocusable(
                            key: const ValueKey('tv-sort-episodes-btn'),
                            onTap: () => _applyState(() {
                              _newestEpisodesFirst = !_newestEpisodesFirst;
                              _episodeChunkIndex = 0;
                            }),
                            borderRadius: BorderRadius.circular(20),
                            focusColor: brandAccent,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: _newestEpisodesFirst
                                    ? brandAccent.withValues(alpha: 0.22)
                                    : Colors.white.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: _newestEpisodesFirst
                                      ? brandAccent
                                      : Colors.white24,
                                  width: 0.9,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _newestEpisodesFirst
                                        ? Icons.south_rounded
                                        : Icons.swap_vert_rounded,
                                    color: _newestEpisodesFirst
                                        ? brandAccent
                                        : Colors.white,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    _newestEpisodesFirst
                                        ? 'Recientes primero'
                                        : 'Orden: 1 → ${seasonEpisodes.length}',
                                    style: TextStyle(
                                      color: _newestEpisodesFirst
                                          ? brandAccent
                                          : Colors.white,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (!TvModeService.of(context) &&
                            seasonEpisodes.isNotEmpty)
                          TvFocusable(
                            onTap: () => _showBatchDownloadSheet(
                              context,
                              seasonEpisodes,
                            ),
                            borderRadius: BorderRadius.circular(24),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.2),
                                  width: 0.8,
                                ),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.download_rounded,
                                    color: Colors.white,
                                    size: 16,
                                  ),
                                  SizedBox(width: 6),
                                  Text(
                                    'Descargar Temporada',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),

                    // Selector de Temporadas horizontal con D-pad
                    if (seasons.length > 1) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 54,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          clipBehavior: Clip.none,
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: seasons.length,
                          itemBuilder: (_, idx) {
                            final s = seasons[idx];
                            final active = s == _selectedSeason;
                            final sCount = _episodeCountForSeason(s);
                            final airingSeason = _isSeasonAiring(s);
                            final rawLabel = _item.seasonLabelFor(s);
                            String baseLabel = 'Temporada $s';
                            if (rawLabel != null && rawLabel.isNotEmpty) {
                              // Quitar prefijo repetido del título del anime
                              // ("Black Clover 2nd Season" -> "Temporada 2",
                              //  "Jujutsu Kaisen: Shimetsu Kaiyuu" -> "T3 · Shimetsu Kaiyuu")
                              final stripped = rawLabel
                                  .replaceFirst(
                                    RegExp(
                                      '^${RegExp.escape(_item.title)}\\s*[:\\-–—]?\\s*',
                                      caseSensitive: false,
                                    ),
                                    '',
                                  )
                                  .replaceAll(
                                    RegExp(r'^\(TV\)$', caseSensitive: false),
                                    '',
                                  )
                                  .trim();
                              final isGenericOrdinal = stripped.isEmpty ||
                                  RegExp(
                                    r'^(?:\d+(?:st|nd|rd|th)\s+season|season\s+\d+|temporada\s+\d+)$',
                                    caseSensitive: false,
                                  ).hasMatch(stripped);
                              baseLabel = isGenericOrdinal
                                  ? 'Temporada $s'
                                  : 'T$s · $stripped';
                            }
                            final label =
                                sCount > 0 ? '$baseLabel · $sCount' : baseLabel;
                            return TvFocusable(
                              onTap: () => _applyState(() {
                                _selectedSeason = s;
                                _episodeChunkIndex = 0;
                              }),
                              borderRadius: BorderRadius.circular(20),
                              margin: const EdgeInsets.only(right: 10),
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 280),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                  ),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: active
                                        ? brandAccent
                                        : Colors.white.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color:
                                          active ? brandAccent : Colors.white24,
                                      width: 1.2,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: active
                                                ? Colors.black
                                                : Colors.white,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      if (airingSeason) ...[
                                        const SizedBox(width: 7),
                                        const DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: Color(0xFF34D399),
                                            shape: BoxShape.circle,
                                          ),
                                          child: SizedBox(width: 7, height: 7),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],

                    // Paginación si hay más de 50 episodios
                    if (totalChunks > 1) ...[
                      const SizedBox(height: 6),
                      SizedBox(
                        height: 48,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          clipBehavior: Clip.none,
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: totalChunks,
                          itemBuilder: (_, idx) {
                            final slice = seasonEpisodes
                                .skip(idx * _VodDetailModalState._pageChunk)
                                .take(_VodDetailModalState._pageChunk);
                            final firstNum = slice.isNotEmpty
                                ? slice.first.episodeNumber
                                : (idx * _VodDetailModalState._pageChunk + 1);
                            final lastNum = slice.isNotEmpty
                                ? slice.last.episodeNumber
                                : (((idx + 1) * _VodDetailModalState._pageChunk)
                                    .clamp(1, seasonEpisodes.length));
                            final active = idx == safeChunk;
                            return TvFocusable(
                              onTap: () =>
                                  _applyState(() => _episodeChunkIndex = idx),
                              borderRadius: BorderRadius.circular(18),
                              margin: const EdgeInsets.only(right: 8),
                              child: Container(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 14),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: active
                                      ? brandAccent
                                      : Colors.white.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(18),
                                  border: Border.all(
                                    color:
                                        active ? brandAccent : Colors.white12,
                                  ),
                                ),
                                child: Text(
                                  firstNum <= lastNum
                                      ? 'Ep. $firstNum–$lastNum'
                                      : 'Ep. $firstNum→$lastNum',
                                  style: TextStyle(
                                    color:
                                        active ? Colors.black : Colors.white70,
                                    fontSize: 12,
                                    fontWeight: active
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),

                    // Carrusel de Episodios horizontal 16:9
                    if (visibleEpisodes.isEmpty && !_loadingEpisodes)
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: const Text(
                          'Pulsa "Reproducir ahora" arriba para iniciar desde el Episodio 1.',
                          style: TextStyle(color: Colors.white70, fontSize: 14),
                        ),
                      )
                    else
                      SizedBox(
                        height: 218,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          clipBehavior: Clip.none,
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          itemCount: visibleEpisodes.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 18),
                          itemBuilder: (context, idx) {
                            final ep = visibleEpisodes[idx];
                            return _buildTvEpisodeCard(
                              context,
                              ep,
                              _episodes.indexOf(ep),
                              saved,
                            );
                          },
                        ),
                      ),
                    for (final bridge in FranchiseContinuityService
                        .bridgeEntriesForSeason(
                      _sagaEntries,
                      _selectedSeason,
                      maxSeason: _seasons.isNotEmpty ? _seasons.last : null,
                    ))
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: _buildSeasonBridgeCard(
                          context,
                          bridge,
                          accent: brandAccent,
                          surface: Colors.white.withValues(alpha: 0.07),
                          border: Colors.white12,
                          headingColor: Colors.white,
                          subColor: Colors.white70,
                        ),
                      ),
                  ],

                  // Sección de Películas y Continuidad de la Saga para Smart TV
                  if (_sagaEntries.isNotEmpty)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 30),
                        Text(
                          _item.isSeries
                              ? 'Películas y continuidad de la saga'
                              : 'Serie y saga completa',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _item.isSeries
                              ? 'Orden recomendado entre temporadas y películas'
                              : 'Explora la serie principal y películas de esta historia',
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 296,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            clipBehavior: Clip.none,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            itemCount: _sagaEntries.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(width: 18),
                            itemBuilder: (_, idx) {
                              final entry = _sagaEntries[idx];
                              final maxSeason =
                                  _item.isSeries && _seasons.isNotEmpty
                                      ? _seasons.last
                                      : null;
                              final badgeLabel = entry.effectiveBadgeText(
                                maxSeason: maxSeason,
                              );
                              final watched = _history
                                      .progressForItem(entry.item)
                                      ?.finished ==
                                  true;
                              final badgeBg = _continuityBadgeColor(
                                entry.role,
                                brandAccent,
                              );
                              final badgeFg = badgeBg.computeLuminance() > 0.55
                                  ? Colors.black
                                  : Colors.white;
                              return SizedBox(
                                width: 162,
                                child: TvFocusable(
                                  borderRadius: BorderRadius.circular(14),
                                  focusScale: 1.06,
                                  focusColor: brandAccent,
                                  onTap: () =>
                                      _openSagaEntry(context, entry.item),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(12),
                                        child: SizedBox(
                                          width: 162,
                                          height: 214,
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              if (entry.item.poster.isNotEmpty)
                                                FastArtwork(
                                                  url: entry.item.poster,
                                                  tier: ArtworkTier.poster,
                                                  fit: BoxFit.cover,
                                                )
                                              else
                                                const ColoredBox(
                                                  color: Color(0xFF181C24),
                                                  child: Icon(
                                                    Icons.local_movies_rounded,
                                                    color: Colors.white38,
                                                    size: 36,
                                                  ),
                                                ),
                                              const Positioned.fill(
                                                child: DecoratedBox(
                                                  decoration: BoxDecoration(
                                                    gradient: LinearGradient(
                                                      begin:
                                                          Alignment.topCenter,
                                                      end: Alignment
                                                          .bottomCenter,
                                                      stops: [0.0, 0.55, 1.0],
                                                      colors: [
                                                        Color(0x55000000),
                                                        Colors.transparent,
                                                        Color(0xBD000000),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              if (watched)
                                                Positioned(
                                                  top: 7,
                                                  right: 7,
                                                  child: Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 7,
                                                      vertical: 2.5,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: const Color(
                                                        0xFF10B981,
                                                      ),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                        6,
                                                      ),
                                                    ),
                                                    child: const Text(
                                                      '✓ Vista',
                                                      style: TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.w800,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              Positioned(
                                                left: 7,
                                                right: 7,
                                                bottom: 7,
                                                child: Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 8,
                                                    vertical: 4,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: badgeBg.withValues(
                                                      alpha: 0.94,
                                                    ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      7,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    badgeLabel,
                                                    maxLines: 2,
                                                    softWrap: true,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    textAlign: TextAlign.center,
                                                    style: TextStyle(
                                                      color: badgeFg,
                                                      fontSize: 10.8,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      height: 1.15,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 7),
                                      Text(
                                        entry.item.title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700,
                                          height: 1.18,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),

                  // Sección de Títulos Similares para TV (respetando Modo Niños)
                  if (widget.recommendations.isNotEmpty)
                    Builder(
                      builder: (context) {
                        final sagaKeys = <String>{
                          for (final e in _sagaEntries)
                            VodCatalogService.canonicalShowKey(e.item),
                        };
                        final visibleRecs = widget.recommendations
                            .where((v) {
                              if (ProfileService.instance.isKidsMode &&
                                  ProfileService.isExplicitAdult(v)) {
                                return false;
                              }
                              return !sagaKeys.contains(
                                VodCatalogService.canonicalShowKey(v),
                              );
                            })
                            .toList();
                        if (visibleRecs.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 32),
                            const Text(
                              'Títulos Similares',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 24,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              height: 262,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                clipBehavior: Clip.none,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 10),
                                itemCount: visibleRecs.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(width: 18),
                                itemBuilder: (_, idx) {
                                  final sim = visibleRecs[idx];
                                  return PosterCard(
                                    item: sim,
                                    width: 130,
                                    height: 195,
                                    onTap: () {
                                      Navigator.of(context).pop();
                                      widget.onSelectSimilar?.call(sim);
                                    },
                                  );
                                },
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  const SizedBox(height: 56),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tvMetaBadge(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white24, width: 0.8),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildTvEpisodeCard(
    BuildContext context,
    VodEpisode ep,
    int globalIndex,
    WatchProgress? saved,
  ) {
    final brandAccent = AppColors.accentFor(context);
    final watched = _history.isEpisodeWatched(
      _item.id,
      ep.seasonNumber,
      ep.episodeNumber,
    );
    final isCurrentEpisode = saved != null &&
        saved.seasonNumber == ep.seasonNumber &&
        saved.episodeNumber == ep.episodeNumber;
    final progress = (isCurrentEpisode && saved.durationSec > 0)
        ? (saved.positionSec / saved.durationSec).clamp(0.0, 1.0)
        : (watched ? 1.0 : 0.0);

    final thumbRadius = BorderRadius.circular(12);

    return SizedBox(
      width: 250,
      child: TvFocusable(
        borderRadius: thumbRadius,
        focusScale: 1.05,
        showFocusBorder: false,
        focusColor: brandAccent,
        onTap: () => _openPlayer(
          episode: ep,
          episodeList: _episodes,
          initialEpisodeIndex: globalIndex >= 0 ? globalIndex : 0,
        ),
        builder: (context, focused, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Miniatura 16:9 con anillo de foco limpio sólo alrededor del recuadro
            DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: thumbRadius,
                border: Border.all(
                  color: focused
                      ? brandAccent
                      : Colors.white.withValues(alpha: 0.14),
                  width: focused ? 2.8 : 0.8,
                ),
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: thumbRadius,
                  boxShadow: focused
                      ? [
                          BoxShadow(
                            color: brandAccent.withValues(alpha: 0.34),
                            blurRadius: 14,
                            spreadRadius: 0,
                            blurStyle: BlurStyle.outer,
                          ),
                        ]
                      : null,
                ),
                child: ClipRRect(
                  borderRadius: thumbRadius,
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        (ep.thumbnail.isNotEmpty)
                            ? FastArtwork(
                                url: ep.thumbnail,
                                tier: ArtworkTier.thumbnail,
                                cacheWidth: 400,
                                fit: BoxFit.cover,
                                errorWidget: ColoredBox(
                                  color: Colors.white.withValues(alpha: 0.08),
                                ),
                              )
                            : (_item.backdrop.isNotEmpty ||
                                    _item.poster.isNotEmpty)
                                ? FastArtwork(
                                    url: _item.backdrop.isNotEmpty
                                        ? _item.backdrop
                                        : _item.poster,
                                    tier: ArtworkTier.thumbnail,
                                    cacheWidth: 400,
                                    fit: BoxFit.cover,
                                    errorWidget: ColoredBox(
                                      color:
                                          Colors.white.withValues(alpha: 0.08),
                                    ),
                                  )
                                : ColoredBox(
                                    color: Colors.white.withValues(alpha: 0.08),
                                  ),
                        ColoredBox(
                          color: Colors.black
                              .withValues(alpha: focused ? 0.25 : 0.35),
                        ),
                        Positioned.fill(
                          child: Center(
                            child: Container(
                              width: 46,
                              height: 46,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.black.withValues(
                                  alpha: focused ? 0.56 : 0.42,
                                ),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Colors.black54,
                                    blurRadius: 10,
                                  ),
                                ],
                              ),
                              child: Icon(
                                watched
                                    ? Icons.check_circle_rounded
                                    : Icons.play_circle_fill_rounded,
                                color: watched
                                    ? const Color(0xFF18C75A)
                                    : Colors.white,
                                size: 38,
                              ),
                            ),
                          ),
                        ),
                        if (progress > 0.05)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            height: 4,
                            child: Container(
                              color: Colors.black54,
                              child: FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: progress,
                                child: Container(
                                  color: watched
                                      ? const Color(0xFF18C75A)
                                      : brandAccent,
                                ),
                              ),
                            ),
                          ),
                        if (_item.isAnime)
                          Positioned(
                            left: 6,
                            top: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: ep.provider == 'serieskao'
                                    ? const Color(0xCC1E293B)
                                    : const Color(0xD9062E22),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: ep.provider == 'serieskao'
                                      ? const Color(0x99FBBF24)
                                      : const Color(0xB310B981),
                                  width: 0.6,
                                ),
                              ),
                              child: Text(
                                ep.provider == 'serieskao'
                                    ? 'LAT · SUB'
                                    : 'SUB',
                                style: TextStyle(
                                  color: ep.provider == 'serieskao'
                                      ? const Color(0xFFFEF3C7)
                                      : const Color(0xFFECFDF5),
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                          ),
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black87,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              ep.duration.isNotEmpty ? ep.duration : 'HD',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            // Título de capítulo saneado (sin prefijos redundantes ni duplicados)
            Text(
              'E${ep.episodeNumber} · ${ep.displayTitle}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: focused
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.86),
                fontWeight: FontWeight.w700,
                fontSize: 13.5,
              ),
            ),
            if (watched)
              const Text(
                'Visto',
                style: TextStyle(
                  color: Color(0xFF18C75A),
                  fontWeight: FontWeight.w700,
                  fontSize: 11,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
