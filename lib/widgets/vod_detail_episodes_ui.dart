part of 'vod_detail_modal.dart';

extension _VodDetailEpisodesUi on _VodDetailModalState {
  Widget _buildCrunchyrollFloatingBar(
    BuildContext context,
    VodItem item,
    bool canResume,
    WatchProgress? saved,
    OfflineDownloadItem? movieDl,
    Color bg,
    bool inMyList,
  ) {
    final playOnTv = TvRemoteService.instance.playOnTv;

    String mainLabel;
    if (playOnTv) {
      mainLabel = canResume
          ? (item.isSeries
              ? 'Ver T${saved!.seasonNumber}·E${saved.episodeNumber} en TV'
              : 'Continuar en TV')
          : 'Reproducir en TV';
    } else {
      mainLabel = canResume
          ? (item.isSeries
              ? 'Continuar T${saved!.seasonNumber}·E${saved.episodeNumber}'
              : 'Continuar')
          : (movieDl?.isCompleted == true
              ? 'Ver sin conexión'
              : (item.isSeries ? 'Comenzar a ver E1' : 'Reproducir'));
    }

    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Container(
      padding: EdgeInsets.fromLTRB(16, 18, 16, 12 + bottomInset),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            bg,
            bg,
            bg.withValues(alpha: 0.94),
            bg.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.72, 0.88, 1.0],
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _playMainAction,
              icon: Icon(
                playOnTv
                    ? Icons.cast_connected_rounded
                    : Icons.play_arrow_rounded,
                color: playOnTv
                    ? Colors.white
                    : AppColors.playbackPrimaryForeground,
                size: 22,
              ),
              label: Text(
                mainLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: playOnTv
                      ? Colors.white
                      : AppColors.playbackPrimaryForeground,
                  fontWeight: FontWeight.w800,
                  fontSize: 14.5,
                  letterSpacing: 0.2,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: playOnTv
                    ? const Color(0xFF18C75A)
                    : AppColors.playbackPrimaryBackground,
                foregroundColor: playOnTv
                    ? Colors.white
                    : AppColors.playbackPrimaryForeground,
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(24),
                ),
                elevation: 4,
                shadowColor: Colors.black.withValues(alpha: 0.35),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: inMyList
                    ? Colors.white.withValues(alpha: 0.35)
                    : Colors.white.withValues(alpha: 0.2),
                width: 0.8,
              ),
              color: inMyList
                  ? Colors.white.withValues(alpha: 0.22)
                  : Colors.white.withValues(alpha: 0.12),
            ),
            child: IconButton(
              onPressed: () async {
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
              icon: Icon(
                inMyList
                    ? Icons.bookmark_added_rounded
                    : Icons.bookmark_add_outlined,
                color: Colors.white,
                size: 22,
              ),
              tooltip: inMyList ? 'En Mi Lista' : 'Guardar en Mi Lista',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCrunchyrollActionRow(
    BuildContext context,
    VodItem item,
    OfflineDownloadItem? movieDl,
    Color accent,
  ) {
    final brandAccent = accent;
    final inMyList = _myList.contains(item.id);
    final isSeries = item.isSeries;
    final seasonEpisodes = _episodesForCurrentSeason;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _crunchyrollActionItem(
            icon: inMyList
                ? Icons.bookmark_added_rounded
                : Icons.add_rounded,
            label: inMyList ? 'En Mi Lista' : 'Mi Lista',
            color: inMyList ? brandAccent : Colors.white,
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
          ),
          _crunchyrollActionItem(
            icon: TvRemoteService.instance.playOnTv
                ? Icons.cast_connected_rounded
                : Icons.cast_rounded,
            label: TvRemoteService.instance.playOnTv
                ? 'En TV'
                : 'Transmitir',
            color: TvRemoteService.instance.playOnTv
                ? const Color(0xFF18C75A)
                : Colors.white,
            onTap: () => TvRemoteSheet.show(context),
          ),
          if (isSeries)
            _crunchyrollActionItem(
              icon: Icons.download_rounded,
              label: 'Descargar',
              color: Colors.white,
              onTap: seasonEpisodes.isNotEmpty
                  ? () => _showBatchDownloadSheet(context, seasonEpisodes)
                  : () {},
            )
          else
            _crunchyrollActionItem(
              icon: movieDl?.isCompleted == true
                  ? Icons.offline_pin_rounded
                  : (movieDl?.isActive == true
                      ? Icons.downloading_rounded
                      : Icons.download_rounded),
              label: movieDl?.isCompleted == true
                  ? 'Descargada'
                  : (movieDl?.isActive == true ? 'Descargando' : 'Descargar'),
              color: movieDl?.isCompleted == true
                  ? const Color(0xFF18C75A)
                  : Colors.white,
              onTap: () async {
                if (movieDl == null) {
                  await _vault.enqueueMovie(item);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Descargando película para ver sin conexión...',
                        ),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  }
                } else if (movieDl.isCompleted) {
                  await _showCompletedDownloadActions(
                    context,
                    movieDl,
                    () => _playMainAction(),
                  );
                } else if (movieDl.isActive) {
                  await _vault.pauseDownload(movieDl.id);
                } else {
                  await _vault.resumeDownload(movieDl.id);
                }
              },
            ),
          _crunchyrollActionItem(
            icon: Icons.ondemand_video_rounded,
            label: 'Tráiler',
            color: Colors.white,
            onTap: () async {
              final ok = await TrailerService.instance.openTrailer(item);
              if (!ok && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('No se pudo abrir el tráiler en YouTube'),
                    duration: Duration(seconds: 2),
                  ),
                );
              }
            },
          ),
          _crunchyrollActionItem(
            icon: Icons.groups_rounded,
            label: 'Sala',
            color: Colors.white,
            onTap: () => WatchPartySheet.show(
              context,
              initialItem: item,
              initialEpisode: _episodes.isNotEmpty ? _episodes.first : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _crunchyrollActionItem({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color, size: 24),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: color.withValues(alpha: 0.9),
                    fontSize: 11.2,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showMoreOptions(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? const Color(0xFF141922) : Colors.white;
    final heading = isDark ? Colors.white : Colors.black87;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                margin: const EdgeInsets.symmetric(vertical: 8),
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.share_rounded, color: Colors.white),
                title: Text('Compartir tarjeta Story (9:16)',
                    style: TextStyle(color: heading, fontWeight: FontWeight.w600)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  StoryShareSheet.show(
                    context,
                    item: _item,
                    subtitle: _item.genre.isNotEmpty ? _item.genre : null,
                  );
                },
              ),
              ListTile(
                leading: Icon(
                  _myList.contains(_item.id)
                      ? Icons.bookmark_remove_rounded
                      : Icons.bookmark_add_rounded,
                  color: _myList.contains(_item.id)
                      ? AppColors.accentFor(context)
                      : Colors.white,
                ),
                title: Text(
                  _myList.contains(_item.id)
                      ? 'Quitar de Mi Lista'
                      : 'Agregar a Mi Lista',
                  style: TextStyle(color: heading, fontWeight: FontWeight.w600),
                ),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  await _myList.toggle(_item);
                },
              ),
              if (!TvModeService.of(context) &&
                  TvRemoteService.instance.isTvOnline)
                ListTile(
                  leading: const Icon(Icons.settings_remote_rounded,
                      color: Color(0xFF18C75A)),
                  title: Text('Control remoto Smart TV',
                      style: TextStyle(color: heading, fontWeight: FontWeight.w600)),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    TvRemoteSheet.show(context);
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEpisodeTile(
    BuildContext context,
    VodEpisode ep,
    int globalIndex,
  ) {
    final watched = _history.isEpisodeWatched(
      _item.id,
      ep.seasonNumber,
      ep.episodeNumber,
    );
    final epDl = _vault.findForEpisode(
      _item.id,
      ep.seasonNumber,
      ep.episodeNumber,
    );
    final surface = AppColors.elevatedSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final headingColor = AppColors.contentHeadingFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final accent = AppColors.accentFor(context);

    return TvFocusable(
      onTap: () {
        if (!TvModeService.of(context) && TvRemoteService.instance.playOnTv) {
          _sendEpisodeToTv(ep, globalIndex);
        } else {
          if (!TvModeService.of(context) &&
              TvRemoteService.instance.isTvOnline) {
            unawaited(TvRemoteService.instance.sendStop());
          }
          _openPlayer(
            episode: ep,
            episodeList: _episodes,
            initialEpisodeIndex: globalIndex >= 0 ? globalIndex : 0,
          );
        }
      },
      borderRadius: BorderRadius.circular(14),
      focusScale: 1.015,
      margin: const EdgeInsets.only(bottom: 9),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: epDl?.isCompleted == true
                ? const Color(0xFF18C75A).withValues(alpha: 0.45)
                : (watched
                    ? const Color(0xFF18C75A).withValues(alpha: 0.35)
                    : border),
            width: 0.8,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 84,
              height: 52,
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(9),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (ep.thumbnail.isNotEmpty)
                    FastArtwork(
                      url: ep.thumbnail,
                      tier: ArtworkTier.thumbnail,
                      cacheWidth: 240,
                      fit: BoxFit.cover,
                      errorWidget: const SizedBox.shrink(),
                    )
                  // Sin still del capítulo: nunca un recuadro negro, se muestra
                  // el arte del show (backdrop -> poster) bajo el velo.
                  else if (_item.backdrop.isNotEmpty || _item.poster.isNotEmpty)
                    FastArtwork(
                      url: _item.backdrop.isNotEmpty
                          ? _item.backdrop
                          : _item.poster,
                      tier: ArtworkTier.thumbnail,
                      cacheWidth: 240,
                      fit: BoxFit.cover,
                      errorWidget: const SizedBox.shrink(),
                    ),
                  Container(color: Colors.black.withValues(alpha: 0.34)),
                  Center(
                    child: Icon(
                      watched
                          ? Icons.check_circle_rounded
                          : (!TvModeService.of(context) &&
                                  TvRemoteService.instance.playOnTv
                              ? Icons.tv_rounded
                              : Icons.play_circle_fill_rounded),
                      color: watched
                          ? const Color(0xFF18C75A)
                          : (!TvModeService.of(context) &&
                                  TvRemoteService.instance.playOnTv
                              ? const Color(0xFF18C75A)
                              : Colors.white),
                      size: 26,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Ep. ${ep.episodeNumber} · ${ep.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: headingColor,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Text(
                        ep.duration.isNotEmpty ? ep.duration : 'HD',
                        style: TextStyle(color: subColor, fontSize: 11),
                      ),
                      if (epDl?.isCompleted == true) ...[
                        const SizedBox(width: 8),
                        const Text(
                          'Sin conexión',
                          style: TextStyle(
                            color: Color(0xFF18C75A),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ] else if (epDl != null && epDl.isActive) ...[
                        const SizedBox(width: 8),
                        Text(
                          '${(epDl.progress * 100).round()}%',
                          style: TextStyle(
                            color: accent,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ] else if (watched) ...[
                        const SizedBox(width: 8),
                        const Text(
                          'Visto',
                          style: TextStyle(
                            color: Color(0xFF18C75A),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            if (!TvModeService.of(context) &&
                TvRemoteService.instance.isTvOnline) ...[
              IconButton(
                tooltip: 'Ver en Smart TV',
                icon: Icon(
                  TvRemoteService.instance.playOnTv
                      ? Icons.cast_connected_rounded
                      : Icons.cast_rounded,
                  size: 20,
                  color: TvRemoteService.instance.playOnTv
                      ? const Color(0xFF18C75A)
                      : subColor,
                ),
                onPressed: () => _sendEpisodeToTv(ep, globalIndex),
              ),
              const SizedBox(width: 2),
            ],
            _buildEpisodeDownloadButton(
                context, ep, globalIndex, epDl, accent, subColor),
          ],
        ),
      ),
    );
  }

  Widget _buildEpisodeDownloadButton(
    BuildContext context,
    VodEpisode ep,
    int globalIndex,
    OfflineDownloadItem? dl,
    Color accent,
    Color subColor,
  ) {
    final isDone = dl?.isCompleted == true;
    final isActive = dl?.isActive == true;
    final isPaused = dl?.status == DownloadStatus.paused;
    final isFailed = dl?.status == DownloadStatus.failed;

    return IconButton(
      key: ValueKey('vod-ep-dl-s${ep.seasonNumber}-e${ep.episodeNumber}'),
      tooltip: isDone
          ? 'Descargado sin conexión'
          : (isActive
              ? 'Pausar descarga'
              : (isPaused || isFailed
                  ? 'Reanudar descarga'
                  : 'Descargar episodio')),
      visualDensity: VisualDensity.compact,
      onPressed: () async {
        if (dl == null) {
          await _vault.enqueueEpisode(_item, ep);
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Descargando T${ep.seasonNumber}·E${ep.episodeNumber} para ver sin conexión...',
                ),
                duration: const Duration(seconds: 2),
              ),
            );
          }
        } else if (isDone) {
          await _showCompletedDownloadActions(
            context,
            dl,
            () => _openPlayer(
              episode: ep,
              episodeList: _episodes,
              initialEpisodeIndex: globalIndex >= 0 ? globalIndex : 0,
            ),
          );
        } else if (isActive) {
          await _vault.pauseDownload(dl.id);
        } else {
          await _vault.resumeDownload(dl.id);
        }
      },
      icon: isActive
          ? SizedBox(
              width: 22,
              height: 22,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  CircularProgressIndicator(
                    value: dl!.status == DownloadStatus.resolving
                        ? null
                        : dl.progress.clamp(0.05, 1.0),
                    strokeWidth: 2.2,
                    color: accent,
                  ),
                  Icon(Icons.pause_rounded, size: 12, color: accent),
                ],
              ),
            )
          : isDone
              ? const Icon(
                  Icons.offline_pin_rounded,
                  color: Color(0xFF18C75A),
                  size: 22,
                )
              : isPaused
                  ? const Icon(
                      Icons.play_circle_outline_rounded,
                      color: Colors.amberAccent,
                      size: 22,
                    )
                  : isFailed
                      ? const Icon(
                          Icons.refresh_rounded,
                          color: Colors.redAccent,
                          size: 21,
                        )
                      : InutilIcon(
                          InutilGlyph.download,
                          size: 19,
                          color: subColor,
                        ),
    );
  }

  Future<void> _showCompletedDownloadActions(
    BuildContext context,
    OfflineDownloadItem dl,
    VoidCallback onPlay,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardSurfaceFor(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                dl.isSeries ? '${dl.title} · ${dl.displaySubtitle}' : dl.title,
                style: appListCardTitleStyle(ctx),
              ),
              const SizedBox(height: 4),
              Text(
                '${OfflineVaultService.formatBytes(dl.downloadedBytes)} · Disponible sin conexión',
                style: appListCardSubtitleStyle(ctx),
              ),
              const SizedBox(height: 14),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.play_circle_fill_rounded,
                  color: Color(0xFF18C75A),
                ),
                title: const Text('Reproducir sin conexión'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  onPlay();
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_special_outlined),
                title: const Text('Abrir mis descargas'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const DownloadsScreen()),
                  );
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: Colors.redAccent,
                ),
                title: const Text(
                  'Eliminar descarga',
                  style: TextStyle(color: Colors.redAccent),
                ),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  await _vault.deleteDownload(dl.id);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showBatchDownloadSheet(
    BuildContext context,
    List<VodEpisode> seasonEpisodes,
  ) async {
    final next3 = seasonEpisodes
        .where((e) =>
            _vault.findCompletedEpisode(
                _item.id, e.seasonNumber, e.episodeNumber) ==
            null)
        .take(3)
        .toList();

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardSurfaceFor(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Descargar ${_item.title}',
                style: appSectionTitleStyle(ctx),
              ),
              const SizedBox(height: 4),
              Text(
                'Guarda varios episodios para verlos cuando no tengas internet.',
                style: appListCardSubtitleStyle(ctx),
              ),
              const SizedBox(height: 12),
              if (next3.isNotEmpty)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.downloading_rounded,
                    color: AppColors.accentFor(ctx),
                  ),
                  title: Text(
                    'Próximos ${next3.length} episodios (T$_selectedSeason)',
                  ),
                  subtitle: Text(
                    'Ep. ${next3.first.episodeNumber}–${next3.last.episodeNumber}',
                  ),
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    final added =
                        await _vault.enqueueEpisodesBatch(_item, next3);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            added > 0
                                ? '$added episodios añadidos a tus descargas.'
                                : 'Esos episodios ya están descargados o en cola.',
                          ),
                        ),
                      );
                    }
                  },
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.playlist_add_check_rounded,
                  color: AppColors.accentFor(ctx),
                ),
                title: Text(
                  'Toda la Temporada $_selectedSeason (${seasonEpisodes.length} eps)',
                ),
                subtitle: Text(
                  'Calidad actual: ${_vault.quality.label}',
                ),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final added =
                      await _vault.enqueueEpisodesBatch(_item, seasonEpisodes);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          added > 0
                              ? '$added episodios en cola de descarga cifrada.'
                              : 'Todos los episodios de esta temporada ya están descargados.',
                        ),
                      ),
                    );
                  }
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.lock_outline_rounded),
                title: const Text('Ir a Mis Descargas'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const DownloadsScreen()),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _metaChip(BuildContext context, String text, {Color? fg}) {
    final surface = AppColors.elevatedSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final labelColor = fg ?? AppColors.contentHeadingFor(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border, width: 0.7),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: labelColor,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  /// Fila de estrellas al estilo de la referencia (v3.3.19): 5 estrellas sobre
  /// la escala del proveedor (que viene en 0-10), con medios rellenos. El número
  /// se muestra tal cual y con `/10`: los proveedores no publican recuento de
  /// votos, así que no se inventa el `(393K)` de la referencia.
  Widget _starsRow(BuildContext context, String rating) {
    final stars = starsFromRating(rating);
    const gold = AppColors.ratingGold;
    final dim = AppColors.contentSubtitleFor(context).withValues(alpha: 0.55);
    final tv = TvModeService.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < 5; i++)
            Icon(
              stars >= i + 1
                  ? Icons.star_rounded
                  : stars > i
                      ? Icons.star_half_rounded
                      : Icons.star_outline_rounded,
              size: tv ? 30 : 22,
              color: stars > i ? gold : dim,
            ),
          const SizedBox(width: 10),
          Text(
            'Media: $rating/10',
            style: TextStyle(
              color: AppColors.contentHeadingFor(context),
              fontSize: tv ? 20 : 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroTitleText(BuildContext context, String title, bool isTv) {
    return Text(
      title,
      textAlign: TextAlign.center,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: appTabTitleStyle(context).copyWith(
        fontSize: isTv ? 46 : 31,
        fontWeight: FontWeight.w900,
        letterSpacing: isTv ? -1.0 : -0.65,
        color: Colors.white,
        shadows: const [
          Shadow(
            blurRadius: 28,
            color: Colors.black87,
            offset: Offset(0, 3),
          ),
          Shadow(
            blurRadius: 10,
            color: Colors.black54,
          ),
        ],
      ),
    );
  }
}
