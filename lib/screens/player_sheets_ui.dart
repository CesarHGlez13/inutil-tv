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
                              color: const Color(0xFF34D399)
                                  .withValues(alpha: 0.2),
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
                      onPressed: () =>
                          _cancelNextEpisodeCountdown(dismiss: true),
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
    if (tooltip == null) return btn;
    return Semantics(
      label: tooltip,
      button: true,
      child: Tooltip(message: tooltip, child: btn),
    );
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
            if (label.isNotEmpty) ...[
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

  /// Etiqueta de velocidad medida para la hoja de servidores.
  String _serverSpeedLabel(String url) {
    final m = ServerRace.cached(url);
    if (m == null) return '';
    if (!m.probe.isValid) {
      return m.probe.status == StreamValidationStatus.timeout
          ? 'Sin respuesta'
          : 'No disponible';
    }
    final kbps = m.probe.bytesPerSec / 1024.0;
    final speed = kbps >= 1024
        ? '${(kbps / 1024).toStringAsFixed(1)} MB/s'
        : '${kbps.round()} KB/s';
    return '${m.probe.latencyMs} ms · $speed';
  }

  void _openServersSheet() {
    // Medimos todos los servidores en segundo plano al abrir la hoja para
    // marcar el más rápido ANTES de que el usuario elija (adelantarse).
    final playables = List<Playable>.of(_activePlayables);
    final raceDone = ValueNotifier<int>(0);
    var sheetClosed = false;
    unawaited(
      ServerRace.rankIndices(
        [
          for (final p in playables)
            (
              url: p.url,
              headers: _PlayerScreenState._probeHeadersOf(p),
              server: ''
            ),
        ],
        maxCandidates: 8,
        timeout: const Duration(milliseconds: 3500),
        grace: const Duration(seconds: 4),
      ).whenComplete(() {
        if (!sheetClosed) raceDone.value++;
      }),
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.75,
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
                child: ValueListenableBuilder<int>(
                  valueListenable: raceDone,
                  builder: (_, __, ___) {
                    var fastest = -1;
                    var bestScore = double.negativeInfinity;
                    for (var k = 0; k < playables.length; k++) {
                      final m = ServerRace.cached(playables[k].url);
                      if (m != null && m.probe.isValid && m.score > bestScore) {
                        bestScore = m.score;
                        fastest = k;
                      }
                    }
                    return ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      itemCount: playables.length,
                      itemBuilder: (_, i) => _sheetRow(
                        subtitle: Builder(
                          builder: (_) {
                            final speed = _serverSpeedLabel(playables[i].url);
                            final text = i == fastest
                                ? '⚡ Más rápido${speed.isNotEmpty ? ' · $speed' : ''}'
                                : (speed.isNotEmpty
                                    ? speed
                                    : (raceDone.value == 0 ? 'Midiendo…' : ''));
                            if (text.isEmpty) return const SizedBox.shrink();
                            return Text(
                              text,
                              style: TextStyle(
                                color: i == fastest
                                    ? const Color(0xFF34D399)
                                    : Colors.white54,
                                fontSize: 11.5,
                                fontWeight: i == fastest
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                              ),
                            );
                          },
                        ),
                        active: i == _current,
                        leading: Icon(
                          i == _current
                              ? Icons.check_circle_rounded
                              : Icons.dns_outlined,
                          color: i == _current ? Colors.white : Colors.white54,
                        ),
                        title: Text(
                          PlayerScreen.publicServerLabel(i, playables[i].label),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          if (i >= _activePlayables.length) return;
                          final chosenLabel = _activePlayables[i].label;
                          final normLang =
                              AudioLanguagePriority.normalizeLanguage(
                                  chosenLabel);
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
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      sheetClosed = true;
      raceDone.dispose();
    });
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
    final audios = _player.state.tracks.audio
        .where((a) => a.id != 'no' && a.id != 'auto')
        .toList();
    final subs = _player.state.tracks.subtitle
        .where((s) => s.id != 'no' && s.id != 'auto')
        .toList();
    final streamLangs = <String>{
      for (final p in _activePlayables)
        if (AudioLanguagePriority.normalizeLanguage(p.label).isNotEmpty)
          AudioLanguagePriority.normalizeLanguage(p.label),
    };
    final hasEmbeddedOriginal = audios.any(
      (a) => AudioLanguagePriority.isOriginalNonSpanishTrack(
        title: a.title,
        language: a.language,
      ),
    );
    final hasEmbeddedLatino = audios.any(
      (a) =>
          AudioLanguagePriority.normalizeLanguage(
                '${a.title ?? ''} ${a.language ?? ''}',
              ) ==
              'latino' ||
          AudioLanguagePriority.isSpanishTrack(
            title: a.title,
            language: a.language,
          ),
    );
    final activeLang = _effectiveCurrentAudioLang;
    final showVodAudioLangs = _isVodMode && !widget.isTrailer;
    final langOptions = <(String code, String title, String subtitle)>[
      (
        'latino',
        'Español Latino',
        (streamLangs.contains('latino') || hasEmbeddedLatino)
            ? 'Disponible al instante'
            : 'Buscar doblaje latino',
      ),
      (
        'sub',
        'Idioma original (Subtitulado)',
        (streamLangs.contains('sub') || hasEmbeddedOriginal)
            ? 'Disponible al instante con subtítulos en español'
            : 'Audio original con subtítulos en español',
      ),
      if (streamLangs.contains('espanol') || activeLang == 'espanol')
        ('espanol', 'Español (España)', 'Doblaje castellano'),
    ];
    final rows = <Widget>[
      if (showVodAudioLangs) ...[
        const Padding(
          padding: EdgeInsets.only(top: 4, bottom: 6),
          child: Text(
            'Idioma de audio',
            style: TextStyle(
              color: Colors.white60,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
            ),
          ),
        ),
        for (final opt in langOptions)
          _sheetRow(
            active: activeLang == opt.$1,
            leading: Icon(
              activeLang == opt.$1
                  ? Icons.record_voice_over_rounded
                  : Icons.translate_rounded,
              color: activeLang == opt.$1
                  ? const Color(0xFF38BDF8)
                  : Colors.white60,
              size: 20,
            ),
            title: Text(
              opt.$2,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            subtitle: Text(
              opt.$3,
              style: const TextStyle(color: Colors.white54, fontSize: 11.5),
            ),
            trailing: activeLang == opt.$1
                ? const Icon(Icons.check_rounded, color: Color(0xFF38BDF8))
                : null,
            onTap: () {
              Navigator.pop(context);
              unawaited(_switchAudioLanguage(opt.$1));
            },
          ),
      ],
      if (audios.length > 1) ...[
        const Padding(
          padding: EdgeInsets.only(top: 12, bottom: 6),
          child: Text(
            'Pistas de audio del video',
            style: TextStyle(
              color: Colors.white60,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
            ),
          ),
        ),
        for (var i = 0; i < audios.length; i++)
          () {
            final a = audios[i];
            final active = _player.state.track.audio.id == a.id;
            final info = AudioLanguagePriority.formatAudioTrackInfo(
              title: a.title,
              language: a.language,
              codec: a.codec,
              channels: a.channels,
              channelsCount: a.channelscount ?? a.audiochannels,
              bitrate: a.bitrate,
              isDefault: a.isDefault ?? (i == 0),
              index: i + 1,
              fallbackStreamLang: activeLang,
            );
            return _sheetRow(
              active: active,
              leading: Icon(
                active ? Icons.graphic_eq_rounded : Icons.audiotrack_rounded,
                color: active ? const Color(0xFF38BDF8) : Colors.white54,
                size: 19,
              ),
              title: Text(
                info.title,
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
              subtitle: info.subtitle.isNotEmpty
                  ? Text(
                      info.subtitle,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11.5,
                      ),
                    )
                  : null,
              trailing: active
                  ? const Icon(Icons.check_rounded, color: Color(0xFF38BDF8))
                  : null,
              onTap: () {
                Navigator.pop(context);
                _player.setAudioTrack(a);
                if (AudioLanguagePriority.isOriginalNonSpanishTrack(
                  title: a.title,
                  language: a.language,
                )) {
                  _activeAudioLang = 'sub';
                  unawaited(
                    _autoEnableSpanishSubtitlesIfNeeded(_playGeneration),
                  );
                } else if (AudioLanguagePriority.isSpanishTrack(
                  title: a.title,
                  language: a.language,
                )) {
                  final norm = AudioLanguagePriority.normalizeLanguage(
                    '${a.title ?? ''} ${a.language ?? ''}',
                  );
                  if (norm.isNotEmpty) _activeAudioLang = norm;
                }
              },
            );
          }(),
      ],
      const Padding(
        padding: EdgeInsets.only(top: 12, bottom: 6),
        child: Text(
          'Subtítulos',
          style: TextStyle(
            color: Colors.white60,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.3,
          ),
        ),
      ),
      _sheetRow(
        active: _player.state.track.subtitle.id == 'no',
        leading: Icon(
          Icons.subtitles_off_rounded,
          color: _player.state.track.subtitle.id == 'no'
              ? const Color(0xFF38BDF8)
              : Colors.white54,
          size: 19,
        ),
        title: const Text(
          'Desactivados',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        trailing: _player.state.track.subtitle.id == 'no'
            ? const Icon(Icons.check_rounded, color: Color(0xFF38BDF8))
            : null,
        onTap: () {
          Navigator.pop(context);
          _player.setSubtitleTrack(SubtitleTrack.no());
        },
      ),
      for (var i = 0; i < subs.length; i++)
        () {
          final s = subs[i];
          final active = _player.state.track.subtitle.id == s.id;
          final info = AudioLanguagePriority.formatSubtitleTrackInfo(
            title: s.title,
            language: s.language,
            codec: s.codec,
            isDefault: s.isDefault ?? false,
            index: i + 1,
          );
          return _sheetRow(
            active: active,
            leading: Icon(
              Icons.subtitles_rounded,
              color: active ? const Color(0xFF38BDF8) : Colors.white54,
              size: 19,
            ),
            title: Text(
              info.title,
              style: TextStyle(
                color: Colors.white,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            subtitle: info.subtitle.isNotEmpty
                ? Text(
                    info.subtitle,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 11.5,
                    ),
                  )
                : null,
            trailing: active
                ? const Icon(Icons.check_rounded, color: Color(0xFF38BDF8))
                : null,
            onTap: () {
              Navigator.pop(context);
              _player.setSubtitleTrack(s);
            },
          );
        }(),
      if (_isVodMode && !widget.isTrailer)
        _sheetRow(
          active: false,
          leading: const Icon(
            Icons.cloud_download_outlined,
            color: Color(0xFF38BDF8),
            size: 20,
          ),
          title: const Text(
            'Buscar subtítulos en línea (Español)',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
          ),
          subtitle: const Text(
            'Descarga automática sincronizada',
            style: TextStyle(color: Colors.white54, fontSize: 11.5),
          ),
          onTap: () {
            Navigator.pop(context);
            _openExternalSubtitlesSheet();
          },
        ),
      if (_isVodMode) ...[
        const Padding(
          padding: EdgeInsets.only(top: 12, bottom: 6),
          child: Text(
            'Mejoras de sonido en vivo',
            style: TextStyle(
              color: Colors.white60,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
            ),
          ),
        ),
        StatefulBuilder(
          builder: (ctx, setAudioSheet) {
            final settings = AppSettingsService.instance;
            final isTv = TvModeService.instance.isTv;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _sheetRow(
                  active: settings.audioNormalize,
                  leading: Icon(
                    Icons.nights_stay_rounded,
                    color: settings.audioNormalize
                        ? const Color(0xFF38BDF8)
                        : Colors.white70,
                  ),
                  title: const Text(
                    'Modo Noche (Nivelar diálogos)',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: IgnorePointer(
                    child: ExcludeFocus(
                      child: Switch.adaptive(
                        value: settings.audioNormalize,
                        onChanged: (_) {},
                      ),
                    ),
                  ),
                  onTap: () async {
                    await settings.setAudioNormalize(!settings.audioNormalize);
                    setAudioSheet(() {});
                  },
                ),
                if (!isTv)
                  _sheetRow(
                    active: settings.spatialAudio,
                    leading: Icon(
                      Icons.spatial_audio_off_rounded,
                      color: settings.spatialAudio
                          ? const Color(0xFF38BDF8)
                          : Colors.white70,
                    ),
                    title: const Text(
                      'Audio Espacial (Spatializer / Atmos)',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      SpatialAudioService.instance.status.describeForUser(
                        userEnabled: settings.spatialAudio,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11,
                      ),
                    ),
                    trailing: IgnorePointer(
                      child: ExcludeFocus(
                        child: Switch.adaptive(
                          value: settings.spatialAudio,
                          onChanged: (_) {},
                        ),
                      ),
                    ),
                    onTap: () async {
                      await settings.setSpatialAudio(!settings.spatialAudio);
                      setAudioSheet(() {});
                    },
                  ),
              ],
            );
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
      isScrollControlled: true,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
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
    final ep = (_hasEpisodes &&
            _episodeIndex >= 0 &&
            _episodeIndex < widget.episodeList!.length)
        ? widget.episodeList![_episodeIndex]
        : null;
    final queryTitle = item?.title ?? _activeTitle;
    final searchFuture = ExternalSubtitleService.instance.search(
      title: queryTitle,
      year: item?.year ?? '',
      isSeries: _hasEpisodes || (item?.isSeries ?? false),
      seasonNumber: ep?.seasonNumber ?? 1,
      episodeNumber: ep?.episodeNumber ?? 1,
      language: 'es',
    );

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: FutureBuilder<List<ExternalSubtitleEntry>>(
          future: searchFuture,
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
                            final reqGen = _playGeneration;
                            Navigator.pop(ctx);
                            _showHudToast('Descargando subtítulo...');
                            final path = await ExternalSubtitleService.instance
                                .downloadToTempFile(entry);
                            if (!mounted || reqGen != _playGeneration) return;
                            if (path != null) {
                              await _player.setSubtitleTrack(
                                SubtitleTrack.uri(
                                  path,
                                  title: entry.label,
                                  language: entry.language,
                                ),
                              );
                              _showHudToast(
                                  'Subtítulo cargado: ${entry.language}');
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
    // Ordenar entradas preservando su índice original en widget.episodeList
    // (sin desincronizar _playEpisode) y agrupar limpiamente por temporada.
    final indexed = <({int origIdx, VodEpisode ep})>[
      for (var i = 0; i < eps.length; i++) (origIdx: i, ep: eps[i]),
    ]..sort((a, b) {
        final s = a.ep.seasonNumber.compareTo(b.ep.seasonNumber);
        return s != 0
            ? s
            : a.ep.episodeNumber.compareTo(b.ep.episodeNumber);
      });
    final seasons = indexed.map((e) => e.ep.seasonNumber).toSet().toList()
      ..sort();
    final currentSeason = (_episodeIndex >= 0 && _episodeIndex < eps.length)
        ? eps[_episodeIndex].seasonNumber
        : (seasons.isNotEmpty ? seasons.first : 1);
    var selectedSeason = currentSeason;
    final activeInSeason = indexed
        .where((e) => e.ep.seasonNumber == selectedSeason)
        .toList()
        .indexWhere((e) => e.origIdx == _episodeIndex);
    final initialOffset =
        activeInSeason > 2 ? (activeInSeason - 1) * 56.0 : 0.0;
    final sheetScrollCtl = ScrollController(initialScrollOffset: initialOffset);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final visible = indexed
              .where((e) => e.ep.seasonNumber == selectedSeason)
              .toList();
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (seasons.length > 1)
                    SizedBox(
                      height: 46,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                        itemCount: seasons.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (_, idx) {
                          final s = seasons[idx];
                          final sel = s == selectedSeason;
                          return ChoiceChip(
                            label: Text(
                              s == 0 ? 'Especiales' : 'Temporada $s',
                              style: TextStyle(
                                color: sel ? Colors.black : Colors.white70,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                            selected: sel,
                            selectedColor: Colors.white,
                            backgroundColor:
                                Colors.white.withValues(alpha: 0.08),
                            onSelected: (_) {
                              setSheetState(() => selectedSeason = s);
                              if (sheetScrollCtl.hasClients) {
                                sheetScrollCtl.jumpTo(0);
                              }
                            },
                          );
                        },
                      ),
                    ),
                  Flexible(
                    child: ListView.builder(
                      controller: sheetScrollCtl,
                      padding: const EdgeInsets.all(16),
                      itemCount: visible.length,
                      itemBuilder: (_, i) {
                        final entry = visible[i];
                        final ep = entry.ep;
                        final active = entry.origIdx == _episodeIndex;
                        return _sheetRow(
                          active: active,
                          leading: Icon(
                            active
                                ? Icons.play_arrow_rounded
                                : Icons.video_file_outlined,
                            color: active ? Colors.white : Colors.white54,
                          ),
                          title: Text(
                            'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.displayTitle}',
                            style: TextStyle(
                              color: active ? Colors.white : Colors.white70,
                              fontWeight:
                                  active ? FontWeight.w800 : FontWeight.w500,
                            ),
                          ),
                          onTap: () {
                            Navigator.pop(ctx);
                            _playEpisode(entry.origIdx);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(sheetScrollCtl.dispose);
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
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.68,
          ),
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
      ),
    );
  }
}
