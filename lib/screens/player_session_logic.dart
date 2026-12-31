part of 'player_screen.dart';

extension _PlayerSessionLogic on _PlayerScreenState {
  void _onVideoReady() {
    if (!mounted) return;
    _smartSkipDeferred.schedule(() {
      if (!mounted) return;
      unawaited(_resolveSmartSkipSegments());
    });
    _syncNativeMediaSession(isPlaying: _player.state.playing);
    if (_isLiveChannelMode &&
        _hasChannels &&
        _channelIndex >= 0 &&
        _channelIndex < widget.channelList!.length &&
        _current >= 0 &&
        _current < _activePlayables.length) {
      final ch = widget.channelList![_channelIndex];
      InutixTvChannelHealthService.instance.recordOutcome(
        channelId: ch.id,
        channelName: ch.name,
        sourceIndex: _current,
        sourceUrl: _activePlayables[_current].url,
        ok: true,
        startupMs: _loadSw.elapsedMilliseconds,
      );
    }
    if (_isVodMode && WatchPartyService.instance.isInRoom) {
      if (WatchPartyService.instance.isHost) {
        _publishWatchPartyState(force: true);
      } else {
        _applyWatchPartyGuestSync();
      }
    }
    if (TvModeService.instance.isTv) {
      if (_isLiveChannelMode) {
        _showTvLiveBanner();
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_showControls && !_tvChannelDrawerOpen) {
          _focusNode.requestFocus();
        }
      });
    } else if (_showControls) {
      _resetHideTimer();
    }
  }

  void _setShowControls(bool show) {
    if (!mounted) return;
    _applyState(() {
      _showControls = show;
      if (show) {
        _tvSeekBarVisible = false;
        _tvLiveBannerVisible = false;
      }
    });
    if (show) {
      _resetHideTimer();
      if (TvModeService.instance.isTv) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _showControls) {
            if (_canShowCenterPlaybackControls) {
              _playPauseFocusNode.requestFocus();
            } else {
              _focusNode.requestFocus();
            }
          }
        });
      }
    } else {
      _hideTimer?.cancel();
      if (TvModeService.instance.isTv) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_showControls && !_tvChannelDrawerOpen) {
            _focusNode.requestFocus();
          }
        });
      }
    }
  }

  void _showTvSeekBar() {
    _tvSeekBarTimer?.cancel();
    if (!mounted) return;
    if (!_tvSeekBarVisible) {
      _applyState(() => _tvSeekBarVisible = true);
    }
    _tvSeekBarTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) _applyState(() => _tvSeekBarVisible = false);
    });
  }

  void _showTvLiveBanner() {
    _tvLiveBannerTimer?.cancel();
    if (!mounted) return;
    _applyState(() => _tvLiveBannerVisible = true);
    _tvLiveBannerTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) _applyState(() => _tvLiveBannerVisible = false);
    });
  }

  void _resetHideTimer() {
    _hideTimer?.cancel();
    if (_isLocked) return;
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _isPlaying && _hasVideo && _error == null) {
        _setShowControls(false);
      }
    });
  }

  void _toggleControls() {
    if (_isLocked) {
      _applyState(() => _showControls = !_showControls);
      return;
    }
    _setShowControls(!_showControls);
  }

  void _showHudToast(String text) {
    _hudToastTimer?.cancel();
    _applyState(() => _hudToast = text);
    _hudToastTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) _applyState(() => _hudToast = null);
    });
  }

  Future<void> _syncRemoteTvState() async {
    await TvRemoteService.instance.reportTvPlayback(
      isPlaying: _player.state.playing,
      title: _activeTitle,
      subtitle: widget.subtitle,
      poster: widget.posterUrl,
      isLive: !_isVodMode,
      positionSec: _player.state.position.inSeconds,
      durationSec: _player.state.duration.inSeconds,
      volume: _player.state.volume.round().clamp(0, 100),
      episodeIndex: _hasEpisodes ? _episodeIndex : 0,
      episodeCount: _hasEpisodes ? widget.episodeList!.length : 0,
      speed: _player.state.rate,
    );
  }

  String _fmtDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  void _handleRemoteCommand(TvRemoteCommand cmd) {
    if (!mounted) return;
    switch (cmd.action) {
      case 'toggle_play':
        _player.playOrPause();
        _showHudToast(_player.state.playing ? 'Pausa' : 'Reproduciendo');
        unawaited(_syncRemoteTvState());
        break;
      case 'pause':
        _player.pause();
        _showHudToast('Pausado desde tu celular');
        unawaited(_syncRemoteTvState());
        break;
      case 'play':
        _player.play();
        _showHudToast('Reproduciendo');
        unawaited(_syncRemoteTvState());
        break;
      case 'seek_relative':
        final sec = (cmd.payload['seconds'] as num?)?.toInt() ?? 10;
        _seekRelative(sec);
        unawaited(_syncRemoteTvState());
        break;
      case 'volume_delta':
        final delta = (cmd.payload['delta'] as num?)?.toDouble() ?? 10;
        final nextVol = (_player.state.volume + delta).clamp(0.0, 100.0);
        _player.setVolume(nextVol);
        _showHudToast('Volumen: ${nextVol.round()}%');
        unawaited(_syncRemoteTvState());
        break;
      case 'next_channel':
        if (_hasChannels) {
          _playChannelAt((_channelIndex + 1) % widget.channelList!.length);
        }
        break;
      case 'prev_channel':
        if (_hasChannels) {
          final len = widget.channelList!.length;
          _playChannelAt((_channelIndex - 1 + len) % len);
        }
        break;
      case 'next_episode':
        if (_hasEpisodes && _episodeIndex + 1 < widget.episodeList!.length) {
          _playEpisode(_episodeIndex + 1);
        }
        break;
      case 'dpad_left':
        _seekRelative(-10);
        unawaited(_syncRemoteTvState());
        break;
      case 'dpad_right':
        _seekRelative(10);
        unawaited(_syncRemoteTvState());
        break;
      case 'dpad_center':
      case 'select':
        _player.playOrPause();
        _showHudToast(_player.state.playing ? 'Pausa' : 'Reproduciendo');
        unawaited(_syncRemoteTvState());
        break;
      case 'dpad_up':
      case 'dpad_down':
        _toggleControls();
        break;
      case 'seek_absolute':
        final posSec = (cmd.payload['positionSec'] as num?)?.toInt() ?? 0;
        final target = Duration(
            seconds: posSec.clamp(0, _player.state.duration.inSeconds));
        _markSeek();
        _player.seek(target);
        _showHudToast('${_fmtDuration(target)} ⏩');
        unawaited(_syncRemoteTvState());
        break;
      case 'set_speed':
        final spd = (cmd.payload['speed'] as num?)?.toDouble() ?? 1.0;
        final clamped = spd.clamp(0.25, 3.0);
        _player.setRate(clamped);
        _showHudToast(
            '${clamped == clamped.truncateToDouble() ? clamped.toInt() : clamped}x ⏩');
        unawaited(_syncRemoteTvState());
        break;
      case 'prev_episode':
        if (_hasEpisodes && _episodeIndex > 0) {
          _playEpisode(_episodeIndex - 1);
        }
        break;
      case 'back':
      case 'stop':
        Navigator.of(context).maybePop();
        break;
    }
  }

  void _resetSmartSkipForNewEpisode() {
    _smartSkipReqId++;
    _introSkipped = false;
    _skippedKinds.clear();
    _smartSkipSegments = const [];
    _activeSkipSegmentNotifier.value = null;
    _manualSkipStartSec = null;
    _manualLearnTimer?.cancel();
  }

  Future<void> _resolveSmartSkipSegments() async {
    if (!_isVodMode || _isLiveChannelMode) return;
    final reqId = ++_smartSkipReqId;
    final item = widget.vodItem;
    final ep = _hasEpisodes ? widget.episodeList![_episodeIndex] : null;
    final durSec = _player.state.duration.inSeconds.toDouble();

    // 1. Capítulos embebidos del archivo/stream vía libmpv (`chapter-list`)
    List<SmartSkipSegment> mpvSegs = const [];
    try {
      if (_player.platform is NativePlayer) {
        final np = _player.platform as NativePlayer;
        final rawChapters = await np.getProperty('chapter-list');
        mpvSegs = SmartSkipService.parseMpvChapters(
          rawChapters,
          totalDurationSec: durSec,
        );
      }
    } catch (_) {}

    // 2. AniSkip (Anime) + Memoria aprendida por serie + Heurística adaptativa
    List<SmartSkipSegment> serviceSegs = const [];
    if (_hasEpisodes || (item?.isSeries ?? false) || (item?.isAnime ?? false)) {
      serviceSegs = await SmartSkipService.instance.resolveSegments(
        seriesKey: item?.id ?? _activeTitle,
        title: item?.title ?? _activeTitle,
        isAnime: item?.isAnime ?? false,
        isSeries: _hasEpisodes || (item?.isSeries ?? false),
        episodeNumber: ep?.episodeNumber ?? (_episodeIndex + 1),
        durationSec: durSec,
        defaultSkipSeconds: AppSettingsService.instance.skipIntroSeconds,
      );
    }

    if (!mounted || reqId != _smartSkipReqId) return;

    // Combinar priorizando mpvChapter > aniSkip > learned > heuristic por tipo
    final byKind = <SkipSegmentKind, SmartSkipSegment>{};
    for (final s in [...serviceSegs, ...mpvSegs]) {
      final prev = byKind[s.kind];
      if (prev == null || s.source.index < prev.source.index) {
        byKind[s.kind] = s;
      }
    }
    _smartSkipSegments = byKind.values.toList();
    _updateActiveSmartSkipForPosition(_player.state.position);
  }

  void _updateActiveSmartSkipForPosition(Duration pos) {
    if (!_hasVideo ||
        _isLocked ||
        _error != null ||
        _smartSkipSegments.isEmpty) {
      if (_activeSkipSegmentNotifier.value != null) {
        _activeSkipSegmentNotifier.value = null;
      }
      return;
    }
    final posSec = pos.inMilliseconds / 1000.0;
    SmartSkipSegment? match;
    for (final seg in _smartSkipSegments) {
      if (_skippedKinds.contains(seg.kind)) continue;
      if (seg.kind == SkipSegmentKind.intro && _introSkipped) continue;
      if (seg.isActiveAt(posSec)) {
        match = seg;
        break;
      }
    }
    if (_activeSkipSegmentNotifier.value != match) {
      _activeSkipSegmentNotifier.value = match;
    }
  }

  void _maybeLearnManualIntroSkip(double fromSec, double toSec) {
    if (!_hasEpisodes || widget.vodItem == null) return;
    // No sobreescribir si ya tenemos timestamps exactos de capítulos o AniSkip
    final hasExactIntro = _smartSkipSegments.any(
      (s) =>
          s.kind == SkipSegmentKind.intro &&
          (s.source == SkipSegmentSource.mpvChapter ||
              s.source == SkipSegmentSource.aniSkip),
    );
    if (hasExactIntro) return;
    if (toSec <= fromSec || fromSec > 210 || toSec > 320) return;

    _manualSkipStartSec ??= fromSec;
    final startSec = _manualSkipStartSec!;
    _manualLearnTimer?.cancel();
    _manualLearnTimer = Timer(const Duration(milliseconds: 2200), () {
      final finalPos = _player.state.position.inSeconds.toDouble();
      _manualSkipStartSec = null;
      if (finalPos - startSec >= 20 && finalPos <= 320) {
        unawaited(
          SmartSkipService.instance.recordLearnedIntro(
            seriesKey: widget.vodItem!.id,
            fromSec: startSec,
            toSec: finalPos,
          ),
        );
      }
    });
  }

  void _commitPendingSeekNow() {
    _tvSeekCommitTimer?.cancel();
    _tvSeekCommitTimer = null;
    final target = _tvPendingSeekTarget;
    _tvPendingSeekTarget = null;
    _tvSeekBurstCount = 0;
    if (target == null || !mounted) return;
    final originSec =
        (_scrubOriginMs ?? _player.state.position.inMilliseconds) / 1000.0;
    _applyState(() {
      _scrubbingMs = null;
      _scrubOriginMs = null;
    });
    unawaited(_commitSeekAndResume(target, resumePlayback: false));
    if (!_suppressWatchPartySync && WatchPartyService.instance.isHost) {
      _publishWatchPartyState(
        force: true,
        overridePositionMs: target.inMilliseconds,
      );
    }
    if (target.inSeconds > originSec + 5) {
      _maybeLearnManualIntroSkip(originSec, target.inSeconds.toDouble());
    }
  }

  /// Ejecuta un salto serializado y seguro en TODOS los proveedores (Cine,
  /// Series y Anime — HLS multi-variante, HLS con PTS envuelto y MP4 directo):
  /// 1. Cancela cualquier `_tryInitialSeek` pendiente para que no sobrescriba
  ///    el salto manual del usuario.
  /// 2. Registra `_lastRequestedSeekTarget` para que cualquier stall/failover
  ///    conserve siempre el destino real y jamás reinicie desde 0:00.
  /// 3. Usa `_player.seek(target)` (serializado con `lock.synchronized` y
  ///    `absolute` alineado a keyframe, evitando bloqueos de `absolute+exact`
  ///    en HLS/VOE/Streamwish/MP4) y reanuda SOLO después de completar el seek.
  /// 4. Guardián post-seek (+850 ms y +2200 ms): si FFmpeg/libmpv rebotó a
  ///    `0:00` (`< 8 s`) tras reconectar por error I/O o segmento dañado,
  ///    re-aplica automáticamente `seek(target, absolute+keyframes)` y, si el
  ///    servidor ignora seeks definitivamente, cambia al servidor de respaldo
  ///    directamente en [target].
  Future<void> _commitSeekAndResume(
    Duration target, {
    required bool resumePlayback,
  }) async {
    if (!mounted) return;
    final dur = _player.state.duration;
    var clamped = target;
    if (clamped < Duration.zero) clamped = Duration.zero;
    if (dur > Duration.zero && clamped > dur - const Duration(seconds: 1)) {
      clamped = dur - const Duration(seconds: 1);
      if (clamped < Duration.zero) clamped = Duration.zero;
    }

    final playGen = _playGeneration;
    final seekGen = ++_seekOpGen;
    _initialSeekDone = true;
    _resumePositionOverride = null;
    _lastRequestedSeekTarget = clamped;
    _lastRequestedSeekAt = DateTime.now();
    _pendingVisualSeekTarget = clamped;
    _pendingVisualSeekUntil =
        DateTime.now().add(const Duration(milliseconds: 3500));
    _markSeek();

    try {
      await _player.seek(clamped).timeout(const Duration(seconds: 5));
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'player_seek',
        e,
        context: 'seekFallback(${clamped.inSeconds}s)',
      );
      _seekExact(clamped);
    }
    if (!mounted || playGen != _playGeneration || seekGen != _seekOpGen) return;

    if (resumePlayback) {
      try {
        await _player.play();
      } catch (_) {}
    }

    // Guardián anti-reinicio-a-0: solo cuando el usuario saltó claramente
    // lejos del inicio (>= 15 s).
    if (clamped < const Duration(seconds: 15)) return;

    Future<void> verifyLanded({required bool allowFailover}) async {
      if (!mounted ||
          playGen != _playGeneration ||
          seekGen != _seekOpGen ||
          _scrubbingMs != null ||
          _resolving) {
        return;
      }
      final actual = _player.state.position;
      final snappedToZero = actual < const Duration(seconds: 8);
      if (!snappedToZero) {
        // Aterrizó correctamente lejos de 0: limpiar ancla visual.
        if ((actual - clamped).abs() <= const Duration(seconds: 25)) {
          _pendingVisualSeekTarget = null;
          _pendingVisualSeekUntil = null;
        }
        return;
      }
      // Si todavía está cargando el seek y no ha vuelto a reproducir en 0:00,
      // dar margen antes de intervenir (pero si ya avanza en 0:01..0:07 o es
      // la segunda comprobación, corregir de inmediato).
      if (!allowFailover && _buffering && actual < const Duration(seconds: 1)) {
        return;
      }

      debugPrint(
        '[PlayerSeekGuard] rebote a ${_fmt(actual)} detectado (destino ${_fmt(clamped)}); '
        'corrigiendo (allowFailover=$allowFailover)',
      );
      if (!allowFailover) {
        _markSeek();
        try {
          if (_player.platform is NativePlayer) {
            final secs = (clamped.inMilliseconds / 1000.0).toStringAsFixed(3);
            await (_player.platform as NativePlayer)
                .command(['seek', secs, 'absolute+keyframes']);
          } else {
            await _player.seek(clamped);
          }
        } catch (_) {}
      } else if (_canAutoRecoverMidPlayback) {
        // El servidor actual rechaza/reinicia seeks a 0:00 (p. ej. MP4 sin
        // soporte Range 206 o HLS corrupto): cambiar de servidor conservando
        // el segundo exacto [clamped].
        _resumePositionOverride = clamped;
        _initialSeekDone = false;
        _initialSeekAttempts = 0;
        _failoverOrShowError('El servidor reinició la posición al adelantar');
      } else {
        // Último intento directo si no hay otro servidor de respaldo.
        _markSeek();
        try {
          await _player.seek(clamped);
        } catch (_) {}
      }
    }

    Future.delayed(
      const Duration(milliseconds: 950),
      () => unawaited(verifyLanded(allowFailover: false)),
    );
    Future.delayed(
      const Duration(milliseconds: 2600),
      () => unawaited(verifyLanded(allowFailover: true)),
    );

    // Guardián anti-congelamiento post-seek: detecta cuando FFmpeg/libmpv
    // aterriza en `clamped` (ej. 59:28) pero el demuxer HLS murió en silencio
    // (`Error when loading first segment`) dejando la imagen negra congelada
    // con `playing == true` y `buffering == false`.
    if (resumePlayback || _isPlaying) {
      Duration? snapshotPos;
      final snapDelayMs =
          NetworkConfigService.instance.isCellular ? 3000 : 2200;
      final verifyFreezeDelayMs =
          NetworkConfigService.instance.isCellular ? 8500 : 6200;
      Future.delayed(Duration(milliseconds: snapDelayMs), () {
        if (!mounted ||
            playGen != _playGeneration ||
            seekGen != _seekOpGen ||
            _scrubbingMs != null ||
            _resolving) {
          return;
        }
        snapshotPos = _player.state.position;
      });
      Future.delayed(Duration(milliseconds: verifyFreezeDelayMs), () {
        if (!mounted ||
            playGen != _playGeneration ||
            seekGen != _seekOpGen ||
            _scrubbingMs != null ||
            _resolving ||
            !_isPlaying) {
          return;
        }
        final snap = snapshotPos;
        if (snap == null) return;
        final nowPos = _player.state.position;
        if ((nowPos - snap).abs() < const Duration(milliseconds: 350)) {
          debugPrint(
            '[PlayerSeekGuard] Demuxer congelado tras seek en ${_fmt(nowPos)} '
            '(destino ${_fmt(clamped)}); recuperando sin volver a 0:00',
          );
          unawaited(_recoverFromDeadSeekDemuxer(target: clamped));
        }
      });
    }
  }

  /// Recupera un demuxer HLS congelado tras un seek (`Error when loading first
  /// segment` o posición sin avanzar): re-abre el flujo actual (+6 s para
  /// saltar un segmento roto puntual) o cambia a un servidor alterno
  /// conservando SIEMPRE la posición exacta del usuario (jamás reinicia en 0).
  Future<void> _recoverFromDeadSeekDemuxer({Duration? target}) async {
    if (!mounted ||
        !_isVodMode ||
        widget.isTrailer ||
        _resolving ||
        _switchingMidPlayback ||
        _recoveringDeadSeekDemuxer) {
      return;
    }
    _recoveringDeadSeekDemuxer = true;
    try {
      final desired = target ?? _effectiveResumePosition();
      final dur = _player.state.duration;
      var resumeAt = desired;
      if (resumeAt < Duration.zero) resumeAt = Duration.zero;

      if (_seekDemuxerRecoveryCount == 0 &&
          _current >= 0 &&
          _current < _activePlayables.length) {
        _seekDemuxerRecoveryCount++;
        // Reabrir el mismo servidor desplazado +6 s para esquivar el segmento
        // HLS hueco/corrupto que mató a `hls_read_seek`, reiniciando el demuxer.
        var nudged = resumeAt + const Duration(seconds: 6);
        if (dur > Duration.zero && nudged > dur - const Duration(seconds: 5)) {
          nudged = resumeAt;
        }
        _resumePositionOverride = nudged;
        _initialSeekDone = false;
        _initialSeekAttempts = 0;
        _showHudToast('Recuperando reproducción en ${_fmt(nudged)}...');
        await _play(_current);
        return;
      }

      // Segundo fallo en este servidor: cambiar a otro servidor conservando
      // exactamente la posición deseada.
      final next = _nextVerifiedUntried() ?? _nextUntried();
      if (next != null) {
        _seekDemuxerRecoveryCount = 0;
        _resumePositionOverride = resumeAt;
        _initialSeekDone = false;
        _initialSeekAttempts = 0;
        _tried.add(next);
        _showHudToast('Cambiando de servidor en ${_fmt(resumeAt)}...');
        await _play(next);
      }
    } finally {
      _recoveringDeadSeekDemuxer = false;
    }
  }

  /// Seek seguro alineado a keyframe (`absolute`), compatible con HLS con PTS
  /// envuelto, VOE/Streamwish/Vidhide y MP4 directo (evita congelamientos y
  /// reinicios a 0:00 de `absolute+exact`).
  void _seekExact(Duration target) {
    unawaited(_player.seek(target).catchError((_) {}));
  }

  /// Calcula el salto progresivo para ráfagas rápidas con el mando TV:
  /// pulsaciones 1–3: ±10s, 4–6: ±30s, 7+: ±60s (estilo Netflix/YouTube TV).
  static int progressiveSeekStepSeconds(int requestedSeconds, int burstCount) {
    final sign = requestedSeconds >= 0 ? 1 : -1;
    final baseAbs = requestedSeconds.abs();
    if (baseAbs != 10) return requestedSeconds;
    if (burstCount >= 7) return sign * 60;
    if (burstCount >= 4) return sign * 30;
    return sign * 10;
  }

  void _seekRelative(int seconds, {bool showMinimalTvBar = false}) {
    if (!_isVodMode) return;
    final cur = _player.state.position;
    final dur = _player.state.duration;
    final now = DateTime.now();
    final newDir = seconds >= 0 ? 1 : -1;
    final withinBurst = _tvLastSeekStepAt != null &&
        now.difference(_tvLastSeekStepAt!) <
            const Duration(milliseconds: 750) &&
        _seekRippleDir == newDir;
    _tvLastSeekStepAt = now;
    _tvSeekBurstCount = withinBurst ? (_tvSeekBurstCount + 1) : 1;

    final isTv = TvModeService.instance.isTv || showMinimalTvBar;
    final stepSec =
        isTv ? progressiveSeekStepSeconds(seconds, _tvSeekBurstCount) : seconds;

    final basePos = _tvPendingSeekTarget ?? cur;
    var next = basePos + Duration(seconds: stepSec);
    if (next < Duration.zero) next = Duration.zero;
    if (dur > Duration.zero && next > dur) next = dur;

    _tvPendingSeekTarget = next;
    _applyState(() {
      _scrubOriginMs ??= cur.inMilliseconds.toDouble();
      _scrubbingMs = next.inMilliseconds.toDouble();
      _seekRippleAccum =
          (_seekRippleDir == newDir ? _seekRippleAccum : 0) + stepSec.abs();
      _seekRippleDir = newDir;
    });

    // Coalescencia: acumula pulsaciones rápidas del mando TV (320 ms) o doble
    // toque móvil (220 ms) en 1 solo `_player.seek`, evitando vaciar MediaCodec
    // y re-pedir segmentos HLS en cada clic.
    _tvSeekCommitTimer?.cancel();
    _tvSeekCommitTimer = Timer(
      Duration(milliseconds: isTv ? 320 : 220),
      _commitPendingSeekNow,
    );

    _seekRippleTimer?.cancel();
    _seekRippleTimer = Timer(const Duration(milliseconds: 950), () {
      if (mounted) {
        _applyState(() {
          _seekRippleDir = 0;
          _seekRippleAccum = 0;
        });
      }
    });
    if (showMinimalTvBar && !_showControls) {
      _showTvSeekBar();
    } else if (_showControls) {
      _resetHideTimer();
    }
  }

  void _performSmartSkip(SmartSkipSegment seg) {
    if (seg.kind == SkipSegmentKind.ending && _hasNextEpisode) {
      _skippedKinds.add(seg.kind);
      _activeSkipSegmentNotifier.value = null;
      // Marcar el episodio actual como visto antes de saltar al siguiente
      // para que no quede pendiente al 95% en "Seguir viendo" ni en descargas.
      _saveCurrentProgress(forceCompleted: true);
      final item = widget.vodItem;
      if (item != null &&
          _hasEpisodes &&
          _episodeIndex >= 0 &&
          _episodeIndex < widget.episodeList!.length) {
        final curEp = widget.episodeList![_episodeIndex];
        unawaited(
          OfflineVaultService.instance.onPlaybackCompleted(
            itemId: item.id,
            isSeries: true,
            seasonNumber: curEp.seasonNumber,
            episodeNumber: curEp.episodeNumber,
          ),
        );
      }
      _playEpisode(_episodeIndex + 1);
      return;
    }

    final curSec = _player.state.position.inMilliseconds / 1000.0;
    final durSec = _player.state.duration.inSeconds.toDouble();
    final targetSec = SmartSkipService.targetJumpSeconds(
      segment: seg,
      currentPosSec: curSec,
      isAnime: widget.vodItem?.isAnime ?? false,
      durationSec: durSec,
      userDefaultSkipSec: AppSettingsService.instance.skipIntroSeconds,
    );
    var target = Duration(milliseconds: (targetSec * 1000).round());
    if (_player.state.duration > Duration.zero &&
        target > _player.state.duration) {
      target = _player.state.duration;
    }
    _markSeek();
    _player.seek(target);
    if (!_suppressWatchPartySync && WatchPartyService.instance.isHost) {
      _publishWatchPartyState(
          force: true, overridePositionMs: target.inMilliseconds);
    }

    _skippedKinds.add(seg.kind);
    if (seg.kind == SkipSegmentKind.intro) {
      _introSkipped = true;
    }
    _activeSkipSegmentNotifier.value = null;

    final jumpedSec = (target.inSeconds - curSec.round()).clamp(1, 300);
    final exactTag = (seg.source == SkipSegmentSource.mpvChapter ||
            seg.source == SkipSegmentSource.aniSkip)
        ? ' exacta'
        : (seg.source == SkipSegmentSource.learned ? ' aprendida' : '');
    final msg = seg.kind == SkipSegmentKind.recap
        ? 'Resumen omitido (+${jumpedSec}s)'
        : (seg.kind == SkipSegmentKind.ending
            ? 'Créditos omitidos (+${jumpedSec}s)'
            : 'Intro$exactTag omitida (+${jumpedSec}s)');
    _showHudToast(msg);
  }

  void _toggleOrientation() {
    if (TvModeService.instance.isTv) return;
    _applyState(() => _isLandscape = !_isLandscape);
    if (_isLandscape) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }
    _resetHideTimer();
  }

  void _cycleAspectFit() {
    _applyState(() {
      if (_fit == BoxFit.contain) {
        _fit = BoxFit.cover;
        _showHudToast('Ajuste: Pantalla llena');
      } else if (_fit == BoxFit.cover) {
        _fit = BoxFit.fill;
        _showHudToast('Ajuste: Expandido');
      } else {
        _fit = BoxFit.contain;
        _showHudToast('Ajuste: Original');
      }
    });
    _resetHideTimer();
  }

  void _retryCurrent() {
    _tried.clear();
    if (_activePlayables.isNotEmpty) {
      _play(0);
    } else if (_hasEpisodes) {
      _playEpisode(_episodeIndex);
    } else if (widget.vodItem != null) {
      _resolveAndPlayVodItem(widget.vodItem!);
    } else if (_hasChannels) {
      _playChannelAt(_channelIndex);
    }
  }

  String _fmt(Duration d) {
    if (d <= Duration.zero) return '0:00';
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
  }

  WatchPartyMedia? _currentWatchPartyMedia() {
    final item = widget.vodItem;
    final ep = (_hasEpisodes &&
            _episodeIndex >= 0 &&
            _episodeIndex < widget.episodeList!.length)
        ? widget.episodeList![_episodeIndex]
        : null;
    final directUrl = (_current >= 0 && _current < _activePlayables.length)
        ? _activePlayables[_current].url
        : '';
    if (item != null) {
      return WatchPartyMedia.fromVodItem(
        item,
        episode: ep,
        directUrl: directUrl.startsWith('http') ? directUrl : '',
      );
    }
    if (_activeTitle.trim().isEmpty) return null;
    return WatchPartyMedia(
      vodId: widget.animeId ?? 'vod_${_activeTitle.hashCode}',
      title: _activeTitle,
      subtitle: _activeSubtitle,
      poster: widget.posterUrl,
      backdrop: widget.posterUrl,
      isAnime: widget.isAnime,
      directUrl: directUrl.startsWith('http') ? directUrl : '',
    );
  }

  void _publishWatchPartyState({
    bool force = false,
    int? overridePositionMs,
    bool? overrideIsPlaying,
  }) {
    if (!_isVodMode || !WatchPartyService.instance.isHost) return;
    final posMs = overridePositionMs ?? _player.state.position.inMilliseconds;
    unawaited(
      WatchPartyService.instance.publishPlayback(
        isPlaying: overrideIsPlaying ?? _player.state.playing,
        positionMs: posMs,
        speed: _player.state.rate,
        media: _currentWatchPartyMedia(),
        force: force,
      ),
    );
  }

  void _onWatchPartyChanged() {
    if (!mounted || !_isVodMode) return;
    final party = WatchPartyService.instance;
    final notice = party.roomClosedNotice;
    if (notice != null) {
      party.clearNotice();
      _showHudToast(notice);
      return;
    }
    if (party.isInRoom && !party.isHost && _hasVideo) {
      _applyWatchPartyGuestSync();
    }
  }

  void _applyWatchPartyGuestSync() {
    final room = WatchPartyService.instance.room;
    if (room == null || WatchPartyService.instance.isHost || !_hasVideo) return;

    // Si el anfitrión cambió de episodio en la misma serie, seguirlo automáticamente
    final remoteMedia = room.media;
    if (remoteMedia != null && remoteMedia.isSeries && _hasEpisodes) {
      final curEp = widget.episodeList![_episodeIndex];
      if (curEp.seasonNumber != remoteMedia.seasonNumber ||
          curEp.episodeNumber != remoteMedia.episodeNumber) {
        final nextIdx = widget.episodeList!.indexWhere(
          (e) =>
              e.seasonNumber == remoteMedia.seasonNumber &&
              e.episodeNumber == remoteMedia.episodeNumber,
        );
        if (nextIdx >= 0 && nextIdx != _episodeIndex) {
          _showHudToast(
            'Sala: cambiando a T${remoteMedia.seasonNumber} · Ep. ${remoteMedia.episodeNumber}',
          );
          _playEpisode(nextIdx);
          return;
        }
      }
    }

    final action = WatchPartyService.computeGuestSyncAction(
      room: room,
      localIsPlaying: _player.state.playing,
      localPositionMs: _player.state.position.inMilliseconds,
      localSpeed: _player.state.rate,
    );
    if (!action.hasChanges) return;

    _suppressWatchPartySync = true;
    try {
      if (action.shouldChangeSpeed) {
        _player.setRate(action.targetSpeed);
      }
      if (action.shouldSeek) {
        var target = Duration(milliseconds: action.targetPositionMs);
        final dur = _player.state.duration;
        if (dur > Duration.zero && target > dur) target = dur;
        _markSeek();
        _player.seek(target);
      }
      if (action.shouldTogglePlay) {
        if (action.targetIsPlaying) {
          _player.play();
        } else {
          _player.pause();
        }
      }
    } finally {
      Future.delayed(const Duration(milliseconds: 500), () {
        _suppressWatchPartySync = false;
      });
    }
  }

  void _openWatchPartySheet() {
    final ep = _hasEpisodes ? widget.episodeList![_episodeIndex] : null;
    final directUrl = (_current >= 0 && _current < _activePlayables.length)
        ? _activePlayables[_current].url
        : '';
    WatchPartySheet.show(
      context,
      initialItem: widget.vodItem ??
          VodItem(
            id: widget.animeId ?? 'vod_${_activeTitle.hashCode}',
            title: _activeTitle,
            poster: widget.posterUrl,
            backdrop: widget.posterUrl,
            isAnime: widget.isAnime,
          ),
      initialEpisode: ep,
      directUrl: directUrl.startsWith('http') ? directUrl : '',
      initialPositionMs: _player.state.position.inMilliseconds,
      initialIsPlaying: _player.state.playing,
      openedFromPlayer: true,
      onManualResync: _applyWatchPartyGuestSync,
    );
    _resetHideTimer();
  }
}
