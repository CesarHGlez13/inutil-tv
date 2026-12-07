import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../models/models.dart';
import 'remote_providers_config.dart';
import 'title_logo_service.dart';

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

    final httpClient = client ?? http.Client();
    final owns = client == null;
    try {
      final endpoint = item.isSeries ? 'search/tv' : 'search/movie';
      final yearParam = item.year.trim().length == 4
          ? (item.isSeries
              ? '&first_air_date_year=${item.year.trim()}'
              : '&year=${item.year.trim()}')
          : '';
      final searchUri = Uri.parse(
        '$_tmdbBase/$endpoint?query=${Uri.encodeQueryComponent(clean)}'
        '&language=es-MX$yearParam',
      );
      final searchRes = await httpClient
          .get(searchUri, headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 5));
      if (searchRes.statusCode != 200) return null;

      final searchJson = jsonDecode(searchRes.body);
      final results = searchJson is Map ? searchJson['results'] : null;
      if (results is! List || results.isEmpty) return null;
      final tmdbId =
          (results.first is Map ? results.first['id'] as num? : null)?.toInt();
      if (tmdbId == null || tmdbId <= 0) return null;

      final kind = item.isSeries ? 'tv' : 'movie';
      for (final lang in const ['es-MX', 'es-ES', 'en-US']) {
        final vidUri = Uri.parse(
          '$_tmdbBase/$kind/$tmdbId/videos?language=$lang',
        );
        final vidRes = await httpClient
            .get(vidUri, headers: const {'Accept': 'application/json'})
            .timeout(const Duration(seconds: 5));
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
    } finally {
      if (owns) httpClient.close();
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
