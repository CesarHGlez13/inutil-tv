import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../models/models.dart';
import 'ai_microdrama_service.dart';
import 'shared_http_pool.dart';
import 'remote_providers_config.dart';
import 'title_logo_service.dart';
import 'youtube_direct_resolver.dart';

/// Resuelve tráilers oficiales de YouTube a través del proxy TMDB de
/// `meta.inutix.com/tmdb` (cero llaves de terceros en el cliente).
class TrailerService {
  TrailerService._();
  static final TrailerService instance = TrailerService._();

  final Map<String, String?> _cache = {};

  static String get _tmdbBase =>
      '${RemoteProvidersConfig.instance.metaBaseUrl}/tmdb';

  /// Devuelve la URL de YouTube del tráiler oficial (prioridad Español -> Inglés).
  Future<String?> resolveTrailerUrl(
    VodItem item, {
    http.Client? client,
  }) async {
    final clean = TitleLogoService.cleanTitle(item.title);
    if (clean.length < 2) return null;

    final key = '${item.id}|${clean.toLowerCase()}|${item.isSeries}';
    if (_cache.containsKey(key)) return _cache[key];

    final httpClient = client ?? SharedHttpPool.metadata.client;
    try {
      final endpoint = item.isSeries ? 'search/tv' : 'search/movie';
      final yearParam = item.year.trim().length == 4
          ? (item.isSeries
              ? '&first_air_date_year=${item.year.trim()}'
              : '&year=${item.year.trim()}')
          : '';
      List<dynamic> results = const [];
      // 1. Intento exacto con año (si existe); 2. Respaldo sin año por desfase ±1 en catálogos
      for (final suffix in [
        if (yearParam.isNotEmpty) yearParam,
        '',
      ]) {
        final searchUri = Uri.parse(
          '$_tmdbBase/$endpoint?query=${Uri.encodeQueryComponent(clean)}'
          '&language=es-MX$suffix',
        );
        final searchRes = await httpClient.get(searchUri, headers: const {
          'Accept': 'application/json'
        }).timeout(const Duration(seconds: 5));
        if (searchRes.statusCode != 200) continue;
        final searchJson = jsonDecode(searchRes.body);
        final list = searchJson is Map ? searchJson['results'] : null;
        if (list is List && list.isNotEmpty) {
          results = list;
          break;
        }
      }
      if (results.isEmpty) return null;
      final tmdbId =
          (results.first is Map ? results.first['id'] as num? : null)?.toInt();
      if (tmdbId == null || tmdbId <= 0) return null;

      final kind = item.isSeries ? 'tv' : 'movie';
      for (final lang in const ['es-MX', 'es-ES', 'en-US']) {
        final vidUri = Uri.parse(
          '$_tmdbBase/$kind/$tmdbId/videos?language=$lang',
        );
        final vidRes = await httpClient.get(vidUri, headers: const {
          'Accept': 'application/json'
        }).timeout(const Duration(seconds: 5));
        if (vidRes.statusCode != 200) continue;
        final ytKey = pickBestYoutubeTrailerKey(vidRes.body);
        if (ytKey != null) {
          final url = 'https://www.youtube.com/watch?v=$ytKey';
          _cache[key] = url;
          return url;
        }
      }
      _cache[key] = null;
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Selecciona la mejor clave de YouTube (Trailer oficial > Teaser > cualquiera).
  static String? pickBestYoutubeTrailerKey(String body) {
    try {
      final decoded = jsonDecode(body);
      final results = decoded is Map ? decoded['results'] : null;
      if (results is! List || results.isEmpty) return null;

      String? fallbackTeaser;
      String? fallbackAny;
      for (final r in results) {
        if (r is! Map) continue;
        final site = (r['site'] ?? '').toString().toLowerCase();
        final key = (r['key'] ?? '').toString().trim();
        if (site != 'youtube' || key.isEmpty) continue;
        final type = (r['type'] ?? '').toString().toLowerCase();
        final official = r['official'] == true;
        if (type == 'trailer' && official) return key;
        if (type == 'trailer' && fallbackTeaser == null) fallbackTeaser = key;
        if (type == 'teaser' && fallbackTeaser == null) fallbackTeaser = key;
        fallbackAny ??= key;
      }
      return fallbackTeaser ?? fallbackAny;
    } catch (_) {
      return null;
    }
  }

  /// Resuelve streams directos reproducibles DENTRO de `PlayerScreen` (sin
  /// salir a la app de YouTube ni ver anuncios) para el tráiler oficial de [item].
  Future<List<StreamSource>> resolveInAppTrailerSources(
    VodItem item, {
    http.Client? client,
  }) async {
    // Si es un título curado de Inutix Lab IA (YouTube), usar su propio video/ep.1
    if (item.provider == 'inutix_lab') {
      final rawId =
          item.episodes.isNotEmpty ? item.episodes.first.slug : item.slug;
      if (rawId.isNotEmpty) {
        return YoutubeDirectResolver.instance.resolveSources(
          rawId,
          labelPrefix: 'Tráiler',
          client: client,
        );
      }
    }
    // Microdramas IA (StardustTV...): el primer ep.1 ES el tráiler/preview público.
    if (item.provider == 'stardust' ||
        item.provider == 'huangguo' ||
        item.provider == AiMicrodramaService.provider) {
      final rawId =
          item.episodes.isNotEmpty ? item.episodes.first.slug : item.slug;
      if (rawId.startsWith('hls:')) {
        return [
          StreamSource(
            url: rawId.substring(4),
            quality: '1080p · IA',
            headers: AiMicrodramaService.streamHeaders,
            server: 'StardustTV',
          ),
        ];
      }
      if (rawId.startsWith('mp4:')) {
        final url = rawId.substring(4);
        if (url.startsWith('http')) {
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
      }
    }
    final url = await resolveTrailerUrl(item, client: client);
    if (url == null || url.isEmpty) return const [];
    return YoutubeDirectResolver.instance.resolveSources(
      url,
      labelPrefix: 'Tráiler',
      client: client,
    );
  }

  /// Abre el tráiler oficial (o búsqueda de tráiler en YouTube como respaldo).
  Future<bool> openTrailer(VodItem item, {http.Client? client}) async {
    final direct = await resolveTrailerUrl(item, client: client);
    final target = direct ??
        'https://www.youtube.com/results?search_query='
            '${Uri.encodeQueryComponent("${TitleLogoService.cleanTitle(item.title)} trailer oficial español")}';
    try {
      return await launchUrl(
        Uri.parse(target),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  void resetForTest() => _cache.clear();
}
