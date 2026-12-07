part of 'player_screen.dart';

extension _PlayerSessionLogic on _PlayerScreenState {
  void _onVideoReady() {
    if (!mounted) return;
    unawaited(_resolveSmartSkipSegments());
    _syncNativeMediaSession(isPlaying: _player.state.playing);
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
    if (!_hasVideo || _isLocked || _error != null || _smartSkipSegments.isEmpty) {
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

  void _seekRelative(int seconds, {bool showMinimalTvBar = false}) {
    if (!_isVodMode) return;
    final cur = _player.state.position;
    final dur = _player.state.duration;
    var next = cur + Duration(seconds: seconds);
    if (next < Duration.zero) next = Duration.zero;
    if (dur > Duration.zero && next > dur) next = dur;
    _player.seek(next);
    if (!_suppressWatchPartySync && WatchPartyService.instance.isHost) {
      _publishWatchPartyState(force: true, overridePositionMs: next.inMilliseconds);
    }

    if (seconds > 0) {
      _maybeLearnManualIntroSkip(
        cur.inSeconds.toDouble(),
        next.inSeconds.toDouble(),
      );
    }

    final newDir = seconds >= 0 ? 1 : -1;
    _applyState(() {
      _seekRippleAccum =
          (_seekRippleDir == newDir ? _seekRippleAccum : 0) + seconds.abs();
      _seekRippleDir = newDir;
    });
    _seekRippleTimer?.cancel();
    _seekRippleTimer = Timer(const Duration(milliseconds: 900), () {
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
    _player.seek(target);
    if (!_suppressWatchPartySync && WatchPartyService.instance.isHost) {
      _publishWatchPartyState(force: true, overridePositionMs: target.inMilliseconds);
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
    final ep = _hasEpisodes ? widget.episodeList![_episodeIndex] : null;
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
