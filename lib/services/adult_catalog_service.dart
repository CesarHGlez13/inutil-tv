import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/models.dart';

/// Fuente de catálogo de la Bóveda Privada (+18).
enum AdultSource {
  all('Todo'),
  eporner('Eporner 4K'),
  xvideos('XVideos ES');

  final String label;
  const AdultSource(this.label);
}

/// Ordenamiento soportado por los proveedores.
enum AdultSort {
  trending('Tendencias', 'top-weekly', 'relevance'),
  popular('Más vistos', 'most-popular', 'views'),
  latest('Recientes', 'latest', 'uploaddate'),
  topRated('Mejor valorados', 'top-rated', 'rating'),
  longest('Más largos', 'longest', 'length');

  final String label;
  final String epornerOrder;
  final String xvideosSort;
  const AdultSort(this.label, this.epornerOrder, this.xvideosSort);
}

class AdultCategory {
  final String id;
  final String label;
  final String query;
  final String group;

  const AdultCategory({
    required this.id,
    required this.label,
    required this.query,
    required this.group,
  });
}

class AdultVideo {
  final String id;
  final String title;
  final String thumbUrl;
  final String duration;
  final String quality;
  final String viewsLabel;
  final String rating;
  final AdultSource source;
  final String pageUrl;
  final String category;

  const AdultVideo({
    required this.id,
    required this.title,
    required this.thumbUrl,
    required this.duration,
    required this.quality,
    required this.viewsLabel,
    required this.rating,
    required this.source,
    required this.pageUrl,
    required this.category,
  });

  String get uniqueKey => '${source.name}_$id';
}

class AdultCatalogPage {
  final List<AdultVideo> videos;
  final int totalEstimate;
  final bool hasMore;

  const AdultCatalogPage({
    required this.videos,
    required this.totalEstimate,
    required this.hasMore,
  });
}

/// Servicio dual de catálogo y streaming real para la Bóveda Privada (+18).
///
/// Combina dos proveedores masivos y verificados:
/// 1. **Eporner API v2** (4.6M+ videos en 4K/1080p/720p, JSON oficial,
///    resolución directa a HLS adaptativo + MP4 multi-calidad).
/// 2. **XVideos** (catálogo masivo en español/latino, resolución directa a
///    HLS + MP4 HD/SD).
class AdultCatalogService {
  AdultCatalogService._();
  static final AdultCatalogService instance = AdultCatalogService._();

  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

  static const Map<String, String> _defaultHeaders = {
    'User-Agent': _ua,
    'Accept': 'text/html,application/json,*/*;q=0.8',
    'Accept-Language': 'es-ES,es;q=0.9,en;q=0.8',
  };

  /// Catálogo completo de 64 categorías verificadas agrupadas por temática.
  static const List<AdultCategory> categories = [
    // Populares
    AdultCategory(id: 'all', label: 'Todo', query: 'all', group: 'Populares'),
    AdultCategory(id: '4k', label: '4K Ultra HD', query: '4k', group: 'Populares'),
    AdultCategory(id: 'latina', label: 'Latina', query: 'latina', group: 'Populares'),
    AdultCategory(id: 'milf', label: 'MILF', query: 'milf', group: 'Populares'),
    AdultCategory(id: 'amateur', label: 'Amateur', query: 'amateur', group: 'Populares'),
    AdultCategory(id: 'teen', label: 'Jóvenes 18+', query: 'teen', group: 'Populares'),
    AdultCategory(id: 'anal', label: 'Anal', query: 'anal', group: 'Populares'),
    AdultCategory(id: 'threesome', label: 'Tríos', query: 'threesome', group: 'Populares'),
    AdultCategory(id: 'lesbian', label: 'Lesbianas', query: 'lesbian', group: 'Populares'),
    AdultCategory(id: 'homemade', label: 'Casero', query: 'homemade', group: 'Populares'),
    AdultCategory(id: 'pov', label: 'POV', query: 'pov', group: 'Populares'),
    AdultCategory(id: 'creampie', label: 'Creampie', query: 'creampie', group: 'Populares'),

    // Estilos y prácticas
    AdultCategory(id: 'blowjob', label: 'Oral / Blowjob', query: 'blowjob', group: 'Estilos'),
    AdultCategory(id: 'deepthroat', label: 'Garganta profunda', query: 'deepthroat', group: 'Estilos'),
    AdultCategory(id: 'hardcore', label: 'Hardcore', query: 'hardcore', group: 'Estilos'),
    AdultCategory(id: 'softcore', label: 'Sensual / Softcore', query: 'softcore', group: 'Estilos'),
    AdultCategory(id: 'squirt', label: 'Squirt', query: 'squirt', group: 'Estilos'),
    AdultCategory(id: 'cumshot', label: 'Cumshot', query: 'cumshot', group: 'Estilos'),
    AdultCategory(id: 'facial', label: 'Facial', query: 'facial', group: 'Estilos'),
    AdultCategory(id: 'handjob', label: 'Handjob', query: 'handjob', group: 'Estilos'),
    AdultCategory(id: 'double-penetration', label: 'Doble penetración', query: 'double penetration', group: 'Estilos'),
    AdultCategory(id: 'gangbang', label: 'Gangbang', query: 'gangbang', group: 'Estilos'),
    AdultCategory(id: 'orgy', label: 'Orgías', query: 'orgy', group: 'Estilos'),
    AdultCategory(id: 'solo', label: 'Solo', query: 'solo', group: 'Estilos'),
    AdultCategory(id: 'masturbation', label: 'Masturbación', query: 'masturbation', group: 'Estilos'),
    AdultCategory(id: 'massage', label: 'Masajes', query: 'massage', group: 'Estilos'),
    AdultCategory(id: 'bdsm', label: 'BDSM', query: 'bdsm', group: 'Estilos'),
    AdultCategory(id: 'bondage', label: 'Bondage', query: 'bondage', group: 'Estilos'),
    AdultCategory(id: 'femdom', label: 'Femdom', query: 'femdom', group: 'Estilos'),
    AdultCategory(id: 'rough', label: 'Intenso / Rough', query: 'rough', group: 'Estilos'),

    // Etnias y origen
    AdultCategory(id: 'mexican', label: 'Mexicanas', query: 'mexican', group: 'Origen'),
    AdultCategory(id: 'colombian', label: 'Colombianas', query: 'colombian', group: 'Origen'),
    AdultCategory(id: 'spanish', label: 'Españolas', query: 'spanish', group: 'Origen'),
    AdultCategory(id: 'brazilian', label: 'Brasileñas', query: 'brazilian', group: 'Origen'),
    AdultCategory(id: 'asian', label: 'Asiáticas', query: 'asian', group: 'Origen'),
    AdultCategory(id: 'japanese', label: 'Japonesas', query: 'japanese', group: 'Origen'),
    AdultCategory(id: 'ebony', label: 'Ebony', query: 'ebony', group: 'Origen'),
    AdultCategory(id: 'interracial', label: 'Interracial', query: 'interracial', group: 'Origen'),
    AdultCategory(id: 'indian', label: 'Indias', query: 'indian', group: 'Origen'),
    AdultCategory(id: 'arab', label: 'Árabes', query: 'arab', group: 'Origen'),
    AdultCategory(id: 'russian', label: 'Rusas', query: 'russian', group: 'Origen'),

    // Atributos y looks
    AdultCategory(id: 'big-tits', label: 'Pechos grandes', query: 'big tits', group: 'Atributos'),
    AdultCategory(id: 'big-ass', label: 'Big Ass', query: 'big ass', group: 'Atributos'),
    AdultCategory(id: 'blonde', label: 'Rubias', query: 'blonde', group: 'Atributos'),
    AdultCategory(id: 'brunette', label: 'Morenas', query: 'brunette', group: 'Atributos'),
    AdultCategory(id: 'redhead', label: 'Pelirrojas', query: 'redhead', group: 'Atributos'),
    AdultCategory(id: 'petite', label: 'Petite / Delgadas', query: 'petite', group: 'Atributos'),
    AdultCategory(id: 'bbw', label: 'Curvy / BBW', query: 'bbw', group: 'Atributos'),
    AdultCategory(id: 'mature', label: 'Maduras', query: 'mature', group: 'Atributos'),
    AdultCategory(id: 'lingerie', label: 'Lencería', query: 'lingerie', group: 'Atributos'),
    AdultCategory(id: 'stockings', label: 'Medias', query: 'stockings', group: 'Atributos'),
    AdultCategory(id: 'feet', label: 'Pies / Fetish', query: 'feet', group: 'Atributos'),

    // Escenarios y fantasías
    AdultCategory(id: 'stepmom', label: 'Madrastras', query: 'stepmom', group: 'Fantasías'),
    AdultCategory(id: 'stepsister', label: 'Hermanastras', query: 'stepsister', group: 'Fantasías'),
    AdultCategory(id: 'college', label: 'Universitarias', query: 'college', group: 'Fantasías'),
    AdultCategory(id: 'office', label: 'Oficina', query: 'office', group: 'Fantasías'),
    AdultCategory(id: 'public', label: 'Público / Exteriores', query: 'public', group: 'Fantasías'),
    AdultCategory(id: 'voyeur', label: 'Voyeur', query: 'voyeur', group: 'Fantasías'),
    AdultCategory(id: 'cosplay', label: 'Cosplay', query: 'cosplay', group: 'Fantasías'),
    AdultCategory(id: 'toys', label: 'Juguetes', query: 'toys', group: 'Fantasías'),

    // Animación y formato
    AdultCategory(id: 'hentai', label: 'Hentai', query: 'hentai', group: 'Especiales'),
    AdultCategory(id: '3d-cartoon', label: '3D / Animación', query: '3d', group: 'Especiales'),
    AdultCategory(id: '60fps', label: '60 FPS', query: '60fps', group: 'Especiales'),
    AdultCategory(id: 'compilation', label: 'Compilaciones', query: 'compilation', group: 'Especiales'),
    AdultCategory(id: 'pornstar', label: 'Pornstars', query: 'pornstar', group: 'Especiales'),
    AdultCategory(id: 'trans', label: 'Trans', query: 'trans', group: 'Especiales'),
    AdultCategory(id: 'vr', label: 'Realidad Virtual', query: 'vr', group: 'Especiales'),
  ];

  final Map<String, _CacheEntry> _cache = {};
  static const Duration _cacheTtl = Duration(minutes: 5);

  /// Limpia todo el caché en memoria al bloquear o salir de la bóveda.
  void clearSessionCache() {
    _cache.clear();
  }

  /// Carga una página de catálogo por fuente, categoría/búsqueda y orden.
  Future<AdultCatalogPage> fetchCatalog({
    required AdultSource source,
    required String query,
    required AdultSort sort,
    int page = 1,
    String categoryLabel = 'Todo',
  }) async {
    final cleanQuery = query.trim().isEmpty ? 'all' : query.trim();
    final cacheKey = '${source.name}|$cleanQuery|${sort.name}|$page';
    final cached = _cache[cacheKey];
    if (cached != null && DateTime.now().difference(cached.at) < _cacheTtl) {
      return cached.page;
    }

    late final AdultCatalogPage result;
    switch (source) {
      case AdultSource.eporner:
        result = await _fetchEporner(
          query: cleanQuery,
          sort: sort,
          page: page,
          categoryLabel: categoryLabel,
        );
        break;
      case AdultSource.xvideos:
        result = await _fetchXVideos(
          query: cleanQuery,
          sort: sort,
          page: page,
          categoryLabel: categoryLabel,
        );
        break;
      case AdultSource.all:
        final results = await Future.wait([
          _fetchEporner(
            query: cleanQuery,
            sort: sort,
            page: page,
            categoryLabel: categoryLabel,
          ),
          _fetchXVideos(
            query: cleanQuery,
            sort: sort,
            page: page,
            categoryLabel: categoryLabel,
          ),
        ]);
        final ep = results[0];
        final xv = results[1];
        final merged = _interleave(ep.videos, xv.videos);
        result = AdultCatalogPage(
          videos: merged,
          totalEstimate: ep.totalEstimate + xv.totalEstimate,
          hasMore: ep.hasMore || xv.hasMore,
        );
        break;
    }

    if (result.videos.isNotEmpty) {
      _cache[cacheKey] = _CacheEntry(result, DateTime.now());
      if (_cache.length > 40) {
        _cache.remove(_cache.keys.first);
      }
    }
    return result;
  }

  static List<AdultVideo> _interleave(List<AdultVideo> a, List<AdultVideo> b) {
    final out = <AdultVideo>[];
    final seen = <String>{};
    final maxLen = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < maxLen; i++) {
      if (i < a.length && seen.add(a[i].uniqueKey)) out.add(a[i]);
      if (i < b.length && seen.add(b[i].uniqueKey)) out.add(b[i]);
    }
    return out;
  }

  // ── Proveedor 1: Eporner API v2 (4.6M+ videos) ─────────────────────────────

  Future<AdultCatalogPage> _fetchEporner({
    required String query,
    required AdultSort sort,
    required int page,
    required String categoryLabel,
  }) async {
    try {
      final uri = Uri.https('www.eporner.com', '/api/v2/video/search/', {
        'query': query,
        'per_page': '30',
        'page': '$page',
        'thumbsize': 'big',
        'order': sort.epornerOrder,
        'gay': '0',
        'lq': '1',
        'format': 'json',
      });
      final res = await http
          .get(uri, headers: _defaultHeaders)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) {
        return const AdultCatalogPage(
            videos: [], totalEstimate: 0, hasMore: false);
      }
      return parseEpornerSearchJson(res.body, categoryLabel: categoryLabel);
    } catch (e) {
      debugPrint('[AdultCatalog] Eporner fetch error: $e');
      return const AdultCatalogPage(
          videos: [], totalEstimate: 0, hasMore: false);
    }
  }

  static AdultCatalogPage parseEpornerSearchJson(
    String rawJson, {
    String categoryLabel = 'Todo',
  }) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) {
      return const AdultCatalogPage(
          videos: [], totalEstimate: 0, hasMore: false);
    }
    final list = decoded['videos'];
    if (list is! List) {
      return const AdultCatalogPage(
          videos: [], totalEstimate: 0, hasMore: false);
    }
    final total = (decoded['total_count'] as num?)?.toInt() ?? list.length;
    final totalPages = (decoded['total_pages'] as num?)?.toInt() ?? 1;
    final currentPage = (decoded['current_page'] as num?)?.toInt() ?? 1;

    final videos = <AdultVideo>[];
    for (final raw in list) {
      if (raw is! Map) continue;
      final id = (raw['id'] ?? '').toString().trim();
      final title = decodeHtmlEntities((raw['title'] ?? '').toString()).trim();
      if (id.isEmpty || title.isEmpty) continue;

      String thumb = '';
      final defThumb = raw['default_thumb'];
      if (defThumb is Map && defThumb['src'] != null) {
        thumb = defThumb['src'].toString().trim();
      }
      if (thumb.isEmpty && raw['thumbs'] is List) {
        final thumbs = raw['thumbs'] as List;
        if (thumbs.isNotEmpty && thumbs.first is Map) {
          thumb = (thumbs.first['src'] ?? '').toString().trim();
        }
      }

      final keywords = (raw['keywords'] ?? '').toString().toLowerCase();
      String quality = 'HD';
      if (keywords.contains('4k') || title.toLowerCase().contains('4k')) {
        quality = '4K';
      } else if (keywords.contains('1080')) {
        quality = '1080p';
      }

      final views = (raw['views'] as num?)?.toInt() ?? 0;
      final rate = (raw['rate'] ?? '').toString().trim();
      final embed = (raw['embed'] ?? 'https://www.eporner.com/embed/$id/')
          .toString()
          .trim();

      videos.add(AdultVideo(
        id: id,
        title: title,
        thumbUrl: thumb,
        duration: (raw['length_min'] ?? '').toString().trim(),
        quality: quality,
        viewsLabel: formatViews(views),
        rating: rate,
        source: AdultSource.eporner,
        pageUrl: embed,
        category: categoryLabel,
      ));
    }

    return AdultCatalogPage(
      videos: videos,
      totalEstimate: total,
      hasMore: videos.isNotEmpty && currentPage < totalPages,
    );
  }

  /// Convierte el hash hexadecimal de 32 caracteres de Eporner a base36
  /// en 4 bloques de 8 caracteres hexadecimales (algoritmo oficial del player).
  static String decodeEpornerHash(String hex32) {
    final clean = hex32.trim().toLowerCase();
    if (clean.length < 32) return '';
    final sb = StringBuffer();
    for (var i = 0; i < 32; i += 8) {
      final chunk = clean.substring(i, i + 8);
      final value = int.parse(chunk, radix: 16);
      sb.write(value.toRadixString(36));
    }
    return sb.toString();
  }

  Future<List<StreamSource>> _resolveEpornerStreams(AdultVideo video) async {
    final embedUrl = video.pageUrl.startsWith('http')
        ? video.pageUrl
        : 'https://www.eporner.com/embed/${video.id}/';
    try {
      final embRes = await http
          .get(Uri.parse(embedUrl), headers: _defaultHeaders)
          .timeout(const Duration(seconds: 12));
      if (embRes.statusCode != 200) return const [];

      final vidMatch =
          RegExp(r"EP\.video\.player\.vid\s*=\s*'([^']+)'").firstMatch(embRes.body);
      final hashMatch = RegExp(r"EP\.video\.player\.hash\s*=\s*'([0-9a-fA-F]{32})'")
          .firstMatch(embRes.body);
      if (vidMatch == null || hashMatch == null) return const [];

      final vid = vidMatch.group(1)!;
      final b36 = decodeEpornerHash(hashMatch.group(1)!);
      if (b36.isEmpty) return const [];

      final xhrUri = Uri.https('www.eporner.com', '/xhr/video/$vid', {
        'hash': b36,
        'domain': 'www.eporner.com',
        'fallback': 'false',
        'embed': 'true',
        'supportedFormats': 'hls,mp4',
      });
      final xhrRes = await http.get(
        xhrUri,
        headers: {
          ..._defaultHeaders,
          'Referer': embedUrl,
          'X-Requested-With': 'XMLHttpRequest',
        },
      ).timeout(const Duration(seconds: 12));
      if (xhrRes.statusCode != 200) return const [];

      return parseEpornerXhrStreams(xhrRes.body);
    } catch (e) {
      debugPrint('[AdultCatalog] Eporner resolve error: $e');
      return const [];
    }
  }

  static List<StreamSource> parseEpornerXhrStreams(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return const [];
    final sources = decoded['sources'];
    if (sources is! Map) return const [];

    const streamHeaders = {
      'Referer': 'https://www.eporner.com/',
      'Origin': 'https://www.eporner.com',
      'User-Agent': _ua,
    };

    final out = <StreamSource>[];

    // 1) HLS adaptativo primero (arranque rápido + cambio fluido de calidad).
    final hls = sources['hls'];
    if (hls is Map) {
      for (final entry in hls.entries) {
        final v = entry.value;
        final url = (v is Map ? v['src'] : v)?.toString().trim() ?? '';
        if (url.startsWith('http')) {
          out.add(StreamSource(
            url: url,
            quality: 'Auto HLS',
            server: 'Eporner HLS',
            headers: streamHeaders,
          ));
        }
      }
    }

    // 2) MP4 directos ordenados de mayor a menor resolución (4K -> 1080p -> 720p -> 480p).
    final mp4 = sources['mp4'];
    if (mp4 is Map) {
      final mp4Entries = <(int, String, String)>[];
      for (final entry in mp4.entries) {
        final label = entry.key.toString().trim();
        final v = entry.value;
        final url = (v is Map ? v['src'] : v)?.toString().trim() ?? '';
        if (!url.startsWith('http')) continue;
        final resNum =
            int.tryParse(RegExp(r'(\d{3,4})p').firstMatch(label)?.group(1) ?? '') ??
                0;
        mp4Entries.add((resNum, label, url));
      }
      mp4Entries.sort((a, b) => b.$1.compareTo(a.$1));
      for (final e in mp4Entries) {
        out.add(StreamSource(
          url: e.$3,
          quality: e.$2,
          server: 'Eporner ${e.$2}',
          headers: streamHeaders,
        ));
      }
    }

    return out;
  }

  // ── Proveedor 2: XVideos (Catálogo Español + Global) ───────────────────────

  Future<AdultCatalogPage> _fetchXVideos({
    required String query,
    required AdultSort sort,
    required int page,
    required String categoryLabel,
  }) async {
    try {
      final Uri uri;
      final pZero = (page - 1).clamp(0, 999);
      if (query == 'all' || query.isEmpty) {
        if (page == 1 && sort == AdultSort.trending) {
          uri = Uri.parse('https://www.xvideos.com/');
        } else if (sort == AdultSort.latest) {
          uri = Uri.parse('https://www.xvideos.com/new/$page');
        } else {
          uri = Uri.https('www.xvideos.com', '/', {
            'k': 'espanol',
            'sort': sort.xvideosSort,
            'p': '$pZero',
          });
        }
      } else {
        uri = Uri.https('www.xvideos.com', '/', {
          'k': query,
          'sort': sort.xvideosSort,
          'p': '$pZero',
        });
      }

      final res = await http
          .get(uri, headers: _defaultHeaders)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) {
        return const AdultCatalogPage(
            videos: [], totalEstimate: 0, hasMore: false);
      }
      return parseXVideosHtml(res.body, categoryLabel: categoryLabel);
    } catch (e) {
      debugPrint('[AdultCatalog] XVideos fetch error: $e');
      return const AdultCatalogPage(
          videos: [], totalEstimate: 0, hasMore: false);
    }
  }

  static AdultCatalogPage parseXVideosHtml(
    String html, {
    String categoryLabel = 'Todo',
  }) {
    final parts = html.split(RegExp(r'<div\s+id="video_'));
    if (parts.length <= 1) {
      return const AdultCatalogPage(
          videos: [], totalEstimate: 0, hasMore: false);
    }

    final seen = <String>{};
    final videos = <AdultVideo>[];

    for (var i = 1; i < parts.length; i++) {
      final chunk = parts[i];
      final endIdx = chunk.length > 3200 ? 3200 : chunk.length;
      final block = chunk.substring(0, endIdx);

      final idMatch = RegExp(r'^([a-zA-Z0-9]+)"').firstMatch(block);
      final hrefMatch = RegExp(r'href="(/video\.[^"]+)"').firstMatch(block);
      final titleMatch =
          RegExp(r'<p class="title"><a[^>]*title="([^"]+)"').firstMatch(block);
      if (idMatch == null || hrefMatch == null || titleMatch == null) continue;

      final id = idMatch.group(1)!;
      if (!seen.add(id)) continue;

      final thumbMatch = RegExp(r'data-src="(https://[^"]+)"').firstMatch(block) ??
          RegExp(r'<img[^>]*src="(https://thumb[^"]+)"').firstMatch(block);
      final durMatch =
          RegExp(r'<span class="duration">([^<]+)</span>').firstMatch(block);
      final hdMatch =
          RegExp(r'<span class="video-hd-mark">([^<]+)</span>').firstMatch(block);

      final title = decodeHtmlEntities(titleMatch.group(1)!).trim();
      final thumb = thumbMatch?.group(1)?.trim() ?? '';
      if (title.isEmpty || thumb.isEmpty) continue;

      videos.add(AdultVideo(
        id: id,
        title: title,
        thumbUrl: thumb,
        duration: durMatch?.group(1)?.trim() ?? '',
        quality: hdMatch?.group(1)?.trim().toUpperCase() ?? 'HD',
        viewsLabel: 'XVideos',
        rating: '',
        source: AdultSource.xvideos,
        pageUrl: hrefMatch.group(1)!.trim(),
        category: categoryLabel,
      ));
    }

    return AdultCatalogPage(
      videos: videos,
      totalEstimate: videos.length * 100,
      hasMore: videos.length >= 12,
    );
  }

  Future<List<StreamSource>> _resolveXVideosStreams(AdultVideo video) async {
    final fullUrl = video.pageUrl.startsWith('http')
        ? video.pageUrl
        : 'https://www.xvideos.com${video.pageUrl}';
    try {
      final res = await http
          .get(Uri.parse(fullUrl), headers: _defaultHeaders)
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return const [];
      return parseXVideosWatchHtml(res.body);
    } catch (e) {
      debugPrint('[AdultCatalog] XVideos resolve error: $e');
      return const [];
    }
  }

  static List<StreamSource> parseXVideosWatchHtml(String html) {
    const streamHeaders = {
      'Referer': 'https://www.xvideos.com/',
      'User-Agent': _ua,
    };

    final out = <StreamSource>[];
    final hls =
        RegExp(r"setVideoHLS\('([^']+)'\)").firstMatch(html)?.group(1)?.trim();
    final hi = RegExp(r"setVideoUrlHigh\('([^']+)'\)")
        .firstMatch(html)
        ?.group(1)
        ?.trim();
    final lo = RegExp(r"setVideoUrlLow\('([^']+)'\)")
        .firstMatch(html)
        ?.group(1)
        ?.trim();

    if (hls != null && hls.startsWith('http')) {
      out.add(StreamSource(
        url: hls,
        quality: 'HLS HD',
        server: 'XVideos HLS',
        headers: streamHeaders,
      ));
    }
    if (hi != null && hi.startsWith('http')) {
      out.add(StreamSource(
        url: hi,
        quality: 'MP4 HD',
        server: 'XVideos MP4 HD',
        headers: streamHeaders,
      ));
    }
    if (lo != null && lo.startsWith('http')) {
      out.add(StreamSource(
        url: lo,
        quality: 'MP4 SD',
        server: 'XVideos MP4 SD',
        headers: streamHeaders,
      ));
    }
    return out;
  }

  // ── Resolución unificada ───────────────────────────────────────────────────

  Future<List<StreamSource>> resolveStreams(AdultVideo video) {
    switch (video.source) {
      case AdultSource.eporner:
      case AdultSource.all:
        return _resolveEpornerStreams(video);
      case AdultSource.xvideos:
        return _resolveXVideosStreams(video);
    }
  }

  // ── Utilidades ─────────────────────────────────────────────────────────────

  static String formatViews(int views) {
    if (views >= 1000000) {
      return '${(views / 1000000).toStringAsFixed(1)}M vistas';
    }
    if (views >= 1000) {
      return '${(views / 1000).toStringAsFixed(0)}K vistas';
    }
    if (views > 0) return '$views vistas';
    return '';
  }

  static String decodeHtmlEntities(String input) {
    if (!input.contains('&')) return input;
    var s = input
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#039;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&aacute;', 'á')
        .replaceAll('&eacute;', 'é')
        .replaceAll('&iacute;', 'í')
        .replaceAll('&oacute;', 'ó')
        .replaceAll('&uacute;', 'ú')
        .replaceAll('&ntilde;', 'ñ')
        .replaceAll('&uuml;', 'ü')
        .replaceAll('&Aacute;', 'Á')
        .replaceAll('&Eacute;', 'É')
        .replaceAll('&Iacute;', 'Í')
        .replaceAll('&Oacute;', 'Ó')
        .replaceAll('&Uacute;', 'Ú')
        .replaceAll('&Ntilde;', 'Ñ')
        .replaceAll('&iquest;', '¿')
        .replaceAll('&iexcl;', '¡')
        .replaceAll('&nbsp;', ' ');
    s = s.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '');
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
    return s;
  }
}

class _CacheEntry {
  final AdultCatalogPage page;
  final DateTime at;
  const _CacheEntry(this.page, this.at);
}
