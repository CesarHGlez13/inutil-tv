import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'remote_providers_config.dart';
import 'shared_http_pool.dart';
import 'youtube_direct_resolver.dart';

/// Servicio dedicado para **Inutix Lab · Series & Cortos IA**.
///
/// Arquitectura aislada y curada (cero scrapers frágiles / cero contaminación
/// de Cine, Series o Anime):
/// - Carga inmediata desde el catálogo curado empaquetado (`assets/ai_series_curated.json`).
/// - Sincronización remota silenciosa vía `ETag` desde
///   `https://meta.inutix.com/catalog/ai_series.json` para agregar nuevas series
///   virales o retirar títulos sin reinstalar la app.
/// - Reproducción directa in-app 1080p vía [YoutubeDirectResolver] (con soporte
///   automático de subtítulos en español).
class InutixLabService extends ChangeNotifier {
  InutixLabService._();
  static final InutixLabService instance = InutixLabService._();

  static const _kEtagKey = 'inutix_lab_ai_etag_v1';
  static const _kFetchedAtKey = 'inutix_lab_ai_ts_v1';

  List<VodItem> _items = const [];
  bool _loaded = false;
  Future<void>? _loadFuture;

  List<VodItem> get items => List.unmodifiable(_items);
  bool get isEmpty => _items.isEmpty;

  /// Filtra por subcategoría dentro de Inutix Lab (`Todo`, `Series IA`,
  /// `Cortos IA`, `Sci-Fi`, `Terror`, `Anime IA`, `Español`).
  List<VodItem> filterByCategory(String category) {
    if (category == 'Todo' || category.isEmpty) return items;
    final c = category.toLowerCase();
    return _items.where((it) {
      final g = '${it.genre} ${it.overview}'.toLowerCase();
      if (c == 'series ia') return it.isSeries;
      if (c == 'cortos ia') return !it.isSeries;
      if (c == 'sci-fi') {
        return g.contains('ciencia') ||
            g.contains('sci-fi') ||
            g.contains('cyber');
      }
      if (c == 'terror') {
        return g.contains('terror') ||
            g.contains('horror') ||
            g.contains('suspenso');
      }
      if (c == 'anime ia') return it.isAnime || g.contains('anime');
      if (c == 'español') {
        return g.contains('latino') ||
            g.contains('español') ||
            g.contains('espanol');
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
        final raw =
            await rootBundle.loadString('assets/ai_series_curated.json');
        loaded = parseCatalogJson(raw);
      }
      _items = loaded;
      _loaded = true;
      notifyListeners();
      // 3. Refresco silencioso en segundo plano (máx. cada 6 horas)
      unawaited(refreshFromRemoteIfStale());
    } catch (e) {
      debugPrint('[InutixLabService] init error: $e');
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
        final slug = (m['slug'] ?? '').toString().trim();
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
              'provider': (em['provider'] ?? 'inutix_lab').toString(),
            }));
          }
        }
        if (slug.isEmpty && eps.isEmpty) continue;
        out.add(
          VodItem(
            id: id,
            title: title,
            poster: (m['poster'] ?? '').toString(),
            backdrop: (m['backdrop'] ?? m['poster'] ?? '').toString(),
            overview: (m['overview'] ?? '').toString(),
            year: (m['year'] ?? '2026').toString(),
            genre: (m['genre'] ?? 'Serie IA').toString(),
            rating: (m['rating'] ?? '8.5').toString(),
            duration: (m['duration'] ?? '').toString(),
            isSeries: m['isSeries'] == true || eps.length > 1,
            isAnime: m['isAnime'] == true,
            slug: slug,
            provider: 'inutix_lab',
            quality: (m['quality'] ?? '1080p · IA').toString(),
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
      final f = File('${dir.path}/inutix_lab_ai_catalog.json');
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
        '${RemoteProvidersConfig.instance.metaBaseUrl}/catalog/ai_series.json',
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
      final f = File('${dir.path}/inutix_lab_ai_catalog.json');
      await f.writeAsString(res.body);
      notifyListeners();
    } catch (_) {}
  }

  /// Resuelve fuentes directas 1080p para una obra o episodio de Inutix Lab.
  Future<List<StreamSource>> resolvePlaybackSources(
    VodItem item, {
    VodEpisode? episode,
  }) async {
    final targetSlug =
        (episode != null && episode.slug.isNotEmpty) ? episode.slug : item.slug;
    if (targetSlug.isEmpty) return const [];
    final isSpanish = item.genre.toLowerCase().contains('latino') ||
        item.genre.toLowerCase().contains('español');
    return YoutubeDirectResolver.instance.resolveSources(
      targetSlug,
      labelPrefix: isSpanish ? 'Latino' : 'Original · Sub',
    );
  }

  @visibleForTesting
  void setItemsForTest(List<VodItem> items) {
    _items = List.unmodifiable(items);
    _loaded = true;
    notifyListeners();
  }
}
