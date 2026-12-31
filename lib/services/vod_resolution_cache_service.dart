import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'firebase_auth_service.dart';
import 'network_config_service.dart';

/// Entrada cacheada de resolución VOD (fuentes ya ordenadas y verificadas).
class CachedVodResolution {
  final String key;
  final List<StreamSource> sources;
  final int cachedAtMs;
  final String origin; // 'ram' | 'disk' | 'edge'

  const CachedVodResolution({
    required this.key,
    required this.sources,
    required this.cachedAtMs,
    this.origin = 'disk',
  });

  Duration get age => Duration(
        milliseconds: (DateTime.now().millisecondsSinceEpoch - cachedAtMs)
            .clamp(0, 1 << 30),
      );

  bool isFresh(Duration ttl) => age < ttl && sources.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'k': key,
        't': cachedAtMs,
        's': sources.take(6).map((e) => e.toJson()).toList(),
      };

  factory CachedVodResolution.fromJson(
    Map<String, dynamic> j, {
    String origin = 'disk',
  }) {
    final raw = (j['s'] as List?) ?? const [];
    final sources = <StreamSource>[];
    for (final entry in raw) {
      if (entry is Map) {
        final s = StreamSource.fromJson(Map<String, dynamic>.from(entry));
        if (s.url.startsWith('http')) sources.add(s);
      }
    }
    return CachedVodResolution(
      key: (j['k'] as String?) ?? '',
      sources: sources,
      cachedAtMs: (j['t'] as num?)?.toInt() ?? 0,
      origin: origin,
    );
  }
}

/// Caché de 3 niveles para resoluciones de streams VOD:
/// - **L1 RAM (`<0.1 ms`):** hits repetidos dentro de la sesión.
/// - **L2 Disco persistente (`<5 ms`, `SharedPreferences`, TTL 20 min, máx. 48):**
///   evita re-raspar 3–4 s al reabrir la app en la misma red. Se invalida
///   automáticamente al cambiar de IP (Wi-Fi ↔ Datos móviles).
/// - **L3 Edge colaborativo (`api.inutix.com/v1/vod/resolve-cache`, timeout 650 ms):**
///   comparte resoluciones verificadas entre dispositivos de la familia Inutix,
///   con circuit breaker silencioso en `404`/`5xx` (0 ms de penalización si el
///   servidor aún no expone el endpoint) y validación viva `Range: bytes=0-63`
///   antes de entregar cualquier enlace con >3 min o proveniente del edge.
class VodResolutionCacheService {
  VodResolutionCacheService._() {
    NetworkConfigService.instance.registerIpCacheInvalidator(
      'vod_resolution_cache',
      () {
        resetHttpClient();
        unawaited(invalidateLocal());
      },
    );
  }

  static final VodResolutionCacheService instance =
      VodResolutionCacheService._();

  static const String _prefsKey = 'inutix_vod_resolve_cache_v1';
  static const int _maxEntries = 48;
  static const Duration localTtl = Duration(minutes: 20);
  static const Duration _revalidateAge = Duration(minutes: 3);
  static const Duration _edgeTimeout = Duration(milliseconds: 650);
  static const Duration _probeTimeout = Duration(milliseconds: 700);

  static const String _cloudRelayHost = String.fromEnvironment(
    'FB_CLOUD_RELAY_HOST',
    defaultValue: 'api.inutix.com',
  );

  final Map<String, CachedVodResolution> _ram = {};
  final Set<String> _contributedSessionKeys = {};
  bool _diskLoaded = false;
  DateTime? _edgeBackoffUntil;
  HttpClient? _httpClient;

  /// Hook inyectable para pruebas unitarias (evita tráfico real en `flutter test`).
  @visibleForTesting
  Future<bool> Function(StreamSource source)? probeOverride;

  @visibleForTesting
  bool? edgeEnabledOverride;

  bool get _edgeEnabled {
    // Regla estricta de seguridad: los enlaces `.m3u8`/`.mp4` resueltos pueden
    // tener tokens/IP-lock por usuario y solo viven en L1 RAM + L2 disco local.
    // El caché compartido usa `InutixTvCatalogCacheClient` (`/v1/tv/catalog/*`)
    // únicamente con metadatos públicos limpios.
    if (edgeEnabledOverride != true) return false;
    final until = _edgeBackoffUntil;
    if (until != null && DateTime.now().isBefore(until)) return false;
    return _cloudRelayHost.isNotEmpty;
  }

  HttpClient _client() {
    return _httpClient ??= HttpClient()
      ..maxConnectionsPerHost = 2
      ..connectionTimeout = const Duration(milliseconds: 1200)
      ..idleTimeout = const Duration(seconds: 15);
  }

  void resetHttpClient() {
    final prev = _httpClient;
    _httpClient = null;
    try {
      prev?.close(force: true);
    } catch (_) {}
  }

  /// Clave canónica determinista compartida entre dispositivos y proveedores.
  static String canonicalKey(
    VodItem item, {
    VodEpisode? episode,
    String desiredLang = 'latino',
  }) {
    final normTitle = item.title
        .toLowerCase()
        .replaceAll(RegExp(r'[áàäâ]'), 'a')
        .replaceAll(RegExp(r'[éèëê]'), 'e')
        .replaceAll(RegExp(r'[íìïî]'), 'i')
        .replaceAll(RegExp(r'[óòöô]'), 'o')
        .replaceAll(RegExp(r'[úùüû]'), 'u')
        .replaceAll('ñ', 'n')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final base = normTitle.isNotEmpty ? normTitle : item.id.toLowerCase();
    final lang = desiredLang.trim().toLowerCase().isEmpty
        ? 'latino'
        : desiredLang.trim().toLowerCase();
    if (episode != null) {
      return 'ep|$base|s${episode.seasonNumber}e${episode.episodeNumber}|$lang';
    }
    final yr = item.year.trim().replaceAll(RegExp(r'[^0-9]'), '');
    return 'mv|$base|$yr|$lang';
  }

  /// Regla anti-SSRF estricta: solo URLs HTTPS públicas válidas (nunca loopback/LAN).
  static bool isShareablePublicStreamUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty ||
        host == 'localhost' ||
        host.endsWith('.local') ||
        host.startsWith('127.') ||
        host.startsWith('10.') ||
        host.startsWith('192.168.') ||
        host == '0.0.0.0' ||
        host == '::1') {
      return false;
    }
    final m172 = RegExp(r'^172\.(\d+)\.').firstMatch(host);
    if (m172 != null) {
      final second = int.tryParse(m172.group(1)!) ?? 0;
      if (second >= 16 && second <= 31) return false;
    }
    return host.contains('.');
  }

  Future<void> _ensureDiskLoaded() async {
    if (_diskLoaded) return;
    _diskLoaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final item in decoded) {
        if (item is Map) {
          final entry = CachedVodResolution.fromJson(
            Map<String, dynamic>.from(item),
            origin: 'disk',
          );
          if (entry.key.isNotEmpty && entry.isFresh(localTtl)) {
            _ram[entry.key] = entry;
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _persistDisk() async {
    try {
      // Ordenar por más reciente y acotar a _maxEntries
      final entries = _ram.values.where((e) => e.isFresh(localTtl)).toList()
        ..sort((a, b) => b.cachedAtMs.compareTo(a.cachedAtMs));
      final trimmed = entries.take(_maxEntries).toList();
      _ram
        ..clear()
        ..addEntries(trimmed.map((e) => MapEntry(e.key, e)));
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _prefsKey,
        jsonEncode(trimmed.map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
  }

  /// Consulta L1 RAM → L2 Disco → L3 Edge (si está activo).
  /// Devuelve `null` si hay miss o si el enlace expiró/dio 403 en el sondeo vivo.
  Future<List<StreamSource>?> lookup(
    VodItem item, {
    VodEpisode? episode,
    String desiredLang = 'latino',
  }) async {
    await _ensureDiskLoaded();
    final key = canonicalKey(item, episode: episode, desiredLang: desiredLang);

    final local = _ram[key];
    if (local != null && local.isFresh(localTtl)) {
      if (local.age < _revalidateAge) {
        return local.sources;
      }
      final ok = await _probeAlive(local.sources.first);
      if (ok) return local.sources;
      _ram.remove(key);
      unawaited(_persistDisk());
    }

    if (!_edgeEnabled) return null;
    final edgeEntry = await _fetchFromEdge(key);
    if (edgeEntry == null || edgeEntry.sources.isEmpty) return null;

    // Todo enlace venido del edge (posible token ligado a otra IP) se valida
    // con Range 0-63 (<700 ms) antes de entregarlo al reproductor.
    final alive = await _probeAlive(edgeEntry.sources.first);
    if (!alive) return null;

    _ram[key] = CachedVodResolution(
      key: key,
      sources: edgeEntry.sources,
      cachedAtMs: DateTime.now().millisecondsSinceEpoch,
      origin: 'edge',
    );
    unawaited(_persistDisk());
    return edgeEntry.sources;
  }

  /// Guarda resoluciones recién verificadas en L1 RAM + L2 Disco y las
  /// contribuye en segundo plano al L3 Edge (fire-and-forget, deduplicado).
  Future<void> save(
    VodItem item,
    List<StreamSource> sources, {
    VodEpisode? episode,
    String desiredLang = 'latino',
  }) async {
    if (sources.isEmpty) return;
    await _ensureDiskLoaded();
    final key = canonicalKey(item, episode: episode, desiredLang: desiredLang);
    final shareable = sources
        .where((s) => s.url.startsWith('http'))
        .take(6)
        .toList(growable: false);
    if (shareable.isEmpty) return;

    _ram[key] = CachedVodResolution(
      key: key,
      sources: shareable,
      cachedAtMs: DateTime.now().millisecondsSinceEpoch,
      origin: 'ram',
    );
    await _persistDisk();

    if (_edgeEnabled && !_contributedSessionKeys.contains(key)) {
      final publicOnly = shareable
          .where((s) => isShareablePublicStreamUrl(s.url))
          .take(4)
          .toList(growable: false);
      if (publicOnly.isNotEmpty) {
        if (_contributedSessionKeys.length >= 200) {
          _contributedSessionKeys.clear();
        }
        _contributedSessionKeys.add(key);
        unawaited(_contributeToEdge(key, item, episode, publicOnly));
      }
    }
  }

  /// Invalida la caché local (RAM + disco) p. ej. al cambiar de Wi-Fi ↔ Datos.
  Future<void> invalidateLocal() async {
    _ram.clear();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(_prefsKey);
    } catch (_) {}
  }

  Future<bool> _probeAlive(StreamSource source) async {
    if (probeOverride != null) return probeOverride!(source);
    final uri = Uri.tryParse(source.url);
    if (uri == null || !uri.isAbsolute) return false;
    try {
      final req = await _client().getUrl(uri).timeout(_probeTimeout);
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-63');
      source.headers.forEach((k, v) {
        if (k.toLowerCase() != 'range') req.headers.set(k, v);
      });
      final resp = await req.close().timeout(_probeTimeout);
      // Drenar/abortar mínimo para liberar el socket keep-alive sin bajar el video.
      final status = resp.statusCode;
      unawaited(resp.drain<void>().catchError((_) {}));
      return status >= 200 && status < 300;
    } catch (_) {
      return false;
    }
  }

  Future<CachedVodResolution?> _fetchFromEdge(String key) async {
    try {
      final uri = Uri.https(
        _cloudRelayHost,
        '/v1/vod/resolve-cache',
        {'key': key},
      );
      final req = await _client().getUrl(uri).timeout(_edgeTimeout);
      final token = InutilAuthService.instance.currentUser?.idToken;
      if (token != null && token.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      final resp = await req.close().timeout(_edgeTimeout);
      final body =
          await resp.transform(utf8.decoder).join().timeout(_edgeTimeout);
      if (resp.statusCode == 404) {
        // Endpoint aún no desplegado en el relay: backoff silencioso de 30 min.
        _edgeBackoffUntil = DateTime.now().add(const Duration(minutes: 30));
        return null;
      }
      if (resp.statusCode >= 500) {
        _edgeBackoffUntil = DateTime.now().add(const Duration(minutes: 2));
        return null;
      }
      if (resp.statusCode != 200 || body.isEmpty) return null;
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      if (decoded['hit'] != true) return null;
      final entry = CachedVodResolution.fromJson(
        Map<String, dynamic>.from(decoded),
        origin: 'edge',
      );
      return entry.sources.isEmpty ? null : entry;
    } catch (_) {
      _edgeBackoffUntil = DateTime.now().add(const Duration(minutes: 2));
      return null;
    }
  }

  Future<void> _contributeToEdge(
    String key,
    VodItem item,
    VodEpisode? episode,
    List<StreamSource> sources,
  ) async {
    try {
      final token = InutilAuthService.instance.currentUser?.idToken;
      if (token == null || token.isEmpty) return;
      final uri = Uri.https(_cloudRelayHost, '/v1/vod/resolve-cache');
      final req = await _client().postUrl(uri).timeout(_edgeTimeout);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'k': key,
        'title': item.title,
        'season': episode?.seasonNumber,
        'episode': episode?.episodeNumber,
        's': sources.map((e) => e.toJson()).toList(),
      }));
      final resp = await req.close().timeout(_edgeTimeout);
      unawaited(resp.drain<void>().catchError((_) {}));
      if (resp.statusCode == 404) {
        _edgeBackoffUntil = DateTime.now().add(const Duration(minutes: 30));
      }
    } catch (_) {}
  }

  @visibleForTesting
  void resetForTest() {
    _ram.clear();
    _contributedSessionKeys.clear();
    _diskLoaded = false;
    _edgeBackoffUntil = null;
    probeOverride = null;
    edgeEnabledOverride = null;
    resetHttpClient();
  }
}
