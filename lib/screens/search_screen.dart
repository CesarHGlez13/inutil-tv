import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/artwork_cache_service.dart';
import '../services/play_target.dart';
import '../services/adult_content_filter.dart';
import '../services/profile_service.dart';
import '../services/remote_catalog_service.dart';
import '../services/series_health_service.dart';
import '../services/stream_validator.dart';
import '../services/tmdb_enrichment_service.dart';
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
import '../widgets/private_vault_gate.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/vod_detail_modal.dart';
import 'player_screen.dart';

/// Búsqueda global unificada de InútilTV v3.0 (Cine, Series, Anime y TV en Vivo).
/// Normalización sin tildes + coincidencia tolerante a 1 error tipográfico
/// (Levenshtein ≤ 1 en palabras de ≥ 4 letras, estilo Netflix) con costo 0 MB.
bool fuzzyMatchesSearch(String text, String rawQuery) {
  final normText = _foldAccentsLower(text);
  final normQuery = _foldAccentsLower(rawQuery).trim();
  if (normQuery.isEmpty) return true;
  if (normText.contains(normQuery)) return true;

  final qTokens =
      normQuery.split(RegExp(r'\s+')).where((t) => t.length >= 2).toList();
  if (qTokens.isEmpty) return false;
  final tWords =
      normText.split(RegExp(r'[^a-z0-9]+')).where((w) => w.isNotEmpty).toList();

  for (final qt in qTokens) {
    if (normText.contains(qt)) continue;
    if (qt.length < 4) return false;
    final matched = tWords.any((w) {
      if ((w.length - qt.length).abs() > 1) return false;
      return _levenshteinAtMostOne(w, qt);
    });
    if (!matched) return false;
  }
  return true;
}

String _foldAccentsLower(String input) {
  return input
      .toLowerCase()
      .replaceAll('á', 'a')
      .replaceAll('é', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ú', 'u')
      .replaceAll('ü', 'u')
      .replaceAll('ñ', 'n');
}

bool _levenshteinAtMostOne(String a, String b) {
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

class SearchScreen extends StatefulWidget {
  final String? initialQuery;
  final String? initialFilter;
  final int? initialPersonId;
  final String? initialPersonName;
  final String? initialPersonPhotoUrl;

  const SearchScreen({
    super.key,
    this.initialQuery,
    this.initialFilter,
    this.initialPersonId,
    this.initialPersonName,
    this.initialPersonPhotoUrl,
  });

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

  // Filmografía completa de Actor / Director (paginación infinita TMDB)
  TmdbPersonResult? _activePerson;
  List<TmdbPersonResult> _matchedPeople = [];
  int _personPage = 0;
  bool _personHasMore = false;
  int _personTotalResults = 0;
  final Set<String> _personSeenIds = {};
  String _personGenreFilter = 'Todos';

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
  String _audioFilter = 'Todos'; // 'Todos' | 'Latino' | 'Sub'
  bool _onlyAiring = false;
  String _sortMode = 'Relevancia'; // 'Relevancia' | 'Recientes' | 'Rating'
  _BrowseCategory? _activeCategory;
  final Map<String, String> _categoryArtwork = {};
  static const List<String> _filters = [
    'Todos',
    'Películas',
    'Series',
    'Anime',
    'Reparto',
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
        final matchCh = _allChannels.where(
            (c) => c.group == cat.channelGroup && c.logo.startsWith('http'));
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

    final token = ++_requestToken;
    if (cat.channelGroup != null) {
      _searchingNotifier.value = false;
      final grp = cat.channelGroup!.toLowerCase();
      final sports = _allChannels
          .where((c) => c.group.toLowerCase().contains(grp))
          .toList();
      setState(() {
        _activeQuery = '';
        _activeCategory = cat;
        _selectedFilter = 'Canales TV';
        _matchedChannels = sports;
        _matchedVod = [];
        _loadingMore = false;
        _catMovieHasMore = false;
        _catSeriesHasMore = false;
        _catAnimeHasMore = false;
      });
      return;
    }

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

    final cleanNew =
        SeriesHealthService.instance.filterAndRankItems(interleaved);
    _searchingNotifier.value = false;
    setState(() {
      _loadingMore = false;
      _matchedVod = initial ? cleanNew : [..._matchedVod, ...cleanNew];
      if (initial &&
          cleanNew.isNotEmpty &&
          cleanNew.first.poster.startsWith('http')) {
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
    try {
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
    } finally {
      if (mounted && _loadingMore && token == _requestToken) {
        setState(() => _loadingMore = false);
      }
    }
  }

  bool get _canLoadMoreForCurrentView {
    if (_bootstrapping ||
        _searchingNotifier.value ||
        _selectedFilter == 'Canales TV' ||
        _selectedFilter == 'Reparto') {
      return false;
    }
    if (_activePerson != null) {
      return _personHasMore;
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
    final person = _activePerson;
    if (person != null) {
      await _loadPersonFilmographyPage(person, token, initial: false);
      return;
    }
    final cat = _activeCategory;
    if (cat != null && cat.channelGroup == null) {
      await _loadCategoryPage(cat, token, initial: false);
    } else if (_activeQuery.isEmpty && cat == null) {
      await _loadMoreTrending(token);
    }
  }

  Future<void> _selectPerson(TmdbPersonResult person) async {
    if (!TvModeService.instance.isTv) {
      HapticFeedback.selectionClick();
    }
    _debounce?.cancel();
    _controller.text = person.name;
    _hasText.value = true;
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }

    final token = ++_requestToken;
    _searchingNotifier.value = true;
    _personSeenIds.clear();
    setState(() {
      _bootstrapping = false;
      _activePerson = person;
      _activeCategory = null;
      _activeQuery = person.name;
      if (_selectedFilter == 'Reparto' || _selectedFilter == 'Canales TV') {
        _selectedFilter = 'Todos';
      }
      _personGenreFilter = 'Todos';
      _personPage = 0;
      _personHasMore = true;
      _personTotalResults = 0;
      _matchedVod = [];
      _matchedChannels = [];
      _loadingMore = false;
    });

    await _loadPersonFilmographyPage(person, token, initial: true);
    // Pre-cargar página 2 automáticamente para mostrar 35–40+ títulos al instante
    if (mounted &&
        token == _requestToken &&
        _personHasMore &&
        _matchedVod.length < 32) {
      await _loadPersonFilmographyPage(person, token, initial: false);
    }
  }

  Future<void> _loadPersonFilmographyPage(
    TmdbPersonResult person,
    int token, {
    required bool initial,
  }) async {
    if (!initial && mounted) {
      setState(() => _loadingMore = true);
    }
    final nextPage = _personPage + 1;
    final pageRes = await TmdbEnrichmentService.instance.fetchPersonFilmography(
      personId: person.id,
      page: nextPage,
    );
    if (!mounted || token != _requestToken) return;

    final fresh = <VodItem>[];
    for (final it in pageRes.items) {
      final key = VodCatalogService.canonicalShowKey(it);
      if (_personSeenIds.add(key)) {
        fresh.add(it);
      }
    }

    _personPage = nextPage;
    _personHasMore = pageRes.hasMore && fresh.isNotEmpty;
    if (pageRes.totalResults > _personTotalResults) {
      _personTotalResults = pageRes.totalResults;
    }
    _searchingNotifier.value = false;
    setState(() {
      _loadingMore = false;
      _matchedVod = initial ? fresh : [..._matchedVod, ...fresh];
    });
  }

  void _clearActivePerson() {
    _controller.clear();
    _hasText.value = false;
    setState(() {
      _activePerson = null;
      _activeQuery = '';
      _matchedPeople = [];
      _personGenreFilter = 'Todos';
      _personPage = 0;
      _personHasMore = false;
      _personTotalResults = 0;
      _loadingMore = false;
      _selectedFilter = 'Todos';
      _matchedChannels = _allChannels.take(12).toList();
      _matchedVod = _buildInterleavedTrending();
    });
    if (_trendingMovies.isEmpty &&
        _trendingSeries.isEmpty &&
        _trendingAnime.isEmpty) {
      unawaited(_bootstrap());
    }
  }

  List<String> get _personAvailableGenres {
    if (_activePerson == null) return const [];
    final isKids = ProfileService.instance.isKidsMode;
    final counts = <String, int>{};
    for (final it in _matchedVod) {
      for (final raw in it.genre.split(RegExp(r'[·,/|]'))) {
        final g = raw.trim();
        if (g.isEmpty || g == 'Cine' || g == 'Anime') continue;
        if (isKids && !ProfileService.instance.isGenreChipAllowed(g)) continue;
        counts[g] = (counts[g] ?? 0) + 1;
      }
    }
    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return ['Todos', ...sorted.take(10).map((e) => e.key)];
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
    if (_selectedFilter == 'Reparto' || _selectedFilter == 'Canales TV') {
      return const [];
    }
    List<VodItem> items;
    if (_activeQuery.isEmpty &&
        _activeCategory == null &&
        _activePerson == null) {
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
        default:
          items = _matchedVod;
          break;
      }
    } else {
      switch (_selectedFilter) {
        case 'Películas':
          items = _matchedVod.where((it) => !it.isSeries).toList();
          break;
        case 'Series':
          items =
              _matchedVod.where((it) => it.isSeries && !it.isAnime).toList();
          break;
        case 'Anime':
          items = _matchedVod.where((it) => it.isAnime).toList();
          break;
        default:
          items = _matchedVod;
          break;
      }
    }
    // Modo Niños: solo se oculta lo marcado adulto por la BD.
    var out = ProfileService.instance.isKidsMode
        ? items.where((v) => !ProfileService.isExplicitAdult(v)).toList()
        : List<VodItem>.of(items);

    // Filtro por género dentro de filmografía de Actor/Director
    if (_activePerson != null && _personGenreFilter != 'Todos') {
      final target = _foldAccentsLower(_personGenreFilter);
      out = out
          .where((it) => _foldAccentsLower(it.genre).contains(target))
          .toList();
    }

    // Filtros avanzados combinables (Audio, En emisión, Orden)
    if (_audioFilter == 'Latino') {
      out = out.where((it) {
        final g = it.genre.toLowerCase();
        final t = it.title.toLowerCase();
        return g.contains('latino') ||
            t.contains('latino') ||
            it.provider == 'pelisflix' ||
            it.provider == 'cuevana' ||
            it.provider == 'verhdlink' ||
            it.provider == 'latino_series';
      }).toList();
    } else if (_audioFilter == 'Sub') {
      out = out.where((it) {
        final g = it.genre.toLowerCase();
        return g.contains('sub') ||
            it.provider == 'jkanime' ||
            it.provider == 'tioanime' ||
            it.isAnime;
      }).toList();
    }

    if (_onlyAiring) {
      out = out.where((it) => it.isAiring).toList();
    }

    if (_sortMode == 'Recientes') {
      int parseYear(String y) {
        final m = RegExp(r'(19|20)\d{2}').firstMatch(y);
        return m != null ? (int.tryParse(m.group(0)!) ?? 0) : 0;
      }

      out.sort((a, b) => parseYear(b.year).compareTo(parseYear(a.year)));
    } else if (_sortMode == 'Rating') {
      double parseRating(String r) =>
          double.tryParse(r.replaceAll(',', '.').trim()) ?? 0.0;
      out.sort(
          (a, b) => parseRating(b.rating).compareTo(parseRating(a.rating)));
    }

    return out;
  }

  List<Channel> get _filteredChannels {
    if (_activePerson != null ||
        _selectedFilter == 'Reparto' ||
        _selectedFilter == 'Películas' ||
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

  List<_BrowseCategory> get _visibleBrowseCategories =>
      ProfileService.instance.isKidsMode
          ? _browseCategories
              .where((c) => ProfileService.instance.isGenreChipAllowed(c.label))
              .toList()
          : _browseCategories;

  void _onProfileChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    ProfileService.instance.addListener(_onProfileChanged);
    AdultContentFilter.instance.addListener(_onProfileChanged);
    _scrollController.addListener(_onScroll);
    if (widget.initialFilter != null &&
        _filters.contains(widget.initialFilter)) {
      _selectedFilter = widget.initialFilter!;
    }
    final initPersonId = widget.initialPersonId;
    final initPersonName = widget.initialPersonName?.trim() ?? '';
    final initQ = widget.initialQuery?.trim() ?? '';
    if (initPersonId != null && initPersonId > 0 && initPersonName.isNotEmpty) {
      _controller.text = initPersonName;
      _hasText.value = true;
      _bootstrapping = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(
          _selectPerson(
            TmdbPersonResult(
              id: initPersonId,
              name: initPersonName,
              profileUrl: widget.initialPersonPhotoUrl ?? '',
            ),
          ),
        );
      });
    } else if (initPersonName.isNotEmpty) {
      _controller.text = initPersonName;
      _hasText.value = true;
      _bootstrapping = false;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final people = await TmdbEnrichmentService.instance
            .searchPeople(initPersonName, limit: 3);
        if (!mounted) return;
        if (people.isNotEmpty) {
          unawaited(_selectPerson(people.first));
        } else {
          unawaited(_runSearchNow(initPersonName));
        }
      });
    } else if (initQ.isNotEmpty) {
      _controller.text = initQ;
      _hasText.value = true;
      _bootstrapping = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runSearchNow(initQ);
      });
    } else {
      _bootstrap();
    }
    _SearchScreenState._activeInstance = this;
  }

  @override
  void dispose() {
    ProfileService.instance.removeListener(_onProfileChanged);
    AdultContentFilter.instance.removeListener(_onProfileChanged);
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
      if (_activeQuery.isNotEmpty ||
          _activeCategory != null ||
          _activePerson != null) {
        _activeQuery = '';
        _activeCategory = null;
        _activePerson = null;
        _matchedPeople = [];
        _personGenreFilter = 'Todos';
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
    if (moveFocusToResults &&
        !ProfileService.instance.isKidsMode &&
        (q == '/18' || q == '1818')) {
      _controller.clear();
      _hasText.value = false;
      if (mounted) {
        unawaited(PrivateVaultGate.open(context));
      }
      return;
    }
    if (_hasText.value != q.isNotEmpty) {
      _hasText.value = q.isNotEmpty;
    }
    if (q.isEmpty) {
      _searchingNotifier.value = false;
      _activeQuery = '';
      _activeCategory = null;
      _activePerson = null;
      _matchedPeople = [];
      _personGenreFilter = 'Todos';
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
    _activePerson = null;
    _personGenreFilter = 'Todos';
    _personPage = 0;
    _personHasMore = false;
    _loadingMore = false;
    _searchingNotifier.value = true;
    final profile = ProfileService.instance;
    final matchedCh = _allChannels
        .where((c) =>
            profile.isChannelAllowed(c) &&
            (fuzzyMatchesSearch(c.name, q) || fuzzyMatchesSearch(c.group, q)))
        .take(120)
        .toList();

    // Búsqueda instantánea local (0 ms, tolerante a acentos y errores
    // tipográficos) para pintar resultados al vuelo mientras los scrapers
    // remotos terminan de responder.
    List<VodItem> computeLocalFuzzyHits() {
      if (q.length < 2) return const <VodItem>[];
      final pool = <VodItem>[
        ..._trendingMovies,
        ..._trendingSeries,
        ..._trendingAnime,
        ..._catalog.cachedAllVod,
        ..._xuper.getLiveMovies(),
        ..._xuper.getSeries(),
        ..._xuper.getAnime(),
        for (final rail in XuperService().getVodCategories().values) ...rail,
      ];
      final seen = <String>{};
      final hits = <VodItem>[];
      for (final it in pool) {
        if (!seen.add(it.id)) continue;
        if (profile.isKidsMode && ProfileService.isExplicitAdult(it)) continue;
        if (fuzzyMatchesSearch('${it.title} ${it.genre}', q)) {
          hits.add(it);
        }
      }
      return hits.isEmpty
          ? const <VodItem>[]
          : SeriesHealthService.instance.filterAndRankItems(
              VodCatalogService.filterAndRankSearchResults(hits, q),
              preserveOrder: true,
            );
    }

    final localInstantHits = computeLocalFuzzyHits();
    if (mounted && (localInstantHits.isNotEmpty || matchedCh.isNotEmpty)) {
      _activeQuery = q;
      setState(() {
        _matchedChannels = matchedCh;
        _matchedVod = localInstantHits;
      });
    }

    // Búsqueda remota paralela: catálogo VOD + Actores/Directores en TMDB
    final parallel = await Future.wait<Object>([
      _catalog.search(q).catchError((_) => <VodItem>[]),
      q.length >= 2
          ? TmdbEnrichmentService.instance
              .searchPeople(q, limit: 12)
              .catchError((_) => <TmdbPersonResult>[])
          : Future.value(const <TmdbPersonResult>[]),
    ]);
    if (!mounted || token != _requestToken) return;

    final rawVod = parallel[0] as List<VodItem>;
    final matchedPeople = parallel[1] as List<TmdbPersonResult>;

    var vodResults = SeriesHealthService.instance
        .filterAndRankItems(
          rawVod,
          preserveOrder: true,
        )
        .where((v) => !profile.isKidsMode || !ProfileService.isExplicitAdult(v))
        .toList();
    // Rescate tolerante a errores tipográficos si el buscador remoto devolvió
    // vacío o no incluyó algún título ya cargado en caché local.
    if (vodResults.isEmpty && localInstantHits.isNotEmpty) {
      vodResults = localInstantHits;
    } else if (localInstantHits.isNotEmpty) {
      final seenKeys =
          vodResults.map(VodCatalogService.canonicalShowKey).toSet();
      for (final hit in localInstantHits) {
        if (seenKeys.add(VodCatalogService.canonicalShowKey(hit))) {
          vodResults.add(hit);
        }
      }
    }

    // Buscador Inteligente (Español ↔ Inglés + errores tipográficos vía TMDB):
    // si los scrapers devolvieron pocos títulos, traducimos el nombre oficial
    // y original en TMDB para encontrar el título real en el catálogo.
    if (vodResults.length < 3 && q.length >= 3) {
      final smartAliases = await TmdbEnrichmentService.instance
          .resolveSmartTitleAliases(q, limit: 3);
      if (!mounted || token != _requestToken) return;
      if (smartAliases.isNotEmpty) {
        final aliasBatches = await Future.wait(
          smartAliases.map(
            (a) => _catalog.search(a).catchError((_) => <VodItem>[]),
          ),
        );
        if (!mounted || token != _requestToken) return;
        final seenKeys =
            vodResults.map(VodCatalogService.canonicalShowKey).toSet();
        for (final batch in aliasBatches) {
          final filtered = SeriesHealthService.instance
              .filterAndRankItems(batch, preserveOrder: true)
              .where(
                (v) =>
                    !profile.isKidsMode || !ProfileService.isExplicitAdult(v),
              );
          for (final item in filtered.take(6)) {
            if (seenKeys.add(VodCatalogService.canonicalShowKey(item))) {
              vodResults.add(item);
            }
          }
        }
      }
    }

    // Si el usuario buscó el nombre de un Actor o Director (ej. "Keanu Reeves",
    // "Tom Cruise", "Scarlett Johansson") y los resultados de título son pocos,
    // cargamos automáticamente su filmografía real desde TMDB!
    TmdbPersonResult? autoLoadedPerson;
    if (matchedPeople.isNotEmpty &&
        vodResults.length < 4 &&
        q.length >= 3 &&
        fuzzyMatchesSearch(matchedPeople.first.name, q)) {
      final topPerson = matchedPeople.first;
      final filmPage = await TmdbEnrichmentService.instance
          .fetchPersonFilmography(personId: topPerson.id, page: 1);
      if (!mounted || token != _requestToken) return;
      if (filmPage.items.isNotEmpty) {
        final seenKeys =
            vodResults.map(VodCatalogService.canonicalShowKey).toSet();
        for (final item in filmPage.items) {
          if (seenKeys.add(VodCatalogService.canonicalShowKey(item))) {
            vodResults.add(item);
          }
        }
        autoLoadedPerson = topPerson;
        _personPage = 1;
        _personHasMore = filmPage.hasMore;
        _personTotalResults = filmPage.totalResults;
        _personSeenIds
          ..clear()
          ..addAll(seenKeys);
      }
    }

    // Rescate editorial por Estudio/Productora (ej. "MAPPA", "Studio Ghibli", "A24")
    if (vodResults.length < 2 && q.length >= 3 && autoLoadedPerson == null) {
      final creditTitles = await TmdbEnrichmentService.instance
          .resolveTitlesForPersonOrStudio(q, limit: 6);
      if (!mounted || token != _requestToken) return;
      if (creditTitles.isNotEmpty) {
        final extraBatches = await Future.wait(
          creditTitles.map(
            (t) => _catalog.search(t).catchError((_) => <VodItem>[]),
          ),
        );
        if (!mounted || token != _requestToken) return;
        final seenKeys =
            vodResults.map(VodCatalogService.canonicalShowKey).toSet();
        for (final batch in extraBatches) {
          final filtered = SeriesHealthService.instance
              .filterAndRankItems(batch, preserveOrder: true)
              .where(
                (v) =>
                    !profile.isKidsMode || !ProfileService.isExplicitAdult(v),
              );
          for (final item in filtered.take(4)) {
            if (seenKeys.add(VodCatalogService.canonicalShowKey(item))) {
              vodResults.add(item);
            }
          }
        }
      }
    }
    if (!mounted || token != _requestToken) return;

    _activeQuery = q;
    _searchingNotifier.value = false;
    setState(() {
      _matchedChannels = matchedCh;
      _matchedPeople = matchedPeople;
      _activePerson = autoLoadedPerson;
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
    final pool = <VodItem>[
      ..._matchedVod,
      ..._trendingMovies,
      ..._trendingSeries,
      ..._trendingAnime,
      ..._catalog.cachedAllVod,
    ];
    final similar = VodCatalogService.findSimilarItems(item, pool, limit: 18);
    VodDetailModal.show(
      context,
      item,
      recommendations: similar,
      onSelectSimilar: _showDetails,
    );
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
                    ? 'Escribe título, actor o director y pulsa Buscar...'
                    : 'Buscar películas, series, actores, directores o canales...',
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
                      if (_filteredVod.length < 18 &&
                          _canLoadMoreForCurrentView) {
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
          // Barra compacta de filtros combinables (Audio, En emisión, Orden)
          if (_selectedFilter != 'Canales TV' && _selectedFilter != 'Reparto')
            SliverToBoxAdapter(
              child: SizedBox(
                height: 36,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: appPagePaddingHorizontal,
                    vertical: 3,
                  ),
                  children: [
                    _buildCompactToggleChip(
                      context,
                      key: const ValueKey('search-filter-audio'),
                      icon: Icons.translate_rounded,
                      label: _audioFilter == 'Todos'
                          ? 'Audio: Todos'
                          : 'Audio: $_audioFilter',
                      active: _audioFilter != 'Todos',
                      accent: accent,
                      surface: surface,
                      border: border,
                      subColor: subColor,
                      onTap: () {
                        setState(() {
                          _audioFilter = _audioFilter == 'Todos'
                              ? 'Latino'
                              : (_audioFilter == 'Latino' ? 'Sub' : 'Todos');
                        });
                      },
                    ),
                    const SizedBox(width: 8),
                    _buildCompactToggleChip(
                      context,
                      key: const ValueKey('search-filter-airing'),
                      icon: Icons.podcasts_rounded,
                      label: 'En emisión',
                      active: _onlyAiring,
                      accent: const Color(0xFF10B981),
                      surface: surface,
                      border: border,
                      subColor: subColor,
                      onTap: () => setState(() => _onlyAiring = !_onlyAiring),
                    ),
                    const SizedBox(width: 8),
                    _buildCompactToggleChip(
                      context,
                      key: const ValueKey('search-filter-sort'),
                      icon: Icons.sort_rounded,
                      label: 'Orden: $_sortMode',
                      active: _sortMode != 'Relevancia',
                      accent: accent,
                      surface: surface,
                      border: border,
                      subColor: subColor,
                      onTap: () {
                        setState(() {
                          _sortMode = _sortMode == 'Relevancia'
                              ? 'Recientes'
                              : (_sortMode == 'Recientes'
                                  ? 'Rating'
                                  : 'Relevancia');
                        });
                      },
                    ),
                    if (_audioFilter != 'Todos' ||
                        _onlyAiring ||
                        _sortMode != 'Relevancia') ...[
                      const SizedBox(width: 8),
                      _buildCompactToggleChip(
                        context,
                        icon: Icons.close_rounded,
                        label: 'Limpiar',
                        active: false,
                        accent: accent,
                        surface: surface,
                        border: border,
                        subColor: subColor,
                        onTap: () {
                          setState(() {
                            _audioFilter = 'Todos';
                            _onlyAiring = false;
                            _sortMode = 'Relevancia';
                          });
                        },
                      ),
                    ],
                  ],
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
                          color: Theme.of(context).brightness == Brightness.dark
                              ? _activeCategory!.start.withValues(alpha: 0.24)
                              : _activeCategory!.start.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color:
                                _activeCategory!.start.withValues(alpha: 0.65),
                            width: 0.9,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _activeCategory!.icon,
                              size: 15,
                              color: Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? Colors.white
                                  : _activeCategory!.end,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _activeCategory!.label,
                              style: TextStyle(
                                color: Theme.of(context).brightness ==
                                        Brightness.dark
                                    ? Colors.white
                                    : _activeCategory!.end,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Icon(
                              Icons.close_rounded,
                              size: 15,
                              color: Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? Colors.white70
                                  : _activeCategory!.end
                                      .withValues(alpha: 0.72),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          // Encabezado de Filmografía Completa de Actor / Director + chips de género
          if (_activePerson != null && _selectedFilter != 'Reparto')
            SliverToBoxAdapter(
              child: _buildActivePersonHeader(
                context,
                person: _activePerson!,
                accent: accent,
                onAccent: onAccent,
                surface: surface,
                border: border,
                headingColor: headingColor,
                subColor: subColor,
              ),
            ),
          // Carrusel / cuadrícula de Actores y Reparto coincidentes
          if (_matchedPeople.isNotEmpty &&
              (_selectedFilter == 'Reparto' ||
                  (_activePerson == null &&
                      _selectedFilter != 'Canales TV'))) ...[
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
                      'Actores y Reparto',
                      style: appSectionTitleStyle(context),
                    ),
                    Text(
                      '${_matchedPeople.length}',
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
            if (_selectedFilter == 'Reparto')
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  4,
                  appPagePaddingHorizontal,
                  24,
                ),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: screenWidth > 900 ? 4 : 2,
                    childAspectRatio: 2.35,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemCount: _matchedPeople.length,
                  itemBuilder: (context, idx) => _buildPersonCard(
                    context,
                    person: _matchedPeople[idx],
                    surface: surface,
                    border: border,
                    headingColor: headingColor,
                    subColor: subColor,
                    accent: accent,
                  ),
                ),
              )
            else
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 112,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: appPagePaddingHorizontal,
                      vertical: 4,
                    ),
                    itemCount: _matchedPeople.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 10),
                    itemBuilder: (context, idx) => _buildPersonPillCard(
                      context,
                      person: _matchedPeople[idx],
                      surface: surface,
                      border: border,
                      headingColor: headingColor,
                      subColor: subColor,
                      accent: accent,
                    ),
                  ),
                ),
              ),
          ] else if (_selectedFilter == 'Reparto')
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(40),
                child: Center(
                  child: Column(
                    children: [
                      Icon(Icons.people_alt_rounded,
                          size: 42, color: subColor),
                      const SizedBox(height: 12),
                      Text(
                        _activeQuery.isEmpty
                            ? 'Escribe el nombre de un actor, actriz o director para ver toda su filmografía.'
                            : 'No se encontraron actores ni directores para "$_activeQuery".',
                        textAlign: TextAlign.center,
                        style: appListCardSubtitleStyle(context),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_activeQuery.isEmpty &&
              _activeCategory == null &&
              _activePerson == null &&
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
                itemCount: _visibleBrowseCategories.length,
                itemBuilder: (context, idx) {
                  final cat = _visibleBrowseCategories[idx];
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
                                      color:
                                          Colors.black.withValues(alpha: 0.28),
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
          if (_selectedFilter != 'Canales TV' &&
              _selectedFilter != 'Reparto') ...[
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
                    Expanded(
                      child: Text(
                        _activePerson != null
                            ? 'Filmografía de ${_activePerson!.name}${_personGenreFilter == 'Todos' ? '' : ' · $_personGenreFilter'}'
                            : (_activeCategory != null
                                ? '${_activeCategory!.label}${_selectedFilter == 'Todos' ? '' : ' ($_selectedFilter)'}'
                                : (_activeQuery.isEmpty
                                    ? (_selectedFilter == 'Todos'
                                        ? 'Tendencias'
                                        : 'Tendencias ($_selectedFilter)')
                                    : 'Resultados ($_selectedFilter)')),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: appSectionTitleStyle(context),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _activePerson != null &&
                              _personTotalResults > filteredVod.length &&
                              _personGenreFilter == 'Todos' &&
                              _selectedFilter == 'Todos'
                          ? '${filteredVod.length} de $_personTotalResults'
                          : (_canLoadMoreForCurrentView &&
                                  filteredVod.isNotEmpty
                              ? '${filteredVod.length}+'
                              : '${filteredVod.length}'),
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
                        InutilIcon(InutilGlyph.search,
                            size: 42, color: subColor),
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

  Widget _buildActivePersonHeader(
    BuildContext context, {
    required TmdbPersonResult person,
    required Color accent,
    required Color onAccent,
    required Color surface,
    required Color border,
    required Color headingColor,
    required Color subColor,
  }) {
    final genres = _personAvailableGenres;
    final totalLabel = _personTotalResults > 0
        ? '$_personTotalResults títulos en filmografía'
        : '${_matchedVod.length} títulos encontrados';
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        appPagePaddingHorizontal,
        10,
        appPagePaddingHorizontal,
        2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            key: const ValueKey('search-active-person-banner'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: accent.withValues(alpha: 0.45),
                width: 0.9,
              ),
            ),
            child: Row(
              children: [
                ClipOval(
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: person.profileUrl.isNotEmpty
                        ? FastArtwork(
                            url: person.profileUrl,
                            tier: ArtworkTier.thumbnail,
                            fit: BoxFit.cover,
                            errorWidget: _personAvatarFallback(surface, subColor),
                          )
                        : _personAvatarFallback(surface, subColor),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        person.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: headingColor,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${person.departmentLabelEs} · $totalLabel',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: subColor,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                TvFocusable(
                  onTap: _clearActivePerson,
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.close_rounded, size: 14, color: accent),
                        const SizedBox(width: 4),
                        Text(
                          'Salir',
                          style: TextStyle(
                            color: accent,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (genres.length > 2) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 32,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: genres.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (context, idx) {
                  final g = genres[idx];
                  final selected = _personGenreFilter == g;
                  return TvFocusable(
                    onTap: () => setState(() => _personGenreFilter = g),
                    borderRadius: BorderRadius.circular(14),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: selected ? accent : surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: selected ? accent : border,
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        g,
                        style: TextStyle(
                          color: selected ? onAccent : subColor,
                          fontSize: 11.5,
                          fontWeight:
                              selected ? FontWeight.w800 : FontWeight.w600,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _personAvatarFallback(Color surface, Color subColor) => ColoredBox(
        color: surface,
        child: Center(
          child: Icon(Icons.person_rounded, size: 24, color: subColor),
        ),
      );

  Widget _buildPersonPillCard(
    BuildContext context, {
    required TmdbPersonResult person,
    required Color surface,
    required Color border,
    required Color headingColor,
    required Color subColor,
    required Color accent,
  }) {
    return TvFocusable(
      key: ValueKey('search-person-${person.id}'),
      onTap: () => unawaited(_selectPerson(person)),
      borderRadius: BorderRadius.circular(14),
      focusScale: 1.03,
      child: Container(
        width: 86,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: border, width: 0.8),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ClipOval(
              child: SizedBox(
                width: 48,
                height: 48,
                child: person.profileUrl.isNotEmpty
                    ? FastArtwork(
                        url: person.profileUrl,
                        tier: ArtworkTier.thumbnail,
                        fit: BoxFit.cover,
                        errorWidget: _personAvatarFallback(surface, subColor),
                      )
                    : _personAvatarFallback(surface, subColor),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              person.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: headingColor,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                height: 1.12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPersonCard(
    BuildContext context, {
    required TmdbPersonResult person,
    required Color surface,
    required Color border,
    required Color headingColor,
    required Color subColor,
    required Color accent,
  }) {
    final radius = AppColors.cardRadiusFor(context);
    final subtitle = person.knownForTitles.isNotEmpty
        ? person.knownForTitles.take(2).join(' · ')
        : person.departmentLabelEs;
    return TvFocusable(
      key: ValueKey('search-person-grid-${person.id}'),
      onTap: () => unawaited(_selectPerson(person)),
      borderRadius: BorderRadius.circular(radius),
      focusScale: 1.03,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: border, width: 0.8),
        ),
        child: Row(
          children: [
            ClipOval(
              child: SizedBox(
                width: 44,
                height: 44,
                child: person.profileUrl.isNotEmpty
                    ? FastArtwork(
                        url: person.profileUrl,
                        tier: ArtworkTier.thumbnail,
                        fit: BoxFit.cover,
                        errorWidget: _personAvatarFallback(surface, subColor),
                      )
                    : _personAvatarFallback(surface, subColor),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    person.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: headingColor,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: subColor,
                      fontSize: 10.5,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 18, color: accent),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactToggleChip(
    BuildContext context, {
    Key? key,
    required IconData icon,
    required String label,
    required bool active,
    required Color accent,
    required Color surface,
    required Color border,
    required Color subColor,
    required VoidCallback onTap,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = active ? (isDark ? Colors.white : accent) : subColor;
    return TvFocusable(
      key: key,
      onTap: () {
        if (!TvModeService.instance.isTv) {
          HapticFeedback.selectionClick();
        }
        onTap();
      },
      borderRadius: BorderRadius.circular(14),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: active ? accent.withValues(alpha: 0.18) : surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: active ? accent.withValues(alpha: 0.72) : border,
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: fg),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 11.5,
                fontWeight: active ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ],
        ),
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
