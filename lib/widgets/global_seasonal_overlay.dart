import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_remote_config_service.dart';
import '../services/app_settings_service.dart';
import '../theme/inutix_seasonal_theme.dart';
import '../theme/new_year_countdown.dart';

bool get _isFlutterTestGlobalOverlay {
  try {
    return WidgetsBinding.instance.runtimeType
        .toString()
        .contains('TestWidgetsFlutterBinding');
  } catch (_) {
    return false;
  }
}

/// Returns `true` only when the app-wide ambient overlay is allowed to render:
/// an active seasonal theme, a resolved user timezone, and the user's own zone
/// is inside the exact celebration window (e.g. Christmas Dec 24–25, New Year
/// Jan 1 `00:00`–`11:59` local) for that theme.
@visibleForTesting
bool shouldRenderGlobalSeasonalOverlay({
  required ActiveSeasonalTheme activeTheme,
  required DateTime now,
  required NewYearCitySpec? userZoneSpec,
  String? countryCode,
}) {
  return activeTheme != ActiveSeasonalTheme.none &&
      userZoneSpec != null &&
      isSeasonalCelebrationDay(
        activeTheme,
        now: now,
        userZoneSpec: userZoneSpec,
        countryCode: countryCode,
      );
}

/// Single app-wide seasonal overlay mounted once inside `MaterialApp.builder`.
///
/// Renders full-screen ambient atmospherics **exclusively** during the user's
/// own timezone celebration window for any seasonal theme (e.g. Christmas
/// Dec 24–25, New Year Jan 1 `00:00`–`11:59` local, Día de Reyes Jan 5–6).
/// Pre-season and season-only themes (`christmasLight`, `winter`) are always
/// suppressed full-screen.
class InutixGlobalSeasonalOverlay extends StatefulWidget {
  const InutixGlobalSeasonalOverlay({
    super.key,
    this.nowOverride,
    this.userTimeZoneOverride,
    this.countryCodeOverride,
    this.languageCodeOverride,
  });

  /// Optional fixed timestamp for deterministic widget tests.
  final DateTime? nowOverride;

  /// Optional fixed IANA timezone identifier for deterministic widget tests.
  final String? userTimeZoneOverride;

  /// Optional fixed ISO-3166 country code for deterministic widget tests.
  final String? countryCodeOverride;

  /// Optional fixed language code for deterministic widget tests.
  final String? languageCodeOverride;

  @override
  State<InutixGlobalSeasonalOverlay> createState() =>
      _InutixGlobalSeasonalOverlayState();
}

class _InutixGlobalSeasonalOverlayState
    extends State<InutixGlobalSeasonalOverlay>
    with WidgetsBindingObserver {
  Timer? _clockTimer;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    _now = widget.nowOverride ?? DateTime.now();
    WidgetsBinding.instance.addObserver(this);
    _configureClockTimer();
  }

  @override
  void didUpdateWidget(covariant InutixGlobalSeasonalOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nowOverride != widget.nowOverride) {
      _now = widget.nowOverride ?? DateTime.now();
      _configureClockTimer();
    }
  }

  void _configureClockTimer() {
    _clockTimer?.cancel();
    _clockTimer = null;
    if (widget.nowOverride != null || _isFlutterTestGlobalOverlay) return;
    _clockTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      if (!mounted) return;
      final next = DateTime.now();
      if (next.day != _now.day || next.hour != _now.hour) {
        setState(() => _now = next);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        widget.nowOverride == null) {
      setState(() => _now = DateTime.now());
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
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
        if (!AppRemoteConfigService.instance.seasonal.enabled) {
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
          return const SizedBox.shrink();
        }

        final countryCode =
            widget.countryCodeOverride ?? detectDeviceCountryCode();
        final languageCode = widget.languageCodeOverride ??
            WidgetsBinding.instance.platformDispatcher.locale.languageCode;
        final now = widget.nowOverride ?? _now;
        final userTimeZone = widget.userTimeZoneOverride != null
            ? DeviceTimeZoneResolver.instance.resolveByIanaId(
                widget.userTimeZoneOverride,
                countryCode: countryCode,
              )
            : DeviceTimeZoneResolver.instance.currentOrFallback(
                countryCode: countryCode,
              );

        final activeTheme = resolveActiveSeasonalTheme(
          effectiveMode,
          now: now,
          countryCode: countryCode,
          languageCode: languageCode,
          userZoneSpec: userTimeZone.spec,
        );
        if (!shouldRenderGlobalSeasonalOverlay(
          activeTheme: activeTheme,
          now: now,
          userZoneSpec: userTimeZone.spec,
          countryCode: countryCode,
        )) {
          return const SizedBox.shrink();
        }

        return IgnorePointer(
          child: InutixSeasonalOverlay(
            key: ValueKey('global-seasonal-active-${activeTheme.name}'),
            theme: activeTheme,
            variant: SeasonalSurfaceVariant.globalAmbient,
            countryCode: countryCode,
            userZoneSpec: userTimeZone.spec,
            nowOverride: widget.nowOverride,
          ),
        );
      },
    );
  }
}
