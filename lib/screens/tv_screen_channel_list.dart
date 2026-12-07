part of 'tv_screen.dart';

extension _TvScreenChannelList on _TvScreenState {
  Widget _buildEmbeddedPlayer(BuildContext context) {
    final ch = _currentChannel;
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Container(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildVideo(tag: 'embedded'),
            if (_playerLoading && !_hasVideo)
              Container(
                color: Colors.black.withValues(alpha: 0.68),
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.4,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Sintonizando ${ch?.name ?? "señal"}...',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 20, 8, 6),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.88),
                      Colors.transparent,
                    ],
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.liveRed,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: const Text(
                        'EN VIVO',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 8.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ch?.name ?? 'Selecciona un canal',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    if (_detectedQuality.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(right: 4),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          _detectedQuality,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    if (ch != null &&
                        EpgService.instance.previousChannelId(ch.id) != null)
                      IconButton(
                        icon: const Icon(
                          Icons.history_rounded,
                          color: Colors.white,
                          size: 21,
                        ),
                        tooltip: 'Último canal',
                        onPressed: _recallLastChannel,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                      ),
                    if (!TvModeService.of(context) && ch != null)
                      ListenableBuilder(
                        listenable: TvRemoteService.instance,
                        builder: (context, _) {
                          if (!TvRemoteService.instance.isTvOnline) {
                            return const SizedBox.shrink();
                          }
                          return IconButton(
                            icon: const Icon(
                              Icons.cast_connected_rounded,
                              color: Color(0xFF18C75A),
                              size: 21,
                            ),
                            tooltip: 'Ver este canal en mi Smart TV',
                            onPressed: () async {
                              final ok = await TvRemoteService.instance
                                  .sendChannelToTv(ch);
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    ok
                                        ? '${ch.name} enviado a tu Smart TV'
                                        : 'No se pudo enviar el canal',
                                  ),
                                  duration: const Duration(seconds: 2),
                                ),
                              );
                              if (ok) TvRemoteSheet.show(context);
                            },
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 36,
                              minHeight: 36,
                            ),
                          );
                        },
                      ),
                    if (!TvModeService.of(context))
                      IconButton(
                        icon: const Icon(
                          Icons.fullscreen_rounded,
                          color: Colors.white,
                          size: 24,
                        ),
                        tooltip: 'Pantalla completa',
                        onPressed: _openFullScreen,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChannelTile(BuildContext context, Channel ch, int index) {
    final isTv = TvModeService.of(context);
    final isCurrent = _currentChannel?.id == ch.id;
    final isFav = _favorites.contains(ch.id);
    final accent = AppColors.accentFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final headingColor = AppColors.contentHeadingFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final epg = EpgService.instance.guideFor(ch);
    final now = DateTime.now();

    return TvFocusable(
      key: ValueKey('ch_${ch.id}'),
      onTap: () {
        if (isTv && isCurrent) {
          _enterTvFullscreen();
        } else {
          _switchChannel(ch);
        }
      },
      onLongPress: isTv ? () => _toggleFavorite(ch) : null,
      borderRadius: BorderRadius.circular(14),
      focusColor: isTv ? const Color(0xFF38BDF8) : null,
      focusScale: 1.015,
      descendantsAreFocusable: !isTv,
      descendantsAreTraversable: !isTv,
      margin: const EdgeInsets.only(bottom: 7),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
        decoration: BoxDecoration(
          color: isCurrent ? accent.withValues(alpha: 0.12) : surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isCurrent ? accent.withValues(alpha: 0.65) : border,
            width: isCurrent ? 1.1 : 0.75,
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: Text(
                '${index + 1}'.padLeft(2, '0'),
                style: TextStyle(
                  color: isCurrent ? accent : subColor.withValues(alpha: 0.6),
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            Container(
              width: 38,
              height: 38,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(9),
              ),
              child: ch.logo.isNotEmpty
                  ? FastArtwork(
                      url: ch.logo,
                      tier: ArtworkTier.thumbnail,
                      cacheWidth: 120,
                      fit: BoxFit.contain,
                      errorWidget: Icon(
                        Icons.live_tv_rounded,
                        color: subColor,
                        size: 19,
                      ),
                    )
                  : Icon(Icons.live_tv_rounded, color: subColor, size: 19),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ch.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isCurrent ? accent : headingColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  if (epg.current != null) ...[
                    Text(
                      'Ahora: ${epg.current!.title} · ${epg.current!.remainingMinutesAt(now)}m',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isCurrent
                            ? accent.withValues(alpha: 0.92)
                            : headingColor.withValues(alpha: 0.78),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: epg.current!.progressAt(now),
                        minHeight: 2.5,
                        backgroundColor: subColor.withValues(alpha: 0.18),
                        valueColor: AlwaysStoppedAnimation<Color>(accent),
                      ),
                    ),
                  ] else
                    Text(
                      ch.sources.length > 1
                          ? '${ch.group} · ${ch.sources.length} señales'
                          : ch.group,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: subColor, fontSize: 10.5),
                    ),
                ],
              ),
            ),
            if (isCurrent)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Icon(Icons.equalizer_rounded, color: accent, size: 19),
              ),
            if (isTv)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(
                  isFav ? Icons.star_rounded : Icons.star_border_rounded,
                  color: isFav
                      ? AppColors.ratingGold
                      : subColor.withValues(alpha: 0.45),
                  size: 19,
                ),
              )
            else
              IconButton(
                icon: Icon(
                  isFav ? Icons.star_rounded : Icons.star_border_rounded,
                  color: isFav
                      ? AppColors.ratingGold
                      : subColor.withValues(alpha: 0.6),
                  size: 20,
                ),
                onPressed: () => _toggleFavorite(ch),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
              ),
          ],
        ),
      ),
    );
  }
}
