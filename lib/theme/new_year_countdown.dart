import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../services/app_remote_config_service.dart';

/// Synthetic [NewYearCitySpec.id] used for the device's resolved IANA zone.
const String kUserTimeZoneSpecId = 'user_zone';

/// Default showcase city displayed in the New Year countdown banner before any
/// manual selection (or when stored selection is missing/invalid).
const String kDefaultNewYearShowcaseCityId = 'mexico_city';

/// SharedPreferences key persisting the user's manually selected showcase city.
const String kNewYearSelectedCityPrefsKey = 'inutix_tv_new_year_selected_city_v1';

/// Origin of the resolved device timezone used by [DeviceTimeZoneResolver].
enum DeviceTimeZoneSource {
  device,
  cache,
  countryFallback,
  utcFallback,
}

/// Formats a UTC [offset] as a compact human-readable tag (e.g. `UTC-6`,
/// `UTC+9`, `UTC+5:30`, `UTC+0`).
String formatUtcOffset(Duration offset) {
  final totalMinutes = offset.inMinutes;
  final sign = totalMinutes < 0 ? '-' : '+';
  final absMinutes = totalMinutes.abs();
  final hours = absMinutes ~/ 60;
  final minutes = absMinutes % 60;
  if (minutes == 0) return 'UTC$sign$hours';
  return 'UTC$sign$hours:${minutes.toString().padLeft(2, '0')}';
}

/// Resolved timezone snapshot for the user's device, backed by the IANA
/// database in `package:timezone`.
@immutable
class ResolvedDeviceTimeZone {
  const ResolvedDeviceTimeZone({
    required this.ianaId,
    required this.source,
    required this.spec,
  });

  final String ianaId;
  final DeviceTimeZoneSource source;
  final NewYearCitySpec spec;

  /// Real DST-aware UTC offset active in [ianaId] at instant [utc].
  Duration offsetAt(DateTime utc) => spec.resolveOffsetUtc(utc.toUtc());
}

/// Resolves the device's real IANA timezone using `flutter_timezone` +
/// `package:timezone` (DST-accurate across all regions), caching the last
/// valid identifier in [SharedPreferences] for instant cold starts.
///
/// Fallback chain:
/// 1. OS-reported IANA timezone (`FlutterTimezone.getLocalTimezone()`).
/// 2. Last cached valid IANA id from [SharedPreferences].
/// 3. Representative IANA timezone for [countryCode] (via caller / locale).
/// 4. `UTC`.
class DeviceTimeZoneResolver with ChangeNotifier {
  DeviceTimeZoneResolver({
    Future<String> Function()? localTimezoneFetcher,
    Future<SharedPreferences> Function()? prefsLoader,
    String Function()? countryCodeProvider,
  })  : _localTimezoneFetcher = localTimezoneFetcher,
        _prefsLoader = prefsLoader,
        _countryCodeProvider = countryCodeProvider;

  static const String cacheKey = 'inutix_tv_device_timezone_iana_v1';

  /// Representative IANA timezones used only when OS lookup and cache fail.
  static const Map<String, String> countryFallbackTimeZones = <String, String>{
    'MX': 'America/Mexico_City',
    'US': 'America/New_York',
    'CA': 'America/Toronto',
    'CO': 'America/Bogota',
    'AR': 'America/Argentina/Buenos_Aires',
    'CL': 'America/Santiago',
    'PE': 'America/Lima',
    'BR': 'America/Sao_Paulo',
    'EC': 'America/Guayaquil',
    'VE': 'America/Caracas',
    'UY': 'America/Montevideo',
    'PY': 'America/Asuncion',
    'BO': 'America/La_Paz',
    'DO': 'America/Santo_Domingo',
    'PR': 'America/Puerto_Rico',
    'GT': 'America/Guatemala',
    'SV': 'America/El_Salvador',
    'HN': 'America/Tegucigalpa',
    'NI': 'America/Managua',
    'CR': 'America/Costa_Rica',
    'PA': 'America/Panama',
    'ES': 'Europe/Madrid',
    'GB': 'Europe/London',
    'IE': 'Europe/Dublin',
    'FR': 'Europe/Paris',
    'DE': 'Europe/Berlin',
    'IT': 'Europe/Rome',
    'AU': 'Australia/Sydney',
    'NZ': 'Pacific/Auckland',
    'JP': 'Asia/Tokyo',
  };

  static final DeviceTimeZoneResolver instance = DeviceTimeZoneResolver();

  static bool _tzInitialized = false;

  final Future<String> Function()? _localTimezoneFetcher;
  final Future<SharedPreferences> Function()? _prefsLoader;
  final String Function()? _countryCodeProvider;

  ResolvedDeviceTimeZone? _current;

  ResolvedDeviceTimeZone? get currentOrNull => _current;

  /// Ensures `package:timezone`'s IANA database is loaded once per isolate.
  static void ensureTimeZonesInitialized() {
    if (_tzInitialized) return;
    tz_data.initializeTimeZones();
    _tzInitialized = true;
  }

  /// Resolves and caches the device timezone asynchronously.
  ///
  /// Safe in widget tests and unsupported platforms: never throws.
  Future<ResolvedDeviceTimeZone> initialize({String? countryCodeOverride}) async {
    ensureTimeZonesInitialized();
    final cc = _normalizeCountryCode(countryCodeOverride);

    String? cachedId;
    SharedPreferences? prefs;
    try {
      prefs = await (_prefsLoader ?? SharedPreferences.getInstance)();
      cachedId = prefs.getString(cacheKey)?.trim();
      if (_isValidIanaId(cachedId)) {
        _current = _buildResolved(
          cachedId!,
          source: DeviceTimeZoneSource.cache,
          countryCode: cc,
        );
        notifyListeners();
      }
    } catch (_) {
      // Ignore storage errors (e.g. headless tests without mock prefs).
    }

    try {
      final fetched =
          (await (_localTimezoneFetcher ?? _defaultLocalTimezoneFetcher)())
              .trim();
      if (_isValidIanaId(fetched)) {
        final resolved = _buildResolved(
          fetched,
          source: DeviceTimeZoneSource.device,
          countryCode: cc,
        );
        _current = resolved;
        notifyListeners();
        if (prefs != null && cachedId != fetched) {
          try {
            await prefs.setString(cacheKey, fetched);
          } catch (_) {
            // Non-fatal: keep resolved value in memory.
          }
        }
        return resolved;
      }
    } catch (_) {
      // Fall through to cache / country fallback / UTC.
    }

    if (_current != null) return _current!;
    final fallback = resolveFallback(countryCode: cc);
    _current = fallback;
    notifyListeners();
    return fallback;
  }

  /// Returns the in-memory resolved zone, or falls back immediately by
  /// [countryCode] (and finally `UTC`) without waiting on platform channels.
  ResolvedDeviceTimeZone currentOrFallback({String? countryCode}) {
    if (_current != null) return _current!;
    return resolveFallback(countryCode: countryCode);
  }

  /// Resolves an explicit IANA timezone [ianaId], falling back to the
  /// representative city for [countryCode] and then `UTC` if invalid.
  ResolvedDeviceTimeZone resolveByIanaId(
    String? ianaId, {
    String? countryCode,
    DeviceTimeZoneSource matchSource = DeviceTimeZoneSource.device,
  }) {
    ensureTimeZonesInitialized();
    final trimmed = ianaId?.trim();
    if (_isValidIanaId(trimmed)) {
      return _buildResolved(
        trimmed!,
        source: matchSource,
        countryCode: _normalizeCountryCode(countryCode),
      );
    }
    return resolveFallback(countryCode: countryCode);
  }

  /// Resolves the representative IANA timezone for [countryCode], or `UTC`.
  ResolvedDeviceTimeZone resolveFallback({String? countryCode}) {
    ensureTimeZonesInitialized();
    final cc = _normalizeCountryCode(countryCode);
    final mapped = countryFallbackTimeZones[cc];
    if (_isValidIanaId(mapped)) {
      return _buildResolved(
        mapped!,
        source: DeviceTimeZoneSource.countryFallback,
        countryCode: cc,
      );
    }
    return _buildResolved(
      'UTC',
      source: DeviceTimeZoneSource.utcFallback,
      countryCode: cc,
    );
  }

  @visibleForTesting
  void setForTesting(ResolvedDeviceTimeZone? resolved) {
    _current = resolved;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTesting() {
    _current = null;
  }

  static Future<String> _defaultLocalTimezoneFetcher() async {
    final info = await FlutterTimezone.getLocalTimezone();
    return info.identifier;
  }

  static bool _isValidIanaId(String? ianaId) {
    if (ianaId == null || ianaId.isEmpty) return false;
    if (ianaId == 'UTC') return true;
    return tz.timeZoneDatabase.locations.containsKey(ianaId);
  }

  String _normalizeCountryCode(String? override) {
    final raw = override ?? _countryCodeProvider?.call() ?? '';
    return raw.trim().toUpperCase();
  }

  static ResolvedDeviceTimeZone _buildResolved(
    String ianaId, {
    required DeviceTimeZoneSource source,
    required String countryCode,
  }) {
    final shortLabel = ianaId.split('/').last.replaceAll('_', ' ');
    final Duration Function(DateTime utc) resolveOffsetUtc;
    if (ianaId == 'UTC') {
      resolveOffsetUtc = (_) => Duration.zero;
    } else {
      final location = tz.getLocation(ianaId);
      resolveOffsetUtc = (DateTime utc) =>
          tz.TZDateTime.from(utc.toUtc(), location).timeZoneOffset;
    }
    final spec = NewYearCitySpec(
      id: kUserTimeZoneSpecId,
      nameEs: ianaId,
      nameEn: ianaId,
      shortLabel: shortLabel,
      countryCode: countryCode,
      flagEmoji: '🌐',
      resolveOffsetUtc: resolveOffsetUtc,
    );
    return ResolvedDeviceTimeZone(
      ianaId: ianaId,
      source: source,
      spec: spec,
    );
  }
}

/// DST-aware specification for a global city featured in the Inutix New Year
/// countdown.
@immutable
class NewYearCitySpec {
  const NewYearCitySpec({
    required this.id,
    required this.nameEs,
    required this.nameEn,
    required this.shortLabel,
    required this.countryCode,
    required this.flagEmoji,
    required this.resolveOffsetUtc,
  });

  final String id;
  final String nameEs;
  final String nameEn;
  final String shortLabel;
  final String countryCode;
  final String flagEmoji;

  /// Returns the UTC offset active in this city at instant [utc].
  final Duration Function(DateTime utc) resolveOffsetUtc;

  String localizedName({required bool spanish}) => spanish ? nameEs : nameEn;
}

/// Live countdown snapshot for a single [NewYearCitySpec] at [nowUtc].
@immutable
class NewYearCityCountdown {
  const NewYearCityCountdown({
    required this.spec,
    required this.targetYear,
    required this.targetUtc,
    required this.localNow,
    required this.remaining,
  });

  final NewYearCitySpec spec;
  final int targetYear;
  final DateTime targetUtc;
  final DateTime localNow;
  final Duration remaining;

  /// Total visibility duration for the Home New Year countdown banner in a
  /// single zone: Dec 31 12:00 local → Jan 1 12:00 local (24h total).
  static const Duration countdownWindow = Duration(hours: 24);

  /// Lead time before Jan 1 00:00 local when the countdown becomes visible
  /// (Dec 31 12:00 local → Jan 1 00:00 local = 12h).
  static const Duration countdownLeadBeforeMidnight = Duration(hours: 12);

  /// Total celebration duration activating fireworks + confetti centered on
  /// local midnight: Dec 31 12:00 local → Jan 1 12:00 local (24h total).
  static const Duration celebrationWindow = Duration(hours: 24);

  /// Lead time before Jan 1 00:00 local when fireworks activate
  /// (Dec 31 12:00 local → Jan 1 00:00 local = 12h).
  static const Duration celebrationLeadBeforeMidnight = Duration(hours: 12);

  /// Post-midnight tail on Jan 1 until 12:00 local (noon), shared by both the
  /// banner celebration view and the fireworks animation.
  static const Duration celebrationTailAfterMidnight = Duration(hours: 12);

  int get days => remaining.inDays;
  int get hours => remaining.inHours.remainder(24);
  int get minutes => remaining.inMinutes.remainder(60);
  int get seconds => remaining.inSeconds.remainder(60);

  bool _isInPostMidnightWindow(Duration tail) {
    if (tail <= Duration.zero) return false;
    if (remaining > -tail && remaining <= Duration.zero) {
      return true;
    }
    return localNow.month == DateTime.january &&
        localNow.day == 1 &&
        localNow.hour < tail.inHours;
  }

  /// Evaluates countdown banner visibility against [cfg] (`countdownLeadHours`
  /// before local midnight through `countdownTailHours` after midnight).
  bool isCountdownVisibleFor(SeasonalRemoteConfig cfg) {
    if (!cfg.enabled) return false;
    final lead = cfg.countdownLeadDuration;
    final tail = cfg.countdownTailDuration;
    return _isInPostMidnightWindow(tail) ||
        (lead > Duration.zero &&
            remaining > Duration.zero &&
            remaining <= lead);
  }

  /// Evaluates fireworks activation against [cfg] (`fireworksLeadHours` before
  /// local midnight through `fireworksTailHours` after midnight).
  bool isFireworksActiveFor(SeasonalRemoteConfig cfg) {
    if (!cfg.enabled) return false;
    final lead = cfg.fireworksLeadDuration;
    final tail = cfg.fireworksTailDuration;
    return _isInPostMidnightWindow(tail) ||
        (lead > Duration.zero &&
            remaining > Duration.zero &&
            remaining <= lead);
  }

  /// True while inside the configured countdown window (default: Dec 31 12:00
  /// local → Jan 1 12:00 local).
  bool get isCountdownVisible =>
      isCountdownVisibleFor(AppRemoteConfigService.instance.seasonal);

  /// True while inside the configured fireworks window (default:
  /// `fireworksLeadHours = 0`, `fireworksTailHours = 12` → Jan 1 00:00–12:00
  /// local, editable in real time via `/v1/app/config`).
  bool get isFireworksActive =>
      isFireworksActiveFor(AppRemoteConfigService.instance.seasonal);

  /// True once local wall-clock time in this city has already entered [year].
  bool hasPassedIntoYear(int year) => localNow.year >= year;
}

/// Aggregated New Year countdown board across all featured global cities.
@immutable
class NewYearCountdownBoard {
  const NewYearCountdownBoard({
    required this.nowUtc,
    required this.referenceNewYear,
    required this.cities,
    required this.orderedSpecs,
    this.userZone,
  });

  final DateTime nowUtc;
  final int referenceNewYear;

  /// Optional countdown snapshot for the user's resolved device timezone.
  final NewYearCityCountdown? userZone;

  /// Cities sorted by ascending [NewYearCityCountdown.remaining].
  final List<NewYearCityCountdown> cities;

  /// Original east-to-west showcase order (useful for stable chip rows).
  final List<NewYearCityCountdown> orderedSpecs;

  /// The very next city to reach New Year's midnight.
  NewYearCityCountdown get featuredCity => cities.first;

  /// All cities currently inside the noon-to-noon fireworks + confetti window
  /// (Dec 31 12:00 → Jan 1 12:00 local).
  List<NewYearCityCountdown> get celebrationCities =>
      cities.where((c) => c.isFireworksActive).toList(growable: false);

  /// All cities that have already entered [referenceNewYear].
  List<NewYearCityCountdown> get passedCities => cities
      .where((c) => c.hasPassedIntoYear(referenceNewYear))
      .toList(growable: false);

  /// True strictly when the user's own zone is inside the noon-to-noon
  /// countdown window (Dec 31 12:00 → Jan 1 12:00 local).
  bool get hasVisibleCountdown => userZone?.isCountdownVisible ?? false;

  /// True strictly when the user's own zone is inside the noon-to-noon
  /// fireworks celebration window (Dec 31 12:00 → Jan 1 12:00 local).
  bool get hasActiveFireworks => userZone?.isFireworksActive ?? false;

  NewYearCityCountdown? byId(String cityId) {
    if (userZone?.spec.id == cityId) return userZone;
    for (final item in cities) {
      if (item.spec.id == cityId) return item;
    }
    return null;
  }

  /// Computes the board for instant [now] (local or UTC).
  factory NewYearCountdownBoard.compute(
    DateTime now, {
    NewYearCitySpec? userZoneSpec,
  }) {
    final nowUtc = now.toUtc();
    final effectiveUserSpec =
        userZoneSpec ?? DeviceTimeZoneResolver.instance.currentOrNull?.spec;
    final userSnapshot = effectiveUserSpec != null
        ? resolveCityCountdown(spec: effectiveUserSpec, nowUtc: nowUtc)
        : null;
    final snapshots = kNewYearCities
        .map((spec) => resolveCityCountdown(spec: spec, nowUtc: nowUtc))
        .toList(growable: false);

    final referenceNewYear =
        nowUtc.month == DateTime.december ? nowUtc.year + 1 : nowUtc.year;

    final byRemaining = List<NewYearCityCountdown>.from(snapshots)
      ..sort((a, b) => a.remaining.compareTo(b.remaining));

    return NewYearCountdownBoard(
      nowUtc: nowUtc,
      referenceNewYear: referenceNewYear,
      userZone: userSnapshot,
      cities: List<NewYearCityCountdown>.unmodifiable(byRemaining),
      orderedSpecs: List<NewYearCityCountdown>.unmodifiable(snapshots),
    );
  }
}

/// Resolves the next New Year countdown snapshot for [spec] at [nowUtc].
NewYearCityCountdown resolveCityCountdown({
  required NewYearCitySpec spec,
  required DateTime nowUtc,
}) {
  final utc = nowUtc.toUtc();
  final currentOffset = spec.resolveOffsetUtc(utc);
  final localNow = utc.add(currentOffset);
  final targetYear = localNow.year + 1;

  final naiveMidnightAsUtc = DateTime.utc(targetYear, 1, 1);
  final approxTargetUtc = naiveMidnightAsUtc.subtract(currentOffset);
  final targetOffset = spec.resolveOffsetUtc(approxTargetUtc);
  var targetUtc = naiveMidnightAsUtc.subtract(targetOffset);

  if (!targetUtc.isAfter(utc)) {
    final nextYear = targetYear + 1;
    final nextNaive = DateTime.utc(nextYear, 1, 1);
    final nextOffset = spec.resolveOffsetUtc(nextNaive.subtract(targetOffset));
    targetUtc = nextNaive.subtract(nextOffset);
    return NewYearCityCountdown(
      spec: spec,
      targetYear: nextYear,
      targetUtc: targetUtc,
      localNow: localNow,
      remaining: targetUtc.difference(utc),
    );
  }

  return NewYearCityCountdown(
    spec: spec,
    targetYear: targetYear,
    targetUtc: targetUtc,
    localNow: localNow,
    remaining: targetUtc.difference(utc),
  );
}

int _nthWeekdayUtc(int year, int month, int weekday, int nth) {
  final first = DateTime.utc(year, month, 1);
  final offset = (weekday - first.weekday + 7) % 7;
  return 1 + offset + (nth - 1) * 7;
}

int _lastWeekdayUtc(int year, int month, int weekday) {
  final last = DateTime.utc(year, month + 1, 0);
  final offset = (last.weekday - weekday + 7) % 7;
  return last.day - offset;
}

Duration Function(DateTime) _fixedOffset(int hours) =>
    (_) => Duration(hours: hours);

Duration Function(DateTime) _usOffset({
  required int standardHours,
  required int daylightHours,
}) {
  return (DateTime utc) {
    final y = utc.year;
    final startUtc = DateTime.utc(
      y,
      3,
      _nthWeekdayUtc(y, 3, DateTime.sunday, 2),
      2 - standardHours,
    );
    final endUtc = DateTime.utc(
      y,
      11,
      _nthWeekdayUtc(y, 11, DateTime.sunday, 1),
      2 - daylightHours,
    );
    final isDst = !utc.isBefore(startUtc) && utc.isBefore(endUtc);
    return Duration(hours: isDst ? daylightHours : standardHours);
  };
}

Duration Function(DateTime) _euOffset({
  required int standardHours,
  required int daylightHours,
}) {
  return (DateTime utc) {
    final y = utc.year;
    final startUtc = DateTime.utc(
      y,
      3,
      _lastWeekdayUtc(y, 3, DateTime.sunday),
      1,
    );
    final endUtc = DateTime.utc(
      y,
      10,
      _lastWeekdayUtc(y, 10, DateTime.sunday),
      1,
    );
    final isDst = !utc.isBefore(startUtc) && utc.isBefore(endUtc);
    return Duration(hours: isDst ? daylightHours : standardHours);
  };
}

Duration _sydneyOffset(DateTime utc) {
  final y = utc.year;
  final endDstUtc = DateTime.utc(
    y,
    4,
    _nthWeekdayUtc(y, 4, DateTime.sunday, 1),
    3,
  ).subtract(const Duration(hours: 11));
  final startDstUtc = DateTime.utc(
    y,
    10,
    _nthWeekdayUtc(y, 10, DateTime.sunday, 1),
    2,
  ).subtract(const Duration(hours: 10));
  final isDst = utc.isBefore(endDstUtc) || !utc.isBefore(startDstUtc);
  return Duration(hours: isDst ? 11 : 10);
}

/// The 9 global cities featured in the New Year countdown, ordered east-to-west
/// in the exact sequence they cross midnight on January 1.
final List<NewYearCitySpec> kNewYearCities = List<NewYearCitySpec>.unmodifiable(
  <NewYearCitySpec>[
    const NewYearCitySpec(
      id: 'sydney',
      nameEs: 'Sídney',
      nameEn: 'Sydney',
      shortLabel: 'Sídney',
      countryCode: 'AU',
      flagEmoji: '🇦🇺',
      resolveOffsetUtc: _sydneyOffset,
    ),
    NewYearCitySpec(
      id: 'tokyo',
      nameEs: 'Tokio',
      nameEn: 'Tokyo',
      shortLabel: 'Tokio',
      countryCode: 'JP',
      flagEmoji: '🇯🇵',
      resolveOffsetUtc: _fixedOffset(9),
    ),
    NewYearCitySpec(
      id: 'madrid',
      nameEs: 'Madrid',
      nameEn: 'Madrid',
      shortLabel: 'Madrid',
      countryCode: 'ES',
      flagEmoji: '🇪🇸',
      resolveOffsetUtc: _euOffset(standardHours: 1, daylightHours: 2),
    ),
    NewYearCitySpec(
      id: 'london',
      nameEs: 'Londres',
      nameEn: 'London',
      shortLabel: 'Londres',
      countryCode: 'GB',
      flagEmoji: '🇬🇧',
      resolveOffsetUtc: _euOffset(standardHours: 0, daylightHours: 1),
    ),
    NewYearCitySpec(
      id: 'sao_paulo',
      nameEs: 'São Paulo',
      nameEn: 'São Paulo',
      shortLabel: 'São Paulo',
      countryCode: 'BR',
      flagEmoji: '🇧🇷',
      resolveOffsetUtc: _fixedOffset(-3),
    ),
    NewYearCitySpec(
      id: 'buenos_aires',
      nameEs: 'Buenos Aires',
      nameEn: 'Buenos Aires',
      shortLabel: 'Bs. Aires',
      countryCode: 'AR',
      flagEmoji: '🇦🇷',
      resolveOffsetUtc: _fixedOffset(-3),
    ),
    NewYearCitySpec(
      id: 'new_york',
      nameEs: 'Nueva York',
      nameEn: 'New York',
      shortLabel: 'NYC',
      countryCode: 'US',
      flagEmoji: '🇺🇸',
      resolveOffsetUtc: _usOffset(standardHours: -5, daylightHours: -4),
    ),
    NewYearCitySpec(
      id: 'mexico_city',
      nameEs: 'Ciudad de México',
      nameEn: 'Mexico City',
      shortLabel: 'CDMX',
      countryCode: 'MX',
      flagEmoji: '🇲🇽',
      resolveOffsetUtc: _fixedOffset(-6),
    ),
    NewYearCitySpec(
      id: 'los_angeles',
      nameEs: 'Los Ángeles',
      nameEn: 'Los Angeles',
      shortLabel: 'LA',
      countryCode: 'US',
      flagEmoji: '🇺🇸',
      resolveOffsetUtc: _usOffset(standardHours: -8, daylightHours: -7),
    ),
  ],
);
