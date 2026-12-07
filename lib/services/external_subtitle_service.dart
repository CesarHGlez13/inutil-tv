import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'remote_providers_config.dart';
import 'title_logo_service.dart';

/// Subtítulo externo real encontrado en línea (OpenSubtitles v3 vía Stremio).
@immutable
class ExternalSubtitleEntry {
  final String id;
  final String label;
  final String language;
  final String url;
  final String format;
  final bool hearingImpaired;

  const ExternalSubtitleEntry({
    required this.id,
    required this.label,
    required this.language,
    required this.url,
    this.format = 'srt',
    this.hearingImpaired = false,
  });
}

/// Buscador y descargador de subtítulos externos reales en Español / Inglés
/// sin llaves en el cliente:
/// 1. Resuelve TMDB ID + IMDB ID vía `meta.inutix.com/tmdb` (`external_ids`).
/// 2. Consulta el catálogo público **OpenSubtitles v3** (`opensubtitles-v3.strem.io`),
///    priorizando Español Latino / Español y descargando el `.srt` UTF-8 real.
class ExternalSubtitleService {
  ExternalSubtitleService._();
  static final ExternalSubtitleService instance = ExternalSubtitleService._();

  final Map<String, String> _imdbCache = {};
  final Map<String, List<ExternalSubtitleEntry>> _resultsCache = {};

  static String get _tmdbBase =>
      '${RemoteProvidersConfig.instance.metaBaseUrl}/tmdb';

  /// Busca subtítulos reales en español (con respaldo inglés) para película o episodio.
  Future<List<ExternalSubtitleEntry>> search({
    required String title,
    String year = '',
    bool isSeries = false,
    int seasonNumber = 1,
    int episodeNumber = 1,
    String language = 'es',
    http.Client? client,
  }) async {
    final clean = TitleLogoService.cleanTitle(title);
    if (clean.length < 2) return const [];

    final cacheKey =
        '${clean.toLowerCase()}|$year|$isSeries|s${seasonNumber}e$episodeNumber|$language';
    final cached = _resultsCache[cacheKey];
    if (cached != null) return cached;

    final httpClient = client ?? http.Client();
    final owns = client == null;
    try {
      final imdbId = await _resolveImdbId(
        clean,
        year: year,
        isSeries: isSeries,
        client: httpClient,
      );
      if (imdbId == null || !imdbId.startsWith('tt')) return const [];

      final subPath = isSeries
          ? '/subtitles/series/$imdbId:$seasonNumber:$episodeNumber.json'
          : '/subtitles/movie/$imdbId.json';
      final uri = Uri.https('opensubtitles-v3.strem.io', subPath);
      final res = await httpClient
          .get(
            uri,
            headers: const {
              'Accept': 'application/json',
              'User-Agent': 'InutixTV/3.3',
            },
          )
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return const [];

      final entries = parseStremioSubtitlesResponse(
        res.body,
        preferredLanguage: language,
      );
      if (entries.isNotEmpty) {
        _resultsCache[cacheKey] = entries;
      }
      return entries;
    } catch (_) {
      return const [];
    } finally {
      if (owns) httpClient.close();
    }
  }

  /// Parsea de forma pura la respuesta JSON de OpenSubtitles v3 (`strem.io`),
  /// priorizando Español Latino > Español > Inglés.
  static List<ExternalSubtitleEntry> parseStremioSubtitlesResponse(
    String body, {
    String preferredLanguage = 'es',
  }) {
    try {
      final decoded = jsonDecode(body);
      final rawSubs = decoded is Map ? decoded['subtitles'] : null;
      if (rawSubs is! List) return const [];

      final scored = <({int score, ExternalSubtitleEntry entry})>[];
      var idx = 0;
      for (final item in rawSubs) {
        if (item is! Map) continue;
        final url = (item['url'] ?? '').toString().trim();
        if (!url.startsWith('http')) continue;
        final langRaw = (item['lang'] ?? '').toString().trim().toLowerCase();
        final fileName =
            (item['subtitleFileName'] ?? item['movieReleaseName'] ?? '')
                .toString()
                .trim();
        final releaseGroup = (item['releaseGroup'] ?? '').toString().trim();
        final lowerName = '$fileName $releaseGroup'.toLowerCase();

        final isSpanish = langRaw == 'spa' ||
            langRaw == 'es' ||
            langRaw == 'spn' ||
            langRaw.startsWith('es-') ||
            langRaw == 'spl';
        final isEnglish = langRaw == 'eng' || langRaw == 'en';
        if (preferredLanguage == 'es' && !isSpanish && !isEnglish) continue;

        idx++;
        final isLatino = lowerName.contains('latino') ||
            lowerName.contains('latam') ||
            lowerName.contains('mexico') ||
            lowerName.contains('es-mx') ||
            langRaw == 'spl';
        final hi = lowerName.contains('sdh') ||
            lowerName.contains(' hi') ||
            lowerName.contains('.hi.');

        var score = 0;
        if (isSpanish) {
          score += isLatino ? 100 : 80;
        } else if (isEnglish) {
          score += 30;
        }
        if (hi) score -= 5;

        final langLabel = isSpanish
            ? (isLatino ? 'Español Latino' : 'Español')
            : (isEnglish ? 'Inglés' : langRaw.toUpperCase());
        final detail = fileName.isNotEmpty
            ? fileName.replaceAll(RegExp(r'\.(srt|vtt)$', caseSensitive: false), '')
            : (releaseGroup.isNotEmpty ? releaseGroup : 'OpenSubtitles #$idx');
        final shortDetail =
            detail.length > 48 ? '${detail.substring(0, 48)}…' : detail;

        scored.add((
          score: score,
          entry: ExternalSubtitleEntry(
            id: (item['id'] ?? 'os_$idx').toString(),
            label: '$langLabel · $shortDetail${hi ? " (CC)" : ""}',
            language: langLabel,
            url: url,
            format: url.toLowerCase().endsWith('.vtt') ? 'vtt' : 'srt',
            hearingImpaired: hi,
          ),
        ));
      }

      scored.sort((a, b) => b.score.compareTo(a.score));
      return scored.take(12).map((e) => e.entry).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Descarga el subtítulo externo `.srt`/`.vtt` UTF-8 a un archivo local temporal
  /// para que `libmpv` lo cargue al instante sin bloqueos de red.
  Future<String?> downloadToTempFile(
    ExternalSubtitleEntry entry, {
    http.Client? client,
  }) async {
    final httpClient = client ?? http.Client();
    final owns = client == null;
    try {
      final res = await httpClient
          .get(
            Uri.parse(entry.url),
            headers: const {'User-Agent': 'InutixTV/3.3'},
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200 || res.bodyBytes.isEmpty) return null;
      final dir = await getTemporaryDirectory();
      final ext = entry.format == 'vtt' ? 'vtt' : 'srt';
      final safeId = entry.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final file = File('${dir.path}/inutix_sub_$safeId.$ext');
      await file.writeAsBytes(res.bodyBytes, flush: true);
      return file.path;
    } catch (_) {
      return null;
    } finally {
      if (owns) httpClient.close();
    }
  }

  Future<String?> _resolveImdbId(
    String cleanTitle, {
    required String year,
    required bool isSeries,
    required http.Client client,
  }) async {
    final key = '${cleanTitle.toLowerCase()}|$year|$isSeries';
    if (_imdbCache.containsKey(key)) return _imdbCache[key];

    final endpoint = isSeries ? 'search/tv' : 'search/movie';
    final yearParam = year.trim().length == 4
        ? (isSeries
            ? '&first_air_date_year=${year.trim()}'
            : '&year=${year.trim()}')
        : '';
    final searchUri = Uri.parse(
      '$_tmdbBase/$endpoint?query=${Uri.encodeQueryComponent(cleanTitle)}'
      '&language=es-MX$yearParam',
    );
    final searchRes = await client
        .get(searchUri, headers: const {'Accept': 'application/json'})
        .timeout(const Duration(seconds: 5));
    if (searchRes.statusCode != 200) return null;
    final decoded = jsonDecode(searchRes.body);
    final results = decoded is Map ? decoded['results'] : null;
    if (results is! List || results.isEmpty) return null;
    final first = results.first;
    final tmdbId = first is Map ? (first['id'] as num?)?.toInt() : null;
    if (tmdbId == null || tmdbId <= 0) return null;

    final kind = isSeries ? 'tv' : 'movie';
    final extUri = Uri.parse('$_tmdbBase/$kind/$tmdbId/external_ids');
    final extRes = await client
        .get(extUri, headers: const {'Accept': 'application/json'})
        .timeout(const Duration(seconds: 5));
    if (extRes.statusCode != 200) return null;
    final extJson = jsonDecode(extRes.body);
    final imdbId =
        extJson is Map ? (extJson['imdb_id'] ?? '').toString().trim() : '';
    if (imdbId.startsWith('tt')) {
      _imdbCache[key] = imdbId;
      return imdbId;
    }
    return null;
  }

  @visibleForTesting
  void resetForTest() {
    _imdbCache.clear();
    _resultsCache.clear();
  }
}
