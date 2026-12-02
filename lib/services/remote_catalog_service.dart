import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'remote_providers_config.dart';
import 'series_health_service.dart';
import 'stream_validator.dart';

/// Sincronizador silencioso del catálogo remoto curado en Cloudflare Edge
/// (`https://meta.inutix.com/catalog/*`) para Inutix TV.
///
/// Permite actualizar, depurar y agregar canales de TV en Vivo, espejos VOD
/// y lista de salud/bloqueo **sin compilar APK ni lanzar OTAs**:
/// - Usa `ETag` / `If-None-Match` (`304 Not Modified`) para consumo mínimo.
/// - Mantiene caché atómica en disco (`getApplicationSupportDirectory()`)
///   para arranque instantáneo incluso sin conexión.
/// - Aplica guardrails estrictos (nunca reemplaza el catálogo si el remoto
///   llega vacío o corrupto).
class RemoteCatalogService {
  RemoteCatalogService._();
  static final RemoteCatalogService instance = RemoteCatalogService._();

  static const _kLiveEtagKey = 'inutix_remote_live_etag_v1';
  static const _kLiveFetchedAtKey = 'inutix_remote_live_ts_v1';
  static const _kVodEtagKey = 'inutix_remote_vod_health_etag_v1';
  static const _kVodFetchedAtKey = 'inutix_remote_vod_health_ts_v1';
  static const Duration _refreshTtl = Duration(minutes: 15);
  static const int _minValidChannelCount = 40;

  String? _cacheDirOverride;
  Future<List<Channel>?>? _inFlightLive;
  Future<void>? _inFlightVodHealth;

  @visibleForTesting
  set cacheDirForTest(String? dir) => _cacheDirOverride = dir;

  String get _baseCatalogUrl =>
      '${RemoteProvidersConfig.instance.metaBaseUrl.replaceAll(RegExp(r"/+$"), "")}/catalog';

  Future<String> _cacheDir() async {
    if (_cacheDirOverride != null) return _cacheDirOverride!;
    return (await getApplicationSupportDirectory()).path;
  }

  Future<File> _liveCacheFile() async =>
      File('${await _cacheDir()}/inutix_remote_live_channels_v1.json');

  Future<File> _vodHealthCacheFile() async =>
      File('${await _cacheDir()}/inutix_remote_vod_health_v1.json');

  /// Lee de disco el último catálogo remoto válido guardado (arranque en 0 ms).
  Future<List<Channel>> loadCachedLiveChannels() async {
    try {
      final f = await _liveCacheFile();
      if (!await f.exists()) return const [];
      final raw = await f.readAsString();
      final decoded = _decodeChannelList(raw);
      return decoded.length >= _minValidChannelCount ? decoded : const [];
    } catch (e) {
      debugPrint('[RemoteCatalogService] Cache live ilegible: $e');
      return const [];
    }
  }

  /// Comprueba y descarga silenciosamente el catálogo de TV en Vivo actualizado
  /// desde `meta.inutix.com/catalog/live_channels.json` usando `If-None-Match`.
  /// Devuelve la lista nueva si hubo actualización, o `null` si sigue vigente / falló.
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
    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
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
          ageMs < _refreshTtl.inMilliseconds) {
        return null;
      }

      final etag = hasDiskCache ? (prefs.getString(_kLiveEtagKey) ?? '') : '';
      final headers = <String, String>{
        'Accept': 'application/json',
        'User-Agent': 'InutixTV/3.3 (RemoteCatalog)',
        if (etag.isNotEmpty) 'If-None-Match': etag,
      };

      final res = await httpClient
          .get(Uri.parse('$_baseCatalogUrl/live_channels.json'), headers: headers)
          .timeout(const Duration(seconds: 12));

      if (res.statusCode == 304) {
        await prefs.setInt(
          _kLiveFetchedAtKey,
          DateTime.now().millisecondsSinceEpoch,
        );
        return null;
      }
      if (res.statusCode != 200) return null;

      final body = utf8.decode(res.bodyBytes, allowMalformed: true);
      final parsed = _decodeChannelList(body);
      if (parsed.length < _minValidChannelCount) {
        debugPrint(
          '[RemoteCatalogService] Guardrail: descartado remoto con solo ${parsed.length} canales',
        );
        return null;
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
      return parsed;
    } catch (e) {
      debugPrint('[RemoteCatalogService] Refresh live omitido: $e');
      return null;
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  /// Carga de disco y refresca en segundo plano `vod_health.json` (espejos vivos,
  /// hosts penalizados y títulos rotos a ocultar automáticamente).
  Future<void> loadAndRefreshVodHealth({
    bool force = false,
    http.Client? client,
  }) async {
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
    final httpClient = client ?? http.Client();
    final ownsClient = client == null;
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
          ageMs < _refreshTtl.inMilliseconds) {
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
    } finally {
      if (ownsClient) httpClient.close();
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
    if (qp.containsKey('jwt') || uri.host.toLowerCase().contains('ipv4.pluto.tv')) {
      return url;
    }
    if (!qp.containsKey('sid') && !qp.containsKey('deviceId')) {
      return url;
    }
    final now = DateTime.now().microsecondsSinceEpoch;
    String pseudoUuid(int salt) {
      final h = (now ^ (salt * 2654435761)).toUnsigned(64).toRadixString(16).padLeft(16, '0');
      final h2 = ((now * 31) ^ (salt * 1103515245)).toUnsigned(64).toRadixString(16).padLeft(16, '0');
      return '${h.substring(0, 8)}-${h.substring(8, 12)}-4${h.substring(13, 16)}-a${h2.substring(1, 4)}-${h2.substring(4, 16)}';
    }
    qp['sid'] = pseudoUuid(17);
    qp['deviceId'] = pseudoUuid(53);
    return uri.replace(queryParameters: qp).toString();
  }
}
