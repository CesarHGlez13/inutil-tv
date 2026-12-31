import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'firebase_auth_service.dart';
import 'firebase_config.dart';
import 'inutix_tv_catalog_cache_client.dart';
import 'network_config_service.dart';
import 'series_health_service.dart';
import 'stream_validator.dart';

/// Respuesta cruda HTTP GET usada por [RemoteProvidersConfig] para pruebas
/// deterministas de `GET /v1/tv/resolver-config` (`200`, `304`, failover).
@immutable
class TvResolverConfigHttpResponse {
  const TvResolverConfigHttpResponse({
    required this.statusCode,
    this.body = '',
    this.etag,
  });

  final int statusCode;
  final String body;
  final String? etag;
}

typedef TvResolverConfigHttpGet = Future<TvResolverConfigHttpResponse> Function(
  Uri uri,
  Map<String, String> headers,
  Duration timeout,
);

/// Estado remoto individual de un proveedor VOD/Anime en `GET /v1/tv/resolver-config`.
@immutable
class TvRemoteProviderConfig {
  const TvRemoteProviderConfig({
    this.enabled = true,
    this.availability = 'stable',
    this.mirrors = const <String>[],
    this.referer = '',
    this.cdnImageBase = '',
    this.searchTimeoutMs,
    this.resolveTimeoutMs,
  });

  final bool enabled;
  final String availability; // stable | fallbackOnly | disabled
  final List<String> mirrors;
  final String referer;
  final String cdnImageBase;
  final int? searchTimeoutMs;
  final int? resolveTimeoutMs;

  bool get isEffectivelyEnabled =>
      enabled && availability.toLowerCase() != 'disabled';
}

/// Override remoto por canal de TV en Vivo (`liveTv.channelOverrides`), editable
/// en 1 clic desde `admin.inutix.com/#/resolvers` ("Promover espejo #N").
@immutable
class TvChannelOverride {
  const TvChannelOverride({
    this.disabled = false,
    this.preferredSourceIndex,
    this.blockedHosts = const <String>{},
  });

  final bool disabled;
  final int? preferredSourceIndex;
  final Set<String> blockedHosts;

  bool get isEmpty =>
      !disabled && preferredSourceIndex == null && blockedHosts.isEmpty;

  bool isHostBlocked(String url) {
    if (blockedHosts.isEmpty) return false;
    final host = Uri.tryParse(url.trim())?.host.toLowerCase() ?? '';
    if (host.isEmpty) return false;
    for (final b in blockedHosts) {
      if (host == b || host.endsWith('.$b')) return true;
    }
    return false;
  }
}

/// Feed IPTV de respaldo entregado únicamente desde `liveTv.backupFeeds` en
/// `GET /v1/tv/resolver-config` (cero URLs IPTV hardcodeadas en el APK).
@immutable
class TvLiveBackupFeed {
  const TvLiveBackupFeed({
    required this.url,
    this.group = 'Internacional',
    this.country = '',
    this.kind = 'm3u',
  });

  final String url;
  final String group;
  final String country;
  final String kind; // 'm3u' | 'tdt'
}

/// Configuración remota unificada de proveedores VOD/Anime/Live, hosts de embed
/// y tuning de red para Inutix TV (Anti-Mod Fase 1 + 3):
///
/// 1. El APK NO empaqueta dominios/espejos hardcodeados de proveedores VOD/Anime,
///    mirrors de embeds ni feeds IPTV: el 100 % llega exclusivamente desde
///    `GET /v1/tv/resolver-config` con `Authorization: Bearer <idToken>`.
/// 2. Usa `ETag` / `If-None-Match` (`304 Not Modified`), TTL de **15 min**,
///    timeout **2.2 s**, failover `LAN → api.inutix.com → backup.inutix.com` y
///    circuit breaker de **5 min**.
/// 3. Si el servidor responde `401` o `403` (sesión inválida o licencia vencida/
///    bloqueada), purga inmediatamente la caché local en disco y en memoria
///    (config de resolvers, canales Live TV, EPG y respaldos).
class RemoteProvidersConfig with ChangeNotifier {
  RemoteProvidersConfig._() {
    NetworkConfigService.instance.registerHttpClientResetter(
      'tv_resolver_config',
      resetSharedHttpClient,
    );
    NetworkConfigService.instance.registerIpCacheInvalidator(
      'tv_resolver_config_cb',
      resetCircuitBreaker,
    );
  }
  static final RemoteProvidersConfig instance = RemoteProvidersConfig._();

  static const String _prefsKey = 'inutil_tv_remote_providers_v1';
  static const String _prefsEtagKey = 'inutil_tv_resolver_config_etag_v1';
  static const Duration defaultRefreshTtl = Duration(minutes: 15);
  static const Duration resolverRequestTimeout = Duration(milliseconds: 2200);
  static const Duration circuitCooldown = Duration(minutes: 5);
  static const int _failuresToTripCircuit = 2;

  // Infraestructura propia de Inutix (cero dominios de scrapers/embeds/IPTV en el APK).
  static const String defaultMetaBaseUrl = 'https://meta.inutix.com';
  static const String defaultOtaBaseUrl = 'https://ota.inutix.com';
  static const String defaultLiveAuthCatalogUrl =
      'https://api.inutix.com/v1/tv/live/catalog';
  static const String defaultLiveAuthCatalogBackupUrl =
      'https://backup.inutix.com/v1/tv/live/catalog';
  static const String defaultLiveAuthEpgUrl =
      'https://api.inutix.com/v1/tv/live/epg';
  static const String defaultLiveAuthEpgBackupUrl =
      'https://backup.inutix.com/v1/tv/live/epg';

  // Anti-Mod: todos los espejos de VOD, Anime, Embeds y Live backupFeeds nacen
  // vacíos en el APK y se reciben exclusivamente con licencia activa desde
  // `GET /v1/tv/resolver-config`.
  static const String defaultSeriesKaoBaseUrl = '';
  static const String defaultJkAnimeBaseUrl = '';
  static const String defaultTioAnimeBaseUrl = '';
  static const String defaultPoseidonReferer = '';
  static const String defaultJkAnimeCdnImageBase = '';

  static const List<String> defaultPoseidonMirrors = <String>[];
  static const List<String> defaultPelisflixMirrors = <String>[];
  static const List<String> defaultVidHideMirrors = <String>[];
  static const List<String> defaultStreamWishMirrors = <String>[];

  static const List<String> defaultMoviesOrder = [
    'poseidon',
    'pelisflix',
    'serieskao',
  ];
  static const List<String> defaultSeriesOrder = [
    'serieskao',
    'poseidon',
    'pelisflix',
  ];
  static const List<String> defaultAnimeOrder = [
    'jkanime',
    'tioanime',
    'serieskao',
  ];
  static const List<String> defaultEmbedPreferredOrder = [
    'streamwish',
    'vidara',
    'voe',
    'nupload',
    'vidhide',
    'doodstream',
    'yourupload',
    'jkanime_direct',
  ];

  static HttpClient? _sharedHttpClient;

  static HttpClient _ioClient() {
    final existing = _sharedHttpClient;
    if (existing != null) return existing;
    final c = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 2000)
      ..idleTimeout = const Duration(seconds: 20)
      ..maxConnectionsPerHost = 2;
    NetworkConfigService.instance.apply(
      c,
      connectTimeout: const Duration(milliseconds: 2000),
    );
    _sharedHttpClient = c;
    return c;
  }

  static void resetSharedHttpClient() {
    final existing = _sharedHttpClient;
    _sharedHttpClient = null;
    try {
      existing?.close(force: true);
    } catch (_) {}
  }

  String _metaBaseUrl = defaultMetaBaseUrl;
  String _otaBaseUrl = defaultOtaBaseUrl;
  String _liveAuthCatalogUrl = defaultLiveAuthCatalogUrl;
  String _liveAuthEpgUrl = defaultLiveAuthEpgUrl;
  List<TvLiveBackupFeed> _liveBackupFeeds = const <TvLiveBackupFeed>[];
  String _seriesKaoBaseUrl = defaultSeriesKaoBaseUrl;
  String _jkAnimeBaseUrl = defaultJkAnimeBaseUrl;
  String _tioAnimeBaseUrl = defaultTioAnimeBaseUrl;
  String _poseidonReferer = defaultPoseidonReferer;
  String _jkAnimeCdnImageBase = defaultJkAnimeCdnImageBase;
  List<String> _poseidonMirrors = defaultPoseidonMirrors;
  List<String> _pelisflixMirrors = defaultPelisflixMirrors;
  List<String> _seriesKaoMirrors = const <String>[];
  List<String> _jkAnimeMirrors = const <String>[];
  List<String> _tioAnimeMirrors = const <String>[];
  List<String> _vidHideMirrors = defaultVidHideMirrors;
  List<String> _streamWishMirrors = defaultStreamWishMirrors;

  final Map<String, Future<void> Function()> _authRevokedPurgers = {};

  /// Registra un callback de limpieza de caché (Live TV, EPG, VOD) que se
  /// ejecuta automáticamente cuando el servidor responde `401`/`403` o al
  /// cerrar sesión, evitando que una cuenta vencida o APK parcheado conserve
  /// listas viejas en disco o en memoria.
  void registerAuthRevokedPurger(String id, Future<void> Function() purger) {
    _authRevokedPurgers[id] = purger;
  }

  Map<String, List<String>> _providerOrder = const {
    'movies': defaultMoviesOrder,
    'series': defaultSeriesOrder,
    'anime': defaultAnimeOrder,
  };
  Map<String, TvRemoteProviderConfig> _providers = const {};
  List<String> _embedPreferredOrder = defaultEmbedPreferredOrder;
  Map<String, List<String>> _providerEmbedOrderOverrides = const {};
  Set<String> _blockedEmbedHosts = const {};
  Set<String> _penalizedEmbedHosts = const {'acek-cdn.com'};
  List<String> _penalizedUrlTokens = const ['&sp=500'];
  Map<String, Map<String, String>> _embedHostHeaderRules = const {};
  Map<String, TvChannelOverride> _liveChannelOverrides = const {};
  Set<String> _deadTitleKeys = const {};
  Set<String> _blockedTitles = const {};

  // Tuning remoto (con defaults seguros en producción).
  int _searchBudgetMs = 2800;
  int _circuitFailureThreshold = 3;
  int _circuitCooldownSec = 300;
  int _ttlSeconds = defaultRefreshTtl.inSeconds;

  String _revision = '';
  String _updatedAt = '';
  String? _etag;
  DateTime? _nextRefreshAt;
  int _consecutiveFailures = 0;
  DateTime? _circuitOpenUntil;
  bool _loadedFromPrefs = false;
  Future<void>? _inFlightRefresh;

  /// Hooks inyectables para pruebas unitarias (sin red real).
  @visibleForTesting
  TvResolverConfigHttpGet? httpGetOverride;
  @visibleForTesting
  String Function()? bearerTokenProviderOverride;
  @visibleForTesting
  List<String>? baseUrlsOverride;
  @visibleForTesting
  DateTime Function()? clockOverride;

  DateTime _now() => (clockOverride ?? DateTime.now)();

  static bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST');

  String get metaBaseUrl => _metaBaseUrl;
  String get otaBaseUrl => _otaBaseUrl;
  String get liveAuthCatalogUrl => _liveAuthCatalogUrl;
  String get liveAuthEpgUrl => _liveAuthEpgUrl;
  List<TvLiveBackupFeed> get liveBackupFeeds => _liveBackupFeeds;
  String get seriesKaoBaseUrl => _seriesKaoBaseUrl;
  String get jkAnimeBaseUrl => _jkAnimeBaseUrl;
  String get tioAnimeBaseUrl => _tioAnimeBaseUrl;
  String get poseidonReferer => _poseidonReferer;
  String get jkAnimeCdnImageBase => _jkAnimeCdnImageBase;
  List<String> get poseidonMirrors => _poseidonMirrors;
  List<String> get pelisflixMirrors => _pelisflixMirrors;
  List<String> get seriesKaoMirrors => _seriesKaoMirrors;
  List<String> get jkAnimeMirrors => _jkAnimeMirrors;
  List<String> get tioAnimeMirrors => _tioAnimeMirrors;
  List<String> get vidHideMirrors => _vidHideMirrors;
  List<String> get streamWishMirrors => _streamWishMirrors;

  /// `true` si al menos un proveedor VOD/Anime recibió espejos desde el servidor.
  bool get hasAnyProviderMirrors =>
      _poseidonMirrors.isNotEmpty ||
      _pelisflixMirrors.isNotEmpty ||
      _seriesKaoMirrors.isNotEmpty ||
      _jkAnimeMirrors.isNotEmpty ||
      _tioAnimeMirrors.isNotEmpty;

  /// `true` si [providerKey] tiene al menos un espejo activo recibido del servidor.
  bool hasMirrorsFor(String providerKey) {
    switch (providerKey.trim().toLowerCase()) {
      case 'poseidon':
        return _poseidonMirrors.isNotEmpty;
      case 'pelisflix':
        return _pelisflixMirrors.isNotEmpty;
      case 'serieskao':
        return _seriesKaoMirrors.isNotEmpty || _seriesKaoBaseUrl.isNotEmpty;
      case 'jkanime':
        return _jkAnimeMirrors.isNotEmpty || _jkAnimeBaseUrl.isNotEmpty;
      case 'tioanime':
        return _tioAnimeMirrors.isNotEmpty || _tioAnimeBaseUrl.isNotEmpty;
      default:
        return _providers[providerKey.trim().toLowerCase()]
                ?.mirrors
                .isNotEmpty ??
            false;
    }
  }
  List<String> get embedPreferredOrder => _embedPreferredOrder;
  Set<String> get blockedEmbedHosts => _blockedEmbedHosts;
  Set<String> get penalizedEmbedHosts => _penalizedEmbedHosts;
  List<String> get penalizedUrlTokens => _penalizedUrlTokens;
  Map<String, Map<String, String>> get embedHostHeaderRules =>
      _embedHostHeaderRules;
  Map<String, TvChannelOverride> get liveChannelOverrides =>
      _liveChannelOverrides;
  Duration get searchBudget => Duration(milliseconds: _searchBudgetMs);
  int get circuitFailureThreshold => _circuitFailureThreshold;
  Duration get circuitCooldownDuration =>
      Duration(seconds: _circuitCooldownSec);
  int get ttlSeconds => _ttlSeconds;
  String get revision => _revision;
  String get updatedAt => _updatedAt;
  Set<String> get deadTitleKeys => _deadTitleKeys;
  Set<String> get blockedTitles => _blockedTitles;

  /// `true` cuando un `titleKey` o título normalizado fue marcado como muerto
  /// (`deadTitles`) o bloqueado (`blockedTitles`) en `GET /v1/tv/resolver-config`.
  bool isTitleKeyDeadOrBlocked(String rawKeyOrTitle) {
    if (_deadTitleKeys.isEmpty && _blockedTitles.isEmpty) return false;
    final lower = rawKeyOrTitle.trim().toLowerCase();
    if (lower.isEmpty) return false;
    if (_deadTitleKeys.contains(lower) || _blockedTitles.contains(lower)) {
      return true;
    }
    final norm = StreamValidator.normalizeTitle(lower);
    if (norm.isNotEmpty &&
        (_deadTitleKeys.contains(norm) || _blockedTitles.contains(norm))) {
      return true;
    }
    return false;
  }

  /// Evalúa si [item] debe ocultarse en Inicio / Cine / Series / Anime / Búsqueda
  /// según `deadTitles` y `blockedTitles` de `GET /v1/tv/resolver-config`.
  bool isItemDeadOrBlocked(VodItem item) {
    if (_deadTitleKeys.isEmpty && _blockedTitles.isEmpty) return false;
    final key = InutixTvCatalogCacheClient.titleKeyFor(item).toLowerCase();
    if (key.isNotEmpty &&
        (_deadTitleKeys.contains(key) || _blockedTitles.contains(key))) {
      return true;
    }
    final tmdbId = InutixTvCatalogCacheClient.extractTmdbId(item);
    if (tmdbId != null && tmdbId > 0) {
      final tmdbKey = '$tmdbId';
      if (_deadTitleKeys.contains(tmdbKey) ||
          _blockedTitles.contains(tmdbKey)) {
        return true;
      }
    }
    final idLower = item.id.trim().toLowerCase();
    if (idLower.isNotEmpty &&
        (_deadTitleKeys.contains(idLower) || _blockedTitles.contains(idLower))) {
      return true;
    }
    final slugLower = item.slug.trim().toLowerCase();
    if (slugLower.isNotEmpty &&
        (_deadTitleKeys.contains(slugLower) ||
            _blockedTitles.contains(slugLower))) {
      return true;
    }
    final normTitle = StreamValidator.normalizeTitle(item.title);
    if (normTitle.isNotEmpty &&
        (_deadTitleKeys.contains(normTitle) ||
            _blockedTitles.contains(normTitle))) {
      return true;
    }
    return false;
  }
  String? get etag => _etag;

  bool get isCircuitOpen {
    final until = _circuitOpenUntil;
    if (until == null) return false;
    if (_now().isAfter(until)) {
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

  /// Devuelve el orden efectivo de proveedores habilitados para [category]
  /// (`movies`, `series`, `anime`) que tengan espejos recibidos del servidor,
  /// aplicando el **guardrail** de jamás desactivar todos los proveedores con
  /// espejos a la vez. Si aún no se recibió configuración autorizada del
  /// servidor (0 espejos), devuelve lista vacía.
  List<String> effectiveProvidersFor(
    String category, {
    List<String>? fallbackOrder,
  }) {
    final key = category.trim().toLowerCase();
    final defaults = fallbackOrder ??
        switch (key) {
          'movies' => defaultMoviesOrder,
          'series' => defaultSeriesOrder,
          'anime' => defaultAnimeOrder,
          _ => const <String>[],
        };
    final configured = _providerOrder[key];
    final ordered = <String>[
      if (configured != null) ...configured,
      for (final d in defaults)
        if (configured == null || !configured.contains(d)) d,
    ];
    if (ordered.isEmpty) return const <String>[];

    final withMirrors = <String>[
      for (final p in ordered)
        if (hasMirrorsFor(p)) p,
    ];
    if (withMirrors.isEmpty) return const <String>[];

    final enabled = <String>[
      for (final p in withMirrors)
        if (_isRawProviderEnabled(p)) p,
    ];
    // Guardrail: nunca dejar una categoría con espejos en 0 proveedores activos.
    if (enabled.isEmpty) {
      return List<String>.unmodifiable(<String>[withMirrors.first]);
    }
    return List<String>.unmodifiable(enabled);
  }

  /// Indica si un proveedor específico puede recibir tráfico en caliente.
  /// Si se indica [category], aplica el guardrail de no dejar la categoría vacía.
  bool isProviderEnabled(String providerKey, {String? category}) {
    final key = providerKey.trim().toLowerCase();
    if (key.isEmpty) return false;
    if (!hasMirrorsFor(key)) return false;
    if (category != null && category.trim().isNotEmpty) {
      return effectiveProvidersFor(category).contains(key);
    }
    return _isRawProviderEnabled(key);
  }

  bool _isRawProviderEnabled(String providerKey) {
    final cfg = _providers[providerKey.trim().toLowerCase()];
    if (cfg == null) return true;
    return cfg.isEffectivelyEnabled;
  }

  /// Timeout efectivo de búsqueda para [providerKey] (acotado 1.2 s – 12 s).
  Duration searchTimeoutFor(
    String providerKey, {
    Duration? fallback,
  }) {
    final cfg = _providers[providerKey.trim().toLowerCase()];
    final ms = cfg?.searchTimeoutMs ?? _searchBudgetMs;
    final effective = ms > 0 ? ms : (fallback?.inMilliseconds ?? _searchBudgetMs);
    return Duration(milliseconds: effective.clamp(1200, 12000));
  }

  /// Timeout efectivo de resolución de stream para [providerKey] (2 s – 20 s).
  Duration resolveTimeoutFor(
    String providerKey, {
    Duration fallback = const Duration(seconds: 9),
  }) {
    final cfg = _providers[providerKey.trim().toLowerCase()];
    final ms = cfg?.resolveTimeoutMs;
    if (ms == null || ms <= 0) return fallback;
    return Duration(milliseconds: ms.clamp(2000, 20000));
  }

  /// Orden de preferencia de hosts de embed para [providerKey], excluyendo los
  /// bloqueados en `embeds.blockedHosts` (con guardrail de no vaciar si todos
  /// estuvieran bloqueados por error).
  List<String> embedOrderFor(
    String providerKey, {
    required List<String> defaults,
  }) {
    final pKey = providerKey.trim().toLowerCase();
    final override = _providerEmbedOrderOverrides[pKey];
    final base = <String>[
      if (override != null) ...override,
      for (final h in _embedPreferredOrder)
        if (defaults.contains(h) &&
            (override == null || !override.contains(h)))
          h,
      for (final h in defaults)
        if ((override == null || !override.contains(h)) &&
            !_embedPreferredOrder.contains(h))
          h,
    ];
    final allowed = base.where((h) => !isEmbedHostBlocked(h)).toList();
    return List<String>.unmodifiable(allowed.isEmpty ? base : allowed);
  }

  /// Devuelve `true` si [hostOrUrl] coincide con `embeds.blockedHosts`.
  bool isEmbedHostBlocked(String hostOrUrl) {
    if (_blockedEmbedHosts.isEmpty) return false;
    final raw = hostOrUrl.trim().toLowerCase();
    if (raw.isEmpty) return false;
    if (_blockedEmbedHosts.contains(raw)) return true;
    final uri = Uri.tryParse(raw.contains('://') ? raw : 'https://$raw');
    final host = uri?.host.toLowerCase() ?? raw;
    for (final blocked in _blockedEmbedHosts) {
      if (host == blocked || host.endsWith('.$blocked')) {
        return true;
      }
    }
    return false;
  }

  /// Indica si una URL/host está penalizada remotamente en `embeds.penalizedHosts`
  /// o `embeds.penalizedUrlTokens`.
  bool isEmbedHostPenalized(String urlOrHost) {
    final lower = urlOrHost.trim().toLowerCase();
    if (lower.isEmpty) return false;
    for (final tok in _penalizedUrlTokens) {
      if (tok.isNotEmpty && lower.contains(tok)) return true;
    }
    final uri = Uri.tryParse(lower.contains('://') ? lower : 'https://$lower');
    final host = uri?.host.toLowerCase() ?? lower;
    for (final p in _penalizedEmbedHosts) {
      if (host == p || host.endsWith('.$p')) return true;
    }
    return false;
  }

  /// Aplica `liveTv.channelOverrides` sobre una lista de canales de TV en Vivo:
  /// - Oculta canales con `disabled: true`.
  /// - Promueve `sources[preferredSourceIndex]` a la posición 0 para failover
  ///   instantáneo desde consola sin OTA.
  /// - Descarta fuentes cuyos hosts estén en `blockedHosts` (con guardrail:
  ///   jamás vacía un canal si todas sus fuentes quedaran bloqueadas).
  List<Channel> applyChannelOverrides(List<Channel> channels) {
    if (_liveChannelOverrides.isEmpty || channels.isEmpty) return channels;
    final out = <Channel>[];
    for (final ch in channels) {
      final override =
          _liveChannelOverrides[ch.id] ?? _liveChannelOverrides[ch.id.toLowerCase()];
      if (override == null || override.isEmpty) {
        out.add(ch);
        continue;
      }
      if (override.disabled) continue;

      var sources = List<StreamSource>.of(ch.sources);
      final pref = override.preferredSourceIndex;
      if (pref != null && pref > 0 && pref < sources.length) {
        final chosen = sources.removeAt(pref);
        sources.insert(0, chosen);
      }
      if (override.blockedHosts.isNotEmpty) {
        final filtered =
            sources.where((s) => !override.isHostBlocked(s.url)).toList();
        if (filtered.isNotEmpty) {
          sources = filtered;
        }
      }
      out.add(
        Channel(
          id: ch.id,
          name: ch.name,
          logo: ch.logo,
          group: ch.group,
          country: ch.country,
          nsfw: ch.nsfw,
          sources: sources,
        ),
      );
    }
    return out;
  }

  /// Carga caché local inmediata (solo si hay sesión activa) y refresca desde
  /// `GET /v1/tv/resolver-config` con Bearer Auth si venció el TTL (15 min por
  /// defecto) o si [force] es `true`.
  ///
  /// Anti-Mod: sin token de sesión activo no hidrata espejos cacheados ni
  /// consulta fallbacks sin licencia. Si el servidor responde `401`/`403`,
  /// purga en memoria y en disco toda la configuración y dispara los purgers
  /// de canales/EPG/VOD.
  Future<void> loadAndRefresh({
    bool force = false,
    http.Client? client,
  }) async {
    final token = _bearerToken();
    if (token.isEmpty) {
      return;
    }

    int fetchedAtMs = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      _etag ??= prefs.getString(_prefsEtagKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          applyMap(decoded);
          fetchedAtMs = (decoded['_fetchedAtMs'] as num?)?.toInt() ?? 0;
        }
      }
      _loadedFromPrefs = true;
    } catch (e) {
      debugPrint('[RemoteProvidersConfig] Error leyendo caché local: $e');
    }

    final now = _now();
    if (!force) {
      if (_nextRefreshAt != null && now.isBefore(_nextRefreshAt!)) {
        return;
      }
      final ageMs = now.millisecondsSinceEpoch - fetchedAtMs;
      final ttlMs = Duration(seconds: _ttlSeconds).inMilliseconds;
      if (fetchedAtMs > 0 && ageMs >= 0 && ageMs < ttlMs) {
        _nextRefreshAt = DateTime.fromMillisecondsSinceEpoch(
          fetchedAtMs + ttlMs,
        );
        return;
      }
    }

    if (_inFlightRefresh != null && !force) {
      return _inFlightRefresh;
    }

    final future = _fetchRemote(token: token, client: client);
    _inFlightRefresh = future;
    try {
      await future;
    } finally {
      if (identical(_inFlightRefresh, future)) {
        _inFlightRefresh = null;
      }
    }
  }

  /// Purga en memoria y disco toda la configuración de resolvers, espejos y
  /// overrides, además de invocar los purgers registrados de canales Live TV,
  /// EPG y caché VOD (usado en `401`/`403` y al cerrar sesión).
  Future<void> clearCachedConfigOnAuthDenied() async {
    _liveAuthCatalogUrl = defaultLiveAuthCatalogUrl;
    _liveAuthEpgUrl = defaultLiveAuthEpgUrl;
    _liveBackupFeeds = const <TvLiveBackupFeed>[];
    _seriesKaoBaseUrl = defaultSeriesKaoBaseUrl;
    _jkAnimeBaseUrl = defaultJkAnimeBaseUrl;
    _tioAnimeBaseUrl = defaultTioAnimeBaseUrl;
    _poseidonReferer = defaultPoseidonReferer;
    _jkAnimeCdnImageBase = defaultJkAnimeCdnImageBase;
    _poseidonMirrors = defaultPoseidonMirrors;
    _pelisflixMirrors = defaultPelisflixMirrors;
    _seriesKaoMirrors = const <String>[];
    _jkAnimeMirrors = const <String>[];
    _tioAnimeMirrors = const <String>[];
    _vidHideMirrors = defaultVidHideMirrors;
    _streamWishMirrors = defaultStreamWishMirrors;
    _providers = const {};
    _embedHostHeaderRules = const {};
    _liveChannelOverrides = const {};
    _deadTitleKeys = const {};
    _blockedTitles = const {};
    _revision = '';
    _updatedAt = '';
    _etag = null;
    _nextRefreshAt = null;
    _loadedFromPrefs = false;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefsKey);
      await prefs.remove(_prefsEtagKey);
    } catch (_) {}

    final purgers = List<Future<void> Function()>.of(
      _authRevokedPurgers.values,
    );
    for (final purger in purgers) {
      try {
        await purger();
      } catch (e) {
        debugPrint('[RemoteProvidersConfig] Error en purger auth-denied: $e');
      }
    }
    notifyListeners();
  }

  List<String> _resolverBaseUrls() {
    final override = baseUrlsOverride;
    if (override != null) return override;
    final urls = <String>[];
    // Failover ordenado: LAN → api.inutix.com → backup.inutix.com
    if (FirebaseConfig.relayUsable && FirebaseConfig.relayHost.isNotEmpty) {
      urls.add('http://${FirebaseConfig.relayHost}:${FirebaseConfig.relayPort}');
    }
    for (final u in FirebaseConfig.mediaVaultBaseUrls) {
      if (!urls.contains(u)) urls.add(u);
    }
    if (urls.isEmpty) {
      urls.add('https://api.inutix.com');
      urls.add('https://backup.inutix.com');
    }
    return urls;
  }

  String _bearerToken() {
    final override = bearerTokenProviderOverride;
    if (override != null) return override().trim();
    return InutilAuthService.instance.currentUser?.idToken.trim() ?? '';
  }

  Future<void> _fetchRemote({
    required String token,
    http.Client? client,
  }) async {
    if (token.isEmpty || isCircuitOpen) return;
    await _fetchResolverConfigEndpoint(
      token: token,
      client: client,
    );
  }

  /// Consulta `GET /v1/tv/resolver-config` con ETag (`304 Not Modified`),
  /// timeout `2.2 s`, failover `LAN → api → backup` y circuit breaker 5 min.
  /// Devuelve `true` si resolvió (`200`, `304` o `401/403` definitivo).
  Future<bool> _fetchResolverConfigEndpoint({
    required String token,
    http.Client? client,
  }) async {
    final hosts = _resolverBaseUrls();
    if (hosts.isEmpty) return false;

    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'Accept': 'application/json',
      if (_etag != null && _etag!.isNotEmpty) 'If-None-Match': _etag!,
    };

    var networkOrServerError = false;
    var saw404Only = true;
    for (final base in hosts) {
      final cleanBase =
          base.endsWith('/') ? base.substring(0, base.length - 1) : base;
      final uri = Uri.tryParse('$cleanBase/v1/tv/resolver-config');
      if (uri == null) continue;
      try {
        final resp = await _performGet(
          uri,
          headers,
          resolverRequestTimeout,
          client: client,
        );
        if (resp.statusCode == 304) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          _nextRefreshAt = _now().add(Duration(seconds: _ttlSeconds));
          await _touchFetchedAt();
          if (!_isFlutterTest) {
            debugPrint(
              '[RemoteProvidersConfig] 304 Not Modified (rev=${_revision.isEmpty ? '-' : _revision}, ttl=${_ttlSeconds}s)',
            );
          }
          return true;
        }
        if (resp.statusCode == 200) {
          final decoded = jsonDecode(resp.body);
          if (decoded is Map<String, dynamic>) {
            final schemaVersion = (decoded['schemaVersion'] as num?)?.toInt();
            if (schemaVersion == null || schemaVersion == 1) {
              _consecutiveFailures = 0;
              _circuitOpenUntil = null;
              applyMap(decoded);
              if (resp.etag != null && resp.etag!.trim().isNotEmpty) {
                _etag = resp.etag!.trim();
              }
              _nextRefreshAt = _now().add(Duration(seconds: _ttlSeconds));
              await _persistToPrefs(decoded, _etag);
              if (!_isFlutterTest) {
                debugPrint(
                  '[RemoteProvidersConfig] loaded rev=${_revision.isEmpty ? '-' : _revision} '
                  'providers=${_providers.length} blocked=${_blockedEmbedHosts.length} '
                  'ttl=${_ttlSeconds}s',
                );
              }
              return true;
            }
          }
          saw404Only = false;
          networkOrServerError = true;
          continue;
        }
        if (resp.statusCode == 401 || resp.statusCode == 403) {
          // Sesión expirada o licencia denegada: purgar cachés locales y no hacer failover.
          if (!_isFlutterTest) {
            debugPrint(
              '[RemoteProvidersConfig] HTTP ${resp.statusCode} en /v1/tv/resolver-config — purgando caché local',
            );
          }
          await clearCachedConfigOnAuthDenied();
          return true;
        }
        if (resp.statusCode != 404) {
          saw404Only = false;
          networkOrServerError = true;
        }
      } catch (_) {
        saw404Only = false;
        networkOrServerError = true;
      }
    }

    if (networkOrServerError) {
      _consecutiveFailures += 1;
      if (_consecutiveFailures >= _failuresToTripCircuit) {
        _circuitOpenUntil = _now().add(circuitCooldown);
      }
    }
    return !saw404Only;
  }

  Future<TvResolverConfigHttpResponse> _performGet(
    Uri uri,
    Map<String, String> headers,
    Duration timeout, {
    http.Client? client,
  }) async {
    final override = httpGetOverride;
    if (override != null) {
      return override(uri, headers, timeout);
    }
    if (client != null) {
      final res = await client.get(uri, headers: headers).timeout(timeout);
      return TvResolverConfigHttpResponse(
        statusCode: res.statusCode,
        body: utf8.decode(res.bodyBytes, allowMalformed: true),
        etag: res.headers['etag'],
      );
    }
    final req = await _ioClient().getUrl(uri).timeout(timeout);
    headers.forEach((k, v) => req.headers.set(k, v));
    final resp = await req.close().timeout(timeout);
    final body = await resp.transform(utf8.decoder).join().timeout(timeout);
    return TvResolverConfigHttpResponse(
      statusCode: resp.statusCode,
      body: body,
      etag: resp.headers.value(HttpHeaders.etagHeader),
    );
  }

  Future<void> _persistToPrefs(Map<String, dynamic> map, String? etag) async {
    try {
      final toSave = Map<String, dynamic>.from(map)
        ..['_fetchedAtMs'] = _now().millisecondsSinceEpoch;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(toSave));
      if (etag != null && etag.isNotEmpty) {
        await prefs.setString(_prefsEtagKey, etag);
      }
    } catch (_) {}
  }

  Future<void> _touchFetchedAt() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        decoded['_fetchedAtMs'] = _now().millisecondsSinceEpoch;
        await prefs.setString(_prefsKey, jsonEncode(decoded));
      }
    } catch (_) {}
  }

  /// Decodifica tanto un documento REST de Firestore (`{"fields": {...}}`)
  /// como un mapa JSON plano (incluyendo `GET /v1/tv/resolver-config`).
  @visibleForTesting
  static Map<String, dynamic> decodeDocument(Map<String, dynamic> doc) {
    final rawFields = doc['fields'];
    if (rawFields is! Map<String, dynamic>) {
      return Map<String, dynamic>.from(doc);
    }

    String? strVal(String key) {
      final f = rawFields[key];
      if (f is Map && f['stringValue'] != null) {
        final s = f['stringValue'].toString().trim();
        return s.isNotEmpty ? s : null;
      }
      return null;
    }

    List<String>? listVal(String key) {
      final f = rawFields[key];
      if (f is! Map) return null;
      final arr = f['arrayValue'];
      if (arr is! Map) return null;
      final vals = arr['values'];
      if (vals is! List) return null;
      final out = <String>[];
      for (final item in vals) {
        if (item is Map && item['stringValue'] != null) {
          final s = item['stringValue'].toString().trim();
          if (s.isNotEmpty) out.add(s);
        }
      }
      return out.isNotEmpty ? out : null;
    }

    final result = <String, dynamic>{};
    for (final k in const [
      'metaBaseUrl',
      'otaBaseUrl',
      'seriesKaoBaseUrl',
      'jkAnimeBaseUrl',
      'tioAnimeBaseUrl',
      'updatedAt',
    ]) {
      final v = strVal(k);
      if (v != null) result[k] = v;
    }
    for (final k in const [
      'poseidonMirrors',
      'pelisflixMirrors',
      'vidHideMirrors',
      'streamWishMirrors',
    ]) {
      final v = listVal(k);
      if (v != null) result[k] = v;
    }
    return result;
  }

  /// Aplica un mapa de configuración (tanto el esquema `GET /v1/tv/resolver-config`
  /// como el esquema plano legado `app_config/providers`) validando URLs y listas.
  void applyMap(Map<String, dynamic> map) {
    // 1. Metadatos de versión y TTL
    final rev = map['revision']?.toString().trim() ?? '';
    if (rev.isNotEmpty) _revision = rev;

    final rawTtl = (map['ttlSeconds'] as num?)?.toInt();
    if (rawTtl != null && rawTtl > 0) {
      _ttlSeconds = rawTtl.clamp(60, 86400);
    }

    // 2. Gateways (anidados o planos)
    final gateways = map['gateways'] is Map
        ? (map['gateways'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final meta = _cleanHttpBase(gateways['metaBaseUrl'] ?? map['metaBaseUrl']);
    if (meta != null) _metaBaseUrl = meta;

    final ota = _cleanHttpBase(gateways['otaBaseUrl'] ?? map['otaBaseUrl']);
    if (ota != null) _otaBaseUrl = ota;

    // 3. Campos planos legados (`app_config/providers` / `vod_health.json`)
    final sk = _cleanHttpBase(map['seriesKaoBaseUrl']);
    if (sk != null) {
      _seriesKaoBaseUrl = sk;
      _seriesKaoMirrors = List<String>.unmodifiable(<String>[sk]);
    }

    final jk = _cleanHttpBase(map['jkAnimeBaseUrl']);
    if (jk != null) {
      _jkAnimeBaseUrl = jk;
      _jkAnimeMirrors = List<String>.unmodifiable(<String>[jk]);
    }

    final tio = _cleanHttpBase(map['tioAnimeBaseUrl']);
    if (tio != null) {
      _tioAnimeBaseUrl = tio;
      _tioAnimeMirrors = List<String>.unmodifiable(<String>[tio]);
    }

    final poseidon = _cleanUrlList(map['poseidonMirrors']);
    if (poseidon != null) {
      _poseidonMirrors = List<String>.unmodifiable(poseidon);
    }

    final pelisflix = _cleanUrlList(map['pelisflixMirrors']);
    if (pelisflix != null) {
      _pelisflixMirrors = List<String>.unmodifiable(pelisflix);
    }

    final vidHide = _cleanHostList(map['vidHideMirrors']);
    if (vidHide != null) _vidHideMirrors = List<String>.unmodifiable(vidHide);

    final streamWish = _cleanHostList(map['streamWishMirrors']);
    if (streamWish != null) {
      _streamWishMirrors = List<String>.unmodifiable(streamWish);
    }

    // 4. Prioridad por categoría (`priority` o alias `providerOrder`)
    final rawPriority = map['priority'] ?? map['providerOrder'];
    if (rawPriority is Map) {
      final parsedOrder = Map<String, List<String>>.from(_providerOrder);
      rawPriority.forEach((rawCat, rawList) {
        final cat = rawCat.toString().trim().toLowerCase();
        if (cat.isEmpty || rawList is! List) return;
        final keys = rawList
            .map((e) => e?.toString().trim().toLowerCase() ?? '')
            .where((k) => k.isNotEmpty)
            .toSet()
            .toList(growable: false);
        if (keys.isNotEmpty) {
          parsedOrder[cat] = List<String>.unmodifiable(keys);
        }
      });
      _providerOrder = Map<String, List<String>>.unmodifiable(parsedOrder);
    }

    // 5. Proveedores estructurados (`providers[k]`)
    final rawProviders = map['providers'];
    if (rawProviders is Map) {
      final parsed = Map<String, TvRemoteProviderConfig>.from(_providers);
      rawProviders.forEach((rawKey, rawCfg) {
        final key = rawKey.toString().trim().toLowerCase();
        if (key.isEmpty || rawCfg is! Map) return;
        final m = rawCfg.cast<String, dynamic>();
        final enabled = m['enabled'] is bool ? m['enabled'] as bool : true;
        final availability =
            (m['availability'] ?? (enabled ? 'stable' : 'disabled'))
                .toString()
                .trim();
        final mirrors = _cleanUrlList(m['mirrors']) ?? const <String>[];
        final referer = _cleanHttpBase(m['referer']) ?? '';
        final cdnImageBase = _cleanHttpBase(m['cdnImageBase']) ?? '';
        final timeoutAlias = (m['timeoutMs'] as num?)?.toInt();
        final searchTimeoutMs =
            (m['searchTimeoutMs'] as num?)?.toInt() ?? timeoutAlias;
        final resolveTimeoutMs =
            (m['resolveTimeoutMs'] as num?)?.toInt() ?? timeoutAlias;

        parsed[key] = TvRemoteProviderConfig(
          enabled: enabled,
          availability: availability,
          mirrors: List<String>.unmodifiable(mirrors),
          referer: referer.isEmpty ? '' : '$referer/',
          cdnImageBase: cdnImageBase,
          searchTimeoutMs: searchTimeoutMs,
          resolveTimeoutMs: resolveTimeoutMs,
        );

        // Sincronizar los getters de espejos usados por cada servicio.
        if (mirrors.isNotEmpty) {
          switch (key) {
            case 'poseidon':
              _poseidonMirrors = List<String>.unmodifiable(mirrors);
              break;
            case 'pelisflix':
              _pelisflixMirrors = List<String>.unmodifiable(mirrors);
              break;
            case 'serieskao':
              _seriesKaoMirrors = List<String>.unmodifiable(mirrors);
              _seriesKaoBaseUrl = mirrors.first;
              break;
            case 'jkanime':
              _jkAnimeMirrors = List<String>.unmodifiable(mirrors);
              _jkAnimeBaseUrl = mirrors.first;
              break;
            case 'tioanime':
              _tioAnimeMirrors = List<String>.unmodifiable(mirrors);
              _tioAnimeBaseUrl = mirrors.first;
              break;
          }
        }
        if (key == 'poseidon' && referer.isNotEmpty) {
          _poseidonReferer = '$referer/';
        }
        if (key == 'jkanime' && cdnImageBase.isNotEmpty) {
          _jkAnimeCdnImageBase = cdnImageBase;
        }
      });
      _providers = Map<String, TvRemoteProviderConfig>.unmodifiable(parsed);
    }

    // 6. Hosts de embed (`embeds` o alias `embedHosts`)
    final rawEmbeds = map['embeds'] ?? map['embedHosts'];
    if (rawEmbeds is Map) {
      final emb = rawEmbeds.cast<String, dynamic>();
      final pref = emb['preferredOrder'];
      if (pref is List) {
        final clean = pref
            .map((e) => e?.toString().trim().toLowerCase() ?? '')
            .where((k) => k.isNotEmpty)
            .toSet()
            .toList(growable: false);
        if (clean.isNotEmpty) {
          _embedPreferredOrder = List<String>.unmodifiable(clean);
        }
      }

      final provOverrides = emb['providerOrderOverrides'];
      if (provOverrides is Map) {
        final out = <String, List<String>>{};
        provOverrides.forEach((rk, rv) {
          final k = rk.toString().trim().toLowerCase();
          if (k.isEmpty || rv is! List) return;
          final list = rv
              .map((e) => e?.toString().trim().toLowerCase() ?? '')
              .where((x) => x.isNotEmpty)
              .toSet()
              .toList(growable: false);
          if (list.isNotEmpty) out[k] = List<String>.unmodifiable(list);
        });
        _providerEmbedOrderOverrides = Map<String, List<String>>.unmodifiable(out);
      }

      if (emb.containsKey('blockedHosts') && emb['blockedHosts'] is List) {
        final blocked = (emb['blockedHosts'] as List)
            .map((e) => _normalizeHostOrName(e?.toString() ?? ''))
            .where((h) => h.isNotEmpty)
            .toSet();
        _blockedEmbedHosts = Set<String>.unmodifiable(blocked);
      }

      if (emb.containsKey('penalizedHosts') && emb['penalizedHosts'] is List) {
        final penalized = (emb['penalizedHosts'] as List)
            .map((e) => _normalizeHostOrName(e?.toString() ?? ''))
            .where((h) => h.isNotEmpty)
            .toSet();
        _penalizedEmbedHosts = Set<String>.unmodifiable(penalized);
      }

      if (emb.containsKey('penalizedUrlTokens') &&
          emb['penalizedUrlTokens'] is List) {
        final toks = (emb['penalizedUrlTokens'] as List)
            .map((e) => e?.toString().trim().toLowerCase() ?? '')
            .where((t) => t.isNotEmpty)
            .toList(growable: false);
        _penalizedUrlTokens = List<String>.unmodifiable(toks);
      }

      final embMirrors = emb['mirrors'];
      if (embMirrors is Map) {
        final sw = _cleanHostList(embMirrors['streamwish']);
        if (sw != null) _streamWishMirrors = List<String>.unmodifiable(sw);
        final vh = _cleanHostList(embMirrors['vidhide']);
        if (vh != null) _vidHideMirrors = List<String>.unmodifiable(vh);
      }

      final hdrRules = emb['hostHeaderRules'];
      if (hdrRules is Map) {
        final parsedHdrs = <String, Map<String, String>>{};
        hdrRules.forEach((rawHost, rawMap) {
          final h = _normalizeHostOrName(rawHost.toString());
          if (h.isEmpty || rawMap is! Map) return;
          final inner = <String, String>{};
          rawMap.forEach((k, v) {
            final ks = k.toString().trim();
            final vs = v?.toString().trim() ?? '';
            if (ks.isNotEmpty && vs.isNotEmpty) inner[ks] = vs;
          });
          if (inner.isNotEmpty) {
            parsedHdrs[h] = Map<String, String>.unmodifiable(inner);
          }
        });
        _embedHostHeaderRules =
            Map<String, Map<String, String>>.unmodifiable(parsedHdrs);
      }
    }

    // 6.5. Live TV: URLs autorizadas (`authCatalogUrl` / `authEpgUrl`),
    // `backupFeeds` y `channelOverrides`.
    final rawLiveTv = map['liveTv'];
    if (rawLiveTv is Map) {
      final authCat = _cleanHttpBase(rawLiveTv['authCatalogUrl']);
      if (authCat != null) _liveAuthCatalogUrl = authCat;
      final authEpg = _cleanHttpBase(rawLiveTv['authEpgUrl']);
      if (authEpg != null) _liveAuthEpgUrl = authEpg;

      if (rawLiveTv.containsKey('backupFeeds') &&
          rawLiveTv['backupFeeds'] is List) {
        final feeds = <TvLiveBackupFeed>[];
        for (final item in rawLiveTv['backupFeeds'] as List) {
          if (item is Map) {
            final m = item.cast<String, dynamic>();
            final url = _cleanHttpBase(m['url']) ?? '';
            if (url.isNotEmpty) {
              feeds.add(TvLiveBackupFeed(
                url: url,
                group: (m['group'] ?? '').toString().trim(),
                country: (m['country'] ?? '').toString().trim(),
                kind: (m['kind'] ?? 'm3u').toString().trim().toLowerCase(),
              ));
            }
          } else if (item is String) {
            final url = _cleanHttpBase(item) ?? '';
            if (url.isNotEmpty) {
              feeds.add(TvLiveBackupFeed(url: url));
            }
          }
        }
        _liveBackupFeeds = List<TvLiveBackupFeed>.unmodifiable(feeds);
      }

      final rawOverrides = rawLiveTv['channelOverrides'];
      if (rawOverrides is Map) {
        final parsedOv = <String, TvChannelOverride>{};
        rawOverrides.forEach((rawId, rawVal) {
          final id = rawId.toString().trim();
          if (id.isEmpty || rawVal is! Map) return;
          final m = rawVal.cast<String, dynamic>();
          final disabled = m['disabled'] == true;
          final prefIdx = (m['preferredSourceIndex'] as num?)?.toInt();
          final blocked = <String>{};
          if (m['blockedHosts'] is List) {
            for (final item in m['blockedHosts'] as List) {
              final h = _normalizeHostOrName(item?.toString() ?? '');
              if (h.isNotEmpty) blocked.add(h);
            }
          }
          final ov = TvChannelOverride(
            disabled: disabled,
            preferredSourceIndex: (prefIdx != null && prefIdx >= 0) ? prefIdx : null,
            blockedHosts: Set<String>.unmodifiable(blocked),
          );
          if (!ov.isEmpty) {
            parsedOv[id] = ov;
          }
        });
        _liveChannelOverrides =
            Map<String, TvChannelOverride>.unmodifiable(parsedOv);
      }
    }

    // 6.7. Títulos caídos/bloqueados publicados por el validador (`deadTitles` / `blockedTitles`)
    if (map.containsKey('deadTitles')) {
      _deadTitleKeys = Set<String>.unmodifiable(
        _extractTitleKeys(map['deadTitles']),
      );
    }
    if (map.containsKey('blockedTitles')) {
      _blockedTitles = Set<String>.unmodifiable(
        _extractTitleKeys(map['blockedTitles']),
      );
    }
    if (map.containsKey('deadTitles') || map.containsKey('blockedTitles')) {
      SeriesHealthService.instance.applyRemoteBlockedTitles(
        <String>{..._deadTitleKeys, ..._blockedTitles},
      );
    }

    // 7. Tuning remoto
    final rawTuning = map['tuning'];
    if (rawTuning is Map) {
      final t = rawTuning.cast<String, dynamic>();
      final budget = (t['searchBudgetMs'] as num?)?.toInt();
      if (budget != null && budget > 0) {
        _searchBudgetMs = budget.clamp(1200, 10000);
      }
      final failThr = (t['circuitFailureThreshold'] as num?)?.toInt();
      if (failThr != null && failThr > 0) {
        _circuitFailureThreshold = failThr.clamp(1, 10);
      }
      final coolSec = (t['circuitCooldownSec'] as num?)?.toInt();
      if (coolSec != null && coolSec > 0) {
        _circuitCooldownSec = coolSec.clamp(30, 1800);
      }
    }

    final upd = map['updatedAt']?.toString().trim() ?? '';
    if (upd.isNotEmpty) _updatedAt = upd;
    notifyListeners();
  }

  static Set<String> _extractTitleKeys(Object? raw) {
    final out = <String>{};
    void addCandidate(Object? val) {
      final s = val?.toString().trim().toLowerCase() ?? '';
      if (s.isEmpty) return;
      out.add(s);
      if (!s.startsWith('slug:') && !RegExp(r'^\d+$').hasMatch(s)) {
        final norm = StreamValidator.normalizeTitle(s);
        if (norm.isNotEmpty) out.add(norm);
      }
    }

    if (raw is List) {
      for (final entry in raw) {
        if (entry is Map) {
          addCandidate(entry['titleKey'] ?? entry['key'] ?? entry['id']);
          if (entry['tmdbId'] != null) addCandidate(entry['tmdbId']);
          if (entry['title'] != null) addCandidate(entry['title']);
        } else {
          addCandidate(entry);
        }
      }
    } else if (raw is Map) {
      raw.forEach((k, v) {
        if (v == false) return;
        addCandidate(k);
        if (v is Map) {
          addCandidate(v['titleKey'] ?? v['key']);
          if (v['title'] != null) addCandidate(v['title']);
        }
      });
    }
    return out;
  }

  static String _normalizeHostOrName(String raw) {
    var h = raw.trim().toLowerCase();
    if (h.startsWith('https://')) h = h.substring(8);
    if (h.startsWith('http://')) h = h.substring(7);
    final slash = h.indexOf('/');
    if (slash >= 0) h = h.substring(0, slash);
    if (h.contains(' ')) return '';
    return h;
  }

  static String? _cleanHttpBase(Object? raw) {
    final s = raw?.toString().trim() ?? '';
    if (!s.startsWith('http://') && !s.startsWith('https://')) return null;
    final trimmed = s.replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return null;
    return trimmed;
  }

  static List<String>? _cleanUrlList(Object? raw) {
    if (raw is! List) return null;
    final out = <String>[];
    final seen = <String>{};
    for (final item in raw) {
      final clean = _cleanHttpBase(item);
      if (clean != null && seen.add(clean)) out.add(clean);
    }
    return out.isNotEmpty ? out : null;
  }

  static List<String>? _cleanHostList(Object? raw) {
    if (raw is! List) return null;
    final out = <String>[];
    final seen = <String>{};
    for (final item in raw) {
      final h = _normalizeHostOrName(item?.toString() ?? '');
      if (h.isNotEmpty && h.contains('.') && seen.add(h)) {
        out.add(h);
      }
    }
    return out.isNotEmpty ? out : null;
  }

  @visibleForTesting
  bool get loadedFromPrefs => _loadedFromPrefs;

  @visibleForTesting
  void resetToDefaults() {
    _metaBaseUrl = defaultMetaBaseUrl;
    _otaBaseUrl = defaultOtaBaseUrl;
    _liveAuthCatalogUrl = defaultLiveAuthCatalogUrl;
    _liveAuthEpgUrl = defaultLiveAuthEpgUrl;
    _liveBackupFeeds = const <TvLiveBackupFeed>[];
    _seriesKaoBaseUrl = defaultSeriesKaoBaseUrl;
    _jkAnimeBaseUrl = defaultJkAnimeBaseUrl;
    _tioAnimeBaseUrl = defaultTioAnimeBaseUrl;
    _poseidonReferer = defaultPoseidonReferer;
    _jkAnimeCdnImageBase = defaultJkAnimeCdnImageBase;
    _poseidonMirrors = defaultPoseidonMirrors;
    _pelisflixMirrors = defaultPelisflixMirrors;
    _seriesKaoMirrors = const <String>[];
    _jkAnimeMirrors = const <String>[];
    _tioAnimeMirrors = const <String>[];
    _vidHideMirrors = defaultVidHideMirrors;
    _streamWishMirrors = defaultStreamWishMirrors;
    _providerOrder = const {
      'movies': defaultMoviesOrder,
      'series': defaultSeriesOrder,
      'anime': defaultAnimeOrder,
    };
    _providers = const {};
    _embedPreferredOrder = defaultEmbedPreferredOrder;
    _providerEmbedOrderOverrides = const {};
    _blockedEmbedHosts = const {};
    _penalizedEmbedHosts = const {'acek-cdn.com'};
    _penalizedUrlTokens = const ['&sp=500'];
    _embedHostHeaderRules = const {};
    _liveChannelOverrides = const {};
    _deadTitleKeys = const {};
    _blockedTitles = const {};
    _searchBudgetMs = 2800;
    _circuitFailureThreshold = 3;
    _circuitCooldownSec = 300;
    _ttlSeconds = defaultRefreshTtl.inSeconds;
    _revision = '';
    _updatedAt = '';
    _etag = null;
    _nextRefreshAt = null;
    _consecutiveFailures = 0;
    _circuitOpenUntil = null;
    _loadedFromPrefs = false;
    _inFlightRefresh = null;
    httpGetOverride = null;
    bearerTokenProviderOverride = null;
    baseUrlsOverride = null;
    clockOverride = null;
    resetSharedHttpClient();
  }
}
