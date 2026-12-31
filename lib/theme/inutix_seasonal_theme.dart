import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../services/app_remote_config_service.dart';
import '../services/tv_mode_service.dart';
import '../widgets/frame_rate_ticker_provider.dart';
import 'new_year_countdown.dart';

bool get _isFlutterTest =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

/// Hard ceiling on rendered seasonal particles per overlay painter to keep
/// GPU/CPU budgets predictable on low-RAM Android TV boxes and mobile devices.
const int kMaxSeasonalParticles = 36;

/// Controls whether Estudio de Apariencia displays the full QA seasonal theme
/// & country preview selector (`true` during validation) or collapses into a
/// single clean on/off toggle (`false` for production so regional holidays
/// trigger automatically and invisibly for each user's country).
const bool kShowSeasonalQaPreviewStudio = false;

/// Supported ISO-3166 country codes available in the QA regional simulator.
const List<({String code, String label})> kSeasonalQaCountries = [
  (code: 'MX', label: 'MX'),
  (code: 'US', label: 'US'),
  (code: 'CO', label: 'CO'),
  (code: 'AR', label: 'AR'),
  (code: 'CL', label: 'CL'),
  (code: 'PE', label: 'PE'),
  (code: 'BR', label: 'BR'),
  (code: 'EC', label: 'EC'),
  (code: 'UY', label: 'UY'),
  (code: 'GT', label: 'GT'),
  (code: 'PA', label: 'PA'),
];

/// User-configurable seasonal atmospheric mode persisted in Settings.
enum SeasonalEffectMode {
  /// Automatically activates matching global & regional holiday atmospherics
  /// by calendar date and device locale country code (zero GPS permissions).
  auto('auto'),

  /// Completely disables seasonal overlays and holiday greetings everywhere.
  off('off'),

  /// Manual preview / always-on Christmas & Winter dendritic snowfall.
  christmas('christmas'),

  /// Manual preview / always-on New Year ballistic fireworks & champagne.
  newYear('new_year'),

  /// Manual preview / always-on Día de Reyes (Star of Bethlehem & wish lanterns).
  threeKings('three_kings'),

  /// Manual preview / always-on LATAM/Brazil Carnival (3D streamers & feathers).
  carnival('carnival'),

  /// Manual preview / always-on Valentine (geometric hearts & rose petals).
  valentine('valentine'),

  /// Manual preview / always-on US St. Patrick's Day (3-leaf shamrocks & gold).
  stPatricks('st_patricks'),

  /// Manual preview / always-on Spring Equinox (dandelion seeds & golden pollen).
  spring('spring'),

  /// Manual preview / always-on Mother's Day (5-petal magnolia/cherry blossoms).
  mothersDay('mothers_day'),

  /// Manual preview / always-on Regional Independence / Fiestas Patrias.
  patriotic('patriotic'),

  /// Manual preview / always-on Día de Muertos (Monarch butterflies, marigold petals & candles).
  halloweenDiaMuertos('halloween_dia_muertos'),

  /// Manual preview / always-on Halloween (flying bats, rolling mist & embers).
  halloween('halloween'),

  /// Manual preview / always-on Autumn / Thanksgiving (5-lobed maple leaves).
  autumn('autumn'),

  /// Manual preview / always-on Colombia Día de las Velitas (paper lanterns & candles).
  velitas('velitas'),

  /// Manual preview / always-on US 4th of July (Statue of Liberty silhouette with live torch flame + red/white/blue fireworks & 5-point stars).
  usIndependence('us_independence'),

  /// Manual preview / always-on US Memorial Day & Veterans Day (remembrance red poppies & silver honor stars).
  usMemorial('us_memorial'),

  /// Manual preview / always-on US Juneteenth (Liberty Nova Star & Pan-African freedom sparks).
  juneteenth('juneteenth'),

  /// Manual preview / always-on Easter (decorated pastel eggs & spring blossoms).
  easter('easter');

  const SeasonalEffectMode(this.code);
  final String code;

  static SeasonalEffectMode fromCode(String? code) => switch (code) {
        'off' => SeasonalEffectMode.off,
        'christmas' => SeasonalEffectMode.christmas,
        'new_year' => SeasonalEffectMode.newYear,
        'three_kings' => SeasonalEffectMode.threeKings,
        'carnival' => SeasonalEffectMode.carnival,
        'valentine' => SeasonalEffectMode.valentine,
        'st_patricks' => SeasonalEffectMode.stPatricks,
        'spring' => SeasonalEffectMode.spring,
        'mothers_day' => SeasonalEffectMode.mothersDay,
        'patriotic' => SeasonalEffectMode.patriotic,
        'halloween_dia_muertos' => SeasonalEffectMode.halloweenDiaMuertos,
        'halloween' => SeasonalEffectMode.halloween,
        'autumn' => SeasonalEffectMode.autumn,
        'velitas' => SeasonalEffectMode.velitas,
        'us_independence' => SeasonalEffectMode.usIndependence,
        'us_memorial' => SeasonalEffectMode.usMemorial,
        'juneteenth' => SeasonalEffectMode.juneteenth,
        'easter' => SeasonalEffectMode.easter,
        _ => SeasonalEffectMode.auto,
      };
}

/// Resolved seasonal event currently active on screen.
enum ActiveSeasonalTheme {
  none,
  christmasLight,
  christmas,
  winter,
  newYear,
  threeKings,
  carnival,
  valentine,
  stPatricks,
  spring,
  mothersDay,
  patriotic,
  halloweenDiaMuertos,
  halloweenMist,
  autumn,
  velitas,
  usIndependence,
  usMemorial,
  juneteenth,
  easter,
}

/// Detects the user's ISO-3166 country code from the OS locale with zero
/// permissions or network calls (e.g. `MX`, `US`, `CO`, `AR`, `CL`, `PE`, `BR`).
String detectDeviceCountryCode({Locale? localeOverride}) {
  try {
    final locale =
        localeOverride ?? WidgetsBinding.instance.platformDispatcher.locale;
    final cc = locale.countryCode?.trim().toUpperCase() ?? '';
    if (cc.length == 2) return cc;
    return locale.languageCode.toLowerCase() == 'en' ? 'US' : 'MX';
  } catch (_) {
    return 'MX';
  }
}

/// Returns a refined, jewel-toned 3-color palette for regional patriotic
/// decorations across Mexico, the United States, and Latin America.
List<Color> regionalPatrioticPalette(String? countryCode) {
  final cc = (countryCode ?? '').trim().toUpperCase();
  return switch (cc) {
    'MX' => const <Color>[
        Color(0xFF10B981), // Emerald green
        Color(0xFFF8FAFC), // Pearl white
        Color(0xFFE11D48), // Jewel crimson
      ],
    'US' => const <Color>[
        Color(0xFF3B82F6), // Sapphire blue
        Color(0xFFF1F5F9), // Silver starlight
        Color(0xFFEF4444), // Ruby red
      ],
    'CO' || 'EC' || 'VE' => const <Color>[
        Color(0xFFFACC15), // Warm gold
        Color(0xFF3B82F6), // Royal blue
        Color(0xFFEF4444), // Crimson
      ],
    'AR' || 'UY' => const <Color>[
        Color(0xFF38BDF8), // Sky celeste
        Color(0xFFF8FAFC), // Pearl white
        Color(0xFFFBBF24), // Sun gold
      ],
    'CL' || 'PR' || 'PA' || 'DO' || 'PY' => const <Color>[
        Color(0xFF3B82F6), // Azure blue
        Color(0xFFF8FAFC), // Pearl white
        Color(0xFFEF4444), // Vivid red
      ],
    'PE' => const <Color>[
        Color(0xFFE11D48), // Deep crimson
        Color(0xFFF8FAFC), // Pearl white
        Color(0xFFFDA4AF), // Soft rose glint
      ],
    'BR' => const <Color>[
        Color(0xFF22C55E), // Emerald green
        Color(0xFFFACC15), // Golden yellow
        Color(0xFF38BDF8), // Celestial blue
      ],
    'BO' => const <Color>[
        Color(0xFFEF4444), // Crimson
        Color(0xFFFACC15), // Gold
        Color(0xFF22C55E), // Emerald
      ],
    'GT' || 'SV' || 'HN' || 'NI' || 'CR' => const <Color>[
        Color(0xFF38BDF8), // Central-American sky blue
        Color(0xFFF8FAFC), // Pearl white
        Color(0xFF60A5FA), // Soft cobalt
      ],
    _ => const <Color>[
        Color(0xFF10B981),
        Color(0xFFF8FAFC),
        Color(0xFFE11D48),
      ],
  };
}

/// Computes the day of the month for the [nth] occurrence (1-based) of
/// [weekday] (`DateTime.monday`..`DateTime.sunday`) in [year]/[month].
int nthWeekdayOfMonth(int year, int month, int weekday, int nth) {
  final first = DateTime(year, month, 1);
  final offset = (weekday - first.weekday + 7) % 7;
  return 1 + offset + (nth - 1) * 7;
}

/// Computes the day of the month for the last occurrence of [weekday] in
/// [year]/[month].
int lastWeekdayOfMonth(int year, int month, int weekday) {
  final last = DateTime(year, month + 1, 0);
  final offset = (last.weekday - weekday + 7) % 7;
  return last.day - offset;
}

/// Computes Gregorian Easter Sunday for any [year] via the anonymous
/// Meeus/Jones/Butcher algorithm (used for movable LATAM Carnival dates).
DateTime easterSunday(int year) {
  final a = year % 19;
  final b = year ~/ 100;
  final c = year % 100;
  final d = b ~/ 4;
  final e = b % 4;
  final f = (b + 8) ~/ 25;
  final g = (b - f + 1) ~/ 3;
  final h = (19 * a + b - d - g + 15) % 30;
  final i = c ~/ 4;
  final k = c % 4;
  final l = (32 + 2 * e + 2 * i - h - k) % 7;
  final m = (a + 11 * h + 22 * l) ~/ 451;
  final month = (h + l - 7 * m + 114) ~/ 31;
  final day = ((h + l - 7 * m + 114) % 31) + 1;
  return DateTime(year, month, day);
}

/// Computes the day of the month for the 4th Thursday of November (US
/// Thanksgiving) for any given [year].
int usThanksgivingDay(int year) =>
    nthWeekdayOfMonth(year, 11, DateTime.thursday, 4);

const Set<String> _hispanicThreeKingsCountries = <String>{
  'MX',
  'CO',
  'AR',
  'PE',
  'CL',
  'EC',
  'VE',
  'UY',
  'PY',
  'BO',
  'DO',
  'PR',
  'GT',
  'SV',
  'HN',
  'NI',
  'CR',
  'PA',
  'ES',
};

const Set<String> _carnivalCountries = <String>{
  'BR',
  'AR',
  'UY',
  'BO',
  'EC',
  'VE',
  'PA',
  'CO',
  'DO',
  'PE',
};

const Set<String> _southernHemisphereLatam = <String>{
  'AR',
  'CL',
  'UY',
  'PY',
  'PE',
  'BO',
  'BR',
};

const Set<String> _northernHemisphereAmericas = <String>{
  'MX',
  'US',
  'GT',
  'SV',
  'HN',
  'NI',
  'CR',
  'PA',
  'DO',
  'PR',
  'CO',
  'VE',
  'EC',
};

bool _isCarnivalWindow(String cc, DateTime date) {
  if (!_carnivalCountries.contains(cc)) return false;
  final easter = easterSunday(date.year);
  final carnivalSat = easter.subtract(const Duration(days: 50));
  final carnivalTue = easter.subtract(const Duration(days: 47));
  final dayOnly = DateTime(date.year, date.month, date.day);
  return !dayOnly.isBefore(carnivalSat) && !dayOnly.isAfter(carnivalTue);
}

bool _isMothersDay(String cc, DateTime date) {
  final y = date.year;
  final m = date.month;
  final d = date.day;
  return switch (cc) {
    'MX' || 'GT' || 'SV' => m == 5 && d == 10,
    'US' ||
    'CO' ||
    'PE' ||
    'CL' ||
    'BR' ||
    'EC' ||
    'VE' ||
    'UY' ||
    'HN' ||
    'PR' =>
      m == 5 && d == nthWeekdayOfMonth(y, 5, DateTime.sunday, 2),
    'PY' => m == 5 && d == 15,
    'BO' => m == 5 && d == 27,
    'DO' || 'NI' => m == 5 && d == lastWeekdayOfMonth(y, 5, DateTime.sunday),
    'CR' => m == 8 && d == 15,
    'AR' => m == 10 && d == nthWeekdayOfMonth(y, 10, DateTime.sunday, 3),
    'PA' => m == 12 && d == 8,
    _ => false,
  };
}

bool _isSpringEquinoxWindow(String cc, int month, int day) {
  if (_northernHemisphereAmericas.contains(cc)) {
    return month == 3 && (day == 20 || day == 21 || day == 22);
  }
  if (_southernHemisphereLatam.contains(cc)) {
    return month == 9 && (day == 21 || day == 22 || day == 23);
  }
  return false;
}

bool _isValentineOrLoveDay(String cc, DateTime date) {
  final y = date.year;
  final m = date.month;
  final d = date.day;
  // Brazil celebrates Dia dos Namorados on June 12 (not Feb 14).
  if (cc == 'BR') {
    return m == 6 && d >= 11 && d <= 13;
  }
  // Colombia also celebrates Amor y Amistad on the 3rd Saturday of September.
  if (cc == 'CO' && m == 9) {
    final amor = nthWeekdayOfMonth(y, 9, DateTime.saturday, 3);
    if (d >= amor - 1 && d <= amor + 1) return true;
  }
  return m == 2 && d >= 12 && d <= 15;
}

bool _isRegionalPatrioticDay(String cc, int month, int day) {
  return switch (cc) {
    'MX' => (month == 2 && day == 24) || // Día de la Bandera
        (month == 5 && day == 5) || // Batalla de Puebla (Cinco de Mayo)
        (month == 9 && (day == 15 || day == 16)) || // Independencia
        (month == 11 && day == 20), // Revolución Mexicana
    'US' => month == 5 && day == 5, // Cinco de Mayo (uses MX tricolor palette)
    'CO' => (month == 7 && day == 20) || // Independencia
        (month == 8 && day == 7), // Batalla de Boyacá
    'AR' => (month == 5 && day == 25) || // Revolución de Mayo
        (month == 6 && day == 20) || // Día de la Bandera
        (month == 7 && day == 9), // Independencia
    'CL' => month == 9 && (day == 18 || day == 19),
    'PE' => month == 7 && (day == 28 || day == 29),
    'BR' => month == 9 && day == 7,
    'EC' => month == 8 && day == 10,
    'VE' => month == 7 && day == 5,
    'UY' => month == 8 && day == 25,
    'PY' => month == 5 && (day == 14 || day == 15),
    'BO' => month == 8 && day == 6,
    'DO' => month == 2 && day == 27,
    'GT' || 'SV' || 'HN' || 'NI' || 'CR' => month == 9 && day == 15,
    'PA' => month == 11 && (day == 3 || day == 28),
    _ => false,
  };
}

/// Returns the effective country palette code for patriotic rendering (e.g.
/// Cinco de Mayo in the US renders Mexico's emerald/white/crimson colors).
String resolvePatrioticPaletteCountryCode({
  required String? countryCode,
  DateTime? now,
}) {
  final cc = (countryCode ?? detectDeviceCountryCode()).toUpperCase();
  final date = now ?? DateTime.now();
  if (cc == 'US' && date.month == 5 && date.day == 5) {
    return 'MX';
  }
  return cc;
}

const Set<String> _englishHalloweenCountries = <String>{
  'US',
  'CA',
  'GB',
  'AU',
  'IE',
  'NZ',
};

/// Returns `true` strictly when [now] (converted to [userZoneSpec]'s DST-aware
/// local calendar date, or device wall-clock when [userZoneSpec] is `null`)
/// falls on the exact celebration date(s) for [theme].
///
/// Pre-season and season-only themes (`christmasLight`, `winter`, `none`)
/// always return `false`.
bool isSeasonalCelebrationDay(
  ActiveSeasonalTheme theme, {
  DateTime? now,
  NewYearCitySpec? userZoneSpec,
  String? countryCode,
  SeasonalRemoteConfig? remoteConfig,
}) {
  final cfg = remoteConfig ?? AppRemoteConfigService.instance.seasonal;
  if (!cfg.enabled ||
      theme == ActiveSeasonalTheme.none ||
      theme == ActiveSeasonalTheme.christmasLight ||
      theme == ActiveSeasonalTheme.winter ||
      cfg.isThemeDisabledName(theme.name)) {
    return false;
  }
  final reference = now ?? DateTime.now();
  final DateTime local;
  if (userZoneSpec == null) {
    local = reference;
  } else {
    final utc = reference.toUtc();
    local = utc.add(userZoneSpec.resolveOffsetUtc(utc));
  }
  final y = local.year;
  final m = local.month;
  final d = local.day;
  final cc = (countryCode?.trim().isNotEmpty == true
          ? countryCode!
          : (userZoneSpec?.countryCode.trim().isNotEmpty == true
              ? userZoneSpec!.countryCode
              : detectDeviceCountryCode()))
      .toUpperCase();

  return switch (theme) {
    ActiveSeasonalTheme.none ||
    ActiveSeasonalTheme.christmasLight ||
    ActiveSeasonalTheme.winter =>
      false,
    ActiveSeasonalTheme.christmas => cfg.christmasRange.contains(local),
    ActiveSeasonalTheme.newYear => m == DateTime.january &&
        d == 1 &&
        local.hour >= cfg.globalAmbientNewYearStartHour &&
        local.hour < cfg.globalAmbientNewYearEndHour,
    ActiveSeasonalTheme.threeKings => m == DateTime.january &&
        (d == 5 || d == 6) &&
        _hispanicThreeKingsCountries.contains(cc),
    ActiveSeasonalTheme.velitas =>
      cc == 'CO' && m == DateTime.december && (d == 7 || d == 8),
    ActiveSeasonalTheme.mothersDay => _isMothersDay(cc, local),
    ActiveSeasonalTheme.carnival => _isCarnivalWindow(cc, local),
    ActiveSeasonalTheme.valentine => switch (cc) {
        'BR' => m == DateTime.june && d == 12,
        'CO' => (m == DateTime.february && d == 14) ||
            (m == DateTime.september &&
                d == nthWeekdayOfMonth(y, 9, DateTime.saturday, 3)),
        _ => m == DateTime.february && d == 14,
      },
    ActiveSeasonalTheme.stPatricks =>
      cc == 'US' && m == DateTime.march && d == 17,
    ActiveSeasonalTheme.easter => () {
        final easter = easterSunday(y);
        return m == easter.month && d == easter.day;
      }(),
    ActiveSeasonalTheme.spring => _isSpringEquinoxWindow(cc, m, d),
    ActiveSeasonalTheme.patriotic => _isRegionalPatrioticDay(cc, m, d),
    ActiveSeasonalTheme.halloweenDiaMuertos =>
      m == DateTime.november && (d == 1 || d == 2),
    ActiveSeasonalTheme.halloweenMist => m == DateTime.october && d == 31,
    ActiveSeasonalTheme.usIndependence =>
      cc == 'US' && m == DateTime.july && d == 4,
    ActiveSeasonalTheme.usMemorial => cc == 'US' &&
        ((m == DateTime.may &&
                d == lastWeekdayOfMonth(y, 5, DateTime.monday)) ||
            (m == DateTime.november && d == 11)),
    ActiveSeasonalTheme.juneteenth =>
      cc == 'US' && m == DateTime.june && d == 19,
    ActiveSeasonalTheme.autumn =>
      cc == 'US' && m == DateTime.november && d == usThanksgivingDay(y),
  };
}

ActiveSeasonalTheme? _parseRemoteSeasonalTheme(String raw) {
  final target = SeasonalRemoteConfig.normalizeThemeKey(raw);
  if (target.isEmpty) return null;
  for (final theme in ActiveSeasonalTheme.values) {
    if (SeasonalRemoteConfig.normalizeThemeKey(theme.name) == target) {
      return theme;
    }
  }
  return switch (target) {
    'halloween' => ActiveSeasonalTheme.halloweenMist,
    'diademuertos' || 'halloweenmuertos' =>
      ActiveSeasonalTheme.halloweenDiaMuertos,
    _ => null,
  };
}

/// Returns `true` when [now] falls inside the user's configured New Year
/// countdown window (default: Dec 31 12:00 → Jan 1 12:00 in [userZoneSpec]).
bool isNewYearWindowForUserZone({
  required DateTime now,
  NewYearCitySpec? userZoneSpec,
  SeasonalRemoteConfig? remoteConfig,
}) {
  final cfg = remoteConfig ?? AppRemoteConfigService.instance.seasonal;
  if (!cfg.enabled) return false;
  if (userZoneSpec == null) {
    final startDec31Hour = (24 - cfg.countdownLeadHours).clamp(0, 24);
    final inLead = cfg.countdownLeadHours > 0 &&
        now.month == DateTime.december &&
        now.day == 31 &&
        now.hour >= startDec31Hour;
    final inTail = cfg.countdownTailHours > 0 &&
        now.month == DateTime.january &&
        now.day == 1 &&
        now.hour < cfg.countdownTailHours;
    return inLead || inTail;
  }
  return resolveCityCountdown(
    spec: userZoneSpec,
    nowUtc: now.toUtc(),
  ).isCountdownVisibleFor(cfg);
}

/// Returns `true` when [now] falls inside the user's configured New Year
/// fireworks window (`fireworksLeadHours` before midnight → `fireworksTailHours`
/// after midnight; default `0h` lead / `12h` tail → Jan 1 00:00–12:00 local).
bool isNewYearFireworksWindowForUserZone({
  required DateTime now,
  NewYearCitySpec? userZoneSpec,
  SeasonalRemoteConfig? remoteConfig,
}) {
  final cfg = remoteConfig ?? AppRemoteConfigService.instance.seasonal;
  if (!cfg.enabled) return false;
  if (userZoneSpec == null) {
    final startDec31Hour = (24 - cfg.fireworksLeadHours).clamp(0, 24);
    final inLead = cfg.fireworksLeadHours > 0 &&
        now.month == DateTime.december &&
        now.day == 31 &&
        now.hour >= startDec31Hour;
    final inTail = cfg.fireworksTailHours > 0 &&
        now.month == DateTime.january &&
        now.day == 1 &&
        now.hour < cfg.fireworksTailHours;
    return inLead || inTail;
  }
  return resolveCityCountdown(
    spec: userZoneSpec,
    nowUtc: now.toUtc(),
  ).isFireworksActiveFor(cfg);
}

/// Returns `true` when local wall-clock time in [userZoneSpec] is between
/// `00:00` (inclusive) and `02:00` (exclusive) on January 1.
bool isNewYearFinaleWindow({
  required DateTime now,
  NewYearCitySpec? userZoneSpec,
}) {
  if (userZoneSpec == null) return false;
  final utc = now.toUtc();
  final local = utc.add(userZoneSpec.resolveOffsetUtc(utc));
  return local.month == DateTime.january &&
      local.day == 1 &&
      local.hour >= 0 &&
      local.hour < 2;
}

/// Resolves which seasonal atmospheric theme should be active for [mode],
/// calendar date [now], and device region [countryCode].
///
/// In [SeasonalEffectMode.auto], every regional holiday fires **strictly**
/// for the country/region where it is celebrated.
ActiveSeasonalTheme resolveActiveSeasonalTheme(
  SeasonalEffectMode mode, {
  DateTime? now,
  String? countryCode,
  String? languageCode,
  String? userTimeZoneId,
  NewYearCitySpec? userZoneSpec,
  SeasonalRemoteConfig? remoteConfig,
}) {
  final cfg = remoteConfig ?? AppRemoteConfigService.instance.seasonal;
  if (!cfg.enabled) return ActiveSeasonalTheme.none;

  ActiveSeasonalTheme allow(ActiveSeasonalTheme theme) {
    if (theme == ActiveSeasonalTheme.none) return ActiveSeasonalTheme.none;
    if (cfg.isThemeDisabledName(theme.name)) return ActiveSeasonalTheme.none;
    return theme;
  }

  switch (mode) {
    case SeasonalEffectMode.off:
      return ActiveSeasonalTheme.none;
    case SeasonalEffectMode.christmas:
      return allow(ActiveSeasonalTheme.christmas);
    case SeasonalEffectMode.newYear:
      return allow(ActiveSeasonalTheme.newYear);
    case SeasonalEffectMode.threeKings:
      return allow(ActiveSeasonalTheme.threeKings);
    case SeasonalEffectMode.carnival:
      return allow(ActiveSeasonalTheme.carnival);
    case SeasonalEffectMode.valentine:
      return allow(ActiveSeasonalTheme.valentine);
    case SeasonalEffectMode.stPatricks:
      return allow(ActiveSeasonalTheme.stPatricks);
    case SeasonalEffectMode.spring:
      return allow(ActiveSeasonalTheme.spring);
    case SeasonalEffectMode.mothersDay:
      return allow(ActiveSeasonalTheme.mothersDay);
    case SeasonalEffectMode.patriotic:
      return allow(ActiveSeasonalTheme.patriotic);
    case SeasonalEffectMode.halloweenDiaMuertos:
      return allow(ActiveSeasonalTheme.halloweenDiaMuertos);
    case SeasonalEffectMode.halloween:
      return allow(ActiveSeasonalTheme.halloweenMist);
    case SeasonalEffectMode.autumn:
      return allow(ActiveSeasonalTheme.autumn);
    case SeasonalEffectMode.velitas:
      return allow(ActiveSeasonalTheme.velitas);
    case SeasonalEffectMode.usIndependence:
      return allow(ActiveSeasonalTheme.usIndependence);
    case SeasonalEffectMode.usMemorial:
      return allow(ActiveSeasonalTheme.usMemorial);
    case SeasonalEffectMode.juneteenth:
      return allow(ActiveSeasonalTheme.juneteenth);
    case SeasonalEffectMode.easter:
      return allow(ActiveSeasonalTheme.easter);
    case SeasonalEffectMode.auto:
      final date = now ?? DateTime.now();
      final cc = (countryCode ?? detectDeviceCountryCode()).toUpperCase();
      final lang = (languageCode ?? '').toLowerCase();
      final effectiveUserZoneSpec = userZoneSpec ??
          (userTimeZoneId != null
              ? DeviceTimeZoneResolver.instance
                  .resolveByIanaId(userTimeZoneId, countryCode: cc)
                  .spec
              : null);
      final DateTime localDate;
      if (effectiveUserZoneSpec == null) {
        localDate = date;
      } else {
        final utc = date.toUtc();
        localDate = utc.add(effectiveUserZoneSpec.resolveOffsetUtc(utc));
      }
      final m = localDate.month;
      final d = localDate.day;

      // 0. Custom events configured remotely via `/v1/app/config`.
      for (final evt in cfg.customEvents) {
        if (!evt.matches(localDate, cc)) continue;
        final mapped = _parseRemoteSeasonalTheme(evt.theme);
        if (mapped != null) {
          final allowed = allow(mapped);
          if (allowed != ActiveSeasonalTheme.none) return allowed;
        }
      }

      // 1. New Year fireworks window: controlled by `fireworksLeadHours` /
      //    `fireworksTailHours` in the user's IANA zone (default: 0h lead,
      //    12h tail -> Jan 1 00:00–12:00 local, so Dec 31 stays calm winter
      //    snow while NewYearCountdownBanner displays the live countdown).
      if (isNewYearFireworksWindowForUserZone(
        now: date,
        userZoneSpec: effectiveUserZoneSpec,
        remoteConfig: cfg,
      )) {
        final ny = allow(ActiveSeasonalTheme.newYear);
        if (ny != ActiveSeasonalTheme.none) return ny;
      }
      // 2. Día de Reyes (Jan 5 – Jan 6) — Mexico & Hispanic LATAM only
      if (m == 1 &&
          (d == 5 || d == 6) &&
          _hispanicThreeKingsCountries.contains(cc)) {
        return allow(ActiveSeasonalTheme.threeKings);
      }
      // 3. Colombia Día de las Velitas (Dec 7 – Dec 8) — CO only
      if (cc == 'CO' && m == 12 && (d == 7 || d == 8)) {
        return allow(ActiveSeasonalTheme.velitas);
      }
      // 4. Mother's Day (exact official date per country — includes PA Dec 8)
      if (_isMothersDay(cc, localDate)) {
        return allow(ActiveSeasonalTheme.mothersDay);
      }
      // 5. Split Christmas & Winter season (global, ranges editable via Remote Config):
      if (cfg.christmasLightRange.contains(localDate)) {
        return allow(ActiveSeasonalTheme.christmasLight);
      }
      if (cfg.christmasRange.contains(localDate)) {
        return allow(ActiveSeasonalTheme.christmas);
      }
      if (cfg.isInWinterRange(localDate)) {
        return allow(ActiveSeasonalTheme.winter);
      }
      // 6. United States bespoke federal & cultural holidays (US only)
      if (cc == 'US') {
        // 4th of July (Jul 3–4): Statue of Liberty + patriotic fireworks
        if (m == 7 && (d == 3 || d == 4)) {
          return allow(ActiveSeasonalTheme.usIndependence);
        }
        // Juneteenth (Jun 19)
        if (m == 6 && d == 19) {
          return allow(ActiveSeasonalTheme.juneteenth);
        }
        // Memorial Day (last Monday of May) & Veterans Day (Nov 11)
        if ((m == 5 &&
                d == lastWeekdayOfMonth(localDate.year, 5, DateTime.monday)) ||
            (m == 11 && d == 11)) {
          return allow(ActiveSeasonalTheme.usMemorial);
        }
      }
      // 7. Easter (Gregorian Easter Sunday in MX/LATAM; Sat–Sun in US)
      final easter = easterSunday(localDate.year);
      final dayOnly = DateTime(localDate.year, m, d);
      if (cc == 'US') {
        if (!dayOnly.isBefore(easter.subtract(const Duration(days: 1))) &&
            !dayOnly.isAfter(easter)) {
          return allow(ActiveSeasonalTheme.easter);
        }
      } else if (dayOnly == easter) {
        return allow(ActiveSeasonalTheme.easter);
      }
      // 8. Regional Independence / Civic Patriotic Dates (MX, LATAM, US Cinco de Mayo)
      if (_isRegionalPatrioticDay(cc, m, d)) {
        return allow(ActiveSeasonalTheme.patriotic);
      }
      // 9. Movable LATAM / Brazil Carnival (Sat–Tue before Ash Wednesday)
      if (_isCarnivalWindow(cc, localDate)) {
        return allow(ActiveSeasonalTheme.carnival);
      }
      // 10. US St. Patrick's Day (Mar 17) — US only
      if (cc == 'US' && m == 3 && d == 17) {
        return allow(ActiveSeasonalTheme.stPatricks);
      }
      // 11. US Thanksgiving window (Wed–Fri around 4th Thursday of Nov) — US only
      if (cc == 'US' && m == 11) {
        final tg = usThanksgivingDay(localDate.year);
        if (d >= tg - 1 && d <= tg + 1) {
          return allow(ActiveSeasonalTheme.autumn);
        }
      }
      // 12. Halloween & Día de Muertos (Oct 24 – Nov 3)
      if (_englishHalloweenCountries.contains(cc) && lang == 'en') {
        if (m == 10 && d >= 24) return allow(ActiveSeasonalTheme.halloweenMist);
      } else if ((m == 10 && d >= 24) || (m == 11 && d <= 3)) {
        return allow(ActiveSeasonalTheme.halloweenDiaMuertos);
      }
      // 13. Valentine's / Dia dos Namorados (BR Jun 12) / Amor y Amistad (CO)
      if (_isValentineOrLoveDay(cc, localDate)) {
        return allow(ActiveSeasonalTheme.valentine);
      }
      // 14. Spring Equinox (Northern Hemisphere Mar 20–22; Southern Sep 21–23)
      if (_isSpringEquinoxWindow(cc, m, d)) {
        return allow(ActiveSeasonalTheme.spring);
      }
      return ActiveSeasonalTheme.none;
  }
}

/// Returns an optional celebratory Home greeting on iconic global & regional
/// holidays; returns `null` on normal days so the standard time-of-day
/// greeting ("Buenos días, nombre") displays cleanly.
String? resolveSeasonalGreeting({
  required DateTime now,
  required String? countryCode,
  required bool spanish,
  String? firstName,
  SeasonalRemoteConfig? remoteConfig,
}) {
  final cfg = remoteConfig ?? AppRemoteConfigService.instance.seasonal;
  if (!cfg.enabled) return null;
  final m = now.month;
  final d = now.day;
  final cc = (countryCode ?? detectDeviceCountryCode()).toUpperCase();
  final name = (firstName ?? '').trim();
  String withName(String baseEs, String baseEn, [String? basePt]) {
    final base = (cc == 'BR' && basePt != null && !spanish)
        ? basePt
        : (spanish ? baseEs : baseEn);
    final hasExclamation = base.startsWith('¡');
    final suffix = hasExclamation ? '!' : '';
    return name.isNotEmpty ? '$base, $name$suffix' : '$base$suffix';
  }

  String neutralWithName(String labelEs, String labelEn) {
    final label = spanish ? labelEs : labelEn;
    return name.isNotEmpty ? '$label · $name' : label;
  }

  for (final evt in cfg.customEvents) {
    if (!evt.matches(now, cc)) continue;
    final rawGreeting = spanish
        ? (evt.greetingEs.isNotEmpty ? evt.greetingEs : evt.greetingEn)
        : (evt.greetingEn.isNotEmpty ? evt.greetingEn : evt.greetingEs);
    if (rawGreeting.isNotEmpty) {
      return name.isNotEmpty ? '$rawGreeting, $name' : rawGreeting;
    }
  }

  // Global peak holiday days (editable via Remote Config)
  if (cfg.christmasRange.contains(now)) {
    return withName('¡Feliz Navidad', 'Merry Christmas', 'Feliz Natal');
  }
  if (cfg.isNewYearGreetingDate(now)) {
    return withName('¡Feliz Año Nuevo', 'Happy New Year', 'Feliz Ano Novo');
  }
  // Día de Reyes (Jan 6) — MX & Hispanic LATAM
  if (m == 1 && d == 6 && _hispanicThreeKingsCountries.contains(cc)) {
    return withName('¡Feliz Día de Reyes', 'Happy Three Kings Day');
  }
  // Colombia Día de las Velitas (Dec 7–8)
  if (cc == 'CO' && m == 12 && (d == 7 || d == 8)) {
    return withName(
        '¡Feliz Día de las Velitas', 'Happy Day of the Little Candles');
  }
  // Mother's Day (neutral format so it works warmly for every user)
  if (_isMothersDay(cc, now)) {
    return neutralWithName(
      cc == 'BR' ? 'Dia das Mães' : 'Día de las Madres',
      "Mother's Day",
    );
  }
  // Carnival peak (Mon–Tue before Ash Wednesday)
  if (_isCarnivalWindow(cc, now)) {
    return withName('¡Feliz Carnaval', 'Happy Carnival', 'Feliz Carnaval');
  }
  // Mexico peak dates
  if (cc == 'MX') {
    if (m == 2 && d == 24) {
      return neutralWithName('Día de la Bandera', 'Flag Day');
    }
    if (m == 5 && d == 5) {
      return withName('¡Feliz 5 de Mayo', 'Happy Cinco de Mayo');
    }
    if (m == 9 && (d == 15 || d == 16)) {
      return withName('¡Viva México', 'Happy Independence Day');
    }
    if (m == 11 && d == 2) {
      return neutralWithName('Día de Muertos', 'Día de Muertos');
    }
    if (m == 11 && d == 20) {
      return neutralWithName('Revolución Mexicana', 'Mexican Revolution');
    }
  }
  // Easter Sunday (shared across US, MX, and LATAM)
  final easter = easterSunday(now.year);
  if (m == easter.month && d == easter.day) {
    return withName('¡Felices Pascuas', 'Happy Easter', 'Feliz Páscoa');
  }
  // United States peak dates
  if (cc == 'US') {
    if (m == 3 && d == 17) {
      return withName('¡Feliz San Patricio', "Happy St. Patrick's Day");
    }
    if (m == 5 && d == 5) {
      return withName('¡Feliz 5 de Mayo', 'Happy Cinco de Mayo');
    }
    if (m == 5 && d == lastWeekdayOfMonth(now.year, 5, DateTime.monday)) {
      return neutralWithName('Memorial Day', 'Memorial Day');
    }
    if (m == 6 && d == 19) {
      return withName('¡Feliz Juneteenth', 'Happy Juneteenth');
    }
    if (m == 7 && d == 4) {
      return withName('¡Feliz 4 de Julio', 'Happy 4th of July');
    }
    if (m == 11 && d == 11) {
      return neutralWithName('Día de los Veteranos', 'Veterans Day');
    }
    if (m == 11 && d == usThanksgivingDay(now.year)) {
      return withName('Feliz Día de Gracias', 'Happy Thanksgiving');
    }
  }
  // LATAM Fiestas Patrias & Civic holidays
  if (_isRegionalPatrioticDay(cc, m, d)) {
    return switch (cc) {
      'CL' ||
      'PE' =>
        withName('¡Felices Fiestas Patrias', 'Happy National Day'),
      'CO' => (m == 8 && d == 7)
          ? neutralWithName('Batalla de Boyacá', 'Battle of Boyacá')
          : withName('¡Feliz 20 de Julio', 'Happy Independence Day'),
      'AR' => (m == 6 && d == 20)
          ? neutralWithName('Día de la Bandera', 'Flag Day')
          : withName('¡Feliz Día de la Patria', 'Happy National Day'),
      'BR' => withName('¡Feliz 7 de Septiembre', 'Happy Independence Day',
          'Feliz 7 de Setembro'),
      _ => withName('¡Feliz Independencia', 'Happy Independence Day'),
    };
  }
  // Valentine / Dia dos Namorados / Amor y Amistad peak day
  if (cc == 'BR' && m == 6 && d == 12) {
    return withName('¡Feliz Día de los Enamorados', 'Happy Valentine’s Day',
        'Feliz Dia dos Namorados');
  }
  if (cc == 'CO' &&
      m == 9 &&
      d == nthWeekdayOfMonth(now.year, 9, DateTime.saturday, 3)) {
    return withName('¡Feliz Amor y Amistad', 'Happy Love & Friendship Day');
  }
  if (cc != 'BR' && m == 2 && d == 14) {
    return withName('¡Feliz San Valentín', "Happy Valentine's Day");
  }
  // Spring Day peak (Mar 21 North / Sep 21 South)
  if (_northernHemisphereAmericas.contains(cc) && m == 3 && d == 21) {
    return withName('¡Feliz Primavera', 'Happy First Day of Spring');
  }
  if (_southernHemisphereLatam.contains(cc) && m == 9 && d == 21) {
    return withName(
        '¡Feliz Primavera', 'Happy First Day of Spring', 'Feliz Primavera');
  }
  return null;
}

/// Surface placement preset governing particle density, scale, and fade zones.
enum SeasonalSurfaceVariant {
  /// Top ~175px ambient glow strip behind Home header & greeting.
  homeHeader,

  /// Full-screen serene background behind Login / Register card.
  authScreen,

  /// Ultra-subtle top-third atmosphere on Fullscreen Player.
  playerTop,

  /// Single app-wide non-interactive overlay mounted from `MaterialApp.builder`
  /// exclusively on the exact celebration day in the user's timezone.
  globalAmbient,
}

/// Returns the capped particle budget for [variant], matching Inutix Music's
/// calibrated budgets (`homeHeader` 14, `authScreen` 22, `playerTop` 18 in
/// `newYear` / 8 otherwise, `globalAmbient` 18) and halving density under OS
/// reduced motion while keeping seasonal visuals rendered.
@visibleForTesting
int effectiveSeasonalParticleCount(
  SeasonalSurfaceVariant variant, {
  required bool reducedMotion,
  ActiveSeasonalTheme? theme,
}) {
  final base = switch (variant) {
    SeasonalSurfaceVariant.homeHeader => 14,
    SeasonalSurfaceVariant.authScreen => 22,
    SeasonalSurfaceVariant.playerTop =>
      theme == ActiveSeasonalTheme.newYear ? 18 : 8,
    SeasonalSurfaceVariant.globalAmbient => 18,
  };
  if (!reducedMotion) return base.clamp(0, kMaxSeasonalParticles);
  return math.max(4, (base / 2).round()).clamp(0, 10);
}

/// Returns the calibrated opacity scale for [variant] (matching Music):
/// `homeHeader` 0.42, `authScreen` 0.62, `playerTop` 0.55 (`newYear`) / 0.28,
/// `globalAmbient` 0.36 (0.24 under `reducedMotion`).
@visibleForTesting
double effectiveSeasonalOpacityScale(
  SeasonalSurfaceVariant variant, {
  required bool reducedMotion,
  ActiveSeasonalTheme? theme,
}) {
  return switch (variant) {
    SeasonalSurfaceVariant.homeHeader => 0.42,
    SeasonalSurfaceVariant.authScreen => 0.62,
    SeasonalSurfaceVariant.playerTop =>
      theme == ActiveSeasonalTheme.newYear ? 0.55 : 0.28,
    SeasonalSurfaceVariant.globalAmbient => reducedMotion ? 0.24 : 0.36,
  };
}

/// Lightweight, continuous-phase vector seasonal overlay.
///
/// Uses an unbounded [Ticker] phase clock (zero loop reset seams), zero
/// `saveLayer` / `ShaderMask` FBO allocations, caps Smart TV rendering to
/// ~12 FPS (`_tvFrameAccumulator < 0.083`), and automatically pauses when
/// offscreen or in Flutter widget tests.
class InutixSeasonalOverlay extends StatefulWidget {
  const InutixSeasonalOverlay({
    super.key,
    required this.theme,
    required this.variant,
    this.countryCode,
    this.enabled = true,
    this.userZoneSpec,
    this.nowOverride,
  });

  final ActiveSeasonalTheme theme;
  final SeasonalSurfaceVariant variant;
  final String? countryCode;
  final bool enabled;
  final NewYearCitySpec? userZoneSpec;
  final DateTime? nowOverride;

  @override
  State<InutixSeasonalOverlay> createState() => _InutixSeasonalOverlayState();
}

class _InutixSeasonalOverlayState extends State<InutixSeasonalOverlay> {
  final _vsync = FrameRateTickerProvider();
  Ticker? _ticker;
  Duration _lastTick = Duration.zero;
  double _elapsedSeconds = 2.4;
  double _tvFrameAccumulator = 0.0;

  bool get _shouldAnimate =>
      widget.enabled &&
      widget.theme != ActiveSeasonalTheme.none &&
      !_isFlutterTest;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_isFlutterTest) {
      _vsync.setDisplayRefreshRate(View.of(context).display.refreshRate);
    }
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant InutixSeasonalOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled ||
        oldWidget.theme != widget.theme) {
      _syncTicker();
    }
  }

  void _syncTicker() {
    // Respect TickerMode (pauses automatically when offscreen) and Flutter test
    // mode, but do not hide/freeze seasonal particles when Android OEMs
    // (MIUI/HyperOS, etc.) report `animator_duration_scale = 0` — users
    // already have a dedicated Seasonal Effects toggle in Settings.
    final tickerEnabled = mounted && TickerMode.valuesOf(context).enabled;
    final run = _shouldAnimate && tickerEnabled;
    if (run) {
      _ticker ??= _vsync.createTicker(_onTick);
      if (!_ticker!.isActive) {
        _lastTick = Duration.zero;
        _ticker!.start();
      }
    } else {
      _ticker?.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) return;
    if (_lastTick == Duration.zero) {
      _lastTick = elapsed;
      return;
    }
    final dt = (elapsed - _lastTick).inMicroseconds / 1000000.0;
    _lastTick = elapsed;
    if (dt <= 0 || dt > 0.25) return;
    // En Smart TV / TV Box 2 GB (Mali-G31), limitar la animación estacional a
    // ~12 FPS (~83 ms) evita robar presupuesto de GPU/CPU a la navegación D-pad
    // manteniendo el ambiente festivo visible.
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
    _ticker?.dispose();
    _vsync.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || widget.theme == ActiveSeasonalTheme.none) {
      return const SizedBox.shrink();
    }

    final reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _SeasonalOverlayPainter(
            theme: widget.theme,
            variant: widget.variant,
            countryCode: widget.countryCode ?? detectDeviceCountryCode(),
            elapsedSeconds: _elapsedSeconds,
            reducedMotion: reducedMotion,
            userZoneSpec: widget.userZoneSpec,
            now: widget.nowOverride ?? DateTime.now(),
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _SeasonalOverlayPainter extends CustomPainter {
  const _SeasonalOverlayPainter({
    required this.theme,
    required this.variant,
    required this.countryCode,
    required this.elapsedSeconds,
    this.reducedMotion = false,
    this.userZoneSpec,
    this.now,
  });

  final ActiveSeasonalTheme theme;
  final SeasonalSurfaceVariant variant;
  final String countryCode;
  final double elapsedSeconds;
  final bool reducedMotion;
  final NewYearCitySpec? userZoneSpec;
  final DateTime? now;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final count = effectiveSeasonalParticleCount(
      variant,
      reducedMotion: reducedMotion,
      theme: theme,
    );
    final opacityScale = effectiveSeasonalOpacityScale(
      variant,
      reducedMotion: reducedMotion,
      theme: theme,
    );
    final topFrostRim = switch (variant) {
      SeasonalSurfaceVariant.homeHeader => true,
      SeasonalSurfaceVariant.authScreen => true,
      SeasonalSurfaceVariant.playerTop => false,
      SeasonalSurfaceVariant.globalAmbient => true,
    };
    final finaleBoost = theme == ActiveSeasonalTheme.newYear &&
        isNewYearFinaleWindow(
          now: now ?? DateTime.now(),
          userZoneSpec: userZoneSpec,
        );
    paintSeasonalParticles(
      canvas: canvas,
      size: size,
      theme: theme,
      elapsedSeconds: elapsedSeconds,
      particleCount: count,
      countryCode: countryCode,
      opacityScale: opacityScale,
      drawTopFrostRim: topFrostRim && !reducedMotion,
      compactStrip: false,
      reducedMotion: reducedMotion,
      finaleBoost: finaleBoost,
    );
  }

  @override
  bool shouldRepaint(covariant _SeasonalOverlayPainter oldDelegate) =>
      oldDelegate.elapsedSeconds != elapsedSeconds ||
      oldDelegate.theme != theme ||
      oldDelegate.variant != variant ||
      oldDelegate.countryCode != countryCode ||
      oldDelegate.reducedMotion != reducedMotion ||
      oldDelegate.userZoneSpec?.id != userZoneSpec?.id ||
      oldDelegate.now != now;
}

/// Distinguishable rendering parameters for full Christmas, light pre-season
/// Christmas, and calm post-holiday winter snowfall.
@visibleForTesting
({
  int particleCount,
  double opacityFactor,
  bool festiveGlow,
  bool winterPalette,
  bool drawTopFrostRim,
}) snowRenderProfileForTheme(
  ActiveSeasonalTheme theme, {
  required int requestedCount,
  required bool drawTopFrostRim,
}) {
  final capped = requestedCount.clamp(0, kMaxSeasonalParticles);
  final half = capped == 0 ? 0 : math.max(2, (capped / 2).round());
  return switch (theme) {
    ActiveSeasonalTheme.christmasLight => (
        particleCount: half,
        opacityFactor: 0.58,
        festiveGlow: false,
        winterPalette: false,
        drawTopFrostRim: false,
      ),
    ActiveSeasonalTheme.winter => (
        particleCount: half,
        opacityFactor: 0.50,
        festiveGlow: false,
        winterPalette: true,
        drawTopFrostRim: false,
      ),
    _ => (
        particleCount: capped,
        opacityFactor: 1.0,
        festiveGlow: true,
        winterPalette: false,
        drawTopFrostRim: drawTopFrostRim,
      ),
  };
}

/// Shared, zero-allocation-friendly continuous seasonal vector renderer used by
/// [InutixSeasonalOverlay] (`homeHeader`, `authScreen`, `playerTop`, and
/// celebration-day `globalAmbient`) and [NewYearCountdownBanner].
void paintSeasonalParticles({
  required Canvas canvas,
  required Size size,
  required ActiveSeasonalTheme theme,
  required double elapsedSeconds,
  required int particleCount,
  String? countryCode,
  double opacityScale = 1.0,
  bool drawTopFrostRim = true,
  bool compactStrip = false,
  bool reducedMotion = false,
  bool finaleBoost = false,
}) {
  if (theme == ActiveSeasonalTheme.none || size.isEmpty) return;
  final cappedCount = particleCount.clamp(0, kMaxSeasonalParticles);

  switch (theme) {
    case ActiveSeasonalTheme.christmas:
    case ActiveSeasonalTheme.christmasLight:
    case ActiveSeasonalTheme.winter:
      final profile = snowRenderProfileForTheme(
        theme,
        requestedCount: cappedCount,
        drawTopFrostRim: drawTopFrostRim,
      );
      _paintChristmasSnow(
        canvas,
        size,
        elapsedSeconds,
        profile.particleCount,
        opacityScale * profile.opacityFactor,
        drawTopFrostRim: profile.drawTopFrostRim,
        compactStrip: compactStrip,
        festiveGlow: profile.festiveGlow,
        winterPalette: profile.winterPalette,
      );
    case ActiveSeasonalTheme.newYear:
      _paintNewYearFireworks(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        drawTopFrostRim: drawTopFrostRim,
        compactStrip: compactStrip,
        reducedMotion: reducedMotion,
        finaleBoost: finaleBoost,
      );
    case ActiveSeasonalTheme.threeKings:
      _paintThreeKingsScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.carnival:
      _paintCarnivalScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.stPatricks:
      _paintStPatricksScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.spring:
      _paintSpringScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.mothersDay:
      _paintMothersDayScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.velitas:
      _paintVelitasScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.usIndependence:
      _paintUsIndependenceScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.usMemorial:
      _paintUsMemorialScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.juneteenth:
      _paintJuneteenthScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.easter:
      _paintEasterScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.halloweenDiaMuertos:
      _paintDiaMuertosScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.halloweenMist:
      _paintHalloweenScene(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.valentine:
      _paintValentineRomance(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.patriotic:
      final effectivePatrioticCc = resolvePatrioticPaletteCountryCode(
        countryCode: countryCode,
      );
      _paintPatrioticCelebration(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        regionalPatrioticPalette(effectivePatrioticCc),
        countryCode: effectivePatrioticCc,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.autumn:
      _paintAutumnLeaves(
        canvas,
        size,
        elapsedSeconds,
        cappedCount,
        opacityScale,
        compactStrip: compactStrip,
      );
    case ActiveSeasonalTheme.none:
      break;
  }
}

// ============================================================================
// 1. CHRISTMAS & WINTER — Coherent wind gusts + 6-branch dendritic ice crystals
// ============================================================================
void _paintChristmasSnow(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool drawTopFrostRim,
  required bool compactStrip,
  bool festiveGlow = true,
  bool winterPalette = false,
}) {
  if (drawTopFrostRim) {
    final rimHeight = compactStrip ? size.height * 0.34 : 44.0;
    final rimRect = Rect.fromLTWH(0, 0, size.width, rimHeight);
    final rimPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          const Color(0xFFDDF4FF).withValues(alpha: 0.16 * opacityScale),
          const Color(0xFFAAD8FF).withValues(alpha: 0.05 * opacityScale),
          Colors.transparent,
        ],
      ).createShader(rimRect);
    canvas.drawRect(rimRect, rimPaint);
  }

  final fillPaint = Paint()..style = PaintingStyle.fill;
  final crystalPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  final coreColor = winterPalette ? const Color(0xFFCFE2F5) : Colors.white;
  final haloColor =
      winterPalette ? const Color(0xFF9FBDD8) : const Color(0xFFE6F6FF);

  // Coherent winter wind gust that bends lighter flakes more than heavy crystals.
  final windScale = festiveGlow ? 1.0 : 0.72;
  final globalWindOffset = (math.sin(t * 0.23) * (compactStrip ? 14.0 : 28.0) +
          math.sin(t * 0.61) * (compactStrip ? 5.0 : 10.0) +
          t * (compactStrip ? 4.5 : 8.5)) *
      windScale;

  for (var i = 0; i < count; i++) {
    final depth =
        (i % 3) / 2.0; // 0.0 far dust, 0.5 mid flake, 1.0 near crystal
    final seedX = _hash(i * 37 + 11);
    final seedY = _hash(i * 53 + 29);
    final seedPhase = _hash(i * 71 + 7) * math.pi * 2.0;

    // Heavier foreground crystals fall faster; light dust drifts further in wind.
    final speedBase = festiveGlow
        ? (compactStrip ? 0.145 : 0.058)
        : (compactStrip ? 0.115 : 0.046);
    final speed = speedBase * (0.48 + depth * 0.92);
    final yNorm = (seedY + t * speed) % 1.0;
    final windFactor = 1.25 - depth * 0.45;
    final turbulence = math.sin(t * (0.55 + depth * 0.35) + seedPhase) *
        (compactStrip ? 7.0 : 13.0) *
        windScale;
    final x = ((seedX * size.width) +
            globalWindOffset * windFactor +
            turbulence +
            size.width * 4) %
        size.width;
    final y = yNorm * size.height;

    final topFade = (yNorm / 0.12).clamp(0.0, 1.0);
    final bottomFade = ((1.0 - yNorm) / (compactStrip ? 0.22 : 0.30)).clamp(
      0.0,
      1.0,
    );
    final edgeFade = topFade * bottomFade;
    if (edgeFade <= 0.01) continue;

    final sparkle = festiveGlow
        ? (0.78 + 0.22 * math.sin(t * 1.6 + seedPhase * 1.7))
        : (0.90 + 0.10 * math.sin(t * 1.1 + seedPhase * 1.3));
    final baseAlpha = (0.24 + depth * 0.50) * edgeFade * sparkle * opacityScale;

    final drawCrystal =
        festiveGlow ? (depth >= 0.9 && i % 2 == 0) : (depth >= 0.9 && i % 4 == 0);

    if (drawCrystal) {
      // Genuine 6-armed dendritic snowflake with angled V-branches.
      final armBase = festiveGlow
          ? ((compactStrip ? 4.4 : 6.6) + _hash(i * 19 + 3) * 2.6)
          : ((compactStrip ? 3.8 : 5.4) + _hash(i * 19 + 3) * 1.8);
      final rot = t * (0.28 + _hash(i * 13 + 5) * 0.22) + seedPhase;
      if (festiveGlow) {
        fillPaint.color = haloColor.withValues(
          alpha: (baseAlpha * 0.22).clamp(0.0, 1.0),
        );
        canvas.drawCircle(Offset(x, y), armBase * 1.35, fillPaint);
      }

      crystalPaint
        ..color = coreColor.withValues(
          alpha: (baseAlpha * (festiveGlow ? 0.94 : 0.80)).clamp(0.0, 1.0),
        )
        ..strokeWidth = festiveGlow
            ? (compactStrip ? 0.72 : 0.92)
            : (compactStrip ? 0.60 : 0.75);

      for (var k = 0; k < 6; k++) {
        final angle = rot + k * (math.pi / 3.0);
        final ca = math.cos(angle);
        final sa = math.sin(angle);
        final tipX = x + ca * armBase;
        final tipY = y + sa * armBase;
        canvas.drawLine(Offset(x, y), Offset(tipX, tipY), crystalPaint);

        // Dendritic V-branch at 58% along each arm (±55°)
        final bx = x + ca * (armBase * 0.56);
        final by = y + sa * (armBase * 0.56);
        final subLen = armBase * 0.36;
        final a1 = angle + 0.96;
        final a2 = angle - 0.96;
        canvas.drawLine(
          Offset(bx, by),
          Offset(bx + math.cos(a1) * subLen, by + math.sin(a1) * subLen),
          crystalPaint,
        );
        canvas.drawLine(
          Offset(bx, by),
          Offset(bx + math.cos(a2) * subLen, by + math.sin(a2) * subLen),
          crystalPaint,
        );
      }
      // Crisp icy core
      fillPaint.color = coreColor.withValues(
        alpha: (baseAlpha * (festiveGlow ? 0.95 : 0.78)).clamp(0.0, 1.0),
      );
      canvas.drawCircle(Offset(x, y), compactStrip ? 0.9 : 1.15, fillPaint);
    } else {
      final radiusScale = festiveGlow ? 1.0 : 0.86;
      final radius =
          ((compactStrip ? 1.1 : 1.35) + depth * (compactStrip ? 1.55 : 2.2)) *
              radiusScale;
      if (festiveGlow) {
        fillPaint.color = haloColor.withValues(
          alpha: (baseAlpha * 0.28).clamp(0.0, 1.0),
        );
        canvas.drawCircle(Offset(x, y), radius * 2.0, fillPaint);
      }
      fillPaint.color = coreColor.withValues(alpha: baseAlpha.clamp(0.0, 1.0));
      canvas.drawCircle(Offset(x, y), radius, fillPaint);
    }
  }
}

// ============================================================================
// 2. NEW YEAR — Grand Finale: ambient champagne glow + twinkling 4-point star
//    glints + 3D tumbling metallic confetti ribbons + multi-layer ballistic
//    fireworks (ascent → flash halo → double-ring chrysanthemum / willow +
//    secondary crackle sparks) + rising champagne effervescence bubbles.
// ============================================================================
void _paintNewYearFireworks(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double rawOpacityScale, {
  required bool drawTopFrostRim,
  required bool compactStrip,
  required bool reducedMotion,
  bool finaleBoost = false,
}) {
  final opacityScale = finaleBoost
      ? (rawOpacityScale * 1.15).clamp(0.0, 1.0)
      : rawOpacityScale;
  const burstPalettes = <List<Color>>[
    [Color(0xFFFFFBEA), Color(0xFFFFD166), Color(0xFFFF9F1C)], // Champagne gold
    [Color(0xFFFFFFFF), Color(0xFFE0C3FC), Color(0xFFA78BFA)], // Silver amethyst
    [Color(0xFFFFF1F2), Color(0xFFFDA4AF), Color(0xFFF43F5E)], // Rose champagne
    [Color(0xFFE0FBFC), Color(0xFF7DD3FC), Color(0xFF38BDF8)], // Electric starlight
    [Color(0xFFECFDF5), Color(0xFF6EE7B7), Color(0xFFFACC15)], // Emerald gold
  ];
  const confettiPalette = <Color>[
    Color(0xFFFFD166), // Gold foil
    Color(0xFFFFF3C4), // Champagne ivory
    Color(0xFFFDA4AF), // Rose gold
    Color(0xFFE2E8F0), // Platinum silver
    Color(0xFFC4B5FD), // Soft amethyst
    Color(0xFF7DD3FC), // Ice prism
  ];

  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final starPath = Path();

  // 0) Soft luminous champagne twilight wash at top edge (zero FBO/blur cost)
  if (!compactStrip && drawTopFrostRim) {
    final rimHeight = math.min(96.0, size.height * 0.42);
    final rimRect = Rect.fromLTWH(0, 0, size.width, rimHeight);
    final rimPulse = 0.85 + 0.15 * math.sin(t * 1.15);
    fillPaint.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        const Color(0xFFFFD166).withValues(
          alpha: (0.18 * rimPulse * opacityScale).clamp(0.0, 1.0),
        ),
        const Color(0xFFC4B5FD).withValues(
          alpha: (0.07 * opacityScale).clamp(0.0, 1.0),
        ),
        Colors.transparent,
      ],
    ).createShader(rimRect);
    canvas.drawRect(rimRect, fillPaint);
    fillPaint.shader = null;
  }

  // 1) Twinkling 4-point diamond starlight glints
  final starCount = reducedMotion
      ? math.min(5, math.max(3, count ~/ 2))
      : (compactStrip ? 6 : math.max(10, count ~/ 2));
  for (var i = 0; i < starCount; i++) {
    final sx = _hash(i * 47 + 19) * size.width;
    final sy = _hash(i * 61 + 23) * size.height * (compactStrip ? 0.88 : 0.78);
    final freq = 1.4 + _hash(i * 23 + 5) * 2.1;
    final phase = _hash(i * 83 + 11) * math.pi * 2.0;
    final twinkle = math
        .pow((0.5 + 0.5 * math.sin(t * freq + phase)).clamp(0.0, 1.0), 2.6)
        .toDouble();
    if (twinkle <= 0.08) continue;

    final arm = (compactStrip ? 3.2 : 5.4) * (0.55 + twinkle * 0.75);
    final inner = arm * 0.24;
    final starColor = i % 3 == 0
        ? const Color(0xFFFFE596)
        : (i % 3 == 1 ? const Color(0xFFFFFFFF) : const Color(0xFFE0C3FC));
    final alpha = (0.78 * twinkle * opacityScale).clamp(0.0, 1.0);

    fillPaint.color =
        starColor.withValues(alpha: (alpha * 0.24).clamp(0.0, 1.0));
    canvas.drawCircle(Offset(sx, sy), arm * 1.15, fillPaint);

    starPath
      ..reset()
      ..moveTo(sx, sy - arm)
      ..lineTo(sx + inner, sy - inner)
      ..lineTo(sx + arm, sy)
      ..lineTo(sx + inner, sy + inner)
      ..lineTo(sx, sy + arm)
      ..lineTo(sx - inner, sy + inner)
      ..lineTo(sx - arm, sy)
      ..lineTo(sx - inner, sy - inner)
      ..close();
    fillPaint.color = starColor.withValues(alpha: alpha);
    canvas.drawPath(starPath, fillPaint);
  }

  // 2) Fine champagne effervescence bubbles rising smoothly
  final bubbleCount = reducedMotion
      ? math.min(6, math.max(3, count ~/ 2))
      : (compactStrip ? 8 : math.max(12, count ~/ 2));
  for (var b = 0; b < bubbleCount; b++) {
    final streamX = _hash(b * 31 + 7);
    final speed =
        (compactStrip ? 0.30 : 0.13) * (0.7 + _hash(b * 17 + 3) * 0.7);
    final yNorm = 1.0 - ((_hash(b * 43 + 11) + t * speed) % 1.0);
    final wobble = math.sin(t * 2.6 + b * 1.9) * 3.2;
    final x = ((streamX * size.width) + wobble + size.width) % size.width;
    final y = yNorm * size.height;
    final fade =
        (yNorm / 0.18).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.16).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;
    final r = (compactStrip ? 0.9 : 1.2) + (1.0 - yNorm) * 1.2;
    final alpha = (0.38 * fade * opacityScale).clamp(0.0, 1.0);
    strokePaint
      ..color = const Color(0xFFFFE8A3).withValues(alpha: alpha)
      ..strokeWidth = 0.75;
    canvas.drawCircle(Offset(x, y), r, strokePaint);
    fillPaint.color =
        Colors.white.withValues(alpha: (alpha * 0.9).clamp(0.0, 1.0));
    canvas.drawCircle(Offset(x - r * 0.3, y - r * 0.3), r * 0.28, fillPaint);
  }

  // 3) 3D tumbling metallic confetti ribbons
  final confettiCount = reducedMotion
      ? math.min(8, math.max(4, count))
      : (compactStrip ? 10 : math.max(16, count));
  for (var i = 0; i < confettiCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 41 + 13);
    final seedY = _hash(i * 67 + 29);
    final seedPhase = _hash(i * 89 + 7) * math.pi * 2.0;

    final fallSpeed = (compactStrip ? 0.16 : 0.068) * (0.62 + depth * 0.68);
    final yNorm = (seedY + t * fallSpeed) % 1.0;
    final swingFreq = 1.2 + depth * 0.65;
    final sway =
        math.sin(t * swingFreq + seedPhase) * (compactStrip ? 9.0 : 18.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final topFade = (yNorm / 0.12).clamp(0.0, 1.0);
    final bottomFade = ((1.0 - yNorm) / (compactStrip ? 0.20 : 0.24)).clamp(
      0.0,
      1.0,
    );
    final edgeFade = topFade * bottomFade;
    if (edgeFade <= 0.01) continue;

    final pitch = math.cos(t * (2.9 + depth * 1.6) + seedPhase);
    final tilt = math.sin(t * swingFreq + seedPhase) * 0.65 + seedPhase * 0.2;
    final specular = math.pow(pitch.abs(), 3.2).toDouble();
    final baseColor = confettiPalette[i % confettiPalette.length];
    final ribbonColor = Color.lerp(baseColor, Colors.white, specular * 0.58)!;
    final alpha = ((0.38 + depth * 0.46) * edgeFade * opacityScale).clamp(
      0.0,
      1.0,
    );

    final w = (compactStrip ? 4.0 : 5.8) + depth * 3.0;
    final h = ((compactStrip ? 1.9 : 2.8) + depth * 1.4) *
        (0.16 + 0.84 * pitch.abs());

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(tilt);
    fillPaint.color = ribbonColor.withValues(alpha: alpha);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: w, height: h),
        const Radius.circular(1.0),
      ),
      fillPaint,
    );
    canvas.restore();
  }

  // 4) Multi-layer ballistic fireworks shells (chrysanthemum + golden willow)
  final maxShells = finaleBoost ? 24 : 12;
  final shellCount = reducedMotion
      ? math.min(maxShells, finaleBoost ? 4 : 2)
      : (compactStrip
          ? math.min(maxShells, finaleBoost ? 6 : 5)
          : (finaleBoost ? 24 : math.min(maxShells, count >= 24 ? 6 : 5)));
  for (var s = 0; s < shellCount; s++) {
    final cycleDur = 2.8 + _hash(s * 29 + 5) * 1.3;
    final shifted = t + _hash(s * 53 + 13) * cycleDur;
    final cycleIndex = (shifted / cycleDur).floor();
    final u = (shifted % cycleDur) / cycleDur;

    final hSeed = s * 97 + cycleIndex * 31;
    final targetX = (0.10 + _hash(hSeed + 1) * 0.80) * size.width;
    final targetY = (compactStrip
            ? (0.22 + _hash(hSeed + 2) * 0.36)
            : (0.14 + _hash(hSeed + 2) * 0.38)) *
        size.height;
    final launchX =
        targetX + (_hash(hSeed + 3) - 0.5) * (compactStrip ? 16.0 : 38.0);
    final colors = burstPalettes[(s + cycleIndex) % burstPalettes.length];
    final isWillow = (s + cycleIndex) % 3 == 0;

    if (u < 0.20) {
      final p = u / 0.20;
      final eased = 1.0 - math.pow(1.0 - p, 2.2).toDouble();
      final prevP = (p - 0.16).clamp(0.0, 1.0);
      final prevEased = 1.0 - math.pow(1.0 - prevP, 2.2).toDouble();

      final curX = launchX + (targetX - launchX) * eased;
      final curY = size.height + (targetY - size.height) * eased;
      final tailX = launchX + (targetX - launchX) * prevEased;
      final tailY = size.height + (targetY - size.height) * prevEased;

      strokePaint
        ..color = colors[1].withValues(
          alpha: (0.76 * (1.0 - p * 0.2) * opacityScale).clamp(0.0, 1.0),
        )
        ..strokeWidth = compactStrip ? 1.4 : 1.75;
      canvas.drawLine(Offset(tailX, tailY), Offset(curX, curY), strokePaint);

      fillPaint.color = colors[0].withValues(
        alpha: (0.96 * opacityScale).clamp(0.0, 1.0),
      );
      canvas.drawCircle(
          Offset(curX, curY), compactStrip ? 1.7 : 2.1, fillPaint);
    } else {
      final dt = (u - 0.20) / 0.80;
      final maxRadius = (compactStrip
              ? size.height * 0.70
              : math.min(size.width * 0.21, size.height * 0.36)) *
          (0.76 + _hash(hSeed + 4) * 0.44);
      final gravity =
          maxRadius * (isWillow ? 1.05 : (compactStrip ? 0.55 : 0.72));

      if (dt < 0.45) {
        final haloFade = math.pow(1.0 - dt / 0.45, 1.8).toDouble();
        fillPaint.color = colors[1].withValues(
          alpha: (0.20 * haloFade * opacityScale).clamp(0.0, 1.0),
        );
        canvas.drawCircle(
          Offset(targetX, targetY),
          maxRadius * (0.35 + dt * 0.85),
          fillPaint,
        );
        if (dt < 0.16) {
          final flashAlpha =
              ((1.0 - dt / 0.16) * 0.72 * opacityScale).clamp(0.0, 1.0);
          fillPaint.color = colors[0].withValues(alpha: flashAlpha);
          canvas.drawCircle(
            Offset(targetX, targetY),
            maxRadius * (0.14 + dt * 0.9),
            fillPaint,
          );
        }
      }

      final rayCount = reducedMotion ? 10 : (compactStrip ? 14 : 20);
      for (var r = 0; r < rayCount; r++) {
        final baseAngle = (r / rayCount) * math.pi * 2.0;
        final jitterAngle = (_hash(hSeed + r * 7) - 0.5) * 0.20;
        final angle = baseAngle + jitterAngle;
        final speedScale = 0.74 + _hash(hSeed + r * 11) * 0.42;
        final ringScale = (r % 3 == 0)
            ? 0.58
            : ((r % 3 == 1 && !compactStrip) ? 0.82 : 1.0);

        final dragK = isWillow ? 2.5 : 3.1;
        final dragNow = 1.0 - math.exp(-dragK * dt);
        final dtPrev = (dt - (isWillow ? 0.14 : 0.095)).clamp(0.0, 1.0);
        final dragPrev = 1.0 - math.exp(-dragK * dtPrev);

        final distNow = maxRadius * speedScale * ringScale * dragNow;
        final distPrev = maxRadius * speedScale * ringScale * dragPrev;

        final ca = math.cos(angle);
        final sa = math.sin(angle);
        final xNow = targetX + ca * distNow;
        final yNow = targetY + sa * distNow + 0.5 * gravity * dt * dt;
        final xPrev = targetX + ca * distPrev;
        final yPrev = targetY + sa * distPrev + 0.5 * gravity * dtPrev * dtPrev;

        final crackle = dt > 0.48
            ? (0.30 +
                0.70 * (0.5 + 0.5 * math.sin(t * 28.0 + r * 3.7 + s * 5.1)))
            : 1.0;
        final fade = math.pow(1.0 - dt, isWillow ? 1.15 : 1.32).toDouble();
        final alpha = (0.94 * fade * crackle * opacityScale).clamp(0.0, 1.0);
        if (alpha <= 0.015) continue;

        final emberColor =
            dt < 0.24 ? colors[0] : (dt < 0.62 ? colors[1] : colors[2]);

        strokePaint
          ..color = emberColor.withValues(alpha: (alpha * 0.88).clamp(0.0, 1.0))
          ..strokeWidth = (compactStrip ? 1.05 : 1.45) * (1.0 - dt * 0.42);
        canvas.drawLine(Offset(xPrev, yPrev), Offset(xNow, yNow), strokePaint);

        fillPaint.color = colors[0].withValues(
          alpha: (alpha * 0.96).clamp(0.0, 1.0),
        );
        canvas.drawCircle(
          Offset(xNow, yNow),
          (compactStrip ? 1.05 : 1.5) * (1.0 - dt * 0.30),
          fillPaint,
        );

        if (!compactStrip &&
            !reducedMotion &&
            r % 2 == 0 &&
            dt > 0.42 &&
            dt < 0.86) {
          final sparkSpread = (dt - 0.42) * maxRadius * 0.16;
          final sAngle = angle + 0.85 * ((r % 4 == 0) ? 1 : -1);
          final sx = xNow + math.cos(sAngle) * sparkSpread;
          final sy = yNow + math.sin(sAngle) * sparkSpread + sparkSpread * 0.35;
          fillPaint.color = colors[1].withValues(
            alpha: (alpha * 0.72).clamp(0.0, 1.0),
          );
          canvas.drawCircle(Offset(sx, sy), 1.05, fillPaint);
        }
      }
    }
  }
}

// ============================================================================
// 3. PATRIOTIC / FIESTAS PATRIAS — Papel picado / festive bunting on a swaying
//    catenary cord + 3D tumbling specular confetti ribbons + national flares
// ============================================================================
void _paintPatrioticCelebration(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale,
  List<Color> palette, {
  required String countryCode,
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  // 0) Iconic subtle regional landmark silhouette on the right flank (non-compact)
  if (!compactStrip && size.height >= 110) {
    _paintRegionalLandmarkSilhouette(
      canvas,
      size,
      t,
      countryCode,
      opacityScale,
    );
  }

  // A) Overhead catenary bunting / papel picado (non-compact surfaces)
  if (!compactStrip && size.height >= 110) {
    final flagCount = math.max(9, (size.width / 34).round().clamp(9, 15));
    final sag = math.min(20.0, size.height * 0.11);
    final cordPath = Path();
    for (var i = 0; i <= 24; i++) {
      final frac = i / 24.0;
      final cx = frac * size.width;
      final parabola = 4.0 * frac * (1.0 - frac);
      final windLift = math.sin(t * 1.4 - frac * 4.5) * 1.8 * parabola;
      final cy = 6.0 + sag * parabola + windLift;
      if (i == 0) {
        cordPath.moveTo(cx, cy);
      } else {
        cordPath.lineTo(cx, cy);
      }
    }
    strokePaint
      ..color =
          Colors.white.withValues(alpha: (0.20 * opacityScale).clamp(0.0, 1.0))
      ..strokeWidth = 0.9;
    canvas.drawPath(cordPath, strokePaint);

    final flagWidth = size.width / flagCount;
    for (var f = 0; f < flagCount; f++) {
      final fracL = (f + 0.12) / flagCount;
      final fracR = (f + 0.88) / flagCount;
      final fracM = (f + 0.50) / flagCount;
      double cordY(double u) {
        final p = 4.0 * u * (1.0 - u);
        return 6.0 + sag * p + math.sin(t * 1.4 - u * 4.5) * 1.8 * p;
      }

      final xL = fracL * size.width;
      final yL = cordY(fracL);
      final xR = fracR * size.width;
      final yR = cordY(fracR);
      final flutter = math.sin(t * 2.3 - f * 0.75);
      final flagH = math.min(18.0, flagWidth * 0.56) * (0.88 + 0.12 * flutter);
      final xTip = fracM * size.width + flutter * 2.6;
      final yTip = ((yL + yR) * 0.5) + flagH;

      final color = palette[f % palette.length];
      final flagPath = Path()
        ..moveTo(xL, yL)
        ..lineTo(xR, yR)
        ..lineTo(xTip, yTip)
        ..close();

      fillPaint.color =
          color.withValues(alpha: (0.34 * opacityScale).clamp(0.0, 1.0));
      canvas.drawPath(flagPath, fillPaint);

      // Subtle papel picado diamond cutout gleam at center of each banner
      final cx = (xL + xR + xTip) / 3.0;
      final cy = (yL + yR + yTip) / 3.0;
      fillPaint.color = Colors.white.withValues(
        alpha: (0.24 * opacityScale).clamp(0.0, 1.0),
      );
      canvas.drawCircle(Offset(cx, cy), 1.6, fillPaint);
    }
  }

  // B) 3D tumbling confetti ribbons with realistic aerodynamic flutter & specular flash
  final confettiCount = math.max(10, count);
  for (var i = 0; i < confettiCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 41 + 3);
    final seedY = _hash(i * 67 + 19);
    final seedPhase = _hash(i * 89 + 5) * math.pi * 2.0;

    final fallSpeed = (compactStrip ? 0.14 : 0.056) * (0.62 + depth * 0.65);
    final yNorm = (seedY + t * fallSpeed) % 1.0;
    final swingFreq = 1.15 + depth * 0.65;
    final sway =
        math.sin(t * swingFreq + seedPhase) * (compactStrip ? 10.0 : 18.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final topFade = (yNorm / 0.14).clamp(0.0, 1.0);
    final bottomFade = ((1.0 - yNorm) / (compactStrip ? 0.22 : 0.28)).clamp(
      0.0,
      1.0,
    );
    final edgeFade = topFade * bottomFade;
    if (edgeFade <= 0.01) continue;

    // 3D tumble pitch makes the ribbon thin out and glint when face-on
    final pitch = math.cos(t * (2.6 + depth * 1.4) + seedPhase);
    final tilt = math.sin(t * swingFreq + seedPhase) * 0.55 + seedPhase * 0.2;
    final specular = math.pow(pitch.abs(), 4.0).toDouble();
    final baseColor = palette[i % palette.length];
    final ribbonColor = Color.lerp(baseColor, Colors.white, specular * 0.45)!;
    final alpha =
        ((0.36 + depth * 0.44) * edgeFade * opacityScale).clamp(0.0, 1.0);

    final w = (compactStrip ? 4.2 : 5.6) + depth * 3.0;
    final h = ((compactStrip ? 2.1 : 2.9) + depth * 1.4) *
        (0.18 + 0.82 * pitch.abs());

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(tilt);
    fillPaint.color = ribbonColor.withValues(alpha: alpha);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: w, height: h),
        const Radius.circular(1.0),
      ),
      fillPaint,
    );
    canvas.restore();
  }

  // C) Soft regional patriotic sparkler bursts (2 subtle flares in national colors)
  final flareCount = compactStrip ? 1 : 2;
  for (var f = 0; f < flareCount; f++) {
    final cycle = 3.8 + f * 1.1;
    final shifted = t + f * 1.9;
    final idx = (shifted / cycle).floor();
    final dt = (shifted % cycle) / cycle;
    if (dt > 0.65) continue;
    final u = dt / 0.65;
    final cx = (0.20 + _hash(idx * 37 + f * 19 + 1) * 0.60) * size.width;
    final cy =
        (compactStrip ? 0.46 : (0.28 + _hash(idx * 53 + f * 13 + 2) * 0.28)) *
            size.height;
    final maxR =
        compactStrip ? size.height * 0.38 : math.min(size.width * 0.11, 46.0);
    final fade = math.sin(u * math.pi).clamp(0.0, 1.0);
    final col = palette[(idx + f) % palette.length];

    for (var k = 0; k < 10; k++) {
      final a = (k / 10.0) * math.pi * 2.0 + idx * 0.4;
      final d0 = maxR * (1.0 - math.exp(-3.0 * (u - 0.12).clamp(0.0, 1.0)));
      final d1 = maxR * (1.0 - math.exp(-3.0 * u));
      final grav = maxR * 0.32 * u * u;
      strokePaint
        ..color =
            col.withValues(alpha: (0.62 * fade * opacityScale).clamp(0.0, 1.0))
        ..strokeWidth = 1.05;
      canvas.drawLine(
        Offset(cx + math.cos(a) * d0, cy + math.sin(a) * d0 + grav * 0.6),
        Offset(cx + math.cos(a) * d1, cy + math.sin(a) * d1 + grav),
        strokePaint,
      );
    }
  }
}

// ============================================================================
// 4. DÍA DE MUERTOS — Animated Monarch butterflies (flapping orange/black wings)
//    + scalloped cempasúchil (marigold) petals + flickering altar candle flames
// ============================================================================
void _paintDiaMuertosScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  const marigoldColors = <Color>[
    Color(0xFFFF9F1C), // Deep marigold
    Color(0xFFFFB703), // Bright cempasúchil gold
    Color(0xFFFB5607), // Fiery tangerine
    Color(0xFFF59E0B), // Warm amber
  ];

  // A) Scalloped cempasúchil petals tumbling with 3D fold + center vein
  final petalCount = math.max(8, (count * 0.72).round());
  for (var i = 0; i < petalCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 47 + 13);
    final seedY = _hash(i * 59 + 31);
    final seedPhase = _hash(i * 79 + 17) * math.pi * 2.0;

    final speed = (compactStrip ? 0.12 : 0.048) * (0.55 + depth * 0.75);
    final yNorm = (seedY + t * speed) % 1.0;
    final drift = math.sin(t * (0.75 + depth * 0.35) + seedPhase) *
        (compactStrip ? 12.0 : 22.0);
    final x = ((seedX * size.width) + drift + size.width) % size.width;
    final y = yNorm * size.height;

    final topFade = (yNorm / 0.14).clamp(0.0, 1.0);
    final bottomFade = ((1.0 - yNorm) / (compactStrip ? 0.22 : 0.28)).clamp(
      0.0,
      1.0,
    );
    final edgeFade = topFade * bottomFade;
    if (edgeFade <= 0.01) continue;

    final color = marigoldColors[i % marigoldColors.length];
    final alpha =
        ((0.36 + depth * 0.44) * edgeFade * opacityScale).clamp(0.0, 1.0);
    final len = (compactStrip ? 3.8 : 5.4) + depth * 3.0;
    final curl = 0.42 + 0.58 * math.cos(t * 1.9 + seedPhase).abs();
    final angle = t * (0.65 + depth * 0.45) + seedPhase;

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(angle);
    canvas.scale(1.0, curl);

    // Authentic notched marigold petal shape (narrow base -> ruffled notched tip)
    final petalPath = Path()
      ..moveTo(-len * 0.85, 0)
      ..cubicTo(-len * 0.2, -len * 0.58, len * 0.55, -len * 0.52, len * 0.85,
          -len * 0.16)
      ..quadraticBezierTo(len * 0.55, 0, len * 0.85, len * 0.16)
      ..cubicTo(len * 0.55, len * 0.52, -len * 0.2, len * 0.58, -len * 0.85, 0)
      ..close();

    fillPaint.color = color.withValues(alpha: alpha);
    canvas.drawPath(petalPath, fillPaint);

    // Subtle golden center ridge
    strokePaint
      ..color = const Color(0xFFFFE599).withValues(alpha: alpha * 0.55)
      ..strokeWidth = 0.65;
    canvas.drawLine(Offset(-len * 0.65, 0), Offset(len * 0.45, 0), strokePaint);
    canvas.restore();
  }

  // B) Altar candle flames (teardrop flame with thermal flicker + warm halo)
  final candleCount = compactStrip ? 3 : 5;
  for (var c = 0; c < candleCount; c++) {
    final cx = (0.10 +
            (c + 0.5) / candleCount * 0.80 +
            (_hash(c * 23 + 9) - 0.5) * 0.06) *
        size.width;
    final cy =
        size.height * (compactStrip ? 0.72 : (0.76 + _hash(c * 17 + 3) * 0.12));
    final flicker =
        0.78 + 0.22 * math.sin(t * 7.2 + c * 2.3) * math.cos(t * 3.1 + c);
    final sway = math.sin(t * 4.5 + c * 1.7) * 1.4;
    final h = (compactStrip ? 5.5 : 8.5) * (0.88 + 0.18 * flicker);
    final w = h * 0.44;
    final alpha = (0.68 * flicker * opacityScale).clamp(0.0, 1.0);

    // Warm candlelight halo
    fillPaint.color = const Color(0xFFFF9F1C).withValues(alpha: alpha * 0.22);
    canvas.drawCircle(
        Offset(cx + sway * 0.3, cy - h * 0.35), h * 1.7, fillPaint);

    // Outer teardrop flame
    final flamePath = Path()
      ..moveTo(cx, cy + h * 0.15)
      ..cubicTo(cx - w, cy - h * 0.12, cx - w * 0.65, cy - h * 0.72, cx + sway,
          cy - h)
      ..cubicTo(cx + w * 0.65, cy - h * 0.72, cx + w, cy - h * 0.12, cx,
          cy + h * 0.15)
      ..close();
    fillPaint.color = const Color(0xFFFFA500).withValues(alpha: alpha * 0.85);
    canvas.drawPath(flamePath, fillPaint);

    // Hot white-gold inner core
    final corePath = Path()
      ..moveTo(cx, cy + h * 0.06)
      ..cubicTo(cx - w * 0.46, cy - h * 0.10, cx - w * 0.32, cy - h * 0.45,
          cx + sway * 0.45, cy - h * 0.58)
      ..cubicTo(cx + w * 0.32, cy - h * 0.45, cx + w * 0.46, cy - h * 0.10, cx,
          cy + h * 0.06)
      ..close();
    fillPaint.color = const Color(0xFFFFF8DC)
        .withValues(alpha: (alpha * 0.95).clamp(0.0, 1.0));
    canvas.drawPath(corePath, fillPaint);
  }

  // C) Monarch butterflies flying across with real articulated wing-flapping
  final butterflyCount = compactStrip ? 2 : 3;
  for (var b = 0; b < butterflyCount; b++) {
    final speed =
        (compactStrip ? 0.085 : 0.052) * (0.85 + _hash(b * 31 + 7) * 0.35);
    final dir = b.isEven ? 1.0 : -1.0;
    final phase = _hash(b * 53 + 11) * math.pi * 2.0;
    final rawU = (_hash(b * 19 + 5) + t * speed) % 1.0;
    final xNorm = dir > 0 ? rawU : 1.0 - rawU;
    final baseY =
        (compactStrip ? 0.44 : (0.28 + _hash(b * 41 + 3) * 0.38)) * size.height;
    final bobAmp = compactStrip ? 6.0 : 14.0;
    final bobFreq = 2.1 + b * 0.4;
    final y = baseY + math.sin(t * bobFreq + phase) * bobAmp;
    final x = xNorm * size.width;

    // Velocity derivative for realistic flight pitch orientation
    final vx = dir * speed * size.width;
    final vy = math.cos(t * bobFreq + phase) * bobAmp * bobFreq;
    final heading = math.atan2(vy, vx);

    final edgeFade =
        (xNorm / 0.10).clamp(0.0, 1.0) * ((1.0 - xNorm) / 0.10).clamp(0.0, 1.0);
    if (edgeFade <= 0.02) continue;

    // Wing flap foreshortening (1.0 fully open -> 0.22 folded upstroke)
    final wingOpen = 0.22 + 0.78 * math.sin(t * 7.2 + phase).abs();
    final scale = (compactStrip ? 5.8 : 8.8) + b * 1.1;
    final alpha = (0.86 * edgeFade * opacityScale).clamp(0.0, 1.0);

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(heading);

    // Draw both symmetric wings (upper forewing + lower hindwing)
    for (final side in const [-1.0, 1.0]) {
      final wy = side * wingOpen;
      final forewing = Path()
        ..moveTo(scale * 0.15, 0)
        ..cubicTo(
          scale * 0.65,
          wy * scale * 0.75,
          scale * 0.25,
          wy * scale * 1.18,
          -scale * 0.28,
          wy * scale * 0.82,
        )
        ..quadraticBezierTo(-scale * 0.12, wy * scale * 0.35, -scale * 0.15, 0)
        ..close();

      final hindwing = Path()
        ..moveTo(-scale * 0.12, 0)
        ..cubicTo(
          -scale * 0.22,
          wy * scale * 0.65,
          -scale * 0.78,
          wy * scale * 0.62,
          -scale * 0.72,
          wy * scale * 0.18,
        )
        ..quadraticBezierTo(-scale * 0.45, wy * scale * 0.05, -scale * 0.12, 0)
        ..close();

      // Vibrant Monarch orange fill
      fillPaint.color = const Color(0xFFFF7A00).withValues(alpha: alpha);
      canvas.drawPath(forewing, fillPaint);
      canvas.drawPath(hindwing, fillPaint);

      // Iconic black Monarch wing border & veins
      strokePaint
        ..color = const Color(0xFF1A0F0A)
            .withValues(alpha: (alpha * 0.88).clamp(0.0, 1.0))
        ..strokeWidth = compactStrip ? 0.85 : 1.1;
      canvas.drawPath(forewing, strokePaint);
      canvas.drawPath(hindwing, strokePaint);

      // Tiny white marginal speck near wingtip
      fillPaint.color =
          Colors.white.withValues(alpha: (alpha * 0.82).clamp(0.0, 1.0));
      canvas.drawCircle(
          Offset(scale * 0.28, wy * scale * 0.84), 0.75, fillPaint);
    }

    // Slender dark thorax/abdomen
    strokePaint
      ..color = const Color(0xFF1A0F0A).withValues(alpha: alpha)
      ..strokeWidth = compactStrip ? 1.1 : 1.4;
    canvas.drawLine(
        Offset(-scale * 0.42, 0), Offset(scale * 0.34, 0), strokePaint);
    canvas.restore();
  }
}

// ============================================================================
// 5. HALLOWEEN (en_US / manual preset) — Articulated flying bats in silhouette
//    + volumetric rolling mist layers + rising jack-o'-lantern embers
// ============================================================================
void _paintHalloweenScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;

  // A) Rolling volumetric mist bands hugging the lower third (NOT circles!)
  final mistLayers = compactStrip ? 1 : 2;
  for (var m = 0; m < mistLayers; m++) {
    final baseY = size.height * (compactStrip ? 0.78 : (0.76 + m * 0.10));
    final amp = compactStrip ? 5.0 : (11.0 + m * 5.0);
    final speed = (m == 0 ? 0.45 : -0.32);
    final mistPath = Path()..moveTo(0, size.height);
    for (var s = 0; s <= 16; s++) {
      final frac = s / 16.0;
      final mx = frac * size.width;
      final wave = math.sin(frac * math.pi * 3.0 + t * speed + m * 2.1) * amp +
          math.cos(frac * math.pi * 5.0 - t * speed * 1.4) * (amp * 0.4);
      mistPath.lineTo(mx, baseY + wave);
    }
    mistPath
      ..lineTo(size.width, size.height)
      ..close();

    final mistRect = Rect.fromLTWH(
        0, baseY - amp * 1.5, size.width, size.height - baseY + amp * 1.5);
    fillPaint.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        (m == 0 ? const Color(0xFFA855F7) : const Color(0xFF6D28D9)).withValues(
          alpha: ((m == 0 ? 0.14 : 0.10) * opacityScale).clamp(0.0, 1.0),
        ),
        Colors.transparent,
      ],
    ).createShader(mistRect);
    canvas.drawPath(mistPath, fillPaint);
  }
  fillPaint.shader = null;

  // B) Sparse jack-o'-lantern embers rising spirally from below
  final emberCount = math.max(5, count ~/ 3);
  for (var e = 0; e < emberCount; e++) {
    final seedX = _hash(e * 37 + 19);
    final speed =
        (compactStrip ? 0.14 : 0.06) * (0.7 + _hash(e * 23 + 5) * 0.6);
    final yNorm = 1.0 - ((_hash(e * 61 + 11) + t * speed) % 1.0);
    final helix = math.sin(t * 2.4 + e * 2.1) * (compactStrip ? 6.0 : 12.0);
    final x = ((seedX * size.width) + helix + size.width) % size.width;
    final y = yNorm * size.height;
    final fade =
        (yNorm / 0.20).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.24).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;
    final flicker = 0.55 + 0.45 * math.sin(t * 8.5 + e * 3.1);
    final r = (compactStrip ? 1.1 : 1.6) + _hash(e * 13 + 1) * 1.2;
    fillPaint.color = const Color(0xFFF97316).withValues(
      alpha: (0.28 * fade * flicker * opacityScale).clamp(0.0, 1.0),
    );
    canvas.drawCircle(Offset(x, y), r * 2.4, fillPaint);
    fillPaint.color = const Color(0xFFFFC145).withValues(
      alpha: (0.82 * fade * flicker * opacityScale).clamp(0.0, 1.0),
    );
    canvas.drawCircle(Offset(x, y), r * 0.75, fillPaint);
  }

  // C) Articulated flying bats with real scalloped wing-beats
  final batCount = compactStrip ? 2 : 4;
  for (var b = 0; b < batCount; b++) {
    final depth = (b % 3) / 2.0;
    final speed = (compactStrip ? 0.12 : 0.078) * (0.78 + depth * 0.45);
    final dir = b.isEven ? 1.0 : -1.0;
    final phase = _hash(b * 73 + 7) * math.pi * 2.0;
    final rawU = (_hash(b * 29 + 3) + t * speed) % 1.0;
    final xNorm = dir > 0 ? rawU : 1.0 - rawU;
    final baseY = (compactStrip ? 0.38 : (0.22 + _hash(b * 43 + 11) * 0.36)) *
        size.height;
    final dartY = math.sin(t * 3.6 + phase) * (compactStrip ? 5.5 : 13.0) +
        math.cos(t * 6.4 + phase) * (compactStrip ? 2.0 : 4.5);
    final x = xNorm * size.width;
    final y = baseY + dartY;

    final edgeFade =
        (xNorm / 0.09).clamp(0.0, 1.0) * ((1.0 - xNorm) / 0.09).clamp(0.0, 1.0);
    if (edgeFade <= 0.02) continue;

    final beat = math.sin(t * 10.5 + phase); // fast agile wingbeat -1..+1
    final span = (compactStrip ? 7.5 : 11.5) * (0.72 + depth * 0.42);
    final wingTipY = -beat * span * 0.52;
    final elbowY = -beat * span * 0.24 - span * 0.14;
    final bank = (math.cos(t * 3.6 + phase) * 0.18) * dir;
    final alpha =
        ((0.52 + depth * 0.34) * edgeFade * opacityScale).clamp(0.0, 1.0);

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(bank);

    // Bat silhouette: ears + arched elbow + wingtips + scalloped membrane
    final batPath = Path()
      ..moveTo(0, -span * 0.18)
      // Right ear & wing
      ..lineTo(span * 0.08, -span * 0.32)
      ..lineTo(span * 0.14, -span * 0.15)
      ..quadraticBezierTo(span * 0.45, elbowY, span, wingTipY)
      ..quadraticBezierTo(
          span * 0.68, wingTipY * 0.35 + span * 0.22, span * 0.42, span * 0.14)
      ..quadraticBezierTo(span * 0.22, span * 0.26, 0, span * 0.18)
      // Left scalloped membrane & wing
      ..quadraticBezierTo(-span * 0.22, span * 0.26, -span * 0.42, span * 0.14)
      ..quadraticBezierTo(
          -span * 0.68, wingTipY * 0.35 + span * 0.22, -span, wingTipY)
      ..quadraticBezierTo(-span * 0.45, elbowY, -span * 0.14, -span * 0.15)
      ..lineTo(-span * 0.08, -span * 0.32)
      ..close();

    // Soft violet moonlight rim behind silhouette so bats read clearly on dark UI
    fillPaint.color = const Color(0xFFC084FC)
        .withValues(alpha: (alpha * 0.42).clamp(0.0, 1.0));
    canvas.drawPath(batPath.shift(const Offset(0, -0.8)), fillPaint);
    fillPaint.color = const Color(0xFF1F1235).withValues(alpha: alpha);
    canvas.drawPath(batPath, fillPaint);
    canvas.restore();
  }
}

// ============================================================================
// 6. AUTUMN / THANKSGIVING — Authentic 5-lobed maple leaves with petiole &
//    interior veins + real aerodynamic pendulum leaf-flutter physics
// ============================================================================
void _paintAutumnLeaves(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final veinPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  const leafColors = <Color>[
    Color(0xFFD97706), // Warm amber
    Color(0xFFEA580C), // Burnt copper
    Color(0xFFDC2626), // Maple crimson
    Color(0xFFF59E0B), // Golden ochre
  ];

  final leafCount = math.max(7, (count * 0.70).round());
  for (var i = 0; i < leafCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 53 + 7);
    final seedY = _hash(i * 43 + 29);
    final seedPhase = _hash(i * 83 + 13) * math.pi * 2.0;

    // Aerodynamic leaf-flutter physics:
    // Leaves glide in a pendulum arc, banking into the direction of slide and
    // getting a tiny upward aerodynamic lift near each reversal point.
    final flutterFreq = 1.1 + depth * 0.45;
    final fallSpeed = (compactStrip ? 0.11 : 0.044) * (0.58 + depth * 0.65);
    final glide = math.sin(t * flutterFreq + seedPhase);
    final glideVel = math.cos(t * flutterFreq + seedPhase);
    final aeroLift = -glideVel.abs() * (compactStrip ? 0.015 : 0.022);

    final yNorm = ((seedY + t * fallSpeed + aeroLift) % 1.0 + 1.0) % 1.0;
    final windDrift = t * (compactStrip ? 5.5 : 10.0);
    final swayAmp = (compactStrip ? 14.0 : 28.0) * (0.7 + depth * 0.5);
    final x = ((seedX * size.width) + glide * swayAmp + windDrift) % size.width;
    final y = yNorm * size.height;

    final topFade = (yNorm / 0.14).clamp(0.0, 1.0);
    final bottomFade = ((1.0 - yNorm) / (compactStrip ? 0.22 : 0.28)).clamp(
      0.0,
      1.0,
    );
    final edgeFade = topFade * bottomFade;
    if (edgeFade <= 0.01) continue;

    final color = leafColors[i % leafColors.length];
    final alpha =
        ((0.38 + depth * 0.46) * edgeFade * opacityScale).clamp(0.0, 1.0);
    final s = (compactStrip ? 4.8 : 7.2) + depth * (compactStrip ? 2.4 : 4.2);

    // Bank angle tracks pendulum swing + gentle 3D roll foreshortening
    final bankAngle = -glide * 0.72 + math.sin(t * 0.4 + seedPhase) * 0.35;
    final rollScaleY = 0.42 + 0.58 * math.cos(t * 1.45 + seedPhase).abs();

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(bankAngle);
    canvas.scale(1.0, rollScaleY);

    // Authentic 5-lobed maple leaf silhouette
    final maple = Path()
      ..moveTo(0, s * 0.55)
      // Bottom-right minor lobe
      ..lineTo(s * 0.38, s * 0.52)
      ..lineTo(s * 0.28, s * 0.24)
      // Mid-right major lobe
      ..lineTo(s * 0.88, s * 0.12)
      ..lineTo(s * 0.56, -s * 0.10)
      ..lineTo(s * 0.72, -s * 0.36)
      ..lineTo(s * 0.34, -s * 0.26)
      // Central crown lobe
      ..lineTo(s * 0.20, -s * 0.72)
      ..lineTo(0, -s * 1.0)
      ..lineTo(-s * 0.20, -s * 0.72)
      // Mid-left major lobe
      ..lineTo(-s * 0.34, -s * 0.26)
      ..lineTo(-s * 0.72, -s * 0.36)
      ..lineTo(-s * 0.56, -s * 0.10)
      ..lineTo(-s * 0.88, s * 0.12)
      // Bottom-left minor lobe
      ..lineTo(-s * 0.28, s * 0.24)
      ..lineTo(-s * 0.38, s * 0.52)
      ..close();

    fillPaint.color = color.withValues(alpha: alpha);
    canvas.drawPath(maple, fillPaint);

    // Petiole (stem) + 3 interior veins
    veinPaint
      ..color = Color.lerp(color, const Color(0xFF3F1D0B), 0.45)!.withValues(
        alpha: (alpha * 0.85).clamp(0.0, 1.0),
      )
      ..strokeWidth = compactStrip ? 0.65 : 0.85;
    canvas.drawLine(Offset(0, s * 0.96), Offset(0, -s * 0.70), veinPaint);
    canvas.drawLine(
        Offset(0, s * 0.18), Offset(s * 0.56, -s * 0.14), veinPaint);
    canvas.drawLine(
        Offset(0, s * 0.18), Offset(-s * 0.56, -s * 0.14), veinPaint);
    canvas.restore();
  }
}

// ============================================================================
// 7. VALENTINE — True Bézier hearts rising with realistic double lub-dub pulse
//    + asymmetric rose petals gently spiraling downward in counter-motion
// ============================================================================
void _paintValentineRomance(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  const heartPalette = <Color>[
    Color(0xFFFF4D8D), // Rose satin
    Color(0xFFF43F5E), // Ruby crimson
    Color(0xFFFF8FAB), // Soft blush
    Color(0xFFFFCCD5), // Pearl rose
  ];

  // Realistic cardiac lub-dub pulse (two quick beats + calm pause)
  final beatPhase = (t * 0.95) % 1.0;
  final lub = math.exp(-math.pow((beatPhase - 0.12) / 0.055, 2.0));
  final dub = 0.65 * math.exp(-math.pow((beatPhase - 0.26) / 0.065, 2.0));
  final heartbeatScale = 1.0 + 0.13 * (lub + dub);

  // A) Geometric Bézier hearts ascending gently
  final heartCount = math.max(6, (count * 0.55).round());
  for (var i = 0; i < heartCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 43 + 9);
    final seedY = _hash(i * 61 + 23);
    final seedPhase = _hash(i * 83 + 11) * math.pi * 2.0;

    final speed = (compactStrip ? 0.105 : 0.042) * (0.58 + depth * 0.68);
    final yNorm = 1.0 - ((seedY + t * speed) % 1.0);
    final sway = math.sin(t * 0.8 + seedPhase) * (compactStrip ? 9.0 : 16.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final topFade = (yNorm / 0.18).clamp(0.0, 1.0);
    final bottomFade = ((1.0 - yNorm) / 0.22).clamp(0.0, 1.0);
    final edgeFade = topFade * bottomFade;
    if (edgeFade <= 0.01) continue;

    final color = heartPalette[i % heartPalette.length];
    final alpha =
        ((0.30 + depth * 0.42) * edgeFade * opacityScale).clamp(0.0, 1.0);
    final s =
        ((compactStrip ? 4.2 : 6.2) + depth * (compactStrip ? 2.4 : 4.2)) *
            heartbeatScale;
    final tilt = math.sin(t * 0.8 + seedPhase) * 0.22;

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(tilt);

    // Classic balanced Bézier heart centered around (0, 0)
    final heartPath = Path()
      ..moveTo(0, s * 0.72)
      ..cubicTo(-s * 1.15, s * 0.08, -s * 0.98, -s * 0.88, 0, -s * 0.30)
      ..cubicTo(s * 0.98, -s * 0.88, s * 1.15, s * 0.08, 0, s * 0.72)
      ..close();

    if (i % 3 == 0) {
      // Delicate glass-outline heart
      strokePaint
        ..color = color.withValues(alpha: (alpha * 0.95).clamp(0.0, 1.0))
        ..strokeWidth = compactStrip ? 0.95 : 1.25;
      canvas.drawPath(heartPath, strokePaint);
    } else {
      // Soft velvet heart + subtle specular highlight on left lobe
      fillPaint.color = color.withValues(alpha: alpha * 0.78);
      canvas.drawPath(heartPath, fillPaint);
      fillPaint.color =
          Colors.white.withValues(alpha: (alpha * 0.36).clamp(0.0, 1.0));
      canvas.drawCircle(Offset(-s * 0.34, -s * 0.24), s * 0.16, fillPaint);
    }
    canvas.restore();
  }

  // B) Falling rose petals spiraling gently downward in counter-motion
  final petalCount = math.max(5, (count * 0.40).round());
  for (var p = 0; p < petalCount; p++) {
    final depth = (p % 3) / 2.0;
    final seedX = _hash(p * 37 + 29);
    final seedY = _hash(p * 59 + 13);
    final seedPhase = _hash(p * 71 + 19) * math.pi * 2.0;

    final speed = (compactStrip ? 0.09 : 0.036) * (0.6 + depth * 0.6);
    final yNorm = (seedY + t * speed) % 1.0;
    final sway = math.sin(t * 0.95 + seedPhase) * (compactStrip ? 12.0 : 20.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final topFade = (yNorm / 0.16).clamp(0.0, 1.0);
    final bottomFade = ((1.0 - yNorm) / 0.24).clamp(0.0, 1.0);
    final edgeFade = topFade * bottomFade;
    if (edgeFade <= 0.01) continue;

    final alpha =
        ((0.30 + depth * 0.38) * edgeFade * opacityScale).clamp(0.0, 1.0);
    final len = (compactStrip ? 3.8 : 5.4) + depth * 2.4;
    final flip = 0.35 + 0.65 * math.cos(t * 1.5 + seedPhase).abs();

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(t * 0.55 + seedPhase);
    canvas.scale(1.0, flip);

    // Curved organic rose petal
    final rosePetal = Path()
      ..moveTo(-len * 0.75, 0)
      ..cubicTo(-len * 0.2, -len * 0.72, len * 0.75, -len * 0.55, len * 0.85,
          len * 0.05)
      ..cubicTo(len * 0.55, len * 0.62, -len * 0.35, len * 0.42, -len * 0.75, 0)
      ..close();

    fillPaint.color =
        (p.isEven ? const Color(0xFFE11D48) : const Color(0xFFFB7185))
            .withValues(alpha: alpha);
    canvas.drawPath(rosePetal, fillPaint);
    canvas.restore();
  }
}

// ============================================================================
// 8. DÍA DE REYES (Jan 5–6 · MX & Hispanic LATAM) — Guiding Star of Bethlehem
//    with glowing comet tail + rising wish lanterns/balloons + sapphire stars
// ============================================================================
void _paintThreeKingsScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  // A) Guiding Star of Bethlehem gliding across the upper sky with curved comet tail
  final starX = size.width * (0.76 + 0.06 * math.sin(t * 0.25));
  final starY =
      size.height * (compactStrip ? 0.34 : 0.26) + math.sin(t * 0.65) * 3.0;
  final starPulse = 0.85 + 0.15 * math.sin(t * 2.4);
  final starR = (compactStrip ? 7.5 : 13.0) * starPulse;

  // Luminous golden comet tail trailing left-downward from the star
  final tailLen = compactStrip ? size.width * 0.28 : size.width * 0.36;
  final tailEnd = Offset(starX - tailLen, starY + (compactStrip ? 10.0 : 24.0));
  final tailMid =
      Offset(starX - tailLen * 0.45, starY + (compactStrip ? 2.5 : 7.0));
  final tailPath = Path()
    ..moveTo(starX, starY - (compactStrip ? 2.0 : 3.2))
    ..quadraticBezierTo(tailMid.dx, tailMid.dy - 1.5, tailEnd.dx, tailEnd.dy)
    ..quadraticBezierTo(
        tailMid.dx, tailMid.dy + 3.2, starX, starY + (compactStrip ? 2.0 : 3.2))
    ..close();
  fillPaint.shader = LinearGradient(
    begin: Alignment.centerRight,
    end: Alignment.centerLeft,
    colors: [
      const Color(0xFFFFF3C4)
          .withValues(alpha: (0.48 * opacityScale).clamp(0.0, 1.0)),
      const Color(0xFFFBBF24)
          .withValues(alpha: (0.18 * opacityScale).clamp(0.0, 1.0)),
      Colors.transparent,
    ],
  ).createShader(Rect.fromPoints(
      Offset(tailEnd.dx, starY - 14), Offset(starX + 10, tailEnd.dy + 14)));
  canvas.drawPath(tailPath, fillPaint);
  fillPaint.shader = null;

  // Golden halo + classic 8-point asymmetric Bethlehem Star
  fillPaint.color = const Color(0xFFFBBF24).withValues(
    alpha: (0.22 * starPulse * opacityScale).clamp(0.0, 1.0),
  );
  canvas.drawCircle(Offset(starX, starY), starR * 1.85, fillPaint);

  final bethlehem = Path();
  for (var k = 0; k < 8; k++) {
    final angle = k * (math.pi / 4.0) - math.pi / 2.0;
    final outer = k.isEven
        ? (k == 2 || k == 6 ? starR * 1.15 : (k == 4 ? starR * 1.55 : starR))
        : starR * 0.56;
    final inner = starR * 0.22;
    final pOut = Offset(
        starX + math.cos(angle) * outer, starY + math.sin(angle) * outer);
    final midAngle = angle + math.pi / 8.0;
    final pIn = Offset(
        starX + math.cos(midAngle) * inner, starY + math.sin(midAngle) * inner);
    if (k == 0) {
      bethlehem.moveTo(pOut.dx, pOut.dy);
    } else {
      bethlehem.lineTo(pOut.dx, pOut.dy);
    }
    bethlehem.lineTo(pIn.dx, pIn.dy);
  }
  bethlehem.close();
  fillPaint.color = const Color(0xFFFFFBEB)
      .withValues(alpha: (0.94 * opacityScale).clamp(0.0, 1.0));
  canvas.drawPath(bethlehem, fillPaint);

  // B) Rising wish lanterns / balloons (tradición mexicana de cartas a los Reyes)
  const lanternPalette = <Color>[
    Color(0xFFF59E0B), // Royal gold
    Color(0xFF38BDF8), // Celestial blue
    Color(0xFFA855F7), // Regal purple
    Color(0xFFFB7185), // Warm rose
  ];
  final lanternCount = compactStrip ? 4 : math.max(6, count ~/ 4);
  for (var i = 0; i < lanternCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 41 + 13);
    final seedY = _hash(i * 59 + 7);
    final phase = _hash(i * 73 + 19) * math.pi * 2.0;

    final speed = (compactStrip ? 0.095 : 0.036) * (0.65 + depth * 0.55);
    final yNorm = 1.0 - ((seedY + t * speed) % 1.0);
    final sway = math.sin(t * 0.75 + phase) * (compactStrip ? 8.0 : 15.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final fade =
        (yNorm / 0.16).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.20).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;

    final color = lanternPalette[i % lanternPalette.length];
    final alpha = ((0.38 + depth * 0.44) * fade * opacityScale).clamp(0.0, 1.0);
    final r = (compactStrip ? 3.2 : 4.8) + depth * (compactStrip ? 1.8 : 3.2);
    final tilt = math.cos(t * 0.75 + phase) * 0.14;

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(tilt);

    // Warm inner glow
    fillPaint.color = color.withValues(alpha: alpha * 0.24);
    canvas.drawCircle(Offset.zero, r * 1.9, fillPaint);

    // Lantern / wish balloon body (tapered teardrop)
    final body = Path()
      ..moveTo(0, -r * 1.15)
      ..cubicTo(r * 1.05, -r * 1.05, r * 0.95, r * 0.25, r * 0.34, r * 0.92)
      ..lineTo(-r * 0.34, r * 0.92)
      ..cubicTo(-r * 0.95, r * 0.25, -r * 1.05, -r * 1.05, 0, -r * 1.15)
      ..close();
    fillPaint.color = color.withValues(alpha: alpha * 0.78);
    canvas.drawPath(body, fillPaint);

    // Tiny glowing core at bottom opening + letter string
    fillPaint.color = const Color(0xFFFFF8DC)
        .withValues(alpha: (alpha * 0.90).clamp(0.0, 1.0));
    canvas.drawCircle(Offset(0, r * 0.55), r * 0.28, fillPaint);
    strokePaint
      ..color = Colors.white.withValues(alpha: alpha * 0.45)
      ..strokeWidth = 0.6;
    canvas.drawLine(Offset(0, r * 0.95),
        Offset(math.sin(t * 2.0 + phase) * 1.5, r * 1.65), strokePaint);
    canvas.restore();
  }
}

// ============================================================================
// 9. CARNIVAL (Movable · Brazil & LATAM) — 3D helical curling streamers
//    (serpentinas) + floating carnival plumes with rachis & angled barbs
// ============================================================================
void _paintCarnivalScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  final fillPaint = Paint()..style = PaintingStyle.fill;

  const carnivalPalette = <Color>[
    Color(0xFF10B981), // Samba emerald
    Color(0xFFFACC15), // Carnival gold
    Color(0xFF06B6D4), // Caribbean turquoise
    Color(0xFFEC4899), // Festive magenta
    Color(0xFF8B5CF6), // Electric violet
  ];

  // A) 3D helical curling streamers (serpentinas) unspooling downward
  final streamerCount = compactStrip ? 5 : math.max(7, count ~/ 3);
  for (var i = 0; i < streamerCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 37 + 11);
    final seedY = _hash(i * 53 + 23);
    final phase = _hash(i * 79 + 5) * math.pi * 2.0;

    final speed = (compactStrip ? 0.14 : 0.058) * (0.65 + depth * 0.65);
    final yNorm = (seedY + t * speed) % 1.0;
    final x =
        ((seedX * size.width) + math.sin(t * 0.9 + phase) * 14.0 + size.width) %
            size.width;
    final y = yNorm * size.height;

    final fade =
        (yNorm / 0.14).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.24).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;

    final color = carnivalPalette[i % carnivalPalette.length];
    final alpha = ((0.44 + depth * 0.42) * fade * opacityScale).clamp(0.0, 1.0);
    final ribbonLen = (compactStrip ? 14.0 : 22.0) + depth * 10.0;
    final coilAmp = (compactStrip ? 3.2 : 5.2) + depth * 2.0;
    final twist = t * 3.6 + phase;

    final helix = Path();
    const segs = 10;
    for (var s = 0; s <= segs; s++) {
      final u = s / segs;
      final hx = x + math.sin(u * math.pi * 2.6 + twist) * coilAmp;
      final hy = y - ribbonLen * 0.5 + u * ribbonLen;
      if (s == 0) {
        helix.moveTo(hx, hy);
      } else {
        helix.lineTo(hx, hy);
      }
    }
    // Shadow depth ribbon + bright front highlight
    strokePaint
      ..color = color.withValues(alpha: alpha)
      ..strokeWidth = (compactStrip ? 1.7 : 2.3) + depth * 0.8;
    canvas.drawPath(helix, strokePaint);
    strokePaint
      ..color = Colors.white.withValues(alpha: (alpha * 0.36).clamp(0.0, 1.0))
      ..strokeWidth = 0.7;
    canvas.drawPath(helix.shift(const Offset(-0.5, -0.4)), strokePaint);
  }

  // B) Stylized carnival feathers gliding smoothly on pendulum arcs
  final featherCount = compactStrip ? 3 : 6;
  for (var f = 0; f < featherCount; f++) {
    final depth = (f % 3) / 2.0;
    final seedX = _hash(f * 61 + 17);
    final seedY = _hash(f * 43 + 31);
    final phase = _hash(f * 83 + 9) * math.pi * 2.0;

    final speed = (compactStrip ? 0.09 : 0.036) * (0.65 + depth * 0.55);
    final yNorm = (seedY + t * speed) % 1.0;
    final glide = math.sin(t * 0.95 + phase);
    final x = ((seedX * size.width) +
            glide * (compactStrip ? 14.0 : 26.0) +
            size.width) %
        size.width;
    final y = yNorm * size.height;

    final fade =
        (yNorm / 0.16).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.24).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;

    final color = carnivalPalette[(f + 2) % carnivalPalette.length];
    final alpha = ((0.38 + depth * 0.42) * fade * opacityScale).clamp(0.0, 1.0);
    final len = (compactStrip ? 8.0 : 12.5) + depth * 4.5;

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(-glide * 0.6 + 0.35);

    // Curved central rachis (quill)
    final quill = Path()
      ..moveTo(-len * 0.55, len * 0.12)
      ..quadraticBezierTo(0, -len * 0.16, len * 0.55, -len * 0.04);
    strokePaint
      ..color = Colors.white.withValues(alpha: (alpha * 0.75).clamp(0.0, 1.0))
      ..strokeWidth = 0.9;
    canvas.drawPath(quill, strokePaint);

    // Soft feather barbs fanning outward along both sides of the quill
    strokePaint
      ..color = color.withValues(alpha: alpha)
      ..strokeWidth = compactStrip ? 0.85 : 1.05;
    for (var b = 1; b <= 6; b++) {
      final frac = b / 7.0;
      final bx = -len * 0.42 + frac * len * 0.88;
      final by = (1.0 - (frac - 0.5).abs() * 2.0) * (-len * 0.08);
      final barbLen = len * 0.30 * math.sin(frac * math.pi);
      canvas.drawLine(Offset(bx, by), Offset(bx + barbLen * 0.55, by - barbLen),
          strokePaint);
      canvas.drawLine(Offset(bx, by),
          Offset(bx + barbLen * 0.45, by + barbLen * 0.85), strokePaint);
    }
    // Iridescent tip dot
    fillPaint.color = const Color(0xFFFACC15)
        .withValues(alpha: (alpha * 0.85).clamp(0.0, 1.0));
    canvas.drawCircle(Offset(len * 0.46, -len * 0.04), 1.3, fillPaint);
    canvas.restore();
  }
}

// ============================================================================
// 10. ST. PATRICK'S DAY (Mar 17 · US only) — True 3-heart-lobed shamrocks
//     with curved stems + golden shimmer glints
// ============================================================================
void _paintStPatricksScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  const cloverGreens = <Color>[
    Color(0xFF10B981), // Emerald
    Color(0xFF22C55E), // Clover green
    Color(0xFF34D399), // Bright jade
    Color(0xFF059669), // Deep Irish green
  ];

  final cloverCount = math.max(7, (count * 0.65).round());
  for (var i = 0; i < cloverCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 41 + 19);
    final seedY = _hash(i * 67 + 7);
    final phase = _hash(i * 83 + 11) * math.pi * 2.0;

    final speed = (compactStrip ? 0.11 : 0.045) * (0.58 + depth * 0.68);
    final yNorm = (seedY + t * speed) % 1.0;
    final sway = math.sin(t * (0.85 + depth * 0.35) + phase) *
        (compactStrip ? 11.0 : 20.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final fade =
        (yNorm / 0.14).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.24).clamp(0.0, 1.0);
    if (fade <= 0.015) continue;

    final color = cloverGreens[i % cloverGreens.length];
    final alpha = ((0.38 + depth * 0.46) * fade * opacityScale).clamp(0.0, 1.0);
    final s = (compactStrip ? 4.4 : 6.4) + depth * (compactStrip ? 2.0 : 3.4);
    final rot = t * (0.45 + depth * 0.35) + phase;

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(rot);

    // Curved stem (petiole) extending downward
    final stem = Path()
      ..moveTo(0, 0)
      ..quadraticBezierTo(s * 0.22, s * 0.65, s * 0.48, s * 1.15);
    strokePaint
      ..color = color.withValues(alpha: (alpha * 0.90).clamp(0.0, 1.0))
      ..strokeWidth = compactStrip ? 0.95 : 1.25;
    canvas.drawPath(stem, strokePaint);

    // 3 heart-shaped leaflets arranged at -90°, +30°, +150°
    fillPaint.color = color.withValues(alpha: alpha);
    for (var l = 0; l < 3; l++) {
      canvas.save();
      canvas.rotate(-math.pi / 2.0 + l * (math.pi * 2.0 / 3.0));
      final leaflet = Path()
        ..moveTo(0, 0)
        ..cubicTo(s * 0.55, -s * 0.15, s * 0.95, -s * 0.55, s * 0.72, -s * 0.82)
        ..cubicTo(s * 0.45, -s * 1.05, s * 0.10, -s * 0.85, 0, -s * 0.66)
        ..cubicTo(
            -s * 0.10, -s * 0.85, -s * 0.45, -s * 1.05, -s * 0.72, -s * 0.82)
        ..cubicTo(-s * 0.95, -s * 0.55, -s * 0.55, -s * 0.15, 0, 0)
        ..close();
      canvas.drawPath(leaflet, fillPaint);
      canvas.restore();
    }
    canvas.restore();
  }

  // Subtle gold coin-glint sparkles
  final glintCount = compactStrip ? 4 : 7;
  for (var g = 0; g < glintCount; g++) {
    final seedX = _hash(g * 31 + 5);
    final seedY = _hash(g * 47 + 23);
    final phase = _hash(g * 71 + 13) * math.pi * 2.0;
    final yNorm = 1.0 - ((seedY + t * 0.05) % 1.0);
    final x = seedX * size.width;
    final y = yNorm * size.height;
    final twinkle =
        math.pow(0.5 + 0.5 * math.sin(t * 3.2 + phase), 3.0).toDouble();
    final alpha = (0.72 * twinkle * opacityScale).clamp(0.0, 1.0);
    if (alpha <= 0.03) continue;
    final arm = compactStrip ? 3.0 : 4.5;
    strokePaint
      ..color = const Color(0xFFFACC15).withValues(alpha: alpha)
      ..strokeWidth = 0.9;
    canvas.drawLine(Offset(x - arm, y), Offset(x + arm, y), strokePaint);
    canvas.drawLine(Offset(x, y - arm), Offset(x, y + arm), strokePaint);
  }
}

// ============================================================================
// 11. SPRING EQUINOX (Mar 20–22 North · Sep 21–23 South) — Floating dandelion
//     seeds (vilanos with real 7-filament parachute umbrellas) + golden pollen
// ============================================================================
void _paintSpringScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  // A) Floating dandelion seeds drifting diagonally on warm spring breeze
  final seedCount = compactStrip ? 5 : math.max(8, count ~/ 3);
  for (var i = 0; i < seedCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 43 + 7);
    final seedY = _hash(i * 59 + 19);
    final phase = _hash(i * 79 + 3) * math.pi * 2.0;

    final breezeSpeedX = (compactStrip ? 0.075 : 0.042) * (0.65 + depth * 0.55);
    final xNorm = (seedX + t * breezeSpeedX) % 1.0;
    final yBase = (seedY + math.sin(t * 0.55 + phase) * 0.14 + 1.0) % 1.0;
    final x = xNorm * size.width;
    final y = yBase * size.height;

    final fadeX =
        (xNorm / 0.10).clamp(0.0, 1.0) * ((1.0 - xNorm) / 0.10).clamp(0.0, 1.0);
    final fadeY =
        (yBase / 0.16).clamp(0.0, 1.0) * ((1.0 - yBase) / 0.22).clamp(0.0, 1.0);
    final fade = fadeX * fadeY;
    if (fade <= 0.02) continue;

    final alpha = ((0.36 + depth * 0.46) * fade * opacityScale).clamp(0.0, 1.0);
    final s = (compactStrip ? 5.2 : 8.2) + depth * 3.2;
    // Breeze leans the parachute forward naturally
    final lean = 0.28 + math.sin(t * 1.1 + phase) * 0.22;

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(lean);

    // Fine white stem from seed up to pappus crown
    strokePaint
      ..color = Colors.white.withValues(alpha: (alpha * 0.72).clamp(0.0, 1.0))
      ..strokeWidth = 0.7;
    canvas.drawLine(Offset(0, s * 0.55), Offset(0, -s * 0.15), strokePaint);

    // Tiny golden-brown achene seed at the bottom
    fillPaint.color = const Color(0xFFFDE68A)
        .withValues(alpha: (alpha * 0.92).clamp(0.0, 1.0));
    canvas.drawOval(
      Rect.fromCenter(
          center: Offset(0, s * 0.62), width: s * 0.18, height: s * 0.34),
      fillPaint,
    );

    // Delicate 7-filament dandelion parachute umbrella fanning upward
    strokePaint
      ..color = const Color(0xFFF8FAFC)
          .withValues(alpha: (alpha * 0.85).clamp(0.0, 1.0))
      ..strokeWidth = 0.62;
    for (var f = -3; f <= 3; f++) {
      final a = -math.pi / 2.0 + f * 0.27;
      final tipX = math.cos(a) * s * 0.68;
      final tipY = -s * 0.15 + math.sin(a) * s * 0.62;
      canvas.drawLine(Offset(0, -s * 0.15), Offset(tipX, tipY), strokePaint);
      // Micro fluff tip
      fillPaint.color =
          Colors.white.withValues(alpha: (alpha * 0.55).clamp(0.0, 1.0));
      canvas.drawCircle(Offset(tipX, tipY), 0.7, fillPaint);
    }
    canvas.restore();
  }

  // B) Sunlit golden pollen motes drifting softly in the breeze
  final pollenCount = compactStrip ? 6 : 12;
  for (var p = 0; p < pollenCount; p++) {
    final xNorm = (_hash(p * 37 + 13) + t * 0.035) % 1.0;
    final yNorm =
        (_hash(p * 61 + 5) + math.sin(t * 0.7 + p * 1.4) * 0.08 + 1.0) % 1.0;
    final fade =
        (xNorm / 0.12).clamp(0.0, 1.0) * ((1.0 - xNorm) / 0.12).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;
    final glow = 0.55 + 0.45 * math.sin(t * 2.1 + p * 2.3);
    final r = compactStrip ? 1.0 : 1.4;
    fillPaint.color = const Color(0xFFFEF08A).withValues(
      alpha: (0.48 * fade * glow * opacityScale).clamp(0.0, 1.0),
    );
    canvas.drawCircle(
        Offset(xNorm * size.width, yNorm * size.height), r, fillPaint);
  }
}

// ============================================================================
// 12. MOTHER'S DAY (Exact date per country) — Full 5-petal magnolia/cherry
//     blossoms with golden stamen centers + pearlescent falling petals
// ============================================================================
void _paintMothersDayScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  const blossomPalette = <Color>[
    Color(0xFFFBCFE8), // Sakura blush
    Color(0xFFF9A8D4), // Warm rose-pink
    Color(0xFFFFF1F2), // Ivory magnolia
    Color(0xFFE9D5FF), // Soft lilac
  ];

  // A) Full 5-petal blossoms spinning gracefully downward
  final flowerCount = compactStrip ? 4 : math.max(7, count ~/ 3);
  for (var i = 0; i < flowerCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 47 + 11);
    final seedY = _hash(i * 61 + 29);
    final phase = _hash(i * 89 + 7) * math.pi * 2.0;

    final speed = (compactStrip ? 0.095 : 0.038) * (0.60 + depth * 0.60);
    final yNorm = (seedY + t * speed) % 1.0;
    final sway = math.sin(t * 0.8 + phase) * (compactStrip ? 10.0 : 20.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final fade =
        (yNorm / 0.14).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.24).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;

    final color = blossomPalette[i % blossomPalette.length];
    final alpha = ((0.38 + depth * 0.44) * fade * opacityScale).clamp(0.0, 1.0);
    final r = (compactStrip ? 4.4 : 6.8) + depth * (compactStrip ? 1.8 : 3.2);
    final spin = t * (0.45 + depth * 0.30) + phase;
    final tilt3d = 0.65 + 0.35 * math.cos(t * 1.1 + phase).abs();

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(spin);
    canvas.scale(1.0, tilt3d);

    // 5 rounded petals arranged at 72° intervals
    fillPaint.color = color.withValues(alpha: alpha);
    for (var p = 0; p < 5; p++) {
      canvas.save();
      canvas.rotate(p * (math.pi * 2.0 / 5.0));
      final petal = Path()
        ..moveTo(0, 0)
        ..cubicTo(r * 0.46, -r * 0.22, r * 0.56, -r * 0.86, 0, -r)
        ..cubicTo(-r * 0.56, -r * 0.86, -r * 0.46, -r * 0.22, 0, 0)
        ..close();
      canvas.drawPath(petal, fillPaint);
      canvas.restore();
    }

    // Golden stamen core
    fillPaint.color = const Color(0xFFFBBF24)
        .withValues(alpha: (alpha * 0.95).clamp(0.0, 1.0));
    canvas.drawCircle(Offset.zero, r * 0.22, fillPaint);
    canvas.restore();
  }

  // B) Loose pearlescent sakura petals drifting between blossoms
  final looseCount = compactStrip ? 6 : 12;
  for (var p = 0; p < looseCount; p++) {
    final seedX = _hash(p * 37 + 23);
    final seedY = _hash(p * 53 + 17);
    final phase = _hash(p * 73 + 5) * math.pi * 2.0;
    final yNorm = (seedY + t * (compactStrip ? 0.11 : 0.044)) % 1.0;
    final x =
        ((seedX * size.width) + math.sin(t * 1.1 + phase) * 16.0 + size.width) %
            size.width;
    final y = yNorm * size.height;
    final fade =
        (yNorm / 0.14).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.24).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;

    final len = compactStrip ? 3.2 : 4.6;
    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(t * 0.7 + phase);
    fillPaint.color = blossomPalette[p % blossomPalette.length].withValues(
      alpha: (0.48 * fade * opacityScale).clamp(0.0, 1.0),
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset.zero, width: len * 1.7, height: len * 0.9),
      fillPaint,
    );
    canvas.restore();
  }
}

// ============================================================================
// 13. DÍA DE LAS VELITAS (Dec 7–8 · Colombia) — Illuminated paper faroles
//     + glowing row of live teardrop candle flames + warm December stars
// ============================================================================
void _paintVelitasScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  // A) Row of glowing paper faroles & live flickering candles along lower band
  const farolPalette = <Color>[
    Color(0xFFF59E0B), // Warm amber
    Color(0xFFEF4444), // Festive crimson
    Color(0xFF38BDF8), // Celestial blue
    Color(0xFF10B981), // Emerald
    Color(0xFFFACC15), // Candle gold
  ];
  final farolCount = compactStrip ? 5 : 8;
  for (var i = 0; i < farolCount; i++) {
    final fx = (0.07 + (i + 0.5) / farolCount * 0.86) * size.width;
    final fy = size.height * (compactStrip ? 0.76 : 0.82);
    final flicker =
        0.78 + 0.22 * math.sin(t * 6.8 + i * 2.1) * math.cos(t * 2.7 + i);
    final sway = math.sin(t * 4.2 + i * 1.5) * 1.2;
    final col = farolPalette[i % farolPalette.length];
    final alpha = (0.76 * flicker * opacityScale).clamp(0.0, 1.0);

    // Warm candlelight radiance on the surrounding air
    fillPaint.color = col.withValues(alpha: (alpha * 0.22).clamp(0.0, 1.0));
    canvas.drawCircle(Offset(fx, fy - (compactStrip ? 4.0 : 8.0)),
        compactStrip ? 11.0 : 20.0, fillPaint);

    // Translucent paper farol lantern box
    final fw = compactStrip ? 6.5 : 10.5;
    final fh = compactStrip ? 8.0 : 13.0;
    fillPaint.color = col.withValues(alpha: (alpha * 0.36).clamp(0.0, 1.0));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
            center: Offset(fx, fy - fh * 0.35), width: fw, height: fh),
        const Radius.circular(2.0),
      ),
      fillPaint,
    );
    strokePaint
      ..color = col.withValues(alpha: (alpha * 0.65).clamp(0.0, 1.0))
      ..strokeWidth = 0.75;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
            center: Offset(fx, fy - fh * 0.35), width: fw, height: fh),
        const Radius.circular(2.0),
      ),
      strokePaint,
    );

    // Live teardrop flame inside each farol
    final flH = (compactStrip ? 4.8 : 7.8) * (0.90 + 0.16 * flicker);
    final flW = flH * 0.42;
    final baseFlameY = fy - fh * 0.12;
    final flame = Path()
      ..moveTo(fx, baseFlameY)
      ..cubicTo(fx - flW, baseFlameY - flH * 0.25, fx - flW * 0.6,
          baseFlameY - flH * 0.75, fx + sway, baseFlameY - flH)
      ..cubicTo(fx + flW * 0.6, baseFlameY - flH * 0.75, fx + flW,
          baseFlameY - flH * 0.25, fx, baseFlameY)
      ..close();
    fillPaint.color = const Color(0xFFFFB703)
        .withValues(alpha: (alpha * 0.92).clamp(0.0, 1.0));
    canvas.drawPath(flame, fillPaint);
    fillPaint.color = const Color(0xFFFFFBEB)
        .withValues(alpha: (alpha * 0.96).clamp(0.0, 1.0));
    canvas.drawCircle(Offset(fx + sway * 0.3, baseFlameY - flH * 0.38),
        flW * 0.42, fillPaint);
  }

  // B) Gentle warm candle sparks drifting upward into the night sky
  final sparkCount = compactStrip ? 6 : math.max(10, count ~/ 2);
  for (var s = 0; s < sparkCount; s++) {
    final seedX = _hash(s * 41 + 9);
    final seedY = _hash(s * 67 + 13);
    final phase = _hash(s * 83 + 5) * math.pi * 2.0;
    final yNorm = 1.0 - ((seedY + t * (compactStrip ? 0.11 : 0.045)) % 1.0);
    final x =
        ((seedX * size.width) + math.sin(t * 1.4 + phase) * 9.0 + size.width) %
            size.width;
    final y = yNorm * size.height;
    final fade =
        (yNorm / 0.22).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.20).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;
    final twinkle = 0.55 + 0.45 * math.sin(t * 4.5 + phase);
    final r = compactStrip ? 1.0 : 1.45;
    fillPaint.color = const Color(0xFFFDE68A).withValues(
      alpha: (0.72 * fade * twinkle * opacityScale).clamp(0.0, 1.0),
    );
    canvas.drawCircle(Offset(x, y), r, fillPaint);
  }
}

// ============================================================================
// REGIONAL LANDMARK SILHOUETTES (subtle architectural elegance on right flank)
//   • US: Statue of Liberty (7-ray crown + raised torch with live flame)
//   • MX: Ángel de la Independencia (Winged Victory atop column)
//   • BR: Cristo Redentor atop Corcovado
//   • AR: Obelisco de Buenos Aires + radiant Sol de Mayo
//   • PE: Machu Picchu / Huayna Picchu silhouette
//   • CO: Golden Macondo butterflies soaring with national colors
// ============================================================================
void _paintRegionalLandmarkSilhouette(
  Canvas canvas,
  Size size,
  double t,
  String countryCode,
  double opacityScale,
) {
  final cc = countryCode.toUpperCase();
  if (cc == 'US') {
    _drawStatueOfLibertySilhouette(canvas, size, t, opacityScale);
    return;
  }

  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  final baseX = size.width * 0.87;
  final baseY = size.height * 0.96;
  final h = math.min(size.height * 0.68, 128.0);
  final alpha = (0.30 * opacityScale).clamp(0.0, 1.0);

  if (cc == 'MX') {
    // Ángel de la Independencia: pedestal + fluted column + golden Winged Victory
    final colW = h * 0.095;
    fillPaint.color = const Color(0xFFE2E8F0).withValues(alpha: alpha * 0.80);
    // Pedestal steps
    canvas.drawRect(
      Rect.fromLTWH(
          baseX - colW * 1.45, baseY - h * 0.16, colW * 2.9, h * 0.16),
      fillPaint,
    );
    canvas.drawRect(
      Rect.fromLTWH(
          baseX - colW * 1.05, baseY - h * 0.24, colW * 2.1, h * 0.08),
      fillPaint,
    );
    // Column shaft
    canvas.drawRect(
      Rect.fromLTWH(
          baseX - colW * 0.52, baseY - h * 0.72, colW * 1.04, h * 0.48),
      fillPaint,
    );
    // Capital
    canvas.drawRect(
      Rect.fromLTWH(
          baseX - colW * 0.82, baseY - h * 0.76, colW * 1.64, h * 0.045),
      fillPaint,
    );

    // Golden Winged Victory (Victoria Alada) + gentle sunlit aura
    final angelY = baseY - h * 0.76;
    final shimmer = 0.85 + 0.15 * math.sin(t * 2.1);
    fillPaint.color =
        const Color(0xFFFACC15).withValues(alpha: alpha * 0.42 * shimmer);
    canvas.drawCircle(Offset(baseX, angelY - h * 0.14), h * 0.22, fillPaint);

    fillPaint.color = const Color(0xFFFBBF24)
        .withValues(alpha: (alpha * 1.35 * shimmer).clamp(0.0, 1.0));
    // Sculpted silhouette with raised right arm holding laurel wreath & outstretched wings
    final angel = Path()
      ..moveTo(baseX - h * 0.035, angelY)
      ..lineTo(baseX + h * 0.035, angelY)
      ..lineTo(baseX + h * 0.025, angelY - h * 0.14)
      // Raised arm with laurel crown
      ..lineTo(baseX + h * 0.095, angelY - h * 0.23)
      ..lineTo(baseX + h * 0.078, angelY - h * 0.25)
      ..lineTo(baseX + h * 0.015, angelY - h * 0.17)
      // Head
      ..lineTo(baseX, angelY - h * 0.215)
      ..lineTo(baseX - h * 0.02, angelY - h * 0.17)
      // Sweeping left & right angel wings
      ..lineTo(baseX - h * 0.15, angelY - h * 0.26)
      ..quadraticBezierTo(baseX - h * 0.11, angelY - h * 0.14,
          baseX - h * 0.025, angelY - h * 0.11)
      ..close();
    canvas.drawPath(angel, fillPaint);
    // Second upper wing
    final backWing = Path()
      ..moveTo(baseX - h * 0.01, angelY - h * 0.15)
      ..lineTo(baseX - h * 0.11, angelY - h * 0.29)
      ..quadraticBezierTo(baseX - h * 0.04, angelY - h * 0.23, baseX + h * 0.01,
          angelY - h * 0.17)
      ..close();
    canvas.drawPath(backWing, fillPaint);
    // Tiny laurel ring held aloft
    strokePaint
      ..color = const Color(0xFFFEF08A)
          .withValues(alpha: (alpha * 1.45 * shimmer).clamp(0.0, 1.0))
      ..strokeWidth = 1.2;
    canvas.drawCircle(
        Offset(baseX + h * 0.105, angelY - h * 0.245), h * 0.026, strokePaint);
  } else if (cc == 'BR') {
    // Cristo Redentor silhouette atop Corcovado peak
    final hill = Path()
      ..moveTo(baseX - h * 0.42, baseY)
      ..quadraticBezierTo(baseX, baseY - h * 0.42, baseX + h * 0.36, baseY)
      ..close();
    fillPaint.color = const Color(0xFF10B981).withValues(alpha: alpha * 0.45);
    canvas.drawPath(hill, fillPaint);

    final topY = baseY - h * 0.21;
    final shimmer = 0.86 + 0.14 * math.sin(t * 1.8);
    fillPaint.color =
        const Color(0xFFFACC15).withValues(alpha: alpha * 0.35 * shimmer);
    canvas.drawCircle(Offset(baseX, topY - h * 0.38), h * 0.24, fillPaint);

    fillPaint.color = const Color(0xFFF8FAFC)
        .withValues(alpha: (alpha * 1.15).clamp(0.0, 1.0));
    final cristo = Path()
      ..moveTo(baseX - h * 0.055, topY)
      ..lineTo(baseX + h * 0.055, topY)
      ..lineTo(baseX + h * 0.045, topY - h * 0.36)
      ..lineTo(baseX + h * 0.28, topY - h * 0.36)
      ..lineTo(baseX + h * 0.28, topY - h * 0.42)
      ..lineTo(baseX + h * 0.04, topY - h * 0.42)
      ..lineTo(baseX + h * 0.032, topY - h * 0.50)
      ..lineTo(baseX - h * 0.032, topY - h * 0.50)
      ..lineTo(baseX - h * 0.04, topY - h * 0.42)
      ..lineTo(baseX - h * 0.28, topY - h * 0.42)
      ..lineTo(baseX - h * 0.28, topY - h * 0.36)
      ..lineTo(baseX - h * 0.045, topY - h * 0.36)
      ..close();
    canvas.drawPath(cristo, fillPaint);
  } else if (cc == 'AR' || cc == 'UY') {
    // Obelisco de Buenos Aires + glowing Sol de Mayo behind apex
    final sunX = baseX - h * 0.16;
    final sunY = baseY - h * 0.68;
    final sunR = h * 0.11;
    fillPaint.color = const Color(0xFFFBBF24)
        .withValues(alpha: (alpha * 0.95).clamp(0.0, 1.0));
    canvas.drawCircle(Offset(sunX, sunY), sunR, fillPaint);
    strokePaint
      ..color = const Color(0xFFFDE68A)
          .withValues(alpha: (alpha * 0.85).clamp(0.0, 1.0))
      ..strokeWidth = 1.05;
    for (var r = 0; r < 12; r++) {
      final a = r * (math.pi / 6.0) + t * 0.15;
      canvas.drawLine(
        Offset(sunX + math.cos(a) * (sunR * 1.15),
            sunY + math.sin(a) * (sunR * 1.15)),
        Offset(sunX + math.cos(a) * (sunR * 1.85),
            sunY + math.sin(a) * (sunR * 1.85)),
        strokePaint,
      );
    }
    fillPaint.color = const Color(0xFFE0F2FE)
        .withValues(alpha: (alpha * 1.10).clamp(0.0, 1.0));
    final obelisk = Path()
      ..moveTo(baseX - h * 0.065, baseY)
      ..lineTo(baseX + h * 0.065, baseY)
      ..lineTo(baseX + h * 0.036, baseY - h * 0.78)
      ..lineTo(baseX, baseY - h * 0.88)
      ..lineTo(baseX - h * 0.036, baseY - h * 0.78)
      ..close();
    canvas.drawPath(obelisk, fillPaint);
  } else if (cc == 'PE') {
    // Huayna Picchu peak + Andean stepped terraces silhouette
    final peak = Path()
      ..moveTo(baseX - h * 0.52, baseY)
      ..lineTo(baseX - h * 0.30, baseY - h * 0.36)
      ..lineTo(baseX - h * 0.18, baseY - h * 0.30)
      ..lineTo(baseX + h * 0.04, baseY - h * 0.72)
      ..quadraticBezierTo(baseX + h * 0.12, baseY - h * 0.78, baseX + h * 0.18,
          baseY - h * 0.64)
      ..lineTo(baseX + h * 0.42, baseY)
      ..close();
    fillPaint.color = const Color(0xFFE2E8F0).withValues(alpha: alpha * 0.65);
    canvas.drawPath(peak, fillPaint);
  } else if (cc == 'CO') {
    // 2 golden Macondo butterflies gliding across the upper right sky
    for (var b = 0; b < 2; b++) {
      final bx =
          size.width * (0.72 + b * 0.14) + math.sin(t * 1.3 + b * 2.1) * 10.0;
      final by = size.height * (0.42 + b * 0.16) + math.cos(t * 1.9 + b) * 7.0;
      final flap = 0.28 + 0.72 * math.sin(t * 7.0 + b * 2.4).abs();
      final s = 6.5 + b * 1.5;
      fillPaint.color = const Color(0xFFFACC15)
          .withValues(alpha: (alpha * 2.0).clamp(0.0, 1.0));
      for (final side in const [-1.0, 1.0]) {
        final wing = Path()
          ..moveTo(bx, by)
          ..cubicTo(bx + side * s * 0.9 * flap, by - s * 0.95,
              bx + side * s * 1.25 * flap, by - s * 0.1, bx, by + s * 0.25)
          ..close();
        canvas.drawPath(wing, fillPaint);
      }
    }
  }
}

void _drawStatueOfLibertySilhouette(
  Canvas canvas,
  Size size,
  double t,
  double opacityScale, {
  bool prominent = false,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  final h = math.min(
      size.height * (prominent ? 0.80 : 0.70), prominent ? 144.0 : 126.0);
  final cx = size.width * 0.85;
  final baseY = size.height * 0.99;
  const copperPatina = Color(0xFF2DD4BF);
  const deepCopper = Color(0xFF0F766E);
  final baseAlpha = ((prominent ? 0.52 : 0.34) * opacityScale).clamp(0.0, 1.0);

  // Subtle patriotic copper-teal backlight aura
  fillPaint.color =
      copperPatina.withValues(alpha: (baseAlpha * 0.24).clamp(0.0, 1.0));
  canvas.drawCircle(Offset(cx, baseY - h * 0.52), h * 0.44, fillPaint);

  // Draped toga body + raised right arm + tablet arm
  final body = Path()
    ..moveTo(cx - h * 0.19, baseY)
    ..lineTo(cx - h * 0.14, baseY - h * 0.42)
    // Left arm holding the July IV tablet
    ..lineTo(cx - h * 0.22, baseY - h * 0.44)
    ..lineTo(cx - h * 0.20, baseY - h * 0.56)
    ..lineTo(cx - h * 0.10, baseY - h * 0.57)
    // Neck & shoulder
    ..lineTo(cx - h * 0.04, baseY - h * 0.62)
    ..lineTo(cx + h * 0.04, baseY - h * 0.62)
    // Raised right arm lifting the torch high above the crown
    ..lineTo(cx + h * 0.11, baseY - h * 0.85)
    ..lineTo(cx + h * 0.165, baseY - h * 0.84)
    ..lineTo(cx + h * 0.11, baseY - h * 0.56)
    ..lineTo(cx + h * 0.17, baseY)
    ..close();

  fillPaint.shader = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      copperPatina.withValues(alpha: (baseAlpha * 1.08).clamp(0.0, 1.0)),
      deepCopper.withValues(alpha: (baseAlpha * 0.92).clamp(0.0, 1.0)),
    ],
  ).createShader(Rect.fromLTWH(cx - h * 0.3, baseY - h, h * 0.6, h));
  canvas.drawPath(body, fillPaint);

  // Head + 7-ray Liberty Crown (the unmistakable silhouette)
  final headCenter = Offset(cx, baseY - h * 0.675);
  final headR = h * 0.068;
  canvas.drawCircle(headCenter, headR, fillPaint);
  fillPaint.shader = null;

  // 7 radiating spikes of the Liberty Crown spanning -162° to -18°
  strokePaint
    ..color = const Color(0xFF99F6E4)
        .withValues(alpha: (baseAlpha * 1.18).clamp(0.0, 1.0))
    ..strokeWidth = prominent ? 1.55 : 1.2;
  for (var r = 0; r < 7; r++) {
    final angle = -math.pi * 0.90 + r * (math.pi * 0.80 / 6.0);
    final spikeLen = headR * (r == 3 ? 2.45 : (r == 2 || r == 4 ? 2.25 : 1.95));
    canvas.drawLine(
      Offset(headCenter.dx + math.cos(angle) * headR * 0.82,
          headCenter.dy + math.sin(angle) * headR * 0.82),
      Offset(headCenter.dx + math.cos(angle) * spikeLen,
          headCenter.dy + math.sin(angle) * spikeLen),
      strokePaint,
    );
  }

  // Torch cup + LIVE flickering golden Liberty flame!
  final torchX = cx + h * 0.14;
  final torchY = baseY - h * 0.855;
  final cup = Path()
    ..moveTo(torchX - h * 0.042, torchY - h * 0.025)
    ..lineTo(torchX + h * 0.042, torchY - h * 0.025)
    ..lineTo(torchX + h * 0.022, torchY + h * 0.028)
    ..lineTo(torchX - h * 0.022, torchY + h * 0.028)
    ..close();
  fillPaint.color = const Color(0xFFF59E0B)
      .withValues(alpha: (baseAlpha * 1.4).clamp(0.0, 1.0));
  canvas.drawPath(cup, fillPaint);

  final flicker = 0.82 + 0.18 * math.sin(t * 7.8) * math.cos(t * 3.4);
  final sway = math.sin(t * 5.2) * (h * 0.015);
  final flameH = h * 0.125 * (0.90 + 0.16 * flicker);
  final flameW = flameH * 0.44;
  final flameBaseY = torchY - h * 0.022;

  // Radiant beacon halo around the torch
  fillPaint.color = const Color(0xFFFBBF24).withValues(
    alpha: ((prominent ? 0.34 : 0.24) * flicker * opacityScale).clamp(0.0, 1.0),
  );
  canvas.drawCircle(Offset(torchX + sway * 0.4, flameBaseY - flameH * 0.45),
      flameH * 1.75, fillPaint);

  final flame = Path()
    ..moveTo(torchX, flameBaseY)
    ..cubicTo(
        torchX - flameW,
        flameBaseY - flameH * 0.22,
        torchX - flameW * 0.65,
        flameBaseY - flameH * 0.72,
        torchX + sway,
        flameBaseY - flameH)
    ..cubicTo(torchX + flameW * 0.65, flameBaseY - flameH * 0.72,
        torchX + flameW, flameBaseY - flameH * 0.22, torchX, flameBaseY)
    ..close();
  fillPaint.color = const Color(0xFFFFA500)
      .withValues(alpha: (0.92 * flicker * opacityScale).clamp(0.0, 1.0));
  canvas.drawPath(flame, fillPaint);
  fillPaint.color = const Color(0xFFFFFBEB)
      .withValues(alpha: (0.96 * opacityScale).clamp(0.0, 1.0));
  canvas.drawCircle(Offset(torchX + sway * 0.3, flameBaseY - flameH * 0.35),
      flameW * 0.42, fillPaint);
}

void _drawFivePointStar(
  Canvas canvas,
  Offset center,
  double outerRadius,
  double rotation,
  Paint paint,
) {
  final innerRadius = outerRadius * 0.42;
  final path = Path();
  for (var i = 0; i < 10; i++) {
    final r = i.isEven ? outerRadius : innerRadius;
    final angle = rotation + i * (math.pi / 5.0) - math.pi / 2.0;
    final px = center.dx + math.cos(angle) * r;
    final py = center.dy + math.sin(angle) * r;
    if (i == 0) {
      path.moveTo(px, py);
    } else {
      path.lineTo(px, py);
    }
  }
  path.close();
  canvas.drawPath(path, paint);
}

// ============================================================================
// 14. US 4TH OF JULY (Jul 3–4 · US only) — Statue of Liberty with 7-ray crown
//     & live torch flame + red/white/blue ballistic fireworks + 5-point stars
// ============================================================================
void _paintUsIndependenceScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  const usBurstColors = <List<Color>>[
    [Color(0xFFFFFFFF), Color(0xFFEF4444), Color(0xFFB91C1C)], // Ruby red
    [Color(0xFFFFFFFF), Color(0xFF60A5FA), Color(0xFF2563EB)], // Sapphire blue
    [
      Color(0xFFFFFFFF),
      Color(0xFFE2E8F0),
      Color(0xFF93C5FD)
    ], // Silver starlight
  ];

  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  final fillPaint = Paint()..style = PaintingStyle.fill;

  // A) Patriotic red/white/blue ballistic fireworks bursting in the sky
  final shellCount = compactStrip ? 3 : 4;
  for (var s = 0; s < shellCount; s++) {
    final cycleDur = 3.0 + _hash(s * 31 + 7) * 1.4;
    final shifted = t + _hash(s * 59 + 11) * cycleDur;
    final cycleIdx = (shifted / cycleDur).floor();
    final u = (shifted % cycleDur) / cycleDur;

    final hSeed = s * 89 + cycleIdx * 37;
    // Keep fireworks centered/left on full surfaces so they frame Lady Liberty
    final maxXFrac = compactStrip ? 0.86 : 0.72;
    final targetX = (0.10 + _hash(hSeed + 1) * (maxXFrac - 0.10)) * size.width;
    final targetY = (compactStrip
            ? (0.28 + _hash(hSeed + 2) * 0.34)
            : (0.18 + _hash(hSeed + 2) * 0.36)) *
        size.height;
    final colors = usBurstColors[(s + cycleIdx) % usBurstColors.length];

    if (u < 0.20) {
      final p = u / 0.20;
      final eased = 1.0 - math.pow(1.0 - p, 2.2).toDouble();
      final prevEased =
          1.0 - math.pow(1.0 - (p - 0.16).clamp(0.0, 1.0), 2.2).toDouble();
      strokePaint
        ..color =
            colors[1].withValues(alpha: (0.72 * opacityScale).clamp(0.0, 1.0))
        ..strokeWidth = compactStrip ? 1.1 : 1.4;
      canvas.drawLine(
        Offset(targetX, size.height + (targetY - size.height) * prevEased),
        Offset(targetX, size.height + (targetY - size.height) * eased),
        strokePaint,
      );
    } else {
      final dt = (u - 0.20) / 0.80;
      final maxR = (compactStrip
              ? size.height * 0.52
              : math.min(size.width * 0.16, size.height * 0.35)) *
          (0.75 + _hash(hSeed + 4) * 0.42);
      final gravity = maxR * 0.65;
      final rays = compactStrip ? 12 : 16;

      for (var r = 0; r < rays; r++) {
        final angle =
            (r / rays) * math.pi * 2.0 + (_hash(hSeed + r * 7) - 0.5) * 0.2;
        final dNow =
            maxR * (1.0 - math.exp(-3.2 * dt)) * (r % 2 == 0 ? 1.0 : 0.68);
        final dtPrev = (dt - 0.085).clamp(0.0, 1.0);
        final dPrev =
            maxR * (1.0 - math.exp(-3.2 * dtPrev)) * (r % 2 == 0 ? 1.0 : 0.68);
        final xNow = targetX + math.cos(angle) * dNow;
        final yNow = targetY + math.sin(angle) * dNow + 0.5 * gravity * dt * dt;
        final xPrev = targetX + math.cos(angle) * dPrev;
        final yPrev =
            targetY + math.sin(angle) * dPrev + 0.5 * gravity * dtPrev * dtPrev;

        final fade = math.pow(1.0 - dt, 1.35).toDouble();
        final alpha = (0.86 * fade * opacityScale).clamp(0.0, 1.0);
        if (alpha <= 0.015) continue;

        strokePaint
          ..color = (dt < 0.22 ? colors[0] : colors[1])
              .withValues(alpha: alpha * 0.85)
          ..strokeWidth = (compactStrip ? 0.95 : 1.25) * (1.0 - dt * 0.4);
        canvas.drawLine(Offset(xPrev, yPrev), Offset(xNow, yNow), strokePaint);
        fillPaint.color =
            colors[0].withValues(alpha: (alpha * 0.92).clamp(0.0, 1.0));
        canvas.drawCircle(
            Offset(xNow, yNow), compactStrip ? 0.95 : 1.3, fillPaint);
      }
    }
  }

  // B) Twinkling 5-point American stars drifting gently
  final starCount = compactStrip ? 5 : 9;
  for (var i = 0; i < starCount; i++) {
    final sx =
        _hash(i * 43 + 5) * (compactStrip ? size.width : size.width * 0.76);
    final sy = _hash(i * 61 + 17) * size.height * 0.75 + size.height * 0.08;
    final twinkle = 0.45 + 0.55 * (0.5 + 0.5 * math.sin(t * 2.6 + i * 1.9));
    final col = i % 3 == 0
        ? Colors.white
        : (i % 3 == 1 ? const Color(0xFF93C5FD) : const Color(0xFFFCA5A5));
    fillPaint.color =
        col.withValues(alpha: (0.72 * twinkle * opacityScale).clamp(0.0, 1.0));
    _drawFivePointStar(
      canvas,
      Offset(sx, sy),
      (compactStrip ? 2.6 : 3.8) + (i % 2) * 1.4,
      math.sin(t * 0.4 + i) * 0.18,
      fillPaint,
    );
  }

  // C) Iconic Statue of Liberty silhouette on the right flank (or glowing torch on mini strip)
  if (!compactStrip && size.height >= 100) {
    _drawStatueOfLibertySilhouette(canvas, size, t, opacityScale,
        prominent: true);
  } else {
    // Compact mini-player strip: copper Liberty torch + live golden flame on right edge
    final tx = size.width - 26.0;
    final ty = size.height * 0.64;
    final flicker = 0.84 + 0.16 * math.sin(t * 7.4);
    fillPaint.color = const Color(0xFF2DD4BF)
        .withValues(alpha: (0.65 * opacityScale).clamp(0.0, 1.0));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(tx, ty + 6), width: 4.5, height: 12),
          const Radius.circular(1.5)),
      fillPaint,
    );
    fillPaint.color = const Color(0xFFFBBF24)
        .withValues(alpha: (0.34 * flicker * opacityScale).clamp(0.0, 1.0));
    canvas.drawCircle(Offset(tx, ty - 4), 10.0, fillPaint);
    fillPaint.color = const Color(0xFFFFA500)
        .withValues(alpha: (0.90 * flicker * opacityScale).clamp(0.0, 1.0));
    canvas.drawOval(
        Rect.fromCenter(
            center: Offset(tx, ty - 4), width: 4.6, height: 8.5 * flicker),
        fillPaint);
  }
}

// ============================================================================
// 15. US MEMORIAL DAY & VETERANS DAY (Last Mon May & Nov 11 · US only) —
//     Dignified falling red remembrance poppies + silver 5-point honor stars
// ============================================================================
void _paintUsMemorialScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;

  // A) Slow, dignified 4-petal red remembrance poppies with obsidian center
  final poppyCount = compactStrip ? 4 : math.max(7, count ~/ 3);
  for (var i = 0; i < poppyCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 47 + 13);
    final seedY = _hash(i * 61 + 23);
    final phase = _hash(i * 83 + 9) * math.pi * 2.0;

    final speed = (compactStrip ? 0.08 : 0.032) * (0.60 + depth * 0.55);
    final yNorm = (seedY + t * speed) % 1.0;
    final sway = math.sin(t * 0.65 + phase) * (compactStrip ? 9.0 : 18.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final fade =
        (yNorm / 0.16).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.24).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;

    final alpha = ((0.38 + depth * 0.44) * fade * opacityScale).clamp(0.0, 1.0);
    final r = (compactStrip ? 4.4 : 6.8) + depth * (compactStrip ? 1.8 : 3.2);
    final rot = t * 0.35 + phase;
    final tilt3d = 0.68 + 0.32 * math.cos(t * 0.9 + phase).abs();

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(rot);
    canvas.scale(1.0, tilt3d);

    // 4 broad overlapping crimson poppy petals
    for (var p = 0; p < 4; p++) {
      canvas.save();
      canvas.rotate(p * (math.pi / 2.0));
      fillPaint.color =
          (p.isEven ? const Color(0xFFDC2626) : const Color(0xFFEF4444))
              .withValues(alpha: alpha);
      canvas.drawCircle(Offset(0, -r * 0.52), r * 0.52, fillPaint);
      canvas.restore();
    }
    // Signature dark charcoal poppy center
    fillPaint.color = const Color(0xFF18181B)
        .withValues(alpha: (alpha * 0.92).clamp(0.0, 1.0));
    canvas.drawCircle(Offset.zero, r * 0.28, fillPaint);
    canvas.restore();
  }

  // B) Quiet silver 5-point honor stars ascending softly
  final starCount = compactStrip ? 4 : 8;
  for (var s = 0; s < starCount; s++) {
    final seedX = _hash(s * 37 + 19);
    final seedY = _hash(s * 53 + 7);
    final phase = _hash(s * 71 + 11) * math.pi * 2.0;
    final yNorm = 1.0 - ((seedY + t * (compactStrip ? 0.07 : 0.028)) % 1.0);
    final x =
        ((seedX * size.width) + math.sin(t * 0.5 + phase) * 8.0 + size.width) %
            size.width;
    final y = yNorm * size.height;
    final fade =
        (yNorm / 0.20).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.22).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;

    final twinkle = 0.55 + 0.45 * math.sin(t * 2.0 + phase);
    fillPaint.color = const Color(0xFFE2E8F0).withValues(
      alpha: (0.68 * fade * twinkle * opacityScale).clamp(0.0, 1.0),
    );
    _drawFivePointStar(
      canvas,
      Offset(x, y),
      compactStrip ? 2.6 : 4.0,
      math.sin(t * 0.3 + phase) * 0.2,
      fillPaint,
    );
  }
}

// ============================================================================
// 16. US JUNETEENTH (Jun 19 · US only) — Juneteenth Liberty Nova Star with
//     bursting horizon arc + rising red/gold/emerald freedom embers
// ============================================================================
void _paintJuneteenthScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  const palette = <Color>[
    Color(0xFFDC2626), // Crimson red
    Color(0xFFFACC15), // Liberation gold
    Color(0xFF16A34A), // Emerald green
    Color(0xFFF8FAFC), // Star white
  ];

  // A) Iconic Juneteenth Nova Burst + 5-point Freedom Star on the upper right
  final cx = size.width * (compactStrip ? 0.84 : 0.82);
  final cy = size.height * (compactStrip ? 0.48 : 0.42);
  final pulse = 0.88 + 0.12 * math.sin(t * 2.2);
  final starR = (compactStrip ? 7.5 : 13.5) * pulse;

  // Radiant 12-point outer nova outline (inspired by the official Juneteenth flag)
  final nova = Path();
  for (var k = 0; k < 24; k++) {
    final r = k.isEven ? starR * 1.95 : starR * 1.28;
    final a = t * 0.18 + k * (math.pi / 12.0);
    final px = cx + math.cos(a) * r;
    final py = cy + math.sin(a) * r;
    if (k == 0) {
      nova.moveTo(px, py);
    } else {
      nova.lineTo(px, py);
    }
  }
  nova.close();
  strokePaint
    ..color = const Color(0xFFFACC15)
        .withValues(alpha: (0.48 * pulse * opacityScale).clamp(0.0, 1.0))
    ..strokeWidth = compactStrip ? 0.9 : 1.3;
  canvas.drawPath(nova, strokePaint);

  fillPaint.color = const Color(0xFFFACC15)
      .withValues(alpha: (0.18 * pulse * opacityScale).clamp(0.0, 1.0));
  canvas.drawCircle(Offset(cx, cy), starR * 2.1, fillPaint);

  fillPaint.color =
      Colors.white.withValues(alpha: (0.92 * opacityScale).clamp(0.0, 1.0));
  _drawFivePointStar(canvas, Offset(cx, cy), starR, 0, fillPaint);

  // Subtle new-horizon curved arc across the lower band (non-compact)
  if (!compactStrip) {
    final horizon = Path()
      ..moveTo(0, size.height * 0.92)
      ..quadraticBezierTo(
          size.width * 0.5, size.height * 0.72, size.width, size.height * 0.92);
    strokePaint
      ..color = const Color(0xFFFACC15)
          .withValues(alpha: (0.18 * opacityScale).clamp(0.0, 1.0))
      ..strokeWidth = 1.2;
    canvas.drawPath(horizon, strokePaint);
  }

  // B) Rising red/gold/emerald celebration sparks & mini 5-point stars
  final sparkCount = math.max(8, count);
  for (var i = 0; i < sparkCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 41 + 11);
    final seedY = _hash(i * 67 + 19);
    final phase = _hash(i * 83 + 5) * math.pi * 2.0;
    final speed = (compactStrip ? 0.13 : 0.052) * (0.62 + depth * 0.65);
    final yNorm = 1.0 - ((seedY + t * speed) % 1.0);
    final sway = math.sin(t * 0.9 + phase) * (compactStrip ? 8.0 : 15.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final fade =
        (yNorm / 0.16).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.22).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;

    final col = palette[i % palette.length];
    final alpha = ((0.38 + depth * 0.44) * fade * opacityScale).clamp(0.0, 1.0);
    fillPaint.color = col.withValues(alpha: alpha);
    if (i % 3 == 0) {
      _drawFivePointStar(canvas, Offset(x, y),
          (compactStrip ? 2.4 : 3.6) + depth * 1.4, t * 0.5 + phase, fillPaint);
    } else {
      canvas.drawCircle(
          Offset(x, y), (compactStrip ? 1.4 : 2.1) + depth * 1.4, fillPaint);
    }
  }
}

// ============================================================================
// 17. EASTER (Astronomical Easter Weekend · US) — Decorated pastel Easter eggs
//     with zigzag stripes & polka dots + tiny spring wildflowers
// ============================================================================
void _paintEasterScene(
  Canvas canvas,
  Size size,
  double t,
  int count,
  double opacityScale, {
  required bool compactStrip,
}) {
  final fillPaint = Paint()..style = PaintingStyle.fill;
  final strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  const eggColors = <Color>[
    Color(0xFFC4B5FD), // Pastel lavender
    Color(0xFF99F6E4), // Mint aqua
    Color(0xFFFECDD3), // Blossom pink
    Color(0xFFFDE68A), // Buttercup yellow
    Color(0xFFBAE6FD), // Sky pastel
  ];
  const accentColors = <Color>[
    Color(0xFF7C3AED),
    Color(0xFF0D9488),
    Color(0xFFE11D48),
    Color(0xFFD97706),
    Color(0xFF0284C7),
  ];

  // A) Gently bobbing decorated Easter eggs (true egg profile + zigzag / dots)
  final eggCount = compactStrip ? 4 : math.max(7, count ~/ 3);
  for (var i = 0; i < eggCount; i++) {
    final depth = (i % 3) / 2.0;
    final seedX = _hash(i * 43 + 7);
    final seedY = _hash(i * 59 + 17);
    final phase = _hash(i * 79 + 11) * math.pi * 2.0;

    final speed = (compactStrip ? 0.085 : 0.034) * (0.62 + depth * 0.55);
    final yNorm = 1.0 - ((seedY + t * speed) % 1.0);
    final sway = math.sin(t * 0.85 + phase) * (compactStrip ? 9.0 : 16.0);
    final x = ((seedX * size.width) + sway + size.width) % size.width;
    final y = yNorm * size.height;

    final fade =
        (yNorm / 0.16).clamp(0.0, 1.0) * ((1.0 - yNorm) / 0.22).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;

    final alpha = ((0.42 + depth * 0.42) * fade * opacityScale).clamp(0.0, 1.0);
    final rx = (compactStrip ? 4.2 : 6.2) + depth * (compactStrip ? 1.5 : 2.8);
    final ry = rx * 1.32;
    final tilt = math.sin(t * 1.1 + phase) * 0.26;
    final baseCol = eggColors[i % eggColors.length];
    final stripeCol = accentColors[i % accentColors.length];

    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(tilt);

    // Authentic tapered egg contour (narrower at top, rounder at bottom)
    final egg = Path()
      ..moveTo(0, -ry)
      ..cubicTo(
          rx * 0.88, -ry * 0.82, rx * 1.06, ry * 0.18, rx * 0.82, ry * 0.72)
      ..cubicTo(
          rx * 0.52, ry * 1.08, -rx * 0.52, ry * 1.08, -rx * 0.82, ry * 0.72)
      ..cubicTo(-rx * 1.06, ry * 0.18, -rx * 0.88, -ry * 0.82, 0, -ry)
      ..close();

    fillPaint.color = baseCol.withValues(alpha: alpha * 0.86);
    canvas.drawPath(egg, fillPaint);

    // Decorative zigzag band or polka dots clipped neatly inside the egg
    canvas.save();
    canvas.clipPath(egg);
    if (i.isEven) {
      final zig = Path()..moveTo(-rx * 1.1, 0);
      for (var z = -3; z <= 3; z++) {
        zig.lineTo(z * (rx * 0.36), z.isEven ? -ry * 0.14 : ry * 0.14);
      }
      strokePaint
        ..color = stripeCol.withValues(alpha: (alpha * 0.78).clamp(0.0, 1.0))
        ..strokeWidth = compactStrip ? 0.9 : 1.25;
      canvas.drawPath(zig, strokePaint);
    } else {
      fillPaint.color =
          stripeCol.withValues(alpha: (alpha * 0.70).clamp(0.0, 1.0));
      canvas.drawCircle(Offset(-rx * 0.35, -ry * 0.12), rx * 0.16, fillPaint);
      canvas.drawCircle(Offset(rx * 0.35, -ry * 0.12), rx * 0.16, fillPaint);
      canvas.drawCircle(Offset(0, ry * 0.30), rx * 0.18, fillPaint);
    }
    canvas.restore();
    canvas.restore();
  }

  // B) Tiny spring 5-petal wildflowers drifting around the eggs
  final flowerCount = compactStrip ? 4 : 8;
  for (var f = 0; f < flowerCount; f++) {
    final fx = _hash(f * 37 + 19) * size.width;
    final fy = ((_hash(f * 53 + 3) + t * 0.03) % 1.0) * size.height;
    final fade = (fy / (size.height * 0.18)).clamp(0.0, 1.0) *
        ((size.height - fy) / (size.height * 0.24)).clamp(0.0, 1.0);
    if (fade <= 0.02) continue;
    final r = compactStrip ? 2.6 : 3.8;
    fillPaint.color = Colors.white
        .withValues(alpha: (0.58 * fade * opacityScale).clamp(0.0, 1.0));
    for (var p = 0; p < 5; p++) {
      final a = t * 0.4 + p * (math.pi * 2.0 / 5.0);
      canvas.drawCircle(
          Offset(fx + math.cos(a) * r * 0.65, fy + math.sin(a) * r * 0.65),
          r * 0.42,
          fillPaint);
    }
    fillPaint.color = const Color(0xFFFACC15)
        .withValues(alpha: (0.85 * fade * opacityScale).clamp(0.0, 1.0));
    canvas.drawCircle(Offset(fx, fy), r * 0.35, fillPaint);
  }
}

double _hash(int n) {
  final x = math.sin(n * 12.9898 + 78.233) * 43758.5453;
  return x - x.floorToDouble();
}
