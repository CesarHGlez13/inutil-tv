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
                        if (_titleLogoUrl != null && _titleLogoUrl!.isNotEmpty) ...[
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
                            if (item.year.isNotEmpty)
                              _tvMetaBadge(item.year),
                            if (item.duration.isNotEmpty)
                              _tvMetaBadge(item.duration),
                            if (item.isSeries && _episodes.isNotEmpty)
                              _tvMetaBadge('${_episodes.length} episodios'),
                            if (item.genre.isNotEmpty)
                              Text(
                                item.genre.replaceAll(
                                    RegExp(r'^[🎬📺⚡🔥🎞️✨🧸]+\s*'), ''),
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

                        // Fila de botones de acción TV (Enfocables con control remoto D-pad)
                        Row(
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
                                    duration:
                                        const Duration(milliseconds: 150),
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
                                      canResume
                                          ? (item.isSeries
                                              ? 'Continuar T${saved!.seasonNumber} · E${saved.episodeNumber}'
                                              : 'Continuar viendo')
                                          : (item.isSeries
                                              ? 'Comenzar a ver E1'
                                              : 'Reproducir ahora'),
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
                            const SizedBox(width: 14),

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
                            const SizedBox(width: 12),
                            // Botón Terciario TV: Sala de Cine (Watch Party)
                            TvFocusable(
                              ensureVisible: false,
                              onTap: () => WatchPartySheet.show(
                                context,
                                initialItem: item,
                                initialEpisode:
                                    _episodes.isNotEmpty ? _episodes.first : null,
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
                            const SizedBox(width: 12),
                            // Botón Tráiler oficial TMDB/YouTube en Smart TV
                            TvFocusable(
                              ensureVisible: false,
                              descendantsAreFocusable: false,
                              descendantsAreTraversable: false,
                              onTap: () async {
                                final ok = await TrailerService.instance
                                    .openTrailer(item);
                                if (!ok && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'No se pudo abrir el tráiler en YouTube',
                                      ),
                                      duration: Duration(seconds: 2),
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
                                      Icons.ondemand_video_rounded,
                                      color: Colors.white,
                                      size: 18,
                                    ),
                                    SizedBox(width: 6),
                                    Text(
                                      'Tráiler',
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
                            final label = _item.seasonLabelFor(s) ?? 'Temporada $s';
                            return TvFocusable(
                              onTap: () => _applyState(() {
                                _selectedSeason = s;
                                _episodeChunkIndex = 0;
                              }),
                              borderRadius: BorderRadius.circular(20),
                              margin: const EdgeInsets.only(right: 10),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: active
                                      ? brandAccent
                                      : Colors.white.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: active
                                        ? brandAccent
                                        : Colors.white24,
                                    width: 1.2,
                                  ),
                                ),
                                child: Text(
                                  label,
                                  style: TextStyle(
                                    color: active ? Colors.black : Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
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
                            final start = idx * _VodDetailModalState._pageChunk + 1;
                            final end = ((idx + 1) * _VodDetailModalState._pageChunk)
                                .clamp(1, seasonEpisodes.length);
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
                                    color: active
                                        ? brandAccent
                                        : Colors.white12,
                                  ),
                                ),
                                child: Text(
                                  'Ep. $start–$end',
                                  style: TextStyle(
                                    color: active
                                        ? Colors.black
                                        : Colors.white70,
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
                  ],

                  // Sección de Títulos Similares para TV
                  if (widget.recommendations.isNotEmpty) ...[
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
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        itemCount: widget.recommendations.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 18),
                        itemBuilder: (_, idx) {
                          final sim = widget.recommendations[idx];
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
                  color: focused ? brandAccent : Colors.white.withValues(alpha: 0.14),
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
                            : (_item.backdrop.isNotEmpty || _item.poster.isNotEmpty)
                                ? FastArtwork(
                                    url: _item.backdrop.isNotEmpty
                                        ? _item.backdrop
                                        : _item.poster,
                                    tier: ArtworkTier.thumbnail,
                                    cacheWidth: 400,
                                    fit: BoxFit.cover,
                                    errorWidget: ColoredBox(
                                      color: Colors.white.withValues(alpha: 0.08),
                                    ),
                                  )
                                : ColoredBox(
                                    color: Colors.white.withValues(alpha: 0.08),
                                  ),
                        ColoredBox(
                          color: Colors.black.withValues(alpha: focused ? 0.25 : 0.35),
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
            // Título de capítulo
            Text(
              'E${ep.episodeNumber} · ${ep.title}',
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
