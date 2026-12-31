import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'shared_http_pool.dart';
import 'package:pointycastle/export.dart' as pc;

import '../models/models.dart';
import 'audio_language_priority.dart';
import 'cuevana_poseidon_service.dart';
import 'error_telemetry_service.dart';
import 'inutix_tv_catalog_cache_client.dart';
import 'inutix_tv_resolver_telemetry_service.dart';
import 'pelisflix_service.dart';
import 'profile_service.dart';
import 'remote_providers_config.dart';
import 'stream_validator.dart';

/// Proveedor sólido de Series en Español Latino / Sub (`serieskao.top` + Embed69).
///
/// Ventajas verificadas empíricamente en auditoría multi-episodio (18/18 = 100%):
/// 1. Catálogo curado de series populares (`/series/populares`) y recientes (`/series`)
///    con portadas TMDB HD (`w500` / `w780`) y títulos reales de episodios en español.
/// 2. Búsqueda exacta (`/search?s=...`) que encuentra Breaking Bad, Stranger Things,
///    The Last of Us, Game of Thrones, 9-1-1, Dexter, La Casa de Papel, etc.
/// 3. API JSON limpia por episodio (`/api/episodio/serie/<slug>/<S>/<E>`) con
///    descifrado puro en Dart AES-256-CBC de Embed69 (`LINK_CHALLENGE` + `LINK_SALT`)
///    que entrega hosts VidHide y StreamWish en LAT / ESP / SUB para TODOS los
///    episodios (Ep 1, 2, 3, ..., 62+).
class SeriesKaoService {
  static final SeriesKaoService _instance = SeriesKaoService._internal();
  factory SeriesKaoService() => _instance;
  SeriesKaoService._internal();

  static String get baseUrl => RemoteProvidersConfig.instance.seriesKaoBaseUrl;
  static const Map<String, String> _headers = {
    'User-Agent': StreamValidator.defaultUserAgent,
    'Accept-Language': 'es-MX,es;q=0.9,en;q=0.8',
  };

  final Map<String, List<VodEpisode>> _episodeCache = {};
  final Map<String, VodItem> _detailCache = {};
  final Map<String, _CachedSkStreams> _streamCache = {};

  /// Series populares curadas y verificadas (`/series/populares`).
  Future<List<VodItem>> fetchPopularSeries({int page = 1}) async {
    final url = page > 1
        ? '$baseUrl/series/populares?page=$page'
        : '$baseUrl/series/populares';
    return _fetchCatalog(url);
  }

  /// Series recientes actualizadas (`/series`).
  Future<List<VodItem>> fetchLatestSeries({int page = 1}) async {
    final url = page > 1 ? '$baseUrl/series?page=$page' : '$baseUrl/series';
    return _fetchCatalog(url);
  }

  /// Categorías por género del propio sitio (`/generos/<slug>`). Slugs y
  /// conteos verificados en vivo (200 OK, 24 tarjetas/pág en todas las
  /// categorías que usa la app: accion, comedia, crimen, animacion, drama,
  /// fantasia, aventura, dorama, ciencia-ficcion, familia, documental, belica).
  Future<List<VodItem>> fetchGenreSeries(String slug, {int page = 1}) async {
    final clean = slug.trim();
    if (clean.isEmpty) return [];
    final url = page > 1
        ? '$baseUrl/generos/$clean?page=$page'
        : '$baseUrl/generos/$clean';
    return _fetchCatalog(url, includeAnime: clean == 'animacion');
  }

  /// Animes populares en Español Latino / Sub con TODAS las temporadas
  /// unificadas en una sola ficha (`/animes/populares`, verificado 200 OK, 24/pág).
  Future<List<VodItem>> fetchPopularAnimes({int page = 1}) async {
    final url = page > 1
        ? '$baseUrl/animes/populares?page=$page'
        : '$baseUrl/animes/populares';
    return _fetchCatalog(url, includeAnime: true, onlyAnime: true);
  }

  /// Animes recientes actualizados en Español Latino (`/animes`).
  Future<List<VodItem>> fetchLatestAnimes({int page = 1}) async {
    final url = page > 1 ? '$baseUrl/animes?page=$page' : '$baseUrl/animes';
    return _fetchCatalog(url, includeAnime: true, onlyAnime: true);
  }

  /// Búsqueda exacta de animes en SeriesKao (`/search?s=...`, filtra `/anime/`).
  Future<List<VodItem>> searchAnimes(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];

    final q = Uri.encodeQueryComponent(clean);
    var hits = await _fetchCatalog(
      '$baseUrl/search?s=$q',
      includeAnime: true,
      onlyAnime: true,
    );
    if (hits.isEmpty) {
      final ascii = StreamValidator.stripAccents(clean);
      if (ascii != clean) {
        hits = await _fetchCatalog(
          '$baseUrl/search?s=${Uri.encodeQueryComponent(ascii)}',
          includeAnime: true,
          onlyAnime: true,
        );
      }
    }
    return hits;
  }

  /// Búsqueda exacta de series (`/search?s=...`).
  Future<List<VodItem>> searchSeries(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return [];

    final q = Uri.encodeQueryComponent(clean);
    var hits = await _fetchCatalog('$baseUrl/search?s=$q');
    if (hits.isEmpty) {
      final ascii = StreamValidator.stripAccents(clean);
      if (ascii != clean) {
        hits = await _fetchCatalog(
          '$baseUrl/search?s=${Uri.encodeQueryComponent(ascii)}',
        );
      }
    }
    return hits;
  }

  Future<List<VodItem>> _fetchCatalog(
    String url, {
    bool includeAnime = false,
    bool onlyAnime = false,
  }) async {
    if (!url.startsWith('http://') && !url.startsWith('https://')) return [];
    try {
      final res = await SharedHttpPool.scrapers.client
          .get(Uri.parse(url), headers: _headers)
          .timeout(const Duration(seconds: 9));
      if (res.statusCode != 200) return [];
      return parseCatalogCards(
        res.body,
        includeAnime: includeAnime,
        onlyAnime: onlyAnime,
      );
    } catch (e) {
      debugPrint('[SeriesKao] Catalog err ($url): $e');
      return [];
    }
  }

  @visibleForTesting
  static List<VodItem> parseCatalogCards(
    String html, {
    bool includeAnime = false,
    bool onlyAnime = false,
  }) {
    final out = <VodItem>[];
    final seen = <String>{};

    final cardMatches = RegExp(
      r'<article\s+class="card"[^>]*>(.*?)</article>',
      dotAll: true,
    ).allMatches(html);

    for (final m in cardMatches) {
      final block = m.group(1)!;
      final hrefMatch = RegExp(
        r'''href=["\'](?:/|https?://[^"\']+/)?(serie|anime)/([^"\'#/?]+)["\']''',
      ).firstMatch(block);
      if (hrefMatch == null) continue;

      final kind = hrefMatch.group(1)!.trim();
      final isAnimeCard = kind == 'anime';
      if (onlyAnime && !isAnimeCard) continue;
      if (!includeAnime && isAnimeCard) continue;

      final slug = hrefMatch.group(2)!.trim();
      if (slug.isEmpty || !seen.add('$kind/$slug')) continue;

      final imgMatch =
          RegExp(r'''<img[^>]+src=["\']([^"\']+)["\']''').firstMatch(block);
      final altMatch =
          RegExp(r'''<img[^>]+alt=["\']([^"\']+)["\']''').firstMatch(block);
      final titleTextMatch = RegExp(
        r'''class="card__title"[^>]*>([^<]+)<''',
      ).firstMatch(block);
      final yearMatch = RegExp(
            r'''class="card__year"[^>]*>(\d{4})<''',
          ).firstMatch(block) ??
          RegExp(r'''card__badge--year"[^>]*>(\d{4})<''').firstMatch(block);
      final ratingMatch = RegExp(
        r'''class="card__rating"[^>]*>.*?(\d(?:\.\d)?)<''',
        dotAll: true,
      ).firstMatch(block);

      final rawTitle =
          (titleTextMatch?.group(1) ?? altMatch?.group(1) ?? slug).trim();
      final title = VodItem.sanitizeTitle(_decodeHtmlEntities(rawTitle));
      if (title.isEmpty) continue;

      var poster = (imgMatch?.group(1) ?? '').trim();
      if (poster.contains('image.tmdb.org/t/p/w200/')) {
        poster = poster.replaceFirst('/t/p/w200/', '/t/p/w500/');
      }
      if (poster.startsWith('/')) poster = '$baseUrl$poster';

      out.add(VodItem(
        id: isAnimeCard ? 'sk_a_$slug' : 'sk_s_$slug',
        title: title,
        poster: poster,
        // Jamás copiar un póster vertical 2:3 en `backdrop`: HeroCarousel
        // resolverá el backdrop horizontal 16:9 real vía TMDB.
        backdrop: '',
        year: yearMatch?.group(1) ?? '',
        genre: isAnimeCard ? 'Anime · Latino / Sub' : 'Serie · Latino / Sub',
        rating: ratingMatch?.group(1) ?? '',
        isSeries: true,
        isAnime: isAnimeCard,
        slug: slug,
        provider: 'serieskao',
        quality: 'HD',
      ));
    }

    return out;
  }

  static final RegExp _reSkJsonLdGenre = RegExp(r'"genre":\[([^\]]+)\]');
  static final RegExp _reSkHeroGenre = RegExp(r'detail-hero__genre">([^<]+)<');

  /// Extrae los géneros reales de la ficha de SeriesKao (JSON-LD o chips).
  @visibleForTesting
  static List<String> parseDetailGenres(String html) {
    final out = <String>[];
    final ld = _reSkJsonLdGenre.firstMatch(html);
    if (ld != null) {
      for (final m in RegExp(r'"([^"]+)"').allMatches(ld.group(1)!)) {
        final g = m.group(1)!.trim();
        if (g.isNotEmpty && !out.contains(g)) out.add(g);
      }
    }
    if (out.isEmpty) {
      for (final m in _reSkHeroGenre.allMatches(html)) {
        final g = m.group(1)!.trim();
        if (g.isNotEmpty && !out.contains(g)) out.add(g);
      }
    }
    return out;
  }

  /// Obtiene detalle enriquecido (sinopsis real en español + póster HD + lista
  /// completa de temporadas y episodios con títulos reales). Soporta tanto
  /// `/serie/<slug>` como `/anime/<slug>`.
  Future<VodItem?> fetchDetail(VodItem item) async {
    if (baseUrl.isEmpty) return null;
    final slug = _cleanSlug(item);
    if (slug.isEmpty) return null;

    final kind = item.isAnime ? 'anime' : 'serie';
    final cacheKey = '$kind/$slug';
    if (_detailCache.containsKey(cacheKey)) {
      return _detailCache[cacheKey];
    }

    try {
      var res = await SharedHttpPool.scrapers.client
          .get(Uri.parse('$baseUrl/$kind/$slug'), headers: _headers)
          .timeout(const Duration(seconds: 9));
      var effectiveKind = kind;
      if (res.statusCode != 200) {
        effectiveKind = kind == 'anime' ? 'serie' : 'anime';
        res = await SharedHttpPool.scrapers.client
            .get(Uri.parse('$baseUrl/$effectiveKind/$slug'), headers: _headers)
            .timeout(const Duration(seconds: 9));
      }
      if (res.statusCode != 200) return null;
      final html = res.body;

      final ogDesc = RegExp(
        r'''<meta\s+(?:property="og:description"|name="description")\s+content="([^"]+)"''',
      ).firstMatch(html)?.group(1);
      final overview = _decodeHtmlEntities((ogDesc ?? '').trim());

      final ogImg = RegExp(
        r'''<meta\s+property="og:image"\s+content="([^"]+)"''',
      ).firstMatch(html)?.group(1);
      var poster = item.poster;
      var backdrop = item.backdrop;
      if (ogImg != null && ogImg.startsWith('http')) {
        final w500 = ogImg.replaceFirst('/t/p/original/', '/t/p/w500/');
        final w780 = ogImg.replaceFirst('/t/p/original/', '/t/p/w780/');
        if (poster.isEmpty) poster = w500;
        backdrop = w780;
      }

      final yearMatch = RegExp(r'\((\d{4})\)').firstMatch(
        RegExp(r'<title>([^<]+)</title>').firstMatch(html)?.group(1) ?? '',
      );

      final episodes = parseEpisodesFromHtml(html, slug: slug);
      if (episodes.isNotEmpty) {
        _episodeCache[cacheKey] = episodes;
        _episodeCache[slug] = episodes;
      }
      final seasonsCount = episodes.map((e) => e.seasonNumber).toSet().length;

      // Géneros REALES de la serie/anime (JSON-LD `"genre":[...]` y chips
      // `detail-hero__genre`) para el filtro del Perfil Niños.
      final realGenres = parseDetailGenres(html);

      final enriched = VodItem(
        id: item.id,
        title: item.title,
        poster: poster,
        backdrop: backdrop,
        overview: overview.isNotEmpty ? overview : item.overview,
        year: item.year.isNotEmpty ? item.year : (yearMatch?.group(1) ?? ''),
        genre: realGenres.isNotEmpty
            ? realGenres.join(' · ')
            : (item.genre.isNotEmpty
                ? item.genre
                : (effectiveKind == 'anime'
                    ? 'Anime · Latino / Sub'
                    : 'Serie · Latino / Sub')),
        rating: item.rating,
        isSeries: true,
        isAnime: item.isAnime || effectiveKind == 'anime',
        slug: slug,
        provider: 'serieskao',
        quality: 'HD',
        episodes: episodes,
        seasonCount: seasonsCount > 0 ? seasonsCount : item.seasonCount,
        episodeCount: episodes.length,
        kidsAllowed: realGenres.isNotEmpty
            ? !ProfileService.isExplicitAdult(
                item.copyWith(genre: realGenres.join(' · ')),
              )
            : null,
      );
      _detailCache[cacheKey] = enriched;
      return enriched;
    } catch (e) {
      debugPrint('[SeriesKao] Detail err ($slug): $e');
      return null;
    }
  }

  /// Carga todas las temporadas y episodios de una serie o anime de SeriesKao.
  Future<List<VodEpisode>> fetchSeriesEpisodes(VodItem item) async {
    final slug = _cleanSlug(item);
    if (slug.isEmpty) return [];
    final kind = item.isAnime ? 'anime' : 'serie';
    final cacheKey = '$kind/$slug';
    if (_episodeCache.containsKey(cacheKey)) return _episodeCache[cacheKey]!;
    if (_episodeCache.containsKey(slug)) return _episodeCache[slug]!;

    final detail = await fetchDetail(item);
    return detail?.episodes ?? [];
  }

  @visibleForTesting
  static List<VodEpisode> parseEpisodesFromHtml(
    String html, {
    required String slug,
  }) {
    final episodes = <VodEpisode>[];
    final anchorRe = RegExp(
      r'''<a\b([^>]*)>(.*?)</a>''',
      dotAll: true,
      caseSensitive: false,
    );
    final seasonAttrRe = RegExp(r'''data-season\s*=\s*["'](\d+)["']''');
    final episodeAttrRe = RegExp(r'''data-episode\s*=\s*["'](\d+)["']''');

    for (final m in anchorRe.allMatches(html)) {
      final attrs = m.group(1) ?? '';
      if (!attrs.contains('data-season') || !attrs.contains('data-episode')) {
        continue;
      }
      final sMatch = seasonAttrRe.firstMatch(attrs);
      final eMatch = episodeAttrRe.firstMatch(attrs);
      if (sMatch == null || eMatch == null) continue;
      final sNum = VodEpisode.parseStrictInt(sMatch.group(1));
      final eNum = VodEpisode.parseStrictInt(eMatch.group(1));
      if (sNum == null || sNum <= 0 || eNum == null || eNum <= 0) continue;

      final inner = m.group(2) ?? '';
      final titleMatch = RegExp(
        r'''episode-item__title[^>]*>([^<]+)<''',
      ).firstMatch(inner);
      final rawEpTitle = _decodeHtmlEntities(
        (titleMatch?.group(1) ?? 'Episodio $eNum').trim(),
      );
      final epTitle = VodEpisode.sanitizeEpisodeTitle(rawEpTitle, eNum);

      episodes.add(VodEpisode(
        id: 'sk_ep_${slug}_${sNum}x$eNum',
        title: epTitle.isNotEmpty ? epTitle : 'Episodio $eNum',
        episodeNumber: eNum,
        seasonNumber: sNum,
        // SeriesKao no publica duración por capítulo: se deja vacía para que la
        // UI muestre la insignia de calidad (y el completado cruzado la rellene
        // si el proveedor alterno sí la trae).
        duration: '',
        slug: '$slug/$sNum/$eNum',
        provider: 'serieskao',
      ));
    }

    return VodEpisode.normalizeList(episodes);
  }

  /// Resuelve fuentes HD verificadas por bytes reales para un episodio específico
  /// de SeriesKao usando la API JSON `/api/episodio/serie/<slug>/<S>/<E>` y
  /// descifrado AES-256-CBC nativo de Embed69.
  Future<List<StreamSource>> resolveEpisodeSources(
    VodItem item,
    VodEpisode episode, {
    void Function(String status)? onStatus,
    String? preferredAudioLang,
  }) async {
    if (baseUrl.isEmpty) return [];
    final slug = _cleanSlug(item);
    if (slug.isEmpty) return [];

    final desired = AudioLanguagePriority.resolveDesiredAudioLang(
      activeSessionLang: preferredAudioLang,
    );
    final kind = item.isAnime ? 'anime' : 'serie';
    final cacheKey =
        '${kind}_${slug}_${episode.seasonNumber}x${episode.episodeNumber}_$desired';
    final cached = _streamCache[cacheKey];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      onStatus?.call('Preparando reproducción...');
      return AudioLanguagePriority.prioritizeSources(
        cached.sources,
        desiredLang: desired,
      );
    }

    try {
      onStatus?.call(
        'Buscando servidores (T${episode.seasonNumber}·E${episode.episodeNumber})...',
      );
      final apiUrl =
          '$baseUrl/api/episodio/$kind/${Uri.encodeComponent(slug)}/${episode.seasonNumber}/${episode.episodeNumber}';
      final referer = '$baseUrl/$kind/$slug';
      final apiRes = await SharedHttpPool.scrapers.client.get(
        Uri.parse(apiUrl),
        headers: {
          ..._headers,
          'Accept': 'application/json',
          'Referer': referer,
        },
      ).timeout(const Duration(seconds: 9));
      if (apiRes.statusCode != 200) return [];

      final decoded = jsonDecode(apiRes.body);
      if (decoded is! Map) return [];
      final epHtml = (decoded['html'] ?? '').toString();
      if (epHtml.isEmpty) return [];

      final vidUrlMatch = RegExp(r'''data-url=["\'](/vidurl/[^"\']+)["\']''')
          .firstMatch(epHtml);
      if (vidUrlMatch == null) return [];

      final vidUrl = '$baseUrl${vidUrlMatch.group(1)!}';
      onStatus?.call('Preparando señal HD...');
      final vidRes = await SharedHttpPool.scrapers.client.get(
        Uri.parse(vidUrl),
        headers: {
          ..._headers,
          'Referer': referer,
        },
      ).timeout(const Duration(seconds: 9));
      if (vidRes.statusCode != 200) return [];

      final embeds = extractDecryptedEmbeds(vidRes.body);
      if (embeds.isEmpty) return [];

      // Agrupar estrictamente por idioma (p. ej. LAT primero -> ESP -> SUB)
      // para que un servidor en inglés/subtitulado JAMÁS compita en el mismo
      // lote ni le gane por velocidad a uno en Latino.
      final languageTiers = groupEmbedsByLanguageTier(
        embeds,
        desiredLang: desired,
      );

      final cp = CuevanaPoseidonService();
      final verifiedScored =
          <({StreamSource source, double score, int langRank})>[];
      final timeoutFallbacks = <StreamSource>[];
      final seenUrls = <String>{};

      // Carrera en lotes paralelos de 3 hosts DENTRO del mismo idioma con
      // sonda real de velocidad (48 KB). Solo baja al siguiente idioma si el
      // idioma preferido no entregó ningún servidor sano.
      const batchSize = 3;
      for (final tier in languageTiers) {
        if (verifiedScored.isNotEmpty) break;
        for (var i = 0;
            i < tier.length && verifiedScored.isEmpty;
            i += batchSize) {
          final batch = tier.skip(i).take(batchSize).toList();
          onStatus?.call(
            'Verificando servidor (${batch.first.langLabel})...',
          );

          final probeScores = <String, double>{};
          final batchResults =
              await CuevanaPoseidonService.collectBatchWithFastWin(
            batch.map((e) async {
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
                return (null as StreamSource?, StreamValidationStatus.invalid);
              }
              List<StreamSource> extracted = const [];
              if (e.server == 'vidhide') {
                extracted = await cp.extractVidHideCandidates(
                  e.url,
                  label: 'HD · ${e.langLabel}',
                );
              } else if (e.server == 'streamwish') {
                extracted = await cp.extractStreamWishCandidates(
                  e.url,
                  label: 'HD · ${e.langLabel}',
                );
              } else if (e.server == 'vidara') {
                final s = await cp.extractVidara(
                  e.url,
                  label: 'HD · ${e.langLabel}',
                );
                if (s != null) extracted = [s];
              } else if (e.server == 'voe') {
                final voeStream = await PelisflixService().decryptVoe(
                  e.url,
                  referer: referer,
                );
                if (voeStream != null && voeStream.isNotEmpty) {
                  extracted = [
                    StreamSource(
                      url: voeStream,
                      quality: 'HD · ${e.langLabel}',
                      server: 'voe',
                      headers: const {
                        'User-Agent': StreamValidator.defaultUserAgent,
                      },
                    ),
                  ];
                }
              }
              if (extracted.isEmpty) {
                sw.stop();
                InutixTvResolverTelemetryService.instance.recordOutcome(
                  profileKey: telKey,
                  ok: false,
                  latencyMs: sw.elapsedMilliseconds,
                  errorCode: 'parse_empty',
                );
                return (null as StreamSource?, StreamValidationStatus.invalid);
              }

              StreamSource? timedOutCandidate;
              for (final src in extracted) {
                final probe = await StreamValidator.probeUrl(
                  src.url,
                  headers: src.headers,
                  timeout: const Duration(seconds: 5),
                  server: src.server,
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
                      provider: 'serieskao',
                      embedHost: e.server,
                      embedUrl: e.url,
                      lang: AudioLanguagePriority.normalizeLanguage(e.langLabel),
                      qualityLabel: 'HD',
                    ),
                  );
                  probeScores[src.url] = StreamHostHealth.instance.scoreFor(
                    url: src.url,
                    server: src.server,
                    probeBytesPerSec: probe.bytesPerSec,
                    latencyMs: probe.latencyMs,
                  );
                  return (src, probe.status);
                }
                if (probe.status == StreamValidationStatus.timeout &&
                    timedOutCandidate == null) {
                  timedOutCandidate = src;
                }
              }
              sw.stop();
              InutixTvResolverTelemetryService.instance.recordOutcome(
                profileKey: telKey,
                ok: false,
                latencyMs: sw.elapsedMilliseconds,
                errorCode: timedOutCandidate != null ? 'timeout' : 'probe_invalid',
              );
              if (timedOutCandidate != null) {
                return (timedOutCandidate, StreamValidationStatus.timeout);
              }
              return (null as StreamSource?, StreamValidationStatus.invalid);
            }).toList(growable: false),
            graceWindow: const Duration(milliseconds: 900),
          );

          for (final (s, status) in batchResults) {
            if (s == null || !seenUrls.add(s.url)) continue;
            if (status == StreamValidationStatus.valid) {
              verifiedScored.add((
                source: s,
                score: probeScores[s.url] ??
                    StreamHostHealth.instance.scoreFor(
                      url: s.url,
                      server: s.server,
                    ),
                langRank: AudioLanguagePriority.rankForLabel(
                  s.quality,
                  desiredLang: desired,
                ),
              ));
            } else if (status == StreamValidationStatus.timeout) {
              timeoutFallbacks.add(s);
            }
          }
        }
      }

      verifiedScored.sort((a, b) {
        if (a.langRank != b.langRank) return a.langRank.compareTo(b.langRank);
        return b.score.compareTo(a.score);
      });
      final verified = verifiedScored.map((e) => e.source).toList();
      // Nunca devolver únicamente URLs que ya dieron timeout en la sonda:
      // devolver lista vacía permite que VodCatalogService haga failover
      // inmediato a un proveedor sano (p. ej. JKAnime / PoseidonHD2 / TioAnime)
      // en lugar de congelar el reproductor contra un host caído.
      if (verified.isEmpty) {
        return [];
      }

      final orderedFallbacks = AudioLanguagePriority.prioritizeSources(
        timeoutFallbacks,
        desiredLang: desired,
      );

      final resolved = <StreamSource>[
        ...verified,
        if (verified.length < 2) ...orderedFallbacks,
      ];

      _streamCache[cacheKey] = _CachedSkStreams(
        resolved,
        DateTime.now().add(const Duration(hours: 2)),
      );
      return resolved;
    } catch (e) {
      debugPrint('[SeriesKao] resolveEpisode err ($slug): $e');
      return [];
    }
  }

  /// Respaldo cross-provider por título + temporada + episodio (usado cuando
  /// otro proveedor como PoseidonHD2 o JKAnime falla en un capítulo).
  Future<List<StreamSource>> resolveByTitleAndEpisode(
    String title,
    int seasonNumber,
    int episodeNumber, {
    void Function(String status)? onStatus,
    String? preferredAudioLang,
    bool isAnime = false,
  }) async {
    onStatus
        ?.call('Buscando servidor alterno (T$seasonNumber·E$episodeNumber)...');
    var hits = isAnime ? await searchAnimes(title) : await searchSeries(title);
    if (hits.isEmpty && isAnime) {
      hits = await searchSeries(title);
    }
    if (hits.isEmpty) return [];

    final targetNorm = StreamValidator.normalizeTitle(title);
    VodItem? match;
    for (final h in hits) {
      if (StreamValidator.normalizeTitle(h.title) == targetNorm) {
        match = h;
        break;
      }
    }
    if (match == null) {
      for (final h in hits) {
        final nt = StreamValidator.normalizeTitle(h.title);
        if (nt.isNotEmpty &&
            targetNorm.isNotEmpty &&
            (nt.contains(targetNorm) || targetNorm.contains(nt))) {
          match = h;
          break;
        }
      }
    }
    if (match == null) return [];

    return resolveEpisodeSources(
      match,
      VodEpisode(
        id: 'sk_fb_${match.slug}_${seasonNumber}x$episodeNumber',
        title: 'Episodio $episodeNumber',
        episodeNumber: episodeNumber,
        seasonNumber: seasonNumber,
        provider: 'serieskao',
      ),
      onStatus: onStatus,
      preferredAudioLang: preferredAudioLang,
    );
  }

  /// Extrae y descifra los enlaces `dataLink` de una página `/vidurl/...` usando
  /// `SHA-256(LINK_CHALLENGE + LINK_SALT)` + AES-256-CBC (PKCS7) puro en Dart.
  @visibleForTesting
  static List<DecryptedEmbed> extractDecryptedEmbeds(String html) {
    final challenge = RegExp(r"""LINK_CHALLENGE\s*=\s*['"]([^'"]+)['"]""")
        .firstMatch(html)
        ?.group(1);
    final salt = RegExp(r"""LINK_SALT\s*=\s*['"]([^'"]+)['"]""")
        .firstMatch(html)
        ?.group(1);
    final dataLinkMatch = RegExp(
      r'let\s+dataLink\s*=\s*(\[.*?\]);',
      dotAll: true,
    ).firstMatch(html);

    if (challenge == null || salt == null || dataLinkMatch == null) {
      return [];
    }

    final keyBytes = Uint8List.fromList(
      crypto.sha256.convert(utf8.encode('$challenge$salt')).bytes,
    );

    dynamic rawList;
    try {
      rawList = jsonDecode(dataLinkMatch.group(1)!);
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'scraper_serieskao',
        e,
        context: 'decodeDataLink',
      );
      return [];
    }
    if (rawList is! List) return [];

    final out = <DecryptedEmbed>[];
    for (final grp in rawList) {
      if (grp is! Map) continue;
      final lang = (grp['video_language'] ?? 'LAT').toString().toUpperCase();
      final embeds = grp['sortedEmbeds'];
      if (embeds is! List) continue;

      for (final e in embeds) {
        if (e is! Map) continue;
        final server = (e['servername'] ?? '').toString().toLowerCase().trim();
        if (server != 'vidhide' &&
            server != 'streamwish' &&
            server != 'vidara' &&
            server != 'voe') {
          continue;
        }
        final encrypted = (e['link'] ?? '').toString().trim();
        if (encrypted.isEmpty) continue;

        final plain = decryptAes256Cbc(encrypted, keyBytes);
        if (plain != null) {
          final cleanUrl = plain.replaceAll('`', '').trim();
          if (cleanUrl.startsWith('http')) {
            out.add(DecryptedEmbed(
              language: lang,
              server: server,
              url: cleanUrl,
            ));
          }
        }
      }
    }
    return out;
  }

  /// Descifra Base64 (`[16B IV][ciphertext]`) con AES-256-CBC + PKCS7.
  @visibleForTesting
  static String? decryptAes256Cbc(String encryptedBase64, Uint8List key32) {
    try {
      final raw = base64.decode(encryptedBase64);
      if (raw.length <= 16) return null;
      final iv = Uint8List.fromList(raw.sublist(0, 16));
      final ct = Uint8List.fromList(raw.sublist(16));
      if (ct.isEmpty || ct.length % 16 != 0) return null;

      final cipher = pc.PaddedBlockCipherImpl(
        pc.PKCS7Padding(),
        pc.CBCBlockCipher(pc.AESEngine()),
      );
      cipher.init(
        false,
        pc.PaddedBlockCipherParameters<pc.ParametersWithIV<pc.KeyParameter>,
            Null>(
          pc.ParametersWithIV<pc.KeyParameter>(
            pc.KeyParameter(Uint8List.fromList(key32.sublist(0, 32))),
            iv,
          ),
          null,
        ),
      );
      final decrypted = cipher.process(ct);
      return utf8.decode(decrypted, allowMalformed: true);
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'scraper_serieskao',
        e,
        context: 'decryptAes256Cbc',
      );
      return null;
    }
  }

  /// Agrupa los embeds en niveles estrictos por idioma (sin mezclar nunca
  /// Latino y Subtitulado en el mismo lote de carrera).
  @visibleForTesting
  static List<List<DecryptedEmbed>> groupEmbedsByLanguageTier(
    List<DecryptedEmbed> embeds, {
    String? desiredLang,
  }) {
    final order = AudioLanguagePriority.languageTierOrder(
      desiredLang: desiredLang,
    );
    final buckets = <String, List<DecryptedEmbed>>{
      for (final lang in order) lang: <DecryptedEmbed>[],
      '': <DecryptedEmbed>[],
    };

    for (final e in embeds) {
      final norm = AudioLanguagePriority.normalizeLanguage(e.language);
      (buckets[norm] ?? buckets['']!).add(e);
    }

    int compareHost(DecryptedEmbed a, DecryptedEmbed b) {
      final pa = StreamHostHealth.instance.hostOrderPenalty(a.server);
      final pb = StreamHostHealth.instance.hostOrderPenalty(b.server);
      if (pa != pb) return pa.compareTo(pb);
      return _hostPriority(a.server).compareTo(_hostPriority(b.server));
    }

    final result = <List<DecryptedEmbed>>[];
    for (final key in [...order, '']) {
      final list = buckets[key]!;
      if (list.isEmpty) continue;
      list.sort(compareHost);
      result.add(list);
    }
    return result;
  }

  static int _hostPriority(String host) => switch (host) {
        'vidhide' => 0,
        'streamwish' => 1,
        'voe' => 2,
        'vidara' => 3,
        _ => 4,
      };

  static String _cleanSlug(VodItem item) {
    if (item.slug.isNotEmpty) {
      return item.slug.replaceFirst(RegExp(r'^/?(?:serie|anime)/'), '').trim();
    }
    return item.id.replaceFirst('sk_s_', '').replaceFirst('sk_a_', '').trim();
  }

  static String _decodeHtmlEntities(String input) {
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#039;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ');
  }
}

class DecryptedEmbed {
  final String language;
  final String server;
  final String url;

  const DecryptedEmbed({
    required this.language,
    required this.server,
    required this.url,
  });

  String get langLabel =>
      switch (AudioLanguagePriority.normalizeLanguage(language)) {
        'latino' => 'Latino',
        'espanol' => 'Español',
        'sub' => 'Subtitulado',
        _ => language,
      };
}

class _CachedSkStreams {
  final List<StreamSource> sources;
  final DateTime expiresAt;
  const _CachedSkStreams(this.sources, this.expiresAt);
}
