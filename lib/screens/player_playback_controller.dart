part of 'player_screen.dart';

/// Controlador de apertura de flujos, failover multi-proveedor, bóveda offline y episodios.
extension _PlayerPlaybackController on _PlayerScreenState {
  bool get _canAutoRecoverMidPlayback {
    // Tráilers: nunca hacer failover a mitad de reproducción. Un tráiler es
    // corto (1–3 min) y cambiar de servidor en plena carga solo lo interrumpe;
    // mejor dejar que libmpv termine de-bufferizar el stream actual.
    if (widget.isTrailer) return false;
    if (_switchingMidPlayback || _resolving || _error != null) return false;
    if (_nextUntried() != null) return true;
    return _isVodMode && widget.vodItem != null && !_triedCrossProviderFallback;
  }

  /// Devuelve la posición real que el usuario espera conservar ante un cambio
  /// de servidor o reconexión: si hubo un seek manual reciente (< 25 s) y
  /// `libmpv` todavía reporta `< 8 s` (o aún no completó el salto), prevalece
  /// el destino del seek para impedir que jamás reinicie desde 0:00.
  Duration _effectiveResumePosition() {
    final pos = _player.state.position;
    final req = _lastRequestedSeekTarget;
    final reqAt = _lastRequestedSeekAt;
    if (req != null &&
        reqAt != null &&
        req > const Duration(seconds: 5) &&
        DateTime.now().difference(reqAt) < const Duration(seconds: 25)) {
      if (pos < const Duration(seconds: 8) ||
          (pos - req).abs() > const Duration(seconds: 15)) {
        return req;
      }
    }
    return pos;
  }

  /// `true` mientras el buffer actual pueda atribuirse a un seek reciente y no
  /// a una caída real del servidor.
  bool get _inSeekGrace {
    final at = _lastSeekAt;
    if (at == null) return false;
    return DateTime.now().difference(at) < _PlayerScreenState._seekGraceWindow;
  }

  /// Marca el timestamp del seek y cancela cualquier watchdog de rebuffer
  /// activo: el buffer que sigue es esperable tras un seek, no un stall.
  void _markSeek() {
    _lastSeekAt = DateTime.now();
    _rebufferTimer?.cancel();
    final now = DateTime.now();
    _rebufferTimestamps
        .removeWhere((t) => now.difference(t) > const Duration(seconds: 45));
    // Si ya estábamos en buffering cuando se inició el seek, libmpv puede no
    // re-emitir `buffering == true`: re-arma el watchdog para que un seek
    // colgado igual haga failover (sin contar timestamp, es gracia de seek).
    if (_buffering &&
        _hasVideo &&
        _isPlaying &&
        !_resolving &&
        _error == null &&
        !widget.isTrailer &&
        // Durante el arrastre del scrubber no se dispara failover: los seeks
        // rápidos a keyframe de la vista previa generan buffering esperable.
        _scrubbingMs == null) {
      final isCellular = NetworkConfigService.instance.isCellular;
      final graceRestanteMs =
          (_PlayerScreenState._seekGraceWindow - now.difference(_lastSeekAt!)).inMilliseconds;
      int waitMs = PlaybackQualityAndTiming.midPlaybackRebufferWaitMs(
        isCellular: isCellular,
      );
      if (graceRestanteMs + 3000 > waitMs) {
        waitMs = graceRestanteMs + 3000;
      }
      _rebufferTimer = Timer(Duration(milliseconds: waitMs), () {
        if (!mounted ||
            !_hasVideo ||
            !_buffering ||
            !_isPlaying ||
            _resolving) {
          return;
        }
        unawaited(_onMidPlaybackStall());
      });
    }
  }

  /// Guardián anti-trabado en plena reproducción:
  /// - En Wi-Fi: si el servidor se pausa >= 9s seguidos o 3 veces en 45s,
  ///   cambia automáticamente a un servidor más rápido conservando el segundo.
  /// - En datos móviles (`isCellular`): es mucho más tolerante (18s o 5 pausas
  ///   en 60s) y NUNCA abandona un servidor válido si no hay otro respaldo ya
  ///   verificado válido, evitando cortar reproducción por picos de señal móvil.
  void _armMidPlaybackRebufferWatchdog() {
    if (!_isVodMode || !_canAutoRecoverMidPlayback) return;
    // Durante el arrastre del scrubber el buffering es esperable (seeks de la
    // vista previa): no lo contamos como stall del servidor para no cortar la
    // reproducción ni cambiar de fuente en mitad del scrub.
    if (_scrubbingMs != null) return;
    final isCellular = NetworkConfigService.instance.isCellular;
    final stallWindow = PlaybackQualityAndTiming.midPlaybackStallWindow(
      isCellular: isCellular,
    );
    final stallLimit = PlaybackQualityAndTiming.midPlaybackStallCountThreshold(
      isCellular: isCellular,
    );
    final now = DateTime.now();
    _rebufferTimestamps
        .removeWhere((t) => now.difference(t) > stallWindow);

    // En gracia de seek el buffer es esperable: no lo contamos como stall del
    // servidor (evita que tres «+10s» disparen el umbral), pero sí armamos
    // el timer con un tope amplio para que un seek muerto igual haga failover.
    final inGrace = _inSeekGrace;
    if (!inGrace) {
      _rebufferTimestamps.add(now);
    }

    if (!inGrace && _rebufferTimestamps.length >= stallLimit) {
      _rebufferTimer?.cancel();
      unawaited(_onMidPlaybackStall());
      return;
    }

    int waitMs = PlaybackQualityAndTiming.midPlaybackRebufferWaitMs(
      isCellular: isCellular,
    );
    if (inGrace && _lastSeekAt != null) {
      final graceRestanteMs =
          (_PlayerScreenState._seekGraceWindow - now.difference(_lastSeekAt!)).inMilliseconds;
      if (graceRestanteMs + 3000 > waitMs) {
        waitMs = graceRestanteMs + 3000;
      }
    }

    _rebufferTimer?.cancel();
    _rebufferTimer = Timer(Duration(milliseconds: waitMs), () {
      if (!mounted || !_hasVideo || !_buffering || !_isPlaying || _resolving) {
        return;
      }
      unawaited(_onMidPlaybackStall());
    });
  }

  Future<void> _onMidPlaybackStall() async {
    if (!mounted || _switchingMidPlayback || _resolving) return;
    final isCellular = NetworkConfigService.instance.isCellular;
    // Si aún estamos en gracia de seek y el buffer sigue, puede ser del seek:
    // no cambies de servidor todavía; reprograma y reevalúa al expirar.
    if (_inSeekGrace && _buffering && _isPlaying) {
      final now = DateTime.now();
      final graceRestanteMs =
          (_PlayerScreenState._seekGraceWindow - now.difference(_lastSeekAt!)).inMilliseconds;
      int waitMs = PlaybackQualityAndTiming.midPlaybackRebufferWaitMs(
        isCellular: isCellular,
      );
      if (graceRestanteMs + 3000 > waitMs) {
        waitMs = graceRestanteMs + 3000;
      }
      _rebufferTimer?.cancel();
      _rebufferTimer = Timer(Duration(milliseconds: waitMs), () {
        if (!mounted ||
            !_hasVideo ||
            !_buffering ||
            !_isPlaying ||
            _resolving) {
          return;
        }
        unawaited(_onMidPlaybackStall());
      });
      return;
    }

    // En datos móviles, si el servidor actual YA reprodujo video válido, NO lo
    // abandonamos a ciegas por un pico de señal celular si no existe otro
    // servidor confirmado válido (evita saltar a servidores sin verificar y
    // terminar en pantalla de error).
    final verifiedBackup = _nextVerifiedUntried();
    if (!PlaybackQualityAndTiming.shouldSwitchServerOnMidPlaybackStall(
      isCellular: isCellular,
      hasVerifiedBackup: verifiedBackup != null,
    )) {
      _rebufferTimestamps.clear();
      _showHudToast('Señal móvil lenta · cargando buffer...');
      return;
    }

    _switchingMidPlayback = true;
    _rebufferTimer?.cancel();
    try {
      // Penalizar suavemente el servidor actual; en datos móviles NO envenenar
      // DeadStreamRegistry porque un servidor que ya entregó video sigue vivo.
      if (_current >= 0 && _current < _activePlayables.length) {
        final failedUrl = _activePlayables[_current].url;
        StreamHostHealth.instance.recordStallOrTimeout(failedUrl);
        if (!isCellular) {
          DeadStreamRegistry.instance.recordDead(failedUrl);
        }
      }

      // Conservar el segundo exacto donde se pausó (o el destino del último
      // seek manual si libmpv aún estaba saltando o se reinició a 0:00).
      final pos = _effectiveResumePosition();
      if (pos > const Duration(seconds: 5)) {
        _resumePositionOverride = pos;
        _initialSeekDone = false;
        _initialSeekAttempts = 0;
      }

      if (isCellular) {
        // En datos móviles usamos directo el respaldo YA verificado válido sin
        // gastar tráfico en carreras extra ni raspados cross-provider.
        if (verifiedBackup != null) {
          _showHudToast('Cambiando a servidor alterno...');
          await _play(verifiedBackup);
        }
        return;
      }

      await _refreshUntriedRace();
      if (!mounted) return;
      final next = _nextVerifiedUntried() ?? _nextUntried();
      if (next != null) {
        _showHudToast('Cambiando a un servidor más rápido...');
        await _play(next);
        return;
      }

      if (await _tryCrossProviderFailover()) {
        return;
      }
    } finally {
      _switchingMidPlayback = false;
    }
  }

  Future<bool> _tryCrossProviderFailover() async {
    if (!_isVodMode || widget.vodItem == null || _triedCrossProviderFallback) {
      return false;
    }
    _triedCrossProviderFallback = true;
    final item = widget.vodItem!;
    final ep = (_hasEpisodes &&
            _episodeIndex >= 0 &&
            _episodeIndex < widget.episodeList!.length)
        ? widget.episodeList![_episodeIndex]
        : null;
    final startGen = _playGeneration;
    final startEp = _episodeIndex;
    _showHudToast('Buscando un servidor más rápido...');

    final altSources =
        await VodCatalogService().resolveAlternativeProviderSources(
      item,
      ep,
      null,
      _desiredSessionAudioLang,
    );
    if (!mounted ||
        altSources.isEmpty ||
        _episodeIndex != startEp ||
        _playGeneration != startGen) {
      return false;
    }

    final existingUrls = _activePlayables.map((p) => p.url).toSet();
    final fresh = _prioritizePlayablesByAudio(<Playable>[
      for (final s in altSources)
        if (existingUrls.add(s.url))
          Playable(
            s.quality.isEmpty ? 'Servidor HD' : s.quality,
            s.url,
            headers: s.headers,
            subtitles: s.subtitles,
          ),
    ]);
    if (fresh.isEmpty) return false;

    final startIndex = _activePlayables.length;
    _activePlayables = [..._activePlayables, ...fresh];
    await _play(startIndex);
    return true;
  }

  void _failoverOrShowError(String reason) {
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _smartSkipDeferred.cancel();
    _subtitleDeferred.cancel();
    // Preservar el segundo exacto de reproducción (o el destino del último seek
    // manual) antes de cambiar de servidor para no reiniciar jamás desde 0:00.
    if (_isVodMode) {
      final pos = _effectiveResumePosition();
      if (pos > const Duration(seconds: 5)) {
        _resumePositionOverride = pos;
        _initialSeekDone = false;
        _initialSeekAttempts = 0;
      }
    }
    final isCellular = NetworkConfigService.instance.isCellular;
    final isTimeout = reason.toLowerCase().contains('tiempo de espera');
    if (_current >= 0 && _current < _activePlayables.length) {
      final failedUrl = _activePlayables[_current].url;
      StreamHostHealth.instance.recordStallOrTimeout(failedUrl);
      // En datos móviles un timeout puntual no significa que el servidor esté
      // muerto permanentemente: no lo bloqueamos en DeadStreamRegistry.
      if (!(isCellular && isTimeout)) {
        DeadStreamRegistry.instance.recordDead(failedUrl);
      }
      if (_isLiveChannelMode &&
          _hasChannels &&
          _channelIndex >= 0 &&
          _channelIndex < widget.channelList!.length) {
        final ch = widget.channelList![_channelIndex];
        InutixTvChannelHealthService.instance.recordOutcome(
          channelId: ch.id,
          channelName: ch.name,
          sourceIndex: _current,
          sourceUrl: failedUrl,
          ok: false,
          errorCode: InutixTvChannelHealthService.classifyFailureReason(reason),
        );
      }
    }
    final next = _nextUntried();
    if (next != null) {
      _tried.add(next);
      _showHudToast('Cambiando a un servidor más rápido...');
      _play(next);
    } else if (_isVodMode &&
        widget.vodItem != null &&
        !_triedCrossProviderFallback) {
      unawaited(_tryCrossProviderFailover().then((recovered) {
        if (!recovered && mounted && !_hasVideo) {
          _applyState(() {
            _error =
                'No fue posible reproducir este título en este momento.\nIntenta reintentar o prueba otro episodio.';
            _buffering = false;
            _hasVideo = false;
          });
        }
      }));
    } else {
      _applyState(() {
        _error = _isVodMode
            ? 'No fue posible reproducir este título en este momento.\nIntenta reintentar o prueba otro episodio.'
            : 'No fue posible conectar con este canal en este momento.\nIntenta reintentar o elige otro canal.';
        _buffering = false;
        _hasVideo = false;
      });
    }
  }

  void _tryInitialSeek() {
    if (_initialSeekDone) return;
    final overridePos = _resumePositionOverride;
    final target = overridePos ?? widget.initialPosition;
    if (target != null && target > const Duration(seconds: 5)) {
      final gen = _playGeneration;
      final dur = _player.state.duration;
      // Si el demuxer aún no conoce la duración real (HLS/proxy recién abierto),
      // diferimos el salto hasta 4 veces antes de ejecutarlo a ciegas, sin perder
      // jamás la posición de reanudación.
      if (dur == Duration.zero && _initialSeekAttempts < 4) {
        _initialSeekAttempts++;
        Future.delayed(const Duration(milliseconds: 350), () {
          if (!mounted || gen != _playGeneration || _initialSeekDone) return;
          _tryInitialSeek();
        });
        return;
      }
      _initialSeekDone = true;
      _initialSeekAttempts = 0;
      _resumePositionOverride = null;
      Future.delayed(const Duration(milliseconds: 220), () {
        if (!mounted || gen != _playGeneration) return;
        final latestDur = _player.state.duration;
        if (latestDur == Duration.zero ||
            target < latestDur - const Duration(seconds: 10)) {
          _showHudToast(overridePos != null
              ? 'Continuando en ${_fmt(target)}'
              : 'Reanudando en ${_fmt(target)}');
          unawaited(_commitSeekAndResume(target, resumePlayback: false));
        }
      });
    } else {
      _initialSeekDone = true;
      _initialSeekAttempts = 0;
    }
  }

  /// Verifica si el error `Failed to open <url>` corresponde únicamente a un
  /// archivo de subtítulos externo (y no al stream de video/audio principal).
  bool _benignError(String msg) {
    if (PlayerScreen.isBenignPlaybackError(msg)) return true;
    final l = msg.toLowerCase();
    if (l.contains('can not open external file') &&
        (l.contains('timedtext') ||
            l.contains('.vtt') ||
            l.contains('.srt') ||
            l.contains('sub'))) {
      return true;
    }
    return false;
  }

  /// Siguiente servidor YA VERIFICADO VÁLIDO en `ServerRace` del mismo idioma
  /// (devuelve `null` si ningún respaldo no probado tiene sonda válida en caché).
  int? _nextVerifiedUntried() {
    int? best;
    var bestScore = double.negativeInfinity;
    final curRank = (_current >= 0 && _current < _activePlayables.length)
        ? _audioRankOf(_activePlayables[_current])
        : null;
    for (var i = 0; i < _activePlayables.length; i++) {
      if (_tried.contains(i)) continue;
      final p = _activePlayables[i];
      if (curRank != null && _audioRankOf(p) != curRank) continue;
      if (DeadStreamRegistry.instance.isDead(p.url)) continue;
      final m = ServerRace.cached(p.url);
      if (m != null && m.probe.isValid && m.score > bestScore) {
        best = i;
        bestScore = m.score;
      }
    }
    return best;
  }

  /// Siguiente servidor a intentar: el MÁS RÁPIDO medido (caché de la
  /// carrera) del mismo idioma que el actual; si no hay mediciones, el
  /// siguiente en orden (que ya viene priorizado por idioma), omitiendo
  /// servidores que `ServerRace` ya confirmó inválidos si existen otros.
  int? _nextUntried() {
    final verified = _nextVerifiedUntried();
    if (verified != null) return verified;
    int? firstHealthyUntried;
    int? firstUntried;
    for (var i = 0; i < _activePlayables.length; i++) {
      if (_tried.contains(i)) continue;
      firstUntried ??= i;
      final m = ServerRace.cached(_activePlayables[i].url);
      final confirmedInvalid =
          m != null && m.probe.status == StreamValidationStatus.invalid;
      if (!confirmedInvalid && firstHealthyUntried == null) {
        firstHealthyUntried = i;
      }
    }
    return firstHealthyUntried ?? firstUntried;
  }

  /// Programa la precarga silenciosa de los primeros ~2-3 min del siguiente
  /// episodio (Series y Anime) tras 6s de reproducción estable.
  void _scheduleNextEpisodePreload() {
    if (_preloadScheduledForCurrent) return;
    if (!_hasNextEpisode || widget.vodItem == null) return;
    if (!AppSettingsService.instance.preloadNextEpisode) return;
    // En datos móviles priorizamos 100% el stream activo: no precargamos N+1.
    if (NetworkConfigService.instance.isCellular) return;

    _preloadScheduledForCurrent = true;
    _preloadTriggerTimer?.cancel();
    final nextEp = widget.episodeList![_episodeIndex + 1];
    final item = widget.vodItem!;
    // Si el siguiente episodio ya está en la bóveda offline, ya es instantáneo (0 MB de red)
    if (OfflineVaultService.instance.findCompletedEpisode(
          item.id,
          nextEp.seasonNumber,
          nextEp.episodeNumber,
        ) !=
        null) {
      return;
    }
    _preloadTriggerTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted || _error != null) return;
      unawaited(
        NextEpisodePreloader.instance.preloadNext(
          item: item,
          nextEpisode: nextEp,
          preferredAudioLang: _desiredSessionAudioLang,
        ),
      );
    });
  }

  Future<void> _startMovieCheckingVaultFirst() async {
    final item = widget.vodItem!;
    if (await _tryOpenOfflineMovie(item, applyInitialSeek: true)) return;
    if (!mounted) return;
    if (_activePlayables.isNotEmpty) {
      await _preselectFastestServer();
      if (!mounted) return;
      await _play(0);
    } else {
      await _resolveAndPlayVodItem(item, applyInitialSeek: true);
    }
  }

  Future<void> _startEpisodeCheckingVaultFirst() async {
    final item = widget.vodItem!;
    final ep = widget.episodeList![_episodeIndex];
    if (await _tryOpenOfflineEpisode(
      item,
      ep,
      _episodeIndex,
      applyInitialSeek: true,
    )) {
      return;
    }
    if (!mounted) return;
    if (_activePlayables.isNotEmpty) {
      await _preselectFastestServer();
      if (!mounted) return;
      await _play(0);
    } else {
      await _playEpisode(_episodeIndex, applyInitialSeek: true);
    }
  }

  Future<bool> _tryOpenOfflineMovie(
    VodItem item, {
    bool applyInitialSeek = false,
  }) async {
    await OfflineVaultService.instance.initialize();
    final entry = OfflineVaultService.instance.findCompletedMovie(item.id);
    if (entry == null) return false;
    final handle = await OfflineVaultService.instance.openVaultPlayback(entry);
    if (!mounted || handle == null) return false;

    _activePlayables = [
      Playable(
        'Sin conexión',
        handle.localUrl,
        subtitles: handle.subtitles,
      ),
    ];
    if (!applyInitialSeek) _initialSeekDone = true;
    _showHudToast('Reproduciendo sin conexión');
    await _play(
      0,
      preloadedSessionId: handle.sessionId,
      preloadedLocalUrl: handle.localUrl,
    );
    return true;
  }

  Future<bool> _tryOpenOfflineEpisode(
    VodItem item,
    VodEpisode ep,
    int index, {
    bool applyInitialSeek = false,
  }) async {
    await OfflineVaultService.instance.initialize();
    final entry = OfflineVaultService.instance.findCompletedEpisode(
      item.id,
      ep.seasonNumber,
      ep.episodeNumber,
    );
    if (entry == null) return false;
    final handle = await OfflineVaultService.instance.openVaultPlayback(entry);
    if (!mounted || handle == null) return false;

    _applyState(() {
      _episodeIndex = index;
      _activeSubtitle =
          'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.title}';
      _resetSmartSkipForNewEpisode();
      _nextOverlayDismissed = false;
      _tried.clear();
    });
    _activePlayables = [
      Playable(
        'Sin conexión',
        handle.localUrl,
        subtitles: handle.subtitles,
      ),
    ];
    if (!applyInitialSeek) _initialSeekDone = true;
    _showHudToast('Ep. ${ep.episodeNumber} sin conexión');
    await _play(
      0,
      preloadedSessionId: handle.sessionId,
      preloadedLocalUrl: handle.localUrl,
    );
    return true;
  }

  bool _enforcePlaybackLicenseGuard({bool isOfflineLocal = false}) {
    final verdict = LicenseGuard.check(
      isOfflineLocal
          ? ProtectedFeature.vodPlaybackOffline
          : ProtectedFeature.vodPlaybackOnline,
    );
    if (verdict.allowed) return true;
    final reason = verdict.reason.isNotEmpty
        ? verdict.reason
        : 'Tu licencia no está autorizada para reproducir en este dispositivo.';
    if (mounted) {
      _applyState(() {
        _resolving = false;
        _buffering = false;
        _hasVideo = false;
        _error = reason;
      });
    }
    return false;
  }

  Future<void> _play(
    int index, {
    String? preloadedSessionId,
    String? preloadedLocalUrl,
  }) async {
    if (index < 0 || index >= _activePlayables.length) {
      if (mounted) {
        _applyState(() {
          _buffering = false;
          _hasVideo = false;
          _error = _isVodMode
              ? 'No fue posible reproducir este título en este momento.\nIntenta reintentar o prueba otro episodio.'
              : 'No fue posible conectar con este canal en este momento.\nIntenta reintentar o elige otro canal.';
        });
      }
      return;
    }
    final gen = ++_playGeneration;
    final playable = _activePlayables[index];
    if (_activeAudioLang.isEmpty) {
      final detected = AudioLanguagePriority.normalizeLanguage(playable.label);
      if (detected.isNotEmpty) _activeAudioLang = detected;
    }
    final publicLabel = PlayerScreen.publicServerLabel(index, playable.label);
    final isOfflineLocal =
        preloadedLocalUrl != null && publicLabel == 'Sin conexión';
    if (!_enforcePlaybackLicenseGuard(isOfflineLocal: isOfflineLocal)) return;
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _smartSkipDeferred.cancel();
    _subtitleDeferred.cancel();
    _rebufferTimestamps.clear();
    _lastSeekAt = null;
    _seekOpGen++;
    _pendingVisualSeekTarget = null;
    _pendingVisualSeekUntil = null;
    _tried.add(index);
    if (!_switchTotalSw.isRunning) {
      _switchTotalSw
        ..reset()
        ..start();
      _lastResolveMs = 0;
    }
    _loadSw
      ..reset()
      ..start();
    _timingLoggedForCurrent = false;
    _activeTimingSrc = PlaybackQualityAndTiming.hostLabelForUrl(
      playable.url,
      fallback: publicLabel,
    );
    if (index != _current) {
      _seekDemuxerRecoveryCount = 0;
    }
    _applyState(() {
      _current = index;
      _resolving = false;
      _buffering = true;
      _hasVideo = false;
      _error = null;
      _detectedQuality = '';
      _statusMessage = preloadedLocalUrl != null
          ? (publicLabel == 'Sin conexión'
              ? 'Cargando descarga sin conexión...'
              : 'Iniciando reproducción...')
          : PlayerScreen._neutralLoadingStatus(publicLabel);
    });

    // Guardián anti-pantalla-negra ARMADO ANTES de abrir proxy o `libmpv`:
    // si `registerHlsSession` o `_player.open()` se bloquean (p. ej. MediaCodec
    // colgado en Android TV), el temporizador dispara igual y jamás deja al
    // usuario atrapado indefinidamente en "Conectando...".
    final hasBackup = _nextUntried() != null ||
        (_isVodMode && widget.vodItem != null && !_triedCrossProviderFallback);
    final isCellular = NetworkConfigService.instance.isCellular;
    final initialWaitSec = PlaybackQualityAndTiming.startupWaitSeconds(
      isCellular: isCellular,
      isVod: _isVodMode,
      hasBackup: hasBackup,
    );
    var grantedActiveTrafficExtension = false;
    void armStartupWatchdog(int waitSec) {
      _stallTimer?.cancel();
      _stallTimer = Timer(Duration(seconds: waitSec), () {
        if (!mounted ||
            gen != _playGeneration ||
            _hasVideo ||
            _error != null ||
            _resolving) {
          return;
        }
        // Si el servidor YA respondió con duración, buffer o tráfico activo en
        // el proxy local, está descargando el primer segmento (típico en 4G/5G):
        // concedemos 1 prórroga automática en lugar de matar un servidor válido.
        final receivingMedia = _player.state.duration > Duration.zero ||
            _player.state.buffer > Duration.zero ||
            HlsStreamProxy.instance
                .hasActiveSessionTraffic(_activeProxySessionId);
        if (receivingMedia && !grantedActiveTrafficExtension) {
          grantedActiveTrafficExtension = true;
          final extraSec = isCellular ? 10 : 6;
          debugPrint(
            '[PlayerScreen] Servidor entregando media activa tras ${waitSec}s '
            '(cellular=$isCellular); prórroga de +${extraSec}s sin failover',
          );
          armStartupWatchdog(extraSec);
          return;
        }
        // Si todavía hay servidores de respaldo, primero hacemos failover de
        // servidor manteniendo hardware zero-copy (~5% CPU). Sólo caemos a
        // software (`vo=gpu/sw`) como último recurso para este flujo si ya no
        // quedan respaldos (p. ej. códec no soportado por hardware en TV).
        if (!hasBackup && _usingZeroCopyTv && !_didCodecFallbackForCurrent) {
          debugPrint(
            '[PlayerScreen] Sin respaldos y sin fotogramas tras ${waitSec}s '
            'en mediacodec_embed; intentando decodificador seguro (vo=gpu/sw)',
          );
          _recoverFromDeadlockedTvCodec(index, poisonProcessWide: false);
          return;
        }
        _failoverOrShowError('Tiempo de espera agotado');
      });
    }
    armStartupWatchdog(initialWaitSec);

    try {
      String urlToOpen = playable.url;
      String? externalAudioUrl;
      String? uaForExternalAudio;
      Map<String, String>? headersToOpen;
      if (playable.headers.isNotEmpty) {
        final copy = Map<String, String>.of(playable.headers);
        externalAudioUrl =
            copy.remove(YoutubeDirectResolver.kExternalAudioHeader);
        uaForExternalAudio = copy['User-Agent'];
        headersToOpen = copy.isEmpty ? null : copy;
      }

      // Liberar sesión de proxy anterior si es diferente a la nueva
      if (_activeProxySessionId != null &&
          _activeProxySessionId != preloadedSessionId) {
        HlsStreamProxy.instance.releaseSession(_activeProxySessionId);
        _activeProxySessionId = null;
      }

      if (preloadedLocalUrl != null && preloadedSessionId != null) {
        // ¡Cambio instantáneo! El siguiente episodio ya está pre-bufferizado en 127.0.0.1
        _activeProxySessionId = preloadedSessionId;
        urlToOpen = preloadedLocalUrl;
        headersToOpen = null;
      } else if (_isVodMode &&
          (StreamValidator.needsLocalHlsProxy(playable.url) ||
              NetworkConfigService.instance.restrictionsActive)) {
        // En VOD todo pasa por nuestro proxy local 127.0.0.1:
        // - HLS: normaliza segmentos .image/.png -> .ts y recorta cabeceras
        //   PNG falsas antes de entregarlos a libmpv.
        // - Archivos directos: sólo cuando la red tiene proxy o DNS seguro,
        //   para que libmpv nunca dependa del DNS de la red (127.0.0.1 no
        //   requiere resolver nada).
        final isHls = StreamValidator.needsLocalHlsProxy(playable.url);
        final fallbackMirrors = <HlsMirrorSource>[];
        if (isHls) {
          final currentLang =
              AudioLanguagePriority.normalizeLanguage(playable.label);
          for (var i = 0; i < _activePlayables.length; i++) {
            if (i == index) continue;
            final other = _activePlayables[i];
            if (DeadStreamRegistry.instance.isDead(other.url)) continue;
            if (!StreamValidator.needsLocalHlsProxy(other.url)) continue;
            final otherLang =
                AudioLanguagePriority.normalizeLanguage(other.label);
            // Solo usar como espejo de segmentos servidores del mismo idioma
            // para no mezclar doblajes en medio de una escena.
            if (currentLang.isNotEmpty &&
                otherLang.isNotEmpty &&
                otherLang != currentLang) {
              continue;
            }
            fallbackMirrors.add(
              HlsMirrorSource(url: other.url, headers: other.headers),
            );
          }
        }
        final proxyRegTimeout = Duration(
          seconds: PlaybackQualityAndTiming.proxyRegisterTimeoutSeconds(
            isCellular: isCellular,
          ),
        );
        final reg = isHls
            ? await HlsStreamProxy.instance
                .registerHlsSession(
                  upstreamUrl: playable.url,
                  headers: headersToOpen ?? const {},
                  tag: _activeTitle,
                  eagerWarmup: true,
                  fallbackMirrors: fallbackMirrors,
                )
                .timeout(proxyRegTimeout)
            : await HlsStreamProxy.instance
                .registerMp4Session(
                  upstreamUrl: playable.url,
                  headers: headersToOpen ?? const {},
                  tag: _activeTitle,
                  extension: PlayerScreen.directFileExtension(playable.url),
                )
                .timeout(proxyRegTimeout);
        if (!mounted || gen != _playGeneration) {
          HlsStreamProxy.instance.releaseSession(reg.sessionId);
          return;
        }
        _activeProxySessionId = reg.sessionId;
        urlToOpen = reg.localUrl;
        headersToOpen = null;
      }

      await _applyMpvProxyForUrl(urlToOpen);
      if (!mounted || gen != _playGeneration) return;

      final openTimeout = Duration(
        seconds: PlaybackQualityAndTiming.openTimeoutSeconds(
          isCellular: isCellular,
          isVod: _isVodMode,
        ),
      );
      await _player
          .open(
            Media(urlToOpen, httpHeaders: headersToOpen),
            play: true,
          )
          .timeout(openTimeout);
      if (!mounted || gen != _playGeneration) return;

      // Configura la misma fuente en el motor de miniaturas (lazy: solo abre el
      // decoder secundario cuando el usuario realmente arrastra la barra).
      if (_isVodMode && !widget.isTrailer) {
        _scrubThumbEngine.configureSource(
          urlToOpen,
          headers: headersToOpen,
        );
      }

      // Si el stream adaptativo trae pista de audio AAC externa (YouTube),
      // aseguramos el mismo User-Agent en libmpv y cargamos vía AudioTrack.uri
      // (comando nativo audio-add; nunca setProperty('audio-files') que parte por ':').
      if (externalAudioUrl != null && externalAudioUrl.isNotEmpty) {
        final uaForAudio = uaForExternalAudio ?? headersToOpen?['User-Agent'];
        unawaited(() async {
          try {
            if (uaForAudio != null &&
                uaForAudio.isNotEmpty &&
                _player.platform is NativePlayer) {
              await (_player.platform as NativePlayer)
                  .setProperty('user-agent', uaForAudio);
            }
            await _player.setAudioTrack(AudioTrack.uri(externalAudioUrl!));
          } catch (e) {
            ErrorTelemetryService.instance.recordNonFatal(
              'player_audio',
              e,
              context: 'setExternalAudioTrack',
            );
          }
        }());
      }

      final playableLang =
          AudioLanguagePriority.normalizeLanguage(playable.label);
      final effectiveAudioLang =
          playableLang.isNotEmpty ? playableLang : _activeAudioLang;
      final isHardsubAnimeSource = widget.isAnime &&
          (playable.url.contains('jkdesa') ||
              playable.url.contains('jkanime') ||
              playable.url.contains('playmudos') ||
              playable.url.contains('yourupload'));
      if (playable.subtitles.isNotEmpty &&
          effectiveAudioLang != 'latino' &&
          effectiveAudioLang != 'espanol') {
        final firstSub = playable.subtitles.first;
        final subDelay = NetworkConfigService.instance.isCellular
            ? NetworkConfigService.instance.cellularBackgroundSettleDelay
            : const Duration(milliseconds: 900);
        _subtitleDeferred.schedule(
          () {
            if (!mounted || gen != _playGeneration) return;
            try {
              _player.setSubtitleTrack(
                SubtitleTrack.uri(
                  firstSub.url,
                  title: firstSub.label.isNotEmpty ? firstSub.label : 'Español',
                  language: firstSub.language,
                ),
              );
            } catch (e) {
              ErrorTelemetryService.instance.recordNonFatal(
                'player_subtitle',
                e,
                context: 'setSubtitleTrack',
              );
            }
          },
          overrideDelay: subDelay,
        );
      } else if (_isVodMode &&
          !widget.isTrailer &&
          effectiveAudioLang == 'sub' &&
          !isHardsubAnimeSource) {
        // Fuente en idioma original sin subtítulos adjuntos: activar pista
        // embebida en español o buscar subtítulos en español automáticamente.
        _subtitleDeferred.schedule(
          () => unawaited(_autoEnableSpanishSubtitlesIfNeeded(gen)),
          overrideDelay: const Duration(milliseconds: 1400),
        );
      }
    } on TimeoutException catch (e) {
      if (!mounted || gen != _playGeneration) return;
      ErrorTelemetryService.instance.recordNonFatal(
        'player_open',
        e,
        context: 'timeout(idx=$index)',
      );
      if (_usingZeroCopyTv && !_didCodecFallbackForCurrent) {
        debugPrint(
          '[PlayerScreen] _player.open() excedió 8s en mediacodec_embed; '
          'recuperando en modo seguro (vo=gpu/sw)',
        );
        _recoverFromDeadlockedTvCodec(index, poisonProcessWide: true);
        return;
      }
      _failoverOrShowError('Tiempo de espera al abrir flujo');
    } catch (e, st) {
      if (!mounted || gen != _playGeneration) return;
      ErrorTelemetryService.instance.recordNonFatal(
        'player_open',
        e,
        stackTrace: st,
        context: 'openStream(idx=$index)',
      );
      _failoverOrShowError('Error al abrir flujo');
    }
  }

  Future<void> _resolveAndPlayVodItem(
    VodItem item, {
    bool applyInitialSeek = false,
  }) async {
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _smartSkipDeferred.cancel();
    _subtitleDeferred.cancel();
    _triedCrossProviderFallback = false;
    // 0. ¿Ya está descargada en la bóveda offline? 0 ms, 0 MB de datos móviles.
    if (await _tryOpenOfflineMovie(item, applyInitialSeek: applyInitialSeek)) {
      return;
    }
    if (!mounted) return;
    if (!_enforcePlaybackLicenseGuard(isOfflineLocal: false)) return;

    // 0.5. ¿Ya está PRECALENTADA desde VodDetailModal? Arranque instantáneo (<300 ms)!
    _applyState(() {
      _resolving = true;
      _buffering = true;
      _hasVideo = false;
      _error = null;
      _tried.clear();
      _statusMessage = 'Preparando reproducción...';
    });
    final warmed = await VodPlaybackWarmupService.instance.consumeOrAttach(
      item.id,
      waitIfInFlight: NetworkConfigService.instance.isCellular
          ? const Duration(seconds: 9)
          : const Duration(seconds: 6),
    );
    if (!mounted) {
      if (warmed != null && warmed.sessionId.isNotEmpty) {
        HlsStreamProxy.instance.releaseSession(warmed.sessionId);
      }
      return;
    }
    if (warmed != null && warmed.sources.isNotEmpty) {
      final rawPlayables = [
        for (final s in warmed.sources)
          Playable(
            s.quality.isEmpty ? 'Servidor HD' : s.quality,
            s.url,
            headers: s.headers,
            subtitles: s.subtitles,
          ),
      ];
      _activePlayables = _prioritizePlayablesByAudio(rawPlayables);
      if (!applyInitialSeek) _initialSeekDone = true;
      final hasPreloadedProxy =
          warmed.sessionId.isNotEmpty && warmed.localProxyUrl.isNotEmpty;
      final samePrimary = hasPreloadedProxy &&
          _activePlayables.isNotEmpty &&
          _activePlayables.first.url == warmed.sources.first.url;
      if (samePrimary) {
        await _play(
          0,
          preloadedSessionId: warmed.sessionId,
          preloadedLocalUrl: warmed.localProxyUrl,
        );
      } else {
        if (warmed.sessionId.isNotEmpty) {
          HlsStreamProxy.instance.releaseSession(warmed.sessionId);
        }
        await _play(0);
      }
      return;
    }

    _applyState(() {
      _statusMessage = 'Buscando servidores disponibles...';
    });

    final resolveSw = Stopwatch()..start();
    _switchTotalSw
      ..reset()
      ..start();
    _lastResolveMs = 0;

    final sources = await VodCatalogService().resolveAllPlaybackSources(
      item,
      null,
      (status) {
        if (mounted) {
          _applyState(
            () => _statusMessage = PlayerScreen.sanitizeStatusMessage(status),
          );
        }
      },
      _desiredSessionAudioLang,
    );
    _lastResolveMs = resolveSw.elapsedMilliseconds;

    if (!mounted) return;
    if (sources.isEmpty) {
      _applyState(() {
        _resolving = false;
        _buffering = false;
        _error =
            'Ningún servidor respondió con video válido para "${item.title}".';
      });
      return;
    }

    _activePlayables = _prioritizePlayablesByAudio([
      for (final s in sources)
        Playable(
          s.quality.isEmpty ? 'Servidor HD' : s.quality,
          s.url,
          headers: s.headers,
          subtitles: s.subtitles,
        ),
    ]);
    if (!applyInitialSeek) _initialSeekDone = true;
    await _preselectFastestServer();
    if (!mounted) return;
    await _play(0);
  }

  Future<void> _playEpisode(int index, {bool applyInitialSeek = false}) async {
    if (!_hasEpisodes || index < 0 || index >= widget.episodeList!.length) {
      return;
    }
    if (_hasVideo) {
      unawaited(_saveCurrentProgress(notifyListeners: false));
    }
    _flushTasteSession(completed: false);
    _sessionWatchedSec = 0;
    _sessionTasteFlushed = false;
    _cancelNextEpisodeCountdown();
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _smartSkipDeferred.cancel();
    _subtitleDeferred.cancel();
    _triedCrossProviderFallback = false;
    _didCodecFallbackForCurrent = false;
    _resumePositionOverride = null;
    _initialSeekDone = !applyInitialSeek;
    _initialSeekAttempts = 0;
    _lastRequestedSeekTarget = null;
    _preloadTriggerTimer?.cancel();
    _preloadScheduledForCurrent = false;
    _wasPlayingBeforeScrub = false;
    _scrubThumbBytes = null;
    _scrubThumbMs = null;
    _scrubThumbAtMs = null;
    _scrubSessionGen++;
    unawaited(_scrubThumbEngine.reset());

    final ep = widget.episodeList![index];
    final item = widget.vodItem;

    // 0. ¿Ya está descargado en la bóveda offline? 0 ms, 0 MB, Modo Avión 100 %.
    if (item != null) {
      if (await _tryOpenOfflineEpisode(
        item,
        ep,
        index,
        applyInitialSeek: applyInitialSeek,
      )) {
        return;
      }
      if (!mounted) return;
    }
    if (!_enforcePlaybackLicenseGuard(isOfflineLocal: false)) return;

    // 1. ¿Ya está PRECARGADO en segundo plano? ¡Salto instantáneo <300 ms!
    if (item != null) {
      final preloaded = NextEpisodePreloader.instance.consumeIfReady(
        item.id,
        ep,
        preferredAudioLang: _desiredSessionAudioLang,
      );
      if (preloaded != null && preloaded.sources.isNotEmpty) {
        _applyState(() {
          _episodeIndex = index;
          _activeSubtitle =
              'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.title}';
          _resetSmartSkipForNewEpisode();
          _nextOverlayDismissed = false;
          _tried.clear();
        });
        final rawPlayables = [
          for (final s in preloaded.sources)
            Playable(
              s.quality.isEmpty ? 'Servidor HD' : s.quality,
              s.url,
              headers: s.headers,
              subtitles: s.subtitles,
            ),
        ];
        _activePlayables = _prioritizePlayablesByAudio(rawPlayables);
        if (!applyInitialSeek) _initialSeekDone = true;
        final samePrimary = _activePlayables.isNotEmpty &&
            _activePlayables.first.url == preloaded.sources.first.url;
        if (samePrimary) {
          final mb = (preloaded.bytesCached / (1024 * 1024));
          _showHudToast(
            mb >= 0.5
                ? '⚡ Ep. ${ep.episodeNumber} precargado (${mb.toStringAsFixed(1)} MB) · al instante'
                : '⚡ Ep. ${ep.episodeNumber} listo al instante',
          );
          await _play(
            0,
            preloadedSessionId: preloaded.sessionId,
            preloadedLocalUrl: preloaded.localProxyUrl,
          );
        } else {
          HlsStreamProxy.instance.releaseSession(preloaded.sessionId);
          await _play(0);
        }
        return;
      }

      // 1.5. ¿Ya está PRECALENTADO desde VodDetailModal? Arranque instantáneo!
      final warmed = await VodPlaybackWarmupService.instance.consumeOrAttach(
        item.id,
        episode: ep,
        waitIfInFlight: NetworkConfigService.instance.isCellular
            ? const Duration(seconds: 9)
            : const Duration(seconds: 6),
      );
      if (!mounted) {
        if (warmed != null && warmed.sessionId.isNotEmpty) {
          HlsStreamProxy.instance.releaseSession(warmed.sessionId);
        }
        return;
      }
      if (warmed != null && warmed.sources.isNotEmpty) {
        _applyState(() {
          _episodeIndex = index;
          _activeSubtitle =
              'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.title}';
          _resetSmartSkipForNewEpisode();
          _nextOverlayDismissed = false;
          _tried.clear();
        });
        final rawPlayables = [
          for (final s in warmed.sources)
            Playable(
              s.quality.isEmpty ? 'Servidor HD' : s.quality,
              s.url,
              headers: s.headers,
              subtitles: s.subtitles,
            ),
        ];
        _activePlayables = _prioritizePlayablesByAudio(rawPlayables);
        if (!applyInitialSeek) _initialSeekDone = true;
        final hasPreloadedProxy =
            warmed.sessionId.isNotEmpty && warmed.localProxyUrl.isNotEmpty;
        final samePrimary = hasPreloadedProxy &&
            _activePlayables.isNotEmpty &&
            _activePlayables.first.url == warmed.sources.first.url;
        if (samePrimary) {
          await _play(
            0,
            preloadedSessionId: warmed.sessionId,
            preloadedLocalUrl: warmed.localProxyUrl,
          );
        } else {
          if (warmed.sessionId.isNotEmpty) {
            HlsStreamProxy.instance.releaseSession(warmed.sessionId);
          }
          await _play(0);
        }
        return;
      }
    }

    if (!mounted) return;
    _applyState(() {
      _episodeIndex = index;
      _activeSubtitle =
          'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.title}';
      _resolving = true;
      _buffering = true;
      _hasVideo = false;
      _error = null;
      _resetSmartSkipForNewEpisode();
      _nextOverlayDismissed = false;
      _tried.clear();
      _statusMessage = 'Resolviendo Episodio ${ep.episodeNumber}...';
    });

    if (ep.sources.isNotEmpty) {
      _activePlayables = _prioritizePlayablesByAudio([
        for (final s in ep.sources)
          Playable(
            s.quality.isEmpty ? 'Servidor HD' : s.quality,
            s.url,
            headers: s.headers,
            subtitles: s.subtitles,
          ),
      ]);
      if (!applyInitialSeek) _initialSeekDone = true;
      await _preselectFastestServer();
      if (!mounted) return;
      await _play(0);
      return;
    }

    if (item == null) {
      _applyState(() {
        _resolving = false;
        _buffering = false;
        _error = 'No se encontraron fuentes para este episodio.';
      });
      return;
    }

    final epResolveSw = Stopwatch()..start();
    _switchTotalSw
      ..reset()
      ..start();
    _lastResolveMs = 0;

    final sources = await VodCatalogService().resolveAllPlaybackSources(
      item,
      ep,
      (status) {
        if (mounted) {
          _applyState(
            () => _statusMessage = PlayerScreen.sanitizeStatusMessage(status),
          );
        }
      },
      _desiredSessionAudioLang,
    );
    _lastResolveMs = epResolveSw.elapsedMilliseconds;

    if (!mounted) return;
    if (sources.isEmpty) {
      _applyState(() {
        _resolving = false;
        _buffering = false;
        _error =
            'Ningún servidor respondió para T${ep.seasonNumber}·E${ep.episodeNumber}.\nPrueba el siguiente episodio o reintenta.';
      });
      return;
    }

    _activePlayables = _prioritizePlayablesByAudio([
      for (final s in sources)
        Playable(
          s.quality.isEmpty ? 'Servidor HD' : s.quality,
          s.url,
          headers: s.headers,
          subtitles: s.subtitles,
        ),
    ]);
    if (!applyInitialSeek) _initialSeekDone = true;
    await _preselectFastestServer();
    if (!mounted) return;
    await _play(0);
  }

  Future<void> _playChannelAt(int index) async {
    if (!_hasChannels) return;
    _switchTotalSw
      ..reset()
      ..start();
    _lastResolveMs = 0;
    final safeIdx =
        ((index % widget.channelList!.length) + widget.channelList!.length) %
            widget.channelList!.length;
    final ch = widget.channelList![safeIdx];
    _channelIndex = safeIdx;
    _activeTitle = ch.name;
    _activeSubtitle = ch.group;
    _tried.clear();
    _activePlayables = [
      for (final s in ch.sources)
        Playable(
          s.quality.isEmpty ? 'Señal En Vivo' : s.quality,
          s.url,
          headers: s.headers,
        ),
    ];
    if (_activePlayables.isEmpty) {
      _applyState(() {
        _error = 'Este canal no tiene señales disponibles.';
        _buffering = false;
      });
      return;
    }
    await _play(0);
  }

  void _startNextEpisodeCountdown({int seconds = 5}) {
    _nextCountdownTimer?.cancel();
    _applyState(() {
      _nextOverlayVisible = true;
      _nextCountdown = seconds;
    });
    _nextCountdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_nextCountdown <= 1) {
        t.cancel();
        _playEpisode(_episodeIndex + 1);
      } else {
        _applyState(() => _nextCountdown--);
      }
    });
  }

  void _cancelNextEpisodeCountdown({bool dismiss = false}) {
    _nextCountdownTimer?.cancel();
    if (mounted) {
      _applyState(() {
        _nextOverlayVisible = false;
        if (dismiss) _nextOverlayDismissed = true;
      });
    }
  }

}
