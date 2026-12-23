part of 'player_screen.dart';

/// Gestión de idiomas de audio, subtítulos automáticos y carrera de servidores.
extension _PlayerAudioSubLogic on _PlayerScreenState {
  /// Busca y activa automáticamente subtítulos en español (embebidos primero y
  /// OpenSubtitles v3 en línea como respaldo) cuando se reproduce en idioma
  /// original y no hay subtítulos activos todavía.
  Future<void> _autoEnableSpanishSubtitlesIfNeeded(
    int gen, {
    bool forceSearch = false,
  }) async {
    if (!mounted || gen != _playGeneration) return;
    final activeSubId = _player.state.track.subtitle.id;
    if (activeSubId != 'no' && activeSubId != 'auto' && !forceSearch) {
      return;
    }

    // 1. Pista de subtítulos embebida en español (instantáneo).
    final embeddedSubs = _player.state.tracks.subtitle
        .where((s) => s.id != 'no' && s.id != 'auto')
        .toList();
    for (final s in embeddedSubs) {
      if (AudioLanguagePriority.isSpanishTrack(
        title: s.title,
        language: s.language,
      )) {
        try {
          await _player.setSubtitleTrack(s);
          return;
        } catch (_) {}
      }
    }

    // 2. Respaldo automático con subtítulos en línea (Español).
    final item = widget.vodItem;
    if (item == null || widget.isTrailer || widget.isPrivate) return;
    if (!forceSearch && _autoSubSearchGen == gen) return;
    _autoSubSearchGen = gen;

    final ep = (_hasEpisodes &&
            _episodeIndex >= 0 &&
            _episodeIndex < widget.episodeList!.length)
        ? widget.episodeList![_episodeIndex]
        : null;
    try {
      final results = await ExternalSubtitleService.instance.search(
        title: item.title,
        year: item.year,
        isSeries: item.isSeries,
        seasonNumber: ep?.seasonNumber ?? 1,
        episodeNumber: ep?.episodeNumber ?? 1,
        language: 'es',
      );
      if (!mounted || gen != _playGeneration || results.isEmpty) return;
      final curSub = _player.state.track.subtitle.id;
      if (curSub != 'no' && curSub != 'auto') return;

      final best = results.firstWhere(
        (e) =>
            AudioLanguagePriority.normalizeLanguage(e.language) == 'latino' ||
            AudioLanguagePriority.normalizeLanguage(e.language) == 'espanol' ||
            e.language.toLowerCase().contains('español') ||
            e.language.toLowerCase().contains('espanol') ||
            e.language.toLowerCase() == 'es',
        orElse: () => results.first,
      );
      final path =
          await ExternalSubtitleService.instance.downloadToTempFile(best);
      if (!mounted || gen != _playGeneration || path == null) return;
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(
          path,
          title: best.label.isNotEmpty ? best.label : 'Español',
          language: best.language.isNotEmpty ? best.language : 'es',
        ),
      );
      _showHudToast('Subtítulos en español activados');
    } catch (_) {}
  }

  /// Cambia entre Español Latino, Español e Idioma Original (Subtitulado)
  /// conservando el segundo exacto de reproducción. Primero verifica pistas de
  /// audio embebidas en el archivo actual (cambio instantáneo 0 ms con
  /// subtítulos automáticos en español); si no hay pista embebida, busca en los
  /// servidores cargados o resuelve al vuelo en fuentes alternas.
  Future<void> _switchAudioLanguage(String targetLang) async {
    final normTarget = AudioLanguagePriority.normalizeLanguage(targetLang);
    if (normTarget.isEmpty) return;
    final labelHuman = switch (normTarget) {
      'latino' => 'Español Latino',
      'espanol' => 'Español',
      'sub' => 'Original (Subtitulado)',
      _ => targetLang,
    };

    final reqEp = _episodeIndex;
    final prevPos = _effectiveResumePosition();
    final prevLang = _activeAudioLang;
    _activeAudioLang = normTarget;
    if (_hasNextEpisode) {
      NextEpisodePreloader.instance.cancel();
      _preloadTriggerTimer?.cancel();
      _preloadScheduledForCurrent = false;
    }
    unawaited(
      TvTasteProfileService.instance.recordAudioChoice(
        labelHuman,
        item: widget.vodItem,
      ),
    );

    // 0. Revisar si el video actual YA incluye una pista de audio embebida del
    //    idioma pedido (p. ej. multi-audio Latino + Inglés/Japonés).
    if (_hasVideo) {
      final embeddedAudios = _player.state.tracks.audio
          .where((a) => a.id != 'no' && a.id != 'auto')
          .toList();
      if (embeddedAudios.length > 1) {
        AudioTrack? embeddedMatch;
        if (normTarget == 'sub') {
          for (final a in embeddedAudios) {
            if (AudioLanguagePriority.isOriginalNonSpanishTrack(
              title: a.title,
              language: a.language,
            )) {
              embeddedMatch = a;
              break;
            }
          }
        } else {
          for (final a in embeddedAudios) {
            final meta = '${a.title ?? ''} ${a.language ?? ''}';
            if (AudioLanguagePriority.normalizeLanguage(meta) == normTarget) {
              embeddedMatch = a;
              break;
            }
          }
          if (embeddedMatch == null && normTarget == 'latino') {
            for (final a in embeddedAudios) {
              if (AudioLanguagePriority.isSpanishTrack(
                title: a.title,
                language: a.language,
              )) {
                embeddedMatch = a;
                break;
              }
            }
          }
        }
        if (embeddedMatch != null) {
          await _player.setAudioTrack(embeddedMatch);
          if (!mounted) return;
          if (normTarget == 'sub') {
            _showHudToast('Audio original con subtítulos en español');
            unawaited(
              _autoEnableSpanishSubtitlesIfNeeded(
                _playGeneration,
                forceSearch: true,
              ),
            );
          } else {
            await _player.setSubtitleTrack(SubtitleTrack.no());
            _showHudToast('Audio: $labelHuman');
          }
          return;
        }
      }
    }

    // 1. Buscar primero en los servidores ya resueltos para este título/episodio
    //    (omitiendo servidores que ya fallaron/expiraron en DeadStreamRegistry).
    final matchIdx = _activePlayables.indexWhere(
      (p) =>
          AudioLanguagePriority.normalizeLanguage(p.label) == normTarget &&
          !DeadStreamRegistry.instance.isDead(p.url),
    );
    if (matchIdx >= 0) {
      if (matchIdx == _current && _hasVideo) {
        if (normTarget == 'sub') {
          unawaited(_autoEnableSpanishSubtitlesIfNeeded(_playGeneration));
        }
        _showHudToast('Audio: $labelHuman');
        return;
      }
      if (prevPos > const Duration(seconds: 2)) {
        _resumePositionOverride = prevPos;
        _initialSeekDone = false;
        _initialSeekAttempts = 0;
      }
      _tried.clear();
      _triedCrossProviderFallback = false;
      _showHudToast('Cambiando audio a $labelHuman...');
      await _play(matchIdx);
      return;
    }

    // 2. Resolución cruzada entre fuentes (p. ej. Latino <-> Original/Sub).
    final item = widget.vodItem;
    if (item == null) {
      _activeAudioLang = prevLang;
      _showHudToast('$labelHuman no disponible aquí');
      return;
    }
    final ep = (_hasEpisodes &&
            _episodeIndex >= 0 &&
            _episodeIndex < widget.episodeList!.length)
        ? widget.episodeList![_episodeIndex]
        : null;
    _showHudToast('Buscando $labelHuman...');
    var fresh = await VodCatalogService()
        .resolveAllPlaybackSources(
          item,
          ep,
          null,
          normTarget,
        )
        .timeout(const Duration(seconds: 15), onTimeout: () => const []);
    if (!mounted || _episodeIndex != reqEp) return;
    var hasDesired = AudioLanguagePriority.hasDesiredLanguage(
      fresh,
      desiredLang: normTarget,
    );
    if (fresh.isEmpty || !hasDesired) {
      final alt = await VodCatalogService()
          .resolveAlternativeProviderSources(
            item,
            ep,
            null,
            normTarget,
          )
          .timeout(const Duration(seconds: 12), onTimeout: () => const []);
      if (!mounted || _episodeIndex != reqEp) return;
      if (alt.isNotEmpty) {
        final existing = fresh.map((s) => s.url).toSet();
        fresh = [
          ...alt,
          ...fresh.where((s) => existing.contains(s.url)),
        ];
        hasDesired = AudioLanguagePriority.hasDesiredLanguage(
          fresh,
          desiredLang: normTarget,
        );
      }
    }
    if (fresh.isEmpty || !hasDesired) {
      _activeAudioLang = prevLang;
      _showHudToast(
        ep != null
            ? '$labelHuman no disponible para este capítulo'
            : '$labelHuman no disponible para este título',
      );
      return;
    }
    if (prevPos > const Duration(seconds: 2)) {
      _resumePositionOverride = prevPos;
      _initialSeekDone = false;
      _initialSeekAttempts = 0;
    }
    _tried.clear();
    _triedCrossProviderFallback = false;
    _activePlayables = _prioritizePlayablesByAudio([
      for (final s in fresh)
        Playable(
          s.quality.isEmpty ? 'Servidor HD' : s.quality,
          s.url,
          headers: s.headers,
          subtitles: s.subtitles,
        ),
    ]);
    await _play(0);
  }

  List<Playable> _prioritizePlayablesByAudio(List<Playable> raw) {
    if (raw.length <= 1) return List<Playable>.of(raw);
    final desired = _desiredSessionAudioLang;
    final indexed = <(int idx, int rank, Playable p)>[
      for (var i = 0; i < raw.length; i++)
        (
          i,
          AudioLanguagePriority.rankForLabel(
            raw[i].label,
            desiredLang: desired,
          ),
          raw[i],
        ),
    ];
    indexed.sort((a, b) {
      if (a.$2 != b.$2) return a.$2.compareTo(b.$2);
      return a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$3];
  }

  int _audioRankOf(Playable p) => AudioLanguagePriority.rankForLabel(
        p.label,
        desiredLang: _desiredSessionAudioLang,
      );

  /// Carrera previa: deja en el índice 0 el servidor MÁS RÁPIDO del idioma
  /// preferido antes de abrir `libmpv`, para no arrancar en uno lento y
  /// tener que cambiar a mitad de la reproducción. Usa mediciones cacheadas
  /// de la resolución (0 ms) y sólo sondea lo que no se midió.
  Future<void> _preselectFastestServer() async {
    if (widget.isTrailer || !_isVodMode || _activePlayables.length < 2) return;
    final before = _activePlayables;
    final topRank = _audioRankOf(before.first);
    final sameLang = before.where((p) => _audioRankOf(p) == topRank).length;
    if (sameLang < 2) return;
    final needsNetwork = before
        .where((p) => _audioRankOf(p) == topRank)
        .take(4)
        .any((p) =>
            ServerRace.isRaceable(p.url) && ServerRace.cached(p.url) == null);
    if (needsNetwork && mounted) {
      _applyState(() => _statusMessage = 'Eligiendo el servidor más rápido...');
    }
    final sw = Stopwatch()..start();
    final ordered = await ServerRace.reorderTopGroup<Playable>(
      before,
      urlOf: (p) => p.url,
      headersOf: _PlayerScreenState._probeHeadersOf,
      rankOf: _audioRankOf,
      timeout: NetworkConfigService.instance.isCellular
          ? const Duration(milliseconds: 4500)
          : const Duration(milliseconds: 2800),
      dropInvalidIfValidExists: true,
    );
    if (!mounted || !identical(before, _activePlayables)) return;
    _activePlayables = ordered;
    debugPrint(
      '[ServerRace] ${sw.elapsedMilliseconds}ms '
      'primario=${PlaybackQualityAndTiming.hostLabelForUrl(ordered.first.url, fallback: '?')} '
      'cambio=${ordered.first.url != before.first.url}',
    );
  }

  /// Antes de cambiar de servidor por trabón, vuelve a medir los no probados
  /// del mismo idioma para saltar directo al más rápido (no en cadena).
  Future<void> _refreshUntriedRace() async {
    if (_activePlayables.length < 2) return;
    final curRank = (_current >= 0 && _current < _activePlayables.length)
        ? _audioRankOf(_activePlayables[_current])
        : null;
    final idx = <int>[
      for (var i = 0; i < _activePlayables.length; i++)
        if (!_tried.contains(i) &&
            (curRank == null || _audioRankOf(_activePlayables[i]) == curRank))
          i,
    ];
    if (idx.isEmpty) return;
    await ServerRace.rankIndices(
      [
        for (final i in idx)
          (
            url: _activePlayables[i].url,
            headers: _PlayerScreenState._probeHeadersOf(_activePlayables[i]),
            server: '',
          ),
      ],
      maxCandidates: 4,
      timeout: const Duration(milliseconds: 2200),
    );
  }

  void _flushTasteSession({bool completed = false}) {
    final item = widget.vodItem;
    if (item == null || _sessionTasteFlushed) return;
    final pos = _player.state.position.inSeconds.toDouble();
    final dur = _player.state.duration.inSeconds.toDouble();
    final watched = _sessionWatchedSec > pos ? _sessionWatchedSec : pos;
    if (!completed && watched < 20) return;
    _sessionTasteFlushed = true;
    final lang = _activeAudioLang.isNotEmpty
        ? _activeAudioLang
        : (_current >= 0 && _current < _activePlayables.length
            ? _activePlayables[_current].label
            : '');
    unawaited(
      TvTasteProfileService.instance.recordPlaybackSession(
        item: item,
        watchedSec: completed && dur > 0 ? dur : watched,
        durationSec: dur,
        audioLang: lang,
        completed: completed,
      ),
    );
  }

}
