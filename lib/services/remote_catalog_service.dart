import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'shared_http_pool.dart';

import '../models/models.dart';
import 'firebase_auth_service.dart';
import 'remote_providers_config.dart';
import 'series_health_service.dart';
import 'stream_validator.dart';

/// Regla remota de hotfix por título o slug servida desde `vod_health.json`
/// (`https://meta.inutix.com/catalog/vod_health.json`) sin necesidad de
/// recompilar ni reinstalar la app.
class VodOverrideRule {
  final String preferredProvider;
  final String preferredSlug;
  final bool disableAutoSubtitles;
  final List<StreamSource> pinnedSources;

  const VodOverrideRule({
    this.preferredProvider = '',
    this.preferredSlug = '',
    this.disableAutoSubtitles = false,
    this.pinnedSources = const [],
  });

  bool get isEmpty =>
      preferredProvider.isEmpty &&
      preferredSlug.isEmpty &&
      !disableAutoSubtitles &&
      pinnedSources.isEmpty;

  factory VodOverrideRule.fromJson(Map<String, dynamic> json) {
    final pinned = <StreamSource>[];
    final rawPinned = json['pinnedSources'];
    if (rawPinned is List) {
      for (final item in rawPinned) {
        if (item is! Map) continue;
        final m = item.cast<String, dynamic>();
        final url = (m['url'] ?? '').toString().trim();
        if (!url.startsWith('http')) continue;
        final hdrs = <String, String>{};
        if (m['headers'] is Map) {
          (m['headers'] as Map).forEach((k, v) {
            final ks = k.toString().trim();
            final vs = v?.toString().trim() ?? '';
            if (ks.isNotEmpty && vs.isNotEmpty) hdrs[ks] = vs;
          });
        }
        pinned.add(StreamSource(
          url: url,
          quality: (m['quality'] ?? 'Latino HD · Principal').toString().trim(),
          server: (m['server'] ?? 'direct').toString().trim(),
          headers: hdrs,
        ));
      }
    }
    return VodOverrideRule(
      preferredProvider:
          (json['preferredProvider'] ?? '').toString().trim().toLowerCase(),
      preferredSlug: (json['preferredSlug'] ?? '').toString().trim(),
      disableAutoSubtitles: json['disableAutoSubtitles'] == true,
      pinnedSources: pinned,
    );
  }
}

/// Sincronizador silencioso del catálogo remoto curado en Cloudflare Edge
/// (`https://meta.inutix.com/catalog/*`) para Inutix TV.
///
/// Permite actualizar, depurar y agregar canales de TV en Vivo, espejos VOD,
/// reglas por título (`vodOverrides`), headers de CDN (`hostHeaderRules`) y
/// lista de salud/bloqueo **sin compilar APK ni lanzar OTAs**:
/// - Usa `ETag` / `If-None-Match` (`304 Not Modified`) para consumo mínimo.
/// - Mantiene caché atómica en disco (`getApplicationSupportDirectory()`)
///   para arranque instantáneo incluso sin conexión.
/// - Aplica guardrails estrictos (nunca reemplaza el catálogo si el remoto
///   llega vacío o corrupto).
class RemoteCatalogService {
  RemoteCatalogService._() {
    RemoteProvidersConfig.instance.registerAuthRevokedPurger(
      'remote_catalog_live',
      clearLiveChannelsCache,
    );
  }
  static final RemoteCatalogService instance = RemoteCatalogService._();

  static const _kLiveEtagKey = 'inutix_remote_live_etag_v1';
  static const _kLiveFetchedAtKey = 'inutix_remote_live_ts_v1';
  static const _kVodEtagKey = 'inutix_remote_vod_health_etag_v1';
  static const _kVodFetchedAtKey = 'inutix_remote_vod_health_ts_v1';
  static const Duration _liveRefreshTtl = Duration(seconds: 300);
  static const Duration _vodRefreshTtl = Duration(minutes: 15);
  static const int _defaultMinValidChannelCount = 40;

  String? _cacheDirOverride;
  Future<List<Channel>?>? _inFlightLive;
  Future<void>? _inFlightVodHealth;

  @visibleForTesting
  String Function()? bearerTokenProviderOverride;
  @visibleForTesting
  List<String>? liveCatalogUrlsOverride;
  @visibleForTesting
  int minValidChannelCount = _defaultMinValidChannelCount;

  static bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST');

  // Reglas dinámicas hotfix cargadas sin reinstalar APK.
  static final Map<String, VodOverrideRule> _vodOverrides = {};
  static final Map<String, Map<String, String>> _hostHeaderRules = {};

  /// Devuelve el hotfix remoto aplicable a una película, serie o anime
  /// (soporta coincidencia por episodio exacto `titulo:TxE` / `slug:TxE` y por
  /// título/slug completo).
  VodOverrideRule? vodOverrideFor({
    required String title,
    String slug = '',
    int? season,
    int? episode,
  }) {
    if (_vodOverrides.isEmpty) return null;
    final cleanSlug = slug.trim().toLowerCase();
    final tailSlug = cleanSlug.isNotEmpty
        ? cleanSlug.split('/').where((s) => s.isNotEmpty).lastOrNull
        : null;
    final normTitle = StreamValidator.normalizeTitle(title);

    // 1. Coincidencia específica por episodio (ej. "solo leveling:1x3" o "stranger-things:5x1")
    if (season != null && episode != null) {
      final epTag = '${season}x$episode';
      final epCandidates = <String>[
        if (cleanSlug.isNotEmpty) '$cleanSlug:$epTag',
        if (tailSlug != null && tailSlug.isNotEmpty) '$tailSlug:$epTag',
        if (normTitle.isNotEmpty) '$normTitle:$epTag',
      ];
      for (final key in epCandidates) {
        final hit = _vodOverrides[key];
        if (hit != null) return hit;
      }
    }

    // 2. Coincidencia por título o slug completo (película, serie o anime)
    if (cleanSlug.isNotEmpty) {
      final exactSlug = _vodOverrides[cleanSlug];
      if (exactSlug != null) return exactSlug;
      if (tailSlug != null && _vodOverrides.containsKey(tailSlug)) {
        return _vodOverrides[tailSlug];
      }
    }
    if (normTitle.isNotEmpty && _vodOverrides.containsKey(normTitle)) {
      return _vodOverrides[normTitle];
    }
    return null;
  }

  /// Combina headers remotos por dominio (`hostHeaderRules`, tanto desde
  /// `vod_health.json` como desde `GET /v1/tv/resolver-config`) para reparar
  /// errores 403 de CDNs de video sin necesidad de actualizar la app.
  Map<String, String> applyRemoteHostHeaders(
    String url,
    Map<String, String> existing,
  ) {
    final resolverRules = RemoteProvidersConfig.instance.embedHostHeaderRules;
    if (_hostHeaderRules.isEmpty && resolverRules.isEmpty) return existing;
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return existing;
    Map<String, String>? merged;
    void mergeFrom(Map<String, Map<String, String>> rules) {
      rules.forEach((pattern, hdrs) {
        if (host == pattern || host.endsWith('.$pattern')) {
          merged ??= Map<String, String>.from(existing);
          merged!.addAll(hdrs);
        }
      });
    }

    mergeFrom(_hostHeaderRules);
    mergeFrom(resolverRules);
    return merged ?? existing;
  }

  /// Aplica headers remotos (y opcionalmente desactiva subtítulos automáticos)
  /// sobre una lista de fuentes de reproducción.
  List<StreamSource> applyRemoteRulesToSources(
    List<StreamSource> sources, {
    bool stripAutoSubtitles = false,
  }) {
    if (sources.isEmpty) return sources;
    if (_hostHeaderRules.isEmpty && !stripAutoSubtitles) return sources;
    return [
      for (final s in sources)
        StreamSource(
          url: s.url,
          quality: s.quality,
          server: s.server,
          headers: applyRemoteHostHeaders(s.url, s.headers),
          subtitles: stripAutoSubtitles ? const [] : s.subtitles,
        ),
    ];
  }

  @visibleForTesting
  static void clearRemoteOverridesForTest() {
    _vodOverrides.clear();
    _hostHeaderRules.clear();
  }

  @visibleForTesting
  void resetForTest() {
    _cacheDirOverride = null;
    bearerTokenProviderOverride = null;
    liveCatalogUrlsOverride = null;
    minValidChannelCount = _defaultMinValidChannelCount;
    _inFlightLive = null;
    _inFlightVodHealth = null;
    _vodOverrides.clear();
    _hostHeaderRules.clear();
  }

  @visibleForTesting
  set cacheDirForTest(String? dir) => _cacheDirOverride = dir;

  String get _baseCatalogUrl =>
      '${RemoteProvidersConfig.instance.metaBaseUrl.replaceAll(RegExp(r"/+$"), "")}/catalog';

  String _bearerToken() {
    final override = bearerTokenProviderOverride;
    if (override != null) return override().trim();
    return InutilAuthService.instance.currentUser?.idToken.trim() ?? '';
  }

  List<String> _liveCatalogCandidateUrls() {
    final override = liveCatalogUrlsOverride;
    if (override != null) return override;
    final urls = <String>[];
    final primary = RemoteProvidersConfig.instance.liveAuthCatalogUrl.trim();
    if (primary.isNotEmpty) urls.add(primary);
    const backup = RemoteProvidersConfig.defaultLiveAuthCatalogBackupUrl;
    if (!urls.contains(backup)) urls.add(backup);
    return urls;
  }

  Future<String> _cacheDir() async {
    if (_cacheDirOverride != null) return _cacheDirOverride!;
    return (await getApplicationSupportDirectory()).path;
  }

  Future<File> _liveCacheFile() async =>
      File('${await _cacheDir()}/inutix_remote_live_channels_v1.json');

  Future<File> _vodHealthCacheFile() async =>
      File('${await _cacheDir()}/inutix_remote_vod_health_v1.json');

  /// Purga la caché en disco y metadatos ETag de Live TV y salud VOD.
  /// Se invoca automáticamente en respuestas `401`/`403` o al cerrar sesión.
  Future<void> clearLiveChannelsCache() async {
    _vodOverrides.clear();
    _hostHeaderRules.clear();
    try {
      final liveFile = await _liveCacheFile();
      if (await liveFile.exists()) await liveFile.delete();
    } catch (_) {}
    try {
      final vodFile = await _vodHealthCacheFile();
      if (await vodFile.exists()) await vodFile.delete();
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kLiveEtagKey);
      await prefs.remove(_kLiveFetchedAtKey);
      await prefs.remove(_kVodEtagKey);
      await prefs.remove(_kVodFetchedAtKey);
    } catch (_) {}
  }

  /// Lee de disco el último catálogo remoto válido guardado (solo si existe
  /// token de sesión activo; sin sesión devuelve lista vacía).
  Future<List<Channel>> loadCachedLiveChannels() async {
    if (_bearerToken().isEmpty) return const [];
    try {
      final f = await _liveCacheFile();
      if (!await f.exists()) return const [];
      final raw = await f.readAsString();
      final decoded = _decodeChannelList(raw);
      return decoded.length >= minValidChannelCount ? decoded : const [];
    } catch (e) {
      debugPrint('[RemoteCatalogService] Cache live ilegible: $e');
      return const [];
    }
  }

  /// Descarga el catálogo de TV en Vivo bajo licencia activa desde
  /// `GET /v1/tv/live/catalog` (failover `backup.inutix.com`) usando
  /// `Authorization: Bearer <idToken>` + `If-None-Match` (`304`).
  ///
  /// - Devuelve lista no vacía si llegó una actualización `200`.
  /// - Devuelve `const []` (vacía) si no hay sesión o el servidor respondió
  ///   `401`/`403` (tras purgar la caché local en disco).
  /// - Devuelve `null` si sigue vigente (`304` / TTL) o hubo error de red.
  Future<List<Channel>?> refreshLiveChannels({
    bool force = false,
    http.Client? client,
  }) {
    if (_inFlightLive != null && !force) return _inFlightLive!;
    final fut = _refreshLiveChannelsImpl(force: force, client: client);
    _inFlightLive = fut;
    return fut.whenComplete(() {
      if (identical(_inFlightLive, fut)) _inFlightLive = null;
    });
  }

  Future<List<Channel>?> _refreshLiveChannelsImpl({
    required bool force,
    http.Client? client,
  }) async {
    final token = _bearerToken();
    if (token.isEmpty) {
      await clearLiveChannelsCache();
      return const <Channel>[];
    }

    final httpClient = client ?? SharedHttpPool.metadata.client;
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastTs = prefs.getInt(_kLiveFetchedAtKey) ?? 0;
      final ageMs = DateTime.now().millisecondsSinceEpoch - lastTs;
      final cachedFile = await _liveCacheFile();
      final hasDiskCache = await cachedFile.exists();

      if (!force &&
          hasDiskCache &&
          lastTs > 0 &&
          ageMs >= 0 &&
          ageMs < _liveRefreshTtl.inMilliseconds) {
        return null;
      }

      final etag = hasDiskCache ? (prefs.getString(_kLiveEtagKey) ?? '') : '';
      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        'Accept': 'application/json',
        'User-Agent': 'InutixTV/3.3 (RemoteCatalog)',
        if (etag.isNotEmpty) 'If-None-Match': etag,
      };

      for (final rawUrl in _liveCatalogCandidateUrls()) {
        final uri = Uri.tryParse(rawUrl);
        if (uri == null) continue;
        try {
          final res = await httpClient
              .get(uri, headers: headers)
              .timeout(const Duration(seconds: 12));

          if (res.statusCode == 401 || res.statusCode == 403) {
            if (!_isFlutterTest) {
              debugPrint(
                '[RemoteCatalogService] HTTP ${res.statusCode} en /v1/tv/live/catalog — purgando caché live',
              );
            }
            await clearLiveChannelsCache();
            return const <Channel>[];
          }

          if (res.statusCode == 304) {
            await prefs.setInt(
              _kLiveFetchedAtKey,
              DateTime.now().millisecondsSinceEpoch,
            );
            if (!_isFlutterTest) {
              debugPrint(
                '[RemoteCatalogService] /v1/tv/live/catalog 304 Not Modified (${uri.host})',
              );
            }
            return null;
          }

          if (res.statusCode != 200) continue;

          final body = utf8.decode(res.bodyBytes, allowMalformed: true);
          final parsed = _decodeChannelList(body);
          if (parsed.length < minValidChannelCount) {
            debugPrint(
              '[RemoteCatalogService] Guardrail: descartado remoto con solo ${parsed.length} canales',
            );
            continue;
          }

          // Escritura atómica en disco para evitar archivos truncados
          if (!await cachedFile.parent.exists()) {
            await cachedFile.parent.create(recursive: true);
          }
          final tmp = File('${cachedFile.path}.tmp');
          await tmp.writeAsString(body);
          await tmp.rename(cachedFile.path);

          final newEtag = res.headers['etag'] ?? '';
          if (newEtag.isNotEmpty) {
            await prefs.setString(_kLiveEtagKey, newEtag);
          }
          await prefs.setInt(
            _kLiveFetchedAtKey,
            DateTime.now().millisecondsSinceEpoch,
          );
          if (!_isFlutterTest) {
            debugPrint(
              '[RemoteCatalogService] /v1/tv/live/catalog 200 (${parsed.length} canales, host=${uri.host})',
            );
          }
          return parsed;
        } catch (e) {
          if (!_isFlutterTest) {
            debugPrint(
              '[RemoteCatalogService] Falló ${uri.host} para /v1/tv/live/catalog: $e',
            );
          }
        }
      }
      return null;
    } catch (e) {
      debugPrint('[RemoteCatalogService] Refresh live omitido: $e');
      return null;
    }
  }

  /// Carga de disco y refresca en segundo plano `vod_health.json` (solo si hay
  /// sesión activa; tolera silenciosamente `401`/`403` tras el cierre de
  /// `meta.inutix.com/catalog/*`).
  Future<void> loadAndRefreshVodHealth({
    bool force = false,
    http.Client? client,
  }) async {
    if (_bearerToken().isEmpty) return;
    try {
      final f = await _vodHealthCacheFile();
      if (await f.exists()) {
        final decoded = jsonDecode(await f.readAsString());
        if (decoded is Map<String, dynamic>) {
          applyVodHealthMap(decoded);
        }
      }
    } catch (_) {}

    if (_inFlightVodHealth != null && !force) return _inFlightVodHealth!;
    final fut = _refreshVodHealthImpl(force: force, client: client);
    _inFlightVodHealth = fut;
    return fut.whenComplete(() {
      if (identical(_inFlightVodHealth, fut)) _inFlightVodHealth = null;
    });
  }

  Future<void> _refreshVodHealthImpl({
    required bool force,
    http.Client? client,
  }) async {
    if (_bearerToken().isEmpty) return;
    final httpClient = client ?? SharedHttpPool.metadata.client;
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastTs = prefs.getInt(_kVodFetchedAtKey) ?? 0;
      final ageMs = DateTime.now().millisecondsSinceEpoch - lastTs;
      final cachedFile = await _vodHealthCacheFile();
      final hasDiskCache = await cachedFile.exists();

      if (!force &&
          hasDiskCache &&
          lastTs > 0 &&
          ageMs >= 0 &&
          ageMs < _vodRefreshTtl.inMilliseconds) {
        return;
      }

      final etag = hasDiskCache ? (prefs.getString(_kVodEtagKey) ?? '') : '';
      final headers = <String, String>{
        'Accept': 'application/json',
        'User-Agent': 'InutixTV/3.3 (RemoteCatalog)',
        if (etag.isNotEmpty) 'If-None-Match': etag,
      };

      final res = await httpClient
          .get(Uri.parse('$_baseCatalogUrl/vod_health.json'), headers: headers)
          .timeout(const Duration(seconds: 10));

      if (res.statusCode == 401 || res.statusCode == 403) {
        try {
          if (await cachedFile.exists()) await cachedFile.delete();
        } catch (_) {}
        return;
      }

      if (res.statusCode == 304) {
        await prefs.setInt(
          _kVodFetchedAtKey,
          DateTime.now().millisecondsSinceEpoch,
        );
        return;
      }
      if (res.statusCode != 200) return;

      final body = utf8.decode(res.bodyBytes, allowMalformed: true);
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return;

      applyVodHealthMap(decoded);

      if (!await cachedFile.parent.exists()) {
        await cachedFile.parent.create(recursive: true);
      }
      final tmp = File('${cachedFile.path}.tmp');
      await tmp.writeAsString(body);
      await tmp.rename(cachedFile.path);

      final newEtag = res.headers['etag'] ?? '';
      if (newEtag.isNotEmpty) {
        await prefs.setString(_kVodEtagKey, newEtag);
      }
      await prefs.setInt(
        _kVodFetchedAtKey,
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (e) {
      debugPrint('[RemoteCatalogService] Refresh vod_health omitido: $e');
    }
  }

  /// Aplica un documento `vod_health.json` a los servicios activos en memoria.
  @visibleForTesting
  static void applyVodHealthMap(Map<String, dynamic> doc) {
    final providers = doc['providers'];
    if (providers is Map) {
      RemoteProvidersConfig.instance.applyMap(
        providers.cast<String, dynamic>(),
      );
    }
    final blocked = doc['blockedTitles'];
    if (blocked is List) {
      SeriesHealthService.instance.applyRemoteBlockedTitles(
        blocked.whereType<String>(),
      );
    }
    final penalized = doc['penalizedHosts'];
    if (penalized is List) {
      for (final h in penalized.whereType<String>()) {
        if (h.trim().isNotEmpty) {
          StreamHostHealth.instance.recordStallOrTimeout(
            'https://${h.trim()}/',
            server: h.trim(),
          );
        }
      }
    }
    final overrides = doc['vodOverrides'];
    if (overrides is Map) {
      _vodOverrides.clear();
      overrides.forEach((rawKey, rawVal) {
        if (rawVal is! Map) return;
        final rule = VodOverrideRule.fromJson(rawVal.cast<String, dynamic>());
        if (rule.isEmpty) return;
        final keyStr = rawKey.toString().trim();
        if (keyStr.isEmpty) return;
        _vodOverrides[keyStr.toLowerCase()] = rule;
        final normKey = StreamValidator.normalizeTitle(keyStr);
        if (normKey.isNotEmpty) {
          _vodOverrides[normKey] = rule;
        }
      });
    }
    final hostHeaders = doc['hostHeaderRules'];
    if (hostHeaders is Map) {
      _hostHeaderRules.clear();
      hostHeaders.forEach((rawHost, rawHdrs) {
        if (rawHdrs is! Map) return;
        final hostKey = rawHost.toString().trim().toLowerCase();
        if (hostKey.isEmpty) return;
        final parsed = <String, String>{};
        rawHdrs.forEach((k, v) {
          final ks = k.toString().trim();
          final vs = v?.toString().trim() ?? '';
          if (ks.isNotEmpty && vs.isNotEmpty) parsed[ks] = vs;
        });
        if (parsed.isNotEmpty) {
          _hostHeaderRules[hostKey] = parsed;
        }
      });
    }
  }

  static List<Channel> _decodeChannelList(String raw) {
    final decoded = jsonDecode(raw);
    final List<dynamic> list;
    if (decoded is List) {
      list = decoded;
    } else if (decoded is Map && decoded['channels'] is List) {
      list = decoded['channels'] as List<dynamic>;
    } else {
      return const [];
    }
    final out = <Channel>[];
    for (final item in list) {
      if (item is Map) {
        final ch = Channel.fromJson(item.cast<String, dynamic>());
        if (ch.name.isNotEmpty && ch.sources.isNotEmpty) {
          out.add(ch);
        }
      }
    }
    return out;
  }

  /// Renueva `sid` y `deviceId` con UUIDs frescos cuando se sintoniza una señal
  /// Pluto TV FAST para evitar expiración de sesión o colisiones entre usuarios.
  static String refreshFastSessionUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.host.toLowerCase().contains('pluto.tv')) {
      return url;
    }
    // Si ya trae JWT firmado o es playout/v2 gestionado, respetar la URL intacta
    final qp = Map<String, String>.from(uri.queryParameters);
    if (qp.containsKey('jwt') ||
        uri.host.toLowerCase().contains('ipv4.pluto.tv')) {
      return url;
    }
    if (!qp.containsKey('sid') && !qp.containsKey('deviceId')) {
      return url;
    }
    final now = DateTime.now().microsecondsSinceEpoch;
    String pseudoUuid(int salt) {
      final h = (now ^ (salt * 2654435761))
          .toUnsigned(64)
          .toRadixString(16)
          .padLeft(16, '0');
      final h2 = ((now * 31) ^ (salt * 1103515245))
          .toUnsigned(64)
          .toRadixString(16)
          .padLeft(16, '0');
      return '${h.substring(0, 8)}-${h.substring(8, 12)}-4${h.substring(13, 16)}-a${h2.substring(1, 4)}-${h2.substring(4, 16)}';
    }

    qp['sid'] = pseudoUuid(17);
    qp['deviceId'] = pseudoUuid(53);
    return uri.replace(queryParameters: qp).toString();
  }
}
