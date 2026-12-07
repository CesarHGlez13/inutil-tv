part of 'player_screen.dart';

extension _PlayerSheetsUi on _PlayerScreenState {
  Widget _buildNextEpisodeCard() {
    final nextEp = widget.episodeList![_episodeIndex + 1];
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: _wrapPlayerGlassOverlay(
          sigmaMobile: 16,
          child: Container(
            width: 278,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF101116).withValues(
                alpha: TvModeService.instance.isTv ? 0.94 : 0.88,
              ),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.15),
                width: 0.9,
              ),
            ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ValueListenableBuilder<NextEpisodePreloadState>(
                valueListenable: NextEpisodePreloader.instance.state,
                builder: (_, ps, __) {
                  final ready = widget.vodItem != null &&
                      ps.matches(widget.vodItem!.id, nextEp) &&
                      ps.isReady;
                  return Row(
                    children: [
                      Text(
                        'Siguiente en ${_nextCountdown}s',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.65),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (ready) ...[
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color:
                                const Color(0xFF34D399).withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            '⚡ Instantáneo',
                            style: TextStyle(
                              color: Color(0xFF34D399),
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: 4),
              Text(
                'T${nextEp.seasonNumber} · Ep. ${nextEp.episodeNumber} — ${nextEp.title}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Material(
                      color: AppColors.playbackPrimaryBackground,
                      borderRadius: BorderRadius.circular(24),
                      child: InkWell(
                        onTap: () => _playEpisode(_episodeIndex + 1),
                        borderRadius: BorderRadius.circular(24),
                        child: const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Center(
                            child: Text(
                              'Reproducir ahora',
                              style: TextStyle(
                                color: AppColors.playbackPrimaryForeground,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => _cancelNextEpisodeCountdown(dismiss: true),
                    style:
                        TextButton.styleFrom(foregroundColor: Colors.white70),
                    child: const Text('Cancelar'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }

  Widget _iconCircle({
    required IconData icon,
    required VoidCallback onTap,
    String? tooltip,
  }) {
    final btn = Padding(
      padding: const EdgeInsets.only(left: 4),
      child: TvFocusable(
        focusColor: const Color(0xFF38BDF8),
        focusScale: 1.08,
        borderRadius: BorderRadius.circular(20),
        descendantsAreFocusable: false,
        descendantsAreTraversable: false,
        onTap: () {
          onTap();
          _resetHideTimer();
        },
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.black.withValues(alpha: 0.44),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.16),
              width: 0.8,
            ),
          ),
          child: Icon(icon, color: Colors.white, size: 20),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip, child: btn) : btn;
  }

  Widget _centerSecondaryBtn({
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return TvFocusable(
      focusColor: const Color(0xFF38BDF8),
      focusScale: 1.08,
      borderRadius: BorderRadius.circular(26),
      descendantsAreFocusable: false,
      descendantsAreTraversable: false,
      onTap: onTap,
      child: Container(
        width: 50,
        height: 50,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: 0.48),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.18),
            width: 0.9,
          ),
        ),
        child: Icon(icon, color: Colors.white, size: 28),
      ),
    );
  }

  Widget _glassPillButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return TvFocusable(
      focusColor: const Color(0xFF38BDF8),
      focusScale: 1.05,
      borderRadius: BorderRadius.circular(20),
      descendantsAreFocusable: false,
      descendantsAreTraversable: false,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF14151C).withValues(alpha: 0.84),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.16),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 16),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Hojas de opciones sobrias (Servidores, Episodios, Velocidad, Pistas, Canales) ─

  Widget _sheetRow({
    required Widget title,
    Widget? leading,
    Widget? trailing,
    Widget? subtitle,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return TvFocusable(
      autofocus: active && TvModeService.instance.isTv,
      focusColor: const Color(0xFF38BDF8),
      focusScale: 1.01,
      borderRadius: BorderRadius.circular(12),
      descendantsAreFocusable: false,
      descendantsAreTraversable: false,
      margin: const EdgeInsets.only(bottom: 4),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: active
              ? Colors.white.withValues(alpha: 0.09)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            if (leading != null) ...[leading, const SizedBox(width: 12)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  title,
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    subtitle
                  ],
                ],
              ),
            ),
            if (trailing != null) trailing,
          ],
        ),
      ),
    );
  }

  void _openServersSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.65,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 10),
                child: Text(
                  'Servidores disponibles',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: _activePlayables.length,
                  itemBuilder: (_, i) => _sheetRow(
                    active: i == _current,
                    leading: Icon(
                      i == _current
                          ? Icons.check_circle_rounded
                          : Icons.dns_outlined,
                      color: i == _current ? Colors.white : Colors.white54,
                    ),
                    title: Text(
                      PlayerScreen.publicServerLabel(
                          i, _activePlayables[i].label),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      final chosenLabel = _activePlayables[i].label;
                      final normLang =
                          AudioLanguagePriority.normalizeLanguage(chosenLabel);
                      if (normLang.isNotEmpty) {
                        final changedLang = _activeAudioLang != normLang;
                        _activeAudioLang = normLang;
                        if (changedLang && _hasNextEpisode) {
                          NextEpisodePreloader.instance.cancel();
                          _preloadTriggerTimer?.cancel();
                          _preloadScheduledForCurrent = false;
                        }
                        unawaited(
                          TvTasteProfileService.instance.recordAudioChoice(
                            chosenLabel,
                            item: widget.vodItem,
                          ),
                        );
                      }
                      _play(i);
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openSpeedSheet() {
    const speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
    final currentRate = _player.state.rate;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.65,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  'Velocidad de reproducción',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: speeds.length,
                  itemBuilder: (_, idx) {
                    final s = speeds[idx];
                    return _sheetRow(
                      active: (currentRate - s).abs() < 0.05,
                      leading: Icon(
                        (currentRate - s).abs() < 0.05
                            ? Icons.check_circle_rounded
                            : Icons.speed_rounded,
                        color: (currentRate - s).abs() < 0.05
                            ? Colors.white
                            : Colors.white54,
                      ),
                      title: Text(
                        s == 1.0 ? 'Normal (1.0x)' : '${s}x',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        _player.setRate(s);
                        _showHudToast('Velocidad ${s}x');
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openTracksSheet() {
    final audios =
        _player.state.tracks.audio.where((a) => a.id != 'no').toList();
    final subs = _player.state.tracks.subtitle
        .where((s) => s.id != 'no' && s.id != 'auto')
        .toList();
    final rows = <Widget>[
      if (audios.length > 1) ...[
        const Padding(
          padding: EdgeInsets.only(top: 4, bottom: 4),
          child: Text(
            'Pistas de Audio',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ),
        for (final a in audios)
          _sheetRow(
            active: _player.state.track.audio.id == a.id,
            title: Text(
              a.title ?? a.language ?? 'Pista ${a.id}',
              style: const TextStyle(color: Colors.white),
            ),
            trailing: _player.state.track.audio.id == a.id
                ? const Icon(Icons.check_rounded, color: Colors.white)
                : null,
            onTap: () {
              Navigator.pop(context);
              _player.setAudioTrack(a);
            },
          ),
      ],
      const Padding(
        padding: EdgeInsets.only(top: 8, bottom: 4),
        child: Text(
          'Subtítulos',
          style: TextStyle(color: Colors.white54, fontSize: 12),
        ),
      ),
      _sheetRow(
        active: _player.state.track.subtitle.id == 'no',
        title: const Text(
          'Desactivados',
          style: TextStyle(color: Colors.white),
        ),
        trailing: _player.state.track.subtitle.id == 'no'
            ? const Icon(Icons.check_rounded, color: Colors.white)
            : null,
        onTap: () {
          Navigator.pop(context);
          _player.setSubtitleTrack(SubtitleTrack.no());
        },
      ),
      for (final s in subs)
        _sheetRow(
          active: _player.state.track.subtitle.id == s.id,
          title: Text(
            s.title ?? s.language ?? 'Subtítulo ${s.id}',
            style: const TextStyle(color: Colors.white),
          ),
          trailing: _player.state.track.subtitle.id == s.id
              ? const Icon(Icons.check_rounded, color: Colors.white)
              : null,
          onTap: () {
            Navigator.pop(context);
            _player.setSubtitleTrack(s);
          },
        ),
      if (_isVodMode) ...[
        const SizedBox(height: 8),
        _sheetRow(
          active: false,
          leading: const Icon(Icons.cloud_download_outlined, color: Color(0xFF38BDF8)),
          title: const Text(
            'Buscar subtítulos en línea (Español)',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
          ),
          subtitle: const Text(
            'OpenSubtitles v3 automático',
            style: TextStyle(color: Colors.white54, fontSize: 11.5),
          ),
          onTap: () {
            Navigator.pop(context);
            _openExternalSubtitlesSheet();
          },
        ),
      ],
      const Padding(
        padding: EdgeInsets.only(top: 12, bottom: 6),
        child: Text(
          'Sincronización y estilo de subtítulos',
          style: TextStyle(color: Colors.white54, fontSize: 12),
        ),
      ),
      StatefulBuilder(
        builder: (ctx, setSheet) {
          Widget chip(String label, bool active, VoidCallback onTap) {
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: TvFocusable(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: active
                          ? Colors.white
                          : Colors.white.withValues(alpha: 0.09),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(
                        color: active ? Colors.black : Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }

          return Column(
            children: [
              Row(
                children: [
                  chip('-0.5s', false, () {
                    _applySubtitleDelay(_subDelaySec - 0.5);
                    setSheet(() {});
                  }),
                  chip(
                    '${_subDelaySec >= 0 ? "+" : ""}${_subDelaySec.toStringAsFixed(1)}s',
                    _subDelaySec == 0,
                    () {
                      _applySubtitleDelay(0);
                      setSheet(() {});
                    },
                  ),
                  chip('+0.5s', false, () {
                    _applySubtitleDelay(_subDelaySec + 0.5);
                    setSheet(() {});
                  }),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  chip('Pequeño', _subScale < 0.9, () {
                    _applySubtitleStyle(scale: 0.85);
                    setSheet(() {});
                  }),
                  chip('Normal', _subScale >= 0.9 && _subScale <= 1.15, () {
                    _applySubtitleStyle(scale: 1.0);
                    setSheet(() {});
                  }),
                  chip('Grande', _subScale > 1.15, () {
                    _applySubtitleStyle(scale: 1.3);
                    setSheet(() {});
                  }),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  chip('Blanco', _subColor == Colors.white, () {
                    _applySubtitleStyle(color: Colors.white);
                    setSheet(() {});
                  }),
                  chip('Amarillo', _subColor == const Color(0xFFFFE066), () {
                    _applySubtitleStyle(color: const Color(0xFFFFE066));
                    setSheet(() {});
                  }),
                  chip('Cian', _subColor == const Color(0xFF7DD3FC), () {
                    _applySubtitleStyle(color: const Color(0xFF7DD3FC));
                    setSheet(() {});
                  }),
                ],
              ),
            ],
          );
        },
      ),
    ];

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  'Audio y Subtítulos',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: rows.length,
                  itemBuilder: (_, idx) => rows[idx],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openExternalSubtitlesSheet() async {
    final item = widget.vodItem;
    final ep = _hasEpisodes ? widget.episodeList![_episodeIndex] : null;
    final queryTitle = item?.title ?? _activeTitle;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: FutureBuilder<List<ExternalSubtitleEntry>>(
          future: ExternalSubtitleService.instance.search(
            title: queryTitle,
            year: item?.year ?? '',
            isSeries: _hasEpisodes || (item?.isSeries ?? false),
            seasonNumber: ep?.seasonNumber ?? 1,
            episodeNumber: ep?.episodeNumber ?? 1,
            language: 'es',
          ),
          builder: (ctx, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const SizedBox(
                height: 180,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(color: Colors.white),
                      SizedBox(height: 12),
                      Text(
                        'Buscando subtítulos en Español...',
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    ],
                  ),
                ),
              );
            }
            final results = snap.data ?? const [];
            if (results.isEmpty) {
              return const SizedBox(
                height: 160,
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      'No se encontraron subtítulos externos para este título.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ),
                ),
              );
            }
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.65,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: Text(
                      'Subtítulos en línea (Español)',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Flexible(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      itemCount: results.length,
                      itemBuilder: (_, idx) {
                        final entry = results[idx];
                        return _sheetRow(
                          active: false,
                          leading: const Icon(
                            Icons.subtitles_rounded,
                            color: Color(0xFF38BDF8),
                            size: 20,
                          ),
                          title: Text(
                            entry.label,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                          ),
                          onTap: () async {
                            Navigator.pop(ctx);
                            _showHudToast('Descargando subtítulo...');
                            final path = await ExternalSubtitleService.instance
                                .downloadToTempFile(entry);
                            if (!mounted) return;
                            if (path != null) {
                              await _player.setSubtitleTrack(
                                SubtitleTrack.uri(path),
                              );
                              _showHudToast('Subtítulo cargado: ${entry.language}');
                            } else {
                              _showHudToast('No se pudo cargar ese subtítulo');
                            }
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  void _openEpisodesSheet() {
    if (!_hasEpisodes) return;
    final eps = widget.episodeList!;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: eps.length,
          itemBuilder: (_, i) {
            final ep = eps[i];
            final active = i == _episodeIndex;
            return _sheetRow(
              active: active,
              leading: Icon(
                active ? Icons.play_arrow_rounded : Icons.video_file_outlined,
                color: active ? Colors.white : Colors.white54,
              ),
              title: Text(
                'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.title}',
                style: TextStyle(
                  color: active ? Colors.white : Colors.white70,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                ),
              ),
              onTap: () {
                Navigator.pop(ctx);
                _playEpisode(i);
              },
            );
          },
        ),
      ),
    );
  }

  void _openChannelsSheet() {
    if (!_hasChannels) return;
    if (TvModeService.instance.isTv) {
      _applyState(() {
        _showControls = false;
        _tvChannelDrawerOpen = true;
      });
      return;
    }
    final chs = widget.channelList!;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: chs.length,
          itemBuilder: (_, i) {
            final ch = chs[i];
            final active = i == _channelIndex;
            return _sheetRow(
              active: active,
              leading: Icon(
                active ? Icons.play_arrow_rounded : Icons.live_tv_rounded,
                color: active ? Colors.white : Colors.white54,
              ),
              title: Text(
                ch.name,
                style: TextStyle(
                  color: active ? Colors.white : Colors.white70,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                ),
              ),
              subtitle: Text(
                ch.group,
                style: const TextStyle(color: Colors.white38, fontSize: 11),
              ),
              onTap: () {
                Navigator.pop(ctx);
                _playChannelAt(i);
              },
            );
          },
        ),
      ),
    );
  }
}
