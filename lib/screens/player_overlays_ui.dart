part of 'player_screen.dart';

extension _PlayerOverlaysUi on _PlayerScreenState {
  Widget _buildGestureLayer() {
    return LayoutBuilder(
      builder: (context, box) {
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _toggleControls,
          onDoubleTapDown: (details) {
            if (_isLocked || !_hasVideo || !_isVodMode) return;
            final dx = details.localPosition.dx;
            if (dx < box.maxWidth * 0.42) {
              _seekRelative(-10);
            } else if (dx > box.maxWidth * 0.58) {
              _seekRelative(10);
            } else {
              _player.playOrPause();
            }
          },
          onVerticalDragStart: (d) {
            if (_isLocked || !_hasVideo) return;
            if (d.localPosition.dx < box.maxWidth / 2) {
              _draggingBrightness = true;
            } else {
              _draggingVolume = true;
            }
          },
          onVerticalDragUpdate: (d) {
            if (_isLocked || !_hasVideo) return;
            final delta = -d.delta.dy / 220.0;
            if (_draggingBrightness) {
              _applyState(() {
                _brightnessVal = (_brightnessVal + delta).clamp(0.05, 1.0);
              });
              DeviceControlService.setBrightness(_brightnessVal);
            } else if (_draggingVolume) {
              _applyState(() {
                _volumeVal = (_volumeVal + delta).clamp(0.0, 1.0);
              });
              _player.setVolume(_volumeVal * 100);
            }
          },
          onVerticalDragEnd: (_) {
            if (_draggingBrightness || _draggingVolume) {
              _applyState(() {
                _draggingBrightness = false;
                _draggingVolume = false;
              });
            }
          },
          child: const SizedBox.expand(),
        );
      },
    );
  }

  Widget _buildSeekRippleOverlay() {
    final isRight = _seekRippleDir > 0;
    return Align(
      alignment: isRight ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 56),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.62),
            borderRadius: BorderRadius.circular(28),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.16),
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isRight
                    ? Icons.fast_forward_rounded
                    : Icons.fast_rewind_rounded,
                color: Colors.white,
                size: 24,
              ),
              const SizedBox(width: 6),
              Text(
                '${isRight ? "+" : "-"}${_seekRippleAccum}s',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Envuelve overlays del reproductor con blur SOLO en móvil cuando el modo
  /// visual usa cristal/blur. En Smart TV / TV Box o en modo Sólido (gama baja)
  /// evita `BackdropFilter` sobre la superficie de video (previene tirones de
  /// GPU Mali-G31 por readback de `SurfaceTexture`).
  Widget _wrapPlayerGlassOverlay({
    required Widget child,
    double sigmaMobile = 14,
  }) {
    if (TvModeService.instance.isTv ||
        !AppColors.surfaceBackgroundModeFor(context).usesBackdrop) {
      return child;
    }
    return BackdropFilter(
      filter: ImageFilter.blur(
        sigmaX: sigmaMobile,
        sigmaY: sigmaMobile,
        tileMode: TileMode.clamp,
      ),
      child: child,
    );
  }

  Widget _buildVerticalGaugeOverlay(Color accent) {
    final isB = _draggingBrightness;
    final val = isB ? _brightnessVal : _volumeVal;
    return Center(
      child: RepaintBoundary(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: _wrapPlayerGlassOverlay(
            sigmaMobile: 16,
            child: Container(
              width: 152,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: const Color(0xFF101116).withValues(
                  alpha: TvModeService.instance.isTv ? 0.92 : 0.8,
                ),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.14),
                  width: 0.8,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isB
                        ? Icons.brightness_6_rounded
                        : (val <= 0.01
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded),
                    color: Colors.white,
                    size: 24,
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: val,
                      minHeight: 4,
                      backgroundColor: Colors.white.withValues(alpha: 0.18),
                      valueColor: AlwaysStoppedAnimation(accent),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${(val * 100).round()}%',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Pantalla de carga minimalista y elegante (póster difuminado + progreso honesto)
  Widget _buildLoadingOverlay(Color accent) {
    final blurRadius = TvModeService.instance.isTv ? 10.0 : 22.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.posterUrl.isNotEmpty)
          RepaintBoundary(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: blurRadius,
                sigmaY: blurRadius,
                tileMode: TileMode.clamp,
              ),
              child: Opacity(
                opacity: 0.28,
                child: FastArtwork(
                  url: widget.posterUrl.startsWith('http')
                      ? widget.posterUrl
                      : '',
                  localFilePath: widget.posterUrl.startsWith('http')
                      ? null
                      : widget.posterUrl,
                  tier: ArtworkTier.backdrop,
                  cacheWidth: TvModeService.instance.isTv ? 360 : 540,
                  fit: BoxFit.cover,
                  errorWidget: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        Container(color: const Color(0xFF070709).withValues(alpha: 0.72)),
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 34,
                height: 34,
                child: CircularProgressIndicator(
                  color: accent,
                  strokeWidth: 2.6,
                ),
              ),
              const SizedBox(height: 18),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  _activeTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _statusMessage,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.65),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Tarjeta de error sobria en vidrio obsidiana — NUNCA tapada por botones Play
  Widget _buildErrorOverlay(Color accent) {
    return Container(
      color: const Color(0xFF070709).withValues(alpha: 0.94),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: const Color(0xFF101116),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.12),
              width: 0.9,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(
                  Icons.wifi_off_rounded,
                  color: Colors.white70,
                  size: 24,
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'No se pudo reproducir el video',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.25,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _error ?? '',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.65),
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
              if (NetworkConfigService.instance.playbackHint != null) ...[
                const SizedBox(height: 10),
                Text(
                  NetworkConfigService.instance.playbackHint!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFF34D399),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TvFocusable(
                    autofocus: TvModeService.of(context),
                    focusColor: const Color(0xFF38BDF8),
                    borderRadius: BorderRadius.circular(24),
                    descendantsAreFocusable: false,
                    descendantsAreTraversable: false,
                    onTap: _retryCurrent,
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppColors.playbackPrimaryBackground,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 10,
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.refresh_rounded,
                            color: AppColors.playbackPrimaryForeground,
                            size: 18,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'Reintentar',
                            style: TextStyle(
                              color: AppColors.playbackPrimaryForeground,
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  TvFocusable(
                    focusColor: const Color(0xFF38BDF8),
                    borderRadius: BorderRadius.circular(22),
                    descendantsAreFocusable: false,
                    descendantsAreTraversable: false,
                    onTap: () => Navigator.of(context).pop(
                      _hasChannels ? widget.channelList![_channelIndex] : null,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.24),
                        ),
                      ),
                      child: const Text(
                        'Volver',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLockedOverlay() {
    return SafeArea(
      child: Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: _glassPillButton(
            icon: Icons.lock_open_rounded,
            label: 'Desbloquear',
            onTap: () {
              _applyState(() {
                _isLocked = false;
                _showControls = true;
              });
              _resetHideTimer();
            },
          ),
        ),
      ),
    );
  }

  /// Barra inferior minimalista solo para adelantar/atrasar con ◀/▶ en Smart TV
  /// (cero iconos ni botones tapando la película; se oculta sola en 2.2s).
  Widget _buildMinimalTvSeekBar(Color accent) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.fromLTRB(36, 28, 36, 24),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [
                Colors.black.withValues(alpha: 0.85),
                Colors.transparent,
              ],
            ),
          ),
          child: StreamBuilder<Duration>(
            stream: _player.stream.position,
            initialData: _player.state.position,
            builder: (context, snap) {
              final pos = snap.data ?? Duration.zero;
              final dur = _player.state.duration;
              final ratio = dur.inMilliseconds > 0
                  ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
                  : 0.0;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _activeTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Text(
                        '${_fmt(pos)}  /  ${dur > Duration.zero ? _fmt(dur) : '--:--'}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: ratio,
                      minHeight: 5,
                      backgroundColor: Colors.white.withValues(alpha: 0.22),
                      valueColor: const AlwaysStoppedAnimation(
                        Color(0xFF38BDF8),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// Banner minimalista de cambio de canal en Smart TV (sin iconos; se oculta solo).
  Widget _buildMinimalTvLiveBanner() {
    final chNum = '${_channelIndex + 1}'.padLeft(3, '0');
    final curCh = _hasChannels && _channelIndex < widget.channelList!.length
        ? widget.channelList![_channelIndex]
        : null;
    final epg = curCh != null ? EpgService.instance.guideFor(curCh) : null;
    final now = DateTime.now();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.fromLTRB(32, 30, 32, 24),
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
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: const Color(0xFF38BDF8).withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFF38BDF8).withValues(alpha: 0.55),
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
                            _activeTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 19,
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
                            borderRadius: BorderRadius.circular(5),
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
                              color: Colors.white.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(5),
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
                    if (epg?.current != null) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Ahora: ${epg!.current!.title} (${epg.current!.remainingMinutesAt(now)} min)'
                              '${epg.next != null ? '  ·  Siguiente: ${epg.next!.title}' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: epg.current!.progressAt(now),
                          minHeight: 3,
                          backgroundColor: Colors.white.withValues(alpha: 0.16),
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            Color(0xFF38BDF8),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Text(
                      '$_activeSubtitle  ·  ▲▼ Cambiar canal  ·  OK Guía  ·  ▶ Ajuste  ·  Atrás Salir',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.68),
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
    );
  }

  /// Mini-guía lateral translúcida de canales en PlayerScreen para Smart TV.
  Widget _buildTvChannelsDrawer() {
    final chs = widget.channelList!;
    return Align(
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
                  const Text(
                    'Canales en Vivo',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    '${chs.length} canales',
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                itemCount: chs.length,
                itemBuilder: (_, i) {
                  final ch = chs[i];
                  final active = i == _channelIndex;
                  return TvFocusable(
                    autofocus: active,
                    descendantsAreFocusable: false,
                    descendantsAreTraversable: false,
                    focusColor: const Color(0xFF38BDF8),
                    focusScale: 1.015,
                    borderRadius: BorderRadius.circular(12),
                    margin: const EdgeInsets.only(bottom: 6),
                    onTap: () {
                      _applyState(() => _tvChannelDrawerOpen = false);
                      if (!active) _playChannelAt(i);
                      _showTvLiveBanner();
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _focusNode.requestFocus();
                      });
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: active
                            ? const Color(0xFF38BDF8).withValues(alpha: 0.16)
                            : Colors.white.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: active
                              ? const Color(0xFF38BDF8).withValues(alpha: 0.6)
                              : Colors.white.withValues(alpha: 0.08),
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 32,
                            child: Text(
                              '${i + 1}'.padLeft(3, '0'),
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
                              ch.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: active ? Colors.white : Colors.white70,
                                fontSize: 13.5,
                                fontWeight:
                                    active ? FontWeight.w800 : FontWeight.w600,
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
    );
  }

  /// Controles flotantes cinematográficos (estética sobria Inútil Music)
  Widget _buildCinemaControls(Color accent) {
    final isTv = TvModeService.of(context);
    return Stack(
      children: [
        // Viñetas sutiles arriba y abajo
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.72),
                    Colors.transparent,
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.84),
                  ],
                  stops: const [0.0, 0.24, 0.68, 1.0],
                ),
              ),
            ),
          ),
        ),

        // Barra superior
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 14, 0),
            child: Builder(
              builder: (context) {
                // En vertical (~400 dp) los 10 iconos no caben junto al título:
                // título en su propia fila y acciones en una fila deslizable.
                final portrait = !isTv &&
                    MediaQuery.orientationOf(context) == Orientation.portrait;
                final header = <Widget>[
                  _iconCircle(
                    icon: Icons.arrow_back_rounded,
                    onTap: () => Navigator.of(context).pop(
                      _hasChannels ? widget.channelList![_channelIndex] : null,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: MarqueeText(
                                _activeTitle,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.2,
                                ),
                              ),
                            ),
                            if (_detectedQuality.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.14),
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
                            ],
                          ],
                        ),
                        if (_activeSubtitle.isNotEmpty)
                          MarqueeText(
                            _activeSubtitle,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.65),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                      ],
                    ),
                  ),
                ];
                final actions = <Widget>[
                  if (_hasChannels)
                    _iconCircle(
                      icon: Icons.list_rounded,
                      tooltip: 'Canales',
                      onTap: _openChannelsSheet,
                    ),
                  if (_activePlayables.length > 1)
                    _iconCircle(
                      icon: Icons.dns_outlined,
                      tooltip: 'Servidores',
                      onTap: _openServersSheet,
                    ),
                  if (_isVodMode) ...[
                    _iconCircle(
                      icon: Icons.speed_rounded,
                      tooltip: 'Velocidad',
                      onTap: _openSpeedSheet,
                    ),
                    _iconCircle(
                      icon: Icons.subtitles_outlined,
                      tooltip: 'Audio y subtítulos',
                      onTap: _openTracksSheet,
                    ),
                    ListenableBuilder(
                      listenable: WatchPartyService.instance,
                      builder: (context, _) {
                        final party = WatchPartyService.instance;
                        final active = party.isInRoom;
                        final count = party.memberCount;
                        return Tooltip(
                          message: active
                              ? 'Sala ${party.room!.code} ($count)'
                              : 'Sala de Cine (ver con amigos)',
                          child: Padding(
                            padding: const EdgeInsets.only(left: 4),
                            child: TvFocusable(
                              focusColor: const Color(0xFF38BDF8),
                              borderRadius: BorderRadius.circular(19),
                              descendantsAreFocusable: false,
                              descendantsAreTraversable: false,
                              onTap: _openWatchPartySheet,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: active
                                      ? accent.withValues(alpha: 0.24)
                                      : Colors.black.withValues(alpha: 0.38),
                                  borderRadius: BorderRadius.circular(19),
                                  border: Border.all(
                                    color: active
                                        ? accent.withValues(alpha: 0.72)
                                        : Colors.white.withValues(alpha: 0.14),
                                    width: 0.7,
                                  ),
                                ),
                                padding: EdgeInsets.symmetric(
                                  horizontal: active ? 10 : 9,
                                  vertical: 9,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.groups_rounded,
                                      size: 18,
                                      color: active ? accent : Colors.white,
                                    ),
                                    if (active) ...[
                                      const SizedBox(width: 5),
                                      Text(
                                        '${party.room!.code} · $count',
                                        style: TextStyle(
                                          color: accent,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                  ListenableBuilder(
                    listenable: SleepTimerService.instance,
                    builder: (context, _) {
                      final timer = SleepTimerService.instance;
                      return Tooltip(
                        message: timer.isActive
                            ? 'Sueño: ${timer.shortLabel}'
                            : 'Temporizador de sueño',
                        child: Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: TvFocusable(
                            focusColor: const Color(0xFF38BDF8),
                            borderRadius: BorderRadius.circular(19),
                            descendantsAreFocusable: false,
                            descendantsAreTraversable: false,
                            onTap: () {
                              InutilSleepTimerSheet.show(
                                context,
                                showEndOfEpisode: _hasEpisodes,
                              );
                              _resetHideTimer();
                            },
                            child: Container(
                              decoration: BoxDecoration(
                                color: timer.isActive
                                    ? accent.withValues(alpha: 0.24)
                                    : Colors.black.withValues(alpha: 0.38),
                                borderRadius: BorderRadius.circular(19),
                                border: Border.all(
                                  color: timer.isActive
                                      ? accent.withValues(alpha: 0.7)
                                      : Colors.white.withValues(alpha: 0.14),
                                  width: 0.7,
                                ),
                              ),
                              padding: EdgeInsets.symmetric(
                                horizontal: timer.isActive ? 10 : 9,
                                vertical: 9,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  InutilIcon(
                                    InutilGlyph.sleepTimer,
                                    size: 18,
                                    color:
                                        timer.isActive ? accent : Colors.white,
                                    filled: timer.isActive,
                                  ),
                                  if (timer.isActive) ...[
                                    const SizedBox(width: 5),
                                    Text(
                                      timer.shortLabel,
                                      style: TextStyle(
                                        color: accent,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  if (!isTv) ...[
                    _iconCircle(
                      icon: Icons.picture_in_picture_alt_rounded,
                      tooltip: 'Ventana flotante (PiP)',
                      onTap: () async {
                        final ok = await DeviceControlService.enterPipMode();
                        if (!ok) {
                          _showHudToast(
                              'PiP no disponible en este dispositivo');
                        }
                      },
                    ),
                    if (_activePlayables.isNotEmpty &&
                        _current < _activePlayables.length &&
                        _activePlayables[_current].url.startsWith('http'))
                      _iconCircle(
                        icon: Icons.cast_rounded,
                        tooltip: 'Enviar a Cast / DLNA externo',
                        onTap: () async {
                          final url = _activePlayables[_current].url;
                          final ok =
                              await DeviceControlService.castExternalVideo(
                            url,
                            title: _activeTitle,
                          );
                          if (!ok) {
                            _showHudToast(
                              'Instala Web Video Caster o VLC para Cast/DLNA',
                            );
                          }
                        },
                      ),
                    _iconCircle(
                      icon: Icons.lock_outline_rounded,
                      tooltip: 'Bloquear pantalla',
                      onTap: () => _applyState(() => _isLocked = true),
                    ),
                    _iconCircle(
                      icon: Icons.screen_rotation_rounded,
                      tooltip: 'Rotar',
                      onTap: _toggleOrientation,
                    ),
                  ],
                ];
                if (!portrait) {
                  return Row(children: [...header, ...actions]);
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: header),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        reverse: true,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: actions,
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),

        // Controles centrales: SOLO si el video está reproduciéndose sin errores ni carga!
        if (_canShowCenterPlaybackControls)
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_isVodMode) ...[
                  _centerSecondaryBtn(
                    icon: Icons.replay_10_rounded,
                    onTap: () => _seekRelative(-10),
                  ),
                  const SizedBox(width: 28),
                ] else if (_hasChannels) ...[
                  _centerSecondaryBtn(
                    icon: Icons.skip_previous_rounded,
                    onTap: () => _playChannelAt(_channelIndex - 1),
                  ),
                  const SizedBox(width: 28),
                ],
                // Botón Play/Pausa blanco puro minimalista (100% enfocable con D-pad en TV)
                TvFocusable(
                  focusNode: _playPauseFocusNode,
                  focusColor: const Color(0xFF38BDF8),
                  focusBorderWidth: 3.2,
                  focusScale: 1.08,
                  borderRadius: BorderRadius.circular(36),
                  descendantsAreFocusable: false,
                  descendantsAreTraversable: false,
                  onTap: () {
                    _player.playOrPause();
                    _resetHideTimer();
                  },
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppColors.playbackPrimaryBackground,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.48),
                          blurRadius: 20,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Icon(
                      _isPlaying
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      color: AppColors.playbackPrimaryForeground,
                      size: 36,
                    ),
                  ),
                ),
                if (_isVodMode) ...[
                  const SizedBox(width: 28),
                  _centerSecondaryBtn(
                    icon: Icons.forward_10_rounded,
                    onTap: () => _seekRelative(10),
                  ),
                ] else if (_hasChannels) ...[
                  const SizedBox(width: 28),
                  _centerSecondaryBtn(
                    icon: Icons.skip_next_rounded,
                    onTap: () => _playChannelAt(_channelIndex + 1),
                  ),
                ],
              ],
            ),
          ),

        // Barra inferior (scrubber + episodios + ajuste)
        if (_error == null)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_isVodMode) _buildProgressBar(accent),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        _glassPillButton(
                          icon: Icons.aspect_ratio_rounded,
                          // En vertical sólo icono: evita desbordar la fila
                          // inferior junto a episodios y volumen.
                          label: (!isTv &&
                                  MediaQuery.orientationOf(context) ==
                                      Orientation.portrait)
                              ? ''
                              : (_fit == BoxFit.contain
                                  ? 'Original'
                                  : (_fit == BoxFit.cover
                                      ? 'Lleno'
                                      : 'Expandido')),
                          onTap: _cycleAspectFit,
                        ),
                        const Spacer(),
                        if (_hasEpisodes) ...[
                          if (_episodeIndex > 0)
                            _iconCircle(
                              icon: Icons.skip_previous_rounded,
                              onTap: () => _playEpisode(_episodeIndex - 1),
                            ),
                          const SizedBox(width: 6),
                          _glassPillButton(
                            icon: Icons.video_library_outlined,
                            label:
                                'Ep. ${widget.episodeList![_episodeIndex].episodeNumber}',
                            onTap: _openEpisodesSheet,
                          ),
                          if (_hasNextEpisode) ...[
                            const SizedBox(width: 6),
                            ValueListenableBuilder<NextEpisodePreloadState>(
                              valueListenable:
                                  NextEpisodePreloader.instance.state,
                              builder: (_, ps, __) {
                                final nextEp =
                                    widget.episodeList![_episodeIndex + 1];
                                final isNextReady = widget.vodItem != null &&
                                    ps.matches(widget.vodItem!.id, nextEp) &&
                                    ps.isReady;
                                return Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    _iconCircle(
                                      icon: Icons.skip_next_rounded,
                                      tooltip: isNextReady
                                          ? 'Siguiente precargado (instantáneo)'
                                          : 'Siguiente episodio',
                                      onTap: () =>
                                          _playEpisode(_episodeIndex + 1),
                                    ),
                                    if (isNextReady)
                                      Positioned(
                                        right: -1,
                                        top: -1,
                                        child: Container(
                                          width: 10,
                                          height: 10,
                                          decoration: const BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: Color(0xFF34D399),
                                          ),
                                        ),
                                      ),
                                  ],
                                );
                              },
                            ),
                          ],
                          const Spacer(),
                        ],
                        if (!_isVodMode)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.liveRed.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: AppColors.liveRed.withValues(alpha: 0.5),
                                width: 0.7,
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CircleAvatar(
                                  radius: 3,
                                  backgroundColor: AppColors.liveRed,
                                ),
                                SizedBox(width: 5),
                                Text(
                                  'EN VIVO',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        const SizedBox(width: 8),
                        _iconCircle(
                          icon: _volumeVal <= 0.01
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          onTap: () {
                            _applyState(() {
                              _volumeVal = _volumeVal > 0.01 ? 0.0 : 1.0;
                            });
                            _player.setVolume(_volumeVal * 100);
                            _resetHideTimer();
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildProgressBar(Color accent) {
    final isTv = TvModeService.of(context);
    return StreamBuilder<Duration>(
      stream: _player.stream.position,
      initialData: _player.state.position,
      builder: (context, posSnap) {
        final rawPos = posSnap.data ?? Duration.zero;
        final dur = _player.state.duration;
        final canSeek = _hasVideo && dur > const Duration(seconds: 2);
        // Mientras libmpv completa el salto tras soltar la barra, mantén la
        // posición visual en el destino elegido (sin rebotar a 0:00/anterior).
        var displayPos = rawPos;
        if (_scrubbingMs != null) {
          displayPos = Duration(milliseconds: _scrubbingMs!.round());
        } else if (_pendingVisualSeekTarget != null &&
            _pendingVisualSeekUntil != null) {
          final now = DateTime.now();
          final settled =
              (rawPos - _pendingVisualSeekTarget!).abs() <=
                  const Duration(seconds: 12);
          if (settled || now.isAfter(_pendingVisualSeekUntil!)) {
            _pendingVisualSeekTarget = null;
            _pendingVisualSeekUntil = null;
          } else {
            displayPos = _pendingVisualSeekTarget!;
          }
        }
        final pos = displayPos;
        final maxSec =
            dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1.0;
        final val = pos.inMilliseconds.clamp(0, maxSec.toInt()).toDouble();

        final sliderWidget = SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: _scrubberFocused ? 5.0 : 3.2,
            thumbShape: RoundSliderThumbShape(
              enabledThumbRadius: _scrubberFocused ? 8.5 : 6.5,
            ),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            activeTrackColor:
                _scrubberFocused ? const Color(0xFF38BDF8) : accent,
            inactiveTrackColor: Colors.white.withValues(alpha: 0.22),
            thumbColor:
                _scrubberFocused ? const Color(0xFF38BDF8) : Colors.white,
            overlayColor: Colors.white.withValues(alpha: 0.14),
          ),
          child: Slider(
            value: val,
            min: 0,
            max: maxSec,
            onChangeStart: !canSeek
                ? null
                : (v) {
                    _hideTimer?.cancel();
                    // Pausa el video mientras se arrastra: se queda congelado
                    // sin vaciar su buffer ni recargar segmentos hasta soltar.
                    _wasPlayingBeforeScrub = _player.state.playing;
                    if (_wasPlayingBeforeScrub) {
                      unawaited(_player.pause().catchError((_) {}));
                    }
                    _scrubSessionGen++;
                    _applyState(() {
                      _scrubOriginMs =
                          _player.state.position.inMilliseconds.toDouble();
                      _scrubbingMs = v;
                    });
                    _previewScrubFrame(v);
                  },
            onChanged: !canSeek
                ? null
                : (v) {
                    _applyState(() => _scrubbingMs = v);
                    _previewScrubFrame(v);
                  },
            onChangeEnd: !canSeek
                ? null
                : (v) {
                    _cancelPreviewScrub();
                    final targetMs = v.round();
                    final wasPlaying = _wasPlayingBeforeScrub;
                    _wasPlayingBeforeScrub = false;
                    final targetDur = Duration(milliseconds: targetMs);
                    _applyState(() {
                      _scrubbingMs = null;
                      _scrubOriginMs = null;
                      _pendingVisualSeekTarget = targetDur;
                      _pendingVisualSeekUntil = DateTime.now()
                          .add(const Duration(milliseconds: 3500));
                    });
                    // Seek serializado + reanudación segura + guardián anti-0:00.
                    unawaited(
                      _commitSeekAndResume(
                        targetDur,
                        resumePlayback: wasPlaying,
                      ),
                    );
                    if (!_suppressWatchPartySync &&
                        WatchPartyService.instance.isHost) {
                      _publishWatchPartyState(
                        force: true,
                        overridePositionMs: targetMs,
                      );
                    }
                    _resetHideTimer();
                  },
          ),
        );

        return Column(
          children: [
            if (_scrubbingMs != null && _isVodMode && dur > Duration.zero)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: LayoutBuilder(
                  builder: (context, constraints) =>
                      _buildTrickPlayPreviewBubble(
                    accent: accent,
                    target: pos,
                    duration: dur,
                    barWidth: constraints.maxWidth,
                    thumbBytes: _scrubThumbBytes,
                    thumbMs: _scrubThumbMs,
                  ),
                ),
              ),
            if (isTv)
              Focus(
                focusNode: _scrubberFocusNode,
                descendantsAreFocusable: false,
                descendantsAreTraversable: false,
                onFocusChange: (f) {
                  if (_scrubberFocused != f) {
                    _applyState(() => _scrubberFocused = f);
                  }
                },
                onKeyEvent: (node, ev) {
                  if (ev is! KeyDownEvent && ev is! KeyRepeatEvent) {
                    return KeyEventResult.ignored;
                  }
                  if (ev.logicalKey == LogicalKeyboardKey.arrowRight) {
                    _seekRelative(10);
                    return KeyEventResult.handled;
                  }
                  if (ev.logicalKey == LogicalKeyboardKey.arrowLeft) {
                    _seekRelative(-10);
                    return KeyEventResult.handled;
                  }
                  if (ev is KeyDownEvent &&
                      (ev.logicalKey == LogicalKeyboardKey.select ||
                          ev.logicalKey == LogicalKeyboardKey.enter)) {
                    _player.playOrPause();
                    _resetHideTimer();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: _scrubberFocused
                      ? BoxDecoration(
                          color:
                              const Color(0xFF38BDF8).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: const Color(0xFF38BDF8),
                            width: 1.6,
                          ),
                        )
                      : null,
                  child: sliderWidget,
                ),
              )
            else
              sliderWidget,
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _fmt(pos),
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (isTv && _scrubberFocused)
                    const Text(
                      '◀ -10s  ·  ▶ +10s',
                      style: TextStyle(
                        color: Color(0xFF38BDF8),
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  Text(
                    dur > Duration.zero ? _fmt(dur) : '--:--',
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// Burbuja de tiempo al arrastrar/saltar: tiempo exacto, delta relativo
  /// Burbuja de scrubbing preview estilo Netflix/YouTube: miniatura 16:9
  /// extraída por [ScrubThumbnailEngine] (sin tocar el reproductor principal) +
  /// tiempo exacto, delta relativo (`+05:20` / `-01:10`) y capítulo SmartSkip.
  Widget _buildTrickPlayPreviewBubble({
    required Color accent,
    required Duration target,
    required Duration duration,
    required double barWidth,
    Uint8List? thumbBytes,
    double? thumbMs,
  }) {
    const cardW = 132.0;
    const cardH = 40.0;
    const thumbW = 160.0;
    const thumbH = 90.0;
    final showThumbSlot = _scrubThumbEngine.enabled && !widget.isTrailer;
    final hasThumb = thumbBytes != null && thumbBytes.isNotEmpty;
    final thumbFresh = hasThumb &&
        _scrubThumbAtMs != null &&
        DateTime.now().millisecondsSinceEpoch - _scrubThumbAtMs! < 12000;

    final durMs = duration.inMilliseconds.clamp(1, 1 << 30);
    final fraction = (target.inMilliseconds / durMs).clamp(0.0, 1.0);
    final cardW2 = (showThumbSlot || thumbFresh) ? thumbW : cardW;
    final idealLeft = (fraction * barWidth) - (cardW2 / 2);
    final maxLeft = (barWidth - cardW2 - 6).clamp(6.0, double.infinity);
    final left = idealLeft.clamp(6.0, maxLeft);

    final deltaSec = _scrubOriginMs != null
        ? ((target.inMilliseconds - _scrubOriginMs!) / 1000).round()
        : 0;
    final absDelta = Duration(seconds: deltaSec.abs());
    final deltaText =
        deltaSec == 0 ? '' : '${deltaSec > 0 ? '+' : '-'}${_fmt(absDelta)}';

    final targetSec = target.inMilliseconds / 1000.0;
    String chapterLabel = '';
    for (final seg in _smartSkipSegments) {
      if (targetSec >= seg.startSec && targetSec <= seg.endSec) {
        chapterLabel = switch (seg.kind) {
          SkipSegmentKind.intro => 'Intro',
          SkipSegmentKind.recap => 'Resumen',
          SkipSegmentKind.ending => 'Créditos',
        };
        break;
      }
    }

    return SizedBox(
      height: (showThumbSlot || thumbFresh) ? thumbH + 30 : cardH,
      width: barWidth,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: left,
            top: 0,
            width: cardW2,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xF00E1015),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.24),
                  width: 1.0,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.55),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: (showThumbSlot || thumbFresh)
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: thumbW,
                            height: thumbH,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                const ColoredBox(color: Color(0xFF141720)),
                                ValueListenableBuilder<VideoController?>(
                                  valueListenable:
                                      _scrubThumbEngine.controllerNotifier,
                                  builder: (context, vc, _) {
                                    if (vc == null) {
                                      return const SizedBox.shrink();
                                    }
                                    return IgnorePointer(
                                      child: Video(
                                        controller: vc,
                                        width: thumbW,
                                        height: thumbH,
                                        fit: BoxFit.cover,
                                        fill: const Color(0xFF141720),
                                        filterQuality: FilterQuality.low,
                                        controls: NoVideoControls,
                                        wakelock: false,
                                        pauseUponEnteringBackgroundMode: false,
                                        resumeUponEnteringForegroundMode: false,
                                      ),
                                    );
                                  },
                                ),
                                ValueListenableBuilder<bool>(
                                  valueListenable:
                                      _scrubThumbEngine.frameReadyNotifier,
                                  builder: (context, ready, _) {
                                    if (ready) return const SizedBox.shrink();
                                    if (thumbFresh) {
                                      return Image.memory(
                                        thumbBytes,
                                        width: thumbW,
                                        height: thumbH,
                                        fit: BoxFit.cover,
                                        gaplessPlayback: true,
                                      );
                                    }
                                    return const ColoredBox(
                                      color: Color(0xFF141720),
                                      child: Center(
                                        child: SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white54,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                                ValueListenableBuilder<bool>(
                                  valueListenable:
                                      _scrubThumbEngine.seekingNotifier,
                                  builder: (context, seeking, _) {
                                    if (!seeking ||
                                        !_scrubThumbEngine
                                            .frameReadyNotifier.value) {
                                      return const SizedBox.shrink();
                                    }
                                    return Positioned(
                                      top: 6,
                                      right: 6,
                                      child: Container(
                                        padding: const EdgeInsets.all(3),
                                        decoration: BoxDecoration(
                                          color: Colors.black
                                              .withValues(alpha: 0.55),
                                          shape: BoxShape.circle,
                                        ),
                                        child: const SizedBox(
                                          width: 10,
                                          height: 10,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.6,
                                            color: Colors.white70,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 5),
                            child: _buildBubbleTextRow(
                              target: target,
                              deltaText: deltaText,
                              chapterLabel: chapterLabel,
                              accent: accent,
                            ),
                          ),
                        ],
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: _buildBubbleTextRow(
                        target: target,
                        deltaText: deltaText,
                        chapterLabel: chapterLabel,
                        accent: accent,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  /// Contenido de texto de la burbuja: tiempo objetivo + delta relativo +
  /// capítulo SmartSkip (Intro/Resumen/Créditos).
  Widget _buildBubbleTextRow({
    required Duration target,
    required String deltaText,
    required String chapterLabel,
    required Color accent,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              _fmt(target),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w800,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            if (deltaText.isNotEmpty) ...[
              const SizedBox(width: 6),
              Text(
                deltaText,
                style: TextStyle(
                  color: accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
        if (chapterLabel.isNotEmpty)
          Text(
            chapterLabel,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.7),
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
            ),
          ),
      ],
    );
  }

  /// Solicita la miniatura para [targetMs] al motor aislado [ScrubThumbnailEngine].
  ///
  /// El reproductor principal JAMÁS recibe seeks ni `screenshot()` durante el
  /// arrastre: permanece pausado con su buffer intacto hasta que el usuario
  /// suelta la barra en `onChangeEnd`.
  void _previewScrubFrame(double targetMs) {
    if (!_isVodMode || widget.isTrailer) return;
    final sessionGen = _scrubSessionGen;
    _scrubThumbEngine.requestFrame(
      targetMs,
      onFrame: (bytes, capturedMs) {
        if (!mounted || sessionGen != _scrubSessionGen || _scrubbingMs == null) {
          return;
        }
        _applyState(() {
          _scrubThumbBytes = bytes;
          _scrubThumbMs = capturedMs;
          _scrubThumbAtMs = DateTime.now().millisecondsSinceEpoch;
        });
      },
    );
  }

  void _cancelPreviewScrub() {
    _scrubSessionGen++;
    _scrubThumbEngine.cancelPending();
  }
}
