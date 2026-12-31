import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'firebase_auth_service.dart';
import 'firebase_config.dart';
import 'network_config_service.dart';
import 'profile_service.dart';
import 'remote_providers_config.dart';
import 'stream_validator.dart';

@immutable
class TvCatalogHttpResponse {
  const TvCatalogHttpResponse({
    required this.statusCode,
    this.body = '',
    this.etag,
    this.cacheControl,
  });

  final int statusCode;
  final String body;
  final String? etag;
  final String? cacheControl;
}

/// Snapshot en caché de `GET /v1/tv/catalog/verified?section=<section>`
/// (TTL 30 min, renovable por `ETag`/`304 Not Modified`).
@immutable
class TvVerifiedSectionSnapshot {
  const TvVerifiedSectionSnapshot({
    required this.section,
    required this.items,
    required this.verifiedKeys,
    required this.expiresAt,
    this.etag,
  });

  final String section;
  final List<VodItem> items;
  final Set<String> verifiedKeys;
  final DateTime expiresAt;
  final String? etag;
}

typedef TvCatalogHttpGet = Future<TvCatalogHttpResponse> Function(
  Uri uri,
  Map<String, String> headers,
  Duration timeout,
);

typedef TvCatalogHttpPost = Future<int> Function(
  Uri uri,
  Map<String, String> headers,
  String jsonBody,
  Duration timeout,
);

/// Embed público limpio (página de embed de `streamwish`, `vidhide`, `vidara`,
/// `voe`, `nupload`, `doodstream`, etc.). Jamás contiene `.m3u8`/`.mp4` ni tokens.
@immutable
class TvCatalogEmbed {
  const TvCatalogEmbed({
    required this.provider,
    required this.embedHost,
    required this.embedUrl,
    this.lang = 'latino',
    this.qualityLabel = 'HD',
  });

  final String provider;
  final String embedHost;
  final String embedUrl;
  final String lang;
  final String qualityLabel;

  Map<String, Object?>? toCleanJson() {
    final cleanUrl = InutixTvCatalogCacheClient.sanitizePublicCatalogUrl(embedUrl);
    final cleanHost = embedHost.trim().toLowerCase();
    final cleanProv = provider.trim().toLowerCase();
    if (cleanUrl == null || cleanHost.isEmpty || cleanProv.isEmpty) return null;
    final cleanLang = lang.trim().toLowerCase();
    return <String, Object?>{
      'provider': cleanProv,
      'embedHost': cleanHost,
      'embedUrl': cleanUrl,
      'lang': cleanLang.isEmpty ? 'latino' : cleanLang,
      if (qualityLabel.trim().isNotEmpty) 'qualityLabel': qualityLabel.trim(),
    };
  }

  static TvCatalogEmbed? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw.cast<String, dynamic>();
    final url = InutixTvCatalogCacheClient.sanitizePublicCatalogUrl(
      m['embedUrl']?.toString(),
    );
    final host = (m['embedHost'] ?? '').toString().trim().toLowerCase();
    final provider = (m['provider'] ?? '').toString().trim().toLowerCase();
    if (url == null || host.isEmpty) return null;
    return TvCatalogEmbed(
      provider: provider.isEmpty ? 'shared' : provider,
      embedHost: host,
      embedUrl: url,
      lang: (m['lang'] ?? 'latino').toString().trim().toLowerCase(),
      qualityLabel: (m['qualityLabel'] ?? 'HD').toString().trim(),
    );
  }
}

/// Mapeo limpio título ↔ proveedor (sin streams).
@immutable
class TvCatalogProviderMapping {
  const TvCatalogProviderMapping({
    required this.provider,
    required this.slug,
    this.pageUrl = '',
  });

  final String provider;
  final String slug;
  final String pageUrl;

  Map<String, Object?>? toCleanJson() {
    final p = provider.trim().toLowerCase();
    final s = slug.trim();
    if (p.isEmpty || s.isEmpty) return null;
    final cleanPage = InutixTvCatalogCacheClient.sanitizePublicCatalogUrl(pageUrl);
    if (cleanPage == null) return null;
    return <String, Object?>{
      'provider': p,
      'slug': s,
      'pageUrl': cleanPage,
    };
  }
}

/// Episodio (o película con `season=0, episode=0`) dentro de un registro de título.
@immutable
class TvCatalogEpisodeRecord {
  const TvCatalogEpisodeRecord({
    required this.season,
    required this.episode,
    this.title = '',
    this.embeds = const <TvCatalogEmbed>[],
  });

  final int season;
  final int episode;
  final String title;
  final List<TvCatalogEmbed> embeds;
}

/// Registro compartido devuelto por `GET /v1/tv/catalog/title/{key}`.
@immutable
class TvCatalogTitleRecord {
  const TvCatalogTitleRecord({
    required this.titleKey,
    this.tmdbId,
    required this.mediaType,
    required this.title,
    this.year = '',
    this.poster = '',
    this.backdrop = '',
    this.overview = '',
    this.seasonCount = 0,
    this.providerMappings = const <TvCatalogProviderMapping>[],
    this.episodes = const <TvCatalogEpisodeRecord>[],
  });

  final String titleKey;
  final int? tmdbId;
  final String mediaType;
  final String title;
  final String year;
  final String poster;
  final String backdrop;
  final String overview;
  final int seasonCount;
  final List<TvCatalogProviderMapping> providerMappings;
  final List<TvCatalogEpisodeRecord> episodes;

  /// Devuelve los embeds limpios que coinciden con `(season, episode)`
  /// (o todos los embeds de película cuando `season == 0 && episode == 0`).
  List<TvCatalogEmbed> embedsFor({int season = 0, int episode = 0}) {
    final out = <TvCatalogEmbed>[];
    final seen = <String>{};
    for (final ep in episodes) {
      if (ep.season == season && ep.episode == episode) {
        for (final e in ep.embeds) {
          if (seen.add(e.embedUrl)) out.add(e);
        }
      }
    }
    return out;
  }
}

/// Cliente de caché compartida de búsquedas VOD/Anime para Inutix TV:
///  - `GET  /v1/tv/catalog/search?q=<q>&type=<all|movies|series|anime>&lang=<es|en>`
///  - `POST /v1/tv/catalog/contribute`
///
/// Reglas de higiene y resiliencia (mismo rigor que `InutixCatalogCacheClient` de Music):
///  - Solo metadatos públicos limpios (`https://` público). **NUNCA** contribuye
///    enlaces de stream (`.m3u8`, `.mp4`, `.ts`, `.mkv`, `.mpd`, `/videoplayback`),
///    URLs firmadas o con IP-lock (`ip`, `sig`, `token`, `expire`, `key`, `hash`, etc.).
///  - Timeout estricto (`1.5 s`), failover `LAN → api.inutix.com → backup.inutix.com`
///    y circuit breaker de 5 minutos (2 fallos consecutivos).
///  - Reinicio automático de sockets HTTP y circuit breaker en handoff Wi-Fi ↔ 4G/5G.
class InutixTvCatalogCacheClient {
  InutixTvCatalogCacheClient({
    List<String>? baseUrls,
    String Function()? bearerTokenProvider,
    TvCatalogHttpGet? httpGet,
    TvCatalogHttpPost? httpPost,
    DateTime Function()? clock,
    this.requestTimeout = const Duration(milliseconds: 1500),
    this.contributeTimeout = const Duration(seconds: 4),
    this.circuitCooldown = const Duration(minutes: 5),
  })  : _explicitBaseUrls = baseUrls,
        _bearerTokenProvider = bearerTokenProvider ?? _defaultTokenProvider,
        _httpGet = httpGet ?? _defaultHttpGet,
        _httpPost = httpPost ?? _defaultHttpPost,
        _clock = clock ?? DateTime.now {
    NetworkConfigService.instance.registerHttpClientResetter(
      'tv_catalog_cache',
      resetSharedHttpClient,
    );
    NetworkConfigService.instance.registerIpCacheInvalidator(
      'tv_catalog_cache_cb',
      resetCircuitBreaker,
    );
  }

  static final InutixTvCatalogCacheClient instance =
      InutixTvCatalogCacheClient();

  static const int _maxContributeBytes = 60 * 1024; // Cap servidor: 64 KB.
  static const int _failuresToTripCircuit = 2;
  static const Duration _contributeDedupeTtl = Duration(minutes: 10);
  static final Object _embedCollectorZoneKey = Object();

  /// Ejecuta [action] dentro de una `Zone` con un colector aislado de embeds
  /// públicos limpios verificados (100% seguro ante precargas concurrentes).
  static Future<T> runWithEmbedCollector<T>(
    List<TvCatalogEmbed> collector,
    Future<T> Function() action,
  ) {
    return runZoned(
      action,
      zoneValues: <Object?, Object?>{_embedCollectorZoneKey: collector},
    );
  }

  /// Registra un embed limpio verificado dentro del colector de la `Zone` activa.
  static void recordVerifiedEmbedInZone(TvCatalogEmbed embed) {
    final raw = Zone.current[_embedCollectorZoneKey];
    if (raw is! List<TvCatalogEmbed>) return;
    final cleanUrl = sanitizePublicCatalogUrl(embed.embedUrl);
    if (cleanUrl == null) return;
    if (raw.any((e) => e.embedUrl == cleanUrl)) return;
    raw.add(
      TvCatalogEmbed(
        provider: embed.provider.trim().toLowerCase(),
        embedHost: embed.embedHost.trim().toLowerCase(),
        embedUrl: cleanUrl,
        lang: embed.lang.trim().toLowerCase().isEmpty
            ? 'latino'
            : embed.lang.trim().toLowerCase(),
        qualityLabel: embed.qualityLabel.trim().isEmpty
            ? 'HD'
            : embed.qualityLabel.trim(),
      ),
    );
  }

  /// Extrae un `tmdbId` numérico si existe en `item.slug` o `item.id`.
  static int? extractTmdbId(VodItem item) {
    final slugMatch = RegExp(
      r'(?:^|/)(?:movies|series|pelicula|serie|tv)/(\d{2,9})(?:/|$)',
      caseSensitive: false,
    ).firstMatch(item.slug.trim());
    if (slugMatch != null) {
      return int.tryParse(slugMatch.group(1)!);
    }
    final idMatch = RegExp(
      r'^(?:tmdb|pos|poseidon)[_-](\d{2,9})$',
      caseSensitive: false,
    ).firstMatch(item.id.trim());
    if (idMatch != null) {
      return int.tryParse(idMatch.group(1)!);
    }
    return null;
  }

  /// Construye la URL pública canónica (`https://`) de la ficha de un título
  /// en su proveedor de origen para cumplir la validación estricta de
  /// `providerMappings[*].pageUrl` en `/v1/tv/catalog/contribute`.
  static String? canonicalProviderPageUrl(
    String provider,
    String slug, {
    bool isSeries = false,
  }) {
    final s = slug.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('https://') || s.startsWith('http://')) {
      return sanitizePublicCatalogUrl(s);
    }
    final cleanSlug = s.replaceAll(RegExp(r'^/+|/+$'), '');
    if (cleanSlug.isEmpty) return null;
    final cfg = RemoteProvidersConfig.instance;
    final p = provider.trim().toLowerCase();

    String baseFor(List<String> mirrors) {
      if (mirrors.isEmpty) return '';
      final raw = mirrors.first.trim();
      return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
    }

    String? candidate;
    switch (p) {
      case 'poseidon':
        final base = baseFor(cfg.poseidonMirrors);
        if (base.isEmpty) return null;
        final path = cleanSlug.startsWith('movies/') ||
                cleanSlug.startsWith('series/') ||
                cleanSlug.startsWith('pelicula/') ||
                cleanSlug.startsWith('serie/')
            ? cleanSlug
            : '${isSeries ? 'series' : 'movies'}/$cleanSlug';
        candidate = '$base/$path';
      case 'pelisflix':
        final base = baseFor(cfg.pelisflixMirrors);
        if (base.isEmpty) return null;
        candidate = '$base/${isSeries ? 'serie' : 'pelicula'}/$cleanSlug/';
      case 'serieskao':
        final base = cfg.seriesKaoBaseUrl.endsWith('/')
            ? cfg.seriesKaoBaseUrl.substring(0, cfg.seriesKaoBaseUrl.length - 1)
            : cfg.seriesKaoBaseUrl;
        if (base.isEmpty) return null;
        candidate = '$base/${isSeries ? 'serie' : 'pelicula'}/$cleanSlug';
      case 'jkanime':
        final base = cfg.jkAnimeBaseUrl.endsWith('/')
            ? cfg.jkAnimeBaseUrl.substring(0, cfg.jkAnimeBaseUrl.length - 1)
            : cfg.jkAnimeBaseUrl;
        if (base.isEmpty) return null;
        candidate = '$base/$cleanSlug/';
      case 'tioanime':
        final base = cfg.tioAnimeBaseUrl.endsWith('/')
            ? cfg.tioAnimeBaseUrl.substring(0, cfg.tioAnimeBaseUrl.length - 1)
            : cfg.tioAnimeBaseUrl;
        if (base.isEmpty) return null;
        candidate = '$base/anime/$cleanSlug';
      default:
        return null;
    }
    return sanitizePublicCatalogUrl(candidate);
  }

  /// Clave estable para `/v1/tv/catalog/title/{key}`:
  /// - Numérica TMDB (`27205`) si está disponible.
  /// - Alterna `slug:<provider>:<slug>` para animes/títulos sin TMDB resuelto.
  static String titleKeyFor(VodItem item) {
    final tmdbId = extractTmdbId(item);
    if (tmdbId != null && tmdbId > 0) return '$tmdbId';
    final prov = item.provider.trim().toLowerCase().replaceAll(
          RegExp(r'[^a-z0-9_-]'),
          '',
        );
    final rawSlug = item.slug.trim().isNotEmpty ? item.slug.trim() : item.title;
    final cleanSlug = rawSlug
        .toLowerCase()
        .replaceAll(RegExp(r'^https?://[^/]+/'), '')
        .replaceAll(RegExp(r'[^a-z0-9/_-]+'), '-')
        .replaceAll(RegExp(r'^[/-]+|[/-]+$'), '');
    if (cleanSlug.isEmpty) return '';
    final effProv = prov.isEmpty ? 'tv' : prov;
    final safeSlug =
        cleanSlug.length > 96 ? cleanSlug.substring(0, 96) : cleanSlug;
    return 'slug:$effProv:${safeSlug.replaceAll('/', '-')}';
  }

  static const Set<String> _forbiddenQueryKeys = <String>{
    'ip',
    'sig',
    's',
    'n',
    'token',
    'expire',
    'expires',
    'exp',
    'key',
    'signature',
    'hash',
    'md5',
    'auth',
    'sp',
    'ot',
    'ote',
    'jwt',
    'sid',
    'lsig',
  };

  static const List<String> _forbiddenMediaExtensions = <String>[
    '.m3u8',
    '.mp4',
    '.ts',
    '.mkv',
    '.mpd',
    '.webm',
  ];

  static HttpClient? _sharedHttpClient;

  static HttpClient _client() {
    final existing = _sharedHttpClient;
    if (existing != null) return existing;
    final c = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 1500)
      ..idleTimeout = const Duration(seconds: 20)
      ..maxConnectionsPerHost = 2;
    NetworkConfigService.instance.apply(
      c,
      connectTimeout: const Duration(milliseconds: 1500),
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

  static String _defaultTokenProvider() {
    return InutilAuthService.instance.currentUser?.idToken.trim() ?? '';
  }

  static bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST');

  /// Sanitizador estricto: devuelve [raw] únicamente si es una URL `https://`
  /// pública sin rutas multimedia directas ni parámetros de firma/IP-lock.
  static String? sanitizePublicCatalogUrl(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final host = uri.host.toLowerCase();
    if (_isPrivateOrLocalHost(host)) return null;
    if (host.contains('googlevideo.com')) return null;

    final path = uri.path.toLowerCase();
    if (path.contains('/videoplayback')) return null;
    for (final ext in _forbiddenMediaExtensions) {
      if (path.endsWith(ext) || path.contains('$ext/')) return null;
    }
    for (final key in uri.queryParameters.keys) {
      if (_forbiddenQueryKeys.contains(key.toLowerCase())) {
        return null;
      }
    }
    return trimmed;
  }

  static bool _isPrivateOrLocalHost(String host) {
    final clean = host.startsWith('[') && host.endsWith(']')
        ? host.substring(1, host.length - 1)
        : host;
    if (clean == 'localhost' ||
        clean.endsWith('.localhost') ||
        clean.endsWith('.local') ||
        clean == '::1' ||
        clean.startsWith('fe80:') ||
        clean.startsWith('fc') ||
        clean.startsWith('fd') ||
        !clean.contains('.')) {
      return true;
    }
    final ipv4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$')
        .firstMatch(clean);
    if (ipv4 != null) {
      final a = int.tryParse(ipv4.group(1)!) ?? -1;
      final b = int.tryParse(ipv4.group(2)!) ?? -1;
      if (a == 10 ||
          a == 127 ||
          a == 0 ||
          (a == 169 && b == 254) ||
          (a == 192 && b == 168) ||
          (a == 172 && b >= 16 && b <= 31) ||
          (a == 100 && b >= 64 && b <= 127)) {
        return true;
      }
    }
    return false;
  }

  final List<String>? _explicitBaseUrls;
  final String Function() _bearerTokenProvider;
  final TvCatalogHttpGet _httpGet;
  final TvCatalogHttpPost _httpPost;
  final DateTime Function() _clock;
  final Duration requestTimeout;
  final Duration contributeTimeout;
  final Duration circuitCooldown;

  final Map<String, DateTime> _recentContributions = {};
  final Map<String, TvVerifiedSectionSnapshot> _verifiedCache = {};
  final Set<String> _verifiedPrefsLoaded = {};
  final Map<String, Future<TvVerifiedSectionSnapshot?>> _inFlightVerified = {};
  int _consecutiveFailures = 0;
  DateTime? _circuitOpenUntil;

  static const Duration _defaultVerifiedTtl = Duration(minutes: 30);
  static const String _verifiedPrefsPrefix = 'inutix_tv_verified_sec_v1_';

  List<String> _effectiveBaseUrls() {
    final explicit = _explicitBaseUrls;
    if (explicit != null) return explicit;
    final urls = <String>[];
    if (FirebaseConfig.relayUsable && FirebaseConfig.relayHost.isNotEmpty) {
      urls.add('http://${FirebaseConfig.relayHost}:${FirebaseConfig.relayPort}');
    }
    for (final u in FirebaseConfig.mediaVaultBaseUrls) {
      if (!urls.contains(u)) urls.add(u);
    }
    if (urls.isEmpty && _bearerTokenProvider().trim().isNotEmpty) {
      urls.add('https://api.inutix.com');
      urls.add('https://backup.inutix.com');
    }
    return urls;
  }

  bool get isCircuitOpen {
    final until = _circuitOpenUntil;
    if (until == null) return false;
    if (_clock().isAfter(until)) {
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

  /// Consulta `GET /v1/tv/catalog/search`.
  /// Devuelve `null` en `204 MISS`, sin sesión, circuito abierto o error de red
  /// para que el llamante lance los scrapers normales sin penalización.
  Future<List<VodItem>?> lookupSearch({
    required String query,
    String type = 'all',
    String lang = 'es',
  }) async {
    final normalizedQuery = query.trim();
    if (normalizedQuery.isEmpty || isCircuitOpen) return null;
    final token = _bearerTokenProvider().trim();
    if (token.isEmpty) return null;
    final hosts = _effectiveBaseUrls();
    if (hosts.isEmpty) return null;

    final apiType = _normalizeType(type);
    final normalizedLang = lang.toLowerCase().startsWith('en') ? 'en' : 'es';
    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'Accept': 'application/json',
    };

    var hadFailure = false;
    for (final base in hosts) {
      final cleanBase =
          base.endsWith('/') ? base.substring(0, base.length - 1) : base;
      final baseUri = Uri.tryParse(cleanBase);
      if (baseUri == null) continue;
      final uri = baseUri.replace(
        path: '/v1/tv/catalog/search',
        queryParameters: <String, String>{
          'q': normalizedQuery,
          'type': apiType,
          'lang': normalizedLang,
        },
      );
      try {
        final resp = await _httpGet(uri, headers, requestTimeout);
        if (resp.statusCode == 204 || resp.statusCode == 404) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          if (!_isFlutterTest) {
            debugPrint(
              '[InutixTvCatalogCache] MISS (${resp.statusCode}) type=$apiType q="$normalizedQuery"',
            );
          }
          return null;
        }
        if (resp.statusCode == 200) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          final items = _parseSearchItems(resp.body);
          if (items != null && items.isNotEmpty) {
            if (!_isFlutterTest) {
              debugPrint(
                '[InutixTvCatalogCache] HIT type=$apiType q="$normalizedQuery" count=${items.length}',
              );
            }
            return items;
          }
          return null;
        }
        if (resp.statusCode == 401 || resp.statusCode == 403) {
          return null;
        }
        hadFailure = true;
      } catch (_) {
        hadFailure = true;
      }
    }

    if (hadFailure) _recordFailure();
    return null;
  }

  /// Contribuye en segundo plano metadatos públicos limpios (sin URLs de video
  /// ni tokens) a `POST /v1/tv/catalog/contribute`. Nunca lanza excepción.
  Future<bool> contributeSearch({
    required String query,
    required List<VodItem> items,
    String type = 'all',
    String lang = 'es',
  }) async {
    final normalizedQuery = query.trim();
    if (normalizedQuery.isEmpty || items.isEmpty || isCircuitOpen) return false;
    final token = _bearerTokenProvider().trim();
    if (token.isEmpty) return false;
    final hosts = _effectiveBaseUrls();
    if (hosts.isEmpty) return false;

    final apiType = _normalizeType(type);
    final normalizedLang = lang.toLowerCase().startsWith('en') ? 'en' : 'es';
    final dedupeKey = '$apiType|$normalizedLang|${normalizedQuery.toLowerCase()}';
    final now = _clock();
    final prev = _recentContributions[dedupeKey];
    if (prev != null && now.difference(prev) < _contributeDedupeTtl) {
      return false;
    }

    final serialized = <Map<String, Object?>>[];
    for (final item in items.take(24)) {
      final clean = serializeCleanVodItem(item);
      if (clean != null) serialized.add(clean);
    }
    if (serialized.isEmpty) return false;

    var payload = <String, Object?>{
      'search': <String, Object?>{
        'q': normalizedQuery,
        'type': apiType,
        'lang': normalizedLang,
        'items': serialized,
      },
    };
    var encoded = jsonEncode(payload);
    if (utf8.encode(encoded).length > _maxContributeBytes) {
      payload = <String, Object?>{
        'search': <String, Object?>{
          'q': normalizedQuery,
          'type': apiType,
          'lang': normalizedLang,
          'items': serialized.take(12).toList(growable: false),
        },
      };
      encoded = jsonEncode(payload);
      if (utf8.encode(encoded).length > _maxContributeBytes) return false;
    }

    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };

    var hadFailure = false;
    for (final base in hosts) {
      final cleanBase =
          base.endsWith('/') ? base.substring(0, base.length - 1) : base;
      final uri = Uri.tryParse('$cleanBase/v1/tv/catalog/contribute');
      if (uri == null) continue;
      try {
        final status = await _httpPost(uri, headers, encoded, contributeTimeout);
        if (status == 202 || status == 200) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          if (_recentContributions.length >= 120) {
            _recentContributions.clear();
          }
          _recentContributions[dedupeKey] = now;
          if (!_isFlutterTest) {
            debugPrint(
              '[InutixTvCatalogCache] contribute OK type=$apiType q="$normalizedQuery" count=${serialized.length} (status=$status)',
            );
          }
          return true;
        }
        if (status == 400 ||
            status == 401 ||
            status == 403 ||
            status == 413 ||
            status == 429) {
          if (!_isFlutterTest) {
            debugPrint(
              '[InutixTvCatalogCache] contribute search rejected status=$status q="$normalizedQuery"',
            );
          }
          return false;
        }
        hadFailure = true;
      } catch (e) {
        hadFailure = true;
        if (!_isFlutterTest) {
          debugPrint(
            '[InutixTvCatalogCache] contribute search err (${e.runtimeType}) q="$normalizedQuery"',
          );
        }
      }
    }

    if (hadFailure) _recordFailure();
    return false;
  }

  /// Consulta `GET /v1/tv/catalog/title/{tmdbId|slug:<prov>:<slug>}` para
  /// obtener metadatos + embeds públicos limpios sin raspar HTML del proveedor.
  Future<TvCatalogTitleRecord?> lookupTitle({
    required VodItem item,
    VodEpisode? episode,
  }) async {
    if (isCircuitOpen) return null;
    if (item.provider == 'adult' ||
        item.provider == 'eporner' ||
        item.provider == 'xvideos') {
      return null;
    }
    final key = titleKeyFor(item);
    if (key.isEmpty) return null;
    final token = _bearerTokenProvider().trim();
    if (token.isEmpty) return null;
    final hosts = _effectiveBaseUrls();
    if (hosts.isEmpty) return null;

    final mediaType = item.isAnime
        ? 'anime'
        : (item.isSeries ? 'tv' : 'movie');
    final qp = <String, String>{
      'mediaType': mediaType,
      if (episode != null) 'season': '${episode.seasonNumber}',
      if (episode != null) 'episode': '${episode.episodeNumber}',
    };
    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'Accept': 'application/json',
    };

    var hadFailure = false;
    for (final base in hosts) {
      final cleanBase =
          base.endsWith('/') ? base.substring(0, base.length - 1) : base;
      final baseUri = Uri.tryParse(cleanBase);
      if (baseUri == null) continue;
      final uri = baseUri.replace(
        path: '/v1/tv/catalog/title/$key',
        queryParameters: qp,
      );
      try {
        final resp = await _httpGet(uri, headers, requestTimeout);
        if (resp.statusCode == 204 || resp.statusCode == 404) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          if (!_isFlutterTest) {
            debugPrint(
              '[InutixTvCatalogCache] title MISS (${resp.statusCode}) key=$key',
            );
          }
          return null;
        }
        if (resp.statusCode == 200) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          final rec = _parseTitleRecord(key, resp.body);
          if (rec != null) {
            final epEmbeds = rec.embedsFor(
              season: episode?.seasonNumber ?? 0,
              episode: episode?.episodeNumber ?? 0,
            );
            if (!_isFlutterTest) {
              debugPrint(
                '[InutixTvCatalogCache] title HIT key=$key embeds=${epEmbeds.length}',
              );
            }
            return rec;
          }
          return null;
        }
        if (resp.statusCode == 401 || resp.statusCode == 403) {
          return null;
        }
        hadFailure = true;
      } catch (_) {
        hadFailure = true;
      }
    }

    if (hadFailure) _recordFailure();
    return null;
  }

  /// Contribuye metadatos + embeds públicos limpios de un título/episodio a
  /// `POST /v1/tv/catalog/contribute` (`{ "title": { ... } }`).
  /// Garantiza higiene estricta: **jamás** envía `.m3u8`/`.mp4` ni tokens.
  Future<bool> contributeTitle({
    required VodItem item,
    VodEpisode? episode,
    required List<TvCatalogEmbed> embeds,
    List<TvCatalogProviderMapping>? providerMappings,
  }) async {
    if (isCircuitOpen) return false;
    if (item.provider == 'adult' ||
        item.provider == 'eporner' ||
        item.provider == 'xvideos') {
      return false;
    }
    final key = titleKeyFor(item);
    if (key.isEmpty) return false;
    final token = _bearerTokenProvider().trim();
    if (token.isEmpty) return false;
    final hosts = _effectiveBaseUrls();
    if (hosts.isEmpty) return false;

    final cleanEmbeds = <Map<String, Object?>>[];
    final seenUrls = <String>{};
    for (final e in embeds) {
      final j = e.toCleanJson();
      if (j != null && seenUrls.add(j['embedUrl'] as String)) {
        cleanEmbeds.add(j);
        if (cleanEmbeds.length >= 12) break;
      }
    }
    if (cleanEmbeds.isEmpty) return false;

    final season = episode?.seasonNumber ?? 0;
    final epNum = episode?.episodeNumber ?? 0;
    final dedupeKey = 'title|$key|s${season}e$epNum';
    final now = _clock();
    final prev = _recentContributions[dedupeKey];
    if (prev != null && now.difference(prev) < _contributeDedupeTtl) {
      return false;
    }

    final tmdbId = extractTmdbId(item);
    final mediaType = item.isAnime
        ? 'anime'
        : (item.isSeries ? 'tv' : 'movie');
    final poster = sanitizePublicCatalogUrl(item.poster) ?? '';
    final backdrop = sanitizePublicCatalogUrl(item.backdrop) ?? '';
    final overview = item.overview.trim();
    final cleanOverview =
        overview.length > 360 ? overview.substring(0, 360) : overview;

    final mappings = <Map<String, Object?>>[];
    if (providerMappings != null) {
      for (final m in providerMappings) {
        final j = m.toCleanJson();
        if (j != null) mappings.add(j);
      }
    } else if (item.provider.trim().isNotEmpty && item.slug.trim().isNotEmpty) {
      final pageUrl = canonicalProviderPageUrl(
        item.provider,
        item.slug,
        isSeries: item.isSeries,
      );
      if (pageUrl != null) {
        final m = TvCatalogProviderMapping(
          provider: item.provider,
          slug: item.slug,
          pageUrl: pageUrl,
        ).toCleanJson();
        if (m != null) mappings.add(m);
      }
    }

    final titleObj = <String, Object?>{
      'titleKey': key,
      if (tmdbId != null && tmdbId > 0) 'tmdbId': tmdbId,
      'mediaType': mediaType,
      'title': item.title.trim(),
      if (item.year.trim().isNotEmpty) 'year': item.year.trim(),
      if (poster.isNotEmpty) 'poster': poster,
      if (backdrop.isNotEmpty) 'backdrop': backdrop,
      if (cleanOverview.isNotEmpty) 'overview': cleanOverview,
      if (item.seasonCount > 0) 'seasonCount': item.seasonCount,
      if (mappings.isNotEmpty) 'providerMappings': mappings,
      'episodes': <Map<String, Object?>>[
        <String, Object?>{
          'season': season,
          'episode': epNum,
          if (episode != null && episode.title.trim().isNotEmpty)
            'title': episode.title.trim(),
          'embeds': cleanEmbeds,
        },
      ],
    };

    final encoded = jsonEncode(<String, Object?>{'title': titleObj});
    if (utf8.encode(encoded).length > _maxContributeBytes) return false;

    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };

    var hadFailure = false;
    for (final base in hosts) {
      final cleanBase =
          base.endsWith('/') ? base.substring(0, base.length - 1) : base;
      final uri = Uri.tryParse('$cleanBase/v1/tv/catalog/contribute');
      if (uri == null) continue;
      try {
        final status = await _httpPost(uri, headers, encoded, contributeTimeout);
        if (status == 202 || status == 200) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          if (_recentContributions.length >= 120) {
            _recentContributions.clear();
          }
          _recentContributions[dedupeKey] = now;
          if (!_isFlutterTest) {
            debugPrint(
              '[InutixTvCatalogCache] contribute title OK key=$key embeds=${cleanEmbeds.length} (status=$status)',
            );
          }
          return true;
        }
        if (status == 400 ||
            status == 401 ||
            status == 403 ||
            status == 413 ||
            status == 429) {
          if (!_isFlutterTest) {
            debugPrint(
              '[InutixTvCatalogCache] contribute title rejected status=$status key=$key',
            );
          }
          return false;
        }
        hadFailure = true;
      } catch (e) {
        hadFailure = true;
        if (!_isFlutterTest) {
          debugPrint(
            '[InutixTvCatalogCache] contribute title err (${e.runtimeType}) key=$key',
          );
        }
      }
    }

    if (hadFailure) _recordFailure();
    return false;
  }

  static TvCatalogTitleRecord? _parseTitleRecord(
    String fallbackKey,
    String rawBody,
  ) {
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map) return null;
      final root = decoded.cast<String, dynamic>();
      final m = root['title'] is Map
          ? (root['title'] as Map).cast<String, dynamic>()
          : root;
      final title = (m['title'] ?? '').toString().trim();
      if (title.isEmpty) return null;

      final mappings = <TvCatalogProviderMapping>[];
      if (m['providerMappings'] is List) {
        for (final raw in m['providerMappings'] as List) {
          if (raw is! Map) continue;
          final p = (raw['provider'] ?? '').toString().trim();
          final s = (raw['slug'] ?? '').toString().trim();
          if (p.isNotEmpty && s.isNotEmpty) {
            mappings.add(
              TvCatalogProviderMapping(
                provider: p,
                slug: s,
                pageUrl: sanitizePublicCatalogUrl(raw['pageUrl']?.toString()) ?? '',
              ),
            );
          }
        }
      }

      final episodes = <TvCatalogEpisodeRecord>[];
      if (m['episodes'] is List) {
        for (final rawEp in m['episodes'] as List) {
          if (rawEp is! Map) continue;
          final em = rawEp.cast<String, dynamic>();
          final embeds = <TvCatalogEmbed>[];
          if (em['embeds'] is List) {
            for (final rawEmb in em['embeds'] as List) {
              final parsed = TvCatalogEmbed.fromJson(rawEmb);
              if (parsed != null) embeds.add(parsed);
            }
          }
          episodes.add(
            TvCatalogEpisodeRecord(
              season: (em['season'] as num?)?.toInt() ?? 0,
              episode: (em['episode'] as num?)?.toInt() ?? 0,
              title: (em['title'] ?? '').toString().trim(),
              embeds: List<TvCatalogEmbed>.unmodifiable(embeds),
            ),
          );
        }
      }

      return TvCatalogTitleRecord(
        titleKey: (m['titleKey'] ?? fallbackKey).toString().trim(),
        tmdbId: (m['tmdbId'] as num?)?.toInt(),
        mediaType: (m['mediaType'] ?? 'movie').toString().trim().toLowerCase(),
        title: title,
        year: (m['year'] ?? '').toString().trim(),
        poster: sanitizePublicCatalogUrl(m['poster']?.toString()) ?? '',
        backdrop: sanitizePublicCatalogUrl(m['backdrop']?.toString()) ?? '',
        overview: (m['overview'] ?? '').toString().trim(),
        seasonCount: (m['seasonCount'] as num?)?.toInt() ?? 0,
        providerMappings: List<TvCatalogProviderMapping>.unmodifiable(mappings),
        episodes: List<TvCatalogEpisodeRecord>.unmodifiable(episodes),
      );
    } catch (_) {
      return null;
    }
  }

  /// Serializa únicamente metadatos públicos limpios de [item].
  /// Jamás incluye `sources` ni enlaces multimedia directos/firmados.
  @visibleForTesting
  static Map<String, Object?>? serializeCleanVodItem(VodItem item) {
    final title = item.title.trim();
    final id = item.id.trim();
    if (title.isEmpty || id.isEmpty) return null;
    // Nunca contribuir elementos de bóveda privada/adultos.
    if (item.provider == 'adult' || item.provider == 'eporner' || item.provider == 'xvideos') {
      return null;
    }

    final poster = sanitizePublicCatalogUrl(item.poster) ?? '';
    final backdrop = sanitizePublicCatalogUrl(item.backdrop) ?? '';
    final overview = item.overview.trim();
    final cleanOverview =
        overview.length > 360 ? overview.substring(0, 360) : overview;

    final mediaType = item.isAnime
        ? 'anime'
        : (item.isSeries ? 'tv' : 'movie');

    // Sanitizar slug: si es una URL completa, validarla como HTTPS pública no-media.
    var slug = item.slug.trim();
    if (slug.startsWith('http://') || slug.startsWith('https://')) {
      slug = sanitizePublicCatalogUrl(slug) ?? '';
    }

    return <String, Object?>{
      'id': id,
      'mediaType': mediaType,
      'title': title,
      if (item.year.trim().isNotEmpty) 'year': item.year.trim(),
      if (poster.isNotEmpty) 'poster': poster,
      if (backdrop.isNotEmpty) 'backdrop': backdrop,
      if (cleanOverview.isNotEmpty) 'overview': cleanOverview,
      if (item.genre.trim().isNotEmpty) 'genre': item.genre.trim(),
      if (item.rating.trim().isNotEmpty) 'rating': item.rating.trim(),
      if (item.duration.trim().isNotEmpty) 'duration': item.duration.trim(),
      'isSeries': item.isSeries,
      'isAnime': item.isAnime,
      if (item.provider.trim().isNotEmpty) 'provider': item.provider.trim(),
      if (slug.isNotEmpty) 'slug': slug,
      if (item.quality.trim().isNotEmpty) 'quality': item.quality.trim(),
      if (item.seasonCount > 0) 'seasonCount': item.seasonCount,
    };
  }

  static List<VodItem>? _parseSearchItems(String rawBody) {
    try {
      final decoded = jsonDecode(rawBody);
      final List<dynamic>? rawList;
      if (decoded is Map<String, dynamic>) {
        if (decoded['items'] is List) {
          rawList = decoded['items'] as List<dynamic>;
        } else if (decoded['search'] is Map &&
            (decoded['search'] as Map)['items'] is List) {
          rawList = (decoded['search'] as Map)['items'] as List<dynamic>;
        } else {
          rawList = null;
        }
      } else if (decoded is List) {
        rawList = decoded;
      } else {
        rawList = null;
      }
      if (rawList == null || rawList.isEmpty) return null;

      final out = <VodItem>[];
      for (final raw in rawList) {
        if (raw is! Map) continue;
        final m = raw.cast<String, dynamic>();
        final title = (m['title'] ?? '').toString().trim();
        final id = (m['id'] ?? '').toString().trim();
        final tmdbId = (m['tmdbId'] ?? '').toString().trim();
        final provider = (m['provider'] ?? '').toString().trim();
        final slug = (m['slug'] ?? '').toString().trim();
        final effectiveId = id.isNotEmpty
            ? id
            : (tmdbId.isNotEmpty
                ? 'tmdb_$tmdbId'
                : (slug.isNotEmpty
                    ? '${provider.isNotEmpty ? provider : 'tv'}_$slug'
                    : '${provider.isNotEmpty ? provider : 'tv'}_${title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_')}'));
        if (title.isEmpty || effectiveId.isEmpty) continue;

        final mediaType = (m['mediaType'] ?? '').toString().trim().toLowerCase();
        final isAnime = m['isAnime'] == true || mediaType == 'anime';
        final isSeries =
            m['isSeries'] == true || mediaType == 'tv' || mediaType == 'series' || isAnime;

        final poster =
            sanitizePublicCatalogUrl(m['poster']?.toString()) ?? '';
        final backdrop =
            sanitizePublicCatalogUrl(m['backdrop']?.toString()) ?? '';

        var genre = (m['genre'] ?? '').toString().trim();
        if (genre.isEmpty && m['genres'] is List) {
          genre = (m['genres'] as List)
              .map((g) => g?.toString().trim() ?? '')
              .where((g) => g.isNotEmpty)
              .join(' · ');
        }

        out.add(
          VodItem(
            id: effectiveId,
            title: title,
            poster: poster,
            backdrop: backdrop,
            overview: (m['overview'] ?? '').toString().trim(),
            year: (m['year'] ?? '').toString().trim(),
            genre: genre,
            rating: (m['rating'] ?? '').toString().trim(),
            duration: (m['duration'] ?? '').toString().trim(),
            isSeries: isSeries,
            isAnime: isAnime,
            provider: (m['provider'] ?? '').toString().trim(),
            slug: (m['slug'] ?? '').toString().trim(),
            quality: (m['quality'] ?? '').toString().trim(),
            seasonCount: (m['seasonCount'] as num?)?.toInt() ?? 0,
          ),
        );
      }
      return out.isEmpty ? null : out;
    } catch (_) {
      return null;
    }
  }

  static String _normalizeType(String raw) => switch (raw.trim().toLowerCase()) {
        'movies' || 'movie' => 'movies',
        'series' || 'tv' => 'series',
        'anime' => 'anime',
        _ => 'all',
      };

  static String _normalizeVerifiedSection(String raw) =>
      switch (raw.trim().toLowerCase()) {
        'movies' || 'movie' || 'cine' => 'movies',
        'series' || 'tv' => 'series',
        'anime' => 'anime',
        _ => 'home',
      };

  /// Devuelve el último snapshot verificado ya cargado en memoria para [section].
  TvVerifiedSectionSnapshot? cachedVerifiedSection(String section) {
    return _verifiedCache[_normalizeVerifiedSection(section)];
  }

  /// Consulta `GET /v1/tv/catalog/verified?section=home|movies|series|anime`
  /// (Bearer Auth, `ETag` / `If-None-Match` → `304 Not Modified`, TTL 30 min,
  /// failover `LAN → api.inutix.com → backup.inutix.com`, persistido en disco).
  Future<TvVerifiedSectionSnapshot?> lookupVerifiedSection(
    String section, {
    bool forceRefresh = false,
  }) async {
    final sec = _normalizeVerifiedSection(section);
    await _ensureVerifiedPrefsLoaded(sec);

    final cached = _verifiedCache[sec];
    final now = _clock();
    if (!forceRefresh && cached != null && now.isBefore(cached.expiresAt)) {
      return cached;
    }
    if (isCircuitOpen) return cached;

    final token = _bearerTokenProvider().trim();
    if (token.isEmpty) return cached;
    final hosts = _effectiveBaseUrls();
    if (hosts.isEmpty) return cached;

    final existingInFlight = _inFlightVerified[sec];
    if (existingInFlight != null) return existingInFlight;

    final future = _fetchVerifiedSection(
      sec: sec,
      token: token,
      hosts: hosts,
      cached: cached,
    );
    _inFlightVerified[sec] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightVerified[sec], future)) {
        _inFlightVerified.remove(sec);
      }
    }
  }

  Future<TvVerifiedSectionSnapshot?> _fetchVerifiedSection({
    required String sec,
    required String token,
    required List<String> hosts,
    required TvVerifiedSectionSnapshot? cached,
  }) async {
    final headers = <String, String>{
      'Authorization': 'Bearer $token',
      'Accept': 'application/json',
      if (cached?.etag != null && cached!.etag!.isNotEmpty)
        'If-None-Match': cached.etag!,
    };

    var hadFailure = false;
    for (final base in hosts) {
      final cleanBase =
          base.endsWith('/') ? base.substring(0, base.length - 1) : base;
      final baseUri = Uri.tryParse(cleanBase);
      if (baseUri == null) continue;
      final uri = baseUri.replace(
        path: '/v1/tv/catalog/verified',
        queryParameters: <String, String>{'section': sec},
      );
      try {
        final resp = await _httpGet(uri, headers, requestTimeout);
        final ttl = _parseCacheControlMaxAge(resp.cacheControl) ??
            _defaultVerifiedTtl;
        if (resp.statusCode == 304 && cached != null) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          final renewed = TvVerifiedSectionSnapshot(
            section: sec,
            items: cached.items,
            verifiedKeys: cached.verifiedKeys,
            expiresAt: _clock().add(ttl),
            etag: (resp.etag != null && resp.etag!.isNotEmpty)
                ? resp.etag
                : cached.etag,
          );
          _verifiedCache[sec] = renewed;
          unawaited(_persistVerifiedPrefs(sec, renewed, null));
          if (!_isFlutterTest) {
            debugPrint(
              '[InutixTvCatalogCache] verified 304 Not Modified section=$sec (items=${renewed.items.length}, keys=${renewed.verifiedKeys.length}, ttl=${ttl.inSeconds}s)',
            );
          }
          return renewed;
        }
        if (resp.statusCode == 204 || resp.statusCode == 404) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          if (!_isFlutterTest) {
            debugPrint(
              '[InutixTvCatalogCache] verified MISS (${resp.statusCode}) section=$sec',
            );
          }
          return cached;
        }
        if (resp.statusCode == 200) {
          _consecutiveFailures = 0;
          _circuitOpenUntil = null;
          final parsed = _parseVerifiedSectionPayload(
            sec: sec,
            rawBody: resp.body,
            etag: resp.etag,
            expiresAt: _clock().add(ttl),
          );
          if (parsed != null) {
            _verifiedCache[sec] = parsed;
            unawaited(_persistVerifiedPrefs(sec, parsed, resp.body));
            if (!_isFlutterTest) {
              debugPrint(
                '[InutixTvCatalogCache] verified HIT section=$sec items=${parsed.items.length} keys=${parsed.verifiedKeys.length} ttl=${ttl.inSeconds}s',
              );
            }
            return parsed;
          }
          return cached;
        }
        if (resp.statusCode == 401 || resp.statusCode == 403) {
          return cached;
        }
        hadFailure = true;
      } catch (_) {
        hadFailure = true;
      }
    }

    if (hadFailure) _recordFailure();
    return cached;
  }

  /// Prioriza en las filas principales los títulos validados por el servidor
  /// (`GET /v1/tv/catalog/verified?section=...`) y oculta siempre cualquier
  /// título marcado en `deadTitles` / `blockedTitles` de `resolver-config`.
  List<VodItem> prioritizeVerified(
    List<VodItem> items, {
    required String section,
    bool prependMissingVerified = true,
  }) {
    final cfg = RemoteProvidersConfig.instance;
    final isKids = ProfileService.instance.isKidsMode;
    final sec = _normalizeVerifiedSection(section);
    final snap = _verifiedCache[sec] ??
        (sec != 'home' ? _verifiedCache['home'] : null);

    final liveItems = items
        .where((it) =>
            !cfg.isItemDeadOrBlocked(it) &&
            (!isKids || !ProfileService.isExplicitAdult(it)))
        .toList();
    if (snap == null || (snap.verifiedKeys.isEmpty && snap.items.isEmpty)) {
      return liveItems;
    }

    bool matchesVerified(VodItem it) {
      final k = titleKeyFor(it).toLowerCase();
      if (k.isNotEmpty && snap.verifiedKeys.contains(k)) return true;
      final tmdb = extractTmdbId(it);
      if (tmdb != null && tmdb > 0 && snap.verifiedKeys.contains('$tmdb')) {
        return true;
      }
      final idLow = it.id.trim().toLowerCase();
      if (idLow.isNotEmpty && snap.verifiedKeys.contains(idLow)) return true;
      final norm = StreamValidator.normalizeTitle(it.title);
      if (norm.isNotEmpty && snap.verifiedKeys.contains(norm)) return true;
      return false;
    }

    final promoted = <VodItem>[];
    final rest = <VodItem>[];
    final seenTitleNorms = <String>{};
    final seenKeys = <String>{};

    void markSeen(VodItem it) {
      final k = titleKeyFor(it).toLowerCase();
      if (k.isNotEmpty) seenKeys.add(k);
      final norm = StreamValidator.normalizeTitle(it.title);
      if (norm.isNotEmpty) seenTitleNorms.add(norm);
    }

    for (final it in liveItems) {
      if (matchesVerified(it)) {
        promoted.add(it);
        markSeen(it);
      } else {
        rest.add(it);
      }
    }

    // Si el servidor devolvió metadatos limpios completos de títulos verificados
    // que aún no venían en la lista local, los anteponemos al inicio de la fila.
    final serverOnly = <VodItem>[];
    if (prependMissingVerified && snap.items.isNotEmpty) {
      for (final sv in snap.items) {
        if (cfg.isItemDeadOrBlocked(sv)) continue;
        if (isKids && ProfileService.isExplicitAdult(sv)) continue;
        // Respetar el tipo de la sección para no mezclar cine/series/anime.
        if (sec == 'movies' && (sv.isSeries || sv.isAnime)) continue;
        if (sec == 'series' && (!sv.isSeries || sv.isAnime)) continue;
        if (sec == 'anime' && !sv.isAnime) continue;
        if (sv.poster.isEmpty) continue;
        final k = titleKeyFor(sv).toLowerCase();
        final norm = StreamValidator.normalizeTitle(sv.title);
        if ((k.isNotEmpty && seenKeys.contains(k)) ||
            (norm.isNotEmpty && seenTitleNorms.contains(norm))) {
          continue;
        }
        serverOnly.add(sv);
        markSeen(sv);
        if (serverOnly.length >= 16) break;
      }
    }

    return <VodItem>[...promoted, ...serverOnly, ...rest];
  }

  static Duration? _parseCacheControlMaxAge(String? header) {
    if (header == null || header.isEmpty) return null;
    final m = RegExp(r'max-age=(\d+)', caseSensitive: false).firstMatch(header);
    if (m == null) return null;
    final secs = int.tryParse(m.group(1)!);
    if (secs == null || secs <= 0) return null;
    return Duration(seconds: secs.clamp(60, 7200));
  }

  static TvVerifiedSectionSnapshot? _parseVerifiedSectionPayload({
    required String sec,
    required String rawBody,
    required String? etag,
    required DateTime expiresAt,
  }) {
    try {
      final decoded = jsonDecode(rawBody);
      final keys = <String>{};
      final items = <VodItem>[];

      void addKey(Object? raw) {
        final s = raw?.toString().trim().toLowerCase() ?? '';
        if (s.isEmpty) return;
        keys.add(s);
        if (!s.startsWith('slug:') && !RegExp(r'^\d+$').hasMatch(s)) {
          final norm = StreamValidator.normalizeTitle(s);
          if (norm.isNotEmpty) keys.add(norm);
        }
      }

      List<dynamic>? rawItems;
      if (decoded is Map<String, dynamic>) {
        for (final listField in const ['titleKeys', 'verifiedKeys', 'keys']) {
          final rawKeys = decoded[listField];
          if (rawKeys is List) {
            for (final k in rawKeys) {
              addKey(k);
            }
          }
        }
        for (final field in const ['items', 'titles', 'verified', 'results']) {
          if (decoded[field] is List) {
            rawItems = decoded[field] as List<dynamic>;
            break;
          }
        }
      } else if (decoded is List) {
        rawItems = decoded;
      }

      if (rawItems != null) {
        final mapEntries = <Map<String, dynamic>>[];
        for (final entry in rawItems) {
          if (entry is String) {
            addKey(entry);
          } else if (entry is Map) {
            final m = entry.cast<String, dynamic>();
            addKey(m['titleKey'] ?? m['key']);
            if (m['tmdbId'] != null) addKey(m['tmdbId']);
            if (m['id'] != null) addKey(m['id']);
            if (m['title'] != null) addKey(m['title']);
            mapEntries.add(m);
          }
        }
        if (mapEntries.isNotEmpty) {
          final parsedItems = _parseSearchItems(jsonEncode(mapEntries));
          if (parsedItems != null) {
            items.addAll(parsedItems);
            for (final it in parsedItems) {
              addKey(titleKeyFor(it));
              addKey(StreamValidator.normalizeTitle(it.title));
            }
          }
        }
      }

      return TvVerifiedSectionSnapshot(
        section: sec,
        items: List<VodItem>.unmodifiable(items),
        verifiedKeys: Set<String>.unmodifiable(keys),
        expiresAt: expiresAt,
        etag: etag,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _ensureVerifiedPrefsLoaded(String sec) async {
    if (_verifiedPrefsLoaded.contains(sec)) return;
    _verifiedPrefsLoaded.add(sec);
    if (_isFlutterTest && _explicitBaseUrls != null) return;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString('$_verifiedPrefsPrefix$sec');
      if (raw == null || raw.isEmpty) return;
      final envelope = jsonDecode(raw);
      if (envelope is! Map) return;
      final body = envelope['body']?.toString() ?? '';
      final etag = envelope['etag']?.toString();
      final expMs = (envelope['expiresAtMs'] as num?)?.toInt() ?? 0;
      if (body.isEmpty) return;
      final snap = _parseVerifiedSectionPayload(
        sec: sec,
        rawBody: body,
        etag: (etag != null && etag.isNotEmpty) ? etag : null,
        expiresAt: DateTime.fromMillisecondsSinceEpoch(expMs),
      );
      if (snap != null) {
        _verifiedCache[sec] = snap;
      }
    } catch (_) {}
  }

  Future<void> _persistVerifiedPrefs(
    String sec,
    TvVerifiedSectionSnapshot snap,
    String? rawBody,
  ) async {
    if (_isFlutterTest && _explicitBaseUrls != null) return;
    try {
      final sp = await SharedPreferences.getInstance();
      final prefKey = '$_verifiedPrefsPrefix$sec';
      String? bodyToSave = rawBody;
      if (bodyToSave == null) {
        final prev = sp.getString(prefKey);
        if (prev != null && prev.isNotEmpty) {
          final prevDec = jsonDecode(prev);
          if (prevDec is Map) {
            bodyToSave = prevDec['body']?.toString();
          }
        }
      }
      if (bodyToSave == null || bodyToSave.isEmpty) return;
      await sp.setString(
        prefKey,
        jsonEncode(<String, Object?>{
          'etag': snap.etag ?? '',
          'expiresAtMs': snap.expiresAt.millisecondsSinceEpoch,
          'body': bodyToSave,
        }),
      );
    } catch (_) {}
  }

  void clearVerifiedCache() {
    _verifiedCache.clear();
    _verifiedPrefsLoaded.clear();
    _inFlightVerified.clear();
  }

  void _recordFailure() {
    _consecutiveFailures += 1;
    if (_consecutiveFailures >= _failuresToTripCircuit) {
      _circuitOpenUntil = _clock().add(circuitCooldown);
    }
  }

  @visibleForTesting
  void resetForTest() {
    _recentContributions.clear();
    _verifiedCache.clear();
    _verifiedPrefsLoaded.clear();
    _inFlightVerified.clear();
    _consecutiveFailures = 0;
    _circuitOpenUntil = null;
    resetSharedHttpClient();
  }

  static Future<TvCatalogHttpResponse> _defaultHttpGet(
    Uri uri,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    final req = await _client().getUrl(uri).timeout(timeout);
    headers.forEach((k, v) => req.headers.set(k, v));
    final resp = await req.close().timeout(timeout);
    final body = await resp.transform(utf8.decoder).join().timeout(timeout);
    return TvCatalogHttpResponse(
      statusCode: resp.statusCode,
      body: body,
      etag: resp.headers.value(HttpHeaders.etagHeader),
      cacheControl: resp.headers.value(HttpHeaders.cacheControlHeader),
    );
  }

  static Future<int> _defaultHttpPost(
    Uri uri,
    Map<String, String> headers,
    String jsonBody,
    Duration timeout,
  ) async {
    final req = await _client().postUrl(uri).timeout(timeout);
    headers.forEach((k, v) => req.headers.set(k, v));
    final bodyBytes = utf8.encode(jsonBody);
    req.headers.contentLength = bodyBytes.length;
    req.add(bodyBytes);
    final resp = await req.close().timeout(timeout);
    if (resp.statusCode >= 400 && !_isFlutterTest) {
      final errBody = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(timeout)
          .catchError((_) => '');
      final snippet =
          errBody.length > 180 ? '${errBody.substring(0, 180)}...' : errBody;
      debugPrint(
        '[InutixTvCatalogCache] POST ${uri.path} status=${resp.statusCode} body=$snippet',
      );
    } else {
      await resp.drain<void>().timeout(timeout);
    }
    return resp.statusCode;
  }
}
