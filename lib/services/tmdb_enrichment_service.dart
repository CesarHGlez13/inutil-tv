import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/models.dart';
import 'adult_content_filter.dart';
import 'ai_microdrama_service.dart';
import 'profile_service.dart';
import 'remote_providers_config.dart';
import 'shared_http_pool.dart';
import 'title_logo_service.dart';

/// Miembro de reparto o dirección enriquecido desde el proxy TMDB de Inutix.
@immutable
class CastMember {
  final String name;
  final String role;
  final String profileUrl;

  const CastMember({
    required this.name,
    this.role = '',
    this.profileUrl = '',
  });
}

/// Ficha editorial completa (Reparto, Director, Estudio, Saga y próximo capítulo)
/// al nivel de HBO Max / Netflix / Crunchyroll.
@immutable
class TmdbRichCredits {
  final List<CastMember> cast;
  final String directorOrCreator;
  final List<String> studios;
  final String collectionName;
  final String contentRating;
  final String? nextAirDate;
  final int? nextEpisodeNumber;
  final bool hasRecentEpisode;

  /// Géneros reales de TMDB (base de datos) para el filtro del Perfil Niños.
  final List<String> genreNames;

  /// `true` cuando TMDB marca el título como adulto (`adult: true`).
  final bool isAdult;

  const TmdbRichCredits({
    this.cast = const [],
    this.directorOrCreator = '',
    this.studios = const [],
    this.collectionName = '',
    this.contentRating = '',
    this.nextAirDate,
    this.nextEpisodeNumber,
    this.hasRecentEpisode = false,
    this.genreNames = const [],
    this.isAdult = false,
  });

  bool get isEmpty =>
      cast.isEmpty &&
      directorOrCreator.isEmpty &&
      studios.isEmpty &&
      collectionName.isEmpty &&
      contentRating.isEmpty;
}

/// Entrada del Calendario Simulcast semanal de Anime (Lunes a Domingo).
@immutable
class SimulcastEntry {
  final String title;
  final String coverUrl;
  final int episodeNumber;
  final DateTime airingAt;
  final int weekday; // 1 = Lunes .. 7 = Domingo
  final String studio;

  const SimulcastEntry({
    required this.title,
    required this.coverUrl,
    required this.episodeNumber,
    required this.airingAt,
    required this.weekday,
    this.studio = '',
  });

  VodItem toSearchableVodItem() => VodItem(
        id: 'sim_${title.toLowerCase().replaceAll(RegExp(r"[^a-z0-9]+"), "_")}',
        title: title,
        poster: coverUrl,
        backdrop: coverUrl,
        genre: studio.isNotEmpty
            ? 'Anime · $studio · Sub Español'
            : 'Anime · En Emisión · Sub Español',
        isSeries: true,
        isAnime: true,
        isAiring: true,
        provider: 'jkanime',
      );
}

/// Colección / Hub curado estilo HBO Max / Disney+ / Crunchyroll.
@immutable
class EditorialHub {
  final String id;
  final String title;
  final String subtitle;
  final String searchQuery;
  final List<String> matchKeywords;
  final int accentColorValue;
  final bool isAnimeOnly;

  const EditorialHub({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.searchQuery,
    required this.matchKeywords,
    required this.accentColorValue,
    this.isAnimeOnly = false,
  });
}

/// Enriquecedor editorial de Inutix TV:
/// - Reparto, director, estudio, sagas y aviso de nuevo episodio vía `meta.inutix.com/tmdb`.
/// - Calendario semanal Simulcast (Lunes–Domingo) vía AniList GraphQL (sin API key).
/// - Hubs / Colecciones editoriales (Studio Ghibli, MAPPA, Universo Marvel, DC, A24, Sci-Fi).
class TmdbEnrichmentService {
  TmdbEnrichmentService._();
  static final TmdbEnrichmentService instance = TmdbEnrichmentService._();

  static const List<EditorialHub> hubs = [
    EditorialHub(
      id: 'mappa',
      title: 'Estudio MAPPA',
      subtitle: 'Jujutsu Kaisen · Chainsaw Man · AoT',
      searchQuery: 'jujutsu kaisen',
      matchKeywords: [
        'jujutsu',
        'chainsaw',
        'titan',
        'vinland',
        'hell',
        'dorohedoro',
        'ranma'
      ],
      accentColorValue: 0xFFE11D48,
      isAnimeOnly: true,
    ),
    EditorialHub(
      id: 'ghibli',
      title: 'Studio Ghibli',
      subtitle: 'Clásicos animados eternos',
      searchQuery: 'studio ghibli',
      matchKeywords: [
        'chihiro',
        'totoro',
        'howl',
        'mononoke',
        'ponyo',
        'kiki',
        'ghibli',
        'garza'
      ],
      accentColorValue: 0xFF0EA5E9,
    ),
    EditorialHub(
      id: 'marvel',
      title: 'Universo Marvel',
      subtitle: 'Vengadores · Spider-Man · X-Men',
      searchQuery: 'avengers',
      matchKeywords: [
        'marvel',
        'avengers',
        'vengadores',
        'spider',
        'deadpool',
        'iron man',
        'thor',
        'loki',
        'x-men'
      ],
      accentColorValue: 0xFFDC2626,
    ),
    EditorialHub(
      id: 'dc',
      title: 'Universo DC',
      subtitle: 'Batman · Superman · Liga de la Justicia',
      searchQuery: 'batman',
      matchKeywords: [
        'batman',
        'superman',
        'joker',
        'justice league',
        'flash',
        'aquaman',
        'penguin',
        'pinguino'
      ],
      accentColorValue: 0xFF2563EB,
    ),
    EditorialHub(
      id: 'shonen_top',
      title: 'Shōnen Legendarios',
      subtitle: 'One Piece · Demon Slayer · Dragon Ball',
      searchQuery: 'demon slayer',
      matchKeywords: [
        'one piece',
        'kimetsu',
        'demon slayer',
        'dragon ball',
        'naruto',
        'bleach',
        'black clover',
        'solo leveling'
      ],
      accentColorValue: 0xFFF59E0B,
      isAnimeOnly: true,
    ),
  ];

  final Map<String, TmdbRichCredits> _creditsCache = {};
  final Map<String, bool?> _safetyCache = {};
  final Map<String, Future<bool?>> _safetyInFlight = {};
  List<SimulcastEntry>? _simulcastCache;
  DateTime? _simulcastFetchedAt;

  static String get _tmdbBase =>
      '${RemoteProvidersConfig.instance.metaBaseUrl}/tmdb';

  /// Certificaciones oficiales consideradas **para adultos** (no aptas para
  /// el Perfil Niños): US `TV-MA`/`R`/`NC-17`, MX `C`/`D`, GB/ES/DE/BR `18`/`18+`,
  /// `R18`/`R-18`, `X`/`XXX`, `AO`.
  static final RegExp _adultCertRe = RegExp(
    r'^(?:TV-?MA|NC-?17|R|R-?18|X{1,3}|AO|MA|MA15\+|18\+?|[CD])$',
    caseSensitive: false,
  );

  @visibleForTesting
  static bool isAdultCertification(String cert) {
    final c = cert.trim();
    if (c.isEmpty) return false;
    return _adultCertRe.hasMatch(c);
  }

  /// Extrae la certificación oficial más relevante de una respuesta TMDB con
  /// `append_to_response=content_ratings` (TV) o `release_dates` (Película).
  /// Prioriza US, MX, ES, GB, DE, BR; si cualquiera marca adulto, devuelve esa
  /// certificación para proteger el Perfil Niños.
  @visibleForTesting
  static String extractOfficialCertification(
    Map<String, dynamic> d, {
    required bool isSeries,
  }) {
    const priorityCountries = ['US', 'MX', 'ES', 'GB', 'DE', 'BR'];
    final foundByCountry = <String, String>{};
    String? anyAdult;

    if (isSeries) {
      final cr = d['content_ratings'];
      final list = cr is Map ? cr['results'] : null;
      if (list is List) {
        for (final entry in list) {
          if (entry is! Map) continue;
          final iso = (entry['iso_3166_1'] ?? '').toString().toUpperCase();
          final rating = (entry['rating'] ?? '').toString().trim();
          if (rating.isEmpty) continue;
          if (priorityCountries.contains(iso)) {
            foundByCountry.putIfAbsent(iso, () => rating);
            if (isAdultCertification(rating)) anyAdult ??= rating;
          }
        }
      }
    } else {
      final rd = d['release_dates'];
      final list = rd is Map ? rd['results'] : null;
      if (list is List) {
        for (final entry in list) {
          if (entry is! Map) continue;
          final iso = (entry['iso_3166_1'] ?? '').toString().toUpperCase();
          if (!priorityCountries.contains(iso)) continue;
          final dates = entry['release_dates'];
          if (dates is! List) continue;
          for (final item in dates) {
            if (item is! Map) continue;
            final cert = (item['certification'] ?? '').toString().trim();
            if (cert.isEmpty) continue;
            foundByCountry.putIfAbsent(iso, () => cert);
            if (isAdultCertification(cert)) anyAdult ??= cert;
          }
        }
      }
    }

    if (anyAdult != null) return anyAdult;
    for (final iso in priorityCountries) {
      final v = foundByCountry[iso];
      if (v != null && v.isNotEmpty) return v;
    }
    return '';
  }

  /// Resuelve Reparto, Director, Estudio, Colección y estado de episodio reciente.
  Future<TmdbRichCredits?> fetchRichCredits(
    VodItem item, {
    http.Client? client,
  }) async {
    if (item.provider == 'inutix_lab') return null;
    if (item.provider == 'stardust' ||
        item.provider == 'huangguo' ||
        item.provider == AiMicrodramaService.provider) {
      return null;
    }
    final clean = TitleLogoService.cleanTitle(item.title);
    if (clean.length < 2) return null;
    final cacheKey = '${item.isSeries ? "tv" : "mv"}|${clean.toLowerCase()}';
    if (_creditsCache.containsKey(cacheKey)) return _creditsCache[cacheKey];

    final httpClient = client ?? SharedHttpPool.metadata.client;
    try {
      final endpoint = item.isSeries ? 'search/tv' : 'search/movie';
      final searchUri = Uri.parse(
        '$_tmdbBase/$endpoint?query=${Uri.encodeQueryComponent(clean)}&language=es-MX',
      );
      final searchRes = await httpClient.get(searchUri, headers: const {
        'Accept': 'application/json'
      }).timeout(const Duration(seconds: 5));
      if (searchRes.statusCode != 200) return null;
      final searchJson = jsonDecode(searchRes.body);
      final results = searchJson is Map ? searchJson['results'] : null;
      if (results is! List || results.isEmpty) return null;
      final tmdbId =
          (results.first is Map ? results.first['id'] as num? : null)?.toInt();
      if (tmdbId == null || tmdbId <= 0) return null;

      final kind = item.isSeries ? 'tv' : 'movie';
      final appendExtra = item.isSeries ? 'credits,content_ratings' : 'credits,release_dates';
      final detailUri = Uri.parse(
        '$_tmdbBase/$kind/$tmdbId?language=es-MX&append_to_response=$appendExtra',
      );
      final detailRes = await httpClient.get(detailUri, headers: const {
        'Accept': 'application/json'
      }).timeout(const Duration(seconds: 5));
      if (detailRes.statusCode != 200) return null;
      final d = jsonDecode(detailRes.body);
      if (d is! Map<String, dynamic>) return null;

      final credits = parseRichCreditsJson(d, isSeries: item.isSeries);
      if (!credits.isEmpty) {
        _creditsCache[cacheKey] = credits;
        if (_creditsCache.length > 100) {
          _creditsCache.remove(_creditsCache.keys.first);
        }
      }
      return credits;
    } catch (e) {
      debugPrint('[TmdbEnrichment] credits error (${item.title}): $e');
      return null;
    }
  }

  /// Calificación infantil desde la base de datos TMDB (con `content_ratings`
  /// en TV y `release_dates` en cine, caché propia separada de `_creditsCache`,
  /// dedupe de peticiones concurrentes y persistencia en [AdultContentFilter]).
  ///
  /// Devuelve `false` si TMDB marca `adult: true`, certificación adulta
  /// (`TV-MA`/`R`/`NC-17`/`18+`/`C`/`D`) o género adulto (Terror/Crimen/Suspenso/
  /// Hentai/Ecchi). `true` si es apto; `null` si no se pudo consultar.
  Future<bool?> fetchKidsRating(VodItem item) async {
    if (item.provider == 'inutix_lab' ||
        item.provider == 'stardust' ||
        item.provider == 'huangguo') {
      return null;
    }
    final persisted = AdultContentFilter.instance.tmdbKidsAllowed(item);
    if (persisted != null) return persisted;

    final clean = TitleLogoService.cleanTitle(item.title);
    if (clean.length < 2) return null;
    final cacheKey =
        '${item.isSeries ? "tv" : "mv"}|${clean.toLowerCase()}|${item.year.trim()}';
    if (_safetyCache.containsKey(cacheKey)) return _safetyCache[cacheKey];

    final existing = _safetyInFlight[cacheKey];
    if (existing != null) return existing;

    final future = _fetchKidsRatingNetwork(item, clean, cacheKey);
    _safetyInFlight[cacheKey] = future;
    try {
      return await future;
    } finally {
      _safetyInFlight.remove(cacheKey);
    }
  }

  Future<bool?> _fetchKidsRatingNetwork(
    VodItem item,
    String clean,
    String cacheKey,
  ) async {
    final httpClient = SharedHttpPool.metadata.client;
    try {
      final endpoint = item.isSeries ? 'search/tv' : 'search/movie';
      final searchUri = Uri.parse(
        '$_tmdbBase/$endpoint?query=${Uri.encodeQueryComponent(clean)}&language=es-MX',
      );
      final searchRes = await httpClient.get(searchUri, headers: const {
        'Accept': 'application/json'
      }).timeout(const Duration(seconds: 4));
      if (searchRes.statusCode != 200) return null;
      final searchJson = jsonDecode(searchRes.body);
      final results = searchJson is Map ? searchJson['results'] : null;
      if (results is! List || results.isEmpty) return null;
      final tmdbId =
          (results.first is Map ? results.first['id'] as num? : null)?.toInt();
      if (tmdbId == null || tmdbId <= 0) return null;

      final kind = item.isSeries ? 'tv' : 'movie';
      final append = item.isSeries ? 'content_ratings' : 'release_dates';
      final detailUri = Uri.parse(
        '$_tmdbBase/$kind/$tmdbId?language=es-MX&append_to_response=$append',
      );
      final detailRes = await httpClient.get(detailUri, headers: const {
        'Accept': 'application/json'
      }).timeout(const Duration(seconds: 4));
      if (detailRes.statusCode != 200) return null;
      final d = jsonDecode(detailRes.body);
      if (d is! Map<String, dynamic>) return null;

      final adult = d['adult'] == true;
      final cert = extractOfficialCertification(d, isSeries: item.isSeries);
      final adultByCert = isAdultCertification(cert);
      final genreNames = <String>[];
      if (d['genres'] is List) {
        for (final g in (d['genres'] as List).take(6)) {
          if (g is! Map) continue;
          final n = (g['name'] ?? '').toString().trim();
          if (n.isNotEmpty && !genreNames.contains(n)) genreNames.add(n);
        }
      }

      final blocked = adult ||
          adultByCert ||
          ProfileService.isExplicitAdult(
            item.copyWith(genre: genreNames.join(' · ')),
          );
      final allowed = !blocked;

      _safetyCache[cacheKey] = allowed;
      if (_safetyCache.length > 200) {
        _safetyCache.remove(_safetyCache.keys.first);
      }
      AdultContentFilter.instance.recordTmdbVerdict(
        item,
        kidsAllowed: allowed,
      );
      return allowed;
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static TmdbRichCredits parseRichCreditsJson(
    Map<String, dynamic> d, {
    required bool isSeries,
  }) {
    final cast = <CastMember>[];
    String directorOrCreator = '';
    final credits = d['credits'];
    if (credits is Map) {
      final rawCast = credits['cast'];
      if (rawCast is List) {
        for (final c in rawCast.take(10)) {
          if (c is! Map) continue;
          final name = (c['name'] ?? '').toString().trim();
          if (name.isEmpty) continue;
          final role = (c['character'] ?? '').toString().trim();
          final path = (c['profile_path'] ?? '').toString().trim();
          cast.add(
            CastMember(
              name: name,
              role: role,
              profileUrl:
                  path.isNotEmpty ? 'https://image.tmdb.org/t/p/w185$path' : '',
            ),
          );
        }
      }
      final rawCrew = credits['crew'];
      if (rawCrew is List) {
        for (final c in rawCrew) {
          if (c is! Map) continue;
          final job = (c['job'] ?? '').toString().toLowerCase();
          if (job == 'director' || job == 'executive producer') {
            final n = (c['name'] ?? '').toString().trim();
            if (n.isNotEmpty) {
              directorOrCreator = n;
              if (job == 'director') break;
            }
          }
        }
      }
    }

    if (directorOrCreator.isEmpty && d['created_by'] is List) {
      final creators = (d['created_by'] as List)
          .whereType<Map>()
          .map((m) => (m['name'] ?? '').toString().trim())
          .where((n) => n.isNotEmpty)
          .take(2)
          .toList();
      directorOrCreator = creators.join(', ');
    }

    final studios = <String>[];
    final rawCompanies = d['production_companies'];
    if (rawCompanies is List) {
      for (final p in rawCompanies.take(3)) {
        if (p is! Map) continue;
        final n = (p['name'] ?? '').toString().trim();
        if (n.isNotEmpty && !studios.contains(n)) studios.add(n);
      }
    }
    if (studios.isEmpty && d['networks'] is List) {
      for (final p in (d['networks'] as List).take(2)) {
        if (p is! Map) continue;
        final n = (p['name'] ?? '').toString().trim();
        if (n.isNotEmpty && !studios.contains(n)) studios.add(n);
      }
    }

    String collectionName = '';
    if (d['belongs_to_collection'] is Map) {
      collectionName =
          (d['belongs_to_collection']['name'] ?? '').toString().trim();
    }

    String? nextAirDate;
    int? nextEpisodeNumber;
    bool hasRecentEpisode = false;
    if (isSeries) {
      if (d['next_episode_to_air'] is Map) {
        final nxt = d['next_episode_to_air'] as Map;
        final ad = (nxt['air_date'] ?? '').toString().trim();
        if (ad.isNotEmpty) nextAirDate = ad;
        nextEpisodeNumber = (nxt['episode_number'] as num?)?.toInt();
      }
      if (d['last_episode_to_air'] is Map) {
        final last = d['last_episode_to_air'] as Map;
        final ad = (last['air_date'] ?? '').toString().trim();
        final parsed = DateTime.tryParse(ad);
        if (parsed != null &&
            DateTime.now().difference(parsed).inDays.abs() <= 10) {
          hasRecentEpisode = true;
        }
      }
    }

    final genreNames = <String>[];
    if (d['genres'] is List) {
      for (final g in (d['genres'] as List).take(6)) {
        if (g is! Map) continue;
        final n = (g['name'] ?? '').toString().trim();
        if (n.isNotEmpty && !genreNames.contains(n)) genreNames.add(n);
      }
    }
    final officialCert = extractOfficialCertification(d, isSeries: isSeries);
    final isAdultFlag = d['adult'] == true || isAdultCertification(officialCert);
    return TmdbRichCredits(
      cast: cast,
      directorOrCreator: directorOrCreator,
      studios: studios,
      collectionName: collectionName,
      contentRating:
          officialCert.isNotEmpty ? officialCert : (isAdultFlag ? '18+' : ''),
      nextAirDate: nextAirDate,
      nextEpisodeNumber: nextEpisodeNumber,
      hasRecentEpisode: hasRecentEpisode,
      genreNames: genreNames,
      isAdult: isAdultFlag,
    );
  }

  /// Calendario semanal Simulcast (Lunes–Domingo) estilo Crunchyroll usando
  /// AniList GraphQL (sin API key, caché 4 horas).
  Future<List<SimulcastEntry>> fetchWeeklySimulcast({
    http.Client? client,
  }) async {
    if (_simulcastCache != null &&
        _simulcastFetchedAt != null &&
        DateTime.now().difference(_simulcastFetchedAt!) <
            const Duration(hours: 4)) {
      return _simulcastCache!;
    }

    final httpClient = client ?? SharedHttpPool.metadata.client;
    final now = DateTime.now();
    final startSec =
        now.subtract(const Duration(days: 1)).millisecondsSinceEpoch ~/ 1000;
    final endSec =
        now.add(const Duration(days: 7)).millisecondsSinceEpoch ~/ 1000;

    const gql = '''
query (\$start: Int, \$end: Int) {
  Page(page: 1, perPage: 50) {
    airingSchedules(airingAt_greater: \$start, airingAt_lesser: \$end, sort: TIME) {
      airingAt
      episode
      media {
        isAdult
        genres
        popularity
        title { romaji english }
        coverImage { large }
        studios(isMain: true) { nodes { name } }
      }
    }
  }
}
''';
    try {
      final res = await httpClient
          .post(
            Uri.parse('https://graphql.anilist.co'),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({
              'query': gql,
              'variables': {'start': startSec, 'end': endSec},
            }),
          )
          .timeout(const Duration(seconds: 7));
      if (res.statusCode != 200) return _simulcastCache ?? const [];
      final decoded = jsonDecode(res.body);
      final parsed = parseSimulcastResponse(decoded);
      if (parsed.isNotEmpty) {
        _simulcastCache = parsed;
        _simulcastFetchedAt = DateTime.now();
      }
      return parsed;
    } catch (e) {
      debugPrint('[TmdbEnrichment] simulcast error: $e');
      return _simulcastCache ?? const [];
    }
  }

  @visibleForTesting
  static List<SimulcastEntry> parseSimulcastResponse(dynamic decoded) {
    if (decoded is! Map) return const [];
    final data = decoded['data'];
    if (data is! Map) return const [];
    final page = data['Page'];
    if (page is! Map) return const [];
    final schedules = page['airingSchedules'];
    if (schedules is! List) return const [];

    final entries = <SimulcastEntry>[];
    final seenTitles = <String>{};
    for (final s in schedules) {
      if (s is! Map) continue;
      final media = s['media'];
      if (media is! Map || media['isAdult'] == true) continue;
      final rawGenres = media['genres'];
      if (rawGenres is List) {
        final hasAdultGenre = rawGenres.any((g) {
          final l = g.toString().toLowerCase();
          return l == 'hentai' || l == 'ecchi';
        });
        if (hasAdultGenre) continue;
      }
      final pop = (media['popularity'] as num?)?.toInt() ?? 0;
      if (pop < 2500)
        continue; // Filtrar títulos sin relevancia para mantener calidad
      final titleMap = media['title'] as Map? ?? const {};
      final title =
          ((titleMap['english'] ?? titleMap['romaji']) ?? '').toString().trim();
      if (title.isEmpty || !seenTitles.add(title.toLowerCase())) continue;
      final cover =
          ((media['coverImage'] as Map?)?['large'] ?? '').toString().trim();
      final epNum = (s['episode'] as num?)?.toInt() ?? 1;
      final airSec = (s['airingAt'] as num?)?.toInt() ?? 0;
      if (airSec <= 0) continue;
      final airDt =
          DateTime.fromMillisecondsSinceEpoch(airSec * 1000).toLocal();
      String studio = '';
      final stNodes =
          ((media['studios'] as Map?)?['nodes'] as List?) ?? const [];
      if (stNodes.isNotEmpty && stNodes.first is Map) {
        studio = (stNodes.first['name'] ?? '').toString().trim();
      }
      entries.add(
        SimulcastEntry(
          title: title,
          coverUrl: cover,
          episodeNumber: epNum,
          airingAt: airDt,
          weekday: airDt.weekday,
          studio: studio,
        ),
      );
    }
    return entries;
  }

  final Map<String, List<String>> _personStudioCache = {};

  /// Resuelve títulos conocidos de un estudio (`MAPPA`, `Studio Ghibli`, `A24`),
  /// director (`Denis Villeneuve`) o actor (`Keanu Reeves`) vía el proxy TMDB
  /// de `meta.inutix.com/tmdb`, para que tocar cualquier chip de Reparto o
  /// Estudio en la ficha muestre sus películas/series reales en Búsqueda.
  Future<List<String>> resolveTitlesForPersonOrStudio(
    String rawQuery, {
    int limit = 4,
    http.Client? client,
  }) async {
    final q = rawQuery.trim();
    if (q.length < 3) return const [];
    final key = q.toLowerCase();
    final cached = _personStudioCache[key];
    if (cached != null) return cached;

    final httpClient = client ?? SharedHttpPool.metadata.client;
    final titles = <String>[];
    final seen = <String>{};

    void addTitle(dynamic raw) {
      final t = (raw ?? '').toString().trim();
      if (t.length < 2) return;
      if (seen.add(t.toLowerCase())) {
        titles.add(t);
      }
    }

    try {
      // 1. Estudio / Productora (MAPPA, Studio Ghibli, Pixar, A24, Marvel...)
      final compRes = await httpClient.get(
        Uri.parse(
          '$_tmdbBase/search/company?query=${Uri.encodeQueryComponent(q)}',
        ),
        headers: const {'Accept': 'application/json'},
      ).timeout(const Duration(seconds: 4));
      if (compRes.statusCode == 200) {
        final decoded = jsonDecode(compRes.body);
        final results = decoded is Map ? decoded['results'] : null;
        if (results is List && results.isNotEmpty) {
          final exact = results.whereType<Map>().firstWhere(
                (r) => (r['name'] ?? '').toString().trim().toLowerCase() == key,
                orElse: () => results.first as Map,
              );
          final cid = (exact['id'] as num?)?.toInt();
          if (cid != null && cid > 0) {
            final disc = await Future.wait([
              httpClient
                  .get(
                    Uri.parse(
                      '$_tmdbBase/discover/tv?with_companies=$cid&sort_by=popularity.desc&language=es-MX',
                    ),
                    headers: const {'Accept': 'application/json'},
                  )
                  .timeout(const Duration(seconds: 4))
                  .catchError((_) => http.Response('', 500)),
              httpClient
                  .get(
                    Uri.parse(
                      '$_tmdbBase/discover/movie?with_companies=$cid&sort_by=popularity.desc&language=es-MX',
                    ),
                    headers: const {'Accept': 'application/json'},
                  )
                  .timeout(const Duration(seconds: 4))
                  .catchError((_) => http.Response('', 500)),
            ]);
            final merged = <Map<String, dynamic>>[];
            for (final r in disc) {
              if (r.statusCode != 200) continue;
              final d = jsonDecode(r.body);
              final list = d is Map ? d['results'] : null;
              if (list is List) {
                for (final e in list) {
                  if (e is Map<String, dynamic>) merged.add(e);
                }
              }
            }
            merged.sort((a, b) => ((b['popularity'] as num?)?.toDouble() ?? 0)
                .compareTo((a['popularity'] as num?)?.toDouble() ?? 0));
            for (final m in merged) {
              addTitle(m['name'] ??
                  m['title'] ??
                  m['original_name'] ??
                  m['original_title']);
              if (titles.length >= limit) break;
            }
          }
        }
      }

      // 2. Persona (actor / director / creador)
      if (titles.isEmpty) {
        final personRes = await httpClient.get(
          Uri.parse(
            '$_tmdbBase/search/person?query=${Uri.encodeQueryComponent(q)}&language=es-MX',
          ),
          headers: const {'Accept': 'application/json'},
        ).timeout(const Duration(seconds: 4));
        if (personRes.statusCode == 200) {
          final decoded = jsonDecode(personRes.body);
          final results = decoded is Map ? decoded['results'] : null;
          if (results is List && results.isNotEmpty && results.first is Map) {
            final first = results.first as Map;
            final knownFor = first['known_for'];
            if (knownFor is List) {
              for (final k in knownFor) {
                if (k is Map) {
                  addTitle(k['title'] ??
                      k['name'] ??
                      k['original_title'] ??
                      k['original_name']);
                  if (titles.length >= limit) break;
                }
              }
            }
            if (titles.length < limit) {
              final pid = (first['id'] as num?)?.toInt();
              if (pid != null && pid > 0) {
                final credRes = await httpClient.get(
                  Uri.parse(
                    '$_tmdbBase/person/$pid/combined_credits?language=es-MX',
                  ),
                  headers: const {'Accept': 'application/json'},
                ).timeout(const Duration(seconds: 4));
                if (credRes.statusCode == 200) {
                  final cd = jsonDecode(credRes.body);
                  if (cd is Map) {
                    final all = <Map>[];
                    if (cd['cast'] is List) {
                      all.addAll((cd['cast'] as List).whereType<Map>());
                    }
                    if (cd['crew'] is List) {
                      all.addAll((cd['crew'] as List).whereType<Map>());
                    }
                    all.sort((a, b) => ((b['popularity'] as num?)?.toDouble() ??
                            0)
                        .compareTo((a['popularity'] as num?)?.toDouble() ?? 0));
                    for (final c in all) {
                      addTitle(c['title'] ?? c['name']);
                      if (titles.length >= limit) break;
                    }
                  }
                }
              }
            }
          }
        }
      }
    } catch (_) {}

    final out = List<String>.unmodifiable(titles.take(limit));
    _personStudioCache[key] = out;
    if (_personStudioCache.length > 60) {
      _personStudioCache.remove(_personStudioCache.keys.first);
    }
    return out;
  }

  @visibleForTesting
  void resetForTest() {
    _creditsCache.clear();
    _simulcastCache = null;
    _simulcastFetchedAt = null;
    _personStudioCache.clear();
  }
}
