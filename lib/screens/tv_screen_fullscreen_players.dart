part of 'tv_screen.dart';

extension _TvScreenFullscreenPlayers on _TvScreenState {
  Widget _buildFullscreenLandscapePlayer() {
    final ch = _currentChannel;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_mobileFsLocked) {
          _resetLandscapeHideTimer();
          return;
        }
        _exitMobileFullscreen();
      },
      child: GestureDetector(
        onTap: () {
          if (_showLandscapeControls) {
            _applyState(() => _showLandscapeControls = false);
          } else {
            _resetLandscapeHideTimer();
          }
        },
        onDoubleTap: _mobileFsLocked
            ? null
            : () {
                _cycleLandscapeAspect();
                _resetLandscapeHideTimer();
              },
        behavior: HitTestBehavior.opaque,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Container(color: Colors.black),
            Center(child: _buildVideo(fit: _fit, tag: 'landscape')),
            if (_playerLoading && !_hasVideo)
              const Center(
                child: CircularProgressIndicator(
                  color: Colors.white,
                  strokeWidth: 2.5,
                ),
              ),
            if (_tvFsToast != null)
              Positioned(
                bottom: 28,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                    ),
                    child: Text(
                      _tvFsToast!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            if (_mobileFsLocked)
              AnimatedOpacity(
                opacity: _showLandscapeControls ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 200),
                child: IgnorePointer(
                  ignoring: !_showLandscapeControls,
                  child: SafeArea(
                    child: Align(
                      alignment: Alignment.topRight,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Material(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(20),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(20),
                            onTap: () {
                              _applyState(() => _mobileFsLocked = false);
                              _resetLandscapeHideTimer();
                            },
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.lock_rounded,
                                    color: Colors.white,
                                    size: 16,
                                  ),
                                  SizedBox(width: 6),
                                  Text(
                                    'Desbloquear',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              )
            else
              AnimatedOpacity(
                opacity: _showLandscapeControls ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 220),
                child: IgnorePointer(
                  ignoring: !_showLandscapeControls,
                  child: Stack(
                    children: [
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.black.withValues(alpha: 0.85),
                                Colors.transparent,
                              ],
                            ),
                          ),
                          child: SafeArea(
                            bottom: false,
                            child: Row(
                              children: [
                                IconButton(
                                  tooltip: 'Salir de pantalla completa',
                                  icon: const Icon(
                                    Icons.arrow_back_rounded,
                                    color: Colors.white,
                                    size: 24,
                                  ),
                                  onPressed: _exitMobileFullscreen,
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        ch?.name ?? 'TV en Vivo',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 15.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      Text(
                                        '${ch?.group ?? ""}${_detectedQuality.isNotEmpty ? " · $_detectedQuality" : ""}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Material(
                                  color: AppColors.playbackPrimaryBackground,
                                  borderRadius: BorderRadius.circular(18),
                                  child: InkWell(
                                    onTap: _showLandscapeChannelDrawer,
                                    borderRadius: BorderRadius.circular(18),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 6,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.list_rounded,
                                            color: AppColors
                                                .playbackPrimaryForeground,
                                            size: 16,
                                          ),
                                          SizedBox(width: 5),
                                          Text(
                                            'Canales',
                                            style: TextStyle(
                                              color: AppColors
                                                  .playbackPrimaryForeground,
                                              fontWeight: FontWeight.w800,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                if (ch != null && ch.sources.length > 1)
                                  IconButton(
                                    tooltip: 'Cambiar señal de respaldo',
                                    icon: const Icon(
                                      Icons.dns_rounded,
                                      color: Colors.white,
                                      size: 20,
                                    ),
                                    onPressed: _cycleCurrentChannelSource,
                                  ),
                                IconButton(
                                  tooltip: _mobileMuted
                                      ? 'Activar sonido'
                                      : 'Silenciar',
                                  icon: Icon(
                                    _mobileMuted
                                        ? Icons.volume_off_rounded
                                        : Icons.volume_up_rounded,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                  onPressed: _toggleMobileMute,
                                ),
                                IconButton(
                                  tooltip: 'Temporizador de sueño',
                                  icon: const InutilIcon(
                                    InutilGlyph.sleepTimer,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                  onPressed: () {
                                    InutilSleepTimerSheet.show(context);
                                    _resetLandscapeHideTimer();
                                  },
                                ),
                                IconButton(
                                  tooltip: 'Ajuste de pantalla',
                                  icon: const Icon(
                                    Icons.aspect_ratio_rounded,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                  onPressed: () {
                                    _cycleLandscapeAspect();
                                    _resetLandscapeHideTimer();
                                  },
                                ),
                                IconButton(
                                  tooltip: 'Bloquear pantalla',
                                  icon: const Icon(
                                    Icons.lock_open_rounded,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                  onPressed: () {
                                    _applyState(() => _mobileFsLocked = true);
                                    _resetLandscapeHideTimer();
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(
                                    Icons.stay_current_portrait_rounded,
                                    color: Colors.white,
                                    size: 22,
                                  ),
                                  tooltip: 'Volver a Vertical',
                                  onPressed: _exitMobileFullscreen,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              CircleAvatar(
                                backgroundColor:
                                    Colors.black.withValues(alpha: 0.56),
                                radius: 24,
                                child: IconButton(
                                  icon: const Icon(
                                    Icons.skip_previous_rounded,
                                    color: Colors.white,
                                    size: 28,
                                  ),
                                  onPressed: _previousChannel,
                                ),
                              ),
                              CircleAvatar(
                                backgroundColor:
                                    Colors.black.withValues(alpha: 0.56),
                                radius: 24,
                                child: IconButton(
                                  icon: const Icon(
                                    Icons.skip_next_rounded,
                                    color: Colors.white,
                                    size: 28,
                                  ),
                                  onPressed: _nextChannel,
                                ),
                              ),
                            ],
                          ),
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

  /// Pantalla completa pura e instantánea (0 ms, misma señal activa, 0 iconos)
  /// diseñada para Smart TV / Android TV / TV Box:
  /// - Video a pantalla completa sin iconos ni botones encima.
  /// - `▲` / `▼` o `CH+` / `CH-`: zapping inmediato de canal con banner sutil
  ///   de 2.4 s que desaparece por completo.
  /// - `OK` o `◀`: abre/cierra la mini-guía lateral de canales para cambiar sin
  ///   salir de pantalla completa.
  /// - `▶`: cambia el ajuste de aspecto (`Original` / `Pantalla llena` / `Expandido`).
  /// - `Atrás`: cierra mini-guía o sale de pantalla completa.
  Widget _buildTvPureFullscreenPlayer() {
    final ch = _currentChannel;
    final curIdx = _shown.indexWhere((c) => c.id == ch?.id);
    final chNum = curIdx >= 0 ? '${curIdx + 1}'.padLeft(3, '0') : '---';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_tvMiniGuideOpen) {
          _applyState(() => _tvMiniGuideOpen = false);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _tvFullscreen) _tvFullscreenFocus.requestFocus();
          });
        } else {
          _exitTvFullscreen();
        }
      },
      child: Focus(
        focusNode: _tvFullscreenFocus,
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
            return KeyEventResult.ignored;
          }
          final key = event.logicalKey;

          // Mini-guía abierta: dejar que ▲/▼/OK naveguen los canales y cerrar con ▶ o Esc
          if (_tvMiniGuideOpen) {
            if (event is KeyDownEvent &&
                (key == LogicalKeyboardKey.arrowRight ||
                    key == LogicalKeyboardKey.escape ||
                    key == LogicalKeyboardKey.goBack)) {
              _applyState(() => _tvMiniGuideOpen = false);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _tvFullscreen) _tvFullscreenFocus.requestFocus();
              });
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          }

          // Pantalla completa pura: zapping inmediato con ▲/▼ o CH+/CH-
          if (key == LogicalKeyboardKey.arrowDown ||
              key == LogicalKeyboardKey.channelUp) {
            _nextChannel();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.arrowUp ||
              key == LogicalKeyboardKey.channelDown) {
            _previousChannel();
            return KeyEventResult.handled;
          }
          if (event is KeyRepeatEvent) {
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.arrowLeft) {
            _applyState(() {
              _tvMiniGuideOpen = true;
              _tvZapBannerVisible = false;
            });
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.arrowRight) {
            _cycleTvAspect();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.mediaPlayPause ||
              key == LogicalKeyboardKey.space) {
            _player?.playOrPause();
            _showTvFsToast(
                (_player?.state.playing ?? false) ? 'Pausa' : 'Reproduciendo');
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack) {
            _exitTvFullscreen();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Container(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. Video puro 100% pantalla completa sin ningún icono
              Center(child: _buildVideo(fit: _fit, tag: 'tv_fs')),

              // 2. Spinner limpio solo mientras cambia/sintoniza canal
              if (_playerLoading && !_hasVideo)
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 34,
                        height: 34,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2.6,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Sintonizando ${ch?.name ?? "canal"}...',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),

              // 3. Banner informativo minimalista (sin iconos ni botones; se oculta solo en 2.4s)
              if (!_tvMiniGuideOpen)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _tvZapBannerVisible ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 240),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(32, 34, 32, 24),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [
                              Colors.black.withValues(alpha: 0.86),
                              Colors.transparent,
                            ],
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF38BDF8)
                                    .withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: const Color(0xFF38BDF8)
                                      .withValues(alpha: 0.55),
                                  width: 1,
                                ),
                              ),
                              child: Text(
                                '#$chNum',
                                style: const TextStyle(
                                  color: Color(0xFF38BDF8),
                                  fontSize: 15,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          ch?.name ?? 'TV en Vivo',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 20,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppColors.liveRed,
                                          borderRadius:
                                              BorderRadius.circular(5),
                                        ),
                                        child: const Text(
                                          'EN VIVO',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      if (_detectedQuality.isNotEmpty) ...[
                                        const SizedBox(width: 7),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Colors.white
                                                .withValues(alpha: 0.16),
                                            borderRadius:
                                                BorderRadius.circular(5),
                                          ),
                                          child: Text(
                                            _detectedQuality,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 10,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${ch?.group ?? ""}  ·  ▲▼ Cambiar canal  ·  OK Guía  ·  ▶ Ajuste  ·  Atrás Salir',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color:
                                          Colors.white.withValues(alpha: 0.68),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

              // 4. Toast breve de ajuste de aspecto / pausa
              if (_tvFsToast != null)
                Positioned(
                  top: 28,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0E1016).withValues(alpha: 0.88),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.18),
                          width: 0.9,
                        ),
                      ),
                      child: Text(
                        _tvFsToast!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),

              // 5. Mini-guía lateral translúcida (solo al pulsar OK o ◀)
              if (_tvMiniGuideOpen)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    width: 340,
                    height: double.infinity,
                    decoration: BoxDecoration(
                      color: const Color(0xFF0A0B0F).withValues(alpha: 0.92),
                      border: Border(
                        right: BorderSide(
                          color: Colors.white.withValues(alpha: 0.12),
                          width: 1,
                        ),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 20, 18, 10),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  _selectedCategory,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              Text(
                                '${_shown.length} canales',
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Divider(color: Colors.white12, height: 1),
                        Expanded(
                          child: ListView.builder(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            itemCount: _shown.length,
                            itemBuilder: (ctx, idx) {
                              final item = _shown[idx];
                              final active = item.id == _currentChannel?.id;
                              return TvFocusable(
                                autofocus: active || (curIdx < 0 && idx == 0),
                                descendantsAreFocusable: false,
                                descendantsAreTraversable: false,
                                focusColor: const Color(0xFF38BDF8),
                                focusScale: 1.015,
                                borderRadius: BorderRadius.circular(12),
                                margin: const EdgeInsets.only(bottom: 6),
                                onTap: () {
                                  if (!active) {
                                    _switchChannel(item);
                                  }
                                  _applyState(() => _tvMiniGuideOpen = false);
                                  _showTvZapBanner();
                                  WidgetsBinding.instance
                                      .addPostFrameCallback((_) {
                                    if (mounted && _tvFullscreen) {
                                      _tvFullscreenFocus.requestFocus();
                                    }
                                  });
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: active
                                        ? const Color(0xFF38BDF8)
                                            .withValues(alpha: 0.16)
                                        : Colors.white.withValues(alpha: 0.04),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: active
                                          ? const Color(0xFF38BDF8)
                                              .withValues(alpha: 0.6)
                                          : Colors.white
                                              .withValues(alpha: 0.08),
                                      width: 0.8,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      SizedBox(
                                        width: 32,
                                        child: Text(
                                          '${idx + 1}'.padLeft(3, '0'),
                                          style: TextStyle(
                                            color: active
                                                ? const Color(0xFF38BDF8)
                                                : Colors.white54,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        child: Text(
                                          item.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: active
                                                ? Colors.white
                                                : Colors.white70,
                                            fontSize: 13.5,
                                            fontWeight: active
                                                ? FontWeight.w800
                                                : FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      if (active)
                                        const Icon(
                                          Icons.equalizer_rounded,
                                          color: Color(0xFF38BDF8),
                                          size: 18,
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
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTvScreen(BuildContext context) {
    final isTv = TvModeService.of(context);
    final isLandscape =
        !isTv && MediaQuery.of(context).orientation == Orientation.landscape;
    final wantMobileFs = !isTv && (isLandscape || _mobileFullscreen);
    final wantImmersive = wantMobileFs || (isTv && _tvFullscreen);

    if (AppSettingsService.instance.immersiveLandscape.value != wantImmersive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          AppSettingsService.instance.immersiveLandscape.value = wantImmersive;
        }
      });
    }

    if (isTv && _tvFullscreen) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      return _buildTvPureFullscreenPlayer();
    }

    if (wantMobileFs) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      return _buildFullscreenLandscapePlayer();
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }

    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final headingColor = AppColors.contentHeadingFor(context);

    final recentChannels =
        _recentIds.map(_findChannelById).whereType<Channel>().take(6).toList();

    final listColumn = Column(
      children: [
        if (!isTv)
          // 1. Reproductor embebido 16:9
          _buildEmbeddedPlayer(context),

        if (isTv)
          const SizedBox(height: 14)
        else
          // 2. Buscador de canales sobrio (en Smart TV se usa el botón Buscar del menú lateral)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              appPagePaddingHorizontal,
              10,
              appPagePaddingHorizontal,
              8,
            ),
            child: Container(
              height: 42,
              decoration: BoxDecoration(
                color: AppColors.inputSurfaceFor(context),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: border, width: 0.8),
              ),
              child: TextField(
                controller: _searchCtl,
                focusNode: _searchFocus,
                onChanged: (_) => _applyState(_applyFilters),
                style: TextStyle(color: headingColor, fontSize: 13),
                decoration: InputDecoration(
                  filled: false,
                  hintText:
                      'Buscar entre ${_all.length} canales verificados...',
                  hintStyle: TextStyle(color: subColor, fontSize: 12.5),
                  prefixIcon: Padding(
                    padding: const EdgeInsets.all(11),
                    child: InutilIcon(
                      InutilGlyph.search,
                      size: 17,
                      color: subColor,
                    ),
                  ),
                  suffixIcon: _searchCtl.text.isNotEmpty
                      ? IconButton(
                          icon: Icon(Icons.close_rounded,
                              color: subColor, size: 18),
                          onPressed: () {
                            _searchCtl.clear();
                            _applyState(_applyFilters);
                          },
                        )
                      : null,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
          ),

        // 3. Píldoras de Categorías limpias
        SizedBox(
          height: 36,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
                horizontal: appPagePaddingHorizontal),
            itemCount: _categories.length,
            itemBuilder: (context, index) {
              final cat = _categories[index];
              final selected = cat == _selectedCategory;
              return TvFocusable(
                onTap: () {
                  _applyState(() {
                    _selectedCategory = cat;
                    _applyFilters();
                  });
                },
                focusColor: isTv ? const Color(0xFF38BDF8) : null,
                descendantsAreFocusable: false,
                descendantsAreTraversable: false,
                borderRadius: BorderRadius.circular(18),
                margin: const EdgeInsets.only(right: 8),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: selected ? accent : surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: selected ? accent : border,
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    cat,
                    style: TextStyle(
                      color: selected ? onAccent : subColor,
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
              );
            },
          ),
        ),

        // 4. Sub-categorías inteligentes en Deportes
        if (_isSportsCategory) ...[
          const SizedBox(height: 6),
          SizedBox(
            height: 32,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: appPagePaddingHorizontal,
              ),
              itemCount: _TvScreenState._sportsSubTabs.length,
              itemBuilder: (context, idx) {
                final sub = _TvScreenState._sportsSubTabs[idx];
                final active = sub == _selectedSportsSub;
                return TvFocusable(
                  onTap: () {
                    _applyState(() {
                      _selectedSportsSub = sub;
                      _applyFilters();
                    });
                  },
                  focusColor: isTv ? const Color(0xFF38BDF8) : null,
                  descendantsAreFocusable: false,
                  descendantsAreTraversable: false,
                  borderRadius: BorderRadius.circular(14),
                  margin: const EdgeInsets.only(right: 7),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: active
                          ? accent.withValues(alpha: 0.16)
                          : AppColors.elevatedSurfaceFor(context),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: active ? accent.withValues(alpha: 0.65) : border,
                        width: 0.8,
                      ),
                    ),
                    child: Text(
                      sub,
                      style: TextStyle(
                        color: active ? accent : subColor,
                        fontSize: 11,
                        fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],

        // 5. Canales recientes
        if (_selectedCategory == 'Todos' &&
            _searchCtl.text.isEmpty &&
            recentChannels.isNotEmpty) ...[
          const SizedBox(height: 6),
          SizedBox(
            height: 30,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: appPagePaddingHorizontal,
              ),
              itemCount: recentChannels.length,
              itemBuilder: (context, idx) {
                final rc = recentChannels[idx];
                final active = rc.id == _currentChannel?.id;
                return TvFocusable(
                  onTap: () {
                    if (isTv && active) {
                      _enterTvFullscreen();
                    } else {
                      _switchChannel(rc);
                    }
                  },
                  focusColor: isTv ? const Color(0xFF38BDF8) : null,
                  descendantsAreFocusable: false,
                  descendantsAreTraversable: false,
                  borderRadius: BorderRadius.circular(12),
                  margin: const EdgeInsets.only(right: 7),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: active ? accent.withValues(alpha: 0.14) : surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: active ? accent.withValues(alpha: 0.5) : border,
                        width: 0.7,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.history_rounded,
                          size: 12,
                          color: active ? accent : subColor,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          rc.name,
                          style: TextStyle(
                            color: active ? headingColor : subColor,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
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

        // Conteo
        Padding(
          padding: const EdgeInsets.fromLTRB(
            appPagePaddingHorizontal,
            8,
            appPagePaddingHorizontal,
            4,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  _isSportsCategory
                      ? '$_selectedCategory · $_selectedSportsSub'
                      : _selectedCategory,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: subColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '${_shown.length} canales',
                style: TextStyle(
                  color: headingColor,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),

        // 6. Lista de canales con espacio inferior para la cápsula flotante
        Expanded(
          child: _shown.isEmpty
              ? Center(
                  child: Text(
                    'No hay canales en este filtro.',
                    style: appListCardSubtitleStyle(context),
                  ),
                )
              : ListView.builder(
                  controller: _channelListScroll,
                  padding: EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal,
                    4,
                    appPagePaddingHorizontal,
                    isTv ? 24 : 112,
                  ),
                  itemCount: _shown.length,
                  itemBuilder: (context, index) =>
                      _buildChannelTile(context, _shown[index], index),
                ),
        ),
      ],
    );

    if (!isTv) return listColumn;

    final ch = _currentChannel;
    final isCurrentFav = ch != null && _favorites.contains(ch.id);
    return Row(
      children: [
        Expanded(
          flex: 4,
          child: listColumn,
        ),
        VerticalDivider(
          width: 1,
          thickness: 0.9,
          color: AppColors.dividerFor(context),
        ),
        Expanded(
          flex: 6,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ExcludeFocus(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: _buildEmbeddedPlayer(context),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  ch?.name ?? 'Selecciona un canal',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: appTabTitleStyle(context).copyWith(fontSize: 20),
                ),
                if (ch != null) ...[
                  Text(
                    '${ch.group}${_detectedQuality.isNotEmpty ? ' · $_detectedQuality' : ''} · OK para pantalla completa',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: subColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Builder(
                    builder: (_) {
                      final guide = EpgService.instance.guideFor(ch);
                      if (guide.current == null) return const SizedBox.shrink();
                      final now = DateTime.now();
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          'Ahora: ${guide.current!.title} (${guide.current!.remainingMinutesAt(now)} min)'
                          '${guide.next != null ? '  ·  Siguiente: ${guide.next!.title}' : ''}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: headingColor.withValues(alpha: 0.88),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      );
                    },
                  ),
                ],
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    TvFocusable(
                      focusNode: _tvFullscreenBtnFocus,
                      focusColor: const Color(0xFF38BDF8),
                      focusBorderWidth: 3.0,
                      borderRadius: BorderRadius.circular(24),
                      descendantsAreFocusable: false,
                      descendantsAreTraversable: false,
                      onTap: ch == null ? null : _enterTvFullscreen,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 11,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.fullscreen_rounded,
                              size: 20,
                              color: Colors.black,
                            ),
                            SizedBox(width: 8),
                            Text(
                              'Pantalla completa',
                              style: TextStyle(
                                color: Colors.black,
                                fontWeight: FontWeight.w800,
                                fontSize: 13.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    TvFocusable(
                      focusColor: const Color(0xFF38BDF8),
                      borderRadius: BorderRadius.circular(24),
                      descendantsAreFocusable: false,
                      descendantsAreTraversable: false,
                      onTap: _shown.length > 1 ? _previousChannel : null,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: surface,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: border, width: 1),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.skip_previous_rounded,
                              size: 19,
                              color: headingColor,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Anterior',
                              style: TextStyle(
                                color: headingColor,
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    TvFocusable(
                      focusColor: const Color(0xFF38BDF8),
                      borderRadius: BorderRadius.circular(24),
                      descendantsAreFocusable: false,
                      descendantsAreTraversable: false,
                      onTap: _shown.length > 1 ? _nextChannel : null,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: surface,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: border, width: 1),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.skip_next_rounded,
                              size: 19,
                              color: headingColor,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'Siguiente',
                              style: TextStyle(
                                color: headingColor,
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (ch != null)
                      TvFocusable(
                        focusColor: const Color(0xFF38BDF8),
                        borderRadius: BorderRadius.circular(24),
                        descendantsAreFocusable: false,
                        descendantsAreTraversable: false,
                        onTap: () => _toggleFavorite(ch),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: surface,
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(color: border, width: 1),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                isCurrentFav
                                    ? Icons.star_rounded
                                    : Icons.star_border_rounded,
                                size: 19,
                                color: isCurrentFav
                                    ? AppColors.ratingGold
                                    : headingColor,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                isCurrentFav ? 'En favoritos' : 'Favorito',
                                style: TextStyle(
                                  color: headingColor,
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
        ),
      ],
    );
  }
}
