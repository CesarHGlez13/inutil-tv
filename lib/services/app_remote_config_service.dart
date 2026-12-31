import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_auth_service.dart';
import 'network_config_service.dart';

/// Rango inclusivo mes-día (`MM-DD`, p. ej. `12-01` a `12-23`).
@immutable
class MonthDayRange {
  const MonthDayRange(this.start, this.end);

  final String start;
  final String end;

  static int? _toMmDdInt(String raw) {
    final parts = raw.trim().split('-');
    if (parts.length != 2) return null;
    final m = int.tryParse(parts[0]);
    final d = int.tryParse(parts[1]);
    if (m == null || d == null || m < 1 || m > 12 || d < 1 || d > 31) {
      return null;
    }
    return m * 100 + d;
  }

  /// Devuelve `true` si [date] cae dentro del rango inclusivo `[start, end]`,
  /// soportando rangos que cruzan fin de año (p. ej. `12-26` → `01-06`).
  bool contains(DateTime date) {
    final s = _toMmDdInt(start);
    final e = _toMmDdInt(end);
    if (s == null || e == null) return false;
    final v = date.month * 100 + date.day;
    if (s <= e) return v >= s && v <= e;
    return v >= s || v <= e;
  }

  static MonthDayRange? tryParsePair(Object? raw) {
    if (raw is List && raw.length >= 2) {
      final a = raw[0]?.toString().trim() ?? '';
      final b = raw[1]?.toString().trim() ?? '';
      if (_toMmDdInt(a) != null && _toMmDdInt(b) != null) {
        return MonthDayRange(a, b);
      }
    }
    if (raw is Map) {
      final a = (raw['start'] ?? raw['from'] ?? '').toString().trim();
      final b = (raw['end'] ?? raw['to'] ?? '').toString().trim();
      if (_toMmDdInt(a) != null && _toMmDdInt(b) != null) {
        return MonthDayRange(a, b);
      }
    }
    return null;
  }

  List<String> toJson() => <String>[start, end];

  @override
  bool operator ==(Object other) =>
      other is MonthDayRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);
}

/// Evento estacional personalizado editable en caliente desde `admin.inutix.com`.
@immutable
class SeasonalCustomEvent {
  const SeasonalCustomEvent({
    this.id = '',
    required this.theme,
    required this.range,
    this.countries = const <String>[],
    this.greetingEs = '',
    this.greetingEn = '',
    this.enabled = true,
  });

  final String id;
  final String theme;
  final MonthDayRange range;
  final List<String> countries;
  final String greetingEs;
  final String greetingEn;
  final bool enabled;

  bool matches(DateTime localDate, String countryCode) {
    if (!enabled) return false;
    if (!range.contains(localDate)) return false;
    if (countries.isEmpty) return true;
    final cc = countryCode.trim().toUpperCase();
    return countries.any((c) => c == '*' || c == cc);
  }

  static SeasonalCustomEvent? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final theme = (map['theme'] ?? '').toString().trim();
    if (theme.isEmpty) return null;
    final range = MonthDayRange.tryParsePair(map['range']) ??
        MonthDayRange.tryParsePair(map);
    if (range == null) return null;
    final rawCountries = map['countries'];
    final countries = <String>[];
    if (rawCountries is List) {
      for (final item in rawCountries) {
        final cc = item.toString().trim().toUpperCase();
        if (cc.isNotEmpty) countries.add(cc);
      }
    }
    return SeasonalCustomEvent(
      id: (map['id'] ?? '').toString().trim(),
      theme: theme,
      range: range,
      countries: List<String>.unmodifiable(countries),
      greetingEs: (map['greetingEs'] ?? map['greeting_es'] ?? '')
          .toString()
          .trim(),
      greetingEn: (map['greetingEn'] ?? map['greeting_en'] ?? '')
          .toString()
          .trim(),
      enabled: map['enabled'] != false,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (id.isNotEmpty) 'id': id,
        'theme': theme,
        'start': range.start,
        'end': range.end,
        if (countries.isNotEmpty) 'countries': countries,
        if (greetingEs.isNotEmpty) 'greetingEs': greetingEs,
        if (greetingEn.isNotEmpty) 'greetingEn': greetingEn,
        'enabled': enabled,
      };
}

/// Configuración remota de temporada (ventana de Año Nuevo, fuegos, rangos y
/// eventos editables desde `admin.inutix.com` sin OTA).
@immutable
class SeasonalRemoteConfig {
  const SeasonalRemoteConfig({
    this.enabled = true,
    this.defaultShowcaseCity = 'mexico_city',
    this.countdownLeadHours = 12,
    this.countdownTailHours = 12,
    this.fireworksLeadHours = 0,
    this.fireworksTailHours = 12,
    this.globalAmbientNewYearStartHour = 0,
    this.globalAmbientNewYearEndHour = 12,
    this.newYearGreetingDates = const <String>['01-01'],
    this.christmasLightRange = const MonthDayRange('12-01', '12-23'),
    this.christmasRange = const MonthDayRange('12-24', '12-25'),
    this.winterRanges = const <MonthDayRange>[
      MonthDayRange('12-26', '12-31'),
      MonthDayRange('01-01', '01-06'),
    ],
    this.disabledThemes = const <String>{},
    this.customEvents = const <SeasonalCustomEvent>[],
  });

  static const SeasonalRemoteConfig defaults = SeasonalRemoteConfig();

  final bool enabled;
  final String defaultShowcaseCity;
  final int countdownLeadHours;
  final int countdownTailHours;
  final int fireworksLeadHours;
  final int fireworksTailHours;
  final int globalAmbientNewYearStartHour;
  final int globalAmbientNewYearEndHour;
  final List<String> newYearGreetingDates;
  final MonthDayRange christmasLightRange;
  final MonthDayRange christmasRange;
  final List<MonthDayRange> winterRanges;
  final Set<String> disabledThemes;
  final List<SeasonalCustomEvent> customEvents;

  Duration get countdownLeadDuration => Duration(hours: countdownLeadHours);
  Duration get countdownTailDuration => Duration(hours: countdownTailHours);
  Duration get fireworksLeadDuration => Duration(hours: fireworksLeadHours);
  Duration get fireworksTailDuration => Duration(hours: fireworksTailHours);

  static String normalizeThemeKey(String raw) =>
      raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  bool isThemeDisabledName(String themeName) {
    if (disabledThemes.isEmpty) return false;
    final target = normalizeThemeKey(themeName);
    for (final item in disabledThemes) {
      if (normalizeThemeKey(item) == target) return true;
    }
    return false;
  }

  bool isNewYearGreetingDate(DateTime date) {
    final mm = date.month.toString().padLeft(2, '0');
    final dd = date.day.toString().padLeft(2, '0');
    final key = '$mm-$dd';
    return newYearGreetingDates.contains(key);
  }

  bool isInWinterRange(DateTime date) {
    for (final range in winterRanges) {
      if (range.contains(date)) return true;
    }
    return false;
  }

  factory SeasonalRemoteConfig.fromJson(Map<String, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return defaults;

    int readInt(String key, int fallback, int min, int max) {
      final v = raw[key];
      final parsed = v is num ? v.round() : int.tryParse(v?.toString() ?? '');
      if (parsed == null) return fallback;
      return parsed.clamp(min, max);
    }

    final cityRaw = (raw['defaultShowcaseCity'] ?? '').toString().trim();
    final greetingDates = <String>[];
    if (raw['newYearGreetingDates'] is List) {
      for (final item in raw['newYearGreetingDates'] as List) {
        final s = item.toString().trim();
        if (MonthDayRange._toMmDdInt(s) != null) {
          greetingDates.add(s);
        }
      }
    }

    final winterParsed = <MonthDayRange>[];
    if (raw['winterRanges'] is List) {
      for (final item in raw['winterRanges'] as List) {
        final parsed = MonthDayRange.tryParsePair(item);
        if (parsed != null) winterParsed.add(parsed);
      }
    }

    final disabledParsed = <String>{};
    if (raw['disabledThemes'] is List) {
      for (final item in raw['disabledThemes'] as List) {
        final s = item.toString().trim();
        if (s.isNotEmpty) disabledParsed.add(s);
      }
    }

    final customParsed = <SeasonalCustomEvent>[];
    if (raw['customEvents'] is List) {
      for (final item in raw['customEvents'] as List) {
        final evt = SeasonalCustomEvent.tryFromJson(item);
        if (evt != null) customParsed.add(evt);
      }
    }

    final startHour = readInt('globalAmbientNewYearStartHour', 0, 0, 23);
    final endHour = readInt('globalAmbientNewYearEndHour', 12, 0, 24);

    return SeasonalRemoteConfig(
      enabled: raw['enabled'] != false,
      defaultShowcaseCity:
          cityRaw.isNotEmpty ? cityRaw : defaults.defaultShowcaseCity,
      countdownLeadHours: readInt('countdownLeadHours', 12, 0, 72),
      countdownTailHours: readInt('countdownTailHours', 12, 0, 48),
      fireworksLeadHours: readInt('fireworksLeadHours', 0, 0, 72),
      fireworksTailHours: readInt('fireworksTailHours', 12, 0, 48),
      globalAmbientNewYearStartHour: startHour,
      globalAmbientNewYearEndHour: endHour < startHour ? startHour : endHour,
      newYearGreetingDates: raw.containsKey('newYearGreetingDates')
          ? List<String>.unmodifiable(greetingDates)
          : defaults.newYearGreetingDates,
      christmasLightRange:
          MonthDayRange.tryParsePair(raw['christmasLightRange']) ??
              defaults.christmasLightRange,
      christmasRange: MonthDayRange.tryParsePair(raw['christmasRange']) ??
          defaults.christmasRange,
      winterRanges: raw.containsKey('winterRanges')
          ? List<MonthDayRange>.unmodifiable(winterParsed)
          : defaults.winterRanges,
      disabledThemes: Set<String>.unmodifiable(disabledParsed),
      customEvents: List<SeasonalCustomEvent>.unmodifiable(customParsed),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'defaultShowcaseCity': defaultShowcaseCity,
        'countdownLeadHours': countdownLeadHours,
        'countdownTailHours': countdownTailHours,
        'fireworksLeadHours': fireworksLeadHours,
        'fireworksTailHours': fireworksTailHours,
        'globalAmbientNewYearStartHour': globalAmbientNewYearStartHour,
        'globalAmbientNewYearEndHour': globalAmbientNewYearEndHour,
        'newYearGreetingDates': newYearGreetingDates,
        'christmasLightRange': christmasLightRange.toJson(),
        'christmasRange': christmasRange.toJson(),
        'winterRanges': winterRanges.map((r) => r.toJson()).toList(),
        'disabledThemes': disabledThemes.toList(),
        'customEvents': customEvents.map((e) => e.toJson()).toList(),
      };
}

/// Modo de navegador para abrir Mercado Pago Checkout Pro en Android móvil.
enum AndroidCheckoutBrowserMode {
  chromeCustomTabs('chrome_custom_tabs'),
  inAppBrowser('in_app_browser'),
  externalBrowser('external_browser');

  const AndroidCheckoutBrowserMode(this.wireValue);
  final String wireValue;

  static AndroidCheckoutBrowserMode fromWire(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    return switch (normalized) {
      'external_browser' || 'external' =>
        AndroidCheckoutBrowserMode.externalBrowser,
      'in_app_browser' || 'custom_tabs' =>
        AndroidCheckoutBrowserMode.inAppBrowser,
      _ => AndroidCheckoutBrowserMode.chromeCustomTabs,
    };
  }
}

@immutable
class CheckoutRemoteConfig {
  const CheckoutRemoteConfig({
    this.androidBrowserMode = AndroidCheckoutBrowserMode.chromeCustomTabs,
  });

  static const CheckoutRemoteConfig defaults = CheckoutRemoteConfig();

  final AndroidCheckoutBrowserMode androidBrowserMode;

  factory CheckoutRemoteConfig.fromJson(Map<String, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return defaults;
    return CheckoutRemoteConfig(
      androidBrowserMode: AndroidCheckoutBrowserMode.fromWire(
        raw['androidBrowserMode']?.toString(),
      ),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'androidBrowserMode': androidBrowserMode.wireValue,
      };
}

@immutable
class FeatureFlagsRemoteConfig {
  const FeatureFlagsRemoteConfig({
    this.wrappedEnabled = true,
    this.liveRoomsEnabled = true,
    this.playerSeasonalOverlayEnabled = true,
  });

  static const FeatureFlagsRemoteConfig defaults = FeatureFlagsRemoteConfig();

  final bool wrappedEnabled;
  final bool liveRoomsEnabled;
  final bool playerSeasonalOverlayEnabled;

  factory FeatureFlagsRemoteConfig.fromJson(Map<String, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return defaults;
    return FeatureFlagsRemoteConfig(
      wrappedEnabled: raw['wrappedEnabled'] != false,
      liveRoomsEnabled: raw['liveRoomsEnabled'] != false,
      playerSeasonalOverlayEnabled:
          raw['playerSeasonalOverlayEnabled'] != false,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'wrappedEnabled': wrappedEnabled,
        'liveRoomsEnabled': liveRoomsEnabled,
        'playerSeasonalOverlayEnabled': playerSeasonalOverlayEnabled,
      };
}

/// Snapshot inmutable de `GET /v1/app/config?app=tv`.
@immutable
class AppRemoteConfig {
  const AppRemoteConfig({
    this.revision = 'defaults',
    this.ttlSeconds = 900,
    this.seasonal = SeasonalRemoteConfig.defaults,
    this.checkout = CheckoutRemoteConfig.defaults,
    this.featureFlags = FeatureFlagsRemoteConfig.defaults,
  });

  static const AppRemoteConfig defaults = AppRemoteConfig();

  final String revision;
  final int ttlSeconds;
  final SeasonalRemoteConfig seasonal;
  final CheckoutRemoteConfig checkout;
  final FeatureFlagsRemoteConfig featureFlags;

  factory AppRemoteConfig.fromJson(Map<String, dynamic> raw) {
    final ttlRaw = raw['ttlSeconds'];
    final ttlParsed =
        ttlRaw is num ? ttlRaw.round() : int.tryParse(ttlRaw?.toString() ?? '');
    final ttl = (ttlParsed ?? 900).clamp(60, 86400);
    final rev = (raw['revision'] ?? '').toString().trim();

    Map<String, dynamic>? asMap(Object? value) =>
        value is Map ? Map<String, dynamic>.from(value) : null;

    return AppRemoteConfig(
      revision: rev.isNotEmpty ? rev : defaults.revision,
      ttlSeconds: ttl,
      seasonal: SeasonalRemoteConfig.fromJson(asMap(raw['seasonal'])),
      checkout: CheckoutRemoteConfig.fromJson(asMap(raw['checkout'])),
      featureFlags:
          FeatureFlagsRemoteConfig.fromJson(asMap(raw['featureFlags'])),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'ok': true,
        'revision': revision,
        'ttlSeconds': ttlSeconds,
        'seasonal': seasonal.toJson(),
        'checkout': checkout.toJson(),
        'featureFlags': featureFlags.toJson(),
      };
}

/// Cliente resiliente de Remote Config (`GET /v1/app/config?app=tv`).
///
/// - Primaria: `https://api.inutix.com/v1/app/config?app=tv`
/// - Failover: `https://backup.inutix.com/v1/app/config?app=tv`
/// - ETag + `If-None-Match` (`304 Not Modified`), TTL de 900 s persistido en
///   `SharedPreferences`, timeout de 2.5 s y circuit breaker de 5 min reiniciado
///   en handoff de red (Wi-Fi ↔ 4G/5G).
class AppRemoteConfigService with ChangeNotifier {
  AppRemoteConfigService({
    http.Client? httpClient,
    Future<SharedPreferences> Function()? prefsProvider,
    Future<String?> Function()? idTokenProvider,
    DateTime Function()? clock,
    String primaryUrl = defaultPrimaryUrl,
    String backupUrl = defaultBackupUrl,
    bool registerNetworkResetter = false,
  })  : _httpClient = httpClient,
        _prefsProvider = prefsProvider ?? SharedPreferences.getInstance,
        _idTokenProvider = idTokenProvider ?? _defaultIdTokenProvider,
        _clock = clock ?? DateTime.now,
        _primaryUrl = primaryUrl,
        _backupUrl = backupUrl {
    if (registerNetworkResetter) {
      NetworkConfigService.instance.registerIpCacheInvalidator(
        'tv_app_remote_config_cb',
        resetCircuitBreaker,
      );
    }
  }

  static final AppRemoteConfigService instance = AppRemoteConfigService(
    registerNetworkResetter: true,
  );

  static const String defaultPrimaryUrl =
      'https://api.inutix.com/v1/app/config?app=tv';
  static const String defaultBackupUrl =
      'https://backup.inutix.com/v1/app/config?app=tv';

  static const String _prefsConfigKey = 'inutil_tv_app_remote_config_v1';
  static const String _prefsEtagKey = 'inutil_tv_app_remote_config_etag_v1';
  static const String _prefsFetchedMsKey =
      'inutil_tv_app_remote_config_fetched_ms_v1';

  static const Duration requestTimeout = Duration(milliseconds: 2500);
  static const Duration circuitCooldown = Duration(minutes: 5);
  static const int _failuresToTripCircuit = 2;

  final http.Client? _httpClient;
  final Future<SharedPreferences> Function() _prefsProvider;
  final Future<String?> Function() _idTokenProvider;
  final DateTime Function() _clock;
  final String _primaryUrl;
  final String _backupUrl;

  AppRemoteConfig _config = AppRemoteConfig.defaults;
  String? _etag;
  int _lastFetchedMs = 0;
  bool _loadedFromPrefs = false;
  Future<bool>? _inFlightRefresh;
  int _consecutiveFailures = 0;
  DateTime? _circuitOpenUntil;

  AppRemoteConfig get config => _config;
  SeasonalRemoteConfig get seasonal => _config.seasonal;
  CheckoutRemoteConfig get checkout => _config.checkout;
  FeatureFlagsRemoteConfig get featureFlags => _config.featureFlags;
  String? get etag => _etag;
  String get revision => _config.revision;

  static Future<String?> _defaultIdTokenProvider() async {
    final tok = InutilAuthService.instance.currentUser?.idToken.trim() ?? '';
    return tok.isEmpty ? null : tok;
  }

  bool get isCircuitOpen {
    final until = _circuitOpenUntil;
    if (until == null) return false;
    if (!_clock().isBefore(until)) {
      _circuitOpenUntil = null;
      _consecutiveFailures = 0;
      return false;
    }
    return true;
  }

  void resetCircuitBreaker() {
    _consecutiveFailures = 0;
    _circuitOpenUntil = null;
  }

  /// Carga caché persistido desde `SharedPreferences` (instantáneo) y luego
  /// refresca desde red si el TTL venció.
  Future<void> loadAndRefresh({bool force = false}) async {
    await loadFromCache();
    await refresh(force: force);
  }

  Future<void> loadFromCache() async {
    if (_loadedFromPrefs) return;
    _loadedFromPrefs = true;
    try {
      final prefs = await _prefsProvider();
      final raw = prefs.getString(_prefsConfigKey);
      _etag = prefs.getString(_prefsEtagKey)?.trim();
      if (_etag != null && _etag!.isEmpty) _etag = null;
      _lastFetchedMs = prefs.getInt(_prefsFetchedMsKey) ?? 0;
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _config = AppRemoteConfig.fromJson(decoded);
          notifyListeners();
        }
      }
    } catch (_) {
      // Nunca bloquear arranque si hay datos corruptos en disco.
    }
  }

  bool _isCacheFresh() {
    if (_lastFetchedMs <= 0) return false;
    final ageMs = _clock().millisecondsSinceEpoch - _lastFetchedMs;
    return ageMs >= 0 && ageMs < (_config.ttlSeconds * 1000);
  }

  /// Refresca desde `api.inutix.com` con failover a `backup.inutix.com`.
  ///
  /// Devuelve `true` si obtuvo `200` o `304 Not Modified`; `false` si se
  /// omitió por TTL/circuit breaker o fallaron ambos nodos.
  Future<bool> refresh({bool force = false}) {
    final existing = _inFlightRefresh;
    if (existing != null) return existing;
    final fut = _doRefresh(force: force);
    _inFlightRefresh = fut;
    fut.whenComplete(() {
      if (identical(_inFlightRefresh, fut)) _inFlightRefresh = null;
    });
    return fut;
  }

  Future<bool> _doRefresh({required bool force}) async {
    if (!force && _isCacheFresh()) return false;
    if (!force && isCircuitOpen) return false;

    String? token;
    try {
      token = (await _idTokenProvider())?.trim();
    } catch (_) {}

    final headers = <String, String>{
      'Accept': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      if (_etag != null && _etag!.isNotEmpty) 'If-None-Match': _etag!,
    };

    final endpoints = <({String label, String url})>[
      (label: 'primary', url: _primaryUrl),
      (label: 'backup', url: _backupUrl),
    ];

    final client = _httpClient ?? http.Client();
    final ownsClient = _httpClient == null;
    try {
      for (final endpoint in endpoints) {
        try {
          final resp = await client
              .get(Uri.parse(endpoint.url), headers: headers)
              .timeout(requestTimeout);

          if (resp.statusCode == 304) {
            _consecutiveFailures = 0;
            _circuitOpenUntil = null;
            final newEtag = resp.headers['etag']?.trim();
            if (newEtag != null && newEtag.isNotEmpty) _etag = newEtag;
            _lastFetchedMs = _clock().millisecondsSinceEpoch;
            await _persistTimestampAndEtag();
            debugPrint(
              '[AppRemoteConfig] 304 Not Modified rev=${_config.revision} (${endpoint.label})',
            );
            return true;
          }

          if (resp.statusCode == 200) {
            final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
            if (decoded is Map<String, dynamic> && decoded['ok'] != false) {
              final next = AppRemoteConfig.fromJson(decoded);
              final newEtag = resp.headers['etag']?.trim();
              _config = next;
              if (newEtag != null && newEtag.isNotEmpty) _etag = newEtag;
              _lastFetchedMs = _clock().millisecondsSinceEpoch;
              _consecutiveFailures = 0;
              _circuitOpenUntil = null;
              await _persistFull(next);
              notifyListeners();
              debugPrint(
                '[AppRemoteConfig] loaded rev=${next.revision} '
                'ttl=${next.ttlSeconds}s '
                'fireworksLead=${next.seasonal.fireworksLeadHours}h '
                'browserMode=${next.checkout.androidBrowserMode.wireValue} '
                '(${endpoint.label})',
              );
              return true;
            }
          }
        } catch (_) {
          // Intentar siguiente nodo (backup.inutix.com).
        }
      }

      _consecutiveFailures++;
      if (_consecutiveFailures >= _failuresToTripCircuit) {
        _circuitOpenUntil = _clock().add(circuitCooldown);
      }
      return false;
    } finally {
      if (ownsClient) client.close();
    }
  }

  Future<void> _persistFull(AppRemoteConfig cfg) async {
    try {
      final prefs = await _prefsProvider();
      await prefs.setString(_prefsConfigKey, jsonEncode(cfg.toJson()));
      if (_etag != null && _etag!.isNotEmpty) {
        await prefs.setString(_prefsEtagKey, _etag!);
      }
      await prefs.setInt(_prefsFetchedMsKey, _lastFetchedMs);
    } catch (_) {}
  }

  Future<void> _persistTimestampAndEtag() async {
    try {
      final prefs = await _prefsProvider();
      if (_etag != null && _etag!.isNotEmpty) {
        await prefs.setString(_prefsEtagKey, _etag!);
      }
      await prefs.setInt(_prefsFetchedMsKey, _lastFetchedMs);
    } catch (_) {}
  }

  @visibleForTesting
  void setConfigForTesting(AppRemoteConfig config, {String? etag}) {
    _config = config;
    if (etag != null) _etag = etag;
    _loadedFromPrefs = true;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTesting() {
    _config = AppRemoteConfig.defaults;
    _etag = null;
    _lastFetchedMs = 0;
    _loadedFromPrefs = false;
    _inFlightRefresh = null;
    _consecutiveFailures = 0;
    _circuitOpenUntil = null;
    notifyListeners();
  }
}
