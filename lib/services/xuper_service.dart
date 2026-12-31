import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'artwork_cache_service.dart';
import 'cuevana_poseidon_service.dart';
import 'fullscreen_playback_coordinator.dart';
import 'inutix_tv_catalog_cache_client.dart';
import 'jkanime_service.dart';
import 'live_tv_sync_service.dart';
import 'my_list_service.dart';
import 'pelisflix_service.dart';
import 'remote_catalog_service.dart';
import 'remote_providers_config.dart';
import 'series_health_service.dart';
import 'serieskao_service.dart';
import 'stream_validator.dart';
import 'tv_taste_profile_service.dart';
import 'vod_catalog_service.dart' show VodCatalogService;
import 'watch_history.dart';

/// Servicio central reactivo de datos de InútilTV v3.3 (`ChangeNotifier`).
///
/// Anti-Mod: 100% de los canales de TV en Vivo, espejos VOD y Anime se reciben
/// exclusivamente desde el servidor con licencia activa (`GET /v1/tv/live/catalog`
/// y `GET /v1/tv/resolver-config`), sin semillas empaquetadas ni dominios
/// hardcodeados en el APK.
/// - **Personalización viva**: escucha cambios de `WatchHistory`, `MyListService` y
///   `TvTasteProfileService` para re-rankear Novedades, Hero y rieles por usuario,
///   excluir vistos/abandonados y rotar sin repetición.
class XuperService extends ChangeNotifier {
  static final XuperService _instance = XuperService._internal();
  factory XuperService() => _instance;
  XuperService._internal() {
    RemoteProvidersConfig.instance.addListener(_onRemoteProvidersConfigChanged);
    RemoteProvidersConfig.instance.registerAuthRevokedPurger(
      'xuper_service',
      clearAllLicensedData,
    );
  }

  bool _refreshTriggeredFromConfig = false;

  void _onRemoteProvidersConfigChanged() {
    _featuredCache.clear();
    if (_initialized) {
      _updateCategories();
      if (RemoteProvidersConfig.instance.hasAnyProviderMirrors &&
          !_refreshTriggeredFromConfig &&
          (_allChannels.isEmpty ||
              (_liveMovies.isEmpty &&
                  _liveSeries.isEmpty &&
                  _liveAnime.isEmpty))) {
        _refreshTriggeredFromConfig = true;
        unawaited(_refreshLiveCatalogInBackground());
        unawaited(_syncLiveTvInBackground());
      } else if (!RemoteProvidersConfig.instance.hasAnyProviderMirrors) {
        _refreshTriggeredFromConfig = false;
      }
    }
    notifyListeners();
  }

  /// Purga en memoria todos los canales Live TV y catálogos VOD/Anime cuando
  /// el servidor rechaza la licencia (`401`/`403`) o se cierra sesión.
  Future<void> clearAllLicensedData() async {
    _allChannels = [];
    _liveMovies = [];
    _trendingMovies = [];
    _classicMovies = [];
    _liveSeries = [];
    _latestSeries = [];
    _liveAnime = [];
    _tasteBonusItems = [];
    _vodCategories = {};
    _featuredCache.clear();
    _liveCatalogLoaded = false;
    _refreshTriggeredFromConfig = false;
    notifyListeners();
  }

  bool _initialized = false;
  bool _liveCatalogLoaded = false;
  bool _tasteListenersAttached = false;
  bool _pendingTasteRecompute = false;
  Future<void>? _initFuture;
  Timer? _recomputeDebounce;
  String _lastFetchedTasteSignature = '';
  final Map<int, List<VodItem>> _featuredCache = {};

  List<Channel> _allChannels = [];
  List<VodItem> _liveMovies = [];
  List<VodItem> _trendingMovies = [];
  List<VodItem> _classicMovies = [];
  List<VodItem> _liveSeries = [];
  List<VodItem> _latestSeries = [];
  List<VodItem> _liveAnime = [];
  List<VodItem> _tasteBonusItems = [];
  Map<String, List<VodItem>> _vodCategories = {};

  bool get liveCatalogLoaded => _liveCatalogLoaded;

  Future<void> initialize() {
    if (_initialized) return Future.value();
    return _initFuture ??= _initializeInternal();
  }

  void _ensureTasteListeners() {
    if (_tasteListenersAttached) return;
    _tasteListenersAttached = true;
    WatchHistory().addListener(_onUserTasteSignalChanged);
    MyListService.instance.addListener(_onUserTasteSignalChanged);
    TvTasteProfileService.instance.addListener(_onUserTasteSignalChanged);
    FullscreenPlaybackCoordinator.instance.isActive
        .addListener(_onFullscreenPlaybackChanged);
  }

  void _onFullscreenPlaybackChanged() {
    if (!FullscreenPlaybackCoordinator.instance.isActive.value &&
        _pendingTasteRecompute) {
      _pendingTasteRecompute = false;
      _onUserTasteSignalChanged();
    }
  }

  void _onUserTasteSignalChanged() {
    _featuredCache.clear();
    if (!_initialized) return;
    // Durante reproducción en pantalla completa, posponer el re-ranking del
    // catálogo oculto hasta salir del reproductor para jamás congelar el hilo
    // UI/video en mitad de una película o episodio.
    if (FullscreenPlaybackCoordinator.instance.isActive.value) {
      _recomputeDebounce?.cancel();
      _pendingTasteRecompute = true;
      return;
    }
    _recomputeDebounce?.cancel();
    _recomputeDebounce = Timer(const Duration(milliseconds: 350), () {
      if (FullscreenPlaybackCoordinator.instance.isActive.value) {
        _pendingTasteRecompute = true;
        return;
      }
      _updateCategories(recordImpressions: false);
      notifyListeners();
      // Si el top de géneros cambió, traer catálogo fresco de esos géneros en fondo
      final sig = _currentTasteFetchSignature();
      if (sig.isNotEmpty && sig != _lastFetchedTasteSignature) {
        unawaited(_fetchTasteTargetedCatalog());
      }
    });
  }

  String _currentTasteFetchSignature() {
    final top = TvTasteProfileService.instance.computeSummary().topGenres(2);
    if (top.isEmpty) return '';
    return top.map((e) => e.key).join(',');
  }

  /// Reconstruye inmediatamente los rieles personalizados (por ejemplo tras
  /// restaurar un respaldo en la nube al reinstalar).
  void rebuildRecommendations({bool forceShuffle = false}) {
    if (forceShuffle) {
      TvTasteProfileService.instance.bumpSession(persist: false);
    }
    _updateCategories(
        forceShuffle: forceShuffle, recordImpressions: forceShuffle);
    notifyListeners();
    if (_liveCatalogLoaded) {
      unawaited(_fetchTasteTargetedCatalog());
    }
  }

  Future<void> _initializeInternal() async {
    try {
      _ensureTasteListeners();

      // Cargar historial, Mi Lista y perfil de gustos ANTES del primer armado
      // para que Home y Novedades nazcan personalizados desde el arranque.
      await Future.wait([
        WatchHistory().load(),
        MyListService.instance.load(),
        TvTasteProfileService.instance.load(),
        DeadStreamRegistry.instance.load(),
      ]);

      // 1. Cargar catálogo de TV en Vivo únicamente desde la caché local
      //    asociada a una sesión autenticada (sin semilla empaquetada en APK).
      final channels = <Channel>[];
      try {
        final remoteCached =
            await RemoteCatalogService.instance.loadCachedLiveChannels();
        if (remoteCached.isNotEmpty) {
          channels.addAll(remoteCached);
        }
      } catch (e) {
        debugPrint('[XuperService] Error leyendo caché remota live: $e');
      }

      _allChannels = [
        for (final ch in channels)
          Channel(
            id: ch.id,
            name: ch.name,
            logo: ch.logo,
            group: ch.group,
            country: ch.country,
            nsfw: ch.nsfw,
            sources: DeadStreamRegistry.instance.orderHealthyFirst(
              ch.sources,
              dropDeadIfHealthyExists: true,
            ),
          ),
      ];

      // 2. Sin catálogos empaquetados ni fallbacks hardcodeados en el APK:
      //    Cine, Series y Anime llegan únicamente con licencia activa.
      _classicMovies = [];
      _liveMovies = [];
      _liveSeries = [];
      _liveAnime = [];

      _updateCategories(recordImpressions: false);
      _initialized = true;
      notifyListeners();

      // 3. Cargar catálogo en vivo + auto-sincronizar TV en Vivo autenticada en background
      unawaited(_refreshLiveCatalogInBackground());
      unawaited(_syncLiveTvInBackground());
    } catch (e) {
      debugPrint('[XuperService] Error general en initialize: $e');
      _initFuture = null;
    }
  }

  /// Fuerza recarga de estrenos, series, anime, reglas remotas VOD (`vodOverrides`
  /// y `hostHeaderRules`) y canales de TV desde la red, limpiando cachés viejas
  /// de servidores para aplicar correcciones sin reinstalar la app.
  Future<void> refreshLiveCatalog({bool forceShuffle = false}) async {
    if (forceShuffle) {
      TvTasteProfileService.instance.bumpSession(persist: true);
    }
    VodCatalogService().clearResolutionCaches();
    await Future.wait([
      RemoteProvidersConfig.instance.loadAndRefresh(force: true),
      RemoteCatalogService.instance.loadAndRefreshVodHealth(force: true),
      InutixTvCatalogCacheClient.instance
          .lookupVerifiedSection('home', forceRefresh: true),
      _refreshLiveCatalogInBackground(forceShuffle: forceShuffle),
      _syncLiveTvInBackground(forceRefresh: true),
    ]);
    if (forceShuffle) {
      _updateCategories(forceShuffle: true, recordImpressions: true);
      notifyListeners();
    }
  }

  void _updateCategories({
    bool forceShuffle = false,
    bool recordImpressions = false,
  }) {
    _featuredCache.clear();
    final map = <String, List<VodItem>>{};
    final taste = TvTasteProfileService.instance;
    final summary = taste.computeSummary();
    final history = WatchHistory().items;
    final completedIds = taste.completedIdSet(history: history);
    final genreCache = <String, List<String>>{};
    final myList = MyListService.instance.items;
    final sessionSeed = taste.sessionCounter +
        (forceShuffle ? (DateTime.now().millisecondsSinceEpoch % 997) : 0);

    final allItems = <VodItem>[
      ..._tasteBonusItems,
      ..._trendingMovies,
      ..._liveMovies,
      ..._latestSeries,
      ..._liveSeries,
      ..._liveAnime,
      ..._classicMovies,
    ];

    final uniquePool = SeriesHealthService.instance.filterAndRankItems(
      VodCatalogService.groupByShowStateless(
        allItems.where((item) => item.id.isNotEmpty).toList(),
      ),
    );

    final usedInTopRails = <String>{};

    // 1. Novedades 100% dinámicas para ti (re-rankeadas por género, formato,
    //    audio preferido, búsquedas y exclusión de terminados/abandonados)
    final novedadesPool = SeriesHealthService.instance.filterAndRankItems(
      VodCatalogService.groupByShowStateless([
        ..._tasteBonusItems,
        ..._trendingMovies,
        ..._latestSeries,
        ..._liveMovies,
        ..._liveSeries,
        ..._liveAnime,
      ].where((it) => it.id.isNotEmpty).toList()),
    );

    final novedades = _rankItems(
      novedadesPool,
      summary: summary,
      history: history,
      completedIds: completedIds,
      genreCache: genreCache,
      excludeCompletedOrAbandoned: true,
      seed: sessionSeed + 17,
      shuffleTopBand: forceShuffle,
    ).take(18).toList();

    if (novedades.isNotEmpty) {
      map['Novedades para ti'] = InutixTvCatalogCacheClient.instance
          .prioritizeVerified(
            novedades,
            section: 'home',
            prependMissingVerified: true,
          )
          .take(18)
          .toList();
      usedInTopRails
          .addAll(map['Novedades para ti']!.take(10).map((e) => e.id));
    }

    // 2. Recomendaciones contextuales: hasta 2 anclas distintas
    //    "Porque viste [Serie/Película]" (excluyendo títulos abandonados rápido)
    if (history.isNotEmpty) {
      final anchors = <WatchProgress>[];
      final seenAnchorFormats = <String>{};
      for (final h in history) {
        if (anchors.length >= 2) break;
        final asVod = h.toVodItem();
        if (taste.isRecentlyAbandoned(asVod)) continue;
        final fmt = TvTasteProfileService.formatOf(asVod);
        if (anchors.isEmpty || !seenAnchorFormats.contains(fmt)) {
          anchors.add(h);
          seenAnchorFormats.add(fmt);
        }
      }

      for (final anchor in anchors) {
        final anchorVod = anchor.toVodItem();
        final targetGenres =
            taste.resolveGenresForItem(anchorVod, cache: genreCache).toSet();

        final candidates = uniquePool.where((item) {
          if (item.id == anchor.id) return false;
          if (taste.shouldExcludeFromDiscovery(
            item,
            history: history,
            completedIds: completedIds,
          )) {
            return false;
          }
          if (anchor.isAnime && !item.isAnime) return false;
          if (targetGenres.isEmpty) {
            return item.isSeries == anchor.isSeries &&
                item.isAnime == anchor.isAnime;
          }
          final itemGenres =
              taste.resolveGenresForItem(item, cache: genreCache).toSet();
          if (itemGenres.intersection(targetGenres).isNotEmpty) return true;
          // Fallback suave mismo formato si pocos títulos comparten género exacto
          return item.isSeries == anchor.isSeries &&
              item.isAnime == anchor.isAnime;
        }).toList();

        final rankedBecause = _rankItems(
          candidates,
          summary: summary,
          history: history,
          completedIds: completedIds,
          genreCache: genreCache,
          excludeCompletedOrAbandoned: true,
          seed: sessionSeed + anchor.id.hashCode,
          shuffleTopBand: forceShuffle,
          boostGenres: targetGenres,
        );

        if (rankedBecause.length >= 4) {
          final displayTitle = anchor.title.length > 22
              ? '${anchor.title.substring(0, 22)}…'
              : anchor.title;
          final key = 'Porque viste $displayTitle';
          if (!map.containsKey(key)) {
            final slice = rankedBecause.take(18).toList();
            map[key] = slice;
            usedInTopRails.addAll(slice.take(6).map((e) => e.id));
          }
        }
      }
    }

    // 3. Recomendación personalizada principal: "Especialmente para ti"
    final recommended = _buildPersonalizedRecommendations(
      pool: uniquePool,
      history: history,
      completedIds: completedIds,
      genreCache: genreCache,
      myList: myList,
      summary: summary,
      excludeIds: usedInTopRails,
      seed: sessionSeed + 41,
      shuffle: forceShuffle,
    );
    if (recommended.isNotEmpty) {
      map['Especialmente para ti'] = recommended.take(18).toList();
      usedInTopRails.addAll(recommended.take(8).map((e) => e.id));
    }

    // 4. Descubrimiento Dinámico / Joyas Ocultas (rotación anti-repetición)
    final discoveryCandidates = uniquePool
        .where((it) =>
            !usedInTopRails.contains(it.id) &&
            !taste.shouldExcludeFromDiscovery(
              it,
              history: history,
              completedIds: completedIds,
            ))
        .toList();
    final discoveries = _rankItems(
      discoveryCandidates.isNotEmpty ? discoveryCandidates : uniquePool,
      summary: summary,
      history: history,
      completedIds: completedIds,
      genreCache: genreCache,
      excludeCompletedOrAbandoned: false,
      seed: sessionSeed + DateTime.now().hour * 31,
      shuffleTopBand: true,
    ).take(16).toList();
    if (discoveries.isNotEmpty) {
      map['Descubrimientos de la Semana'] = discoveries;
    }

    // 5. Rieles de catálogo re-rankeados según gustos + orden adaptativo por formato
    final trendingSource =
        _trendingMovies.isNotEmpty ? _trendingMovies : _liveMovies;
    final trendingRanked = _rankItems(
      trendingSource,
      summary: summary,
      history: history,
      completedIds: completedIds,
      genreCache: genreCache,
      excludeCompletedOrAbandoned: false,
      seed: sessionSeed + 71,
      shuffleTopBand: forceShuffle,
    ).take(18).toList();

    final moviesRanked = _rankItems(
      _liveMovies,
      summary: summary,
      history: history,
      completedIds: completedIds,
      genreCache: genreCache,
      excludeCompletedOrAbandoned: false,
      seed: sessionSeed + 83,
      shuffleTopBand: forceShuffle,
    ).take(18).toList();

    final seriesPool = VodCatalogService.groupByShowStateless([
      ..._latestSeries,
      ..._liveSeries,
      ..._tasteBonusItems.where((v) => v.isSeries && !v.isAnime),
    ]);
    final seriesRanked = _rankItems(
      seriesPool.isNotEmpty ? seriesPool : _liveSeries,
      summary: summary,
      history: history,
      completedIds: completedIds,
      genreCache: genreCache,
      excludeCompletedOrAbandoned: false,
      seed: sessionSeed + 97,
      shuffleTopBand: forceShuffle,
    ).take(18).toList();

    final animePool = VodCatalogService.groupByShowStateless([
      ..._liveAnime,
      ..._tasteBonusItems.where((v) => v.isAnime),
    ]);
    final animeRanked = _rankItems(
      animePool.isNotEmpty ? animePool : _liveAnime,
      summary: summary,
      history: history,
      completedIds: completedIds,
      genreCache: genreCache,
      excludeCompletedOrAbandoned: false,
      seed: sessionSeed + 113,
      shuffleTopBand: forceShuffle,
    ).take(18).toList();

    if (trendingRanked.isNotEmpty) {
      map['Tendencias de la Semana'] = trendingRanked;
    }

    // Adaptar el orden de Cine / Series / Anime al consumo real del usuario
    final dominant = summary.hasSignals ? summary.dominantFormat : 'movie';
    final formatRails = <MapEntry<String, List<VodItem>>>[
      if (dominant == 'series') ...[
        if (seriesRanked.isNotEmpty)
          MapEntry('Series Destacadas', seriesRanked),
        if (moviesRanked.isNotEmpty) MapEntry('Estrenos de Cine', moviesRanked),
        if (animeRanked.isNotEmpty) MapEntry('Anime en Tendencia', animeRanked),
      ] else if (dominant == 'anime') ...[
        if (animeRanked.isNotEmpty) MapEntry('Anime en Tendencia', animeRanked),
        if (seriesRanked.isNotEmpty)
          MapEntry('Series Destacadas', seriesRanked),
        if (moviesRanked.isNotEmpty) MapEntry('Estrenos de Cine', moviesRanked),
      ] else ...[
        if (moviesRanked.isNotEmpty) MapEntry('Estrenos de Cine', moviesRanked),
        if (seriesRanked.isNotEmpty)
          MapEntry('Series Destacadas', seriesRanked),
        if (animeRanked.isNotEmpty) MapEntry('Anime en Tendencia', animeRanked),
      ],
    ];
    for (final entry in formatRails) {
      map[entry.key] = entry.value;
    }

    if (_classicMovies.isNotEmpty) {
      map['Clásicos Permanentes'] = _rankItems(
        _classicMovies,
        summary: summary,
        history: history,
        completedIds: completedIds,
        genreCache: genreCache,
        excludeCompletedOrAbandoned: false,
        seed: sessionSeed + 131,
        shuffleTopBand: forceShuffle,
      ).take(18).toList();
    }

    _vodCategories = map;

    if (recordImpressions) {
      final shown = <String>[
        ...novedades.take(6).map((e) => e.id),
        ...getFeaturedVod().take(6).map((e) => e.id),
      ];
      taste.recordImpressions(shown);
    }

    // Precargar en disco/RAM las primeras carátulas del Inicio en paralelo
    final posterUrls = <String>[
      for (final list in map.values.take(3))
        for (final item in list.take(6)) item.poster,
    ];
    unawaited(
      ArtworkCacheService.instance.prefetchUrls(
        posterUrls,
        tier: ArtworkTier.poster,
        maxConcurrent: 6,
        limit: 24,
      ),
    );
  }

  List<VodItem> _rankItems(
    List<VodItem> source, {
    required TvTasteSummary summary,
    required List<WatchProgress> history,
    required bool excludeCompletedOrAbandoned,
    required int seed,
    required bool shuffleTopBand,
    Set<String>? completedIds,
    Map<String, List<String>>? genreCache,
    Set<String> boostGenres = const {},
  }) {
    if (source.isEmpty) return const [];
    final taste = TvTasteProfileService.instance;
    final compIds = completedIds ?? taste.completedIdSet(history: history);
    final filtered = excludeCompletedOrAbandoned
        ? source
            .where((it) => !taste.shouldExcludeFromDiscovery(
                  it,
                  history: history,
                  completedIds: compIds,
                ))
            .toList()
        : List<VodItem>.from(source);

    // Si todo quedó filtrado en un catálogo pequeño, degradar a demotion en vez de vacío
    final working = filtered.isNotEmpty ? filtered : List<VodItem>.from(source);

    final rng = Random(seed);
    final scored = <({VodItem item, double score})>[];
    for (final item in working) {
      var s = taste.scoreItem(
        item,
        summary: summary,
        history: history,
        completedIds: compIds,
        genreCache: genreCache,
        applyImpressionPenalty: true,
      );
      if (boostGenres.isNotEmpty) {
        final itemGenres =
            taste.resolveGenresForItem(item, cache: genreCache).toSet();
        final overlap = itemGenres.intersection(boostGenres).length;
        s += overlap * 2.4;
      }
      // Jitter sutil determinístico por sesión para rotar empates sin perder relevancia
      s += (rng.nextDouble() - 0.5) * (shuffleTopBand ? 1.8 : 0.65);
      scored.add((item: item, score: s));
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    return scored.map((e) => e.item).toList();
  }

  List<VodItem> _buildPersonalizedRecommendations({
    required List<VodItem> pool,
    required List<WatchProgress> history,
    required List<VodItem> myList,
    required TvTasteSummary summary,
    required Set<String> excludeIds,
    required int seed,
    required bool shuffle,
    Set<String>? completedIds,
    Map<String, List<String>>? genreCache,
  }) {
    final taste = TvTasteProfileService.instance;
    final compIds = completedIds ?? taste.completedIdSet(history: history);
    final candidates = pool.where((item) {
      if (excludeIds.contains(item.id)) return false;
      return !taste.shouldExcludeFromDiscovery(
        item,
        history: history,
        completedIds: compIds,
      );
    }).toList();

    final working = candidates.length >= 6
        ? candidates
        : pool
            .where((item) => !taste.shouldExcludeFromDiscovery(
                  item,
                  history: history,
                  completedIds: compIds,
                ))
            .toList();

    final listToRank = working.isNotEmpty ? working : pool;
    if (listToRank.isEmpty) return const [];

    // Extra boost suave para afinidad con géneros de Mi Lista si aún hay pocos eventos
    final myListGenres = <String>{
      for (final m in myList)
        ...taste.resolveGenresForItem(m, cache: genreCache),
    };

    return _rankItems(
      listToRank,
      summary: summary,
      history: history,
      completedIds: compIds,
      genreCache: genreCache,
      excludeCompletedOrAbandoned: false,
      seed: seed,
      shuffleTopBand: shuffle,
      boostGenres: summary.hasSignals ? const {} : myListGenres,
    ).take(18).toList();
  }

  /// Obtiene los títulos destacados para el Hero Carousel de Inicio,
  /// adaptados al perfil de gustos, excluyendo vistos/abandonados y con
  /// rotación anti-repetición mediante [seed] y sesión actual.
  List<VodItem> getFeaturedVod({int seed = 0}) {
    final cached = _featuredCache[seed];
    if (cached != null) return cached;

    final taste = TvTasteProfileService.instance;
    final summary = taste.computeSummary();
    final history = WatchHistory().items;
    final completedIds = taste.completedIdSet(history: history);
    final genreCache = <String, List<String>>{};

    final rawPool = VodCatalogService.groupByShowStateless([
      ..._tasteBonusItems,
      ..._trendingMovies,
      ..._liveMovies,
      ..._latestSeries,
      ..._liveSeries,
      ..._liveAnime,
    ].where((v) => v.backdrop.isNotEmpty || v.poster.isNotEmpty).toList());

    if (rawPool.isEmpty) return const [];
    if (rawPool.length <= 6) {
      _featuredCache[seed] = rawPool;
      return rawPool;
    }

    final activeSeed = seed != 0 ? seed : (taste.sessionCounter * 97 + 13);
    final ranked = _rankItems(
      rawPool,
      summary: summary,
      history: history,
      completedIds: completedIds,
      genreCache: genreCache,
      excludeCompletedOrAbandoned: true,
      seed: activeSeed,
      shuffleTopBand: seed != 0,
    );

    if (ranked.length <= 6) {
      _featuredCache[seed] = ranked;
      return ranked;
    }

    // Distribuir 6 slots del Hero respetando proporción real Película/Serie/Anime
    final movies = ranked.where((v) => !v.isSeries && !v.isAnime).toList();
    final series = ranked.where((v) => v.isSeries && !v.isAnime).toList();
    final anime = ranked.where((v) => v.isAnime).toList();

    int mQuota = 3;
    int sQuota = 2;
    int aQuota = 1;
    if (summary.hasSignals) {
      final mPct = summary.formatRatio['movie'] ?? 0.34;
      final sPct = summary.formatRatio['series'] ?? 0.33;
      final aPct = summary.formatRatio['anime'] ?? 0.33;
      mQuota = (mPct * 6).round().clamp(1, 4);
      sQuota = (sPct * 6).round().clamp(1, 4);
      aQuota = (6 - mQuota - sQuota).clamp(0, 4);
      if (aPct >= 0.45 && aQuota < 2) {
        aQuota = 3;
        mQuota = 2;
        sQuota = 1;
      }
    }

    final selected = <VodItem>[];
    final seen = <String>{};
    void takeFrom(List<VodItem> list, int quota) {
      var added = 0;
      for (final it in list) {
        if (added >= quota || selected.length >= 6) break;
        if (seen.add(it.id)) {
          selected.add(it);
          added++;
        }
      }
    }

    // Ordenar primero la categoría dominante del usuario para que la 1ª lámina
    // del Hero conecte de inmediato con sus gustos
    final dominant = summary.hasSignals ? summary.dominantFormat : 'movie';
    if (dominant == 'series') {
      takeFrom(series, sQuota);
      takeFrom(movies, mQuota);
      takeFrom(anime, aQuota);
    } else if (dominant == 'anime') {
      takeFrom(anime, aQuota);
      takeFrom(series, sQuota);
      takeFrom(movies, mQuota);
    } else {
      takeFrom(movies, mQuota);
      takeFrom(series, sQuota);
      takeFrom(anime, aQuota);
    }

    // Rellenar cualquier hueco restante con los mejor rankeados
    for (final it in ranked) {
      if (selected.length >= 6) break;
      if (seen.add(it.id)) selected.add(it);
    }
    final result = selected.take(6).map((it) {
      final clean = VodItem.sanitizeTitle(it.title);
      return clean == it.title ? it : it.copyWith(title: clean);
    }).toList();
    _featuredCache[seed] = result;
    return result;
  }

  Future<void> _syncLiveTvInBackground({bool forceRefresh = false}) async {
    try {
      // 1. Actualizar salud VOD (solo con sesión activa)
      unawaited(
        RemoteCatalogService.instance.loadAndRefreshVodHealth(
          force: forceRefresh,
        ),
      );
      // 2. Descargar catálogo de TV en Vivo autenticado (`GET /v1/tv/live/catalog`)
      final remoteFresh = await RemoteCatalogService.instance
          .refreshLiveChannels(force: forceRefresh);
      if (remoteFresh != null) {
        if (remoteFresh.isEmpty) {
          // Sin sesión o 401/403: vaciar lista en memoria inmediatamente.
          if (_allChannels.isNotEmpty) {
            _allChannels = [];
            notifyListeners();
          }
          return;
        }
        _allChannels = remoteFresh;
        notifyListeners();
        return;
      }

      // Si ya contamos con el catálogo autenticado o no hay backupFeeds remotos,
      // evitar sincronización redundante.
      if (_allChannels.isEmpty ||
          RemoteProvidersConfig.instance.liveBackupFeeds.isEmpty ||
          (_allChannels.length >= 100 && !forceRefresh)) {
        return;
      }

      final merged = await LiveTvSyncService.instance.syncAndMerge(
        _allChannels,
        forceRefresh: forceRefresh,
      );
      if (merged.isNotEmpty) {
        _allChannels = merged;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[XuperService] LiveTV sync error: $e');
    }
  }

  /// Notifica a las vistas que cambió el registro de señales caídas para
  /// ocultar automáticamente canales sin fuentes sanas.
  void notifyDeadChannelsUpdated() => notifyListeners();

  List<Channel> _healthyVisibleChannels() {
    final reg = DeadStreamRegistry.instance;
    final alive = <Channel>[];
    final ordered = RemoteProvidersConfig.instance.applyChannelOverrides(
      _allChannels,
    );
    for (final ch in ordered) {
      if (ch.sources.isEmpty) continue;
      final healthySources =
          ch.sources.where((s) => !reg.isDead(s.url)).toList();
      if (healthySources.isEmpty) continue;
      alive.add(
        healthySources.length == ch.sources.length
            ? ch
            : Channel(
                id: ch.id,
                name: ch.name,
                logo: ch.logo,
                group: ch.group,
                country: ch.country,
                nsfw: ch.nsfw,
                sources: healthySources,
              ),
      );
    }
    return alive.isNotEmpty ? alive : ordered;
  }

  /// Valida y repara en segundo plano un canal cuya señal actual falló,
  /// actualizando `_allChannels` si encontró o promovió una señal viva.
  Future<Channel?> validateAndRepairChannel(Channel channel) async {
    try {
      final repaired = await LiveTvSyncService.instance.repairChannel(channel);
      if (repaired == null) return null;
      final idx = _allChannels.indexWhere((c) => c.id == repaired.id);
      if (idx >= 0) {
        _allChannels = [
          ..._allChannels.sublist(0, idx),
          repaired,
          ..._allChannels.sublist(idx + 1),
        ];
        notifyListeners();
      }
      return repaired;
    } catch (e) {
      debugPrint('[XuperService] validateAndRepairChannel error: $e');
      return null;
    }
  }

  Future<void> _refreshLiveCatalogInBackground({
    bool forceShuffle = false,
  }) async {
    if (!RemoteProvidersConfig.instance.hasAnyProviderMirrors) {
      return;
    }
    try {
      unawaited(
        InutixTvCatalogCacheClient.instance
            .lookupVerifiedSection('home')
            .then((snap) {
          if (snap != null &&
              (snap.items.isNotEmpty || snap.verifiedKeys.isNotEmpty)) {
            _featuredCache.clear();
            _updateCategories();
            notifyListeners();
          }
        }).catchError((_) {}),
      );
      final cp = CuevanaPoseidonService();
      final sk = SeriesKaoService();
      final results = await Future.wait([
        cp.fetchMovies(page: 1, genre: 'tendencias'),
        cp.fetchMovies(page: 1),
        sk.fetchPopularSeries(page: 1),
        sk.fetchLatestSeries(page: 1),
        JkAnimeService().fetchDirectory(page: 1),
      ]);

      final trending = results[0];
      var movies = results[1];
      var series = results[2];
      var latestSeries = results[3];
      final anime = results[4];

      // Failover automático si algún proveedor primario no respondió
      if (movies.isEmpty) {
        movies = await PelisflixService().fetchMovies(page: 1);
      }
      if (series.isEmpty) {
        series = await cp.fetchSeries(page: 1);
      }
      if (series.isEmpty) {
        series = await PelisflixService().fetchSeries(page: 1);
      }
      if (latestSeries.isEmpty) {
        latestSeries = await cp.fetchSeries(page: 1, section: 'estrenos');
      }

      if (trending.isNotEmpty) _trendingMovies = trending;
      if (movies.isNotEmpty) _liveMovies = movies;
      if (series.isNotEmpty) _liveSeries = series;
      if (latestSeries.isNotEmpty) _latestSeries = latestSeries;
      if (anime.isNotEmpty) _liveAnime = anime;

      _liveCatalogLoaded = true;
      _updateCategories(forceShuffle: forceShuffle, recordImpressions: true);
      notifyListeners();

      // En segundo plano, traer 1-2 géneros top del usuario para enriquecer Novedades
      unawaited(_fetchTasteTargetedCatalog());
    } catch (e) {
      debugPrint('[XuperService] Error cargando VOD en background: $e');
    }
  }

  /// Consulta hasta 2 géneros favoritos del usuario en los proveedores activos
  /// para que Novedades y Series realmente se adapten a sus gustos.
  Future<void> _fetchTasteTargetedCatalog() async {
    final summary = TvTasteProfileService.instance.computeSummary();
    final top = summary.topGenres(2);
    if (top.isEmpty) return;

    final sig = top.map((e) => e.key).join(',');
    _lastFetchedTasteSignature = sig;

    try {
      final catalog = VodCatalogService();
      final futures = <Future<List<VodItem>>>[];

      for (final entry in top) {
        final g = entry.key;
        final movieSlug = TvTasteProfileService.toMovieGenreSlug(g);
        final seriesCat = TvTasteProfileService.toSeriesCategorySlug(g);
        final animeSlug = TvTasteProfileService.toAnimeGenreSlug(g);

        if (summary.dominantFormat == 'series' && seriesCat != null) {
          futures.add(catalog.getSeries(page: 1, category: seriesCat));
          if (movieSlug != null && futures.length < 3) {
            futures.add(catalog.getMovies(page: 1, genre: movieSlug));
          }
        } else if (summary.dominantFormat == 'anime' && animeSlug != null) {
          futures.add(catalog.getAnime(page: 1, genre: animeSlug));
          if (seriesCat != null && futures.length < 3) {
            futures.add(catalog.getSeries(page: 1, category: seriesCat));
          }
        } else {
          if (movieSlug != null) {
            futures.add(catalog.getMovies(page: 1, genre: movieSlug));
          }
          if (seriesCat != null && futures.length < 3) {
            futures.add(catalog.getSeries(page: 1, category: seriesCat));
          }
        }
        if (futures.length >= 3) break;
      }

      if (futures.isEmpty) return;
      final lists = await Future.wait(
        futures.map((f) => f.catchError((_) => const <VodItem>[])),
      );
      final combined = <VodItem>[
        for (final list in lists) ...list.take(12),
      ];
      if (combined.isEmpty) return;

      _tasteBonusItems = VodCatalogService.groupByShowStateless(combined);
      _updateCategories(recordImpressions: false);
      notifyListeners();
    } catch (e) {
      debugPrint('[XuperService] Taste targeted fetch err: $e');
    }
  }

  /// Permite inyectar catálogo determinístico en pruebas unitarias sin red.
  @visibleForTesting
  void setCatalogForTest({
    List<VodItem> trendingMovies = const [],
    List<VodItem> liveMovies = const [],
    List<VodItem> liveSeries = const [],
    List<VodItem> latestSeries = const [],
    List<VodItem> liveAnime = const [],
    List<VodItem> classicMovies = const [],
    List<VodItem> tasteBonusItems = const [],
  }) {
    _ensureTasteListeners();
    _trendingMovies = List<VodItem>.from(trendingMovies);
    _liveMovies = List<VodItem>.from(liveMovies);
    _liveSeries = List<VodItem>.from(liveSeries);
    _latestSeries = List<VodItem>.from(latestSeries);
    _liveAnime = List<VodItem>.from(liveAnime);
    _classicMovies = List<VodItem>.from(classicMovies);
    _tasteBonusItems = List<VodItem>.from(tasteBonusItems);
    _initialized = true;
    _updateCategories(recordImpressions: false);
    notifyListeners();
  }

  List<String> getChannelCategories() {
    const predefinedOrder = [
      'Todos',
      'Favoritos',
      'México',
      'Deportes',
      'Cine y Series',
      'Infantil y Anime',
      'Noticias',
      'Documentales y Cultura',
      'España',
      'Latinoamérica',
      'Música',
      'Internacional',
    ];

    if (_allChannels.isEmpty) return predefinedOrder;

    final found = <String>{};
    for (final ch in _allChannels) {
      if (ch.group.isNotEmpty) found.add(ch.group);
    }

    final out = <String>['Todos', 'Favoritos'];
    for (final cat in predefinedOrder.skip(2)) {
      if (found.contains(cat)) out.add(cat);
    }
    for (final f in found) {
      if (!out.contains(f)) out.add(f);
    }
    return out;
  }

  List<String> getLiveCategories() => getChannelCategories();

  List<Channel> get channels => List.unmodifiable(_healthyVisibleChannels());

  Future<List<Channel>> getLiveChannels({bool includeGlobal = false}) async {
    if (!_initialized) {
      await initialize();
    }
    return _healthyVisibleChannels();
  }

  List<VodItem> getMovies() => InutixTvCatalogCacheClient.instance
      .prioritizeVerified(
        [..._trendingMovies, ..._liveMovies, ..._classicMovies],
        section: 'movies',
      );

  List<VodItem> getLiveMovies() => List.unmodifiable(
        InutixTvCatalogCacheClient.instance.prioritizeVerified(
          _trendingMovies.isNotEmpty ? _trendingMovies : _liveMovies,
          section: 'movies',
        ),
      );

  List<VodItem> getSeries() => List.unmodifiable(
        InutixTvCatalogCacheClient.instance.prioritizeVerified(
          _latestSeries.isNotEmpty
              ? VodCatalogService.groupByShowStateless([
                  ..._latestSeries,
                  ..._liveSeries,
                ])
              : _liveSeries,
          section: 'series',
        ),
      );

  List<VodItem> getAnime() => List.unmodifiable(
        InutixTvCatalogCacheClient.instance.prioritizeVerified(
          _liveAnime,
          section: 'anime',
        ),
      );

  Map<String, List<VodItem>> getVodCategories() => _vodCategories;
}
