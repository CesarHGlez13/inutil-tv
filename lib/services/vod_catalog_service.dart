import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';
import 'audio_language_priority.dart';
import 'ai_microdrama_service.dart';
import 'cuevana_poseidon_service.dart';
import 'error_telemetry_service.dart';
import 'franchise_continuity_service.dart';
import 'inutix_lab_service.dart';
import 'inutix_tv_catalog_cache_client.dart';
import 'inutix_tv_resolver_telemetry_service.dart';
import 'profile_service.dart';
import 'provider_circuit_breaker.dart';
import 'jkanime_service.dart';
import 'network_config_service.dart';
import 'pelisflix_service.dart';
import 'remote_catalog_service.dart';
import 'remote_providers_config.dart';
import 'series_health_service.dart';
import 'serieskao_service.dart';
import 'stream_validator.dart';
import 'tmdb_enrichment_service.dart';
import 'tioanime_service.dart';
import 'vod_resolution_cache_service.dart';

part 'vod_catalog_search_part.dart';

({List<VodItem> movies, List<VodItem> series}) _parseMasterVodInIsolate(
  String jsonStr,
) {
  final list = json.decode(jsonStr) as List;
  final movies = <VodItem>[];
  final series = <VodItem>[];
  for (final item in list) {
    final vod = VodItem.fromJson(item as Map<String, dynamic>);
    if (vod.isSeries) {
      series.add(vod);
    } else {
      movies.add(vod);
    }
  }
  return (movies: movies, series: series);
}

/// Servicio maestro multi-proveedor VOD para InútilTV v3.1.
///
/// Arquitectura anti-caídas de múltiples proveedores:
/// - **Series (Primario + Respaldo cruzado por episodio):**
///   [SeriesKaoService] (`/series/populares` + `/series` + Embed69 AES-256-CBC
///   con 100% disponibilidad multi-episodio) <-> [CuevanaPoseidonService]
///   (`poseidonhd2.co` + `cuevana3.eu`) <-> [PelisflixService].
///   Filtrado y priorización inteligente vía [SeriesHealthService].
/// - **Películas (Primario + Respaldo):** [CuevanaPoseidonService] (metadatos
///   TMDB HD) <-> [PelisflixService] + Clásicos permanentes (`vod_master.json`).
/// - **Anime (Primario + Respaldo):** [JkAnimeService] (portadas HD + búsqueda
///   sin tildes + paginación de +1,000 episodios) <-> [TioAnimeService].
class VodCatalogService {
  static final VodCatalogService _instance = VodCatalogService._internal();
  factory VodCatalogService() => _instance;
  VodCatalogService._internal() {
    NetworkConfigService.instance.registerIpCacheInvalidator(
      'vod_catalog_resolutions',
      clearResolutionCaches,
    );
  }

  final _serieskao = SeriesKaoService();
  final _poseidon = CuevanaPoseidonService();
  final _pelisflix = PelisflixService();
  final _jkanime = JkAnimeService();
  final _tioanime = TioAnimeService();
  final _health = SeriesHealthService.instance;

  bool _initialized = false;
  Future<void>? _initFuture;
  List<VodItem> _masterMovies = [];
  List<VodItem> _masterSeries = [];

  final Map<String, List<VodItem>> _moviePageCache = {};
  final Map<String, List<VodItem>> _seriesPageCache = {};
  final Map<String, List<VodItem>> _animePageCache = {};

  /// Still TMDB real por título y capítulo (`"<T>x<E>" -> url w300`), tomado del
  /// proveedor alterno que sí publica imagen por episodio. Evita recuadros
  /// negros en fichas de Series/Anime cuyos episodios llegan sin miniatura.
  final Map<String, Map<String, String>> _stillsByTitle = {};

  Future<void>? _respaldosFuture;
  List<VodItem> _copiaMovies = [];
  List<VodItem> _copiaSeries = [];
  List<VodItem> _copiaAnime = [];
  final Set<String> _copiaGuardada = {};
  String? _copiaDirParaPruebas;

  /// Ultima pagina de catalogo que se pidio y termino con un problema de
  /// red (a diferencia de «no habia nada»). Las pestañas lo usan para
  /// explicar que paso en vez de mostrar una pantalla vacia.
  bool ultimoErrorDeRed = false;

  /// Carpeta alternativa para la copia local en las pruebas unitarias.
  @visibleForTesting
  set copiaDirParaPruebas(String dir) => _copiaDirParaPruebas = dir;

  /// Vaciar caches tambien descarta la copia en memoria para que un
  /// «Reintentar» vuelva a la red de verdad.
  void _limpiarCaches() {
    _moviePageCache.clear();
    _seriesPageCache.clear();
    _animePageCache.clear();
    _copiaMovies = [];
    _copiaSeries = [];
    _copiaAnime = [];
    _copiaGuardada.clear();
    _vistosAgrupados.clear();
    _stillsByTitle.clear();
    FranchiseContinuityService.instance.clearCache();
    _respaldosFuture = null;
  }

  List<VodItem> get _masterAnime =>
      [..._masterMovies, ..._masterSeries].where((i) => i.isAnime).toList();

  List<VodItem> get classicMovies => List.unmodifiable(_masterMovies);

  /// Snapshot ligero en memoria de todo el catálogo VOD ya cargado (páginas
  /// vistas, respaldos locales y catálogo maestro) para búsqueda difusa en 0 ms.
  List<VodItem> get cachedAllVod {
    final out = <VodItem>[];
    for (final list in _moviePageCache.values) {
      out.addAll(list);
    }
    for (final list in _seriesPageCache.values) {
      out.addAll(list);
    }
    for (final list in _animePageCache.values) {
      out.addAll(list);
    }
    out.addAll(_copiaMovies);
    out.addAll(_copiaSeries);
    out.addAll(_copiaAnime);
    out.addAll(_masterMovies);
    out.addAll(_masterSeries);
    return out;
  }

  Future<void> initialize() {
    if (_initialized) return Future.value();
    return _initFuture ??= _initializeInternal();
  }

  Future<void> _initializeInternal() async {
    try {
      await _cargarRespaldos();
      await Future.wait([
        getMovies(page: 1),
        getSeries(page: 1),
        getAnime(page: 1),
      ]);
      _initialized = true;
    } catch (e) {
      debugPrint('[VodCatalogService] Init error: $e');
      _initFuture = null;
    }
  }

  /// Trae el catalogo empaquetado en la app y la ultima copia buena que se
  /// vio en este telefono. Nunca lanza: si algo falla deja los respaldos
  /// vacios y la pestaña mostrara el estado de red.
  Future<void> _cargarRespaldos() => _respaldosFuture ??= () async {
        try {
          await _health.load();
        } catch (e) {
          debugPrint('[VodCatalogService] salud de series no cargada: $e');
        }
        try {
          final jsonStr = await rootBundle.loadString('assets/vod_master.json');
          final parsed = await compute(_parseMasterVodInIsolate, jsonStr);
          _masterMovies = parsed.movies;
          _masterSeries = parsed.series;
        } catch (e) {
          debugPrint('[VodCatalogService] Error cargando vod_master.json: $e');
        }
        await _leerCopiaLocal();
      }();

  Future<String> _rutaCopia() async {
    final dir =
        _copiaDirParaPruebas ?? (await getApplicationSupportDirectory()).path;
    return '$dir/inutiltv_catalogo_copia.json';
  }

  /// Lee la copia buena guardada en el telefono (si existe y es legible).
  Future<void> _leerCopiaLocal() async {
    try {
      final archivo = File(await _rutaCopia());
      if (!await archivo.exists()) return;
      final j =
          jsonDecode(await archivo.readAsString()) as Map<String, dynamic>;
      List<VodItem> lee(String clave) => ((j[clave] as List?) ?? const [])
          .map((e) => VodItem.fromJson(e as Map<String, dynamic>))
          .toList();
      _copiaMovies = lee('peliculas');
      _copiaSeries = lee('series');
      _copiaAnime = lee('anime');
    } catch (e) {
      debugPrint('[VodCatalogService] copia local ilegible: $e');
    }
  }

  /// Guarda la primera pagina que SÍ vino de la red, una sola vez por
  /// lista y por arrancada, para poder mostrarla cuando la red falle.
  void _guardarCopia(String clave, List<VodItem> items) {
    if (items.isEmpty || _copiaGuardada.contains(clave)) return;
    _copiaGuardada.add(clave);
    if (clave == 'peliculas') _copiaMovies = items;
    if (clave == 'series') _copiaSeries = items;
    if (clave == 'anime') _copiaAnime = items;
    unawaited(_escribirCopia());
  }

  Future<void> _escribirCopia() async {
    try {
      final archivo = File(await _rutaCopia());
      if (!await archivo.parent.exists()) {
        await archivo.parent.create(recursive: true);
      }
      await archivo.writeAsString(jsonEncode({
        'guardadoEl': DateTime.now().toIso8601String(),
        'peliculas': _copiaMovies.map((e) => e.toJson()).toList(),
        'series': _copiaSeries.map((e) => e.toJson()).toList(),
        'anime': _copiaAnime.map((e) => e.toJson()).toList(),
      }));
    } catch (e) {
      debugPrint('[VodCatalogService] no se pudo guardar la copia: $e');
    }
  }

  void clearPageCaches() => _limpiarCaches();

  /// Carga películas con paginación infinita y filtro por género.
  ///
  /// Orden de respaldo: Poseidon/Cuevana → PelisFlix → última copia buena
  /// vista en este teléfono → catálogo empaquetado. Así la pestaña nunca
  /// queda vacía por culpa de una red que no deja salir.
  Future<List<VodItem>> getMovies({int page = 1, String? genre}) async {
    await _cargarRespaldos();
    final cacheKey = '$page-${genre ?? "all"}';
    if (_moviePageCache.containsKey(cacheKey)) {
      return _moviePageCache[cacheKey]!;
    }
    final Future<TvVerifiedSectionSnapshot?>? verifiedFuture =
        (page == 1 && (genre == null || genre.isEmpty))
            ? InutixTvCatalogCacheClient.instance
                .lookupVerifiedSection('movies')
            : null;

    if (genre == 'clasicos') {
      const pageSize = 24;
      final start = (page - 1) * pageSize;
      final slice = (start < _masterMovies.length)
          ? _masterMovies.skip(start).take(pageSize).toList()
          : <VodItem>[];
      if (slice.isNotEmpty) _moviePageCache[cacheKey] = slice;
      return slice;
    }

    var falloDeRed = false;
    List<VodItem> primary = [];
    final cb = ProviderCircuitBreaker.instance;
    final tel = InutixTvResolverTelemetryService.instance;
    final activeMovieProviders =
        RemoteProvidersConfig.instance.effectiveProvidersFor('movies');

    for (final provider in activeMovieProviders) {
      if (primary.isNotEmpty) break;
      if (provider == 'pelisflix' && genre == 'tendencias') continue;
      if (provider != 'poseidon' && provider != 'pelisflix') continue;

      if (!cb.allowRequest(provider)) {
        falloDeRed = true;
        tel.recordOutcome(
          profileKey: 'vod:$provider',
          ok: false,
          errorCode: 'circuit_open',
        );
        continue;
      }

      final sw = Stopwatch()..start();
      try {
        primary = provider == 'poseidon'
            ? await _poseidon.fetchMovies(page: page, genre: genre)
            : await _pelisflix.fetchMovies(page: page, genre: genre);
        sw.stop();
        if (primary.isNotEmpty) {
          cb.recordSuccess(provider);
          tel.recordOutcome(
            profileKey: 'vod:$provider',
            ok: true,
            latencyMs: sw.elapsedMilliseconds,
          );
        } else {
          tel.recordOutcome(
            profileKey: 'vod:$provider',
            ok: false,
            latencyMs: sw.elapsedMilliseconds,
            errorCode: 'parse_empty',
          );
        }
      } catch (e) {
        sw.stop();
        falloDeRed = true;
        cb.recordFailure(
          provider,
          e,
          context: '$provider.fetchMovies(p=$page,g=${genre ?? "all"})',
        );
        tel.recordOutcome(
          profileKey: 'vod:$provider',
          ok: false,
          latencyMs: sw.elapsedMilliseconds,
          errorCode: InutixTvResolverTelemetryService.classifyError(e),
        );
      }
    }

    List<VodItem> combined = [...primary];
    if (combined.isEmpty && page == 1 && _copiaMovies.isNotEmpty) {
      combined = List.of(_copiaMovies);
    }
    if (combined.isEmpty) {
      var pool = _masterMovies;
      if (genre != null && genre.isNotEmpty && genre != 'all') {
        final gLower = genre.toLowerCase();
        final filtrado = _masterMovies
            .where((m) =>
                m.genre.toLowerCase().contains(gLower) ||
                m.overview.toLowerCase().contains(gLower))
            .toList();
        // Si la categoría no existe en el catálogo empaquetado se muestra el
        // completo: una pestaña vacía confunde más que un género aproximado.
        pool = filtrado.isNotEmpty ? filtrado : _masterMovies;
      }
      const pageSize = 20;
      final start = (page - 1) * pageSize;
      if (start < pool.length) {
        combined = pool.skip(start).take(pageSize).toList();
      }
    }

    if (verifiedFuture != null) {
      await verifiedFuture.catchError((_) => null);
    }
    var unique = _health.filterAndRankItems(_dedupeByTitle(combined));
    if (page == 1 && (genre == null || genre.isEmpty)) {
      unique = InutixTvCatalogCacheClient.instance.prioritizeVerified(
        unique,
        section: 'movies',
      );
    }
    // La bandera honesta es «la red no trajo títulos», aunque un respaldo
    // local haya llenado la pestaña: así el aviso nunca miente.
    ultimoErrorDeRed = primary.isEmpty;
    if (unique.isEmpty) return unique; // vacío: el próximo toque reintentará
    if (page == 1 && !falloDeRed && primary.isNotEmpty) {
      _guardarCopia('peliculas', primary);
    }
    _moviePageCache[cacheKey] = unique;
    return unique;
  }

  /// Carga series verificadas con paginación infinita y categorías:
  /// - `populares` (por defecto): SeriesKao populares (Breaking Bad, TWD, Dexter,
  ///   Rick y Morty, Los Simpson, etc. — 100% multi-episodio verificado).
  /// - `recientes`: SeriesKao últimos capítulos agregados.
  /// - `estrenos`: PoseidonHD2 / Cuevana3 (con respaldo a SeriesKao y PelisFlix).
  Future<List<VodItem>> getSeries({
    int page = 1,
    String category = 'populares',
  }) async {
    await _cargarRespaldos();
    final cacheKey = '$page-$category';
    if (_seriesPageCache.containsKey(cacheKey)) {
      return _seriesPageCache[cacheKey]!;
    }
    final Future<TvVerifiedSectionSnapshot?>? verifiedFuture =
        (page == 1 && (category == 'populares' || category == 'para_ti'))
            ? InutixTvCatalogCacheClient.instance
                .lookupVerifiedSection('series')
            : null;

    var falloDeRed = false;
    List<VodItem> primary = [];
    if (category.startsWith('gen:')) {
      // Categorías de género de SeriesKao (slugs medidos en vivo: 200 OK,
      // 24 tarjetas/pág en todas las que expone la app).
      try {
        primary = await _serieskao.fetchGenreSeries(category.substring(4),
            page: page);
      } catch (e) {
        ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
            context: 'serieskao.genre($category,p=$page)');
      }
    } else if (category == 'tendencias') {
      try {
        primary =
            await _poseidon.fetchSeries(page: page, section: 'tendencias');
      } catch (e) {
        ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
            context: 'poseidon.series(tendencias,p=$page)');
      }
      if (primary.isEmpty) {
        try {
          primary = await _serieskao.fetchPopularSeries(page: page);
        } catch (e) {
          ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
              context: 'serieskao.popular(fallback,p=$page)');
        }
      }
    } else if (category == 'estrenos') {
      try {
        primary = await _poseidon.fetchSeries(page: page, section: 'estrenos');
      } catch (e) {
        ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
            context: 'poseidon.series(estrenos,p=$page)');
      }
      if (primary.isEmpty) {
        try {
          primary = await _poseidon.fetchSeries(page: page);
        } catch (e) {
          ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
              context: 'poseidon.series(default,p=$page)');
        }
      }
      if (primary.isEmpty) {
        try {
          primary = await _serieskao.fetchLatestSeries(page: page);
        } catch (e) {
          ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
              context: 'serieskao.latest(fallback,p=$page)');
        }
      }
    } else if (category == 'recientes') {
      try {
        primary = await _serieskao.fetchLatestSeries(page: page);
      } catch (e) {
        ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
            context: 'serieskao.latest(p=$page)');
      }
      if (primary.isEmpty) {
        try {
          primary = await _poseidon.fetchSeries(page: page);
        } catch (e) {
          ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
              context: 'poseidon.series(recientes,p=$page)');
        }
      }
    } else {
      // 'populares': catálogo más sólido con todos los capítulos vivos
      try {
        primary = await _serieskao.fetchPopularSeries(page: page);
      } catch (e) {
        ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
            context: 'serieskao.popular(p=$page)');
      }
      if (primary.isEmpty) {
        try {
          primary = await _poseidon.fetchSeries(page: page);
        } catch (e) {
          ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
              context: 'poseidon.series(populares,p=$page)');
        }
      }
    }

    if (primary.isEmpty && (!category.startsWith('gen:') || page == 1)) {
      try {
        primary = await _pelisflix.fetchSeries(page: page);
      } catch (e) {
        falloDeRed = true;
        ErrorTelemetryService.instance.recordNonFatal('vod_catalog', e,
            context: 'pelisflix.series(p=$page)');
      }
    }

    // Respaldos locales: primero la última copia buena vista en el teléfono
    // (trae portadas reales y ya cacheadas) y al final el empaquetado.
    final masterSlice = primary.isEmpty && page == 1
        ? (_copiaSeries.isNotEmpty ? _copiaSeries : _masterSeries)
        : <VodItem>[];
    final deduped = _dedupeGroupedByShow([...primary, ...masterSlice],
        reset: page == 1, stream: 'series');
    if (verifiedFuture != null) {
      await verifiedFuture.catchError((_) => null);
    }
    var healthy = _health.filterAndRankSeries(deduped);
    if (page == 1 && (category == 'populares' || category == 'para_ti')) {
      healthy = InutixTvCatalogCacheClient.instance.prioritizeVerified(
        healthy,
        section: 'series',
      );
    }
    ultimoErrorDeRed = primary.isEmpty;
    if (healthy.isEmpty) return healthy; // vacío: se reintenta al tocar
    if (page == 1 && !falloDeRed && primary.isNotEmpty) {
      _guardarCopia('series', primary);
    }
    _seriesPageCache[cacheKey] = healthy;
    return healthy;
  }

  /// Carga animes con paginación infinita y filtro por género desde JKAnime
  /// (portadas HD), con respaldo en la última copia buena y en el catálogo
  /// empaquetado: antes, si jkanime no respondía, la pestaña quedaba en cero.
  Future<List<VodItem>> getAnime({int page = 1, String? genre}) async {
    await _cargarRespaldos();
    final key = '$page-${genre ?? "all"}';
    if (_animePageCache.containsKey(key)) {
      return _animePageCache[key]!;
    }
    final isMainAnimeRail =
        page == 1 && (genre == null || genre.isEmpty || genre == 'estado:emision');
    final Future<TvVerifiedSectionSnapshot?>? verifiedFuture = isMainAnimeRail
        ? InutixTvCatalogCacheClient.instance.lookupVerifiedSection('anime')
        : null;

    var falloDeRed = false;
    List<VodItem> list = [];
    try {
      if (genre == 'sk:populares') {
        list = await _serieskao.fetchPopularAnimes(page: page);
      } else if (genre == 'sk:recientes') {
        list = await _serieskao.fetchLatestAnimes(page: page);
      } else if (genre == 'tio:populares') {
        list = await _tioanime.fetchDirectory(page: page);
      } else {
        // Sin filtro explícito (ej. riel Inicio/Tendencias): priorizar En Emisión
        // populares para que el catálogo de anime siempre esté actualizado al día.
        final effectiveGenre = (genre == null) ? 'estado:emision' : genre;
        list = await _jkanime.fetchDirectory(
          page: page,
          genre: effectiveGenre.isEmpty ? null : effectiveGenre,
        );
      }
    } catch (_) {
      falloDeRed = true;
    }

    // Failover automático entre proveedores sólidos de anime cuando el primario falla
    if (list.isEmpty && (genre == null || genre.isEmpty)) {
      try {
        list = await _serieskao.fetchPopularAnimes(page: page);
      } catch (_) {}
      if (list.isEmpty) {
        try {
          list = await _tioanime.fetchDirectory(page: page);
        } catch (_) {}
      }
    }
    final vinoDeRed = list.isNotEmpty;

    if (list.isEmpty && page == 1 && _copiaAnime.isNotEmpty) {
      list = List.of(_copiaAnime);
    }
    if (list.isEmpty) {
      var pool = _masterAnime;
      if (genre != null && genre.isNotEmpty && genre != 'all') {
        final gLower = genre.toLowerCase();
        final filtrado = pool
            .where((a) =>
                a.genre.toLowerCase().contains(gLower) ||
                a.overview.toLowerCase().contains(gLower))
            .toList();
        pool = filtrado.isNotEmpty ? filtrado : pool;
      }
      const pageSize = 20;
      final start = (page - 1) * pageSize;
      if (start < pool.length) {
        list = pool.skip(start).take(pageSize).toList();
      }
    }

    if (verifiedFuture != null) {
      await verifiedFuture.catchError((_) => null);
    }
    ultimoErrorDeRed = !vinoDeRed;
    list = _health.filterAndRankItems(
      _dedupeGroupedByShow(list, reset: page == 1, stream: 'anime'),
    );
    if (isMainAnimeRail) {
      list = InutixTvCatalogCacheClient.instance.prioritizeVerified(
        list,
        section: 'anime',
      );
    }
    if (list.isEmpty) return list; // vacío: se reintenta al tocar
    if (page == 1 && !falloDeRed) _guardarCopia('anime', list);
    _animePageCache[key] = list;
    return list;
  }

  /// Enriquecimiento de ficha de detalle (sinopsis real en español + temporadas + episodios).
  /// Resuelve en paralelo la calificación infantil (TMDB) de [items] y devuelve
  /// copias con `kidsAllowed` fijado. Lo usan el Inicio y las pestañas Cine /
  /// Series / Anime para que el Perfil Niños filtre SOLO contenido adulto real
  /// (base de datos) en lugar de descartar casi todo el catálogo por etiquetas.
  Future<List<VodItem>> enrichKidsRatings(List<VodItem> items) async {
    if (items.isEmpty) return items;
    final out = <VodItem>[];
    await Future.wait(
      items.map((it) async {
        var rating = it.kidsAllowed;
        rating ??= await TmdbEnrichmentService.instance.fetchKidsRating(it);
        out.add(rating == null ? it : it.copyWith(kidsAllowed: rating));
      }),
    );
    return out;
  }

  Future<VodItem> enrichDetail(VodItem item) async {
    try {
      if (item.provider == 'serieskao') {
        final enriched = await _serieskao.fetchDetail(item);
        if (enriched != null) {
          await _crossFillEpisodeStills(enriched, enriched.episodes);
          return item.mergedWith(enriched);
        }
      } else if (item.provider == 'poseidon') {
        final enriched = await _poseidon.fetchDetail(item);
        if (enriched != null) return item.mergedWith(enriched);
      } else if (item.provider == 'jkanime' ||
          (item.isAnime && item.provider != 'tioanime')) {
        final slug =
            item.slug.isNotEmpty ? item.slug : item.id.replaceAll('jk_', '');
        final needsMeta = item.overview.isEmpty ||
            item.overview.startsWith('Estado:') ||
            item.poster.contains('/thumbnail/');
        final results = await Future.wait([
          if (needsMeta)
            _jkanime.fetchAnimeMetaDetails(slug)
          else
            Future.value((
              overview: item.overview,
              poster: item.poster,
              isAiring: item.isAiring,
              genres: const <String>[],
            )),
          _jkanime.discoverSeasonChain(
            slug,
            fallbackTitle: item.title,
            seedRefs: item.seasonRefs,
          ),
        ]);
        final meta = results[0] as ({
          String overview,
          String poster,
          bool isAiring,
          List<String> genres
        });
        final chain = results[1] as List<VodSeasonRef>;
        final anyAiring = meta.isAiring ||
            item.isAiring ||
            chain.any((r) => _jkanime.isSlugAiring(r.slug));
        // Marca como adulto sólo si los géneros REALES del anime son
        // explícitos (Ecchi/Hentai/+18). El shounen de acción se conserva.
        bool? kids;
        if (meta.genres.isNotEmpty) {
          kids = !ProfileService.isExplicitAdult(
            item.copyWith(genre: meta.genres.join(' · ')),
          );
        }
        return item.mergedWith(VodItem(
          id: item.id,
          title: item.title,
          poster: meta.poster,
          backdrop: meta.poster,
          overview: meta.overview,
          seasonCount: chain.length > 1 ? chain.length : item.seasonCount,
          seasonRefs: chain,
          isAiring: anyAiring,
          kidsAllowed: kids,
        ));
      }
    } catch (_) {}
    return item;
  }

  static bool _levenshteinAtMostOne(String a, String b) {
    if (a == b) return true;
    final la = a.length;
    final lb = b.length;
    if ((la - lb).abs() > 1) return false;
    var i = 0;
    var j = 0;
    var edits = 0;
    while (i < la && j < lb) {
      if (a.codeUnitAt(i) == b.codeUnitAt(j)) {
        i++;
        j++;
        continue;
      }
      edits++;
      if (edits > 1) return false;
      if (la > lb) {
        i++;
      } else if (lb > la) {
        j++;
      } else {
        i++;
        j++;
      }
    }
    if (i < la || j < lb) edits++;
    return edits <= 1;
  }

  static bool _titleMatchesAllTokens(
    String normTitle,
    String qNorm,
    List<String> tokens,
  ) {
    if (normTitle.contains(qNorm)) return true;
    if (tokens.isEmpty) return true;
    final words =
        normTitle.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    for (final tk in tokens) {
      if (normTitle.contains(tk)) continue;
      if (tk.length < 4) return false;
      final fuzzyHit = words.any(
        (w) =>
            (w.length - tk.length).abs() <= 1 && _levenshteinAtMostOne(w, tk),
      );
      if (!fuzzyHit) return false;
    }
    return true;
  }

  /// Mapa bidireccional ES/EN/Romaji (costo 0 red) para búsqueda bilingüe,
  /// deduplicación de películas traducidas y failover cruzado PelisFlix↔Poseidon.
  static const List<List<String>> _bilingualAliasGroups = [
    ['interstellar', 'interestelar'],
    ['inception', 'el origen'],
    [
      'the dark knight',
      'el caballero oscuro',
      'batman el caballero de la noche'
    ],
    [
      'deadpool wolverine',
      'deadpool y lobezno',
      'deadpool y lobezno deadpool 3'
    ],
    ['demon slayer', 'kimetsu no yaiba', 'demon slayer kimetsu no yaiba'],
    ['attack on titan', 'shingeki no kyojin'],
    ['my hero academia', 'boku no hero academia'],
    ['solo leveling', 'ore dake level up na ken'],
    ['frieren', 'sousou no frieren'],
    [
      'los diarios de la boticaria',
      'kusuriya no hitorigoto',
      'the apothecary diaries'
    ],
    ['spirited away', 'el viaje de chihiro'],
    ['your name', 'kimi no na wa'],
    ['fullmetal alchemist', 'hagane no renkinjutsushi'],
    [
      'that time i got reincarnated as a slime',
      'tensei shitara slime datta ken'
    ],
    ['avengers endgame', 'vengadores endgame'],
    ['spider man no way home', 'spider man sin camino a casa'],
    ['fast and furious', 'rapidos y furiosos'],
    ['black clover la espada del rey mago', 'black clover mahou tei no ken'],
    [
      'jujutsu kaisen kaigyoku gyokusetsu',
      'jujutsu kaisen hidden inventory premature death',
      'jujutsu kaisen el tesoro escondido el tesoro perdido',
    ],
    ['jujutsu kaisen 0', 'gekijouban jujutsu kaisen 0'],
    [
      'demon slayer mugen train',
      'demon slayer kimetsu no yaiba mugen train',
      'kimetsu no yaiba mugen ressha hen',
      'demon slayer tren infinito',
      'kimetsu no yaiba tren infinito',
    ],
    [
      'demon slayer infinity castle',
      'demon slayer kimetsu no yaiba infinity castle',
      'kimetsu no yaiba mugenjou hen',
      'kimetsu no yaiba 1 mugenjou hen akaza sairai',
      'kimetsu no yaiba mugen jou hen 1',
      'demon slayer castillo infinito',
      'demon slayer kimetsu no yaiba castillo infinito',
      'kimetsu no yaiba castillo infinito',
      'guardianes de la noche kimetsu no yaiba la fortaleza infinita',
      'kimetsu no yaiba la fortaleza infinita',
    ],
    [
      'chainsaw man reze arc',
      'chainsaw man reze hen',
      'chainsaw man el arco de reze',
    ],
    ['spy x family code white', 'spy x family codigo blanco'],
    [
      'the boy and the heron',
      'el nino y la garza',
      'kimitachi wa dou ikiru ka',
    ],
    [
      'howls moving castle',
      'el increible castillo vagabundo',
      'el castillo ambulante',
    ],
    ['the godfather', 'el padrino'],
    ['shawshank redemption', 'suenos de fuga', 'cadena perpetua'],
  ];

  /// Devuelve alias alternos (ES/EN/Romaji) para un título o consulta.
  static List<String> aliasesForQuery(String query) {
    final norm = StreamValidator.normalizeTitle(query);
    if (norm.isEmpty) return const [];
    final out = <String>[];
    for (final group in _bilingualAliasGroups) {
      if (group.any((g) => g == norm || norm.contains(g) || g.contains(norm))) {
        for (final candidate in group) {
          if (candidate != norm && !out.contains(candidate)) {
            out.add(candidate);
          }
        }
      }
    }
    return out;
  }

  /// Devuelve un identificador canónico compartido entre alias bilingües de la
  /// misma obra (p. ej. "Deadpool & Wolverine" y "Deadpool y Lobezno - Deadpool 3",
  /// o "Jujutsu Kaisen Movie: Kaigyoku/Gyokusetsu" y "JUJUTSU KAISEN: El tesoro
  /// escondido / El tesoro perdido - La película").
  static String? _canonicalAliasGroupId(String title) {
    final norm = StreamValidator.normalizeTitle(title);
    if (norm.isEmpty) return null;
    final movieNorm = _normalizeMovieCanonical(norm);
    for (var i = 0; i < _bilingualAliasGroups.length; i++) {
      final group = _bilingualAliasGroups[i];
      if (group.any((g) => g == norm || g == movieNorm)) {
        return 'alias_$i';
      }
    }
    return null;
  }

  /// Agrupa, filtra ruido multi-palabra (p. ej. "Black Adam" al buscar
  /// "Black Clover"), pliega arcos/secuelas ya pertenecientes a una franquicia
  /// presente (`Jujutsu Kaisen: Shimetsu Kaiyuu`) y ordena por relevancia exacta.
  static List<VodItem> filterAndRankSearchResults(
    List<VodItem> rawItems,
    String query,
  ) {
    final qNorm = StreamValidator.normalizeTitle(query);
    if (qNorm.isEmpty) return const [];
    final queryVariants = <String>[
      qNorm,
      ...aliasesForQuery(query),
    ];
    final tokens =
        qNorm.split(RegExp(r'\s+')).where((t) => t.length >= 2).toList();

    final liveRaw = rawItems
        .where((it) => !RemoteProvidersConfig.instance.isItemDeadOrBlocked(it))
        .toList();
    if (liveRaw.isEmpty) return const [];
    final grouped = _foldStraySeasonCards(groupByShowStateless(liveRaw));

    // Plegar arcos sueltos de JKAnime y TioAnime ("Jujutsu Kaisen: Shimetsu
    // Kaiyuu - Zenpen", "Kimetsu no Yaiba: Yuukaku-hen") dentro de la tarjeta
    // principal ("Jujutsu Kaisen" / "Kimetsu no Yaiba") cuando ambos aparecen,
    // evitando tarjetas duplicadas por temporada/arco.
    final collapsed = <VodItem>[];
    final animeSeriesRoots = <String, int>{};
    for (final item in grouped) {
      if (item.isSeries && item.isAnime) {
        final normT = StreamValidator.normalizeTitle(item.title)
            .replaceFirst(RegExp(r'\s+tv$'), '')
            .trim();
        if (!item.title.contains(':') && normT.isNotEmpty) {
          animeSeriesRoots.putIfAbsent(normT, () => collapsed.length);
        }
      }
      collapsed.add(item);
    }
    final toRemove = <int>{};
    final pendingByRoot = <int, List<int>>{};
    for (var i = 0; i < collapsed.length; i++) {
      final it = collapsed[i];
      if (!it.isSeries ||
          !it.isAnime ||
          (it.provider != 'jkanime' && it.provider != 'tioanime')) {
        continue;
      }
      if (!it.title.contains(':')) continue;
      if (_looksLikeMovieTitle(it.title)) continue;
      final head = StreamValidator.normalizeTitle(it.title.split(':').first);
      final rootIdx = animeSeriesRoots[head];
      if (rootIdx != null && rootIdx != i) {
        final parent = collapsed[rootIdx];
        if (_isLiveActionVsAnimeMismatch(parent, it)) continue;
        pendingByRoot.putIfAbsent(rootIdx, () => []).add(i);
      }
    }
    // Ordenar los arcos candidatos cronológicamente por (extractSeasonNumber, year)
    // ANTES de plegarlos para que T2 sea siempre T2 y T3 siempre T3 sin depender
    // del orden de llegada de la búsqueda.
    for (final entry in pendingByRoot.entries) {
      final rootIdx = entry.key;
      final indices = entry.value
        ..sort((ia, ib) {
          final a = collapsed[ia];
          final b = collapsed[ib];
          final c = VodItem.compareSeasonChrono(
            extractSeasonNumber(a.title),
            extractSeasonNumber(b.title),
          );
          if (c != 0) return c;
          final ya = int.tryParse(a.year.trim()) ?? 9999;
          final yb = int.tryParse(b.year.trim()) ?? 9999;
          return ya.compareTo(yb);
        });
      for (final idx in indices) {
        final it = collapsed[idx];
        final parent = collapsed[rootIdx];
        final extracted = extractSeasonNumber(it.title);
        final nextSeasonNum = extracted > 1
            ? extracted
            : (parent.seasons.isEmpty
                    ? 1
                    : parent.seasons.reduce((a, b) => a > b ? a : b)) +
                1;
        collapsed[rootIdx] = parent.groupedWithSiblingItem(
          it,
          baseSeasonNumber: extractSeasonNumber(parent.title),
          siblingSeasonNumber: nextSeasonNum,
        );
        toRemove.add(idx);
      }
    }
    final afterArcCollapse = <VodItem>[
      for (var i = 0; i < collapsed.length; i++)
        if (!toRemove.contains(i)) collapsed[i],
    ];

    final strict = afterArcCollapse.where((v) {
      final t = StreamValidator.normalizeTitle(v.title);
      for (final qv in queryVariants) {
        final vTokens =
            qv.split(RegExp(r'\s+')).where((tk) => tk.length >= 2).toList();
        if (_titleMatchesAllTokens(t, qv, vTokens)) return true;
      }
      return false;
    }).toList();
    // Si no hubo coincidencia estricta, aceptar coincidencia parcial por al
    // menos un token significativo (>=3 letras) en vez de devolver catálogo
    // completamente irrelevante.
    final List<VodItem> unique;
    if (strict.isNotEmpty) {
      unique = strict;
    } else {
      final sigTokens = tokens.where((tk) => tk.length >= 3).toList();
      unique = sigTokens.isEmpty
          ? const <VodItem>[]
          : afterArcCollapse.where((v) {
              final t = StreamValidator.normalizeTitle(v.title);
              return sigTokens.any((tk) => t.contains(tk));
            }).toList();
    }

    int score(VodItem v) {
      final t = StreamValidator.normalizeTitle(v.title);
      final isMainSeries = v.isSeries;
      final providerBonus = (v.provider == 'serieskao' && v.isSeries) ||
              (v.provider == 'jkanime' && v.isAnime && v.isSeries) ||
              (v.provider == 'poseidon' && !v.isSeries)
          ? 0
          : 1;
      for (final qv in queryVariants) {
        if (t == qv) return (isMainSeries ? 0 : 2) + providerBonus;
      }
      for (final qv in queryVariants) {
        if (t.startsWith(qv)) return (isMainSeries ? 4 : 6) + providerBonus;
      }
      for (final qv in queryVariants) {
        if (t.contains(qv)) return (isMainSeries ? 8 : 10) + providerBonus;
      }
      if (tokens.isNotEmpty && tokens.every((tk) => t.contains(tk))) {
        return (isMainSeries ? 12 : 14) + providerBonus;
      }
      return 16 + providerBonus;
    }

    final indexedUnique = <(int score, int idx, VodItem item)>[
      for (var i = 0; i < unique.length; i++) (score(unique[i]), i, unique[i]),
    ]..sort((a, b) {
        final s = a.$1.compareTo(b.$1);
        return s != 0 ? s : a.$2.compareTo(b.$2);
      });
    return _clearStaleAiring([for (final e in indexedUnique) e.$3]);
  }

  /// Base canónica de un título con marcador de temporada explícito
  /// ("black clover" para "Black Clover: Season 2"); `null` si el título no
  /// lleva sufijo de temporada (las películas jamás se plegan).
  static String? _seasonStrippedBase(String title) {
    final norm = StreamValidator.normalizeTitle(title);
    if (norm.isEmpty) return null;
    var base = norm;
    for (var i = 0; i < 2; i++) {
      final before = base;
      base = base
          .replaceFirst(_reCanonFinal, ' ')
          .replaceFirst(_reCanonOrd, ' ')
          .replaceFirst(_reCanonExplicit, ' ')
          .replaceFirst(_reCanonPart, ' ')
          .replaceAll(_reCanonSpaces, ' ')
          .trim();
      if (base == before) break;
    }
    if (base == norm || base.isEmpty) return null;
    return base;
  }

  static bool _looksLikeMovieTitle(String title) {
    final norm = StreamValidator.normalizeTitle(title);
    if (norm.isEmpty) return false;
    return RegExp(
      r'\b(movie|pelicula|peliculas|film|ova|the last|road to ninja|blood prison)\b',
    ).hasMatch(norm);
  }

  /// Plega tarjetas sueltas de temporada de cualquier proveedor bajo la
  /// franquicia principal presente en los resultados (el catálogo local a
  /// veces marca T2/T3 como `isSeries: false` y escapa a
  /// `groupByShowStateless`), respetando la separación Live Action vs Anime y
  /// películas, y limpia el badge obsoleto "En emisión" de temporadas viejas.
  static List<VodItem> _foldStraySeasonCards(List<VodItem> items) {
    final roots = <String, int>{};
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (!it.isSeries) continue;
      final base = _seasonStrippedBase(it.title) ??
          StreamValidator.normalizeTitle(it.title);
      if (base.isEmpty) continue;
      roots.putIfAbsent(base, () => i);
    }
    final out = List<VodItem>.of(items);
    final remove = <int>{};
    for (var i = 0; i < out.length; i++) {
      final it = out[i];
      // Jamás plegar películas reales dentro de una serie.
      if (_looksLikeMovieTitle(it.title)) continue;
      // La tarjeta suelta puede venir mal clasificada (isSeries:false) del
      // catálogo local; sólo la raíz debe ser serie.
      final base = _seasonStrippedBase(it.title);
      if (base == null) continue;
      final rootIdx = roots[base];
      if (rootIdx == null || rootIdx == i) continue;
      if (_isLiveActionVsAnimeMismatch(out[rootIdx], it)) continue;
      out[rootIdx] = out[rootIdx].groupedWithSiblingItem(
        it,
        baseSeasonNumber: extractSeasonNumber(out[rootIdx].title),
        siblingSeasonNumber: extractSeasonNumber(it.title),
      );
      remove.add(i);
    }
    return _clearStaleAiring([
      for (var i = 0; i < out.length; i++)
        if (!remove.contains(i)) out[i],
    ]);
  }

  /// Invariante de emisión: dentro de cada franquicia (misma base canónica)
  /// sólo la temporada más reciente puede conservar `isAiring`.
  static List<VodItem> _clearStaleAiring(List<VodItem> items) {
    final reYear = RegExp(r'(\d{4})');
    int yearOf(VodItem v) =>
        int.tryParse(reYear.firstMatch(v.year)?.group(1) ?? '') ?? 0;
    final maxYear = <String, int>{};
    for (final it in items) {
      final base = _seasonStrippedBase(it.title) ??
          StreamValidator.normalizeTitle(it.title);
      if (base.isEmpty) continue;
      final y = yearOf(it);
      if (y > (maxYear[base] ?? 0)) maxYear[base] = y;
    }
    return [
      for (final it in items)
        if (it.isAiring)
          () {
            final base = _seasonStrippedBase(it.title) ??
                StreamValidator.normalizeTitle(it.title);
            final y = yearOf(it);
            if (y > 0 && (maxYear[base] ?? 0) > y) {
              return it.copyWith(isAiring: false);
            }
            return it;
          }()
        else
          it,
    ];
  }

  /// Carga episodios completos de cualquier serie o anime.
  /// - Anime JKAnime: descubre toda la cadena de temporadas (Precuela/Secuela)
  ///   y carga sus capítulos en paralelo etiquetando cada temporada (T1, T2...).
  /// - Series (SeriesKao / PoseidonHD2): si el primario devuelve pocos capítulos
  ///   o solo 1 temporada, consulta al proveedor complementario y UNE los
  ///   capítulos/temporadas faltantes (sin duplicar temporada#episodio).
  Future<List<VodEpisode>> fetchEpisodes(VodItem item) async {
    final eps = VodEpisode.normalizeList(await _fetchEpisodesRaw(item));
    if (eps.isNotEmpty) {
      final mutable = List<VodEpisode>.of(eps);
      await _crossFillEpisodeStills(item, mutable);
      return VodEpisode.normalizeList(mutable);
    }
    return eps;
  }

  /// Rellena EN SITIO las miniaturas (y la duración) de los episodios que su
  /// proveedor no publica, usando los stills TMDB reales del espejo PoseidonHD2.
  /// Solo se tocan `thumbnail`/`duration`: `provider` y `slug` se conservan
  /// porque la resolución de fuentes por episodio depende de ellos.
  Future<void> _crossFillEpisodeStills(
    VodItem item,
    List<VodEpisode> eps,
  ) async {
    final missing = eps.where((e) => e.thumbnail.isEmpty).toList();
    if (missing.isEmpty) return;
    // PoseidonHD2 es la fuente de stills; si a él le faltan, nadie los tiene.
    if (item.provider == 'poseidon') return;

    final key = StreamValidator.normalizeTitle(item.title);
    final map = _stillsByTitle[key] ??
        await _poseidon.fetchStillsMapForTitle(
          item.title,
          isSeries: item.isSeries,
        );
    _stillsByTitle[key] = map;
    if (map.isEmpty) return;

    for (var i = 0; i < eps.length; i++) {
      final e = eps[i];
      if (e.thumbnail.isNotEmpty) continue;
      final thumb = map['${e.seasonNumber}x${e.episodeNumber}'];
      if (thumb == null || thumb.isEmpty) continue;
      eps[i] = VodEpisode(
        id: e.id,
        title: e.title,
        episodeNumber: e.episodeNumber,
        seasonNumber: e.seasonNumber,
        overview: e.overview,
        duration: e.duration,
        thumbnail: thumb,
        sources: e.sources,
        slug: e.slug,
        provider: e.provider,
        secondarySlug: e.secondarySlug,
        secondaryProvider: e.secondaryProvider,
      );
    }
  }

  static bool _isGenericEpisodeTitle(String title) {
    final norm = StreamValidator.normalizeTitle(title);
    if (norm.isEmpty) return true;
    return RegExp(r'^(?:episodio|capitulo|ep)\s*\d+$').hasMatch(norm);
  }

  /// Fusión autoritativa episodio-por-episodio para Anime (co-diseñada con Qwen):
  /// - **JKAnime** es la autoridad de registro (temporadas y capítulos al corriente:
  ///   ej. Black Clover T2 11/11, One Piece 1,180/1,180, Jujutsu Kaisen 24+23+12).
  /// - **SeriesKao** actúa como overlay de enriquecimiento (títulos en español y
  ///   audio Latino) SOLO en los capítulos que realmente tiene, sin recortar ni
  ///   ocultar jamás los capítulos más nuevos de JKAnime.
  static List<VodEpisode> mergeAnimeEpisodes(
    List<VodEpisode> jkEps,
    List<VodEpisode> skEps,
  ) {
    final normJk = VodEpisode.normalizeList(jkEps);
    final normSk = VodEpisode.normalizeList(skEps);
    if (normJk.isEmpty) return normSk;
    if (normSk.isEmpty) return normJk;

    // Agrupar por temporada para validar que SeriesKao no sea una adaptación
    // distinta (p. ej. live-action de 8 eps sobre un anime de 1,180 eps) ni
    // tenga una partición de cours distinta (p. ej. JK T2=12 + T3=12 vs SK T2=24).
    final jkCountBySeason = <int, int>{};
    final jkMaxEpBySeason = <int, int>{};
    for (final e in normJk) {
      jkCountBySeason[e.seasonNumber] =
          (jkCountBySeason[e.seasonNumber] ?? 0) + 1;
      final prevMax = jkMaxEpBySeason[e.seasonNumber] ?? 0;
      if (e.episodeNumber > prevMax) {
        jkMaxEpBySeason[e.seasonNumber] = e.episodeNumber;
      }
    }
    final skCountBySeason = <int, int>{};
    final skByKey = <String, VodEpisode>{};
    for (final e in normSk) {
      skCountBySeason[e.seasonNumber] =
          (skCountBySeason[e.seasonNumber] ?? 0) + 1;
      skByKey['${e.seasonNumber}#${e.episodeNumber}'] = e;
    }

    final merged = <VodEpisode>[];
    final seenKeys = <String>{};

    for (final jk in normJk) {
      final key = '${jk.seasonNumber}#${jk.episodeNumber}';
      seenKeys.add(key);
      final sk = skByKey[key];
      final jkSeasonLen = jkCountBySeason[jk.seasonNumber] ?? 0;
      final skSeasonLen = skCountBySeason[jk.seasonNumber] ?? 0;
      final skLooksLikeWrongAdaptation =
          jkSeasonLen >= 50 && skSeasonLen > 0 && skSeasonLen <= 20;

      if (sk != null && !skLooksLikeWrongAdaptation) {
        final skCleanTitle = sk.displayTitle;
        final jkCleanTitle = jk.displayTitle;
        final bestTitle =
            !_isGenericEpisodeTitle(skCleanTitle) ? skCleanTitle : jkCleanTitle;
        merged.add(VodEpisode(
          id: sk.id,
          title: bestTitle,
          episodeNumber: jk.episodeNumber,
          seasonNumber: jk.seasonNumber,
          overview: 'Audio Latino / Sub Español',
          duration: sk.duration.isNotEmpty ? sk.duration : jk.duration,
          thumbnail: sk.thumbnail.isNotEmpty ? sk.thumbnail : jk.thumbnail,
          sources: sk.sources.isNotEmpty ? sk.sources : jk.sources,
          slug: sk.slug,
          provider: 'serieskao',
          secondarySlug: jk.slug,
          secondaryProvider: jk.provider,
        ));
      } else {
        merged.add(VodEpisode(
          id: jk.id,
          title: jk.displayTitle,
          episodeNumber: jk.episodeNumber,
          seasonNumber: jk.seasonNumber,
          overview: 'Sub Español · Al corriente',
          duration: jk.duration,
          thumbnail: jk.thumbnail,
          sources: jk.sources,
          slug: jk.slug,
          provider: jk.provider,
        ));
      }
    }

    // Si SeriesKao tuviera temporadas/capítulos extra más allá de JKAnime (ej.
    // una temporada adicional que JKAnime no enlazó en su cadena), conservarlos.
    // PERO si JKAnime ya dividió la siguiente temporada (`s + 1`) y SeriesKao
    // tiene sobrantes en `s` más allá del máximo de JK en `s`, es un desfase de
    // cours (p. ej. SK T2=24 vs JK T2=12 + T3=12): NO duplicarlos en T2.
    for (final sk in normSk) {
      final key = '${sk.seasonNumber}#${sk.episodeNumber}';
      if (!seenKeys.add(key)) continue;
      final jkSeasonLen = jkCountBySeason[sk.seasonNumber] ?? 0;
      final skSeasonLen = skCountBySeason[sk.seasonNumber] ?? 0;
      if (jkSeasonLen >= 50 && skSeasonLen <= 20) continue;
      final jkHasNextSeason = jkCountBySeason.containsKey(sk.seasonNumber + 1);
      final jkMaxInSeason = jkMaxEpBySeason[sk.seasonNumber] ?? 0;
      if (jkHasNextSeason &&
          jkMaxInSeason > 0 &&
          sk.episodeNumber > jkMaxInSeason) {
        continue;
      }
      merged.add(VodEpisode(
        id: sk.id,
        title: sk.displayTitle,
        episodeNumber: sk.episodeNumber,
        seasonNumber: sk.seasonNumber,
        overview: 'Audio Latino / Sub Español',
        duration: sk.duration,
        thumbnail: sk.thumbnail,
        sources: sk.sources,
        slug: sk.slug,
        provider: 'serieskao',
      ));
    }

    return VodEpisode.normalizeList(merged);
  }

  Future<List<VodEpisode>> _fetchSeriesKaoAnimeOverlay(VodItem item) async {
    try {
      if (item.provider == 'serieskao') {
        return await _serieskao
            .fetchSeriesEpisodes(item)
            .timeout(const Duration(seconds: 5), onTimeout: () => const []);
      }
      final baseQuery = item.title
          .replaceAll(RegExp(r'\s*\(TV\)\s*$', caseSensitive: false), '')
          .trim();
      if (baseQuery.isEmpty) return const [];
      final skHits = await _serieskao
          .searchAnimes(baseQuery)
          .timeout(const Duration(seconds: 4), onTimeout: () => const []);
      final skMatch = _pickBestMatch(skHits, baseQuery, isSeries: true);
      if (skMatch == null) return const [];
      if (_isLiveActionVsAnimeMismatch(item, skMatch)) return const [];
      return await _serieskao
          .fetchSeriesEpisodes(skMatch)
          .timeout(const Duration(seconds: 5), onTimeout: () => const []);
    } catch (_) {
      return const [];
    }
  }

  Future<List<VodEpisode>> _fetchEpisodesRaw(VodItem item) async {
    if (item.episodes.isNotEmpty) return item.episodes;

    // 0. Título proveniente de filmografía TMDB (`tmdb_discover`): resuelve
    //    temporadas y episodios reales buscando por título español + original.
    if (item.provider == 'tmdb_discover') {
      final candidates = <String>[
        item.title,
        if (item.slug.isNotEmpty &&
            item.slug.toLowerCase() != item.title.toLowerCase())
          item.slug,
        ...aliasesForQuery(item.title),
      ];
      if (item.isAnime) {
        for (final cand in candidates) {
          final jkHits = await _jkanime.search(cand);
          final jkMatch = _pickBestMatch(jkHits, cand, isSeries: true);
          if (jkMatch != null) {
            final eps = await _fetchEpisodesRaw(jkMatch);
            if (eps.isNotEmpty) return eps;
          }
        }
      }
      for (final cand in candidates) {
        final results = await Future.wait<List<VodItem>>([
          _serieskao.searchSeries(cand).catchError((_) => <VodItem>[]),
          _poseidon.search(cand).catchError((_) => <VodItem>[]),
        ]);
        final skMatch = _pickBestMatch(results[0], cand, isSeries: true);
        if (skMatch != null) {
          final eps = await _serieskao.fetchSeriesEpisodes(skMatch);
          if (eps.isNotEmpty) {
            return _supplementSeriesEpisodes(skMatch, eps, complement: 'poseidon');
          }
        }
        final cpMatch = _pickBestMatch(results[1], cand, isSeries: true);
        if (cpMatch != null) {
          final eps = await _poseidon.fetchSeriesEpisodes(cpMatch);
          if (eps.isNotEmpty) {
            return _supplementSeriesEpisodes(cpMatch, eps, complement: 'serieskao');
          }
        }
      }
      return [];
    }

    // 1. Anime en SeriesKao (ej. guardado en Mi Lista / Continuar viendo):
    //    consultamos JKAnime en paralelo y fusionamos episodio-por-episodio
    //    para que SIEMPRE incluya los capítulos más nuevos al corriente.
    if (item.provider == 'serieskao' && item.isAnime) {
      final jkRefs = item.seasonRefs
          .where((r) => r.provider == 'jkanime' && r.slug.isNotEmpty)
          .toList();
      final results = await Future.wait<List<VodEpisode>>([
        _serieskao.fetchSeriesEpisodes(item),
        () async {
          try {
            List<VodSeasonRef> chain = const [];
            if (jkRefs.isNotEmpty) {
              chain = await _jkanime.discoverSeasonChain(
                jkRefs.first.slug,
                fallbackTitle: jkRefs.first.title,
                seedRefs: jkRefs,
              );
            } else {
              final jkHits = await _jkanime.search(item.title);
              final jkMatch =
                  _pickBestMatch(jkHits, item.title, isSeries: true);
              if (jkMatch != null) {
                chain = await _jkanime.discoverSeasonChain(
                  jkMatch.slug,
                  fallbackTitle: jkMatch.title,
                );
              }
            }
            if (chain.isEmpty) return const <VodEpisode>[];
            return chain.length > 1
                ? await _jkanime.fetchAllSeasonsEpisodes(chain)
                : await _jkanime.fetchEpisodes(chain.first.slug);
          } catch (_) {
            return const <VodEpisode>[];
          }
        }(),
      ]);
      final skEps = results[0];
      final jkEps = results[1];
      if (jkEps.isNotEmpty) {
        return mergeAnimeEpisodes(jkEps, skEps);
      }
      return skEps;
    }

    // 2. Anime en TioAnime -> respaldo JKAnime
    if (item.provider == 'tioanime') {
      final eps = await _tioanime.fetchEpisodes(item.slug);
      if (eps.isNotEmpty) return eps;
      final jkHits = await _jkanime.search(item.title);
      final jkMatch = _pickBestMatch(jkHits, item.title, isSeries: true);
      if (jkMatch != null) {
        return _jkanime.fetchEpisodes(jkMatch.slug);
      }
      return [];
    }

    // 3. Anime en JKAnime (autoridad de registro): agrupa TODAS las temporadas
    //    al corriente y superpone audio Latino / títulos en español de SeriesKao
    //    en los capítulos que ya cuentan con doblaje, sin perder ningún capítulo nuevo.
    if (item.provider == 'jkanime' || item.isAnime) {
      final slug =
          item.slug.isNotEmpty ? item.slug : item.id.replaceAll('jk_', '');
      final chainAndOverlay = await Future.wait([
        _jkanime.discoverSeasonChain(
          slug,
          fallbackTitle: item.title,
          seedRefs: item.seasonRefs,
        ),
        _fetchSeriesKaoAnimeOverlay(item),
      ]);
      final chain = chainAndOverlay[0] as List<VodSeasonRef>;
      final skOverlay = chainAndOverlay[1] as List<VodEpisode>;
      List<VodEpisode> eps = chain.length > 1
          ? await _jkanime.fetchAllSeasonsEpisodes(chain)
          : await _jkanime.fetchEpisodes(slug);
      if (eps.isNotEmpty && skOverlay.isNotEmpty) {
        eps = mergeAnimeEpisodes(eps, skOverlay);
      }

      // Si JKAnime falló o trajo incompleto, intentar SeriesKao Animes / TioAnime
      if (eps.isEmpty) {
        final skHits = await _serieskao.searchAnimes(item.title);
        final skMatch = _pickBestMatch(skHits, item.title, isSeries: true);
        if (skMatch != null) {
          eps = await _serieskao.fetchSeriesEpisodes(skMatch);
        }
      }
      if (eps.isEmpty) {
        final tioHits = await _tioanime.search(item.title);
        final tioMatch = _pickBestMatch(tioHits, item.title, isSeries: true);
        if (tioMatch != null) {
          eps = await _tioanime.fetchEpisodes(tioMatch.slug);
        }
      }
      return eps;
    }

    // 4. Series: SeriesKao con completado cruzado desde PoseidonHD2 para evitar capítulos faltantes
    if (item.provider == 'serieskao') {
      final eps = await _serieskao.fetchSeriesEpisodes(item);
      return _supplementSeriesEpisodes(item, eps, complement: 'poseidon');
    }

    // 5. Series: PoseidonHD2 con completado cruzado desde SeriesKao
    if (item.provider == 'poseidon') {
      final eps = await _poseidon.fetchSeriesEpisodes(item);
      return _supplementSeriesEpisodes(item, eps, complement: 'serieskao');
    }

    if (item.provider == 'pelisflix' || item.isSeries) {
      final slug = item.slug.isNotEmpty
          ? item.slug
          : item.id.replaceAll('pf_serie_', '').replaceAll('pf_pelicula_', '');
      final eps = await _pelisflix.fetchSeriesEpisodes(slug);
      if (eps.isNotEmpty) return eps;
      // Si PelisFlix está caído, buscar la serie en SeriesKao / PoseidonHD2
      return _supplementSeriesEpisodes(item, const [], complement: 'serieskao');
    }

    return [];
  }

  /// Completa temporadas/capítulos faltantes consultando el proveedor alterno
  /// cuando el primario quedó vacío o incompleto (<=1 temporada o <20 capítulos).
  Future<List<VodEpisode>> _supplementSeriesEpisodes(
    VodItem item,
    List<VodEpisode> primaryEps, {
    required String complement,
  }) async {
    final primarySeasons = primaryEps.map((e) => e.seasonNumber).toSet();
    final needsCheck = primaryEps.isEmpty ||
        primarySeasons.length <= 1 ||
        primaryEps.length < 20;
    if (!needsCheck) return primaryEps;

    try {
      List<VodEpisode> extra = const [];
      if (complement == 'poseidon') {
        final hits = await _poseidon
            .search(item.title)
            .timeout(const Duration(seconds: 7), onTimeout: () => []);
        final match = _pickBestMatch(hits, item.title, isSeries: true);
        if (match != null) {
          extra = await _poseidon
              .fetchSeriesEpisodes(match)
              .timeout(const Duration(seconds: 7), onTimeout: () => []);
        }
      } else {
        final hits = await _serieskao
            .searchSeries(item.title)
            .timeout(const Duration(seconds: 7), onTimeout: () => []);
        final match = _pickBestMatch(hits, item.title, isSeries: true);
        if (match != null) {
          extra = await _serieskao
              .fetchSeriesEpisodes(match)
              .timeout(const Duration(seconds: 7), onTimeout: () => []);
        }
      }

      if (extra.isEmpty) return primaryEps;
      if (primaryEps.isEmpty) return extra;

      // Unir conservando los del proveedor primario y llenando huecos con el alterno
      final merged = <VodEpisode>[...primaryEps];
      final seen = <String>{
        for (final e in primaryEps) '${e.seasonNumber}#${e.episodeNumber}',
      };
      for (final e in extra) {
        if (seen.add('${e.seasonNumber}#${e.episodeNumber}')) {
          merged.add(e);
        }
      }
      merged.sort((a, b) {
        final s = a.seasonNumber.compareTo(b.seasonNumber);
        return s != 0 ? s : a.episodeNumber.compareTo(b.episodeNumber);
      });
      return merged;
    } catch (_) {
      return primaryEps;
    }
  }

  /// Resuelve TODAS las fuentes de reproducción VALIDADAS con failover automático
  /// a nivel de episodio entre TODOS los proveedores:
  /// - Series: `SeriesKao` <-> `PoseidonHD2` <-> `PelisFlix`
  /// - Películas: `PoseidonHD2` <-> `PelisFlix`
  /// - Anime: `JKAnime` <-> `TioAnime`
  static List<StreamSource> _mergePrioritizedSources(
    List<StreamSource> primary,
    List<StreamSource> secondary, {
    required String desiredLang,
  }) {
    final seen = <String>{};
    final merged = <StreamSource>[];
    for (final s in [...primary, ...secondary]) {
      if (seen.add(s.url)) merged.add(s);
    }
    return AudioLanguagePriority.prioritizeSources(
      merged,
      desiredLang: desiredLang,
    );
  }

  @visibleForTesting
  Future<StreamProbeResult> Function(String url, Map<String, String> headers)?
      directProbeOverride;

  Future<List<StreamSource>> _verifyDirectSources(
    List<StreamSource> rawSources,
  ) async {
    final ordered = DeadStreamRegistry.instance.orderHealthyFirst(
      rawSources.where((s) => !s.url.contains('pluto.tv')).toList(),
      dropDeadIfHealthyExists: true,
    );
    if (ordered.isEmpty) return const [];

    final doProbe = directProbeOverride ??
        (String url, Map<String, String> headers) => StreamValidator.probeUrl(
              url,
              headers: headers,
              timeout: const Duration(seconds: 5),
            );

    final verified = <StreamSource>[];
    for (final s in ordered.take(2)) {
      if (DeadStreamRegistry.instance.isDead(s.url)) continue;
      final res = await doProbe(s.url, s.headers);
      if (res.isValid) {
        DeadStreamRegistry.instance.recordAlive(s.url);
        verified.add(s);
        break;
      }
      // Un timeout aislado puede deberse a throttling momentáneo; solo marcamos
      // muerto definitivo cuando respondió inválido (404/403/HTML/vacío).
      if (res.status == StreamValidationStatus.invalid) {
        DeadStreamRegistry.instance.recordDead(s.url);
      } else {
        StreamHostHealth.instance.recordStallOrTimeout(s.url, server: s.server);
      }
    }
    return verified;
  }

  /// Limpia las cachés de resolución en memoria y disco al recargar el catálogo.
  void clearResolutionCaches() {
    _pelisflix.clearCache();
    unawaited(VodResolutionCacheService.instance.invalidateLocal());
  }

  /// Resuelve TODAS las fuentes de reproducción válidas (con fallback automático
  /// entre proveedores y soporte para hotfixes remotos `vodOverrides` /
  /// `hostHeaderRules` servidos desde `meta.inutix.com` sin reinstalar APK).
  Future<List<StreamSource>> resolveAllPlaybackSources(
    VodItem item, [
    VodEpisode? episode,
    void Function(String status)? onStatus,
    String? preferredAudioLang,
  ]) async {
    final desired = AudioLanguagePriority.resolveDesiredAudioLang(
      activeSessionLang: preferredAudioLang,
    );
    final remoteOverride = RemoteCatalogService.instance.vodOverrideFor(
      title: item.title,
      slug: item.slug,
      season: episode?.seasonNumber,
      episode: episode?.episodeNumber,
    );
    final stripSubs =
        (remoteOverride?.disableAutoSubtitles ?? false) && desired != 'sub';

    if (remoteOverride != null) {
      final overrideSources = <StreamSource>[];
      if (remoteOverride.pinnedSources.isNotEmpty) {
        onStatus?.call('Aplicando servidor principal actualizado...');
        overrideSources.addAll(remoteOverride.pinnedSources);
      }
      if (remoteOverride.preferredProvider.isNotEmpty) {
        onStatus?.call('Cargando servidor principal...');
        final targetSlug = remoteOverride.preferredSlug.isNotEmpty
            ? remoteOverride.preferredSlug
            : extractPlainMovieSlug(item.slug);
        final prov = remoteOverride.preferredProvider;
        if (prov == 'pelisflix') {
          if (!item.isSeries) {
            final pf = targetSlug.isNotEmpty
                ? await _pelisflix.resolveAllStreamSources(
                    targetSlug,
                    onStatus: onStatus,
                    preferredAudioLang: desired,
                  )
                : await _rescueMovieFromPelisflix(
                    item,
                    onStatus: onStatus,
                    desiredLang: desired,
                  );
            overrideSources.addAll(pf);
          } else if (episode != null && targetSlug.isNotEmpty) {
            final epTarget = targetSlug.startsWith('http')
                ? targetSlug
                : '${PelisflixService.baseUrl}/episodio/$targetSlug-${episode.seasonNumber}x${episode.episodeNumber}/';
            final pf = await _pelisflix.resolveAllStreamSources(
              epTarget,
              onStatus: onStatus,
              preferredAudioLang: desired,
            );
            overrideSources.addAll(pf);
          }
        } else if (prov == 'poseidon') {
          final posItem = targetSlug.isNotEmpty
              ? item.copyWith(slug: targetSlug, provider: 'poseidon')
              : item.copyWith(provider: 'poseidon');
          final cp = await _poseidon.resolveAllStreamSources(
            posItem,
            episode: episode,
            onStatus: onStatus,
            preferredAudioLang: desired,
          );
          overrideSources.addAll(cp);
        } else if (prov == 'serieskao' && episode != null) {
          final sk = await _serieskao.resolveByTitleAndEpisode(
            remoteOverride.preferredSlug.isNotEmpty
                ? remoteOverride.preferredSlug
                : item.title,
            episode.seasonNumber,
            episode.episodeNumber,
            onStatus: onStatus,
            preferredAudioLang: desired,
          );
          overrideSources.addAll(sk);
        } else if (prov == 'jkanime' && episode != null) {
          final jkSlug = targetSlug.isNotEmpty
              ? targetSlug
              : item.id.replaceAll('jk_', '');
          if (jkSlug.isNotEmpty) {
            final jk = await _jkanime.getEpisodeSources(
              jkSlug,
              episode.episodeNumber,
              onStatus: onStatus,
            );
            overrideSources.addAll(jk);
          }
        } else if (prov == 'tioanime' && episode != null) {
          final tioSlug = targetSlug.isNotEmpty ? targetSlug : item.title;
          final tio = await _tioanime.resolveEpisodeFallback(
            tioSlug,
            episode.episodeNumber,
            onStatus: onStatus,
          );
          overrideSources.addAll(tio);
        }
      }
      if (overrideSources.isNotEmpty) {
        return RemoteCatalogService.instance.applyRemoteRulesToSources(
          AudioLanguagePriority.prioritizeSources(
            overrideSources,
            desiredLang: desired,
          ),
          stripAutoSubtitles: stripSubs,
        );
      }
    }

    final resolved = await _resolveAllPlaybackSourcesCore(
      item,
      episode: episode,
      onStatus: onStatus,
      preferredAudioLang: preferredAudioLang,
    );
    return RemoteCatalogService.instance.applyRemoteRulesToSources(
      resolved,
      stripAutoSubtitles: stripSubs,
    );
  }

  Future<List<StreamSource>> _resolveAllPlaybackSourcesCore(
    VodItem item, {
    VodEpisode? episode,
    void Function(String status)? onStatus,
    String? preferredAudioLang,
  }) async {
    await Future.wait([
      _health.load(),
      DeadStreamRegistry.instance.load(),
    ]);
    final desired = AudioLanguagePriority.resolveDesiredAudioLang(
      activeSessionLang: preferredAudioLang,
    );

    // 0. Caché local rápida (L1 RAM <0.1ms → L2 Disco <5ms).
    final cached = await VodResolutionCacheService.instance.lookup(
      item,
      episode: episode,
      desiredLang: desired,
    );
    if (cached != null && cached.isNotEmpty) {
      final healthyCached = DeadStreamRegistry.instance.orderHealthyFirst(
        cached,
        dropDeadIfHealthyExists: true,
      );
      if (healthyCached.isNotEmpty) {
        onStatus?.call('Conexión instantánea desde caché...');
        return healthyCached;
      }
    }

    // 0.25. Caché colaborativa de embeds limpios (`GET /v1/tv/catalog/title/{key}`):
    //       resuelve `.m3u8`/`.mp4` localmente contra la IP del dispositivo sin
    //       raspar HTML del proveedor (solo embeds públicos limpios, nunca streams).
    final titleSw = Stopwatch()..start();
    final sharedTitle = await InutixTvCatalogCacheClient.instance.lookupTitle(
      item: item,
      episode: episode,
    );
    titleSw.stop();
    if (sharedTitle != null) {
      final cachedEmbeds = sharedTitle.embedsFor(
        season: episode?.seasonNumber ?? 0,
        episode: episode?.episodeNumber ?? 0,
      );
      if (cachedEmbeds.isNotEmpty) {
        InutixTvResolverTelemetryService.instance.recordOutcome(
          profileKey: 'cache:tv_title',
          ok: true,
          latencyMs: titleSw.elapsedMilliseconds,
        );
        final fromEmbeds = await _resolveSourcesFromCachedEmbeds(
          cachedEmbeds,
          desiredLang: desired,
          onStatus: onStatus,
        );
        if (fromEmbeds.isNotEmpty) {
          final healthy = DeadStreamRegistry.instance.orderHealthyFirst(
            fromEmbeds,
            dropDeadIfHealthyExists: true,
          );
          if (healthy.isNotEmpty) {
            unawaited(
              VodResolutionCacheService.instance.save(
                item,
                healthy,
                episode: episode,
                desiredLang: desired,
              ),
            );
            return healthy;
          }
        }
      }
    }

    final discoveredEmbeds = <TvCatalogEmbed>[];
    final sources = await InutixTvCatalogCacheClient.runWithEmbedCollector(
      discoveredEmbeds,
      () => _resolveAllPlaybackSourcesRaw(
        item,
        episode,
        onStatus,
        preferredAudioLang,
      ),
    );
    if (sources.isEmpty) return const [];
    final ordered = DeadStreamRegistry.instance.orderHealthyFirst(
      sources,
      dropDeadIfHealthyExists: true,
    );
    if (ordered.isNotEmpty) {
      unawaited(
        VodResolutionCacheService.instance.save(
          item,
          ordered,
          episode: episode,
          desiredLang: desired,
        ),
      );
      if (discoveredEmbeds.isNotEmpty) {
        unawaited(
          InutixTvCatalogCacheClient.instance.contributeTitle(
            item: item,
            episode: episode,
            embeds: discoveredEmbeds,
          ),
        );
      } else if (!Platform.environment.containsKey('FLUTTER_TEST')) {
        debugPrint(
          '[InutixTvCatalogCache] title skip contribute key=${InutixTvCatalogCacheClient.titleKeyFor(item)} (no clean embeds; sources=${ordered.length}, first=${ordered.first.server})',
        );
      }
    }
    return ordered;
  }

  Future<List<StreamSource>> _resolveAllPlaybackSourcesRaw(
    VodItem item, [
    VodEpisode? episode,
    void Function(String status)? onStatus,
    String? preferredAudioLang,
  ]) async {
    final sw = Stopwatch()..start();
    final desired = AudioLanguagePriority.resolveDesiredAudioLang(
      activeSessionLang: preferredAudioLang,
    );

    // 0.5. Inutix Lab · Series & Cortos IA (resolución directa 1080p in-app)
    if (item.provider == 'inutix_lab' || episode?.provider == 'inutix_lab') {
      onStatus?.call('Cargando Inutix Lab HD...');
      final labSources = await InutixLabService.instance.resolvePlaybackSources(
        item,
        episode: episode,
      );
      if (labSources.isNotEmpty) {
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return labSources;
      }
      return const [];
    }

    // 0.6. Microdramas / Series IA de plataformas externas (StardustTV...):
    //      HLS 1080p público resuelto directo, sin scrapers frágiles.
    if (item.provider == 'stardust' ||
        item.provider == 'huangguo' ||
        episode?.provider == 'stardust' ||
        episode?.provider == 'huangguo' ||
        item.provider == AiMicrodramaService.provider) {
      onStatus?.call('Cargando microdrama IA HD...');
      final mdSources =
          await AiMicrodramaService.instance.resolvePlaybackSources(
        item,
        episode: episode,
      );
      if (mdSources.isNotEmpty) {
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return mdSources;
      }
      return const [];
    }

    // 1. Fuentes directas precargadas (clásicos / direct MP4), verificadas en vivo;
    //    si la URL directa murió, cae automáticamente a búsqueda en Poseidon/PelisFlix.
    if (episode != null && episode.sources.isNotEmpty) {
      final valid = await _verifyDirectSources(episode.sources);
      if (valid.isNotEmpty) {
        onStatus?.call('Enlace directo verificado...');
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return AudioLanguagePriority.prioritizeSources(
          valid,
          desiredLang: desired,
        );
      }
    }
    if (episode == null && item.sources.isNotEmpty) {
      final valid = await _verifyDirectSources(item.sources);
      if (valid.isNotEmpty) {
        onStatus?.call('Enlace directo verificado...');
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return AudioLanguagePriority.prioritizeSources(
          valid,
          desiredLang: desired,
        );
      }
      onStatus?.call('Enlace directo caído; buscando respaldo HD...');
    }

    // 2. Anime: respeta el proveedor real del episodio (SeriesKao Latino / JKAnime / TioAnime)
    if (item.isAnime ||
        item.provider == 'jkanime' ||
        item.provider == 'tioanime' ||
        episode?.provider == 'jkanime' ||
        episode?.provider == 'tioanime') {
      final epNum = episode?.episodeNumber ?? 1;

      // 2a. Anime con preferencia Audio Latino / Español -> probar SeriesKao
      //     (tanto si el episodio ya viene overlayeado de SeriesKao como si el
      //     usuario cambió de Sub -> Latino en vivo sobre un episodio JKAnime).
      final wantDirectSub = desired == 'sub';
      final canTrySeriesKao = episode != null &&
          (episode.provider == 'serieskao' ||
              (item.provider == 'serieskao' &&
                  episode.provider != 'jkanime' &&
                  episode.provider != 'tioanime'));
      if (!wantDirectSub && canTrySeriesKao) {
        final skSlug =
            episode.provider == 'serieskao' && episode.slug.contains('/')
                ? episode.slug.split('/').first
                : item.slug;
        final skItem = skSlug.isNotEmpty && skSlug != item.slug
            ? item.copyWith(slug: skSlug, provider: 'serieskao')
            : item;
        final skSources = await _serieskao.resolveEpisodeSources(
          skItem,
          episode,
          onStatus: onStatus,
          preferredAudioLang: desired,
        );
        if (skSources.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return AudioLanguagePriority.prioritizeSources(
            skSources,
            desiredLang: desired,
          );
        }
      } else if (!wantDirectSub &&
          desired == 'latino' &&
          episode != null &&
          episode.provider == 'jkanime') {
        // Usuario abrió un episodio puro JKAnime o pidió cambiar a Español Latino:
        // intentar rescate rápido de doblaje Latino en SeriesKao antes de caer a Sub.
        final skRescue = await _serieskao
            .resolveByTitleAndEpisode(
              item.title,
              episode.seasonNumber,
              episode.episodeNumber,
              onStatus: onStatus,
              preferredAudioLang: desired,
              isAnime: true,
            )
            .timeout(const Duration(seconds: 5), onTimeout: () => const []);
        if (skRescue.isNotEmpty &&
            AudioLanguagePriority.hasDesiredLanguage(
              skRescue,
              desiredLang: desired,
            )) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return AudioLanguagePriority.prioritizeSources(
            skRescue,
            desiredLang: desired,
          );
        }
      }

      // 2b. Episodio específico de TioAnime -> probar TioAnime primero (solo si no
      //     tenemos slug JKAnime explícito al pedir Sub directo).
      final hasExplicitJkSubSlug = episode != null &&
          ((episode.provider == 'jkanime' && episode.slug.contains('/')) ||
              (episode.secondaryProvider == 'jkanime' &&
                  episode.secondarySlug.contains('/')));
      if ((!wantDirectSub || !hasExplicitJkSubSlug) &&
          (episode?.provider == 'tioanime' || item.provider == 'tioanime')) {
        final tioSlug = (episode != null && episode.slug.contains('/'))
            ? episode.slug.split('/').first
            : (item.slug.isNotEmpty ? item.slug : item.title);
        final tioSources = await _tioanime.resolveEpisodeFallback(
          tioSlug,
          epNum,
          onStatus: onStatus,
        );
        if (tioSources.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return AudioLanguagePriority.prioritizeSources(
            tioSources,
            desiredLang: desired,
          );
        }
      }

      // 2c. JKAnime: usar el slug exacto de la TEMPORADA del episodio:
      //     1) `episode.secondarySlug` preservado por `mergeAnimeEpisodes`
      //     2) `episode.slug` si el episodio viene directo de JKAnime
      //     3) `item.seasonRefs` para `episode.seasonNumber`
      //     4) `item.slug` base sólo como último recurso (evita reproducir T1 en T2/T3).
      final secondaryJkPrefix = (episode != null &&
              episode.secondaryProvider == 'jkanime' &&
              episode.secondarySlug.contains('/'))
          ? episode.secondarySlug.split('/').first
          : '';
      final epSlugPrefix = secondaryJkPrefix.isNotEmpty
          ? secondaryJkPrefix
          : ((episode != null &&
                  episode.provider == 'jkanime' &&
                  episode.slug.contains('/'))
              ? episode.slug.split('/').first
              : '');
      String seasonRefJkSlug = '';
      if (epSlugPrefix.isEmpty && episode != null) {
        for (final r in item.seasonRefs) {
          if (r.seasonNumber == episode.seasonNumber &&
              r.slug.isNotEmpty &&
              (r.provider == 'jkanime' ||
                  (r.provider.isEmpty && item.provider == 'jkanime'))) {
            seasonRefJkSlug = r.slug;
            break;
          }
        }
      }
      final allowBaseSlugFallback =
          episode == null || episode.seasonNumber <= 1;
      final animeSlug = epSlugPrefix.isNotEmpty
          ? epSlugPrefix
          : (seasonRefJkSlug.isNotEmpty
              ? seasonRefJkSlug
              : (allowBaseSlugFallback
                  ? (item.slug.isNotEmpty
                      ? item.slug
                      : item.id.replaceAll('jk_', ''))
                  : ''));
      if (animeSlug.isNotEmpty) {
        final sources = await _jkanime.getEpisodeSources(
          animeSlug,
          epNum,
          onStatus: onStatus,
        );
        if (sources.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return AudioLanguagePriority.prioritizeSources(
            sources,
            desiredLang: desired,
          );
        }
      }

      // Si el usuario pidió Sub directo y JKAnime no respondió, probar SeriesKao
      // (que también suele alojar servidores Sub Español para T1/T2/T3).
      if (wantDirectSub && canTrySeriesKao) {
        final skSlug =
            episode.provider == 'serieskao' && episode.slug.contains('/')
                ? episode.slug.split('/').first
                : item.slug;
        final skItem = skSlug.isNotEmpty && skSlug != item.slug
            ? item.copyWith(slug: skSlug, provider: 'serieskao')
            : item;
        final skSubSources = await _serieskao.resolveEpisodeSources(
          skItem,
          episode,
          onStatus: onStatus,
          preferredAudioLang: desired,
        );
        if (skSubSources.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return AudioLanguagePriority.prioritizeSources(
            skSubSources,
            desiredLang: desired,
          );
        }
      }

      // 2d. Respaldo cruzado a TioAnime y PoseidonHD2 (usar título canónico,
      //     no el slug de temporada de JKAnime que pertenece a otro namespace).
      final tioBackup = await _tioanime.resolveEpisodeFallback(
        item.title,
        epNum,
        onStatus: onStatus,
      );
      if (tioBackup.isNotEmpty) {
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return AudioLanguagePriority.prioritizeSources(
          tioBackup,
          desiredLang: desired,
        );
      }

      final cpHits = await _poseidon.search(item.title);
      final cpMatch =
          _pickBestMatch(cpHits, item.title, isSeries: item.isSeries);
      if (cpMatch != null) {
        final cpRes = await _poseidon.resolveAllStreamSources(
          cpMatch,
          episode: episode,
          onStatus: onStatus,
          preferredAudioLang: desired,
        );
        if (cpRes.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return AudioLanguagePriority.prioritizeSources(
            cpRes,
            desiredLang: desired,
          );
        }
      }

      _health.recordFailure(item.title);
      return const [];
    }

    // 2.5. Si el episodio fue completado desde un proveedor alterno, respetarlo primero
    // (y si solo entregó un idioma distinto al deseado, rescatar Latino del otro proveedor).
    if (episode != null &&
        episode.provider == 'poseidon' &&
        item.provider != 'poseidon') {
      final cpHits = await _poseidon.search(item.title);
      final match = _pickBestMatch(cpHits, item.title, isSeries: true);
      if (match != null) {
        final cpSources = await _poseidon.resolveAllStreamSources(
          match,
          episode: episode,
          onStatus: onStatus,
          preferredAudioLang: desired,
        );
        if (cpSources.isNotEmpty) {
          if (AudioLanguagePriority.hasDesiredLanguage(
            cpSources,
            desiredLang: desired,
          )) {
            return AudioLanguagePriority.prioritizeSources(
              cpSources,
              desiredLang: desired,
            );
          }
          final skRescue = await _serieskao.resolveByTitleAndEpisode(
            item.title,
            episode.seasonNumber,
            episode.episodeNumber,
            onStatus: onStatus,
            preferredAudioLang: desired,
          );
          return _mergePrioritizedSources(
            skRescue,
            cpSources,
            desiredLang: desired,
          );
        }
      }
    } else if (episode != null &&
        episode.provider == 'serieskao' &&
        item.provider != 'serieskao') {
      final skSources = await _serieskao.resolveByTitleAndEpisode(
        item.title,
        episode.seasonNumber,
        episode.episodeNumber,
        onStatus: onStatus,
        preferredAudioLang: desired,
      );
      if (skSources.isNotEmpty) {
        if (AudioLanguagePriority.hasDesiredLanguage(
          skSources,
          desiredLang: desired,
        )) {
          return AudioLanguagePriority.prioritizeSources(
            skSources,
            desiredLang: desired,
          );
        }
        final cpHits = await _poseidon.search(item.title);
        final match = _pickBestMatch(cpHits, item.title, isSeries: true);
        if (match != null) {
          final cpRescue = await _poseidon.resolveAllStreamSources(
            match,
            episode: episode,
            onStatus: onStatus,
            preferredAudioLang: desired,
          );
          if (cpRescue.isNotEmpty) {
            return _mergePrioritizedSources(
              cpRescue,
              skSources,
              desiredLang: desired,
            );
          }
        }
        return AudioLanguagePriority.prioritizeSources(
          skSources,
          desiredLang: desired,
        );
      }
    }

    // 3. SeriesKao (Primario de Series) -> failover automático por episodio a PoseidonHD2!
    if (item.provider == 'serieskao' && episode != null) {
      final skSources = await _serieskao.resolveEpisodeSources(
        item,
        episode,
        onStatus: onStatus,
        preferredAudioLang: desired,
      );
      if (skSources.isNotEmpty &&
          AudioLanguagePriority.hasDesiredLanguage(
            skSources,
            desiredLang: desired,
          )) {
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return AudioLanguagePriority.prioritizeSources(
          skSources,
          desiredLang: desired,
        );
      }

      // Cross-provider failover / rescate de idioma (p. ej. si SeriesKao solo
      // tuvo Subtitulado para este capítulo, buscar Latino en PoseidonHD2).
      onStatus?.call(
        skSources.isEmpty
            ? 'Probando servidor alterno para "${item.title}" T${episode.seasonNumber}·E${episode.episodeNumber}...'
            : 'Buscando audio preferido para T${episode.seasonNumber}·E${episode.episodeNumber}...',
      );
      final cpHits = await _poseidon.search(item.title);
      final match = _pickBestMatch(cpHits, item.title, isSeries: true);
      if (match != null) {
        final cpSources = await _poseidon.resolveAllStreamSources(
          match,
          episode: episode,
          onStatus: onStatus,
          preferredAudioLang: desired,
        );
        if (cpSources.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return _mergePrioritizedSources(
            cpSources,
            skSources,
            desiredLang: desired,
          );
        }
      }

      if (skSources.isNotEmpty) {
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return AudioLanguagePriority.prioritizeSources(
          skSources,
          desiredLang: desired,
        );
      }

      _health.recordFailure(item.title);
      return [];
    }

    // 4. PoseidonHD2 / Cuevana3 -> failover automático a SeriesKao (series) o PelisFlix (cine)!
    if (item.provider == 'poseidon') {
      final cpSources = await _poseidon.resolveAllStreamSources(
        item,
        episode: episode,
        onStatus: onStatus,
        preferredAudioLang: desired,
      );
      if (cpSources.isNotEmpty) {
        final hasPreferred = AudioLanguagePriority.hasDesiredLanguage(
          cpSources,
          desiredLang: desired,
        );
        if (hasPreferred) {
          if (item.isSeries) {
            _health.recordSuccess(item.title,
                latencyMs: sw.elapsedMilliseconds);
          }
          return AudioLanguagePriority.prioritizeSources(
            cpSources,
            desiredLang: desired,
          );
        }

        // Poseidon solo encontró otro idioma (ej. Inglés/CAM o Subtitulado):
        // rescatar el idioma preferido (Latino) desde SeriesKao (series) o
        // PelisFlix (películas) y ponerlo como servidor principal.
        if (item.isSeries && episode != null) {
          onStatus?.call(
            'Buscando audio preferido para T${episode.seasonNumber}·E${episode.episodeNumber}...',
          );
          final skRescue = await _serieskao.resolveByTitleAndEpisode(
            item.title,
            episode.seasonNumber,
            episode.episodeNumber,
            onStatus: onStatus,
            preferredAudioLang: desired,
          );
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return _mergePrioritizedSources(
            skRescue,
            cpSources,
            desiredLang: desired,
          );
        }

        if (!item.isSeries) {
          onStatus?.call(
            desired == 'sub'
                ? 'Buscando audio original con subtítulos...'
                : 'Buscando audio en Español Latino...',
          );
          final pfRescue = await _rescueMovieFromPelisflix(
            item,
            onStatus: onStatus,
            desiredLang: desired,
          );
          if (pfRescue.isNotEmpty) {
            _health.recordSuccess(item.title,
                latencyMs: sw.elapsedMilliseconds);
            return _mergePrioritizedSources(
              pfRescue,
              cpSources,
              desiredLang: desired,
            );
          }
        }

        return AudioLanguagePriority.prioritizeSources(
          cpSources,
          desiredLang: desired,
        );
      }

      // Cross-provider failover para SERIES (Ep 1, 2, 3...) -> SeriesKao!
      if (item.isSeries && episode != null) {
        final skBackup = await _serieskao.resolveByTitleAndEpisode(
          item.title,
          episode.seasonNumber,
          episode.episodeNumber,
          onStatus: onStatus,
          preferredAudioLang: desired,
        );
        if (skBackup.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return AudioLanguagePriority.prioritizeSources(
            skBackup,
            desiredLang: desired,
          );
        }
        _health.recordFailure(item.title);
        return [];
      }

      // Cross-provider failover para PELÍCULAS -> PelisFlix (slug directo + búsqueda)
      if (!item.isSeries) {
        onStatus?.call('Buscando servidor alterno...');
        final pfSources = await _rescueMovieFromPelisflix(
          item,
          onStatus: onStatus,
          desiredLang: desired,
        );
        if (pfSources.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return AudioLanguagePriority.prioritizeSources(
            pfSources,
            desiredLang: desired,
          );
        }
      }
      _health.recordFailure(item.title);
      return [];
    }

    // 4b. Títulos de filmografía TMDB (`tmdb_discover`): buscan automáticamente
    //     por título en español y título original en PoseidonHD2, SeriesKao y PelisFlix.
    if (item.provider == 'tmdb_discover') {
      final titlesToTry = <String>[
        item.title,
        if (item.slug.isNotEmpty &&
            item.slug.toLowerCase() != item.title.toLowerCase())
          item.slug,
        ...aliasesForQuery(item.title),
      ];
      if (item.isSeries && episode != null) {
        for (final cand in titlesToTry) {
          final skSources = await _serieskao.resolveByTitleAndEpisode(
            cand,
            episode.seasonNumber,
            episode.episodeNumber,
            onStatus: onStatus,
            preferredAudioLang: desired,
            isAnime: item.isAnime,
          );
          if (skSources.isNotEmpty) {
            _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
            return AudioLanguagePriority.prioritizeSources(
              skSources,
              desiredLang: desired,
            );
          }
        }
      }
      for (final cand in titlesToTry) {
        onStatus?.call('Buscando "$cand" en servidores HD...');
        final cpHits = await _poseidon.search(cand);
        final match = _pickBestMatch(cpHits, cand, isSeries: item.isSeries);
        if (match != null) {
          final cpSources = await _poseidon.resolveAllStreamSources(
            match,
            episode: episode,
            onStatus: onStatus,
            preferredAudioLang: desired,
          );
          if (cpSources.isNotEmpty) {
            _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
            return AudioLanguagePriority.prioritizeSources(
              cpSources,
              desiredLang: desired,
            );
          }
        }
      }
      if (!item.isSeries) {
        for (final cand in titlesToTry) {
          final pfSources = await _rescueMovieFromPelisflix(
            VodItem(
              id: item.id,
              title: cand,
              poster: item.poster,
              year: item.year,
              isSeries: false,
              provider: 'pelisflix',
            ),
            onStatus: onStatus,
            desiredLang: desired,
          );
          if (pfSources.isNotEmpty) {
            _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
            return AudioLanguagePriority.prioritizeSources(
              pfSources,
              desiredLang: desired,
            );
          }
        }
      }
      _health.recordFailure(item.title);
      return [];
    }

    // 5. PelisFlix -> si está caído o sin idioma preferido, failover automático a SeriesKao / PoseidonHD2!
    final targetUrl = (episode != null && episode.id.startsWith('http'))
        ? episode.id
        : (item.slug.isNotEmpty
            ? item.slug
            : item.id
                .replaceAll('pf_pelicula_', '')
                .replaceAll('pf_serie_', ''));

    final pfSources = await _pelisflix.resolveAllStreamSources(
      targetUrl,
      onStatus: onStatus,
      preferredAudioLang: desired,
    );
    if (pfSources.isNotEmpty) {
      final hasPreferred = AudioLanguagePriority.hasDesiredLanguage(
        pfSources,
        desiredLang: desired,
      );
      if (hasPreferred) {
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return AudioLanguagePriority.prioritizeSources(
          pfSources,
          desiredLang: desired,
        );
      }
      if (item.isSeries && episode != null) {
        onStatus?.call(
          desired == 'sub'
              ? 'Buscando audio original con subtítulos...'
              : 'Buscando audio preferido...',
        );
        final skRescue = await _serieskao.resolveByTitleAndEpisode(
          item.title,
          episode.seasonNumber,
          episode.episodeNumber,
          onStatus: onStatus,
          preferredAudioLang: desired,
          isAnime: item.isAnime,
        );
        if (skRescue.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return _mergePrioritizedSources(
            skRescue,
            pfSources,
            desiredLang: desired,
          );
        }
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return AudioLanguagePriority.prioritizeSources(
          pfSources,
          desiredLang: desired,
        );
      }
      // Si PelisFlix solo encontró otro idioma para esta película, intentar
      // rescatar el idioma pedido desde PoseidonHD2 sin perder PelisFlix de respaldo.
      onStatus?.call(
        desired == 'sub'
            ? 'Buscando audio original con subtítulos...'
            : 'Buscando audio en Español Latino...',
      );
      final cpHits = await _poseidon.search(item.title);
      final match = _pickBestMatch(cpHits, item.title, isSeries: false);
      if (match != null) {
        final cpRescue = await _poseidon.resolveAllStreamSources(
          match,
          onStatus: onStatus,
          preferredAudioLang: desired,
        );
        if (cpRescue.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return _mergePrioritizedSources(
            cpRescue,
            pfSources,
            desiredLang: desired,
          );
        }
      }
      _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
      return AudioLanguagePriority.prioritizeSources(
        pfSources,
        desiredLang: desired,
      );
    }

    if (item.isSeries && episode != null) {
      final skBackup = await _serieskao.resolveByTitleAndEpisode(
        item.title,
        episode.seasonNumber,
        episode.episodeNumber,
        onStatus: onStatus,
        preferredAudioLang: desired,
      );
      if (skBackup.isNotEmpty) {
        _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
        return AudioLanguagePriority.prioritizeSources(
          skBackup,
          desiredLang: desired,
        );
      }
    }

    onStatus?.call('Probando servidor alterno HD...');
    final titlesToTry = <String>[
      item.title,
      ...aliasesForQuery(item.title),
    ];
    for (final candidateTitle in titlesToTry) {
      final cpHits = await _poseidon.search(candidateTitle);
      final match =
          _pickBestMatch(cpHits, candidateTitle, isSeries: item.isSeries);
      if (match != null) {
        final cpRes = await _poseidon.resolveAllStreamSources(
          match,
          episode: episode,
          onStatus: onStatus,
          preferredAudioLang: desired,
        );
        if (cpRes.isNotEmpty) {
          _health.recordSuccess(item.title, latencyMs: sw.elapsedMilliseconds);
          return AudioLanguagePriority.prioritizeSources(
            cpRes,
            desiredLang: desired,
          );
        }
      }
    }

    _health.recordFailure(item.title);
    return [];
  }

  Future<StreamSource?> resolvePlaybackSource(
    VodItem item, [
    VodEpisode? episode,
    String? preferredAudioLang,
  ]) async {
    final all = await resolveAllPlaybackSources(
      item,
      episode,
      null,
      preferredAudioLang,
    );
    return all.isNotEmpty ? all.first : null;
  }

  /// Extrae el slug de temporada exacto en JKAnime para un episodio (priorizando
  /// `episode.secondarySlug`, luego `episode.slug` de JKAnime y `item.seasonRefs`).
  @visibleForTesting
  static String resolveJkSeasonSlugForEpisode(
    VodItem item,
    VodEpisode? episode,
  ) {
    if (episode != null &&
        episode.secondaryProvider == 'jkanime' &&
        episode.secondarySlug.contains('/')) {
      final prefix = episode.secondarySlug.split('/').first.trim();
      if (prefix.isNotEmpty) return prefix;
    }
    if (episode != null &&
        episode.provider == 'jkanime' &&
        episode.slug.contains('/')) {
      final prefix = episode.slug.split('/').first.trim();
      if (prefix.isNotEmpty) return prefix;
    }
    if (episode != null) {
      for (final r in item.seasonRefs) {
        if (r.seasonNumber == episode.seasonNumber &&
            r.slug.isNotEmpty &&
            (r.provider == 'jkanime' ||
                (r.provider.isEmpty && item.provider == 'jkanime'))) {
          return r.slug.replaceFirst('jk_', '').trim();
        }
      }
    }
    if (episode == null || episode.seasonNumber <= 1) {
      if (item.provider == 'jkanime' && item.slug.isNotEmpty) {
        return item.slug.replaceFirst('jk_', '').trim();
      }
      if (item.id.startsWith('jk_')) {
        return item.id.replaceFirst('jk_', '').trim();
      }
    }
    return '';
  }

  /// Resuelve fuentes desde proveedores ALTERNOS cuando el proveedor primario
  /// respondió con servidores saturados o cortados en mitad de la reproducción.
  Future<List<StreamSource>> resolveAlternativeProviderSources(
    VodItem item, [
    VodEpisode? episode,
    void Function(String status)? onStatus,
    String? preferredAudioLang,
  ]) async {
    final desired = AudioLanguagePriority.resolveDesiredAudioLang(
      activeSessionLang: preferredAudioLang,
    );
    try {
      if (item.isAnime) {
        final epNum = episode?.episodeNumber ?? 1;
        final seasonNum = episode?.seasonNumber ?? 1;

        // 1. Si el episodio vino de SeriesKao o tiene respaldo JKAnime explícito
        //    (`secondarySlug` / `seasonRefs` por temporada), rescatar en JKAnime.
        final jkSlug = resolveJkSeasonSlugForEpisode(item, episode);
        final primaryWasJk =
            item.provider == 'jkanime' && episode?.provider != 'serieskao';
        if (jkSlug.isNotEmpty && (!primaryWasJk || desired == 'sub')) {
          final jkSources = await _jkanime.getEpisodeSources(
            jkSlug,
            epNum,
            onStatus: onStatus,
          );
          if (jkSources.isNotEmpty) {
            return AudioLanguagePriority.prioritizeSources(
              jkSources,
              desiredLang: desired,
            );
          }
        }

        // 2. Respaldo en SeriesKao (animes con doblaje Latino + JAP/Sub) cuando
        //    el primario no era SeriesKao o estamos buscando otro idioma.
        if (episode != null &&
            (item.provider != 'serieskao' ||
                episode.provider != 'serieskao')) {
          final skSources = await _serieskao.resolveByTitleAndEpisode(
            item.title,
            seasonNum,
            epNum,
            onStatus: onStatus,
            preferredAudioLang: desired,
            isAnime: true,
          );
          if (skSources.isNotEmpty) {
            return AudioLanguagePriority.prioritizeSources(
              skSources,
              desiredLang: desired,
            );
          }
        }

        // 3. TioAnime como respaldo adicional.
        final tioQuery =
            (item.provider == 'jkanime' && item.slug.isNotEmpty && seasonNum <= 1)
                ? item.slug
                : item.title;
        final tio = await _tioanime.resolveEpisodeFallback(
          tioQuery,
          epNum,
          onStatus: onStatus,
        );
        if (tio.isNotEmpty) {
          return AudioLanguagePriority.prioritizeSources(
            tio,
            desiredLang: desired,
          );
        }

        // 4. PoseidonHD2 como último respaldo.
        final cpHits = await _poseidon.search(item.title);
        final match =
            _pickBestMatch(cpHits, item.title, isSeries: item.isSeries);
        if (match != null) {
          final cpRes = await _poseidon.resolveAllStreamSources(
            match,
            episode: episode,
            onStatus: onStatus,
            preferredAudioLang: desired,
          );
          if (cpRes.isNotEmpty) {
            return AudioLanguagePriority.prioritizeSources(
              cpRes,
              desiredLang: desired,
            );
          }
        }
        return const [];
      }

      if (item.isSeries && episode != null) {
        if (item.provider == 'poseidon') {
          final sk = await _serieskao.resolveByTitleAndEpisode(
            item.title,
            episode.seasonNumber,
            episode.episodeNumber,
            onStatus: onStatus,
            preferredAudioLang: desired,
          );
          if (sk.isNotEmpty) {
            return AudioLanguagePriority.prioritizeSources(
              sk,
              desiredLang: desired,
            );
          }
        } else {
          final cpHits = await _poseidon.search(item.title);
          final match = _pickBestMatch(cpHits, item.title, isSeries: true);
          if (match != null) {
            final cpRes = await _poseidon.resolveAllStreamSources(
              match,
              episode: episode,
              onStatus: onStatus,
              preferredAudioLang: desired,
            );
            if (cpRes.isNotEmpty) {
              return AudioLanguagePriority.prioritizeSources(
                cpRes,
                desiredLang: desired,
              );
            }
          }
        }
        return const [];
      }

      // Películas: cruzar PoseidonHD2 <-> PelisFlix (también si venía de fuente directa)
      if (item.provider != 'poseidon') {
        final cpHits = await _poseidon.search(item.title);
        final match = _pickBestMatch(cpHits, item.title, isSeries: false);
        if (match != null) {
          final cpRes = await _poseidon.resolveAllStreamSources(
            match,
            onStatus: onStatus,
            preferredAudioLang: desired,
          );
          if (cpRes.isNotEmpty) {
            return AudioLanguagePriority.prioritizeSources(
              cpRes,
              desiredLang: desired,
            );
          }
        }
      }
      if (item.provider != 'pelisflix') {
        final pfRes = await _rescueMovieFromPelisflix(
          item,
          onStatus: onStatus,
          desiredLang: desired,
        );
        if (pfRes.isNotEmpty) {
          return AudioLanguagePriority.prioritizeSources(
            pfRes,
            desiredLang: desired,
          );
        }
      }
    } catch (e) {
      debugPrint('[VodCatalog] resolveAlternativeProviderSources err: $e');
    }
    return const [];
  }

  /// Extrae el slug limpio de una película (ej. `movies/1400336/la-nueva-focker`
  /// -> `la-nueva-focker`) para intentar resolución directa entre proveedores.
  @visibleForTesting
  static String extractPlainMovieSlug(String rawSlug) {
    final clean = rawSlug.trim();
    if (clean.isEmpty) return '';
    final segments = clean
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty) return '';
    final last = segments.last.split('?').first.trim();
    if (last.isEmpty || RegExp(r'^\d+$').hasMatch(last)) return '';
    return last;
  }

  /// Rescata una película desde PelisFlix (incluyendo sus espejos `pelisflix.bio`
  /// y `pelisflix1.gold`) intentando primero coincidencia directa por slug y luego
  /// por búsqueda de título, priorizando el idioma deseado (Español Latino).
  Future<List<StreamSource>> _rescueMovieFromPelisflix(
    VodItem item, {
    void Function(String status)? onStatus,
    required String desiredLang,
  }) async {
    var directSources = <StreamSource>[];
    final directSlug = extractPlainMovieSlug(item.slug);
    if (directSlug.isNotEmpty) {
      directSources = await _pelisflix.resolveAllStreamSources(
        directSlug,
        onStatus: onStatus,
        preferredAudioLang: desiredLang,
      );
      if (directSources.isNotEmpty &&
          AudioLanguagePriority.hasDesiredLanguage(
            directSources,
            desiredLang: desiredLang,
          )) {
        return directSources;
      }
    }

    final pfHits =
        await _pelisflix.search(item.title, includeDuplicateSlugs: true);
    final triedSlugs = <String>{if (directSlug.isNotEmpty) directSlug};
    final targetNorm = StreamValidator.normalizeTitle(item.title);

    // Ordenamos los resultados: primero mejor coincidencia, conservando TODOS
    // los slugs alternos del mismo título (ej. avengers-doomsday-3 cuando
    // avengers-doomsday devuelve 0 servidores).
    final candidates = <VodItem>[];
    final best = _pickBestMatch(pfHits, item.title, isSeries: false);
    if (best != null) candidates.add(best);
    for (final h in pfHits) {
      if (h.isSeries || h.slug.isEmpty) continue;
      if (candidates.any((c) => c.slug == h.slug)) continue;
      final hNorm = StreamValidator.normalizeTitle(h.title);
      if (hNorm == targetNorm ||
          (targetNorm.length >= 4 &&
              (hNorm.contains(targetNorm) || targetNorm.contains(hNorm)))) {
        candidates.add(h);
      }
    }

    for (final cand in candidates.take(4)) {
      if (!triedSlugs.add(cand.slug)) continue;
      final searchSources = await _pelisflix.resolveAllStreamSources(
        cand.slug,
        onStatus: onStatus,
        preferredAudioLang: desiredLang,
      );
      if (searchSources.isNotEmpty) {
        directSources = _mergePrioritizedSources(
          searchSources,
          directSources,
          desiredLang: desiredLang,
        );
        if (AudioLanguagePriority.hasDesiredLanguage(
          directSources,
          desiredLang: desiredLang,
        )) {
          return directSources;
        }
      }
    }
    return directSources;
  }

  static List<VodItem> _dedupeByTitle(List<VodItem> items) {
    final out = <VodItem>[];
    final seen = <String>{};
    for (final it in items) {
      if (it.poster.contains('404x.jpg')) continue;
      final norm = StreamValidator.normalizeTitle(it.title);
      final key =
          '${it.isSeries ? "s" : "m"}_${norm.isNotEmpty ? norm : it.id}';
      if (seen.add(key)) {
        out.add(it);
      }
    }
    return out;
  }

  static final RegExp _reFinalSeason = RegExp(r'\b(?:the\s+)?final\s+season\b');
  static final RegExp _reOrdSeason =
      RegExp(r'\b(\d+)(?:st|nd|rd|th)\s+season\b');
  static final RegExp _reExplicitSeason =
      RegExp(r'\b(?:t|temporada|temp|season|s)\s*(\d+)\b');
  static final RegExp _rePartSeason = RegExp(r'\b(?:part|parte|cour)\s*(\d+)$');
  static final RegExp _reRomanSeason = RegExp(r'\s+(ii|iii|iv|v|vi)$');
  static final RegExp _reTrailingDigitSeason =
      RegExp(r'^(.+\s+\S+)\s+([2-9])$');

  static final RegExp _reCanonPrefix =
      RegExp(r'^(?:t|temporada|temp|season|serie|series?)\s+\d+\s+');
  static final RegExp _reCanonFinal =
      RegExp(r'\s+(?:the\s+)?final\s+season(?:\s+(?:part|parte|cour)\s*\d+)?$');
  static final RegExp _reCanonOrd = RegExp(
      r'\s+\d+(?:st|nd|rd|th)\s+season(?:\s+(?:part|parte|cour)\s*\d+)?$');
  static final RegExp _reCanonExplicit = RegExp(
      r'\s+(?:t|temporada|temp|season|s)\s*\d+(?:\s+(?:part|parte|cour)\s*\d+)?$');
  static final RegExp _reCanonPart = RegExp(r'\s+(?:part|parte|cour)\s*\d+$');
  static final RegExp _reCanonLang = RegExp(
      r'\s+(?:audio\s+latino|espanol\s+latino|latino|sub\s+espanol|subtitulado|castellano|doblaje|dub|sub)$');
  static final RegExp _reCanonMovieSuffix = RegExp(
      r'\b(?:the\s+movie|la\s+pelicula|pelicula|movie|film|gekijouban)\b');
  static final RegExp _reCanonTv = RegExp(r'\s+tv$');
  static final RegExp _reCanonSpaces = RegExp(r'\s+');
  static final RegExp _reCanonRoman =
      RegExp(r'^(.{3,}?)\s+(?:ii|iii|iv|v|vi)$');
  static final RegExp _reCanonDigit = RegExp(r'^(\S+\s+.+?)\s+[2-9]$');

  static String _normalizeMovieCanonical(String rawNorm) {
    var m = rawNorm;
    for (var i = 0; i < 2; i++) {
      final before = m;
      m = m
          .replaceFirst(_reCanonLang, ' ')
          .replaceAll(_reCanonMovieSuffix, ' ')
          .replaceAll(_reCanonSpaces, ' ')
          .trim();
      if (m == before) break;
    }
    return m.length >= 3 ? m : rawNorm;
  }

  /// Extrae un nombre de archivo de póster TMDB estable (`abc123xyz.jpg`) para
  /// detectar películas duplicadas cuando dos proveedores usan títulos distintos
  /// (p. ej. Romaji vs Español) pero comparten exactamente el mismo póster TMDB.
  static String? _tmdbPosterFileKey(String posterUrl) {
    final trimmed = posterUrl.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (!lower.contains('tmdb.org/t/p/') && !lower.contains('/t/p/')) {
      return null;
    }
    final withoutQuery = trimmed.split('?').first;
    final lastSlash = withoutQuery.lastIndexOf('/');
    if (lastSlash < 0 || lastSlash + 1 >= withoutQuery.length) return null;
    final file = withoutQuery.substring(lastSlash + 1).toLowerCase();
    if (file.length < 12 ||
        file.contains('404x') ||
        file.contains('placeholder') ||
        file.contains('no-poster')) {
      return null;
    }
    return file;
  }

  /// Extrae el número de temporada implícito en un título de serie o anime
  /// ("2nd Season" -> 2, "Temporada 3" -> 3, "T4" -> 4, "Final Season" -> 99,
  ///  "Overlord III" -> 3, base sin sufijo -> 1).
  static int extractSeasonNumber(String title) {
    final norm = StreamValidator.normalizeTitle(title);
    if (norm.isEmpty) return 1;

    if (_reFinalSeason.hasMatch(norm)) return 99;

    final ord = _reOrdSeason.firstMatch(norm);
    if (ord != null) {
      final base = int.tryParse(ord.group(1)!) ?? 1;
      final part = _rePartSeason.firstMatch(norm);
      if (part != null) {
        final pNum = int.tryParse(part.group(1)!) ?? 1;
        // Distingue "2nd Season Part 2" de "2nd Season" usando centinela >= 1000
        // (jamás colisiona con temporadas reales 10..98 y se compacta al agrupar).
        if (pNum > 1) return 1000 + base * 10 + pNum;
      }
      return base;
    }

    final explicit = _reExplicitSeason.firstMatch(norm);
    if (explicit != null) {
      final base = int.tryParse(explicit.group(1)!) ?? 1;
      final part = _rePartSeason.firstMatch(norm);
      if (part != null) {
        final pNum = int.tryParse(part.group(1)!) ?? 1;
        if (pNum > 1) return 1000 + base * 10 + pNum;
      }
      return base;
    }

    final part = _rePartSeason.firstMatch(norm);
    if (part != null) return int.tryParse(part.group(1)!) ?? 1;

    final roman = _reRomanSeason.firstMatch(norm);
    if (roman != null && norm.length > roman.group(1)!.length + 3) {
      return switch (roman.group(1)) {
        'ii' => 2,
        'iii' => 3,
        'iv' => 4,
        'v' => 5,
        'vi' => 6,
        _ => 1,
      };
    }

    final trailingDigit = _reTrailingDigitSeason.firstMatch(norm);
    if (trailingDigit != null) {
      return int.tryParse(trailingDigit.group(2)!) ?? 1;
    }
    return 1;
  }

  /// Clave canónica para AGRUPAR temporadas: normaliza el título y le quita
  /// sufijos/prefijos de temporada ("T2", "Temporada 3", "Season 2", "S2",
  /// "2nd Season", "3rd Season", "Part 2", "The Final Season", "II/III/IV",
  /// o dígito final "2..9" en títulos multi-palabra) para que todas las
  /// temporadas del mismo show aparezcan en UNA sola tarjeta.
  /// Las películas conservan su título completo para no colapsar secuelas.
  static bool _isExplicitLiveAction(VodItem it) {
    if (it.isAnime) return false;
    final slug = it.slug.toLowerCase();
    final title = it.title.toLowerCase();
    return RegExp(r'(?:^|[-_/])live(?:$|[-_/]|action)').hasMatch(slug) ||
        title.contains('live action') ||
        title.contains('live-action');
  }

  /// Evita colisionar una adaptación Live Action (p. ej. One Piece 2023)
  /// con el Anime original (One Piece 1999) cuando comparten el mismo nombre.
  static bool _isLiveActionVsAnimeMismatch(VodItem a, VodItem b) {
    if (_isExplicitLiveAction(a) != _isExplicitLiveAction(b)) return true;
    if (a.isAnime == b.isAnime) return false;
    final ya = int.tryParse(a.year.trim());
    final yb = int.tryParse(b.year.trim());
    if (ya != null && yb != null && (ya - yb).abs() >= 3) return true;
    return false;
  }

  static String canonicalShowKey(VodItem it) {
    final rawNorm = StreamValidator.normalizeTitle(it.title);
    // Unificar series de anime y series generales del mismo show bajo 's',
    // películas bajo 'm', y adaptaciones Live Action explícitas (`one-piece-live`)
    // bajo 'l' para que jamás colisionen con el anime original.
    final kind = !it.isSeries ? 'm' : (_isExplicitLiveAction(it) ? 'l' : 's');
    final aliasId = _canonicalAliasGroupId(it.title);
    if (!it.isSeries) {
      if (aliasId != null) return '${kind}_$aliasId';
      final movieKey = _normalizeMovieCanonical(rawNorm);
      return '${kind}_${movieKey.isNotEmpty ? movieKey : it.id}';
    }
    if (aliasId != null && kind == 's') {
      return '${kind}_$aliasId';
    }

    var norm = rawNorm;
    // Repetir hasta 3 pasadas para limpiar idioma + compuestos como
    // "Jujutsu Kaisen 2nd Season (Latino)" o "Season 3 Part 2".
    for (var i = 0; i < 3; i++) {
      final before = norm;
      norm = norm
          .replaceFirst(_reCanonLang, ' ')
          .replaceFirst(_reCanonPrefix, ' ')
          .replaceFirst(_reCanonFinal, ' ')
          .replaceFirst(_reCanonOrd, ' ')
          .replaceFirst(_reCanonExplicit, ' ')
          .replaceFirst(_reCanonPart, ' ')
          .replaceFirst(_reCanonTv, ' ')
          .replaceAll(_reCanonSpaces, ' ')
          .trim();
      if (norm == before) break;
    }

    // Numerales romanos de temporada al final (II, III, IV, V, VI) si hay base >= 3 chars
    final romanMatch = _reCanonRoman.firstMatch(norm);
    if (romanMatch != null) {
      norm = romanMatch.group(1)!.trim();
    }

    // Dígito final de temporada (2..9) solo en títulos de >=2 palabras (ej. "5 toubun no hanayome 2")
    final digitMatch = _reCanonDigit.firstMatch(norm);
    if (digitMatch != null) {
      norm = digitMatch.group(1)!.trim();
    }

    if (norm.isEmpty) norm = rawNorm;
    final strippedAliasId = _canonicalAliasGroupId(norm);
    if (strippedAliasId != null && kind == 's') {
      return '${kind}_$strippedAliasId';
    }
    return '${kind}_${norm.isNotEmpty ? norm : it.id}';
  }

  /// Agrupa una lista de resultados (búsquedas o rieles) sin estado global,
  /// eligiendo como base la temporada menor (T1) y conservando todas las
  /// temporadas hermanas dentro de `seasonRefs` + unión de episodios.
  static List<VodItem> groupByShowStateless(List<VodItem> items) {
    final buckets = <List<VodItem>>[];
    final byKey = <String, int>{};
    final movieByPoster = <String, int>{};
    for (final it in items) {
      if (it.poster.contains('404x.jpg')) continue;
      final key = canonicalShowKey(it);
      final posterKey = !it.isSeries ? _tmdbPosterFileKey(it.poster) : null;
      var idx = byKey[key];
      if (idx == null && posterKey != null) {
        idx = movieByPoster[posterKey];
      }
      if (idx == null) {
        final newIdx = buckets.length;
        byKey[key] = newIdx;
        if (posterKey != null) movieByPoster[posterKey] = newIdx;
        buckets.add([it]);
      } else if (_isLiveActionVsAnimeMismatch(buckets[idx].first, it)) {
        final altKey = '${key}_${it.isAnime ? "anime" : "live"}';
        final altIdx = byKey[altKey];
        if (altIdx == null) {
          byKey[altKey] = buckets.length;
          buckets.add([it]);
        } else {
          buckets[altIdx].add(it);
        }
      } else {
        byKey.putIfAbsent(key, () => idx!);
        if (posterKey != null) movieByPoster.putIfAbsent(posterKey, () => idx!);
        buckets[idx].add(it);
      }
    }

    final out = <VodItem>[];
    for (final bucket in buckets) {
      if (bucket.length == 1) {
        out.add(bucket.first);
        continue;
      }
      if (bucket.any((e) => e.isSeries)) {
        bucket.sort((a, b) {
          final c = VodItem.compareSeasonChrono(
            extractSeasonNumber(a.title),
            extractSeasonNumber(b.title),
          );
          if (c != 0) return c;
          final ya = int.tryParse(a.year.trim()) ?? 9999;
          final yb = int.tryParse(b.year.trim()) ?? 9999;
          return ya.compareTo(yb);
        });
      }
      var acc = bucket.first;
      for (var i = 1; i < bucket.length; i++) {
        acc = _mergeShowPair(acc, bucket[i]);
      }
      out.add(acc);
    }
    // TioAnime no expone tipo Película vs Serie en sus tarjetas de búsqueda:
    // si otro proveedor (Poseidon/JKAnime/PelisFlix) ya clasificó la misma
    // película (incluso con sufijos "Movie"/"La Película"), descartamos el clon
    // mal clasificado.
    final knownMovieKeys = <String>{
      for (final m in out)
        if (!m.isSeries)
          _normalizeMovieCanonical(StreamValidator.normalizeTitle(m.title)),
    }..remove('');
    final knownMovieSubtitles = <String>{
      for (final m in out)
        if (!m.isSeries && m.title.contains(':'))
          _normalizeMovieCanonical(
            StreamValidator.normalizeTitle(m.title.split(':').last),
          ),
    }..removeWhere((s) => s.length < 5);
    if (knownMovieKeys.isNotEmpty) {
      out.removeWhere((it) {
        if (it.provider != 'tioanime' || !it.isSeries) return false;
        final rawNorm = StreamValidator.normalizeTitle(it.title);
        final movieNorm = _normalizeMovieCanonical(rawNorm);
        if (knownMovieKeys.contains(movieNorm) ||
            knownMovieKeys.contains(rawNorm)) {
          return true;
        }
        if (_looksLikeMovieTitle(it.title)) {
          if (knownMovieSubtitles.any((sub) => rawNorm.contains(sub))) {
            return true;
          }
          // Ej. "Naruto: Shippuuden Movie 7 - The Last" vs "The Last: Naruto la película"
          final tokens = movieNorm
              .split(' ')
              .where((tk) =>
                  tk.length >= 4 && tk != 'shippuden' && tk != 'shippuuden')
              .toSet();
          if (tokens.length >= 2 &&
              knownMovieKeys.any(
                (km) => tokens.where((tk) => km.contains(tk)).length >= 2,
              )) {
            return true;
          }
        }
        return false;
      });
    }
    return out;
  }

  /// Fusiona dos entradas del mismo show eligiendo siempre como tarjeta base la
  /// de temporada más baja (p. ej. T1 sobre T2) y, en empate de temporada para
  /// Anime, priorizando JKAnime como autoridad al corriente mientras conserva
  /// año, rating, póster y temporadas hermanas de ambos proveedores.
  /// Para películas, prioriza el proveedor con Audio Latino / Sub (Poseidon/PelisFlix)
  /// sobre un clon Sub-only (JKAnime/TioAnime).
  static VodItem _mergeShowPair(VodItem a, VodItem b) {
    if (!a.isSeries && !b.isSeries) {
      final aHasLatino = a.genre.toLowerCase().contains('latino');
      final bHasLatino = b.genre.toLowerCase().contains('latino');
      final bBetterMovie = (bHasLatino && !aHasLatino) ||
          (aHasLatino == bHasLatino && a.poster.isEmpty && b.poster.isNotEmpty);
      final base = bBetterMovie ? b : a;
      final sibling = bBetterMovie ? a : b;
      return base.groupedWithSiblingItem(
        sibling,
        baseSeasonNumber: 1,
        siblingSeasonNumber: 1,
      );
    }
    final sa = extractSeasonNumber(a.title);
    final sb = extractSeasonNumber(b.title);
    final cmp = VodItem.compareSeasonChrono(sb, sa);
    final bIsAuthoritativeJk = cmp == 0 &&
        b.provider == 'jkanime' &&
        b.isAnime &&
        a.provider != 'jkanime';
    final bIsBetterBase = cmp < 0 ||
        bIsAuthoritativeJk ||
        (cmp == 0 && a.poster.isEmpty && b.poster.isNotEmpty);
    final base = bIsBetterBase ? b : a;
    final sibling = bIsBetterBase ? a : b;
    final baseSeason = bIsBetterBase ? sb : sa;
    final siblingSeason = bIsBetterBase ? sa : sb;
    return base.groupedWithSiblingItem(
      sibling,
      baseSeasonNumber: baseSeason,
      siblingSeasonNumber: siblingSeason,
    );
  }

  /// Calcula recomendaciones semánticas reales para "Títulos Similares":
  /// prioriza mismo formato (Cine/Serie/Anime), géneros compartidos y tokens
  /// de franquicia, excluyendo el mismo show (`canonicalShowKey`) de otro proveedor.
  static List<VodItem> findSimilarItems(
    VodItem target,
    Iterable<VodItem> pool, {
    int limit = 10,
  }) {
    final targetKey = canonicalShowKey(target);
    final targetGenres = target.genre
        .toLowerCase()
        .split(RegExp(r'[,·/|]+'))
        .map((g) => g.trim())
        .where((g) =>
            g.length >= 3 &&
            g != 'latino' &&
            g != 'sub' &&
            g != 'sub espanol' &&
            g != 'sub español' &&
            g != 'serie' &&
            g != 'pelicula' &&
            g != 'película' &&
            g != 'anime')
        .toSet();
    final targetWords = StreamValidator.normalizeTitle(target.title)
        .split(' ')
        .where((w) => w.length >= 4)
        .toSet();

    final seenKeys = <String>{targetKey};
    final scored = <(int score, int order, VodItem item)>[];
    var idx = 0;
    for (final c in pool) {
      if (c.id == target.id) continue;
      final cKey = canonicalShowKey(c);
      if (!seenKeys.add(cKey)) continue;
      var score = 0;
      if (c.isSeries == target.isSeries) score += 3;
      if (c.isAnime == target.isAnime) score += 4;
      if (targetGenres.isNotEmpty) {
        final cg = c.genre.toLowerCase();
        for (final g in targetGenres) {
          if (cg.contains(g)) score += 3;
        }
      }
      if (targetWords.isNotEmpty) {
        final ct = StreamValidator.normalizeTitle(c.title);
        for (final w in targetWords) {
          if (ct.contains(w)) score += 2;
        }
      }
      if (c.poster.isNotEmpty) score += 1;
      scored.add((score, idx++, c));
    }
    scored.sort((a, b) {
      final s = b.$1.compareTo(a.$1);
      return s != 0 ? s : a.$2.compareTo(b.$2);
    });
    return scored.take(limit).map((e) => e.$3).toList();
  }

  /// Estado global de agrupación entre páginas (se reinicia en page 1).
  /// Se nombrespacea por stream ('series'/'anime') para que el scroll
  /// infinito de una pestaña no se coma entradas de la otra.
  final Set<String> _vistosAgrupados = <String>{};

  /// Dedupe AGRUPANDO por show canónico: la primera entrada (o la de menor
  /// temporada en la página) es la base y conserva tanto episodios como
  /// referencias de slug de todas las temporadas hermanas (`seasonRefs`).
  /// [reset] limpia el estado de ese stream (llamar true solo en page 1).
  List<VodItem> _dedupeGroupedByShow(List<VodItem> items,
      {bool reset = false, String stream = 'default'}) {
    if (reset) _vistosAgrupados.removeWhere((k) => k.startsWith('$stream|'));
    final out = <VodItem>[];
    final byKey = <String, int>{}; // key -> índice en out
    for (final it in items) {
      if (it.poster.contains('404x.jpg')) continue;
      final key = canonicalShowKey(it);
      final namespaced = '$stream|$key';
      final idx = byKey[key];
      if (idx == null) {
        if (_vistosAgrupados.contains(namespaced)) continue; // ya mostrado
        _vistosAgrupados.add(namespaced);
        byKey[key] = out.length;
        out.add(it);
      } else {
        out[idx] = _mergeShowPair(out[idx], it);
      }
    }
    return out;
  }

  static VodItem? _pickBestMatch(
    List<VodItem> candidates,
    String targetTitle, {
    required bool isSeries,
  }) {
    if (candidates.isEmpty) return null;
    final normTarget = StreamValidator.normalizeTitle(targetTitle);
    final filtered = candidates.where((c) => c.isSeries == isSeries).toList();
    final pool = filtered.isNotEmpty ? filtered : candidates;
    for (final c in pool) {
      if (StreamValidator.normalizeTitle(c.title) == normTarget) return c;
    }
    for (final c in pool) {
      final nt = StreamValidator.normalizeTitle(c.title);
      if (nt.contains(normTarget) || normTarget.contains(nt)) return c;
    }
    return null;
  }
}
