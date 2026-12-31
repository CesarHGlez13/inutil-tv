import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/models.dart';
import 'cuevana_poseidon_service.dart';
import 'error_telemetry_service.dart';
import 'inutix_tv_catalog_cache_client.dart';
import 'inutix_tv_resolver_telemetry_service.dart';
import 'pelisflix_service.dart';
import 'remote_providers_config.dart';
import 'shared_http_pool.dart';
import 'stream_validator.dart';
import 'tioanime_service.dart';

/// Resultado paginado real de episodios de JKAnime (soporta animes de +1,000 episodios).
class JkEpisodePageResult {
  final List<VodEpisode> episodes;
  final int currentPage;
  final int lastPage;
  final int totalEpisodes;
  final String animeAjaxId;

  const JkEpisodePageResult({
    required this.episodes,
    required this.currentPage,
    required this.lastPage,
    required this.totalEpisodes,
    this.animeAjaxId = '',
  });
}

/// Servicio de resolución directa de anime Full HD desde JKAnime (+5,077 animes completos).
/// Soporta paginación completa de episodios (One Piece 1,180+, DBZ 291+, etc.)
/// y resolución multi-servidor HLS para fallback automático.
class JkAnimeService {
  static final JkAnimeService _instance = JkAnimeService._internal();
  factory JkAnimeService() => _instance;
  JkAnimeService._internal();

  static String get baseUrl => RemoteProvidersConfig.instance.jkAnimeBaseUrl;

  /// Cabeceras de navegador completo para evitar rechazos por User-Agent de robot.
  static const Map<String, String> _headers = StreamValidator.browserHeaders;

  @visibleForTesting
  static Map<String, String> get headersForAssertions => _headers;

  Future<http.Response?> _send(
    String method,
    String url, {
    Object? body,
    Map<String, String>? extra,
    required Duration timeout,
  }) async {
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return null;
    }
    final headers = Map<String, String>.from(_headers);
    if (extra != null) headers.addAll(extra);
    final uri = Uri.parse(url);
    final client = SharedHttpPool.scrapers.client;
    return method == 'POST'
        ? await client.post(uri, headers: headers, body: body).timeout(timeout)
        : await client.get(uri, headers: headers).timeout(timeout);
  }

  /// Cierra el pool HTTP keep-alive compartido de scrapers (handoff de red).
  static void resetHttpClient() => SharedHttpPool.scrapers.resetHttpClient();

  /// Limpia las cachés del servicio (no la memoria de red, que es del proceso).
  @visibleForTesting
  static void resetForTest() {
    final s = _instance;
    s._cache.clear();
    s._metaCache.clear();
    s._pageHtmlCache.clear();
    s._seasonChainCache.clear();
    s._sessionCookie = null;
    s._csrfToken = null;
    s._sessionExpiry = null;
  }

  /// Géneros oficiales de JKAnime (slugs tomados del <select name="genero">
  /// del propio /directorio y verificados en vivo contra el control de
  /// "sin género": un slug inexistente cae SILENCIOSAMENTE a la lista general,
  /// así que cada slug aquí fue medido con lista distinta al control).
  /// `tipo:` es el parámetro separado de tipo (peliculas/especiales/animes).
  static const List<Map<String, String>> genres = [
    {'path': 'estado:emision', 'label': 'En Emisión'},
    {'path': '', 'label': 'Populares'},
    {'path': 'estado:recientes', 'label': 'Estrenos'},
    {'path': 'sk:populares', 'label': 'Audio Latino'},
    {'path': 'cat:latino', 'label': 'Clásicos Latino'},
    {'path': 'accion', 'label': 'Acción'},
    {'path': 'aventura', 'label': 'Aventura'},
    {'path': 'comedia', 'label': 'Comedia'},
    {'path': 'drama', 'label': 'Drama'},
    {'path': 'fantasia', 'label': 'Fantasía'},
    {'path': 'romance', 'label': 'Romance'},
    {'path': 'sci-fi', 'label': 'Sci-Fi'},
    {'path': 'shounen', 'label': 'Shounen'},
    {'path': 'seinen', 'label': 'Seinen'},
    {'path': 'sobrenatural', 'label': 'Sobrenatural'},
    {'path': 'deportes', 'label': 'Deportes'},
    {'path': 'terror', 'label': 'Terror'},
    {'path': 'isekai', 'label': 'Isekai'},
    {'path': 'shoujo', 'label': 'Shoujo'},
    {'path': 'super-poderes', 'label': 'Super Poderes'},
    {'path': 'musica', 'label': 'Música'},
    {'path': 'misterio', 'label': 'Misterio'},
    {'path': 'psicologico', 'label': 'Psicológico'},
    {'path': 'thriller', 'label': 'Thriller'},
    {'path': 'magia', 'label': 'Magia'},
    {'path': 'harem', 'label': 'Harem'},
    {'path': 'policial', 'label': 'Policial'},
    {'path': 'militar', 'label': 'Militar'},
    {'path': 'demonios', 'label': 'Demonios'},
    {'path': 'tipo:peliculas', 'label': 'Películas'},
  ];

  final Map<String, _CachedJkSources> _cache = {};
  final Map<String, _JkAnimeMeta> _metaCache = {};
  final Map<String, String> _pageHtmlCache = {};
  final Map<String, List<VodSeasonRef>> _seasonChainCache = {};
  String? _sessionCookie;
  String? _csrfToken;
  DateTime? _sessionExpiry;

  Future<void> _ensureSession() async {
    if (_sessionCookie != null &&
        _csrfToken != null &&
        _sessionExpiry != null &&
        DateTime.now().isBefore(_sessionExpiry!)) {
      return;
    }

    try {
      final res =
          await _send('GET', baseUrl, timeout: const Duration(seconds: 8));
      if (res == null || res.statusCode != 200) return;
      final tokenMatch = RegExp(r'''name="csrf-token"\s+content="([^"]+)"''')
          .firstMatch(res.body);
      final token = tokenMatch?.group(1)?.trim() ?? '';
      if (token.isEmpty) return;
      final rawCookie = res.headers['set-cookie'] ?? '';
      _sessionCookie = _formatCookieHeader(rawCookie);
      _csrfToken = token;
      _sessionExpiry = DateTime.now().add(const Duration(minutes: 30));
    } catch (e) {
      debugPrint('[JkAnimeService] Error obtaining session: $e');
    }
  }

  static String _formatCookieHeader(String setCookie) {
    final cookies = <String>[];
    final parts = setCookie.split(RegExp(r',\s*(?=[a-zA-Z0-9_\-]+=[^;]+)'));
    for (final p in parts) {
      final firstPart = p.split(';').first.trim();
      if (firstPart.contains('=')) {
        cookies.add(firstPart);
      }
    }
    return cookies.join('; ');
  }

  Future<List<VodItem>> fetchDirectory({int page = 1, String? genre}) async {
    try {
      final String url;
      if (genre == 'estado:emision') {
        url =
            '$baseUrl/directorio?p=$page&estado=emision&filtro=popularidad&tipo=animes';
      } else if (genre == 'estado:recientes') {
        url = '$baseUrl/directorio?p=$page&estado=emision&tipo=animes';
      } else if (genre != null && genre.startsWith('cat:')) {
        url =
            '$baseUrl/directorio?p=$page&categoria=${genre.substring(4)}&filtro=popularidad';
      } else if (genre != null && genre.startsWith('tipo:')) {
        // Parámetro `tipo` del formulario (peliculas/especiales/animes).
        url =
            '$baseUrl/directorio?p=$page&tipo=${genre.substring(5)}&filtro=popularidad';
      } else if (genre != null && genre.isNotEmpty) {
        url =
            '$baseUrl/directorio?p=$page&genero=$genre&filtro=popularidad&tipo=animes';
      } else {
        url = '$baseUrl/directorio?p=$page&filtro=popularidad&tipo=animes';
      }

      final res = await _send(
        'GET',
        url,
        timeout: const Duration(seconds: 10),
      );
      if (res == null || res.statusCode != 200) return [];

      final html = res.body;
      const key = 'var animes = ';
      final st = html.indexOf(key);
      if (st == -1) return [];

      final startIdx = st + key.length;
      final endIdx = html.indexOf(';\n', startIdx);
      if (endIdx == -1) return [];

      final blob = html.substring(startIdx, endIdx);
      final j = jsonDecode(blob) as Map<String, dynamic>;
      final list = j['data'] as List? ?? [];

      final items = <VodItem>[];
      final defaultAiring = genre == 'estado:emision';
      for (final a in list) {
        if (a is! Map) continue;
        try {
          final slug = a['slug']?.toString().trim() ?? '';
          final title = a['title']?.toString().trim() ?? slug;
          final img = a['image']?.toString().trim() ?? '';
          final syn = a['synopsis']?.toString().trim() ?? '';
          final tipo = a['tipo']?.toString().trim() ?? 'Anime';
          final rawType = a['type']?.toString().trim() ?? '';
          final status = a['status']?.toString().trim() ?? '';
          final estado = a['estado']?.toString().trim() ?? '';

          if (slug.isEmpty) continue;
          final hdPoster = upgradePosterUrl(img, slug);
          final isMovie = isMovieType(tipo) || isMovieType(rawType);
          final airing = isAiringStatus(status, estado) ||
              (defaultAiring &&
                  !status.toLowerCase().contains('finished') &&
                  !estado.toLowerCase().contains('conclu'));
          if (airing) _airingSlugs.add(slug);

          items.add(VodItem(
            id: 'jk_$slug',
            title: title.isNotEmpty ? title : slug,
            poster: hdPoster,
            backdrop: hdPoster,
            overview: syn,
            genre: '$tipo · Sub Español',
            rating: '',
            isSeries: !isMovie,
            isAnime: true,
            slug: slug,
            provider: 'jkanime',
            quality: 'HD',
            isAiring: airing,
          ));
        } catch (_) {
          continue;
        }
      }
      return items;
    } catch (e) {
      debugPrint('[JkAnimeService] Error cargando directorio pág $page: $e');
      return [];
    }
  }

  /// Convierte miniaturas borrosas de 60px (`/image/thumbnail/`) a portadas HD reales.
  static String upgradePosterUrl(String rawUrl, String slug) {
    final cleanSlug = slug.replaceAll('jk_', '').trim();
    if (rawUrl.isNotEmpty) {
      if (rawUrl.contains('/animes/image/thumbnail/')) {
        return rawUrl.replaceFirst(
            '/animes/image/thumbnail/', '/animes/image/');
      }
      if (rawUrl.contains('/thumbnail/')) {
        // El payload de ajax_search usa .../animes/thumbnail/<slug>.jpg; la ruta
        // HD correcta es .../animes/image/<slug>.jpg (medido 200, ~40 KB). El
        // `/animes/` ya viene en la base, así que solo se cambia el segmento.
        // Antes se colapsaba a `//slug.jpg` (404) -> placeholder en la app.
        return rawUrl.replaceFirst('/thumbnail/', '/image/');
      }
      return rawUrl;
    }
    if (cleanSlug.isNotEmpty) {
      final cdnBase = RemoteProvidersConfig.instance.jkAnimeCdnImageBase.trim();
      if (cdnBase.isNotEmpty) {
        return '$cdnBase/assets/images/animes/image/$cleanSlug.jpg';
      }
    }
    return '';
  }

  /// Parsea el bloque "Temporadas y relacionados" del HTML de JKAnime y
  /// devuelve precuelas/secuelas de tipo Serie u ONA (omite películas/recaps
  /// para que el selector de temporadas muestre solo las temporadas reales).
  @visibleForTesting
  static ({
    List<({String slug, String title})> prequels,
    List<({String slug, String title})> sequels,
    String pageTitle,
  }) parseRelatedSeasons(String html) {
    final prequels = <({String slug, String title})>[];
    final sequels = <({String slug, String title})>[];

    final h1Match = RegExp(r'<h1[^>]*>([^<]+)</h1>', caseSensitive: false)
            .firstMatch(html) ??
        RegExp(r'<meta\s+property="og:title"\s+content="([^"]+)"')
            .firstMatch(html);
    final rawPageTitle = (h1Match?.group(1) ?? '')
        .replaceAll(
          RegExp(r'\s*-\s*(?:anime|ver|jkanime).*$', caseSensitive: false),
          '',
        )
        .trim();

    final blockMatch = RegExp(
      r'Temporadas y relacionados</h3>(.*?)</div>',
      dotAll: true,
      caseSensitive: false,
    ).firstMatch(html);
    if (blockMatch == null) {
      return (prequels: prequels, sequels: sequels, pageTitle: rawPageTitle);
    }

    final block = blockMatch.group(1)!;
    final sectionRe = RegExp(
      r'<h5[^>]*>([^<]+)</h5>(.*?)(?=<h5|$)',
      dotAll: true,
      caseSensitive: false,
    );
    final linkRe = RegExp(
      r'''<a[^>]+href=["']https?://[^/]+/([a-zA-Z0-9_-]+)/?["'][^>]*>([^<]+)</a>''',
      caseSensitive: false,
    );

    for (final sec in sectionRe.allMatches(block)) {
      final heading = sec.group(1)!.trim().toLowerCase();
      final isPrequel = heading.contains('precuela');
      final isSequel = heading.contains('secuela');
      if (!isPrequel && !isSequel) continue;

      final body = sec.group(2)!;
      for (final lm in linkRe.allMatches(body)) {
        final slug = lm.group(1)!.trim();
        final rawText = lm.group(2)!.trim();
        if (slug.isEmpty || rawText.isEmpty) continue;
        // Solo temporadas de serie/ONA (excluir Pelicula, OVA, Especial, Recap)
        final lower = rawText.toLowerCase();
        final isSeriesType =
            lower.contains('(serie)') || lower.contains('(ona)');
        if (!isSeriesType) continue;
        final cleanTitle = rawText
            .replaceAll(
                RegExp(r'\s*\((?:Serie|ONA)\)\s*$', caseSensitive: false), '')
            .trim();
        final entry =
            (slug: slug, title: cleanTitle.isEmpty ? slug : cleanTitle);
        if (isPrequel) {
          prequels.add(entry);
        } else {
          sequels.add(entry);
        }
      }
    }
    return (prequels: prequels, sequels: sequels, pageTitle: rawPageTitle);
  }

  // IMPORTANTE: JKAnime incluye `class="enemision"` en TODAS sus fichas
  // (incluso animes concluidos como Naruto o Jujutsu Kaisen). Solo
  // `data-status="currently"` y `Estado: En emision` reflejan emisión real.
  static final RegExp _reHtmlAiring = RegExp(
    r'data-status="currently"|Estado:\s*</span>\s*<[^>]*>\s*En\s+emisi',
    caseSensitive: false,
  );

  static final RegExp _reFranchiseStopWords = RegExp(
    r'\b(?:\d+(?:st|nd|rd|th)|season|part|parte|cour|tv|movie|film|special|ova|ona|final|the)\b',
    caseSensitive: false,
  );

  static String _normFranchiseText(String raw) =>
      StreamValidator.stripAccents(raw)
          .toLowerCase()
          .replaceAll(RegExp(r'[\(\)\[\]]'), ' ')
          .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();

  /// Valida que una precuela/secuela enlazada por JKAnime pertenezca a la MISMA
  /// serie/franquicia principal y no sea un spin-off distinto (p. ej. rechaza
  /// `Boruto: Naruto Next Generations` dentro de `Naruto`, o `Vigilante: Boku
  /// no Hero Academia Illegals` dentro de `Boku no Hero Academia`).
  @visibleForTesting
  static bool isSameFranchiseSeason(String baseTitle, String candidateTitle) {
    final baseHeadRaw =
        baseTitle.contains(':') ? baseTitle.split(':').first : baseTitle;
    final candHeadRaw = candidateTitle.contains(':')
        ? candidateTitle.split(':').first
        : candidateTitle;
    final b = _normFranchiseText(baseHeadRaw)
        .replaceAll(_reFranchiseStopWords, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final cHead = _normFranchiseText(candHeadRaw)
        .replaceAll(_reFranchiseStopWords, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (b.isEmpty || cHead.isEmpty) return false;
    if (cHead == b) return true;
    return cHead.startsWith('$b ') || b.startsWith('$cHead ');
  }

  final Set<String> _airingSlugs = <String>{};

  static bool isAiringStatus(String status, [String estado = '']) {
    final s = '${status.toLowerCase()} ${estado.toLowerCase()}';
    return s.contains('currently') ||
        s.contains('emision') ||
        s.contains('emisión');
  }

  static bool isMovieType(String rawType) {
    final t = StreamValidator.stripAccents(rawType).toLowerCase().trim();
    return t.contains('pelicula') || t.contains('movie');
  }

  bool isSlugAiring(String slug) =>
      _airingSlugs.contains(slug.replaceAll('jk_', '').trim());

  Future<String?> _fetchAnimePageHtml(String slug) async {
    final cleanSlug = slug.replaceAll('jk_', '').trim();
    if (cleanSlug.isEmpty) return null;
    if (_pageHtmlCache.containsKey(cleanSlug)) return _pageHtmlCache[cleanSlug];
    try {
      final pageUrl = '$baseUrl/$cleanSlug/';
      final res =
          await _send('GET', pageUrl, timeout: const Duration(seconds: 8));
      if (res == null || res.statusCode != 200) return null;
      final html = res.body;
      _pageHtmlCache[cleanSlug] = html;
      if (_reHtmlAiring.hasMatch(html)) {
        _airingSlugs.add(cleanSlug);
      }

      // Hidratar _metaCache de paso para no hacer doble GET al cargar episodios
      final idMatch =
          RegExp(r'''/ajax/(?:search_)?episodes/(\d+)/''').firstMatch(html);
      if (idMatch != null) {
        final csrfMatch = RegExp(r'''name="csrf-token"\s+content="([^"]+)"''')
            .firstMatch(html);
        final cookie = _formatCookieHeader(res.headers['set-cookie'] ?? '');
        _metaCache[cleanSlug] = _JkAnimeMeta(
          ajaxId: idMatch.group(1)!,
          csrf: csrfMatch?.group(1) ?? '',
          cookie: cookie,
          pageUrl: pageUrl,
        );
      }
      return html;
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'scraper_jkanime',
        e,
        context: 'fetchAnimePage($cleanSlug)',
      );
      return null;
    }
  }

  /// Descubre la cadena cronológica completa de temporadas de un anime en
  /// JKAnime recorriendo `Precuela <- actual -> Secuela` en el HTML del sitio.
  /// Devuelve la lista ordenada [T1, T2, T3...] cacheada para toda la franquicia.
  Future<List<VodSeasonRef>> discoverSeasonChain(
    String slug, {
    String fallbackTitle = '',
    List<VodSeasonRef> seedRefs = const [],
  }) async {
    final startSlug = slug.replaceAll('jk_', '').trim().toLowerCase();
    if (startSlug.isEmpty) return seedRefs;
    final seedKey = seedRefs
        .where((s) => s.provider.isEmpty || s.provider == 'jkanime')
        .map((s) => s.slug.replaceAll('jk_', '').trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final cacheKey =
        seedKey.isEmpty ? startSlug : '$startSlug|${seedKey.join(",")}';
    if (_seasonChainCache.containsKey(cacheKey)) {
      return _seasonChainCache[cacheKey]!;
    }
    if (seedKey.isEmpty && _seasonChainCache.containsKey(startSlug)) {
      return _seasonChainCache[startSlug]!;
    }

    final startHtml = await _fetchAnimePageHtml(startSlug);
    if (startHtml == null) {
      return seedRefs.isNotEmpty
          ? seedRefs
          : [
              VodSeasonRef(
                seasonNumber: 1,
                title: fallbackTitle.isNotEmpty ? fallbackTitle : startSlug,
                slug: startSlug,
                provider: 'jkanime',
              ),
            ];
    }

    final startRel = parseRelatedSeasons(startHtml);
    final currentTitle =
        startRel.pageTitle.isNotEmpty ? startRel.pageTitle : fallbackTitle;
    final franchiseAnchor =
        currentTitle.isNotEmpty ? currentTitle : startSlug.replaceAll('-', ' ');

    // Caminar hacia atrás (Precuelas, máx 12 saltos; filtra spin-offs ajenos).
    final visited = <String>{startSlug};
    final before = <({String slug, String title})>[];
    var chainComplete = true;
    var curRel = startRel;
    for (var hop = 0; hop < 12; hop++) {
      final nextPre = curRel.prequels
          .where((p) =>
              !visited.contains(p.slug.toLowerCase()) &&
              isSameFranchiseSeason(franchiseAnchor, p.title))
          .firstOrNull;
      if (nextPre == null) break;
      visited.add(nextPre.slug.toLowerCase());
      before.insert(0, nextPre);
      final html = await _fetchAnimePageHtml(nextPre.slug);
      if (html == null) {
        chainComplete = false;
        break;
      }
      curRel = parseRelatedSeasons(html);
    }

    // Caminar hacia adelante (Secuelas, máx 16 saltos; frena en spin-offs como Boruto).
    final after = <({String slug, String title})>[];
    curRel = startRel;
    for (var hop = 0; hop < 16; hop++) {
      final nextSeq = curRel.sequels
          .where((s) =>
              !visited.contains(s.slug.toLowerCase()) &&
              isSameFranchiseSeason(franchiseAnchor, s.title))
          .firstOrNull;
      if (nextSeq == null) break;
      visited.add(nextSeq.slug.toLowerCase());
      after.add(nextSeq);
      final html = await _fetchAnimePageHtml(nextSeq.slug);
      if (html == null) {
        chainComplete = false;
        break;
      }
      curRel = parseRelatedSeasons(html);
    }

    final ordered = <({String slug, String title})>[
      ...before,
      (
        slug: startSlug,
        title: currentTitle.isNotEmpty ? currentTitle : startSlug
      ),
      ...after,
    ];

    // Anexar referencias semilla extra solo si no existen ya en la cadena
    // cronológica real, ordenadas por su número cronológico (sin pisar una T1 real
    // descubierta por precuelas).
    final extraSeeds = <({String slug, String title, int seasonNum})>[];
    for (final seed in seedRefs) {
      if (seed.provider.isNotEmpty && seed.provider != 'jkanime') continue;
      final clean = seed.slug.replaceAll('jk_', '').trim();
      final norm = clean.toLowerCase();
      if (norm.isNotEmpty && visited.add(norm)) {
        extraSeeds.add((
          slug: clean,
          title: seed.title,
          seasonNum: seed.seasonNumber,
        ));
      }
    }
    extraSeeds.sort((a, b) =>
        VodItem.compareSeasonChrono(a.seasonNum, b.seasonNum));
    for (final seed in extraSeeds) {
      if (seed.seasonNum <= 1 && before.isEmpty && ordered.isNotEmpty) {
        ordered.insert(0, (slug: seed.slug, title: seed.title));
      } else {
        ordered.add((slug: seed.slug, title: seed.title));
      }
    }

    final refs = <VodSeasonRef>[
      for (var i = 0; i < ordered.length; i++)
        VodSeasonRef(
          seasonNumber: i + 1,
          title: ordered[i].title,
          slug: ordered[i].slug,
          provider: 'jkanime',
        ),
    ];

    if (chainComplete) {
      _seasonChainCache[cacheKey] = refs;
      if (seedKey.isEmpty) {
        for (final r in refs) {
          _seasonChainCache[r.slug.toLowerCase()] = refs;
        }
      }
    }
    return refs;
  }

  /// Obtiene la sinopsis real en español, póster HD y estado de emisión desde la ficha del anime.
  Future<({String overview, String poster, bool isAiring, List<String> genres})>
      fetchAnimeMetaDetails(
    String slug,
  ) async {
    final cleanSlug = slug.replaceAll('jk_', '').trim();
    if (cleanSlug.isEmpty) {
      return (
        overview: '',
        poster: '',
        isAiring: false,
        genres: const <String>[]
      );
    }
    try {
      final html = await _fetchAnimePageHtml(cleanSlug);
      if (html == null) {
        return (
          overview: '',
          poster: '',
          isAiring: false,
          genres: const <String>[]
        );
      }

      final synMatch = RegExp(r'<p\s+class="[^"]*sinopsis[^"]*"[^>]*>(.*?)</p>',
                  dotAll: true)
              .firstMatch(html) ??
          RegExp(r'<meta\s+name="description"\s+content="([^"]+)"')
              .firstMatch(html);
      var syn = (synMatch?.group(1) ?? '')
          .replaceAll(RegExp(r'<[^>]+>'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (syn.toLowerCase().startsWith('ver ')) {
        syn = '';
      }

      final ogImg = RegExp(r'<meta\s+property="og:image"\s+content="([^"]+)"')
          .firstMatch(html)
          ?.group(1);
      final poster = upgradePosterUrl(ogImg ?? '', cleanSlug);
      final airing =
          _airingSlugs.contains(cleanSlug) || _reHtmlAiring.hasMatch(html);
      if (airing) _airingSlugs.add(cleanSlug);
      // Géneros reales del anime (la ficha los expone en `Generos:`); se usan
      // para el filtro del Perfil Niños en lugar de la etiqueta genérica.
      final genres = _parseDetailGenres(html);
      return (
        overview: syn,
        poster: poster,
        isAiring: airing,
        genres: genres,
      );
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'scraper_jkanime',
        e,
        context: 'fetchDetails($cleanSlug)',
      );
      return (
        overview: '',
        poster: upgradePosterUrl('', cleanSlug),
        isAiring: _airingSlugs.contains(cleanSlug),
        genres: const <String>[],
      );
    }
  }

  Future<List<VodItem>> search(String query) async {
    final raw = query.trim();
    if (raw.isEmpty) return [];

    // JKAnime es sensible a tildes ("dragón ball" omitía DBZ y Super):
    // normalizamos acentos antes de consultar.
    final asciiQuery = StreamValidator.stripAccents(raw);
    final queriesToTry = <String>[
      asciiQuery,
      if (raw != asciiQuery) raw,
    ];

    final merged = <VodItem>[];
    final seen = <String>{};

    for (final q in queriesToTry) {
      final hits = await _performAjaxSearch(q);
      for (final it in hits) {
        if (seen.add(it.slug.toLowerCase())) {
          merged.add(it);
        }
      }
      if (merged.length >= 10) break;
    }

    return merged;
  }

  Future<List<VodItem>> _performAjaxSearch(String q) async {
    try {
      await _ensureSession();
      final first = await _ajaxSearchOnce(q);
      if (first == null) return [];

      if (first.statusCode == 419) {
        _sessionCookie = null;
        _csrfToken = null;
        await _ensureSession();
        final retryRes = await _ajaxSearchOnce(q);
        if (retryRes != null && retryRes.statusCode == 200) {
          return _parseAjaxSearch(retryRes.body);
        }
      }

      if (first.statusCode == 200) {
        return _parseAjaxSearch(first.body);
      }
    } catch (e) {
      debugPrint('[JkAnimeService] Error en búsqueda $q: $e');
    }
    return [];
  }

  Future<http.Response?> _ajaxSearchOnce(String q) {
    return _send(
      'POST',
      '$baseUrl/ajax_search',
      body: {
        if (_csrfToken != null) '_token': _csrfToken!,
        'q': q,
      },
      extra: {
        'Referer': '$baseUrl/',
        'X-Requested-With': 'XMLHttpRequest',
        if (_csrfToken != null) 'X-CSRF-TOKEN': _csrfToken!,
        if (_sessionCookie != null && _sessionCookie!.isNotEmpty)
          'Cookie': _sessionCookie!,
      },
      timeout: const Duration(seconds: 8),
    );
  }

  List<VodItem> _parseAjaxSearch(String jsonStr) {
    try {
      final data = jsonDecode(jsonStr);
      if (data is! List) return [];
      final items = <VodItem>[];
      for (final it in data) {
        if (it is! Map) continue;
        final slug = it['slug']?.toString() ?? '';
        final title = it['title']?.toString() ?? slug;
        final thumb = it['thumbnail']?.toString() ?? '';
        final type = it['type']?.toString() ?? 'Anime';
        final status = it['status']?.toString() ?? '';

        if (slug.isEmpty) continue;
        final hdPoster = upgradePosterUrl(thumb, slug);
        final isMovie = isMovieType(type);
        final airing = isAiringStatus(status);
        if (airing) _airingSlugs.add(slug);

        items.add(VodItem(
          id: 'jk_$slug',
          title: title,
          poster: hdPoster,
          backdrop: hdPoster,
          overview: status.isNotEmpty ? 'Estado: $status' : '',
          genre: '$type · Sub Español',
          rating: '',
          isSeries: !isMovie,
          isAnime: true,
          slug: slug,
          provider: 'jkanime',
          quality: 'HD',
          isAiring: airing,
        ));
      }
      return items;
    } catch (e) {
      debugPrint('[JkAnimeService] Error parsing ajax search: $e');
      return [];
    }
  }

  Future<_JkAnimeMeta?> _resolveAnimeMeta(String slug) async {
    final cleanSlug = slug.replaceAll('jk_', '');
    if (_metaCache.containsKey(cleanSlug)) return _metaCache[cleanSlug];
    await _fetchAnimePageHtml(cleanSlug);
    return _metaCache[cleanSlug];
  }

  /// Extrae los géneros reales de la ficha de un anime (`Generos:` + enlaces
  /// `/genero/<slug>/`) para el filtro del Perfil Niños.
  @visibleForTesting
  static List<String> parseDetailGenres(String html) =>
      _parseDetailGenres(html);

  static final RegExp _reDetailGenre = RegExp(
    r'/genero/([a-z0-9-]+)/"[^>]*>([^<]+)<',
    caseSensitive: false,
  );

  static List<String> _parseDetailGenres(String html) {
    final out = <String>[];
    for (final m in _reDetailGenre.allMatches(html)) {
      final label = (m.group(2) ?? '').trim();
      if (label.isNotEmpty && !out.contains(label)) out.add(label);
    }
    return out;
  }

  /// Carga una página específica de episodios de JKAnime (16 episodios por página)
  /// devolviendo el total real (`totalEpisodes` y `lastPage`, p. ej. 1,180 en One Piece).
  Future<JkEpisodePageResult> fetchEpisodesPage(
    String slug, {
    int page = 1,
    int seasonNumber = 1,
  }) async {
    final cleanSlug = slug.replaceAll('jk_', '');
    try {
      final meta = await _resolveAnimeMeta(cleanSlug);
      if (meta == null) {
        final fallback = List.generate(
          24,
          (i) => VodEpisode(
            id: '$baseUrl/$cleanSlug/${i + 1}/',
            title: 'Episodio ${i + 1}',
            episodeNumber: i + 1,
            seasonNumber: seasonNumber,
            duration: '24 min',
            overview: 'Capítulo subtitulado en español.',
            slug: '$cleanSlug/${i + 1}',
            provider: 'jkanime',
          ),
        );
        return JkEpisodePageResult(
          episodes: fallback,
          currentPage: 1,
          lastPage: 1,
          totalEpisodes: fallback.length,
        );
      }

      final url = page <= 1
          ? '$baseUrl/ajax/episodes/${meta.ajaxId}/'
          : '$baseUrl/ajax/episodes/${meta.ajaxId}/$page/';

      final effectiveCookie =
          meta.cookie.isNotEmpty ? meta.cookie : (_sessionCookie ?? '');
      var postRes = await _send(
        'POST',
        url,
        extra: {
          if (meta.csrf.isNotEmpty) 'X-CSRF-TOKEN': meta.csrf,
          if (effectiveCookie.isNotEmpty) 'Cookie': effectiveCookie,
          'X-Requested-With': 'XMLHttpRequest',
          'Referer': meta.pageUrl,
        },
        timeout: const Duration(seconds: 10),
      );

      // Si el token CSRF caducó (419), refrescar metadatos y reintentar una vez.
      if (postRes != null && postRes.statusCode == 419) {
        _metaCache.remove(cleanSlug);
        final refreshed = await _resolveAnimeMeta(cleanSlug);
        if (refreshed != null) {
          final freshCookie = refreshed.cookie.isNotEmpty
              ? refreshed.cookie
              : (_sessionCookie ?? '');
          postRes = await _send(
            'POST',
            url,
            extra: {
              if (refreshed.csrf.isNotEmpty) 'X-CSRF-TOKEN': refreshed.csrf,
              if (freshCookie.isNotEmpty) 'Cookie': freshCookie,
              'X-Requested-With': 'XMLHttpRequest',
              'Referer': refreshed.pageUrl,
            },
            timeout: const Duration(seconds: 10),
          );
        }
      }

      if (postRes != null && postRes.statusCode == 200) {
        final j = jsonDecode(postRes.body) as Map<String, dynamic>;
        final data = j['data'] as List? ?? [];
        final total = (j['total'] as num?)?.toInt() ?? data.length;
        final lastPage = (j['last_page'] as num?)?.toInt() ?? 1;
        final eps = <VodEpisode>[];

        for (final ep in data) {
          if (ep is! Map) continue;
          final numVal = VodEpisode.parseStrictInt(ep['number']);
          // Omitir especiales fraccionarios ("12.5") o valores inválidos para
          // que jamás colapsen ni sobrescriban el Episodio 1.
          if (numVal == null || numVal <= 0) continue;
          final rawTitle = ep['title'] as String? ?? 'Episodio $numVal';
          final title = VodEpisode.sanitizeEpisodeTitle(rawTitle, numVal);
          final img = ep['image'] as String? ?? '';
          final cdnBase =
              RemoteProvidersConfig.instance.jkAnimeCdnImageBase.trim();
          final thumb = (img.isNotEmpty && cdnBase.isNotEmpty)
              ? '$cdnBase/assets/images/animes/video/image_thumb/$img'
              : '';

          eps.add(VodEpisode(
            id: '$baseUrl/$cleanSlug/$numVal/',
            title: title,
            episodeNumber: numVal,
            seasonNumber: seasonNumber,
            duration: '24 min',
            thumbnail: thumb,
            overview: 'Capítulo subtitulado en español.',
            slug: '$cleanSlug/$numVal',
            provider: 'jkanime',
          ));
        }

        final normalized = VodEpisode.normalizeList(eps);
        return JkEpisodePageResult(
          episodes: normalized,
          currentPage: page,
          lastPage: lastPage < 1 ? 1 : lastPage,
          totalEpisodes: total,
          animeAjaxId: meta.ajaxId,
        );
      }
    } catch (e) {
      debugPrint(
          '[JkAnimeService] Error fetchEpisodesPage($slug, p=$page): $e');
    }

    return const JkEpisodePageResult(
      episodes: [],
      currentPage: 1,
      lastPage: 1,
      totalEpisodes: 0,
    );
  }

  /// Carga episodios completos de un anime (o de una temporada concreta).
  /// Para animes de hasta 64 episodios (4 páginas) carga todos en paralelo;
  /// para animes gigantes (One Piece, Naruto, DBZ) genera la lista completa hasta
  /// `totalEpisodes` manteniendo los metadatos reales de la página 1, de modo que
  /// el usuario pueda saltar directamente al episodio 1,000+ sin truncarse en 16!
  Future<List<VodEpisode>> fetchEpisodes(
    String slug, {
    int seasonNumber = 1,
  }) async {
    final cleanSlug = slug.replaceAll('jk_', '');
    try {
      final first = await fetchEpisodesPage(
        cleanSlug,
        page: 1,
        seasonNumber: seasonNumber,
      );
      if (first.episodes.isEmpty) return [];

      // Si tiene hasta 4 páginas (<=64 episodios), descargar todas en paralelo con thumbnails reales
      if (first.lastPage > 1 && first.lastPage <= 4) {
        final rest = await Future.wait([
          for (var p = 2; p <= first.lastPage; p++)
            fetchEpisodesPage(cleanSlug, page: p, seasonNumber: seasonNumber),
        ]);
        final all = <VodEpisode>[...first.episodes];
        for (final r in rest) {
          all.addAll(r.episodes);
        }
        final unique = VodEpisode.normalizeList(all);
        // Guard anti-truncado: si alguna página devolvió menos de totalEpisodes
        // (p. ej. límite momentáneo de red), completamos respetando la numeración
        // inicial real (p. ej. temporadas que inician en el ep 25, no siempre 1).
        if (first.totalEpisodes > unique.length && unique.isNotEmpty) {
          final byNum = <int, VodEpisode>{
            for (final e in unique) e.episodeNumber: e,
          };
          final startNum = unique.first.episodeNumber > 1 &&
                  unique.first.episodeNumber <= 500
              ? unique.first.episodeNumber
              : 1;
          final endNum = startNum + first.totalEpisodes - 1;
          final filled = <VodEpisode>[];
          for (var n = startNum; n <= endNum; n++) {
            filled.add(
              byNum[n] ??
                  VodEpisode(
                    id: '$baseUrl/$cleanSlug/$n/',
                    title: 'Episodio $n',
                    episodeNumber: n,
                    seasonNumber: seasonNumber,
                    duration: '24 min',
                    overview: 'Capítulo subtitulado en español.',
                    slug: '$cleanSlug/$n',
                    provider: 'jkanime',
                  ),
            );
          }
          return VodEpisode.normalizeList([...unique, ...filled]);
        }
        return unique;
      }

      // Si es un anime largo (+64 episodios, ej. One Piece 1,180 / DBZ 291),
      // creamos el catálogo completo hasta totalEpisodes conservando los de pág 1
      // y resolviendo cada episodio al vuelo cuando el usuario lo abre.
      if (first.totalEpisodes > first.episodes.length) {
        final byNum = <int, VodEpisode>{
          for (final e in first.episodes) e.episodeNumber: e,
        };
        final startNum = first.episodes.first.episodeNumber > 1 &&
                first.episodes.first.episodeNumber <= 500
            ? first.episodes.first.episodeNumber
            : 1;
        final endNum = startNum + first.totalEpisodes - 1;
        final full = <VodEpisode>[];
        for (var n = startNum; n <= endNum; n++) {
          full.add(
            byNum[n] ??
                VodEpisode(
                  id: '$baseUrl/$cleanSlug/$n/',
                  title: 'Episodio $n',
                  episodeNumber: n,
                  seasonNumber: seasonNumber,
                  duration: '24 min',
                  overview: 'Episodio $n de $cleanSlug · Sub Español.',
                  slug: '$cleanSlug/$n',
                  provider: 'jkanime',
                ),
          );
        }
        return VodEpisode.normalizeList([...first.episodes, ...full]);
      }

      return VodEpisode.normalizeList(first.episodes);
    } catch (e) {
      debugPrint('[JkAnimeService] Error cargando episodios de $slug: $e');
      return [];
    }
  }

  /// Carga en paralelo los episodios de TODAS las temporadas descubiertas de una
  /// franquicia en JKAnime, etiquetando cada temporada (1, 2, 3...) con su slug
  /// exacto (`<seasonSlug>/<epNum>`) para que al reproducir se abra la temporada real.
  Future<List<VodEpisode>> fetchAllSeasonsEpisodes(
    List<VodSeasonRef> seasonRefs,
  ) async {
    if (seasonRefs.isEmpty) return [];
    final capped = seasonRefs.take(12).toList();
    final perSeason = await Future.wait([
      for (final ref in capped)
        fetchEpisodes(ref.slug, seasonNumber: ref.seasonNumber),
    ]);
    return VodEpisode.normalizeList([
      for (final list in perSeason) ...list,
    ]);
  }

  /// Resuelve TODAS las fuentes HLS activas de un episodio de anime (multi-servidor)
  Future<List<StreamSource>> getEpisodeSources(
    String animeSlugOrId,
    int episodeNumber, {
    void Function(String status)? onStatus,
  }) async {
    final slug = animeSlugOrId.replaceAll('jk_', '');
    final key = '$slug/$episodeNumber';

    final cached = _cache[key];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      onStatus?.call('Preparando episodio...');
      return cached.sources;
    }

    if (baseUrl.isEmpty) return [];

    final sources = <StreamSource>[];
    final seenUrls = <String>{};
    final playbackHeaders = {
      'Referer': '$baseUrl/',
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0 Safari/537.36',
    };

    try {
      final episodePageUrl = '$baseUrl/$slug/$episodeNumber/';
      String? pageHtml;
      onStatus?.call('Buscando servidores (Ep. $episodeNumber)...');
      final r = await _send('GET', episodePageUrl,
          timeout: const Duration(seconds: 8));
      if (r != null && r.statusCode == 200) {
        pageHtml = r.body;
      } else {
        onStatus?.call('Servidor no disponible temporalmente.');
      }

      final regex = RegExp(
        r'''video\[\d+\]\s*=\s*['"]<iframe[^>]*src=['"]([^'"]+)['"]''',
      );
      final matches = pageHtml == null
          ? const <RegExpMatch>[]
          : regex.allMatches(pageHtml).toList();
      final playerUrls = <String>[
        for (final m in matches)
          if (m.group(1) != null && m.group(1)!.startsWith('http')) m.group(1)!,
      ];

      final scored = <({StreamSource source, double score})>[];
      const batchSize = 3;
      for (var i = 0; i < playerUrls.length && scored.isEmpty; i += batchSize) {
        final batch = playerUrls.skip(i).take(batchSize).toList();
        onStatus?.call('Verificando servidores rápidos...');
        final batchResults = await Future.wait(
          List.generate(batch.length, (offset) async {
            final playerUrl = batch[offset];
            try {
              final pRes = await _send(
                'GET',
                playerUrl,
                extra: {'Referer': episodePageUrl},
                timeout: const Duration(seconds: 7),
              );
              if (pRes == null || pRes.statusCode != 200) return null;

              String? streamUrl;
              final m3Match =
                  RegExp(r'''(https?://[^\s"'<>]+\.m3u8[^\s"'<>]*)''')
                      .firstMatch(pRes.body);
              if (m3Match != null) {
                streamUrl = m3Match.group(1)!;
              } else {
                final atobMatch =
                    RegExp(r'''atob\(\s*['"]([A-Za-z0-9+/=]{10,})['"]\)''')
                        .firstMatch(pRes.body);
                if (atobMatch != null) {
                  try {
                    final dec = utf8.decode(
                      base64.decode(atobMatch.group(1)!),
                      allowMalformed: true,
                    );
                    if (dec.contains('.m3u8') || dec.startsWith('http')) {
                      streamUrl = dec;
                    }
                  } catch (_) {}
                }
              }

              if (streamUrl == null || streamUrl.isEmpty) return null;
              final probe = await StreamValidator.probeUrl(
                streamUrl,
                headers: playbackHeaders,
                timeout: const Duration(seconds: 7),
                server: 'jkanime',
              );
              if (!probe.isValid) return null;
              return (
                source: StreamSource(
                  url: streamUrl,
                  quality: 'HD · Sub',
                  server: 'jkanime',
                  headers: playbackHeaders,
                ),
                score: StreamHostHealth.instance.scoreFor(
                  url: streamUrl,
                  server: 'jkanime',
                  probeBytesPerSec: probe.bytesPerSec,
                  latencyMs: probe.latencyMs,
                ),
              );
            } catch (_) {
              return null;
            }
          }),
        );
        for (final r in batchResults) {
          if (r != null && seenUrls.add(r.source.url)) {
            scored.add(r);
          }
        }
      }
      scored.sort((a, b) => b.score.compareTo(a.score));
      sources.addAll(scored.map((e) => e.source));

      // Respaldo integrado: extraer embeds de `var servers = [...]` (VOE,
      // StreamWish, VidHide) cuando los reproductores internos `video[]` fallan.
      if (sources.isEmpty && pageHtml != null && pageHtml.isNotEmpty) {
        final remoteEmbeds = extractRemoteServerEmbeds(pageHtml);
        if (remoteEmbeds.isNotEmpty) {
          onStatus?.call('Probando servidores de respaldo...');
          final cp = CuevanaPoseidonService();
          final pf = PelisflixService();
          final embedResults = await Future.wait(
            remoteEmbeds.take(4).map((e) async {
              final telKey = 'embed:${e.server}';
              final sw = Stopwatch()..start();
              if (RemoteProvidersConfig.instance.isEmbedHostBlocked(e.server) ||
                  RemoteProvidersConfig.instance.isEmbedHostBlocked(e.url)) {
                sw.stop();
                InutixTvResolverTelemetryService.instance.recordOutcome(
                  profileKey: telKey,
                  ok: false,
                  latencyMs: sw.elapsedMilliseconds,
                  errorCode: 'host_blocked',
                );
                return null;
              }
              try {
                List<StreamSource> cands = const [];
                if (e.server == 'voe') {
                  final stream = await pf.decryptVoe(
                    e.url,
                    referer: episodePageUrl,
                  );
                  if (stream != null && stream.isNotEmpty) {
                    cands = [
                      StreamSource(
                        url: stream,
                        quality: 'HD · Sub',
                        server: 'voe',
                        headers: const {
                          'User-Agent': StreamValidator.defaultUserAgent,
                        },
                      ),
                    ];
                  }
                } else if (e.server == 'streamwish') {
                  cands = await cp.extractStreamWishCandidates(
                    e.url,
                    label: 'HD · Sub',
                  );
                } else if (e.server == 'vidhide') {
                  cands = await cp.extractVidHideCandidates(
                    e.url,
                    label: 'HD · Sub',
                  );
                }
                for (final cand in cands) {
                  final probe = await StreamValidator.probeUrl(
                    cand.url,
                    headers: cand.headers,
                    timeout: const Duration(seconds: 7),
                    server: e.server,
                  );
                  if (probe.isValid) {
                    sw.stop();
                    InutixTvResolverTelemetryService.instance.recordOutcome(
                      profileKey: telKey,
                      ok: true,
                      latencyMs: sw.elapsedMilliseconds,
                    );
                    InutixTvCatalogCacheClient.recordVerifiedEmbedInZone(
                      TvCatalogEmbed(
                        provider: 'jkanime',
                        embedHost: e.server,
                        embedUrl: e.url,
                        lang: 'sub',
                        qualityLabel: 'HD',
                      ),
                    );
                    return cand;
                  }
                }
                sw.stop();
                InutixTvResolverTelemetryService.instance.recordOutcome(
                  profileKey: telKey,
                  ok: false,
                  latencyMs: sw.elapsedMilliseconds,
                  errorCode: cands.isEmpty ? 'parse_empty' : 'probe_invalid',
                );
              } catch (err) {
                sw.stop();
                InutixTvResolverTelemetryService.instance.recordOutcome(
                  profileKey: telKey,
                  ok: false,
                  latencyMs: sw.elapsedMilliseconds,
                  errorCode:
                      InutixTvResolverTelemetryService.classifyError(err),
                );
              }
              return null;
            }),
          );
          for (final s in embedResults) {
            if (s != null && seenUrls.add(s.url)) {
              sources.add(s);
            }
          }
        }
      }

      // Failover automático a TioAnime (YourUpload MP4 verificado) si JKAnime falló
      if (sources.isEmpty) {
        final backup = await TioAnimeService().resolveEpisodeFallback(
          slug,
          episodeNumber,
          onStatus: onStatus,
        );
        sources.addAll(backup);
      }

      if (sources.isNotEmpty) {
        _cache[key] = _CachedJkSources(
          sources,
          DateTime.now().add(const Duration(hours: 3)),
        );
      }
    } catch (e) {
      debugPrint('[JkAnimeService] Error resolviendo $slug/$episodeNumber: $e');
    }

    return sources;
  }

  /// Extrae y decodifica los servidores remotos embebidos en `var servers = [...]`
  /// dentro del HTML del capítulo de JKAnime (`VOE`, `Streamwish`, `VidHide`).
  @visibleForTesting
  static List<({String server, String url})> extractRemoteServerEmbeds(
    String html,
  ) {
    final m = RegExp(
      r'var\s+servers\s*=\s*(\[.*?\]);',
      dotAll: true,
    ).firstMatch(html);
    if (m == null) return const [];
    dynamic decoded;
    try {
      decoded = jsonDecode(m.group(1)!);
    } catch (_) {
      return const [];
    }
    if (decoded is! List) return const [];

    final out = <({String server, String url})>[];
    final seen = <String>{};
    for (final raw in decoded) {
      if (raw is! Map) continue;
      final serverRaw = (raw['server'] ?? '').toString().toLowerCase().trim();
      final remoteB64 = (raw['remote'] ?? '').toString().trim();
      if (remoteB64.isEmpty) continue;

      String? normalizedServer;
      if (serverRaw.contains('voe')) {
        normalizedServer = 'voe';
      } else if (serverRaw.contains('streamwish') ||
          serverRaw.contains('wishembed') ||
          serverRaw.contains('wish')) {
        normalizedServer = 'streamwish';
      } else if (serverRaw.contains('vidhide') || serverRaw.contains('filelions')) {
        normalizedServer = 'vidhide';
      }
      if (normalizedServer == null) continue;

      try {
        final padded = base64.normalize(remoteB64);
        final url = utf8.decode(base64.decode(padded), allowMalformed: true).trim();
        if (url.startsWith('http') && seen.add(url)) {
          out.add((server: normalizedServer, url: url));
        }
      } catch (_) {}
    }
    // Priorizar VOE -> StreamWish -> VidHide
    int prio(String s) => switch (s) {
          'voe' => 0,
          'streamwish' => 1,
          _ => 2,
        };
    out.sort((a, b) => prio(a.server).compareTo(prio(b.server)));
    return out;
  }

  /// Compatibilidad: devuelve la primera URL HLS activa
  Future<String?> resolveEpisodeStream(
    String animeSlugOrId,
    int episodeNumber,
  ) async {
    final list = await getEpisodeSources(animeSlugOrId, episodeNumber);
    return list.isNotEmpty ? list.first.url : null;
  }
}

class _JkAnimeMeta {
  final String ajaxId;
  final String csrf;
  final String cookie;
  final String pageUrl;
  const _JkAnimeMeta({
    required this.ajaxId,
    required this.csrf,
    required this.cookie,
    required this.pageUrl,
  });
}

class _CachedJkSources {
  final List<StreamSource> sources;
  final DateTime expiresAt;
  const _CachedJkSources(this.sources, this.expiresAt);
}
