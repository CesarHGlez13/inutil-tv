import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/artwork_cache_service.dart';
import '../services/play_target.dart';
import '../services/profile_service.dart';
import '../services/remote_catalog_service.dart';
import '../services/series_health_service.dart';
import '../services/stream_validator.dart';
import '../services/tv_mode_service.dart';
import '../services/tv_remote_service.dart';
import '../services/tv_taste_profile_service.dart';
import '../services/vod_catalog_service.dart';
import '../services/xuper_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../theme/inutil_icons.dart';
import '../widgets/fast_artwork.dart';
import '../widgets/inutil_tv_keyboard.dart';
import '../widgets/poster_card.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/vod_detail_modal.dart';
import 'player_screen.dart';

/// Búsqueda global unificada de InútilTV v3.0 (Cine, Series, Anime y TV en Vivo).
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  /// Inyecta texto en el buscador activo desde el control remoto del celular.
  static void injectText(String text) => _SearchScreenState.injectText(text);

  /// Envía el formulario de búsqueda (quita foco del campo).
  static void submitSearch() => _SearchScreenState.submitSearch();

  /// Limpia el campo de búsqueda.
  static void clearSearch() => _SearchScreenState.clearSearch();

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  /// Registry estático para inyección de texto remoto desde el control del celular.
  static _SearchScreenState? _activeInstance;

  static void injectText(String text) {
    _activeInstance?._controller.text = text;
    _activeInstance?._runSearchNow(text);
  }

  static void submitSearch() {
    final inst = _activeInstance;
    if (inst == null) return;
    inst._runSearchNow(inst._controller.text, moveFocusToResults: true);
  }

  static void clearSearch() {
    _activeInstance?._controller.clear();
    _activeInstance?._runSearchNow('');
  }

  final _catalog = VodCatalogService();
  final _xuper = XuperService();
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  final _firstFilterFocus = FocusNode(debugLabel: 'searchFirstFilter');
  late final FocusNode _searchFocus = TvFocusable.createTextFieldFocusNode(
    controller: _controller,
  );
  final ValueNotifier<bool> _hasText = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _searchingNotifier = ValueNotifier<bool>(false);
  bool _bootstrapping = true;
  bool _tvKeyboardVisible = false;
  bool _loadingMore = false;

  // Paginación infinita por categoría explorada (Películas + Series + Anime)
  int _catMoviePage = 0;
  int _catSeriesPage = 0;
  int _catAnimePage = 0;
  bool _catMovieHasMore = false;
  bool _catSeriesHasMore = false;
  bool _catAnimeHasMore = false;
  final Set<String> _catSeenIds = {};

  // Paginación infinita para Tendencias / Explorar sin texto
  int _trendMoviePage = 1;
  int _trendSeriesPage = 1;
  int _trendAnimePage = 1;
  bool _trendMovieHasMore = true;
  bool _trendSeriesHasMore = true;
  bool _trendAnimeHasMore = true;
  bool _trendMovieFallbackGeneral = false;

  List<VodItem> _matchedVod = [];
  List<VodItem> _trendingMovies = [];
  List<VodItem> _trendingSeries = [];
  List<VodItem> _trendingAnime = [];
  List<Channel> _allChannels = [];
  List<Channel> _matchedChannels = [];
  String _activeQuery = '';
  int _requestToken = 0;
  Timer? _debounce;

  String _selectedFilter = 'Todos';
  _BrowseCategory? _activeCategory;
  final Map<String, String> _categoryArtwork = {};
  static const List<String> _filters = [
    'Todos',
    'Películas',
    'Series',
    'Anime',
    'Canales TV',
  ];

  static const List<_BrowseCategory> _browseCategories = [
    _BrowseCategory(
      id: 'accion',
      label: 'Acción',
      movieGenre: 'accion',
      seriesCategory: 'gen:accion',
      animeGenre: 'accion',
      filter: 'Todos',
      icon: Icons.local_fire_department_rounded,
      start: Color(0xFFB91C1C),
      end: Color(0xFF3F0A0A),
      keywords: ['accion', 'action', 'aventura', 'guerra'],
    ),
    _BrowseCategory(
      id: 'anime',
      label: 'Anime',
      animeGenre: '',
      filter: 'Anime',
      icon: Icons.auto_awesome_rounded,
      start: Color(0xFF6D28D9),
      end: Color(0xFF2E1065),
      keywords: ['anime', 'shounen', 'sub'],
    ),
    _BrowseCategory(
      id: 'scifi',
      label: 'Ciencia Ficción',
      movieGenre: 'ciencia-ficcion',
      seriesCategory: 'gen:ciencia-ficcion',
      animeGenre: 'sci-fi',
      filter: 'Todos',
      icon: Icons.rocket_launch_rounded,
      start: Color(0xFF0E7490),
      end: Color(0xFF083344),
      keywords: ['ciencia', 'ficcion', 'sci-fi', 'fantasia'],
    ),
    _BrowseCategory(
      id: 'comedia',
      label: 'Comedia',
      movieGenre: 'comedia',
      seriesCategory: 'gen:comedia',
      animeGenre: 'comedia',
      filter: 'Todos',
      icon: Icons.theater_comedy_rounded,
      start: Color(0xFFD97706),
      end: Color(0xFF451A03),
      keywords: ['comedia', 'comedy', 'humor'],
    ),
    _BrowseCategory(
      id: 'terror',
      label: 'Terror',
      movieGenre: 'terror',
      seriesCategory: 'gen:crimen',
      animeGenre: 'terror',
      filter: 'Todos',
      icon: Icons.visibility_rounded,
      start: Color(0xFF881337),
      end: Color(0xFF1F0712),
      keywords: ['terror', 'horror', 'suspenso', 'misterio', 'thriller'],
    ),
    _BrowseCategory(
      id: 'drama',
      label: 'Drama',
      movieGenre: 'drama',
      seriesCategory: 'gen:drama',
      animeGenre: 'drama',
      filter: 'Todos',
      icon: Icons.movie_filter_rounded,
      start: Color(0xFF9D174D),
      end: Color(0xFF4C0519),
      keywords: ['drama', 'romance', 'historia'],
    ),
    _BrowseCategory(
      id: 'familia',
      label: 'Familia',
      movieGenre: 'familia',
      seriesCategory: 'gen:familia',
      filter: 'Todos',
      icon: Icons.family_restroom_rounded,
      start: Color(0xFF047857),
      end: Color(0xFF022C22),
      keywords: ['familia', 'animacion', 'infantil', 'aventura'],
    ),
    _BrowseCategory(
      id: 'deportes',
      label: 'Deportes En Vivo',
      channelGroup: 'Deportes',
      filter: 'Canales TV',
      icon: Icons.sports_soccer_rounded,
      start: Color(0xFF1D4ED8),
      end: Color(0xFF172554),
      keywords: ['deportes', 'espn', 'fox'],
    ),
  ];

  void _populateCategoryArtwork() {
    final pool = <VodItem>[
      ..._trendingMovies,
      ..._trendingSeries,
      ..._trendingAnime,
      ..._xuper.getLiveMovies(),
      ..._xuper.getSeries(),
      ..._xuper.getAnime(),
    ];
    final usedUrls = <String>{};

    for (final cat in _browseCategories) {
      if (_categoryArtwork.containsKey(cat.id)) continue;
      if (cat.channelGroup != null) {
        final matchCh = _allChannels.where((c) =>
            c.group == cat.channelGroup && c.logo.startsWith('http'));
        if (matchCh.isNotEmpty) {
          _categoryArtwork[cat.id] = matchCh.first.logo;
        }
        continue;
      }
      String? picked;
      for (final item in pool) {
        final art = item.poster.isNotEmpty ? item.poster : item.backdrop;
        if (!art.startsWith('http') || usedUrls.contains(art)) continue;
        if (cat.id == 'anime' && item.isAnime) {
          picked = art;
          break;
        }
        final hay = StreamValidator.stripAccents(
          '${item.genre} ${item.overview}',
        ).toLowerCase();
        if (cat.keywords.any((kw) => hay.contains(kw))) {
          picked = art;
          break;
        }
      }
      // Respaldo con carátula única del catálogo cargado para no dejar tarjetas sin fondo
      if (picked == null) {
        for (final item in pool) {
          final art = item.poster.isNotEmpty ? item.poster : item.backdrop;
          if (!art.startsWith('http') || usedUrls.contains(art)) continue;
          if (cat.id == 'anime' && !item.isAnime) continue;
          picked = art;
          break;
        }
      }
      if (picked != null) {
        usedUrls.add(picked);
        _categoryArtwork[cat.id] = picked;
      }
    }
  }

  Future<void> _selectBrowseCategory(_BrowseCategory cat) async {
    if (!TvModeService.instance.isTv) {
      HapticFeedback.selectionClick();
    }
    _debounce?.cancel();
    _controller.clear();
    _hasText.value = false;
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }

    if (cat.channelGroup != null) {
      final grp = cat.channelGroup!.toLowerCase();
      final sports = _allChannels
          .where((c) => c.group.toLowerCase().contains(grp))
          .toList();
      setState(() {
        _activeQuery = '';
        _activeCategory = cat;
        _selectedFilter = 'Canales TV';
        _matchedChannels = sports;
        _loadingMore = false;
        _catMovieHasMore = false;
        _catSeriesHasMore = false;
        _catAnimeHasMore = false;
      });
      return;
    }

    final token = ++_requestToken;
    _searchingNotifier.value = true;
    _catSeenIds.clear();
    setState(() {
      _activeQuery = '';
      _activeCategory = cat;
      _selectedFilter = cat.filter;
      _matchedVod = [];
      _loadingMore = false;
      _catMoviePage = 0;
      _catSeriesPage = 0;
      _catAnimePage = 0;
      _catMovieHasMore = cat.movieGenre != null;
      _catSeriesHasMore = cat.seriesCategory != null;
      _catAnimeHasMore = cat.animeGenre != null;
    });

    await _loadCategoryPage(cat, token, initial: true);
  }

  Future<void> _loadCategoryPage(
    _BrowseCategory cat,
    int token, {
    required bool initial,
  }) async {
    final wantMovies = cat.movieGenre != null &&
        _catMovieHasMore &&
        (_selectedFilter == 'Todos' || _selectedFilter == 'Películas');
    final wantSeries = cat.seriesCategory != null &&
        _catSeriesHasMore &&
        (_selectedFilter == 'Todos' || _selectedFilter == 'Series');
    final wantAnime = cat.animeGenre != null &&
        _catAnimeHasMore &&
        (_selectedFilter == 'Todos' || _selectedFilter == 'Anime');

    if (!wantMovies && !wantSeries && !wantAnime) {
      if (mounted && token == _requestToken) {
        _searchingNotifier.value = false;
        if (_loadingMore) setState(() => _loadingMore = false);
      }
      return;
    }

    if (!initial && mounted) {
      setState(() => _loadingMore = true);
    }

    final nextMoviePage = _catMoviePage + 1;
    final nextSeriesPage = _catSeriesPage + 1;
    final nextAnimePage = _catAnimePage + 1;

    final results = await Future.wait<List<VodItem>>([
      if (wantMovies)
        _catalog
            .getMovies(page: nextMoviePage, genre: cat.movieGenre)
            .catchError((_) => <VodItem>[])
      else
        Future.value(const <VodItem>[]),
      if (wantSeries)
        _catalog
            .getSeries(page: nextSeriesPage, category: cat.seriesCategory!)
            .catchError((_) => <VodItem>[])
      else
        Future.value(const <VodItem>[]),
      if (wantAnime)
        _catalog
            .getAnime(
              page: nextAnimePage,
              genre: cat.animeGenre!.isEmpty ? null : cat.animeGenre,
            )
            .catchError((_) => <VodItem>[])
      else
        Future.value(const <VodItem>[]),
    ]);

    if (!mounted || token != _requestToken) return;

    final movieRaw = results[0];
    final seriesRaw = results[1];
    final animeRaw = results[2];

    final movieNew = <VodItem>[];
    for (final it in movieRaw) {
      if (_catSeenIds.add(it.id)) movieNew.add(it);
    }
    final seriesNew = <VodItem>[];
    for (final it in seriesRaw) {
      if (_catSeenIds.add(it.id)) seriesNew.add(it);
    }
    final animeNew = <VodItem>[];
    for (final it in animeRaw) {
      if (_catSeenIds.add(it.id)) animeNew.add(it);
    }

    if (wantMovies) {
      if (movieNew.isEmpty) {
        _catMovieHasMore = false;
      } else {
        _catMoviePage = nextMoviePage;
      }
    }
    if (wantSeries) {
      if (seriesNew.isEmpty) {
        _catSeriesHasMore = false;
      } else {
        _catSeriesPage = nextSeriesPage;
      }
    }
    if (wantAnime) {
      if (animeNew.isEmpty) {
        _catAnimeHasMore = false;
      } else {
        _catAnimePage = nextAnimePage;
      }
    }

    // Intercalar TODA la página sin límite artificial (carga progresiva infinita)
    final buckets = <List<VodItem>>[
      if (movieNew.isNotEmpty) movieNew,
      if (seriesNew.isNotEmpty) seriesNew,
      if (animeNew.isNotEmpty) animeNew,
    ];
    final interleaved = <VodItem>[];
    final maxLen = buckets.isEmpty
        ? 0
        : buckets.map((b) => b.length).reduce((a, b) => a > b ? a : b);
    for (var i = 0; i < maxLen; i++) {
      for (final b in buckets) {
        if (i < b.length) interleaved.add(b[i]);
      }
    }

    final cleanNew = SeriesHealthService.instance.filterAndRankItems(interleaved);
    _searchingNotifier.value = false;
    setState(() {
      _loadingMore = false;
      _matchedVod = initial ? cleanNew : [..._matchedVod, ...cleanNew];
      if (initial && cleanNew.isNotEmpty && cleanNew.first.poster.startsWith('http')) {
        _categoryArtwork[cat.id] = cleanNew.first.poster;
      }
    });
  }

  Future<void> _loadMoreTrending(int token) async {
    final wantMovies = _trendMovieHasMore &&
        (_selectedFilter == 'Todos' || _selectedFilter == 'Películas');
    final wantSeries = _trendSeriesHasMore &&
        (_selectedFilter == 'Todos' || _selectedFilter == 'Series');
    final wantAnime = _trendAnimeHasMore &&
        (_selectedFilter == 'Todos' || _selectedFilter == 'Anime');

    if (!wantMovies && !wantSeries && !wantAnime) return;

    setState(() => _loadingMore = true);
    final nextM = _trendMoviePage + 1;
    final nextS = _trendSeriesPage + 1;
    final nextA = _trendAnimePage + 1;

    final results = await Future.wait<List<VodItem>>([
      if (wantMovies)
        _catalog
            .getMovies(
              page: nextM,
              genre: _trendMovieFallbackGeneral ? null : 'tendencias',
            )
            .catchError((_) => <VodItem>[])
      else
        Future.value(const <VodItem>[]),
      if (wantSeries)
        _catalog
            .getSeries(page: nextS, category: 'populares')
            .catchError((_) => <VodItem>[])
      else
        Future.value(const <VodItem>[]),
      if (wantAnime)
        _catalog.getAnime(page: nextA).catchError((_) => <VodItem>[])
      else
        Future.value(const <VodItem>[]),
    ]);

    if (!mounted || token != _requestToken) return;

    var mRaw = results[0];
    if (wantMovies && mRaw.isEmpty && !_trendMovieFallbackGeneral) {
      // Si terminó tendencias, continuar con el catálogo general de películas
      _trendMovieFallbackGeneral = true;
      _trendMoviePage = 0;
      mRaw = await _catalog.getMovies(page: 1).catchError((_) => <VodItem>[]);
      if (!mounted || token != _requestToken) return;
    }

    final seenM = _trendingMovies.map((e) => e.id).toSet();
    final newM = SeriesHealthService.instance
        .filterAndRankItems(mRaw)
        .where((e) => seenM.add(e.id))
        .toList();
    final seenS = _trendingSeries.map((e) => e.id).toSet();
    final newS = SeriesHealthService.instance
        .filterAndRankItems(results[1])
        .where((e) => seenS.add(e.id))
        .toList();
    final seenA = _trendingAnime.map((e) => e.id).toSet();
    final newA = SeriesHealthService.instance
        .filterAndRankItems(results[2])
        .where((e) => seenA.add(e.id))
        .toList();

    if (wantMovies) {
      if (newM.isEmpty) {
        _trendMovieHasMore = false;
      } else {
        _trendMoviePage = _trendMoviePage + 1;
      }
    }
    if (wantSeries) {
      if (newS.isEmpty) {
        _trendSeriesHasMore = false;
      } else {
        _trendSeriesPage = nextS;
      }
    }
    if (wantAnime) {
      if (newA.isEmpty) {
        _trendAnimeHasMore = false;
      } else {
        _trendAnimePage = nextA;
      }
    }

    setState(() {
      _loadingMore = false;
      if (newM.isNotEmpty) _trendingMovies = [..._trendingMovies, ...newM];
      if (newS.isNotEmpty) _trendingSeries = [..._trendingSeries, ...newS];
      if (newA.isNotEmpty) _trendingAnime = [..._trendingAnime, ...newA];
      if (_activeQuery.isEmpty && _activeCategory == null) {
        _matchedVod = _buildInterleavedTrending();
      }
    });
  }

  bool get _canLoadMoreForCurrentView {
    if (_bootstrapping || _searchingNotifier.value || _selectedFilter == 'Canales TV') {
      return false;
    }
    if (_activeQuery.isNotEmpty) return false;
    final cat = _activeCategory;
    if (cat != null) {
      if (cat.channelGroup != null) return false;
      if (_selectedFilter == 'Películas') return _catMovieHasMore;
      if (_selectedFilter == 'Series') return _catSeriesHasMore;
      if (_selectedFilter == 'Anime') return _catAnimeHasMore;
      return _catMovieHasMore || _catSeriesHasMore || _catAnimeHasMore;
    }
    if (_selectedFilter == 'Películas') return _trendMovieHasMore;
    if (_selectedFilter == 'Series') return _trendSeriesHasMore;
    if (_selectedFilter == 'Anime') return _trendAnimeHasMore;
    return _trendMovieHasMore || _trendSeriesHasMore || _trendAnimeHasMore;
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.maxScrollExtent - pos.pixels < 720) {
      unawaited(_loadMore());
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_canLoadMoreForCurrentView) return;
    final token = _requestToken;
    final cat = _activeCategory;
    if (cat != null && cat.channelGroup == null) {
      await _loadCategoryPage(cat, token, initial: false);
    } else if (_activeQuery.isEmpty && cat == null) {
      await _loadMoreTrending(token);
    }
  }

  void _clearActiveCategory() {
    setState(() {
      _activeCategory = null;
      _selectedFilter = 'Todos';
      _loadingMore = false;
      _matchedChannels = _allChannels.take(12).toList();
      _matchedVod = _buildInterleavedTrending();
    });
  }

  List<VodItem> _buildInterleavedTrending() {
    final mixed = <VodItem>[];
    final seen = <String>{};
    final maxLen = [
      _trendingMovies.length,
      _trendingSeries.length,
      _trendingAnime.length,
    ].reduce((a, b) => a > b ? a : b);
    for (var i = 0; i < maxLen; i++) {
      for (final bucket in [_trendingMovies, _trendingSeries, _trendingAnime]) {
        if (i < bucket.length && seen.add(bucket[i].id)) {
          mixed.add(bucket[i]);
        }
      }
    }
    return SeriesHealthService.instance.filterAndRankItems(mixed);
  }

  List<VodItem> get _filteredVod {
    List<VodItem> items;
    if (_activeQuery.isEmpty && _activeCategory == null) {
      switch (_selectedFilter) {
        case 'Películas':
          items = _trendingMovies;
          break;
        case 'Series':
          items = _trendingSeries;
          break;
        case 'Anime':
          items = _trendingAnime;
          break;
        case 'Canales TV':
          return const [];
        default:
          items = _matchedVod;
          break;
      }
    } else {
      switch (_selectedFilter) {
        case 'Películas':
          items = _matchedVod.where((it) => !it.isSeries && !it.isAnime).toList();
          break;
        case 'Series':
          items = _matchedVod.where((it) => it.isSeries && !it.isAnime).toList();
          break;
        case 'Anime':
          items = _matchedVod.where((it) => it.isAnime).toList();
          break;
        case 'Canales TV':
          return const [];
        default:
          items = _matchedVod;
          break;
      }
    }
    if (ProfileService.instance.isKidsMode) {
      return items.where(ProfileService.instance.isVodAllowed).toList();
    }
    return items;
  }

  List<Channel> get _filteredChannels {
    if (_selectedFilter == 'Películas' ||
        _selectedFilter == 'Series' ||
        _selectedFilter == 'Anime') {
      return const [];
    }
    List<Channel> list;
    if (_activeCategory?.channelGroup != null) {
      list = _matchedChannels;
    } else if (_activeQuery.isEmpty && _selectedFilter == 'Canales TV') {
      list = _allChannels;
    } else {
      list = _matchedChannels;
    }
    if (ProfileService.instance.isKidsMode) {
      return list.where(ProfileService.instance.isChannelAllowed).toList();
    }
    return list;
  }

  void _onProfileChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    ProfileService.instance.addListener(_onProfileChanged);
    _scrollController.addListener(_onScroll);
    _bootstrap();
    _SearchScreenState._activeInstance = this;
  }

  @override
  void dispose() {
    ProfileService.instance.removeListener(_onProfileChanged);
    _debounce?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _controller.dispose();
    _searchFocus.dispose();
    _firstFilterFocus.dispose();
    _hasText.dispose();
    _searchingNotifier.dispose();
    if (_SearchScreenState._activeInstance == this) {
      _SearchScreenState._activeInstance = null;
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final token = ++_requestToken;
    final channels = await _xuper.getLiveChannels();
    if (!mounted || token != _requestToken) return;
    setState(() {
      _allChannels = channels;
      _matchedChannels = channels.take(12).toList();
    });

    // Cargar tendencias de los 3 catálogos en paralelo para que Películas,
    // Series, Anime y Todos muestren contenido real con paginación infinita.
    final results = await Future.wait<List<VodItem>>([
      _catalog
          .getMovies(page: 1, genre: 'tendencias')
          .catchError((_) => <VodItem>[]),
      _catalog
          .getSeries(page: 1, category: 'tendencias')
          .catchError((_) => <VodItem>[]),
      _catalog.getAnime(page: 1).catchError((_) => <VodItem>[]),
    ]);
    if (!mounted || token != _requestToken) return;

    final movies = SeriesHealthService.instance.filterAndRankItems(results[0]);
    final series = SeriesHealthService.instance.filterAndRankItems(results[1]);
    final anime = SeriesHealthService.instance.filterAndRankItems(results[2]);

    _trendMoviePage = 1;
    _trendSeriesPage = 1;
    _trendAnimePage = 1;
    _trendMovieHasMore = true;
    _trendSeriesHasMore = true;
    _trendAnimeHasMore = true;
    _trendMovieFallbackGeneral = false;

    _trendingMovies = movies;
    _trendingSeries = series;
    _trendingAnime = anime;
    final mixed = _buildInterleavedTrending();
    _populateCategoryArtwork();

    setState(() {
      _bootstrapping = false;
      _matchedVod = mixed;
    });

    final isTv = TvModeService.instance.isTv;
    unawaited(
      ArtworkCacheService.instance.prefetchUrls(
        mixed.map((e) => e.poster),
        tier: ArtworkTier.poster,
        maxConcurrent: isTv ? 3 : 5,
        limit: isTv ? 12 : 18,
      ),
    );
  }

  /// Al escribir:
  /// - CERO `setState` de la pantalla completa por tecla (actualiza solo el
  ///   icono de limpiar vía `ValueNotifier`), para que el teclado de Google TV
  ///   jamás se trabe ni pierda fluidez.
  /// - En Smart TV / Google TV NO dispara raspado de red en cada letra: busca
  ///   al pulsar "Buscar / ✓" en el teclado (o tras una pausa larga si usa el
  ///   teclado interno opcional), liberando el 100% de CPU para escribir suave.
  void _onSearchChanged(String query) {
    _debounce?.cancel();
    final q = query.trim();
    if (_hasText.value != q.isNotEmpty) {
      _hasText.value = q.isNotEmpty;
    }

    if (q.isEmpty) {
      _searchingNotifier.value = false;
      if (_activeQuery.isNotEmpty || _activeCategory != null) {
        _activeQuery = '';
        _activeCategory = null;
        if (_trendingMovies.isNotEmpty ||
            _trendingSeries.isNotEmpty ||
            _trendingAnime.isNotEmpty) {
          setState(() {
            _matchedChannels = _allChannels.take(12).toList();
            _matchedVod = _buildInterleavedTrending();
          });
        } else {
          _bootstrap();
        }
      }
      return;
    }

    final isTv = TvModeService.instance.isTv;
    // En Google TV con teclado nativo: esperar a que el usuario pulse Buscar/✓
    // (cero trabajo pesado mientras navega teclas en Gboard TV).
    if (isTv && !_tvKeyboardVisible) {
      return;
    }

    // Con teclado interno opcional o en celular: debounce prudente y mín. 2-3 letras
    final minChars = isTv ? 3 : 2;
    if (q.length < minChars) return;
    final wait = isTv
        ? const Duration(milliseconds: 1100)
        : const Duration(milliseconds: 480);
    _debounce = Timer(wait, () => _runSearchNow(q));
  }

  Future<void> _runSearchNow(
    String rawQuery, {
    bool moveFocusToResults = false,
  }) async {
    _debounce?.cancel();
    final q = rawQuery.trim();
    if (_hasText.value != q.isNotEmpty) {
      _hasText.value = q.isNotEmpty;
    }
    if (q.isEmpty) {
      _searchingNotifier.value = false;
      _activeQuery = '';
      _activeCategory = null;
      _loadingMore = false;
      if (_trendingMovies.isNotEmpty ||
          _trendingSeries.isNotEmpty ||
          _trendingAnime.isNotEmpty) {
        setState(() {
          _matchedChannels = _allChannels.take(12).toList();
          _matchedVod = _buildInterleavedTrending();
        });
      } else {
        await _bootstrap();
      }
      return;
    }

    final token = ++_requestToken;
    _activeCategory = null;
    _loadingMore = false;
    _searchingNotifier.value = true;
    final lower = q.toLowerCase();
    final matchedCh = _allChannels
        .where((c) =>
            c.name.toLowerCase().contains(lower) ||
            c.group.toLowerCase().contains(lower))
        .take(120)
        .toList();

    final vodResults = SeriesHealthService.instance
        .filterAndRankItems(await _catalog.search(q));
    if (!mounted || token != _requestToken) return;

    _activeQuery = q;
    _searchingNotifier.value = false;
    setState(() {
      _matchedChannels = matchedCh;
      _matchedVod = vodResults;
    });

    if (moveFocusToResults && mounted) {
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      _firstFilterFocus.requestFocus();
    }

    if (q.length >= 2) {
      unawaited(
        TvTasteProfileService.instance.recordSearch(
          q,
          topResults: vodResults,
        ),
      );
    }
    final isTv = TvModeService.instance.isTv;
    unawaited(
      ArtworkCacheService.instance.prefetchUrls(
        vodResults.map((e) => e.poster),
        tier: ArtworkTier.poster,
        maxConcurrent: isTv ? 3 : 5,
        limit: isTv ? 12 : 18,
      ),
    );
  }

  void _showDetails(VodItem item) {
    VodDetailModal.show(context, item);
  }

  void _playChannel(Channel ch) {
    if (ch.sources.isEmpty) return;

    // "Destino: TV" activo → la señal sintoniza en la Smart TV.
    if (PlayTarget.isTvDestination(context)) {
      unawaited(_playChannelOnTv(ch));
      return;
    }

    _openChannelPlayer(ch);
  }

  Future<void> _playChannelOnTv(Channel ch) async {
    final ok = await PlayTarget.sendChannel(ch);
    if (!mounted) return;
    PlayTarget.report(context, ok: ok);
    if (ok) {
      unawaited(TvRemoteService.instance.refreshTvStateNow());
    } else {
      _openChannelPlayer(ch);
    }
  }

  void _openChannelPlayer(Channel ch) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          title: ch.name,
          subtitle: ch.group,
          playables: [
            for (final s in ch.sources)
              Playable(
                s.quality.isEmpty ? 'Señal En Vivo' : s.quality,
                RemoteCatalogService.refreshFastSessionUrl(s.url),
                headers: s.headers,
              ),
          ],
          channelList: _filteredChannels,
          initialChannelIndex:
              _filteredChannels.indexWhere((c) => c.id == ch.id).clamp(0, 999),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screenWidth = MediaQuery.of(context).size.width;
    final columns = screenWidth > 900 ? 6 : (screenWidth > 600 ? 4 : 3);
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final headingColor = AppColors.contentHeadingFor(context);

    final isTv = TvModeService.of(context);
    final useOnScreenKeyboard = _tvKeyboardVisible;
    final filteredVod = _filteredVod;
    final filteredChannels = _filteredChannels;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: theme.scaffoldBackgroundColor,
        elevation: 0,
        titleSpacing: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: headingColor, size: 22),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Padding(
          padding: const EdgeInsets.only(right: 16),
          child: Container(
            height: 42,
            decoration: BoxDecoration(
              color: AppColors.inputSurfaceFor(context),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: border, width: 0.8),
            ),
            child: TextField(
              controller: _controller,
              focusNode: _searchFocus,
              autofocus: false,
              readOnly: useOnScreenKeyboard,
              showCursor: true,
              textInputAction: TextInputAction.search,
              onChanged: _onSearchChanged,
              onSubmitted: (value) =>
                  _runSearchNow(value, moveFocusToResults: true),
              style: TextStyle(color: headingColor, fontSize: 13.5),
              decoration: InputDecoration(
                filled: false,
                hintText: isTv
                    ? 'Escribe y pulsa Buscar en el teclado...'
                    : 'Buscar películas, series, anime o canales...',
                hintStyle: TextStyle(color: subColor, fontSize: 12.5),
                prefixIcon: Padding(
                  padding: const EdgeInsets.all(11),
                  child: InutilIcon(
                    InutilGlyph.search,
                    size: 18,
                    color: subColor,
                  ),
                ),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ValueListenableBuilder<bool>(
                      valueListenable: _searchingNotifier,
                      builder: (context, isSearching, _) {
                        if (isSearching) {
                          return Padding(
                            padding: const EdgeInsets.all(12),
                            child: SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                color: accent,
                                strokeWidth: 2,
                              ),
                            ),
                          );
                        }
                        return ValueListenableBuilder<bool>(
                          valueListenable: _hasText,
                          builder: (context, hasText, _) {
                            if (!hasText) return const SizedBox.shrink();
                            return Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (isTv)
                                  IconButton(
                                    tooltip: 'Buscar ahora',
                                    icon: Icon(
                                      Icons.search_rounded,
                                      color: accent,
                                      size: 20,
                                    ),
                                    onPressed: () => _runSearchNow(
                                      _controller.text,
                                      moveFocusToResults: true,
                                    ),
                                  ),
                                IconButton(
                                  icon: Icon(
                                    Icons.close_rounded,
                                    color: subColor,
                                    size: 18,
                                  ),
                                  onPressed: () {
                                    _controller.clear();
                                    _runSearchNow('');
                                  },
                                ),
                              ],
                            );
                          },
                        );
                      },
                    ),
                    if (isTv)
                      IconButton(
                        tooltip: _tvKeyboardVisible
                            ? 'Ocultar teclado en pantalla'
                            : 'Teclado para control remoto',
                        icon: Icon(
                          _tvKeyboardVisible
                              ? Icons.keyboard_hide_rounded
                              : Icons.keyboard_alt_outlined,
                          color: _tvKeyboardVisible ? accent : subColor,
                          size: 19,
                        ),
                        onPressed: () {
                          setState(
                              () => _tvKeyboardVisible = !_tvKeyboardVisible);
                          if (_tvKeyboardVisible) {
                            SystemChannels.textInput
                                .invokeMethod<void>('TextInput.hide');
                          } else {
                            _searchFocus.requestFocus();
                            SystemChannels.textInput
                                .invokeMethod<void>('TextInput.show');
                          }
                        },
                      ),
                  ],
                ),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
        ),
      ),
      body: CustomScrollView(
        controller: _scrollController,
        cacheExtent: isTv ? 260 : 500,
        slivers: [
          if (_tvKeyboardVisible)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  4,
                  appPagePaddingHorizontal,
                  8,
                ),
                child: InutilTvKeyboard(
                  controller: _controller,
                  mode: InutilTvKeyboardMode.search,
                  autofocusFirstKey: true,
                  onChanged: _onSearchChanged,
                  onSubmit: () => _runSearchNow(
                    _controller.text,
                    moveFocusToResults: true,
                  ),
                  onMoveDownToResults: () => _firstFilterFocus.requestFocus(),
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 46,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: appPagePaddingHorizontal,
                  vertical: 6,
                ),
                itemCount: _filters.length,
                itemBuilder: (context, idx) {
                  final f = _filters[idx];
                  final isSelected = _selectedFilter == f;
                  return TvFocusable(
                    focusNode: idx == 0 ? _firstFilterFocus : null,
                    onTap: () {
                      if (!TvModeService.instance.isTv) {
                        HapticFeedback.selectionClick();
                      }
                      setState(() {
                        _selectedFilter = f;
                        if (f != 'Canales TV' &&
                            _activeCategory?.channelGroup != null) {
                          _activeCategory = null;
                          _matchedChannels = _allChannels.take(12).toList();
                        }
                      });
                      if (_filteredVod.length < 18 && _canLoadMoreForCurrentView) {
                        unawaited(_loadMore());
                      }
                    },
                    borderRadius: BorderRadius.circular(18),
                    margin: const EdgeInsets.only(right: 8),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: isSelected ? accent : surface,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: isSelected ? accent : border,
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        f,
                        style: TextStyle(
                          color: isSelected ? onAccent : subColor,
                          fontSize: 12,
                          fontWeight:
                              isSelected ? FontWeight.w800 : FontWeight.w600,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          if (_activeCategory != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  8,
                  appPagePaddingHorizontal,
                  2,
                ),
                child: Row(
                  children: [
                    TvFocusable(
                      onTap: _clearActiveCategory,
                      borderRadius: BorderRadius.circular(18),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: _activeCategory!.start.withValues(alpha: 0.24),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: _activeCategory!.start.withValues(alpha: 0.65),
                            width: 0.9,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _activeCategory!.icon,
                              size: 15,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _activeCategory!.label,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Icon(
                              Icons.close_rounded,
                              size: 15,
                              color: Colors.white70,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_activeQuery.isEmpty &&
              _activeCategory == null &&
              _selectedFilter == 'Todos') ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  14,
                  appPagePaddingHorizontal,
                  10,
                ),
                child: Text(
                  'Explorar por categoría',
                  style: appSectionTitleStyle(context),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(
                horizontal: appPagePaddingHorizontal,
              ),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: screenWidth > 900 ? 4 : 2,
                  childAspectRatio: screenWidth > 900 ? 2.25 : 2.1,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                ),
                itemCount: _browseCategories.length,
                itemBuilder: (context, idx) {
                  final cat = _browseCategories[idx];
                  final radius = AppColors.cardRadiusFor(context);
                  final artUrl = _categoryArtwork[cat.id];
                  return TvFocusable(
                    onTap: () => _selectBrowseCategory(cat),
                    borderRadius: BorderRadius.circular(radius),
                    focusScale: 1.03,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(radius),
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(radius),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [cat.start, cat.end],
                          ),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.16),
                            width: 0.9,
                          ),
                        ),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            // Fondo editorial con carátula real del género (estilo Inutix Music)
                            if (artUrl != null && artUrl.isNotEmpty)
                              Positioned(
                                right: -8,
                                top: -6,
                                bottom: -6,
                                width: 88,
                                child: Transform.rotate(
                                  angle: 0.14,
                                  child: Opacity(
                                    opacity: 0.62,
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(10),
                                      child: FastArtwork(
                                        url: artUrl,
                                        tier: ArtworkTier.thumbnail,
                                        cacheWidth: 220,
                                        fit: cat.channelGroup != null
                                            ? BoxFit.contain
                                            : BoxFit.cover,
                                        errorWidget: const SizedBox.shrink(),
                                      ),
                                    ),
                                  ),
                                ),
                              )
                            else
                              Positioned(
                                right: -6,
                                bottom: -10,
                                child: Transform.rotate(
                                  angle: -0.14,
                                  child: Icon(
                                    cat.icon,
                                    size: 56,
                                    color: Colors.white.withValues(alpha: 0.14),
                                  ),
                                ),
                              ),
                            // Degradado lateral para máxima legibilidad del título
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.centerLeft,
                                    end: Alignment.centerRight,
                                    colors: [
                                      cat.end.withValues(alpha: 0.92),
                                      cat.start.withValues(alpha: 0.56),
                                      Colors.transparent,
                                    ],
                                    stops: const [0.0, 0.58, 1.0],
                                  ),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 30,
                                    height: 30,
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(alpha: 0.28),
                                      borderRadius: BorderRadius.circular(9),
                                      border: Border.all(
                                        color:
                                            Colors.white.withValues(alpha: 0.2),
                                        width: 0.7,
                                      ),
                                    ),
                                    child: Icon(
                                      cat.icon,
                                      color: Colors.white,
                                      size: 17,
                                    ),
                                  ),
                                  const SizedBox(width: 9),
                                  Expanded(
                                    child: Text(
                                      cat.label,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: -0.2,
                                        height: 1.15,
                                        shadows: [
                                          Shadow(
                                            color: Colors.black54,
                                            blurRadius: 6,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          if (filteredChannels.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  14,
                  appPagePaddingHorizontal,
                  8,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Canales en Vivo',
                      style: appSectionTitleStyle(context),
                    ),
                    Text(
                      '${filteredChannels.length}',
                      style: TextStyle(
                        color: subColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_selectedFilter == 'Canales TV')
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  4,
                  appPagePaddingHorizontal,
                  28,
                ),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: screenWidth > 900 ? 4 : 2,
                    childAspectRatio: 2.6,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemCount: filteredChannels.length,
                  itemBuilder: (context, i) {
                    final ch = filteredChannels[i];
                    final radius = AppColors.cardRadiusFor(context);
                    return TvFocusable(
                      onTap: () => _playChannel(ch),
                      borderRadius: BorderRadius.circular(radius),
                      focusScale: 1.03,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: surface,
                          borderRadius: BorderRadius.circular(radius),
                          border: Border.all(color: border, width: 0.8),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.4),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: ch.logo.isNotEmpty
                                  ? FastArtwork(
                                      url: ch.logo,
                                      tier: ArtworkTier.thumbnail,
                                      cacheWidth: 120,
                                      fit: BoxFit.contain,
                                      errorWidget: Icon(
                                        Icons.tv_rounded,
                                        color: subColor,
                                        size: 18,
                                      ),
                                    )
                                  : Icon(Icons.tv_rounded,
                                      color: subColor, size: 18),
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    ch.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: headingColor,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    ch.group,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: subColor,
                                      fontSize: 10,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              )
            else
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 76,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: appPagePaddingHorizontal,
                      vertical: 4,
                    ),
                    itemCount: filteredChannels.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 10),
                    itemBuilder: (context, i) {
                      final ch = filteredChannels[i];
                      return TvFocusable(
                        onTap: () => _playChannel(ch),
                        borderRadius: BorderRadius.circular(14),
                        focusScale: 1.03,
                        child: Container(
                          width: 170,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: surface,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: border, width: 0.8),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 34,
                                height: 34,
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.4),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: ch.logo.isNotEmpty
                                    ? FastArtwork(
                                        url: ch.logo,
                                        tier: ArtworkTier.thumbnail,
                                        cacheWidth: 120,
                                        fit: BoxFit.contain,
                                        errorWidget: Icon(
                                          Icons.tv_rounded,
                                          color: subColor,
                                          size: 18,
                                        ),
                                      )
                                    : Icon(Icons.tv_rounded,
                                        color: subColor, size: 18),
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      ch.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: headingColor,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      ch.group,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: subColor,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
          ],
          if (_selectedFilter != 'Canales TV') ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  18,
                  appPagePaddingHorizontal,
                  10,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _activeCategory != null
                          ? '${_activeCategory!.label}${_selectedFilter == 'Todos' ? '' : ' ($_selectedFilter)'}'
                          : (_activeQuery.isEmpty
                              ? (_selectedFilter == 'Todos'
                                  ? 'Tendencias'
                                  : 'Tendencias ($_selectedFilter)')
                              : 'Resultados ($_selectedFilter)'),
                      style: appSectionTitleStyle(context),
                    ),
                    Text(
                      _canLoadMoreForCurrentView && filteredVod.isNotEmpty
                          ? '${filteredVod.length}+'
                          : '${filteredVod.length}',
                      style: TextStyle(
                        color: subColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (filteredVod.isEmpty &&
                (_bootstrapping || _searchingNotifier.value || _loadingMore))
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(40),
                  child: Center(
                    child: CircularProgressIndicator(
                      color: accent,
                      strokeWidth: 2.2,
                    ),
                  ),
                ),
              )
            else if (filteredVod.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(40),
                  child: Center(
                    child: Column(
                      children: [
                        InutilIcon(InutilGlyph.search, size: 42, color: subColor),
                        const SizedBox(height: 12),
                        Text(
                          _activeQuery.isEmpty
                              ? 'No se pudieron cargar títulos de ${_activeCategory?.label ?? _selectedFilter}'
                              : 'Sin resultados para "$_activeQuery"',
                          textAlign: TextAlign.center,
                          style: appListCardSubtitleStyle(context),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  0,
                  appPagePaddingHorizontal,
                  20,
                ),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    childAspectRatio: 0.56,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 14,
                  ),
                  itemCount: filteredVod.length,
                  itemBuilder: (context, i) {
                    if (i >= filteredVod.length - 6 &&
                        !_loadingMore &&
                        _canLoadMoreForCurrentView) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) unawaited(_loadMore());
                      });
                    }
                    final it = filteredVod[i];
                    return PosterCard(
                      key: ValueKey(it.id),
                      item: it,
                      expandInGrid: true,
                      onTap: () => _showDetails(it),
                    );
                  },
                ),
              ),
              if (_loadingMore)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            color: accent,
                            strokeWidth: 2,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          'Cargando más títulos...',
                          style: TextStyle(
                            color: subColor,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }
}

class _BrowseCategory {
  final String id;
  final String label;
  final String? movieGenre;
  final String? seriesCategory;
  final String? animeGenre;
  final String? channelGroup;
  final String filter;
  final IconData icon;
  final Color start;
  final Color end;
  final List<String> keywords;

  const _BrowseCategory({
    required this.id,
    required this.label,
    this.movieGenre,
    this.seriesCategory,
    this.animeGenre,
    this.channelGroup,
    required this.filter,
    required this.icon,
    required this.start,
    required this.end,
    required this.keywords,
  });
}
