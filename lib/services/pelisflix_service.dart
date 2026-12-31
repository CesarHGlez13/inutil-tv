import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../models/models.dart';
import 'audio_language_priority.dart';
import 'error_telemetry_service.dart';
import 'inutix_tv_catalog_cache_client.dart';
import 'inutix_tv_resolver_telemetry_service.dart';
import 'remote_providers_config.dart';
import 'shared_http_pool.dart';
import 'stream_validator.dart';

/// Servicio central de catálogo y resolución multi-servidor de PelisFlix para InútilTV.
/// Incluye:
/// - Carga paralela de temporadas (5x más rápido en series largas).
/// - Resolución multi-servidor (Nupload + VOE + directos) con reporte de estado paso a paso.
/// - Filtrado inteligente de búsqueda para evitar resultados basura.
class PelisflixService {
  static final PelisflixService _instance = PelisflixService._internal();
  factory PelisflixService() => _instance;
  PelisflixService._internal();

  static String get baseUrl {
    final list = RemoteProvidersConfig.instance.pelisflixMirrors;
    return list.isEmpty ? '' : list.first;
  }
  static List<String> get mirrors =>
      RemoteProvidersConfig.instance.pelisflixMirrors;

  static const Map<String, String> _headers = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0 Safari/537.36',
    'Accept-Language': 'es-MX,es;q=0.9',
  };

  final Map<String, _CachedSources> _cache = {};

  /// Limpia la caché de fuentes resueltas (usado al recargar catálogo remoto).
  void clearCache() => _cache.clear();

  /// 19 géneros oficiales de PelisFlix mapeados con etiquetas legibles
  static const List<Map<String, String>> genres = [
    {'path': 'accion', 'label': 'Acción'},
    {'path': 'animacion', 'label': 'Animación'},
    {'path': 'anime', 'label': 'Anime'},
    {'path': 'aventura', 'label': 'Aventura'},
    {'path': 'belica', 'label': 'Bélica'},
    {'path': 'ciencia-ficcion', 'label': 'Ciencia Ficción'},
    {'path': 'comedia', 'label': 'Comedia'},
    {'path': 'crimen', 'label': 'Crimen'},
    {'path': 'dc', 'label': 'DC Comics'},
    {'path': 'disney', 'label': 'Disney'},
    {'path': 'documental', 'label': 'Documentales'},
    {'path': 'drama', 'label': 'Drama'},
    {'path': 'familia', 'label': 'Familia'},
    {'path': 'fantasia', 'label': 'Fantasía'},
    {'path': 'marvel', 'label': 'Marvel'},
    {'path': 'musical', 'label': 'Musical'},
    {'path': 'romance', 'label': 'Romance'},
    {'path': 'suspense', 'label': 'Suspenso'},
    {'path': 'terror', 'label': 'Terror'},
  ];

  Future<List<VodItem>> fetchMovies({int page = 1, String? genre}) async {
    if (baseUrl.isEmpty) return [];
    final String url;
    if (genre != null && genre.isNotEmpty) {
      url = page > 1
          ? '$baseUrl/genero/$genre/page/$page/'
          : '$baseUrl/genero/$genre/';
    } else {
      url = page > 1
          ? '$baseUrl/peliculas-online/page/$page/'
          : '$baseUrl/peliculas-online/';
    }
    return _parseCatalogPage(url, isSeries: false);
  }

  Future<List<VodItem>> fetchSeries({int page = 1}) async {
    if (baseUrl.isEmpty) return [];
    final url = page > 1
        ? '$baseUrl/series-online/page/$page/'
        : '$baseUrl/series-online/';
    return _parseCatalogPage(url, isSeries: true);
  }

  /// Búsqueda server-side con filtrado de relevancia (evita resultados sin relación).
  /// Cuando [includeDuplicateSlugs] es `true`, conserva slugs duplicados del mismo
  /// título (ej. `avengers-doomsday` y `avengers-doomsday-3`) para rescate de fuentes.
  Future<List<VodItem>> search(
    String query, {
    bool includeDuplicateSlugs = false,
  }) async {
    final clean = query.trim();
    if (clean.isEmpty || baseUrl.isEmpty) return [];

    final q = Uri.encodeComponent(clean);
    var items = await _parseCatalogPage(
      '$baseUrl/?s=$q',
      isSeries: false,
      keepDuplicateTitles: includeDuplicateSlugs,
    );

    if (items.isEmpty && clean.contains(' ')) {
      final plusQuery = clean.replaceAll(RegExp(r'\s+'), '+');
      items = await _parseCatalogPage(
        '$baseUrl/?s=$plusQuery',
        isSeries: false,
        keepDuplicateTitles: includeDuplicateSlugs,
      );
    }

    if (items.isEmpty) {
      for (final mirror in mirrors) {
        if (mirror == baseUrl) continue;
        items = await _parseCatalogPage(
          '$mirror/?s=$q',
          isSeries: false,
          keepDuplicateTitles: includeDuplicateSlugs,
        );
        if (items.isNotEmpty) break;
      }
    }

    if (items.isEmpty) return [];

    // Filtrar ruido evidente cuando PelisFlix devuelve un fallback irrelevante
    final tokens = clean
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.length >= 2)
        .toList();
    if (tokens.isEmpty) return items;

    final relevant = items.where((it) {
      final hay = '${it.title} ${it.slug}'.toLowerCase();
      return tokens.any((t) => hay.contains(t));
    }).toList();

    return relevant.isNotEmpty ? relevant : <VodItem>[];
  }

  Future<List<VodItem>> _parseCatalogPage(
    String url, {
    required bool isSeries,
    bool keepDuplicateTitles = false,
  }) async {
    if (!url.startsWith('http://') && !url.startsWith('https://')) return [];
    try {
      final res = await SharedHttpPool.scrapers.client
          .get(Uri.parse(url), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return [];
      return parseItemsFromHtml(
        res.body,
        defaultIsSeries: isSeries,
        keepDuplicateTitles: keepDuplicateTitles,
      );
    } catch (e) {
      debugPrint('[PelisflixService] Error cargando $url: $e');
      return [];
    }
  }

  List<VodItem> parseItemsFromHtml(
    String html, {
    bool defaultIsSeries = false,
    bool keepDuplicateTitles = false,
  }) {
    final items = <VodItem>[];
    final seenSlugs = <String>{};
    final seenTitles = <String>{};

    final liMatches = RegExp(
      r'''<(?:li|article)[^>]*>(.*?)</(?:li|article)>''',
      dotAll: true,
    ).allMatches(html);
    for (final m in liMatches) {
      final b = m.group(1)!;
      final urlMatch = RegExp(
        r'''href=["\'](https?://[^"\'/]+/(pelicula|serie[s]?)/([^"\'/]+)/?)["\']''',
      ).firstMatch(b);
      if (urlMatch == null) continue;

      final typeStr = urlMatch.group(2)!;
      final slug = urlMatch.group(3)!;
      if (seenSlugs.contains(slug)) continue;

      final isSeries = typeStr.startsWith('serie') || defaultIsSeries;

      final titleMatch =
          RegExp(r'''class=["\']Title["\']>([^<]+)<''').firstMatch(b) ??
              RegExp(r'''<h3[^>]*>\s*<a[^>]*>([^<]+)</a>''').firstMatch(b) ??
              RegExp(r'''alt=["\']([^"\']+)["\']''').firstMatch(b);
      final title = titleMatch?.group(1)?.trim() ?? slug.replaceAll('-', ' ');

      final imgMatch =
          RegExp(r'''data-src=["\']([^"\']+)["\']''').firstMatch(b) ??
              RegExp(r'''src=["\']([^"\']+)["\']''').firstMatch(b);
      var poster = imgMatch?.group(1) ?? '';
      if (poster.startsWith('//')) poster = 'https:$poster';

      // Descartar duplicados rotos con portada 404x.jpg (casi siempre sin servidores)
      if (poster.isEmpty || poster.contains('404x.jpg')) continue;

      final normTitle = StreamValidator.normalizeTitle(title);
      if (!keepDuplicateTitles &&
          normTitle.isNotEmpty &&
          !seenTitles.add(normTitle)) {
        continue;
      }

      final yearMatch = RegExp(r'''class=["\']Year["\']>([^<]*)<''')
              .firstMatch(b) ??
          RegExp(r'''class=["\']year[^"\']*["\']>([^<]*)<''').firstMatch(b) ??
          RegExp(r'''class=["\']card-meta["\'][^>]*>.*?(\d{4})''', dotAll: true)
              .firstMatch(b);
      final year = yearMatch?.group(1)?.trim() ?? '';

      seenSlugs.add(slug);
      items.add(VodItem(
        id: 'pf_${typeStr}_$slug',
        title: title,
        poster: poster,
        backdrop: poster,
        year: year,
        genre: isSeries ? 'Serie · Latino / Sub' : 'Película · Latino / Sub',
        rating: '',
        isSeries: isSeries,
        slug: slug,
        provider: 'pelisflix',
        quality: 'HD',
      ));
    }

    if (items.isNotEmpty) return items;

    final legacyMatches = RegExp(
      r'''href=["\']https?://[^"\'/]+/(pelicula|serie[s]?)/([^"\'/]+)/?["\'].*?<img[^>]+src=["\']([^"\']+)["\'].*?alt=["\']([^"\']*)["\']''',
      dotAll: true,
    ).allMatches(html);
    for (final m in legacyMatches) {
      final typeStr = m.group(1)!;
      final slug = m.group(2)!;
      if (seenSlugs.contains(slug)) continue;

      var poster = m.group(3) ?? '';
      if (poster.startsWith('//')) poster = 'https:$poster';
      if (poster.isEmpty || poster.contains('404x.jpg')) continue;

      final title = m.group(4)?.trim() ?? slug;
      final normTitle = StreamValidator.normalizeTitle(title);
      if (!keepDuplicateTitles &&
          normTitle.isNotEmpty &&
          !seenTitles.add(normTitle)) {
        continue;
      }
      seenSlugs.add(slug);

      items.add(VodItem(
        id: 'pf_${typeStr}_$slug',
        title: title.isNotEmpty ? title : slug,
        poster: poster,
        backdrop: poster,
        genre: typeStr.startsWith('serie')
            ? 'Serie · Latino / Sub'
            : 'Película · Latino / Sub',
        rating: '',
        isSeries: typeStr.startsWith('serie'),
        slug: slug,
        provider: 'pelisflix',
        quality: 'HD',
      ));
    }

    return items;
  }

  /// Carga las temporadas y episodios de una serie de PelisFlix EN PARALELO
  Future<List<VodEpisode>> fetchSeriesEpisodes(String slug) async {
    if (baseUrl.isEmpty) return [];
    try {
      final url = '$baseUrl/serie/$slug/';
      final res = await SharedHttpPool.scrapers.client
          .get(Uri.parse(url), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return [];
      final html = res.body;

      // Regex corregida: acepta comilla simple o doble al cierre
      final seasonMatches = RegExp(
        r'''href=["\'](https?://[^"\'/]+/temporada/[^"\'/]+/?)["\']''',
      ).allMatches(html).map((m) => m.group(1)!).toSet().toList();

      final allEpisodes = <VodEpisode>[];

      // Descarga paralela en lotes de hasta 5 temporadas simultáneas
      const batchSize = 5;
      for (var i = 0; i < seasonMatches.length; i += batchSize) {
        final batch = seasonMatches.skip(i).take(batchSize).toList();
        final batchResults = await Future.wait(batch.map((sUrl) async {
          try {
            final sRes = await SharedHttpPool.scrapers.client
                .get(Uri.parse(sUrl), headers: _headers)
                .timeout(const Duration(seconds: 8));
            if (sRes.statusCode != 200) return <VodEpisode>[];
            final sHtml = sRes.body;

            final epMatches = RegExp(
              r'''href=["\'](https?://[^"\'/]+/episodio/[^"\'/]+/?)["\']''',
            ).allMatches(sHtml).map((m) => m.group(1)!).toSet();

            final eps = <VodEpisode>[];
            for (final epUrl in epMatches) {
              final parts = epUrl.split('/').where((s) => s.isNotEmpty).last;
              final matchCode = RegExp(r'(\d+)x(\d+)').firstMatch(parts);
              final sNum = matchCode != null
                  ? int.tryParse(matchCode.group(1)!) ?? 1
                  : 1;
              final eNum = matchCode != null
                  ? int.tryParse(matchCode.group(2)!) ?? 1
                  : 1;

              eps.add(VodEpisode(
                id: epUrl,
                title: 'Episodio $eNum',
                episodeNumber: eNum,
                seasonNumber: sNum,
                duration: '45 min',
                overview: 'Capítulo de $slug disponible en HD.',
                slug: parts,
                provider: 'pelisflix',
              ));
            }
            return eps;
          } catch (e) {
            ErrorTelemetryService.instance.recordNonFatal(
              'scraper_pelisflix',
              e,
              context: 'fetchSeasonEpisodes',
            );
            return <VodEpisode>[];
          }
        }));
        for (final list in batchResults) {
          allEpisodes.addAll(list);
        }
      }

      if (allEpisodes.isEmpty) {
        return List.generate(
          12,
          (i) => VodEpisode(
            id: '$baseUrl/episodio/$slug-1x${i + 1}/',
            title: 'Episodio ${i + 1}',
            episodeNumber: i + 1,
            seasonNumber: 1,
            duration: '45 min',
            overview: 'Capítulo de $slug en HD.',
            slug: '$slug-1x${i + 1}',
            provider: 'pelisflix',
          ),
        );
      }

      // Deduplicar por season+episode y ordenar ascendentemente
      final seenEp = <String>{};
      final unique = allEpisodes
          .where((e) => seenEp.add('${e.seasonNumber}x${e.episodeNumber}'))
          .toList();
      unique.sort((a, b) {
        if (a.seasonNumber != b.seasonNumber) {
          return a.seasonNumber.compareTo(b.seasonNumber);
        }
        return a.episodeNumber.compareTo(b.episodeNumber);
      });
      return unique;
    } catch (e) {
      debugPrint(
          '[PelisflixService] Error cargando episodios de serie $slug: $e');
      return [];
    }
  }

  /// Headers requeridos por el CDN HLS de Nupload (`sv*.ibra.lat` exige
  /// `Referer` y `Origin` de `nupload.my`, no del sitio PelisFlix).
  static Map<String, String> nuploadHeadersFor(String nuploadEmbedUrl) {
    final uri = Uri.tryParse(nuploadEmbedUrl);
    final origin = (uri != null && uri.hasScheme && uri.host.isNotEmpty)
        ? '${uri.scheme}://${uri.host}'
        : 'https://nupload.my';
    return {
      'Referer': '$origin/',
      'Origin': origin,
      'User-Agent': _headers['User-Agent']!,
    };
  }

  static String _displayLangLabel(String raw) {
    return switch (AudioLanguagePriority.normalizeLanguage(raw)) {
      'latino' => 'Latino',
      'espanol' => 'Castellano',
      'sub' => 'Subtitulado',
      _ => '',
    };
  }

  /// Saca los servidores etiquetados con idioma que publica una página.
  /// `responded` false significa que no contestó (404/timeout), distinto de
  /// "respondió pero no lista jugadores".
  Future<({bool responded, List<({String url, String lang})> players})>
      _playersFor(String pageUrl) async {
    try {
      final res = await SharedHttpPool.scrapers.client
          .get(Uri.parse(pageUrl), headers: _headers)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        return (responded: false, players: <({String url, String lang})>[]);
      }
      return (responded: true, players: labeledPlayerUrlsFromHtml(res.body));
    } catch (e) {
      debugPrint('[PelisflixService] Error cargando $pageUrl: $e');
      return (responded: false, players: <({String url, String lang})>[]);
    }
  }

  /// Servidores que publica el HTML de una página preservando el idioma real
  /// (`Latino`, `Castellano`, `Subtitulado` o `''`).
  /// Soporta:
  /// 1. Template base64 (`pelisflix1.gold`/`guru`): `<div data-url="..."><span>LATINO...</span></div>`
  /// 2. Template moderno (`pelisflix.bio`): `<select data-player-language>` +
  ///    `<option value="https://..." data-language="0|1|2">`, desenvolviendo
  ///    wrappers `?url=` sin perder la etiqueta de idioma.
  @visibleForTesting
  static List<({String url, String lang})> labeledPlayerUrlsFromHtml(
    String html,
  ) {
    final out = <({String url, String lang})>[];
    final indexByUrl = <String, int>{};

    void add(String u, String lang) {
      if (!u.startsWith('http')) return;
      final cleanLang = _displayLangLabel(lang);
      final existingIdx = indexByUrl[u];
      if (existingIdx == null) {
        indexByUrl[u] = out.length;
        out.add((url: u, lang: cleanLang));
      } else if (out[existingIdx].lang.isEmpty && cleanLang.isNotEmpty) {
        out[existingIdx] = (url: u, lang: cleanLang);
      }
    }

    // 1. Template base64 (`data-url` / `data-server`)
    for (final raw in RegExp(r'''data-(?:url|server)=["\']([^"\']+)["\']''')
        .allMatches(html)) {
      try {
        final decoded =
            utf8.decode(base64.decode(raw.group(1)!), allowMalformed: true);
        // Inspeccionar primero el bloque propio del <li>/<div data-url> hacia adelante
        // (ej. `<span>LATINO<span>HD • Principal</span></span></div>`) y si no,
        // el encabezado inmediatamente anterior.
        final aheadEnd =
            (raw.end + 180) < html.length ? (raw.end + 180) : html.length;
        final ahead = html.substring(raw.end, aheadEnd);
        final closeLi = ahead.indexOf('</li>');
        final itemSnippet = closeLi > 0 ? ahead.substring(0, closeLi) : ahead;
        var lang = _displayLangLabel(itemSnippet);
        if (lang.isEmpty) {
          final backStart = (raw.start - 200) > 0 ? (raw.start - 200) : 0;
          lang = _displayLangLabel(html.substring(backStart, raw.start));
        }
        add(decoded, lang);
      } catch (_) {}
    }

    // 2. Template moderno (`<select data-player-language>` + `<option value="http..." data-language="...">`)
    final langById = <String, String>{
      '0': 'Latino',
      '1': 'Castellano',
      '2': 'Subtitulado',
    };
    final langSelectMatch = RegExp(
      r'''<select[^>]*data-player-language[^>]*>(.*?)</select>''',
      caseSensitive: false,
      dotAll: true,
    ).firstMatch(html);
    if (langSelectMatch != null) {
      final langOptRe = RegExp(
        r'''<option[^>]*value=["']([^"']+)["'][^>]*>([^<]+)</option>''',
        caseSensitive: false,
      );
      for (final lm in langOptRe.allMatches(langSelectMatch.group(1)!)) {
        final key = lm.group(1)!.trim();
        final label = _displayLangLabel(lm.group(2)!);
        if (label.isNotEmpty) langById[key] = label;
      }
    }

    final optionTagRe = RegExp(
      r'''<option([^>]*)>''',
      caseSensitive: false,
    );
    final valueAttrRe = RegExp(
      r'''value=["'](https?://[^"']+)["']''',
      caseSensitive: false,
    );
    final langAttrRe = RegExp(
      r'''data-language=["']([^"']+)["']''',
      caseSensitive: false,
    );
    for (final m in optionTagRe.allMatches(html)) {
      final attrs = m.group(1)!;
      final valMatch = valueAttrRe.firstMatch(attrs);
      if (valMatch == null) continue;
      final u = valMatch.group(1)!;
      final langKey = langAttrRe.firstMatch(attrs)?.group(1)?.trim() ?? '';
      final lang = langById[langKey] ?? _displayLangLabel(langKey);

      add(u, lang);
      final inner = Uri.tryParse(u)?.queryParameters['url'];
      if (inner != null && inner.startsWith('http')) {
        add(inner, lang);
      }
    }
    return out;
  }

  /// Compatibilidad: devuelve solo las URLs de servidores publicadas por el HTML.
  @visibleForTesting
  static List<String> playerUrlsFromHtml(String html) =>
      labeledPlayerUrlsFromHtml(html).map((e) => e.url).toList();

  /// Resuelve TODAS las fuentes de reproducción válidas (Nupload + VOE + directos)
  /// preservando el idioma real y reportando progreso paso a paso.
  Future<List<StreamSource>> resolveAllStreamSources(
    String slugOrUrl, {
    void Function(String status)? onStatus,
    String? preferredAudioLang,
  }) async {
    final desired = AudioLanguagePriority.resolveDesiredAudioLang(
      activeSessionLang: preferredAudioLang,
    );
    final cacheKey = '$slugOrUrl|$desired';
    final cached = _cache[cacheKey];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      onStatus?.call('Preparando reproducción...');
      return cached.sources;
    }

    final resolved = <StreamSource>[];
    final seenUrls = <String>{};
    var playbackHeaders = {
      if (baseUrl.isNotEmpty) 'Referer': '$baseUrl/',
      'User-Agent': _headers['User-Agent']!,
    };

    try {
      if (!slugOrUrl.startsWith('http') && baseUrl.isEmpty) return [];
      var pageUrl = slugOrUrl.startsWith('http')
          ? slugOrUrl
          : '$baseUrl/pelicula/$slugOrUrl/';
      final isSlug = !slugOrUrl.startsWith('http');

      onStatus?.call('Consultando servidores disponibles...');
      final primary = await _playersFor(pageUrl);
      var responded = primary.responded;
      var decodedPlayers = primary.players;

      bool hasDesiredCandidate(List<({String url, String lang})> list) =>
          list.any((p) =>
              AudioLanguagePriority.normalizeLanguage(p.lang) == desired);

      // Si el espejo principal falló (404/timeout), no listó jugadores o no
      // tiene el idioma preferido (ej. Latino), probamos el resto de espejos.
      if (isSlug &&
          (!responded ||
              decodedPlayers.isEmpty ||
              !hasDesiredCandidate(decodedPlayers))) {
        for (final mirror in mirrors) {
          final mirrorUrl = '$mirror/pelicula/$slugOrUrl/';
          if (mirrorUrl == pageUrl) continue;
          onStatus?.call('Probando un espejo...');
          final tried = await _playersFor(mirrorUrl);
          if (tried.players.isEmpty) continue;
          if (decodedPlayers.isEmpty ||
              (!hasDesiredCandidate(decodedPlayers) &&
                  hasDesiredCandidate(tried.players))) {
            pageUrl = mirrorUrl;
            responded = tried.responded;
            decodedPlayers = tried.players;
            if (hasDesiredCandidate(decodedPlayers)) break;
          }
        }
      }

      // Si el slug primario no devolvió ningún servidor (ej. entrada duplicada
      // vacía `/pelicula/avengers-doomsday/` mientras `/pelicula/avengers-doomsday-3/`
      // sí tiene 4 servidores), probamos automáticamente variantes `-3` y `-2`.
      if (isSlug && decodedPlayers.isEmpty) {
        for (final altSlug in candidateFallbackSlugs(slugOrUrl)) {
          final altUrl = '$baseUrl/pelicula/$altSlug/';
          final tried = await _playersFor(altUrl);
          if (tried.players.isNotEmpty) {
            pageUrl = altUrl;
            responded = tried.responded;
            decodedPlayers = tried.players;
            break;
          }
        }
      }

      // El Referer de reproducción para VOE/directos es la página que dio la lista.
      playbackHeaders = {
        'Referer': pageUrl,
        'User-Agent': _headers['User-Agent']!,
      };

      if (!responded && decodedPlayers.isEmpty) {
        onStatus?.call('Servidor no disponible temporalmente.');
        return [];
      }

      if (decodedPlayers.isEmpty) {
        onStatus?.call('No se encontraron servidores en este título.');
        return [];
      }

      // Priorizar candidatos del idioma preferido (Latino > Castellano > Neutro > Sub)
      // ANTES de limitar con .take(...) para que Latino siempre se pruebe primero.
      final orderedPlayers =
          List<({String url, String lang})>.of(decodedPlayers);
      orderedPlayers.sort((a, b) {
        final ra = AudioLanguagePriority.rankForLabel(
          a.lang,
          desiredLang: desired,
        );
        final rb = AudioLanguagePriority.rankForLabel(
          b.lang,
          desiredLang: desired,
        );
        return ra.compareTo(rb);
      });

      // 1. Probar Nupload + VOE en paralelo con sonda de velocidad real (rechaza DMCA y prioriza el más rápido)
      final scored = <({StreamSource source, double score})>[];
      final cfg = RemoteProvidersConfig.instance;
      final nuploadCandidates = cfg.isEmbedHostBlocked('nupload')
          ? const <({String url, String lang})>[]
          : orderedPlayers
              .where((x) =>
                  x.url.contains('nupload.my') &&
                  !x.url.contains('/iframe/') &&
                  !cfg.isEmbedHostBlocked(x.url))
              .take(4)
              .toList();
      final voeCandidates = cfg.isEmbedHostBlocked('voe')
          ? const <({String url, String lang})>[]
          : orderedPlayers
              .where((x) =>
                  x.url.contains('voe.') && !cfg.isEmbedHostBlocked(x.url))
              .take(3)
              .toList();

      if (nuploadCandidates.isNotEmpty || voeCandidates.isNotEmpty) {
        onStatus?.call('Verificando servidores rápidos...');
        final probeTasks = <Future<({StreamSource source, double score})?>>[
          for (var i = 0; i < nuploadCandidates.length; i++)
            () async {
              final sw = Stopwatch()..start();
              final cand = nuploadCandidates[i];
              final stream = await _decryptNupload(cand.url, referer: pageUrl);
              if (stream == null || stream.isEmpty) {
                sw.stop();
                InutixTvResolverTelemetryService.instance.recordOutcome(
                  profileKey: 'embed:nupload',
                  ok: false,
                  latencyMs: sw.elapsedMilliseconds,
                  errorCode: 'parse_empty',
                );
                return null;
              }
              final nuploadHdrs = nuploadHeadersFor(cand.url);
              final probe = await StreamValidator.probeUrl(
                stream,
                headers: nuploadHdrs,
                timeout: const Duration(seconds: 7),
                server: 'nupload',
              );
              sw.stop();
              InutixTvResolverTelemetryService.instance.recordOutcome(
                profileKey: 'embed:nupload',
                ok: probe.isValid,
                latencyMs: sw.elapsedMilliseconds,
                errorCode: probe.isValid
                    ? null
                    : (probe.status == StreamValidationStatus.timeout
                        ? 'timeout'
                        : 'probe_invalid'),
              );
              if (!probe.isValid) return null;
              InutixTvCatalogCacheClient.recordVerifiedEmbedInZone(
                TvCatalogEmbed(
                  provider: 'pelisflix',
                  embedHost: 'nupload',
                  embedUrl: cand.url,
                  lang: AudioLanguagePriority.normalizeLanguage(cand.lang),
                  qualityLabel: 'HD',
                ),
              );
              final label = cand.lang.isNotEmpty
                  ? '${cand.lang} HD · Servidor ${i + 1}'
                  : 'Servidor HD #${i + 1}';
              return (
                source: StreamSource(
                  url: stream,
                  quality: label,
                  server: 'nupload',
                  headers: nuploadHdrs,
                ),
                score: StreamHostHealth.instance.scoreFor(
                  url: stream,
                  server: 'nupload',
                  probeBytesPerSec: probe.bytesPerSec,
                  latencyMs: probe.latencyMs,
                ),
              );
            }(),
          for (var i = 0; i < voeCandidates.length; i++)
            () async {
              final sw = Stopwatch()..start();
              final cand = voeCandidates[i];
              final stream = await _decryptVoe(cand.url, referer: pageUrl);
              if (stream == null || stream.isEmpty) {
                sw.stop();
                InutixTvResolverTelemetryService.instance.recordOutcome(
                  profileKey: 'embed:voe',
                  ok: false,
                  latencyMs: sw.elapsedMilliseconds,
                  errorCode: 'parse_empty',
                );
                return null;
              }
              final probe = await StreamValidator.probeUrl(
                stream,
                headers: playbackHeaders,
                timeout: const Duration(seconds: 7),
                server: 'voe',
              );
              sw.stop();
              InutixTvResolverTelemetryService.instance.recordOutcome(
                profileKey: 'embed:voe',
                ok: probe.isValid,
                latencyMs: sw.elapsedMilliseconds,
                errorCode: probe.isValid
                    ? null
                    : (probe.status == StreamValidationStatus.timeout
                        ? 'timeout'
                        : 'probe_invalid'),
              );
              if (!probe.isValid) return null;
              InutixTvCatalogCacheClient.recordVerifiedEmbedInZone(
                TvCatalogEmbed(
                  provider: 'pelisflix',
                  embedHost: 'voe',
                  embedUrl: cand.url,
                  lang: AudioLanguagePriority.normalizeLanguage(cand.lang),
                  qualityLabel: 'HD',
                ),
              );
              final label = cand.lang.isNotEmpty
                  ? '${cand.lang} HD · VOE'
                  : 'Servidor HD';
              return (
                source: StreamSource(
                  url: stream,
                  quality: label,
                  server: 'voe',
                  headers: playbackHeaders,
                ),
                score: StreamHostHealth.instance.scoreFor(
                  url: stream,
                  server: 'voe',
                  probeBytesPerSec: probe.bytesPerSec,
                  latencyMs: probe.latencyMs,
                ),
              );
            }(),
        ];
        final results = await Future.wait(probeTasks);
        for (final r in results) {
          if (r != null && seenUrls.add(r.source.url)) {
            scored.add(r);
          }
        }
      }

      // 2. Directos .m3u8 o .mp4 (en paralelo si faltan fuentes)
      if (scored.length < 2) {
        final directCandidates = orderedPlayers
            .where((c) =>
                (c.url.contains('.m3u8') || c.url.contains('.mp4')) &&
                !seenUrls.contains(c.url))
            .take(3)
            .toList();
        if (directCandidates.isNotEmpty) {
          final directRes =
              await Future.wait(directCandidates.map((cand) async {
            final probe = await StreamValidator.probeUrl(
              cand.url,
              headers: playbackHeaders,
              timeout: const Duration(seconds: 7),
              server: 'direct',
            );
            if (!probe.isValid) return null;
            final label =
                cand.lang.isNotEmpty ? '${cand.lang} HD' : 'Servidor HD';
            return (
              source: StreamSource(
                url: cand.url,
                quality: label,
                server: 'direct',
                headers: playbackHeaders,
              ),
              score: StreamHostHealth.instance.scoreFor(
                url: cand.url,
                server: 'direct',
                probeBytesPerSec: probe.bytesPerSec,
                latencyMs: probe.latencyMs,
              ),
            );
          }));
          for (final r in directRes) {
            if (r != null && seenUrls.add(r.source.url)) {
              scored.add(r);
            }
          }
        }
      }

      scored.sort((a, b) => b.score.compareTo(a.score));
      resolved.addAll(
        AudioLanguagePriority.prioritizeSources(
          scored.map((e) => e.source).toList(),
          desiredLang: desired,
        ),
      );

      if (resolved.isNotEmpty) {
        _cache[cacheKey] = _CachedSources(
          resolved,
          DateTime.now().add(const Duration(hours: 3)),
        );
      }
    } catch (e) {
      debugPrint(
          '[PelisflixService] Error resolviendo stream para $slugOrUrl: $e');
    }
    return resolved;
  }

  /// Compatibilidad: devuelve la primera URL HLS activa
  Future<String?> resolveStreamUrl(String slugOrUrl) async {
    final all = await resolveAllStreamSources(slugOrUrl);
    return all.isNotEmpty ? all.first.url : null;
  }

  /// Expone el descifrador de Nupload.my para resolver embeds públicos limpios
  /// cacheados en `GET /v1/tv/catalog/title/{key}` sin raspar HTML.
  Future<String?> decryptNupload(String nuploadUrl, {String? referer}) =>
      _decryptNupload(nuploadUrl, referer: referer);

  /// Descifra el stream HLS directo de Nupload.my
  Future<String?> _decryptNupload(String nuploadUrl, {String? referer}) async {
    try {
      final res = await SharedHttpPool.scrapers.client.get(
        Uri.parse(nuploadUrl),
        headers: {
          ..._headers,
          'Referer': referer ?? baseUrl,
        },
      ).timeout(const Duration(seconds: 8));

      if (res.statusCode != 200) return null;
      final html = res.body;

      final idx = html.indexOf('.forEach');
      if (idx == -1) {
        // Fallback directo por si Nupload expone el m3u8 sin ofuscar
        final direct = RegExp(r'''(https?://[^\s"'<>]+\.m3u8[^\s"'<>]*)''')
            .firstMatch(html);
        return direct?.group(1);
      }

      final chunk = html.substring(
        idx - 60 > 0 ? idx - 60 : 0,
        (idx + 220 < html.length) ? idx + 220 : html.length,
      );
      final arrMatch = RegExp(r'([a-zA-Z0-9_]+)\.forEach').firstMatch(chunk);
      final offMatch = RegExp(r'-\s*(\d+)').firstMatch(chunk);
      final seszMatch = RegExp(r'sesz="([^"]*)"').firstMatch(chunk);

      if (arrMatch != null && offMatch != null && seszMatch != null) {
        final arrVar = arrMatch.group(1)!;
        final offset = int.parse(offMatch.group(1)!);
        final sesz = seszMatch.group(1)!;

        final defIdx = html.indexOf('$arrVar =');
        if (defIdx != -1) {
          final endArr = html.indexOf('];', defIdx);
          if (endArr != -1) {
            final rawItems = RegExp(r'"([^"]+)"')
                .allMatches(html.substring(defIdx, endArr + 2));
            final sb = StringBuffer();
            for (final it in rawItems) {
              final dec = utf8.decode(base64.decode(it.group(1)!),
                  allowMalformed: true);
              final digits = dec.replaceAll(RegExp(r'\D'), '');
              if (digits.isNotEmpty) {
                final val = int.parse(digits) - offset;
                sb.writeCharCode(val);
              }
            }
            final hlsUrl = '${sb.toString()}?s=$sesz';
            if (hlsUrl.startsWith('http')) {
              return hlsUrl;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[PelisflixService] Error descifrando Nupload: $e');
    }
    return null;
  }

  /// Genera variantes de slug alternos (`-3`, `-2`, o raíz sin sufijo) cuando
  /// PelisFlix tiene entradas duplicadas donde la primera viene con 0 servidores.
  @visibleForTesting
  static List<String> candidateFallbackSlugs(String slug) {
    final clean = slug.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    if (clean.isEmpty) return const [];
    final base = clean.replaceFirst(RegExp(r'-\d+$'), '');
    final out = <String>[];
    for (final c in ['$base-3', '$base-2', base]) {
      if (c.isNotEmpty && c != clean && !out.contains(c)) out.add(c);
    }
    return out;
  }

  /// Detecta temprano páginas de CAPTCHA / verificación humana en VOE.sx
  /// ("Confirme que es humano para iniciar el vídeo", Turnstile, reCAPTCHA, etc.)
  /// para descartar de inmediato sin desperdiciar segundos en reintentos.
  @visibleForTesting
  static bool isVoeCaptchaHtml(String html) {
    if (html.isEmpty) return false;
    final lower = html.toLowerCase();
    return lower.contains('confirme que es humano') ||
        lower.contains('verify you are human') ||
        lower.contains('confirm you are human') ||
        lower.contains('are you human') ||
        lower.contains('complete the captcha') ||
        lower.contains('cf-turnstile') ||
        lower.contains('g-recaptcha') ||
        lower.contains('h-captcha') ||
        lower.contains('just a moment...');
  }

  /// Descifra el HLS directo de VOE.sx (reutilizable por SeriesKao / JKAnime).
  Future<String?> decryptVoe(String voeUrl, {required String referer}) =>
      _decryptVoe(voeUrl, referer: referer);

  /// Descifra el HLS directo de VOE.sx
  Future<String?> _decryptVoe(String voeUrl, {required String referer}) async {
    final client = SharedHttpPool.scrapers.ioClient;
    try {
      var html = await _getVia(client, voeUrl, referer);
      if (isVoeCaptchaHtml(html)) {
        debugPrint('[PelisflixService] VOE bloqueado por CAPTCHA (fast-fail): $voeUrl');
        return null;
      }

      final jsonRe = RegExp(
        r'<script\s+type="application/json">(.*?)</script>',
        dotAll: true,
      );
      var jsonMatch = jsonRe.firstMatch(html);
      if (jsonMatch == null) {
        final direct = RegExp(r'''(https?://[^\s"'<>]+\.m3u8[^\s"'<>]*)''')
            .firstMatch(html);
        if (direct != null) return direct.group(1);

        // v3.3.38: VOE ya no publica el JSON en la URL corta, responde una página
        // con el salto que daría el navegador (`window.location.href = 'https://
        // <dominio en rotacion>/e/<id>'`). Hay que dar ese salto; el dominio rota,
        // así que se usa el que la propia página dice, nunca uno fijado aqui.
        final hop = voeHopUrl(html);
        if (hop == null) return null;
        html = await _getVia(client, hop, referer);
        if (isVoeCaptchaHtml(html)) {
          debugPrint('[PelisflixService] VOE hop bloqueado por CAPTCHA (fast-fail): $hop');
          return null;
        }
        jsonMatch = jsonRe.firstMatch(html);
        if (jsonMatch == null) return null;
      }

      final rawList = jsonDecode(jsonMatch.group(1)!) as List;
      final p8 = rawList.first.toString();
      var vf = _rot13(p8);
      for (final p in ['@\$', '^^', '~@', '%?', '*~', '!!', '#&']) {
        vf = vf.replaceAll(p, '');
      }
      final vf4 = utf8.decode(base64.decode(vf), allowMalformed: true);
      final vf5 = String.fromCharCodes(vf4.codeUnits.map((c) => c - 3));
      final vf6 = vf5.split('').reversed.join();
      final decrypted = jsonDecode(
        utf8.decode(base64.decode(vf6), allowMalformed: true),
      ) as Map<String, dynamic>;
      return decrypted['source']?.toString() ?? decrypted['hls']?.toString();
    } catch (e) {
      debugPrint('[PelisflixService] Fallo descifrando VOE: $e');
      return null;
    }
  }

  /// URL del salto que la página de VOE manda dar al navegador. El dominio del
  /// destino rota, así que se usa siempre el que la página dice.
  @visibleForTesting
  static String? voeHopUrl(String html) {
    final m = RegExp(
      r'''window\.location\.href\s*=\s*["\'](https?://[^"\']+)["\']''',
    ).firstMatch(html);
    return m?.group(1);
  }

  /// GET con los headers de la app, para dar el salto que daría el navegador.
  Future<String> _getVia(HttpClient client, String url, String referer) async {
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set('User-Agent', _headers['User-Agent']!);
    req.headers.set('Referer', referer);
    final res = await req.close().timeout(const Duration(seconds: 8));
    return res
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 8));
  }

  static String _rot13(String input) {
    final out = StringBuffer();
    for (var i = 0; i < input.length; i++) {
      final code = input.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        out.writeCharCode(((code - 65 + 13) % 26) + 65);
      } else if (code >= 97 && code <= 122) {
        out.writeCharCode(((code - 97 + 13) % 26) + 97);
      } else {
        out.writeCharCode(code);
      }
    }
    return out.toString();
  }
}

class _CachedSources {
  final List<StreamSource> sources;
  final DateTime expiresAt;
  const _CachedSources(this.sources, this.expiresAt);
}
