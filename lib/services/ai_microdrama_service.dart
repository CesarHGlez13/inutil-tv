import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'shared_http_pool.dart';

/// Integración de **microdramas / series IA** de plataformas externas
/// (arrancando con StardustTV, `https://www.stardusttv.net/es`).
///
/// Arquitectura aislada del catálogo curado de Inutix Lab:
/// - Carga inmediata desde el catálogo empaquetado
///   (`assets/ai_microdramas.json`, sembrado por `tool/fetch_ai_microdramas.py`).
/// - Sincronización remota silenciosa vía `ETag` desde
///   `https://meta.inutix.com/catalog/ai_microdramas.json` para agregar miles
///   de series sin reinstalar la app.
/// - Reproducción 1080p in-app de los enlaces HLS (`m3u8`) públicos de la
///   plataforma, con cabeceras `Referer`/`User-Agent` cuando se requieren.
class AiMicrodramaService extends ChangeNotifier {
  AiMicrodramaService._();
  static final AiMicrodramaService instance = AiMicrodramaService._();

  static const provider = 'ai_microdramas';
  static const _kEtagKey = 'ai_microdramas_etag_v1';
  static const _kFetchedAtKey = 'ai_microdramas_ts_v1';

  /// Cabeceras que la CDN de StardustTV exige para los streams HLS.
  static const Map<String, String> streamHeaders = {
    'Referer': 'https://www.stardusttv.net/',
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 13; Kona for arm64) AppleWebKit/537.36',
  };

  List<VodItem> _items = const [];
  bool _loaded = false;
  Future<void>? _loadFuture;

  List<VodItem> get items => List.unmodifiable(_items);
  bool get isEmpty => _items.isEmpty;

  /// Filtra por subcategoría dentro de la sección (`Todo`, `Series IA`,
  /// `Español`, `Doblado`, `Subtitulado`, `Romance`, `Acción`...).
  List<VodItem> filterByCategory(String category) {
    if (category == 'Todo' || category.isEmpty) return items;
    final c = category.toLowerCase();
    return _items.where((it) {
      final g = '${it.genre} ${it.overview}'.toLowerCase();
      if (c == 'series ia') return it.isSeries;
      if (c == 'cortos ia') return !it.isSeries;
      if (c == 'español') {
        return g.contains('latino') ||
            g.contains('español') ||
            g.contains('espanol') ||
            g.contains('doblaje') ||
            g.contains('doblado');
      }
      if (c == 'doblado') return g.contains('doblaje') || g.contains('doblado');
      if (c == 'subtitulado') {
        return g.contains('subtitulado') || g.contains('sub');
      }
      return g.contains(c);
    }).toList();
  }

  Future<void> initialize() {
    if (_loaded) return Future.value();
    return _loadFuture ??= _loadInternal();
  }

  Future<void> _loadInternal() async {
    try {
      // 1. Intentar copia remota en disco primero (si ya se actualizó desde Edge)
      List<VodItem> loaded = await _readLocalDiskCache();
      // 2. Respaldo garantizado empaquetado en la APK
      if (loaded.isEmpty) {
        final raw = await rootBundle.loadString('assets/ai_microdramas.json');
        loaded = parseCatalogJson(raw);
      }
      // 2b. Cortos IA de Huangguo (segunda fuente gratuita empaquetada)
      try {
        final rawHg = await rootBundle.loadString('assets/ai_huangguo.json');
        loaded = [...loaded, ...parseCatalogJson(rawHg)];
      } catch (_) {}
      _items = loaded;
      _loaded = true;
      notifyListeners();
      // 3. Refresco silencioso en segundo plano (máx. cada 6 horas)
      unawaited(refreshFromRemoteIfStale());
    } catch (e) {
      debugPrint('[AiMicrodramaService] init error: $e');
      _loadFuture = null;
    }
  }

  @visibleForTesting
  static List<VodItem> parseCatalogJson(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      final list = decoded is List
          ? decoded
          : (decoded is Map && decoded['items'] is List
              ? decoded['items'] as List
              : const []);
      final out = <VodItem>[];
      final seen = <String>{};
      for (final raw in list) {
        if (raw is! Map) continue;
        final m = raw.cast<String, dynamic>();
        final id = (m['id'] ?? '').toString().trim();
        final title = (m['title'] ?? '').toString().trim();
        if (id.isEmpty || title.isEmpty || !seen.add(id)) continue;
        final rawEps = m['episodes'];
        final eps = <VodEpisode>[];
        if (rawEps is List) {
          for (final e in rawEps) {
            if (e is! Map) continue;
            final em = e.cast<String, dynamic>();
            final epSlug = (em['slug'] ?? '').toString().trim();
            if (epSlug.isEmpty) continue;
            eps.add(VodEpisode.fromJson({
              ...em,
              'provider': (em['provider'] ?? provider).toString(),
            }));
          }
        }
        final rawSources = m['sources'];
        final sources = <StreamSource>[];
        if (rawSources is List) {
          for (final s in rawSources) {
            if (s is! Map) continue;
            final sm = s.cast<String, dynamic>();
            final url = (sm['url'] ?? '').toString().trim();
            if (!url.startsWith('http')) continue;
            sources.add(StreamSource.fromJson(sm));
          }
        }
        if (eps.isEmpty && sources.isEmpty) continue;
        out.add(
          VodItem(
            id: id,
            title: title,
            poster: (m['poster'] ?? '').toString(),
            backdrop: (m['backdrop'] ?? m['poster'] ?? '').toString(),
            overview: (m['overview'] ?? '').toString(),
            year: (m['year'] ?? '2026').toString(),
            genre: (m['genre'] ?? 'Serie IA').toString(),
            rating: (m['rating'] ?? '8.0').toString(),
            duration: (m['duration'] ?? '').toString(),
            isSeries: m['isSeries'] == true || eps.length > 1,
            isAnime: m['isAnime'] == true,
            slug: (m['slug'] ?? '').toString(),
            provider: (m['provider'] ?? provider).toString(),
            quality: (m['quality'] ?? '1080p · IA').toString(),
            episodeCount: (m['episodeCount'] as num?)?.toInt() ?? eps.length,
            sources: sources,
            episodes: eps,
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<List<VodItem>> _readLocalDiskCache() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final f = File('${dir.path}/ai_microdramas_catalog.json');
      if (!await f.exists()) return const [];
      return parseCatalogJson(await f.readAsString());
    } catch (_) {
      return const [];
    }
  }

  Future<void> refreshFromRemoteIfStale({bool force = false}) async {
    try {
      final sp = await SharedPreferences.getInstance();
      final lastTs = sp.getInt(_kFetchedAtKey) ?? 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (!force && nowMs - lastTs < const Duration(hours: 6).inMilliseconds) {
        return;
      }
      final etag = sp.getString(_kEtagKey);
      final uri = Uri.parse(
        'https://meta.inutix.com/catalog/ai_microdramas.json',
      );
      final headers = <String, String>{
        'Accept': 'application/json',
        if (etag != null && etag.isNotEmpty) 'If-None-Match': etag,
      };
      final res = await SharedHttpPool.metadata.client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 6));
      await sp.setInt(_kFetchedAtKey, nowMs);
      if (res.statusCode == 304) return;
      if (res.statusCode != 200) return;

      final parsed = parseCatalogJson(res.body);
      if (parsed.length < 3) {
        return; // Guardrail: nunca reemplazar por catálogo vacío/roto
      }
      _items = parsed;
      final newEtag = res.headers['etag'];
      if (newEtag != null && newEtag.isNotEmpty) {
        await sp.setString(_kEtagKey, newEtag);
      }
      final dir = await getApplicationSupportDirectory();
      final f = File('${dir.path}/ai_microdramas_catalog.json');
      await f.writeAsString(res.body);
      notifyListeners();
    } catch (_) {}
  }

  /// Resuelve fuentes directas 1080p para una obra o episodio de microdrama.
  ///
  /// - `slug` con esquema `hls:<url>`: reproduce el m3u8 directamente.
  /// - Episodios con `provider == 'ai_microdramas'`: cada ep lleva su propio
  ///   `slug` HLS.
  Future<List<StreamSource>> resolvePlaybackSources(
    VodItem item, {
    VodEpisode? episode,
  }) async {
    final targetSlug =
        (episode != null && episode.slug.isNotEmpty) ? episode.slug : item.slug;
    if (targetSlug.isEmpty) return const [];
    if (targetSlug.startsWith('hls:')) {
      final url = targetSlug.substring(4).trim();
      if (!url.startsWith('http')) return const [];
      return [
        StreamSource(
          url: url,
          quality: '1080p · IA',
          headers: streamHeaders,
          server: item.provider == 'stardust' ? 'StardustTV' : 'IA',
        ),
      ];
    }
    if (targetSlug.startsWith('mp4:')) {
      final url = targetSlug.substring(4).trim();
      if (!url.startsWith('http')) return const [];
      return [
        StreamSource(
          url: url,
          quality: '1080p · IA',
          headers: const {
            'Referer': 'https://huangguodrama.ai/',
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 13; Kona for arm64) AppleWebKit/537.36',
          },
          server: 'Huangguo IA',
        ),
      ];
    }
    // Fuentes ya empaquetadas en el catálogo (sin slug HLS).
    if (episode != null && episode.sources.isNotEmpty) return episode.sources;
    return item.sources;
  }

  @visibleForTesting
  void setItemsForTest(List<VodItem> items) {
    _items = List.unmodifiable(items);
    _loaded = true;
    notifyListeners();
  }
}
