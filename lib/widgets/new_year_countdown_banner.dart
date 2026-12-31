import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_remote_config_service.dart';
import '../services/app_settings_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/inutix_seasonal_theme.dart';
import '../theme/new_year_countdown.dart';
import 'frame_rate_ticker_provider.dart';
import 'tv_focusable.dart';

bool get _isFlutterTestBanner {
  try {
    return WidgetsBinding.instance.runtimeType
        .toString()
        .contains('TestWidgetsFlutterBinding');
  } catch (_) {
    return false;
  }
}

const Set<ActiveSeasonalTheme> _kBannerAllowedSeasonalThemes =
    <ActiveSeasonalTheme>{
  ActiveSeasonalTheme.newYear,
  ActiveSeasonalTheme.winter,
  ActiveSeasonalTheme.christmasLight,
};

/// Live New Year countdown banner for Home (noon-to-noon in user's IANA zone).
///
/// Rules:
/// - Respects [AppSettingsService.seasonalEffectMode]: when `off`, renders
///   nothing and runs zero timers/tickers.
/// - Visible **strictly** inside the user's own IANA timezone window:
///   `Dec 31 12:00 → Jan 1 12:00` local (12h countdown + 12h celebration).
///   Never opened early before `Dec 31 12:00` local even when Sydney or other
///   showcase cities are already in Dec 31 or Jan 1.
/// - `Dec 31 12:00–23:59` local: displays user's own IANA timezone countdown
///   digits FIRST, plus the 9 showcase cities below (defaulting to Ciudad de
///   México `mexico_city`, persisted in SharedPreferences) and fireworks.
/// - `Jan 1 00:00–11:59` local (`userZonePassed == true`): displays **only**
///   «¡Feliz Año Nuevo!» + fireworks, hiding all digits and showcase cities.
/// - From `Jan 1 12:00` local: hidden (`SizedBox.shrink()`).
/// - Preserves Smart TV ~12 FPS throttle (`_tvFrameAccumulator < 0.083`).
class NewYearCountdownBanner extends StatefulWidget {
  const NewYearCountdownBanner({
    super.key,
    this.nowOverride,
    this.userTimeZoneOverride,
    this.countryCodeOverride,
    this.spanishOverride,
    this.horizontalPadding = 16,
  });

  /// Fixed timestamp override for deterministic widget tests and previews.
  final DateTime? nowOverride;

  /// Optional fixed IANA timezone identifier for deterministic tests/previews.
  final String? userTimeZoneOverride;

  /// Optional fixed ISO-3166 country code for deterministic tests.
  final String? countryCodeOverride;

  /// Optional language override (`true` = Spanish, `false` = English).
  final bool? spanishOverride;

  final double horizontalPadding;

  @override
  State<NewYearCountdownBanner> createState() => _NewYearCountdownBannerState();
}

class _NewYearCountdownBannerState extends State<NewYearCountdownBanner> {
  Timer? _clockTimer;
  final _vsync = FrameRateTickerProvider();
  Ticker? _fxTicker;
  Duration _lastTick = Duration.zero;
  double _elapsedSeconds = 2.6;
  double _tvFrameAccumulator = 0.0;
  late DateTime _nowUtc;
  String _selectedCityId = kDefaultNewYearShowcaseCityId;
  bool _hasManualSelectionInSession = false;
  bool _hasRestoredSavedCity = false;
  bool _fxActive = false;

  @override
  void initState() {
    super.initState();
    _nowUtc = (widget.nowOverride ?? DateTime.now()).toUtc();
    _selectedCityId =
        AppRemoteConfigService.instance.seasonal.defaultShowcaseCity;
    unawaited(_restoreSelectedCity());
    _configureClockTimer();
  }

  DateTime get _effectiveNowUtc => (widget.nowOverride ?? _nowUtc).toUtc();

  Future<void> _restoreSelectedCity() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(kNewYearSelectedCityPrefsKey)?.trim();
      if (!mounted || _hasManualSelectionInSession) return;
      if (saved == null || saved.isEmpty || saved == _selectedCityId) return;
      final board = NewYearCountdownBoard.compute(_effectiveNowUtc);
      final candidate = board.byId(saved);
      if (candidate == null || candidate.spec.id == kUserTimeZoneSpecId) {
        return;
      }
      final nextCityId = candidate.hasPassedIntoYear(board.referenceNewYear)
          ? board.featuredCity.spec.id
          : saved;
      if (nextCityId == _selectedCityId) return;
      setState(() {
        _hasRestoredSavedCity = true;
        _selectedCityId = nextCityId;
      });
    } catch (_) {
      // Non-fatal in headless tests without mock prefs.
    }
  }

  Future<void> _persistSelectedCity(String cityId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kNewYearSelectedCityPrefsKey, cityId);
    } catch (_) {
      // Keep selection in memory.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_isFlutterTestBanner) {
      _vsync.setDisplayRefreshRate(View.of(context).display.refreshRate);
    }
    _syncFxTicker();
  }

  @override
  void didUpdateWidget(covariant NewYearCountdownBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nowOverride != widget.nowOverride) {
      _nowUtc = (widget.nowOverride ?? DateTime.now()).toUtc();
      _configureClockTimer();
    }
  }

  ResolvedDeviceTimeZone _resolveUserZone(String countryCode) {
    if (widget.userTimeZoneOverride != null) {
      return DeviceTimeZoneResolver.instance.resolveByIanaId(
        widget.userTimeZoneOverride,
        countryCode: countryCode,
      );
    }
    return DeviceTimeZoneResolver.instance.currentOrFallback(
      countryCode: countryCode,
    );
  }

  void _configureClockTimer() {
    _clockTimer?.cancel();
    _clockTimer = null;
    if (widget.nowOverride != null || _isFlutterTestBanner) return;

    final countryCode =
        widget.countryCodeOverride ?? detectDeviceCountryCode();
    final userZone = _resolveUserZone(countryCode);
    final board = NewYearCountdownBoard.compute(
      _effectiveNowUtc,
      userZoneSpec: userZone.spec,
    );
    final visible = board.userZone?.isCountdownVisible ?? false;
    final interval =
        visible ? const Duration(seconds: 1) : const Duration(minutes: 1);
    _clockTimer = Timer.periodic(interval, (_) {
      if (!mounted || widget.nowOverride != null) return;
      final nextUtc = DateTime.now().toUtc();
      final nextZone = _resolveUserZone(countryCode);
      final nextBoard = NewYearCountdownBoard.compute(
        nextUtc,
        userZoneSpec: nextZone.spec,
      );
      setState(() {
        _nowUtc = nextUtc;
        final selected = nextBoard.byId(_selectedCityId);
        if (selected == null ||
            selected.hasPassedIntoYear(nextBoard.referenceNewYear)) {
          _selectedCityId = nextBoard.featuredCity.spec.id;
        }
      });
      final nextVisible = nextBoard.userZone?.isCountdownVisible ?? false;
      if (nextVisible != visible) {
        _configureClockTimer();
      }
      _syncFxTicker();
    });
  }

  void _syncFxTicker() {
    final canTick = mounted &&
        _fxActive &&
        !_isFlutterTestBanner &&
        TickerMode.valuesOf(context).enabled;
    if (canTick) {
      _fxTicker ??= _vsync.createTicker(_onFxTick);
      if (!_fxTicker!.isActive) {
        _lastTick = Duration.zero;
        _fxTicker!.start();
      }
    } else {
      _fxTicker?.stop();
    }
  }

  void _onFxTick(Duration elapsed) {
    if (!mounted) return;
    if (_lastTick == Duration.zero) {
      _lastTick = elapsed;
      return;
    }
    final dt = (elapsed - _lastTick).inMicroseconds / 1000000.0;
    _lastTick = elapsed;
    if (dt <= 0 || dt > 0.25) return;
    // Cap ~12 FPS (~83 ms) en Smart TV / TV Box 2 GB para proteger D-Pad.
    if (TvModeService.instance.isTv) {
      _tvFrameAccumulator += dt;
      if (_tvFrameAccumulator < 0.083) return;
      final step = _tvFrameAccumulator;
      _tvFrameAccumulator = 0.0;
      setState(() {
        _elapsedSeconds += step;
      });
      return;
    }
    setState(() {
      _elapsedSeconds += dt;
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _fxTicker?.dispose();
    _vsync.dispose();
    super.dispose();
  }

  void _setFxDesired(bool desired) {
    if (_fxActive == desired) return;
    _fxActive = desired;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncFxTicker();
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        AppSettingsService.instance,
        DeviceTimeZoneResolver.instance,
        AppRemoteConfigService.instance,
      ]),
      builder: (context, _) {
        final remoteSeasonal = AppRemoteConfigService.instance.seasonal;
        if (!remoteSeasonal.enabled) {
          _setFxDesired(false);
          return const SizedBox.shrink();
        }
        final rawMode = AppSettingsService.instance.seasonalEffectMode;
        final effectiveMode = kShowSeasonalQaPreviewStudio
            ? rawMode
            : (rawMode == SeasonalEffectMode.off ||
                    rawMode == SeasonalEffectMode.newYear
                ? rawMode
                : SeasonalEffectMode.auto);
        if (effectiveMode == SeasonalEffectMode.off) {
          _setFxDesired(false);
          return const SizedBox.shrink();
        }

        final countryCode =
            widget.countryCodeOverride ?? detectDeviceCountryCode();
        final localeLang =
            WidgetsBinding.instance.platformDispatcher.locale.languageCode;
        final spanish = widget.spanishOverride ??
            (localeLang.toLowerCase() != 'en');
        final effectiveNowUtc = _effectiveNowUtc;
        final effectiveUserZone = _resolveUserZone(countryCode);

        final effectiveTheme = resolveActiveSeasonalTheme(
          effectiveMode,
          now: widget.nowOverride ?? effectiveNowUtc,
          countryCode: countryCode,
          languageCode: spanish ? 'es' : 'en',
          userZoneSpec: effectiveUserZone.spec,
        );
        if (!_kBannerAllowedSeasonalThemes.contains(effectiveTheme)) {
          _setFxDesired(false);
          return const SizedBox.shrink();
        }

        final board = NewYearCountdownBoard.compute(
          effectiveNowUtc,
          userZoneSpec: effectiveUserZone.spec,
        );
        final userCountdown = board.userZone!;
        if (!userCountdown.isCountdownVisible) {
          _setFxDesired(false);
          return const SizedBox.shrink();
        }

        final userZonePassed =
            userCountdown.hasPassedIntoYear(board.referenceNewYear);
        final userOffsetLabel = formatUtcOffset(
          effectiveUserZone.offsetAt(effectiveNowUtc),
        );
        final userUnder24h = userCountdown.isFireworksActive;
        final userSource = effectiveUserZone.source;
        final isFallbackSource =
            userSource == DeviceTimeZoneSource.countryFallback ||
                userSource == DeviceTimeZoneSource.utcFallback;
        final userSourceLabel = switch (userSource) {
          DeviceTimeZoneSource.device => spanish ? 'Dispositivo' : 'Device',
          DeviceTimeZoneSource.cache => spanish ? 'Caché' : 'Cached',
          DeviceTimeZoneSource.countryFallback =>
            spanish ? 'Zona por país' : 'Country fallback',
          DeviceTimeZoneSource.utcFallback => 'UTC',
        };

        // Showcase city: defaults to remote `defaultShowcaseCity` (CDMX),
        // auto-advancing to `board.featuredCity` once that city crosses midnight.
        final effectiveSelectedCityId =
            (_hasManualSelectionInSession || _hasRestoredSavedCity)
                ? _selectedCityId
                : remoteSeasonal.defaultShowcaseCity;
        NewYearCityCountdown displayed = board.featuredCity;
        final candidate = board.byId(effectiveSelectedCityId);
        if (candidate != null &&
            candidate.spec.id != kUserTimeZoneSpecId &&
            !candidate.hasPassedIntoYear(board.referenceNewYear)) {
          displayed = candidate;
        }

        final showCityFireworks = userCountdown.isFireworksActive ||
            (!userZonePassed && displayed.isFireworksActive);
        _setFxDesired(showCityFireworks);

        final passedCount = board.passedCities.length;
        const accentGold = Color(0xFFFFD166);
        const accentIvory = Color(0xFFFFF4CC);
        const accentViolet = Color(0xFFC4B5FD);

        return Padding(
          key: const ValueKey('home-new-year-countdown-banner'),
          padding: EdgeInsets.fromLTRB(
            widget.horizontalPadding,
            2,
            widget.horizontalPadding,
            14,
          ),
          child: RepaintBoundary(
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: showCityFireworks
                      ? const <Color>[
                          Color(0xFF191326),
                          Color(0xFF10101E),
                          Color(0xFF1B150B),
                        ]
                      : const <Color>[
                          Color(0xFF121420),
                          Color(0xFF0E1019),
                          Color(0xFF161310),
                        ],
                ),
                border: Border.all(
                  color: showCityFireworks
                      ? accentGold.withValues(alpha: 0.48)
                      : Colors.white.withValues(alpha: 0.14),
                  width: showCityFireworks ? 1.15 : 0.9,
                ),
                boxShadow: [
                  BoxShadow(
                    color: showCityFireworks
                        ? accentGold.withValues(alpha: 0.18)
                        : Colors.black.withValues(alpha: 0.35),
                    blurRadius: showCityFireworks ? 28 : 18,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  Positioned(
                    top: -48,
                    right: -28,
                    child: IgnorePointer(
                      child: Container(
                        width: 190,
                        height: 190,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              (showCityFireworks ? accentGold : accentViolet)
                                  .withValues(
                                alpha: showCityFireworks ? 0.24 : 0.12,
                              ),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (showCityFireworks)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: CustomPaint(
                          key: const ValueKey('home-new-year-fireworks-layer'),
                          painter: _BannerNewYearFxPainter(
                            elapsedSeconds: _elapsedSeconds,
                            opacityScale: 0.62,
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                    child: userZonePassed
                        // Jan 1 00:00–12:00 local: ONLY «¡Feliz Año Nuevo!» + fireworks,
                        // zero countdown digits and zero showcase cities.
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: accentGold.withValues(alpha: 0.20),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: accentGold.withValues(alpha: 0.58),
                                    width: 0.8,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.auto_awesome_rounded,
                                      size: 12.5,
                                      color: accentGold,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      spanish
                                          ? '¡AÑO NUEVO ${board.referenceNewYear}!'
                                          : 'NEW YEAR ${board.referenceNewYear}!',
                                      key: const ValueKey(
                                        'home-new-year-status-badge',
                                      ),
                                      style: const TextStyle(
                                        color: accentGold,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.75,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                              Container(
                                key: const ValueKey(
                                  'home-new-year-user-zone-passed',
                                ),
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 14,
                                ),
                                decoration: BoxDecoration(
                                  color: accentGold.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: accentGold.withValues(alpha: 0.45),
                                    width: 0.9,
                                  ),
                                ),
                                child: Text(
                                  spanish
                                      ? '¡Feliz Año Nuevo!'
                                      : 'Happy New Year!',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: accentIvory,
                                    fontSize: 19,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                              ),
                            ],
                          )
                        // Dec 31 12:00–23:59 local: user IANA countdown + showcase cities
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: userUnder24h
                                          ? accentGold.withValues(alpha: 0.20)
                                          : Colors.white
                                              .withValues(alpha: 0.09),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: userUnder24h
                                            ? accentGold.withValues(alpha: 0.58)
                                            : Colors.white
                                                .withValues(alpha: 0.16),
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          userUnder24h
                                              ? Icons.auto_awesome_rounded
                                              : Icons.schedule_rounded,
                                          size: 12.5,
                                          color: userUnder24h
                                              ? accentGold
                                              : accentIvory,
                                        ),
                                        const SizedBox(width: 5),
                                        Text(
                                          userUnder24h
                                              ? (spanish
                                                  ? '¡MENOS DE 24H · ${board.referenceNewYear}!'
                                                  : 'UNDER 24H · ${board.referenceNewYear}!')
                                              : (spanish
                                                  ? 'RUMBO A ${board.referenceNewYear}'
                                                  : 'COUNTDOWN ${board.referenceNewYear}'),
                                          key: const ValueKey(
                                            'home-new-year-status-badge',
                                          ),
                                          style: TextStyle(
                                            color: userUnder24h
                                                ? accentGold
                                                : accentIvory,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 0.75,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 11),
                              Row(
                                children: [
                                  const Icon(
                                    Icons.my_location_rounded,
                                    size: 17.5,
                                    color: accentGold,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      spanish
                                          ? 'Tu zona · ${effectiveUserZone.ianaId}'
                                          : 'Your zone · ${effectiveUserZone.ianaId}',
                                      key: const ValueKey(
                                        'home-new-year-user-zone-label',
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 16.5,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: -0.3,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7.5,
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: showCityFireworks
                                          ? accentGold.withValues(alpha: 0.16)
                                          : Colors.white
                                              .withValues(alpha: 0.11),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: showCityFireworks
                                            ? accentGold.withValues(alpha: 0.44)
                                            : Colors.white
                                                .withValues(alpha: 0.18),
                                        width: 0.75,
                                      ),
                                    ),
                                    child: Text(
                                      userOffsetLabel,
                                      key: const ValueKey(
                                        'home-new-year-user-zone-offset',
                                      ),
                                      style: TextStyle(
                                        color: showCityFireworks
                                            ? accentGold
                                            : accentIvory.withValues(
                                                alpha: 0.94,
                                              ),
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.3,
                                        fontFeatures: const <FontFeature>[
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                  Container(
                                    key: isFallbackSource
                                        ? const ValueKey(
                                            'home-new-year-user-zone-fallback-badge',
                                          )
                                        : const ValueKey(
                                            'home-new-year-user-zone-source-badge',
                                          ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7.5,
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isFallbackSource
                                          ? const Color(0xFFF59E0B)
                                              .withValues(alpha: 0.18)
                                          : userSource ==
                                                  DeviceTimeZoneSource.device
                                              ? const Color(0xFF10B981)
                                                  .withValues(alpha: 0.16)
                                              : Colors.white
                                                  .withValues(alpha: 0.09),
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: isFallbackSource
                                            ? const Color(0xFFF59E0B)
                                                .withValues(alpha: 0.56)
                                            : userSource ==
                                                    DeviceTimeZoneSource.device
                                                ? const Color(0xFF34D399)
                                                    .withValues(alpha: 0.42)
                                                : Colors.white
                                                    .withValues(alpha: 0.16),
                                        width: 0.75,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (isFallbackSource) ...[
                                          Icon(
                                            userSource ==
                                                    DeviceTimeZoneSource
                                                        .utcFallback
                                                ? Icons.warning_amber_rounded
                                                : Icons.info_outline_rounded,
                                            size: 11,
                                            color: const Color(0xFFFCD34D),
                                          ),
                                          const SizedBox(width: 3.5),
                                        ] else ...[
                                          Container(
                                            width: 5.5,
                                            height: 5.5,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: userSource ==
                                                      DeviceTimeZoneSource
                                                          .device
                                                  ? const Color(0xFF34D399)
                                                  : accentIvory.withValues(
                                                      alpha: 0.72,
                                                    ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                        ],
                                        Text(
                                          userSourceLabel,
                                          key: const ValueKey(
                                            'home-new-year-user-zone-source',
                                          ),
                                          style: TextStyle(
                                            color: isFallbackSource
                                                ? const Color(0xFFFDE68A)
                                                : userSource ==
                                                        DeviceTimeZoneSource
                                                            .device
                                                    ? const Color(0xFFA7F3D0)
                                                    : accentIvory.withValues(
                                                        alpha: 0.86,
                                                      ),
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: 0.2,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              KeyedSubtree(
                                key: const ValueKey(
                                  'home-new-year-user-zone-countdown',
                                ),
                                child: _CountdownDigitsRow(
                                  countdown: userCountdown,
                                  spanish: spanish,
                                  celebrate: userCountdown.isFireworksActive,
                                  accentGold: accentGold,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Container(
                                height: 0.75,
                                color: Colors.white.withValues(alpha: 0.10),
                              ),
                              const SizedBox(height: 9),
                              Text(
                                spanish ? 'Ciudad destacada' : 'Showcase city',
                                key: const ValueKey(
                                  'home-new-year-showcase-caption',
                                ),
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.48),
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.3,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Row(
                                children: [
                                  Text(
                                    displayed.spec.flagEmoji,
                                    style: const TextStyle(fontSize: 12.5),
                                  ),
                                  const SizedBox(width: 5),
                                  Expanded(
                                    child: Text(
                                      displayed.spec
                                          .localizedName(spanish: spanish),
                                      key: const ValueKey(
                                        'home-new-year-active-city',
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white
                                            .withValues(alpha: 0.68),
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        letterSpacing: -0.1,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    _formatCompactCountdown(displayed),
                                    key: const ValueKey(
                                      'home-new-year-active-city-countdown',
                                    ),
                                    style: TextStyle(
                                      color:
                                          accentIvory.withValues(alpha: 0.66),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.2,
                                      fontFeatures: const <FontFeature>[
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  if (passedCount > 0) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6.5,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.white
                                            .withValues(alpha: 0.08),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        spanish
                                            ? '$passedCount ya celebran'
                                            : '$passedCount celebrating',
                                        style: TextStyle(
                                          color: accentIvory.withValues(
                                            alpha: 0.72,
                                          ),
                                          fontSize: 9.2,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 28,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: board.orderedSpecs.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(width: 6),
                                  itemBuilder: (context, index) {
                                    final item = board.orderedSpecs[index];
                                    final selected =
                                        item.spec.id == displayed.spec.id;
                                    final passed = item.hasPassedIntoYear(
                                      board.referenceNewYear,
                                    );
                                    final spark = item.isFireworksActive;
                                    return TvFocusable(
                                      key: ValueKey(
                                        'ny-city-chip-${item.spec.id}',
                                      ),
                                      borderRadius: BorderRadius.circular(999),
                                      onTap: passed
                                          ? null
                                          : () {
                                              HapticFeedback.selectionClick();
                                              _hasManualSelectionInSession =
                                                  true;
                                              setState(() {
                                                _selectedCityId = item.spec.id;
                                              });
                                              unawaited(
                                                _persistSelectedCity(
                                                  item.spec.id,
                                                ),
                                              );
                                            },
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 220),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 9,
                                        ),
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          color: selected
                                              ? accentGold.withValues(
                                                  alpha: 0.16,
                                                )
                                              : passed
                                                  ? Colors.white
                                                      .withValues(alpha: 0.04)
                                                  : Colors.white
                                                      .withValues(alpha: 0.06),
                                          border: Border.all(
                                            color: selected
                                                ? accentGold.withValues(
                                                    alpha: 0.55,
                                                  )
                                                : spark
                                                    ? accentGold.withValues(
                                                        alpha: 0.28,
                                                      )
                                                    : Colors.white.withValues(
                                                        alpha: 0.10,
                                                      ),
                                            width: selected ? 0.95 : 0.7,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              item.spec.flagEmoji,
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              item.spec.shortLabel,
                                              style: TextStyle(
                                                color: passed
                                                    ? Colors.white38
                                                    : (selected
                                                        ? accentIvory
                                                            .withValues(
                                                            alpha: 0.90,
                                                          )
                                                        : Colors.white
                                                            .withValues(
                                                            alpha: 0.72,
                                                          )),
                                                fontSize: 10.5,
                                                fontWeight: selected
                                                    ? FontWeight.w700
                                                    : FontWeight.w500,
                                              ),
                                            ),
                                            if (passed) ...[
                                              const SizedBox(width: 4),
                                              const Icon(
                                                Icons.check_rounded,
                                                size: 12,
                                                color: Color(0xFF6EE7B7),
                                              ),
                                            ] else if (spark) ...[
                                              const SizedBox(width: 4),
                                              Container(
                                                width: 5,
                                                height: 5,
                                                decoration: const BoxDecoration(
                                                  color: accentGold,
                                                  shape: BoxShape.circle,
                                                ),
                                              ),
                                            ],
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
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

String _formatCompactCountdown(NewYearCityCountdown countdown) {
  final hh = countdown.hours.toString().padLeft(2, '0');
  final mm = countdown.minutes.toString().padLeft(2, '0');
  final ss = countdown.seconds.toString().padLeft(2, '0');
  if (countdown.days > 0) {
    return '${countdown.days}d $hh:$mm:$ss';
  }
  return '$hh:$mm:$ss';
}

class _CountdownDigitsRow extends StatelessWidget {
  const _CountdownDigitsRow({
    required this.countdown,
    required this.spanish,
    required this.celebrate,
    required this.accentGold,
  });

  final NewYearCityCountdown countdown;
  final bool spanish;
  final bool celebrate;
  final Color accentGold;

  String _two(int v) => v.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final segments = <({String key, String value, String label})>[
      (
        key: 'ny-digits-days',
        value: _two(countdown.days),
        label: spanish ? 'DÍAS' : 'DAYS',
      ),
      (
        key: 'ny-digits-hours',
        value: _two(countdown.hours),
        label: 'HRS',
      ),
      (
        key: 'ny-digits-minutes',
        value: _two(countdown.minutes),
        label: 'MIN',
      ),
      (
        key: 'ny-digits-seconds',
        value: _two(countdown.seconds),
        label: spanish ? 'SEG' : 'SEC',
      ),
    ];

    return Row(
      children: [
        for (var i = 0; i < segments.length; i++) ...[
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: celebrate ? 0.36 : 0.28),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: celebrate
                      ? accentGold.withValues(alpha: i == 3 ? 0.56 : 0.26)
                      : Colors.white.withValues(alpha: 0.11),
                  width: 0.8,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    segments[i].value,
                    key: ValueKey(segments[i].key),
                    style: TextStyle(
                      color: celebrate && (i == 1 || i == 3)
                          ? accentGold
                          : Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.w900,
                      height: 1.0,
                      letterSpacing: -0.5,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    segments[i].label,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.62),
                      fontSize: 9.2,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.9,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (i < segments.length - 1)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                ':',
                style: TextStyle(
                  color: (celebrate ? accentGold : Colors.white).withValues(
                    alpha: 0.55,
                  ),
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _BannerNewYearFxPainter extends CustomPainter {
  const _BannerNewYearFxPainter({
    required this.elapsedSeconds,
    required this.opacityScale,
  });

  final double elapsedSeconds;
  final double opacityScale;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final count = math.max(18, (size.width / 16).round().clamp(18, 28));
    paintSeasonalParticles(
      canvas: canvas,
      size: size,
      theme: ActiveSeasonalTheme.newYear,
      elapsedSeconds: elapsedSeconds,
      particleCount: count,
      opacityScale: opacityScale,
      drawTopFrostRim: true,
      compactStrip: false,
    );
  }

  @override
  bool shouldRepaint(covariant _BannerNewYearFxPainter oldDelegate) =>
      oldDelegate.elapsedSeconds != elapsedSeconds ||
      oldDelegate.opacityScale != opacityScale;
}
