import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../screens/downloads_screen.dart';
import '../screens/player_screen.dart';
import '../screens/search_screen.dart';
import '../services/adult_content_filter.dart';
import '../services/app_remote_config_service.dart';
import '../services/artwork_cache_service.dart';
import '../services/franchise_continuity_service.dart';
import '../services/media_vault/media_vault_bridge.dart';
import '../services/my_list_service.dart';
import '../services/offline_vault_service.dart';
import '../services/playback_quality_and_timing.dart';
import '../services/profile_service.dart';
import '../services/remote_providers_config.dart';
import '../services/title_logo_service.dart';
import '../services/tmdb_enrichment_service.dart';
import '../services/trailer_service.dart';
import '../services/tv_mode_service.dart';
import '../services/tv_remote_service.dart';
import '../services/tv_taste_profile_service.dart';
import '../services/vod_catalog_service.dart';
import '../services/vod_playback_warmup_service.dart';
import '../services/watch_history.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../theme/inutil_icons.dart';
import 'dynamic_poster_canvas.dart';
import 'fast_artwork.dart';
import 'marquee_text.dart';
import 'poster_card.dart';
import 'story_share_sheet.dart';
import 'tv_focusable.dart';
import 'tv_remote_sheet.dart';
import 'watch_party_sheet.dart';

part 'vod_detail_tv_layout.dart';
part 'vod_detail_episodes_ui.dart';

/// Escala pura de estrellas (0..5) a partir del rating del proveedor (0-10).
/// Tolerante con comas europeas, vacío y basura ⇒ 0. Pública y sin contexto
/// para poder probarla sin widget (test/v3_3_19_cinematic_header_test.dart).
double starsFromRating(String rating) {
  final score =
      (double.tryParse(rating.replaceAll(',', '.')) ?? 0).clamp(0.0, 10.0);
  return score / 2;
}

/// Modal editorial de ficha VOD de InútilTV v3.0 — alineado con Inútil Music:
/// - Enriquece automáticamente sinopsis reales en español + portadas HD.
/// - Botón primario blanco puro (`#FFFFFF` / texto carbón `#07110A`) + botón Mi Lista.
/// - Temporadas completas y selector de rangos (`Ep. 1–50`, `51–100`, ...).
class VodDetailModal extends StatefulWidget {
  final VodItem item;
  final List<VodItem> recommendations;
  final void Function(VodItem)? onSelectSimilar;
  final ScrollController? scrollController;

  const VodDetailModal({
    super.key,
    required this.item,
    this.recommendations = const [],
    this.onSelectSimilar,
    this.scrollController,
  });

  static void show(
    BuildContext context,
    VodItem item, {
    List<VodItem> recommendations = const [],
    void Function(VodItem)? onSelectSimilar,
    bool skipKidsNetworkCheck = false,
  }) {
    // Defensa en profundidad del Perfil Niños: bloquea de inmediato cualquier
    // título marcado adulto por la BD (JKAnime/TMDB) o etiquetas explícitas.
    if (ProfileService.instance.isKidsMode &&
        ProfileService.isExplicitAdult(item)) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('Este título no está disponible en el Perfil Niños'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    // Si la calificación TMDB aún es desconocida, se consulta UNA sola vez
    // (`skipKidsNetworkCheck: true` evita bucle infinito cuando TMDB devuelve null).
    if (!skipKidsNetworkCheck &&
        ProfileService.instance.isKidsMode &&
        item.kidsAllowed == null &&
        AdultContentFilter.instance.tmdbKidsAllowed(item) == null) {
      VodDetailModal._openAfterKidsRating(
          context, item, recommendations, onSelectSimilar);
      return;
    }
    if (TvModeService.of(context)) {
      // Smart TV / Android TV: Pantalla completa inmersiva estilo Crunchyroll TV (10-foot UI)
      Navigator.of(context).push(
        PageRouteBuilder<void>(
          fullscreenDialog: true,
          opaque: true,
          pageBuilder: (context, animation, secondaryAnimation) =>
              VodDetailModal(
            item: item,
            recommendations: recommendations,
            onSelectSimilar: onSelectSimilar,
          ),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            return FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
              ),
              child: child,
            );
          },
        ),
      );
      return;
    }
    // Móvil: Pantalla completa estilo Crunchyroll con animación slide-up desde abajo
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        fullscreenDialog: true,
        opaque: false,
        barrierDismissible: true,
        barrierColor: Colors.black.withValues(alpha: 0.8),
        pageBuilder: (context, animation, secondaryAnimation) => VodDetailModal(
          item: item,
          recommendations: recommendations,
          onSelectSimilar: onSelectSimilar,
        ),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          const begin = Offset(0.0, 1.0);
          const end = Offset.zero;
          const curve = Curves.easeOutCubic;
          final tween =
              Tween(begin: begin, end: end).chain(CurveTween(curve: curve));
          return SlideTransition(
            position: animation.drive(tween),
            child: child,
          );
        },
      ),
    );
  }

  @override
  State<VodDetailModal> createState() => _VodDetailModalState();
  static Future<void> _openAfterKidsRating(
    BuildContext context,
    VodItem item,
    List<VodItem> recommendations,
    void Function(VodItem)? onSelectSimilar,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Comprobando contenido...'),
          duration: Duration(seconds: 1),
        ),
      );
    }
    final rating = await TmdbEnrichmentService.instance.fetchKidsRating(item);
    if (!context.mounted) return;
    if (rating == false) {
      messenger?.showSnackBar(
        const SnackBar(
          content: Text('Este título no está disponible en el Perfil Niños'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    final enriched = rating == null ? item : item.copyWith(kidsAllowed: rating);
    VodDetailModal.show(
      context,
      enriched,
      recommendations: recommendations,
      onSelectSimilar: onSelectSimilar,
      skipKidsNetworkCheck: true,
    );
  }

  static final Set<String> _ignoredSimilarGenreTokens = {
    '',
    'cine',
    'pelicula',
    'peliculas',
    'serie',
    'series',
    'lat',
    'latino',
    'sub',
    'sub espanol',
    'espanol',
    'castellano',
    'hd',
    '4k',
    'en emision',
  };

  static String _foldSimilarGenre(String input) => input
      .trim()
      .toLowerCase()
      .replaceAll('á', 'a')
      .replaceAll('é', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ú', 'u')
      .replaceAll('ü', 'u')
      .replaceAll('ñ', 'n');

  /// Extrae los géneros presentes en «Títulos Similares» ordenados por
  /// frecuencia para permitir organizarlos/filtrarlos con un toque.
  static List<String> extractSimilarGenres(
    List<VodItem> items, {
    bool? kidsMode,
  }) {
    final isKids = kidsMode ?? ProfileService.instance.isKidsMode;
    final counts = <String, int>{};
    final displayByKey = <String, String>{};

    for (final v in items) {
      final rawTokens = v.genre.split(RegExp(r'[·,/|]'));
      final seenInItem = <String>{};
      for (final raw in rawTokens) {
        final label = raw.trim();
        final norm = _foldSimilarGenre(label);
        if (norm.length < 3 || _ignoredSimilarGenreTokens.contains(norm)) {
          continue;
        }
        if (isKids && !ProfileService.isKidsAllowedGenreLabel(label)) {
          continue;
        }
        if (seenInItem.add(norm)) {
          counts[norm] = (counts[norm] ?? 0) + 1;
          displayByKey.putIfAbsent(norm, () => label);
        }
      }
    }

    final sorted = counts.entries.toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        if (c != 0) return c;
        return (displayByKey[a.key] ?? a.key)
            .compareTo(displayByKey[b.key] ?? b.key);
      });

    return [
      'Todos',
      ...sorted.take(8).map((e) => displayByKey[e.key]!),
    ];
  }

  /// Filtra la lista de «Títulos Similares» según el género elegido.
  static List<VodItem> filterSimilarByGenre(
    List<VodItem> items,
    String selectedGenre,
  ) {
    if (selectedGenre == 'Todos' || selectedGenre.trim().isEmpty) {
      return items;
    }
    final target = _foldSimilarGenre(selectedGenre);
    return items.where((v) {
      final tokens = v.genre.split(RegExp(r'[·,/|]'));
      return tokens.any((t) => _foldSimilarGenre(t) == target) ||
          _foldSimilarGenre(v.genre).contains(target);
    }).toList();
  }
}

class _VodDetailModalState extends State<VodDetailModal>
    with SingleTickerProviderStateMixin {
  static const _pageChunk = 50;
  String _selectedSimilarGenre = 'Todos';

  /// Revealed del lienzo de cabecera (v3.3.19): el arte entra desde negro con
  /// un fade lento y una deriva de escala mínima. Medido sobre la referencia
  /// (4 fotogramas del mismo modal): la banda superior pasa de brillo 14 → 34
  /// → 63 → 88, o sea un fade-in desde negro, no un salto. Se crea perezosamente
  /// y sólo si el sistema no pide reducir animaciones.
  AnimationController? _reveal;

  bool get _reduceMotion => WidgetsBinding
      .instance.platformDispatcher.accessibilityFeatures.disableAnimations;

  /// Alto del lienzo: la referencia deja el arte en ~55% de la pantalla con el
  /// rótulo dentro. Aquí 46% del alto, recortado a 640 px para que en paneles
  /// grandes el arte no se estire más de lo que resuelve el CDN.
  double _heroHeight(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height;
    return (h * 0.46).clamp(300.0, 640.0);
  }

  /// v3.3.20 — Fracción de colapso de la cabecera (0 = lienzo expandido,
  /// 1 = barra anclada). `FlexibleSpaceBarSettings` es el InheritedWidget que el
  /// delegate de `SliverAppBar` publica en cada frame de scroll, así que basta
  /// con depender de él para animar el fade del arte y el crossfade del rótulo
  /// sin un controller propio. Sin `SliverAppBar` alrededor devuelve 0.
  double _collapseFraction(BuildContext context) {
    final settings =
        context.dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
    if (settings == null) return 0.0;
    final delta = settings.maxExtent - settings.minExtent;
    if (delta <= 0) return 0.0;
    return ((settings.maxExtent - settings.currentExtent) / delta)
        .clamp(0.0, 1.0)
        .toDouble();
  }

  /// Envuelve el arte con el fade-in desde negro + deriva de escala.
  Widget _revealed(BuildContext context, Widget child) {
    final t = _reveal;
    if (t == null) return child;
    return FadeTransition(
      opacity: CurvedAnimation(parent: t, curve: Curves.easeOutCubic),
      child: ScaleTransition(
        alignment: Alignment.center,
        scale: Tween<double>(begin: 1.055, end: 1.0).animate(
          CurvedAnimation(parent: t, curve: Curves.easeOutQuart),
        ),
        child: child,
      ),
    );
  }

  final _catalog = VodCatalogService();
  final _history = WatchHistory();
  final _myList = MyListService.instance;
  final _vault = OfflineVaultService.instance;

  late VodItem _item;
  int _selectedSeason = 1;
  int _episodeChunkIndex = 0;
  bool _newestEpisodesFirst = false;
  String _selectedAudioLang = '';
  List<VodEpisode> _episodes = [];
  Map<int, int> _seasonCounts = const {};
  String? _titleLogoUrl;
  TmdbRichCredits? _credits;
  List<FranchiseRelatedEntry> _sagaEntries = const [];
  bool _loadingTrailer = false;

  void _setEpisodesList(List<VodEpisode> eps) {
    final normalized = VodEpisode.normalizeList(eps);
    _episodes = normalized;
    final seenBySeason = <int, Set<int>>{};
    for (final e in normalized) {
      seenBySeason
          .putIfAbsent(e.seasonNumber, () => <int>{})
          .add(e.episodeNumber);
    }
    _seasonCounts = {
      for (final entry in seenBySeason.entries) entry.key: entry.value.length,
    };
  }

  late ScrollController _scrollController;
  late ScrollController _tvScrollController;

  bool _loadingEpisodes = false;
  int _requestToken = 0;
  Timer? _warmupDebounce;
  final CellularDeferredTask _vaultCoverDeferred = CellularDeferredTask();
  final CellularDeferredTask _titleLogoDeferred = CellularDeferredTask();
  final CellularDeferredTask _sagaDeferred = CellularDeferredTask();

  @override
  void initState() {
    super.initState();
    _scrollController = widget.scrollController ?? ScrollController();
    _tvScrollController = widget.scrollController ?? ScrollController();
    _item = widget.item;
    if (_item.titleLogo.isNotEmpty) {
      _titleLogoUrl = _item.titleLogo;
    }
    _history.load();
    _myList.load();
    _vault.initialize();
    _scheduleVaultCoverResolve(_item);
    _initForCurrentItem();
    if (!_reduceMotion) {
      _reveal = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 760),
      )..forward();
    }
  }

  void _scheduleVaultCoverResolve(VodItem target) {
    // Hit en memoria/caché = 0 ms; en datos móviles diferimos peticiones
    // secundarias de portada HD 1350 ms (cancelable al cambiar de ítem/cerrar).
    if (InutixMediaVaultBridge.instance.primaryCoverFor(target.id) != null) {
      return;
    }
    final token = _requestToken;
    _vaultCoverDeferred.schedule(() {
      if (!mounted || token != _requestToken) return;
      unawaited(InutixMediaVaultBridge.instance.resolvePrimaryCover(target));
    });
  }

  @override
  void dispose() {
    _warmupDebounce?.cancel();
    _vaultCoverDeferred.cancel();
    _titleLogoDeferred.cancel();
    _sagaDeferred.cancel();
    if (widget.scrollController == null) {
      _scrollController.dispose();
      _tvScrollController.dispose();
    }
    _reveal?.dispose();
    super.dispose();
  }

  void _schedulePlaybackWarmup({VodEpisode? episode}) {
    if (!VodPlaybackWarmupService.instance.enabled) return;
    _warmupDebounce?.cancel();
    final targetItem = _item;
    final token = _requestToken;
    _warmupDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted || token != _requestToken) return;
      VodPlaybackWarmupService.instance.warmUp(
        item: targetItem,
        episode: episode,
      );
    });
  }

  VodEpisode? _targetWarmupEpisode(List<VodEpisode> eps) {
    if (eps.isEmpty) return null;
    final saved = _history.progressForItem(_item);
    if (saved != null) {
      final found = eps.indexWhere(
        (e) =>
            e.seasonNumber == saved.seasonNumber &&
            e.episodeNumber == saved.episodeNumber,
      );
      if (found >= 0) return eps[found];
    }
    return eps.first;
  }

  @override
  void didUpdateWidget(covariant VodDetailModal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      if (oldWidget.scrollController == null) {
        _scrollController.dispose();
        _tvScrollController.dispose();
      }
      _scrollController = widget.scrollController ?? ScrollController();
      _tvScrollController = widget.scrollController ?? ScrollController();
    }
    if (oldWidget.item.id != widget.item.id) {
      _warmupDebounce?.cancel();
      _item = widget.item;
      _titleLogoUrl = _item.titleLogo.isNotEmpty ? _item.titleLogo : null;
      _credits = null;
      _sagaEntries = const [];
      _setEpisodesList(const []);
      _selectedSeason = 1;
      _episodeChunkIndex = 0;
      _newestEpisodesFirst = false;
      _selectedAudioLang = '';
      _loadingEpisodes = false;
      _initForCurrentItem();
    }
  }

  void _initForCurrentItem() {
    final token = ++_requestToken;
    _vaultCoverDeferred.cancel();
    _titleLogoDeferred.cancel();
    _sagaDeferred.cancel();
    _sagaEntries = FranchiseContinuityService.instance.resolveImmediate(
      _item,
      extraPool: widget.recommendations,
    );
    _scheduleVaultCoverResolve(_item);
    _loadTitleLogo(token);
    _hydrateMetadata(token);
    unawaited(_loadRichCredits(token));
    _loadSagaContinuity(token);
    if (_item.isSeries) {
      if (_item.episodes.isNotEmpty) {
        _setEpisodesList(_item.episodes);
        final itemSeasons = _item.seasons;
        _selectedSeason = itemSeasons.isNotEmpty ? itemSeasons.first : 1;
        _schedulePlaybackWarmup(episode: _targetWarmupEpisode(_episodes));
      } else {
        _loadEpisodes(token);
      }
    } else {
      // Precalentar la película en segundo plano mientras el usuario ve la ficha
      _schedulePlaybackWarmup();
    }
  }

  Future<void> _loadTitleLogo(int token) async {
    // Títulos curados de Inutix Lab IA no existen en TMDB/Fanart: evitar falsos
    // positivos (ej. mostrar el logo de otra película sobre Planet 9).
    if (_item.provider == 'inutix_lab' ||
        _item.provider == 'stardust' ||
        _item.provider == 'huangguo') {
      return;
    }
    if (_item.titleLogo.isNotEmpty) {
      if (mounted && _titleLogoUrl != _item.titleLogo) {
        setState(() => _titleLogoUrl = _item.titleLogo);
      }
      return;
    }
    final cached = TitleLogoService.instance.getCachedLogo(_item);
    if (cached != null && cached.isNotEmpty) {
      if (mounted && _titleLogoUrl != cached) {
        setState(() => _titleLogoUrl = cached);
      }
      return;
    }
    final targetItem = _item;
    _titleLogoDeferred.schedule(() async {
      if (!mounted || token != _requestToken) return;
      final logo = await TitleLogoService.instance.getLogoUrl(targetItem);
      if (!mounted || token != _requestToken) return;
      if (logo != null && logo.isNotEmpty) {
        setState(() {
          _titleLogoUrl = logo;
          _item = _item.copyWith(titleLogo: logo);
        });
      }
    });
  }

  Future<void> _hydrateMetadata(int token) async {
    if (_item.provider == 'inutix_lab' ||
        _item.provider == 'stardust' ||
        _item.provider == 'huangguo') {
      return;
    }
    final enriched = await _catalog.enrichDetail(_item);
    TvTasteProfileService.instance.registerEnrichedItem(enriched);
    if (!mounted || token != _requestToken) return;
    setState(() {
      _item = enriched;
      // En anime no pisar la lista con episodios crudos de un solo proveedor:
      // `_loadEpisodes` ejecuta la fusión autoritativa al corriente (JKAnime + Latino).
      if (!_item.isAnime && _episodes.isEmpty && enriched.episodes.isNotEmpty) {
        _setEpisodesList(enriched.episodes);
        final s = enriched.seasons;
        _selectedSeason = s.isNotEmpty ? s.first : 1;
      }
    });
  }

  Future<void> _loadRichCredits(int token) async {
    final target = _item;
    if (target.provider == 'inutix_lab' ||
        target.provider == 'stardust' ||
        target.provider == 'huangguo') {
      return;
    }
    try {
      final credits =
          await TmdbEnrichmentService.instance.fetchRichCredits(target);
      if (!mounted || token != _requestToken) return;
      if (credits != null && !credits.isEmpty) {
        setState(() => _credits = credits);
      }
      // Calificación infantil desde la base de datos (TMDB): `adult` marca los
      // títulos para adultos y los géneros reales (Animación/Familia vs
      // Seinen/Ecchi/Hentai) deciden la aptitud para el Perfil Niños.
      if (credits != null &&
          (credits.isAdult || credits.genreNames.isNotEmpty)) {
        final kids = credits.isAdult
            ? false
            : !ProfileService.isExplicitAdult(
                target.copyWith(genre: credits.genreNames.join(' · ')),
              );
        AdultContentFilter.instance.recordTmdbVerdict(
          target,
          kidsAllowed: kids,
        );
        _item = _item.copyWith(kidsAllowed: kids);
        TvTasteProfileService.instance.registerEnrichedItem(_item);
        if (mounted && token == _requestToken) setState(() {});
      }
    } catch (_) {}
  }

  void _loadSagaContinuity(int token) {
    final target = _item;
    if (target.provider == 'inutix_lab' ||
        target.provider == 'stardust' ||
        target.provider == 'huangguo') {
      return;
    }
    _sagaDeferred.schedule(() async {
      if (!mounted || token != _requestToken) return;
      final entries =
          await FranchiseContinuityService.instance.resolveSagaEntries(
        target,
        extraPool: widget.recommendations,
      );
      if (!mounted || token != _requestToken) return;
      if (entries.isNotEmpty || _sagaEntries.isNotEmpty) {
        setState(() => _sagaEntries = entries);
      }
    });
  }

  void _openSagaEntry(BuildContext context, VodItem target) {
    VodDetailModal.show(
      context,
      target,
      recommendations: widget.recommendations,
      onSelectSimilar: widget.onSelectSimilar,
    );
  }

  Color _continuityBadgeColor(ContinuityRole role, Color accent) =>
      switch (role) {
        ContinuityRole.mainSeries => const Color(0xFF0EA5E9),
        ContinuityRole.canonMovie => accent,
        ContinuityRole.sequel => const Color(0xFF10B981),
        ContinuityRole.prequel => const Color(0xFFF59E0B),
        ContinuityRole.recap => const Color(0xFF8B5CF6),
        ContinuityRole.movie => const Color(0xFF334155),
      };

  void _openEditorialSearch(BuildContext context, String query,
      {String? filter}) {
    final q = query.trim();
    if (q.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(
          initialQuery: q,
          initialFilter: filter,
        ),
      ),
    );
  }

  void _openPersonFilmography(
    BuildContext context, {
    required int tmdbId,
    required String name,
    String photoUrl = '',
  }) {
    final cleanName = name.trim();
    if (cleanName.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(
          initialPersonId: tmdbId > 0 ? tmdbId : null,
          initialPersonName: cleanName,
          initialPersonPhotoUrl: photoUrl,
        ),
      ),
    );
  }

  Future<void> _playTrailerInApp(BuildContext context, VodItem item) async {
    if (_loadingTrailer) return;
    setState(() => _loadingTrailer = true);
    try {
      final sources =
          await TrailerService.instance.resolveInAppTrailerSources(item);
      if (!context.mounted) return;
      if (sources.isNotEmpty) {
        final playables = sources
            .map(
              (s) => Playable(
                s.quality,
                s.url,
                headers: s.headers,
                subtitles: s.subtitles,
              ),
            )
            .toList(growable: false);
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PlayerScreen(
              title: 'Tráiler · ${item.title}',
              subtitle: item.year.isNotEmpty
                  ? 'Tráiler oficial HD · ${item.year}'
                  : 'Tráiler oficial HD',
              playables: playables,
              posterUrl: item.backdrop.isNotEmpty ? item.backdrop : item.poster,
              isVod: true,
              isAnime: item.isAnime,
              isTrailer: true,
            ),
          ),
        );
        return;
      }
      // Fallback elegante a la app de YouTube solo si el tráiler está restringido
      final ok = await TrailerService.instance.openTrailer(item);
      if (!ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Tráiler no disponible para este título'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _loadingTrailer = false);
      }
    }
  }

  Future<void> _loadEpisodes(int token) async {
    setState(() => _loadingEpisodes = true);
    final eps = await _catalog.fetchEpisodes(_item);
    if (!mounted || token != _requestToken) return;
    final saved = _history.progressForItem(_item);
    setState(() {
      _setEpisodesList(eps);
      _loadingEpisodes = false;
      if (eps.isNotEmpty) {
        final seasons = eps.map((e) => e.seasonNumber).toSet().toList()..sort();
        if (saved != null && seasons.contains(saved.seasonNumber)) {
          _selectedSeason = saved.seasonNumber;
          _episodeChunkIndex =
              ((saved.episodeNumber - 1) ~/ _pageChunk).clamp(0, 999);
        } else {
          // Si el usuario abrió una secuela específica (ej. "3rd Season" desde
          // En Emisión), preseleccionar esa temporada exacta en vez de forzar T1.
          final clickedSlug =
              widget.item.slug.replaceAll('jk_', '').trim().toLowerCase();
          final matchedRef = clickedSlug.isEmpty
              ? null
              : _item.seasonRefs
                  .where(
                    (r) =>
                        r.slug.replaceAll('jk_', '').trim().toLowerCase() ==
                            clickedSlug &&
                        seasons.contains(r.seasonNumber),
                  )
                  .firstOrNull;
          _selectedSeason = matchedRef?.seasonNumber ?? seasons.first;
        }
      }
    });
    if (eps.isNotEmpty) {
      _schedulePlaybackWarmup(episode: _targetWarmupEpisode(eps));
    }
  }

  List<int> get _seasons {
    if (_episodes.isEmpty) {
      // Agrupación por show: el modelo ya conoce las temporadas declaradas
      // (seasonCount/entradas hermanas unidas) aunque los episodios se
      // carguen de forma diferida. Sin esto el selector no aparece.
      final s = _item.seasons;
      return s.isEmpty ? const [1] : s;
    }
    final s = _episodes.map((e) => e.seasonNumber).toSet().toList()..sort();
    return s.isEmpty ? const [1] : s;
  }

  int _episodeCountForSeason(int season) => _seasonCounts[season] ?? 0;

  bool _isSeasonAiring(int season) =>
      _item.isAiring && _seasons.isNotEmpty && season == _seasons.last;

  List<VodEpisode> get _episodesForCurrentSeason {
    final list =
        _episodes.where((e) => e.seasonNumber == _selectedSeason).toList();
    if (_newestEpisodesFirst && list.length > 1) {
      return list.reversed.toList();
    }
    return list;
  }

  void _openPlayer({
    VodEpisode? episode,
    List<VodEpisode>? episodeList,
    int initialEpisodeIndex = 0,
    Duration? resumePosition,
  }) {
    // Si la Smart TV estaba reproduciendo contenido, la detenemos para que
    // no se reproduzca simultáneamente en la TV y en el móvil (cero duplicidad).
    if (!TvModeService.of(context) && TvRemoteService.instance.isTvOnline) {
      unawaited(TvRemoteService.instance.sendStop());
    }

    final item = _item;
    final directPlayables = <Playable>[];
    if (episode != null && episode.sources.isNotEmpty) {
      for (final s in episode.sources) {
        directPlayables.add(
          Playable(
            s.quality.isEmpty ? 'Servidor Directo' : s.quality,
            s.url,
            headers: s.headers,
            subtitles: s.subtitles,
          ),
        );
      }
    } else if (episode == null && item.sources.isNotEmpty) {
      for (final s in item.sources) {
        directPlayables.add(
          Playable(
            s.quality.isEmpty ? 'Servidor Directo' : s.quality,
            s.url,
            headers: s.headers,
            subtitles: s.subtitles,
          ),
        );
      }
    }

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          title: item.title,
          subtitle: episode != null
              ? 'T${episode.seasonNumber} · Ep. ${episode.episodeNumber} — ${episode.title}'
              : '${item.year.isNotEmpty ? "${item.year} · " : ""}${item.genre}',
          posterUrl: item.backdrop.isNotEmpty ? item.backdrop : item.poster,
          playables: directPlayables,
          isVod: true,
          isAnime: item.isAnime,
          animeId: item.isAnime ? item.id : null,
          vodItem: item,
          episodeList: episodeList,
          initialEpisodeIndex: initialEpisodeIndex,
          initialPosition: resumePosition,
          initialAudioLang:
              _selectedAudioLang.isNotEmpty ? _selectedAudioLang : null,
        ),
      ),
    );
  }

  Future<void> _sendMovieToTv(Duration? resumePos) async {
    final posSec = resumePos?.inSeconds ?? 0;
    final ok = await TvRemoteService.instance.sendVodToTv(
      _item,
      positionSec: posSec,
    );
    if (!mounted) return;
    if (ok) {
      unawaited(TvRemoteService.instance.refreshTvStateNow());
      TvRemoteSheet.show(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No se pudo conectar con la Smart TV'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _sendEpisodeToTv(VodEpisode ep, int globalIndex) async {
    final saved = _history.progressForItem(_item);
    final isCurrentEpisode = saved != null &&
        saved.seasonNumber == ep.seasonNumber &&
        saved.episodeNumber == ep.episodeNumber;
    final posSec =
        (isCurrentEpisode && saved.positionSec > 10 && !saved.finished)
            ? saved.positionSec.round()
            : 0;

    final ok = await TvRemoteService.instance.sendVodToTv(
      _item,
      episode: ep,
      positionSec: posSec,
    );
    if (!mounted) return;
    if (ok) {
      unawaited(TvRemoteService.instance.refreshTvStateNow());
      TvRemoteSheet.show(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No se pudo conectar con la Smart TV'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  /// Calcula el índice de episodio a reproducir desde el botón principal:
  /// - Si el último episodio visto ya terminó (`saved.finished`), avanza
  ///   automáticamente al siguiente (`found + 1`, incluso cruzando de temporada).
  /// - Si hay historial en curso, reanuda ese episodio exacto.
  /// - Sin historial, inicia en el primer episodio de `_selectedSeason` (o `0`).
  int _resolveMainEpisodeIndex(List<VodEpisode> allEps, WatchProgress? saved) {
    if (allEps.isEmpty) return 0;
    if (saved != null) {
      final found = allEps.indexWhere(
        (e) =>
            e.seasonNumber == saved.seasonNumber &&
            e.episodeNumber == saved.episodeNumber,
      );
      if (found >= 0) {
        if (saved.finished && found + 1 < allEps.length) {
          return found + 1;
        }
        return found;
      }
    }
    final inSelected =
        allEps.indexWhere((e) => e.seasonNumber == _selectedSeason);
    return inSelected >= 0 ? inSelected : 0;
  }

  /// Etiqueta honesta del botón principal en TV y móvil sincronizada 1:1 con
  /// `_resolveMainEpisodeIndex`.
  String _mainActionButtonLabel(
      VodItem item, WatchProgress? saved, bool canResume) {
    if (!item.isSeries) {
      return canResume ? 'Continuar viendo' : 'Reproducir ahora';
    }
    if (canResume && saved != null) {
      return 'Continuar T${saved.seasonNumber} · E${saved.episodeNumber}';
    }
    if (_episodes.isNotEmpty) {
      final idx = _resolveMainEpisodeIndex(_episodes, saved);
      final target = _episodes[idx];
      if (saved != null && saved.finished) {
        return 'Siguiente T${target.seasonNumber} · E${target.episodeNumber}';
      }
      return target.seasonNumber > 1
          ? 'Ver T${target.seasonNumber} · E${target.episodeNumber}'
          : 'Comenzar a ver E${target.episodeNumber}';
    }
    return 'Comenzar a ver E1';
  }

  void _playMainAction() {
    final saved = _history.progressForItem(_item);
    final tvState = TvRemoteService.instance.tvState;
    // Si la TV estaba reproduciendo este contenido, transferimos su segundo exacto al celular
    final tvTitleNorm = tvState.title.trim().toLowerCase();
    final itemTitleNorm = _item.title.trim().toLowerCase();
    final isSameContentOnTv = tvState.isPlaying &&
        tvTitleNorm.length >= 3 &&
        itemTitleNorm.length >= 3 &&
        (tvTitleNorm == itemTitleNorm ||
            tvTitleNorm.contains(itemTitleNorm) ||
            itemTitleNorm.contains(tvTitleNorm));

    final resumePos = (isSameContentOnTv && tvState.positionSec > 5)
        ? Duration(seconds: tvState.positionSec)
        : ((saved != null && saved.positionSec > 10 && !saved.finished)
            ? Duration(seconds: saved.positionSec.round())
            : null);

    if (!TvModeService.of(context) && TvRemoteService.instance.playOnTv) {
      if (_item.isSeries) {
        final allEps = _episodes;
        final idx = _resolveMainEpisodeIndex(allEps, saved);
        final jkBase = RemoteProvidersConfig.instance.jkAnimeBaseUrl;
        final targetEp = allEps.isNotEmpty
            ? allEps[idx]
            : VodEpisode(
                id: (_item.isAnime && jkBase.isNotEmpty)
                    ? '$jkBase/${_item.slug}/1/'
                    : 'ep_1_${_item.slug}',
                title: 'Episodio 1',
                episodeNumber: 1,
                seasonNumber: 1,
                provider: _item.provider,
              );
        _sendEpisodeToTv(targetEp, idx);
        return;
      } else {
        _sendMovieToTv(resumePos);
        return;
      }
    }

    // Si se reproduce en móvil y la TV estaba online, detenemos la TV de inmediato
    if (!TvModeService.of(context) && TvRemoteService.instance.isTvOnline) {
      unawaited(TvRemoteService.instance.sendStop());
    }

    if (_item.isSeries) {
      final allEps = _episodes;
      if (allEps.isNotEmpty) {
        final idx = _resolveMainEpisodeIndex(allEps, saved);
        _openPlayer(
          episode: allEps[idx],
          episodeList: allEps,
          initialEpisodeIndex: idx,
          resumePosition: resumePos,
        );
        return;
      }
      final jkBase = RemoteProvidersConfig.instance.jkAnimeBaseUrl;
      final ep1 = VodEpisode(
        id: (_item.isAnime && jkBase.isNotEmpty)
            ? '$jkBase/${_item.slug}/1/'
            : 'ep_1_${_item.slug}',
        title: 'Episodio 1',
        episodeNumber: 1,
        seasonNumber: 1,
        provider: _item.provider,
      );
      _openPlayer(
        episode: ep1,
        episodeList: [ep1],
        initialEpisodeIndex: 0,
        resumePosition: resumePos,
      );
      return;
    }

    _openPlayer(resumePosition: resumePos);
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    // Portada HD principal: preferimos la portada del Inutix Media Vault
    // (cover1200 ?? cover1024 ?? cover512) cuando está disponible.
    final vaultCover = InutixMediaVaultBridge.instance.primaryCoverFor(item.id);
    final image = vaultCover?.toString() ??
        (item.backdrop.isNotEmpty ? item.backdrop : item.poster);
    final heroH = _heroHeight(context);
    final seasons = _seasons;
    final seasonEpisodes = _episodesForCurrentSeason;

    final totalChunks = (seasonEpisodes.length / _pageChunk).ceil();
    final safeChunk =
        totalChunks > 0 ? _episodeChunkIndex.clamp(0, totalChunks - 1) : 0;
    final visibleEpisodes = seasonEpisodes.length > _pageChunk
        ? seasonEpisodes.skip(safeChunk * _pageChunk).take(_pageChunk).toList()
        : seasonEpisodes;

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sheetBg = isDark ? AppColors.carbonSurface : Colors.white;
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final headingColor = AppColors.contentHeadingFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final surface = AppColors.elevatedSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);

    final hasRealRating = item.rating.isNotEmpty &&
        item.rating != '0.0' &&
        !(item.provider == 'jkanime' && item.rating == '8.8') &&
        !(item.provider == 'pelisflix' && item.rating == '8.5');

    return ListenableBuilder(
      listenable: Listenable.merge([
        _myList,
        _history,
        _vault,
        InutixMediaVaultBridge.instance,
        TvTasteProfileService.instance,
      ]),
      builder: (context, _) {
        final inMyList = _myList.containsItem(item);
        final saved = _history.progressForItem(item);
        final canResume =
            saved != null && saved.positionSec > 10 && !saved.finished;
        final movieDl = !item.isSeries ? _vault.findForMovie(item.id) : null;

        final isTv = TvModeService.of(context);
        if (isTv) {
          return _buildTvLayout(
            context,
            item: item,
            image: image,
            sheetBg: sheetBg,
            surface: surface,
            border: border,
            headingColor: headingColor,
            subColor: subColor,
            accent: accent,
            onAccent: onAccent,
            hasRealRating: hasRealRating,
            inMyList: inMyList,
            saved: saved,
            canResume: canResume,
            movieDl: movieDl,
            seasons: seasons,
            seasonEpisodes: seasonEpisodes,
            totalChunks: totalChunks,
            safeChunk: safeChunk,
            visibleEpisodes: visibleEpisodes,
          );
        }

        return Scaffold(
          backgroundColor: sheetBg,
          body: Stack(
            children: [
              CustomScrollView(
                controller: _scrollController,
                slivers: [
                  // ── Cabecera (SliverAppBar Collapsing Toolbar estilo Crunchyroll 2026):
                  // El póster hace parallax y fade-out al subir; el título sube y se ancla
                  // a la izquierda junto a la "X" mientras los iconos (Cast y Más opciones)
                  // permanecen fijos a la derecha.
                  SliverAppBar(
                    pinned: true,
                    primary: !isTv,
                    expandedHeight: heroH,
                    collapsedHeight: kToolbarHeight,
                    centerTitle: false,
                    titleSpacing: 0,
                    systemOverlayStyle: SystemUiOverlayStyle.light,
                    backgroundColor: sheetBg,
                    surfaceTintColor: Colors.transparent,
                    elevation: 0,
                    leading: Builder(
                      builder: (context) {
                        final k = Curves.easeIn.transform(
                          _collapseFraction(context).clamp(0.0, 1.0),
                        );
                        final iconColor =
                            Color.lerp(Colors.white, headingColor, k)!;
                        return IconButton(
                          tooltip: 'Cerrar',
                          icon: Icon(
                            Icons.close_rounded,
                            color: iconColor,
                            size: 26,
                          ),
                          onPressed: () => Navigator.of(context).pop(),
                        );
                      },
                    ),
                    title: Builder(
                      builder: (context) {
                        final k = _collapseFraction(context);
                        return Opacity(
                          opacity: Curves.easeIn
                              .transform(((k - 0.45) / 0.55).clamp(0.0, 1.0)),
                          child: MarqueeText(
                            item.title,
                            style: appTabTitleStyle(context).copyWith(
                              fontSize: isTv ? 26.0 : 18.0,
                              fontWeight: FontWeight.w900,
                              color: headingColor,
                            ),
                          ),
                        );
                      },
                    ),
                    actions: [
                      // Botón Play anclado en cabecera sticky (estilo Inutix Music):
                      // aparece suavemente al bajar por temporadas/episodios para
                      // reproducir sin tener que subir todo el scroll.
                      if (!isTv)
                        Builder(
                          builder: (context) {
                            final k = _collapseFraction(context);
                            final p = Curves.easeOut
                                .transform(((k - 0.62) / 0.32).clamp(0.0, 1.0));
                            if (p <= 0.02) return const SizedBox.shrink();
                            return Opacity(
                              opacity: p,
                              child: Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Center(
                                  child: Material(
                                    color: accent,
                                    borderRadius: BorderRadius.circular(18),
                                    child: InkWell(
                                      onTap: _playMainAction,
                                      borderRadius: BorderRadius.circular(18),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 11,
                                          vertical: 6,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.play_arrow_rounded,
                                              size: 16,
                                              color: AppColors.onAccentFor(
                                                  context),
                                            ),
                                            const SizedBox(width: 3),
                                            Text(
                                              canResume ? 'Seguir' : 'Ver',
                                              style: TextStyle(
                                                color: AppColors.onAccentFor(
                                                    context),
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      if (!isTv)
                        Builder(
                          builder: (context) {
                            final k = Curves.easeIn.transform(
                              _collapseFraction(context).clamp(0.0, 1.0),
                            );
                            final iconColor =
                                Color.lerp(Colors.white, headingColor, k)!;
                            return IconButton(
                              tooltip: 'Transmitir / Smart TV',
                              icon: Icon(
                                TvRemoteService.instance.isTvOnline
                                    ? Icons.cast_connected_rounded
                                    : Icons.cast_rounded,
                                color: TvRemoteService.instance.isTvOnline
                                    ? const Color(0xFF18C75A)
                                    : iconColor,
                                size: 23,
                              ),
                              onPressed: () => TvRemoteSheet.show(context),
                            );
                          },
                        ),
                      Builder(
                        builder: (context) {
                          final k = Curves.easeIn.transform(
                            _collapseFraction(context).clamp(0.0, 1.0),
                          );
                          final iconColor =
                              Color.lerp(Colors.white, headingColor, k)!;
                          return IconButton(
                            tooltip: 'Más opciones',
                            icon: Icon(
                              Icons.more_vert_rounded,
                              color: iconColor,
                              size: 23,
                            ),
                            onPressed: () => _showMoreOptions(context),
                          );
                        },
                      ),
                      const SizedBox(width: 4),
                    ],
                    flexibleSpace: FlexibleSpaceBar(
                      // CollapseMode.pin ancla el borde inferior del lienzo al tope exacto
                      // de la barra negra de contenido (desplazamiento 1:1 al hacer scroll).
                      // El arte de portada aplica su propio parallax suave dentro del Stack,
                      // mientras el logo PNG permanece sobre la portada y sube solidariamente
                      // con la barra negra sin quedar cubierto por ella.
                      collapseMode: CollapseMode.pin,
                      background: Builder(
                        builder: (context) {
                          final settings =
                              context.dependOnInheritedWidgetOfExactType<
                                  FlexibleSpaceBarSettings>();
                          final k = _collapseFraction(context);
                          final scrollDelta = settings != null
                              ? (settings.maxExtent - settings.currentExtent)
                                  .clamp(0.0, double.infinity)
                              : 0.0;
                          final coverHeight = heroH +
                              (isTv ? 0.0 : MediaQuery.paddingOf(context).top);
                          return Stack(
                            children: [
                              // 1. Portada HD cubriendo todo el lienzo con parallax suave (0.55x neto)
                              Transform.translate(
                                offset: Offset(0, scrollDelta * 0.45),
                                child: SizedBox(
                                  height: coverHeight,
                                  width: double.infinity,
                                  child: _revealed(
                                    context,
                                    image.isNotEmpty
                                        ? FastArtwork(
                                            url: image,
                                            tier: ArtworkTier.backdrop,
                                            cacheWidth: 900,
                                            fit: BoxFit.cover,
                                            errorWidget:
                                                ColoredBox(color: surface),
                                          )
                                        : ColoredBox(color: surface),
                                  ),
                                ),
                              ),
                              // 2. Atmósfera cromática adaptada al título + viñeta superior
                              Positioned(
                                top: scrollDelta,
                                left: 0,
                                right: 0,
                                height: 150,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Color.alphaBlend(
                                          DynamicPosterCanvas.accentForTitle(
                                            item.title,
                                          ).withValues(alpha: 0.24),
                                          Colors.black.withValues(alpha: 0.74),
                                        ),
                                        DynamicPosterCanvas.accentForTitle(
                                          item.title,
                                        ).withValues(alpha: 0.14),
                                        Colors.transparent,
                                      ],
                                      stops: const [0.0, 0.52, 1.0],
                                    ),
                                  ),
                                ),
                              ),
                              // 3. Viñeta inferior sólida detrás del logo PNG para evitar doble texto con el póster
                              Positioned(
                                bottom: 0,
                                left: 0,
                                right: 0,
                                height: 175,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Colors.transparent,
                                        sheetBg.withValues(alpha: 0.58),
                                        sheetBg.withValues(alpha: 0.92),
                                        sheetBg,
                                      ],
                                      stops: const [0.0, 0.38, 0.76, 1.0],
                                    ),
                                  ),
                                ),
                              ),
                              // 4. Velo dinámico al colapsar
                              Positioned.fill(
                                child: ColoredBox(
                                  color: sheetBg.withValues(
                                    alpha: 0.95 * Curves.easeIn.transform(k),
                                  ),
                                ),
                              ),
                              // 5. Logo PNG oficial sobre la portada (se desplaza 1:1 junto con la barra negra)
                              Positioned(
                                left: 24,
                                right: 24,
                                bottom: 24,
                                child: Opacity(
                                  opacity: (1.0 - k * 2.5).clamp(0.0, 1.0),
                                  child: Transform.scale(
                                    scale: (1.0 - k * 0.12).clamp(0.88, 1.0),
                                    alignment: Alignment.bottomCenter,
                                    child: Center(
                                      child: (_titleLogoUrl != null &&
                                              _titleLogoUrl!.isNotEmpty)
                                          ? ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                maxHeight: 86,
                                                maxWidth: 290,
                                              ),
                                              child: FastArtwork(
                                                url: _titleLogoUrl!,
                                                tier: ArtworkTier.poster,
                                                fit: BoxFit.contain,
                                                errorWidget:
                                                    _buildHeroTitleText(
                                                  context,
                                                  item.title,
                                                  false,
                                                ),
                                              ),
                                            )
                                          : _buildHeroTitleText(
                                              context,
                                              item.title,
                                              false,
                                            ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),

                  SliverList(
                    delegate: SliverChildListDelegate([
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            // 1. Badge • Audio/Sub • Género (jerarquía Crunchyroll 2026)
                            Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? Colors.white.withValues(alpha: 0.15)
                                        : Colors.black.withValues(alpha: 0.08),
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(
                                      color: isDark
                                          ? Colors.white.withValues(alpha: 0.25)
                                          : Colors.black
                                              .withValues(alpha: 0.16),
                                      width: 0.6,
                                    ),
                                  ),
                                  child: Text(
                                    item.isAnime
                                        ? '14+'
                                        : (item.isSeries
                                            ? 'SERIE'
                                            : 'PELÍCULA'),
                                    style: TextStyle(
                                      color: headingColor,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.6,
                                    ),
                                  ),
                                ),
                                if (item.isAiring)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? const Color(0xD9062E22)
                                          : const Color(0xFFD1FAE5),
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: isDark
                                            ? const Color(0xB310B981)
                                            : const Color(0xFF059669),
                                        width: 0.7,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: isDark
                                                ? const Color(0xFF34D399)
                                                : const Color(0xFF059669),
                                            shape: BoxShape.circle,
                                          ),
                                          child: const SizedBox(
                                              width: 6, height: 6),
                                        ),
                                        const SizedBox(width: 4.5),
                                        Text(
                                          'EN EMISIÓN',
                                          style: TextStyle(
                                            color: isDark
                                                ? const Color(0xFFECFDF5)
                                                : const Color(0xFF065F46),
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 0.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (_credits?.hasRecentEpisode == true)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: accent.withValues(alpha: 0.18),
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: accent.withValues(alpha: 0.65),
                                        width: 0.7,
                                      ),
                                    ),
                                    child: Text(
                                      'NUEVO EPISODIO',
                                      style: TextStyle(
                                        color: isDark ? Colors.white : accent,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 0.5,
                                      ),
                                    ),
                                  ),
                                Text(
                                  '•',
                                  style: TextStyle(
                                    color: subColor.withValues(alpha: 0.55),
                                  ),
                                ),
                                Text(
                                  item.isAnime
                                      ? 'Dob Español | Sub Español'
                                      : (item.year.isNotEmpty
                                          ? item.year
                                          : 'HD 1080p'),
                                  style: TextStyle(
                                    color: subColor,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (item.genre.isNotEmpty) ...[
                                  Text(
                                    '•',
                                    style: TextStyle(
                                      color: subColor.withValues(alpha: 0.55),
                                    ),
                                  ),
                                  Text(
                                    item.genre.replaceAll(
                                      RegExp(
                                        // ignore: valid_regexps
                                        r'^[\p{Extended_Pictographic}\p{Emoji_Presentation}\uFE0E\uFE0F\u200D]+\s*',
                                        unicode: true,
                                      ),
                                      '',
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: subColor,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 12),

                            // 2. Fila de estrellas con Media: X.X
                            if (hasRealRating) _starsRow(context, item.rating),
                            const SizedBox(height: 16),

                            // 3. Fila de acciones secundarias (+ Mi Lista, Transmitir, Compartir)
                            _buildCrunchyrollActionRow(
                              context,
                              item,
                              movieDl,
                              accent,
                            ),
                            const SizedBox(height: 16),

                            // 4. Metadatos complementarios si existen
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              alignment: WrapAlignment.center,
                              children: [
                                if (item.year.isNotEmpty)
                                  _metaChip(context, item.year),
                                if (item.duration.isNotEmpty &&
                                    !(item.isSeries &&
                                        _episodes.isNotEmpty &&
                                        item.duration
                                            .toLowerCase()
                                            .contains('cap')))
                                  _metaChip(context, item.duration),
                                if (item.isSeries && _episodes.isNotEmpty)
                                  _metaChip(
                                      context, '${_episodes.length} episodios'),
                              ],
                            ),

                            const SizedBox(height: 16),
                            Text(
                              'Sinopsis',
                              textAlign: TextAlign.center,
                              style: appListCardTitleStyle(context),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _cleanOverview(item.overview),
                              textAlign: TextAlign.center,
                              maxLines: 5,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: headingColor.withValues(alpha: 0.8),
                                fontSize: 13.5,
                                height: 1.48,
                              ),
                            ),
                            // Valoración explícita 👍 Me gusta / 👎 No es para mí
                            const SizedBox(height: 14),
                            _buildExplicitFeedbackRow(
                              context,
                              item: item,
                              accent: accent,
                              surface: surface,
                              border: border,
                              subColor: subColor,
                            ),
                            // Reparto, Director, Estudios y Colección (TMDB Credits)
                            if (_credits != null && !_credits!.isEmpty) ...[
                              const SizedBox(height: 16),
                              _buildCreditsSection(
                                context,
                                credits: _credits!,
                                accent: accent,
                                surface: surface,
                                border: border,
                                headingColor: headingColor,
                                subColor: subColor,
                              ),
                            ],
                            if (item.isSeries) ...[
                              const SizedBox(height: 22),
                              SizedBox(
                                width: double.infinity,
                                child: Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          'Episodios',
                                          style: appSectionTitleStyle(context),
                                        ),
                                        if (_loadingEpisodes) ...[
                                          const SizedBox(width: 10),
                                          SizedBox(
                                            width: 15,
                                            height: 15,
                                            child: CircularProgressIndicator(
                                              color: accent,
                                              strokeWidth: 2,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    Wrap(
                                      spacing: 4,
                                      runSpacing: 4,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        TextButton.icon(
                                          key: const ValueKey(
                                              'vod-audio-lang-selector-btn'),
                                          onPressed: () {
                                            setState(() {
                                              if (_selectedAudioLang.isEmpty) {
                                                _selectedAudioLang = 'latino';
                                              } else if (_selectedAudioLang ==
                                                  'latino') {
                                                _selectedAudioLang = 'sub';
                                              } else {
                                                _selectedAudioLang = '';
                                              }
                                            });
                                          },
                                          style: TextButton.styleFrom(
                                            foregroundColor:
                                                _selectedAudioLang.isNotEmpty
                                                    ? accent
                                                    : subColor,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 6,
                                            ),
                                            minimumSize: Size.zero,
                                            tapTargetSize: MaterialTapTargetSize
                                                .shrinkWrap,
                                          ),
                                          icon: const Icon(
                                            Icons.translate_rounded,
                                            size: 15,
                                          ),
                                          label: Text(
                                            _selectedAudioLang == 'latino'
                                                ? 'Latino'
                                                : (_selectedAudioLang == 'sub'
                                                    ? 'Original (Sub)'
                                                    : 'Audio: Auto'),
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ),
                                        if (seasonEpisodes.length > 1)
                                          TextButton.icon(
                                            key: const ValueKey(
                                                'vod-sort-episodes-btn'),
                                            onPressed: () => setState(() {
                                              _newestEpisodesFirst =
                                                  !_newestEpisodesFirst;
                                              _episodeChunkIndex = 0;
                                            }),
                                            style: TextButton.styleFrom(
                                              foregroundColor:
                                                  _newestEpisodesFirst
                                                      ? accent
                                                      : subColor,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 6,
                                              ),
                                              minimumSize: Size.zero,
                                              tapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                            ),
                                            icon: Icon(
                                              _newestEpisodesFirst
                                                  ? Icons.south_rounded
                                                  : Icons.swap_vert_rounded,
                                              size: 16,
                                            ),
                                            label: Text(
                                              _newestEpisodesFirst
                                                  ? 'Recientes'
                                                  : '1 → ${seasonEpisodes.length}',
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                          ),
                                        if (!isTv && seasonEpisodes.isNotEmpty)
                                          TextButton.icon(
                                            key: const ValueKey(
                                                'vod-batch-download-btn'),
                                            onPressed: () =>
                                                _showBatchDownloadSheet(
                                              context,
                                              seasonEpisodes,
                                            ),
                                            style: TextButton.styleFrom(
                                              foregroundColor: accent,
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 6,
                                              ),
                                              minimumSize: Size.zero,
                                              tapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                            ),
                                            icon: InutilIcon(
                                              InutilGlyph.download,
                                              size: 16,
                                              color: accent,
                                            ),
                                            label: const Text(
                                              'Descargar',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                          ),
                                        if (seasons.length > 1)
                                          DropdownButton<int>(
                                            value: seasons
                                                    .contains(_selectedSeason)
                                                ? _selectedSeason
                                                : seasons.first,
                                            dropdownColor: surface,
                                            underline: const SizedBox.shrink(),
                                            isDense: true,
                                            icon: Icon(
                                              Icons.keyboard_arrow_down_rounded,
                                              color: accent,
                                            ),
                                            style: TextStyle(
                                              color: accent,
                                              fontWeight: FontWeight.w800,
                                              fontSize: 13,
                                            ),
                                            items: [
                                              for (final s in seasons)
                                                DropdownMenuItem(
                                                  value: s,
                                                  child: Text(
                                                    _item.seasonLabelFor(s) ??
                                                        'Temporada $s',
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                            ],
                                            onChanged: (val) {
                                              if (val != null) {
                                                setState(() {
                                                  _selectedSeason = val;
                                                  _episodeChunkIndex = 0;
                                                });
                                              }
                                            },
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              // Píldoras horizontales de Temporada (acceso inmediato en móvil y TV)
                              if (seasons.length > 1) ...[
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 34,
                                  child: ListView.builder(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: seasons.length,
                                    itemBuilder: (_, idx) {
                                      final s = seasons[idx];
                                      final active = s == _selectedSeason;
                                      final sCount = _episodeCountForSeason(s);
                                      final airingSeason = _isSeasonAiring(s);
                                      return TvFocusable(
                                        onTap: () => setState(() {
                                          _selectedSeason = s;
                                          _episodeChunkIndex = 0;
                                        }),
                                        borderRadius: BorderRadius.circular(14),
                                        margin: const EdgeInsets.only(right: 8),
                                        child: AnimatedContainer(
                                          duration:
                                              const Duration(milliseconds: 160),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                          ),
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            color: active ? accent : surface,
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                              color: active ? accent : border,
                                              width: 0.85,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                sCount > 0
                                                    ? 'T$s · $sCount'
                                                    : 'T$s',
                                                style: TextStyle(
                                                  color: active
                                                      ? onAccent
                                                      : subColor,
                                                  fontSize: 12,
                                                  fontWeight: active
                                                      ? FontWeight.w800
                                                      : FontWeight.w600,
                                                ),
                                              ),
                                              if (airingSeason) ...[
                                                const SizedBox(width: 5),
                                                const DecoratedBox(
                                                  decoration: BoxDecoration(
                                                    color: Color(0xFF34D399),
                                                    shape: BoxShape.circle,
                                                  ),
                                                  child: SizedBox(
                                                    width: 6,
                                                    height: 6,
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                                if (_item.seasonLabelFor(_selectedSeason) !=
                                        null &&
                                    _item.seasonLabelFor(_selectedSeason) !=
                                        _item.title) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    _item.seasonLabelFor(_selectedSeason)!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: subColor,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ],
                              if (totalChunks > 1) ...[
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 32,
                                  child: ListView.builder(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: totalChunks,
                                    itemBuilder: (_, idx) {
                                      final slice = seasonEpisodes
                                          .skip(idx * _pageChunk)
                                          .take(_pageChunk);
                                      final firstNum = slice.isNotEmpty
                                          ? slice.first.episodeNumber
                                          : (idx * _pageChunk + 1);
                                      final lastNum = slice.isNotEmpty
                                          ? slice.last.episodeNumber
                                          : (((idx + 1) * _pageChunk)
                                              .clamp(1, seasonEpisodes.length));
                                      final active = idx == safeChunk;
                                      return TvFocusable(
                                        onTap: () => setState(
                                            () => _episodeChunkIndex = idx),
                                        borderRadius: BorderRadius.circular(14),
                                        margin: const EdgeInsets.only(right: 8),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                          ),
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            color: active ? accent : surface,
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                              color: active ? accent : border,
                                              width: 0.8,
                                            ),
                                          ),
                                          child: Text(
                                            firstNum <= lastNum
                                                ? 'Ep. $firstNum–$lastNum'
                                                : 'Ep. $firstNum→$lastNum',
                                            style: TextStyle(
                                              color:
                                                  active ? onAccent : subColor,
                                              fontSize: 11.5,
                                              fontWeight: active
                                                  ? FontWeight.w800
                                                  : FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ],
                              const SizedBox(height: 10),
                              if (visibleEpisodes.isEmpty && !_loadingEpisodes)
                                Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: surface,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: border),
                                  ),
                                  child: Text(
                                    'Pulsa Reproducir arriba para iniciar desde el Episodio 1.',
                                    style: appListCardSubtitleStyle(context),
                                  ),
                                )
                              else
                                Column(
                                  children: [
                                    for (final ep in visibleEpisodes)
                                      _buildEpisodeTile(
                                        context,
                                        ep,
                                        _episodes.indexOf(ep),
                                      ),
                                    for (final bridge in FranchiseContinuityService
                                        .bridgeEntriesForSeason(
                                      _sagaEntries,
                                      _selectedSeason,
                                      maxSeason: _seasons.isNotEmpty
                                          ? _seasons.last
                                          : null,
                                    ))
                                      _buildSeasonBridgeCard(
                                        context,
                                        bridge,
                                        accent: accent,
                                        surface: surface,
                                        border: border,
                                        headingColor: headingColor,
                                        subColor: subColor,
                                      ),
                                  ],
                                ),
                            ],
                            if (_sagaEntries.isNotEmpty)
                              _buildSagaContinuitySection(
                                context,
                                entries: _sagaEntries,
                                accent: accent,
                                surface: surface,
                                border: border,
                                headingColor: headingColor,
                                subColor: subColor,
                              ),
                            if (widget.recommendations.isNotEmpty) ...[
                              Builder(
                                builder: (context) {
                                  final sagaKeys = <String>{
                                    for (final e in _sagaEntries)
                                      VodCatalogService.canonicalShowKey(e.item),
                                  };
                                  final visibleRecs = widget.recommendations
                                      .where((v) {
                                        if (ProfileService.instance.isKidsMode &&
                                            ProfileService.isExplicitAdult(v)) {
                                          return false;
                                        }
                                        return !sagaKeys.contains(
                                          VodCatalogService.canonicalShowKey(v),
                                        );
                                      })
                                      .toList();
                                  if (visibleRecs.isEmpty) {
                                    return const SizedBox.shrink();
                                  }
                                  final similarGenres =
                                      VodDetailModal.extractSimilarGenres(
                                    visibleRecs,
                                  );
                                  final activeGenre =
                                      similarGenres.contains(_selectedSimilarGenre)
                                          ? _selectedSimilarGenre
                                          : 'Todos';
                                  final filteredRecs =
                                      VodDetailModal.filterSimilarByGenre(
                                    visibleRecs,
                                    activeGenre,
                                  );
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const SizedBox(height: 24),
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            'Títulos Similares',
                                            style:
                                                appSectionTitleStyle(context),
                                          ),
                                          Text(
                                            '${filteredRecs.length}',
                                            style: TextStyle(
                                              color: subColor,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (similarGenres.length > 1) ...[
                                        const SizedBox(height: 10),
                                        SizedBox(
                                          height: 32,
                                          child: ListView.separated(
                                            scrollDirection: Axis.horizontal,
                                            itemCount: similarGenres.length,
                                            separatorBuilder: (_, __) =>
                                                const SizedBox(width: 8),
                                            itemBuilder: (context, gIdx) {
                                              final g = similarGenres[gIdx];
                                              final selected =
                                                  activeGenre == g;
                                              return TvFocusable(
                                                key: ValueKey(
                                                  'similar-genre-chip-$g',
                                                ),
                                                onTap: () => setState(
                                                  () =>
                                                      _selectedSimilarGenre = g,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(16),
                                                child: AnimatedContainer(
                                                  duration: const Duration(
                                                    milliseconds: 160,
                                                  ),
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 12,
                                                  ),
                                                  alignment: Alignment.center,
                                                  decoration: BoxDecoration(
                                                    color: selected
                                                        ? accent
                                                        : surface,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            16),
                                                    border: Border.all(
                                                      color: selected
                                                          ? accent
                                                          : border,
                                                      width: 0.8,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    g,
                                                    style: TextStyle(
                                                      color: selected
                                                          ? AppColors
                                                              .onAccentFor(
                                                                  context)
                                                          : subColor,
                                                      fontSize: 11.5,
                                                      fontWeight: selected
                                                          ? FontWeight.w800
                                                          : FontWeight.w600,
                                                    ),
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 12),
                                      SizedBox(
                                        height: 224,
                                        child: ListView.separated(
                                          scrollDirection: Axis.horizontal,
                                          itemCount: filteredRecs.length,
                                          separatorBuilder: (_, __) =>
                                              const SizedBox(width: 12),
                                          itemBuilder: (_, idx) {
                                            final sim = filteredRecs[idx];
                                            return PosterCard(
                                              item: sim,
                                              width: 118,
                                              height: 174,
                                              onTap: () {
                                                Navigator.of(context).pop();
                                                widget.onSelectSimilar
                                                    ?.call(sim);
                                              },
                                            );
                                          },
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ],
                            SizedBox(height: isTv ? 24 : 110),
                          ],
                        ),
                      ),
                    ]),
                  ),
                ],
              ),
              if (!isTv)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _buildCrunchyrollFloatingBar(
                    context,
                    item,
                    canResume,
                    saved,
                    movieDl,
                    sheetBg,
                    inMyList,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  String _cleanOverview(String raw) {
    var s = raw.trim();
    if (s.isEmpty) {
      return 'Título disponible en alta definición con cambio automático de servidor en Inutix TV.';
    }
    // Si el proveedor cortó la sinopsis a mitad de una palabra final (ej. "...lealtad q"),
    // removemos ese fragmento suelto y cerramos limpiamente con puntos suspensivos.
    if (RegExp(r'\s[a-zA-ZÁÉÍÓÚáéíóúñÑ]{1,2}$').hasMatch(s) &&
        !s.endsWith('.') &&
        !s.endsWith('!') &&
        !s.endsWith('?')) {
      s = '${s.replaceFirst(RegExp(r'\s+\S+$'), '').trimRight()}…';
    } else if (!RegExp(r'[.!?…]$').hasMatch(s)) {
      s = '$s…';
    }
    return s;
  }

  Widget _buildExplicitFeedbackRow(
    BuildContext context, {
    required VodItem item,
    required Color accent,
    required Color surface,
    required Color border,
    required Color subColor,
  }) {
    final taste = TvTasteProfileService.instance;
    final liked = taste.isLiked(item.id);
    final disliked = taste.isDisliked(item.id);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    Widget pill({
      required Key key,
      required IconData icon,
      required String label,
      required bool active,
      required Color activeColor,
      required VoidCallback onTap,
    }) {
      return TvFocusable(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          decoration: BoxDecoration(
            color: active ? activeColor.withValues(alpha: 0.18) : surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: active ? activeColor.withValues(alpha: 0.72) : border,
              width: 0.9,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 16,
                color:
                    active ? (isDark ? Colors.white : activeColor) : subColor,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color:
                      active ? (isDark ? Colors.white : activeColor) : subColor,
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 10,
      runSpacing: 8,
      children: [
        pill(
          key: const ValueKey('vod-feedback-like'),
          icon: liked ? Icons.thumb_up_rounded : Icons.thumb_up_outlined,
          label: liked ? 'Te gusta' : 'Me gusta',
          active: liked,
          activeColor: accent,
          onTap: () async {
            final res = await taste.toggleExplicitFeedback(item, liked: true);
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  res == 1
                      ? 'Recomendaremos más títulos similares'
                      : 'Valoración eliminada',
                ),
                duration: const Duration(seconds: 1),
              ),
            );
          },
        ),
        pill(
          key: const ValueKey('vod-feedback-dislike'),
          icon: disliked ? Icons.thumb_down_rounded : Icons.thumb_down_outlined,
          label: disliked ? 'Oculto en Inicio' : 'No es para mí',
          active: disliked,
          activeColor: const Color(0xFFEF4444),
          onTap: () async {
            final res = await taste.toggleExplicitFeedback(item, liked: false);
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  res == -1
                      ? 'Menos recomendaciones como esta en Inicio'
                      : 'Valoración eliminada',
                ),
                duration: const Duration(seconds: 1),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildCreditsSection(
    BuildContext context, {
    required TmdbRichCredits credits,
    required Color accent,
    required Color surface,
    required Color border,
    required Color headingColor,
    required Color subColor,
  }) {
    final chips = <Widget>[];
    if (credits.directorOrCreator.isNotEmpty) {
      chips.add(
        _creditChip(
          context,
          icon: Icons.movie_creation_outlined,
          label: 'Dir. ${credits.directorOrCreator}',
          surface: surface,
          border: border,
          headingColor: headingColor,
          accent: accent,
          onTap: () => _openPersonFilmography(
            context,
            tmdbId: credits.directorTmdbId,
            name: credits.directorOrCreator.split(',').first.trim(),
          ),
        ),
      );
    }
    for (final studio in credits.studios.take(2)) {
      chips.add(
        _creditChip(
          context,
          icon: Icons.apartment_rounded,
          label: studio,
          surface: surface,
          border: border,
          headingColor: headingColor,
          accent: accent,
          onTap: () => _openEditorialSearch(
            context,
            studio,
            filter: _item.isAnime ? 'Anime' : 'Todos',
          ),
        ),
      );
    }
    if (credits.collectionName.isNotEmpty) {
      chips.add(
        _creditChip(
          context,
          icon: Icons.auto_awesome_motion_rounded,
          label: credits.collectionName,
          surface: surface,
          border: border,
          headingColor: headingColor,
          accent: accent,
          onTap: () => _openEditorialSearch(
            context,
            credits.collectionName
                .replaceAll(
                    RegExp(r'\s*-\s*Colección$|\s*Collection$',
                        caseSensitive: false),
                    '')
                .trim(),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (chips.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: chips,
          ),
          if (credits.cast.isNotEmpty) const SizedBox(height: 14),
        ],
        if (credits.cast.isNotEmpty) ...[
          Text(
            'Reparto',
            style: appListCardTitleStyle(context),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 98,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: credits.cast.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, idx) {
                final member = credits.cast[idx];
                return TvFocusable(
                  onTap: () => _openPersonFilmography(
                    context,
                    tmdbId: member.tmdbId,
                    name: member.name,
                    photoUrl: member.profileUrl,
                  ),
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 74,
                    child: Column(
                      children: [
                        ClipOval(
                          child: SizedBox(
                            width: 52,
                            height: 52,
                            child: member.profileUrl.isNotEmpty
                                ? FastArtwork(
                                    url: member.profileUrl,
                                    tier: ArtworkTier.thumbnail,
                                    fit: BoxFit.cover,
                                    errorWidget:
                                        _castPlaceholder(surface, subColor),
                                  )
                                : _castPlaceholder(surface, subColor),
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          member.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: headingColor,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            height: 1.15,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _castPlaceholder(Color surface, Color subColor) => ColoredBox(
        color: surface,
        child: Center(
          child: Icon(Icons.person_rounded, size: 24, color: subColor),
        ),
      );

  Widget _creditChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color surface,
    required Color border,
    required Color headingColor,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return TvFocusable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: border, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: accent),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: headingColor,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSeasonBridgeCard(
    BuildContext context,
    FranchiseRelatedEntry entry, {
    required Color accent,
    required Color surface,
    required Color border,
    required Color headingColor,
    required Color subColor,
  }) {
    final watched = _history.progressForItem(entry.item)?.finished == true;
    final maxSeason = _seasons.isNotEmpty ? _seasons.last : null;
    final badgeLabel = entry.effectiveBadgeText(maxSeason: maxSeason);
    final subtitleLabel = entry.effectiveBridgeSubtitle(maxSeason: maxSeason);
    final badgeBg = _continuityBadgeColor(entry.role, accent);
    final badgeFg = badgeBg.computeLuminance() > 0.55
        ? Colors.black
        : Colors.white;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: TvFocusable(
        onTap: () => _openSagaEntry(context, entry.item),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: badgeBg.withValues(alpha: 0.45),
              width: 1.0,
            ),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: SizedBox(
                  width: 58,
                  height: 84,
                  child: entry.item.poster.isNotEmpty
                      ? FastArtwork(
                          url: entry.item.poster,
                          tier: ArtworkTier.thumbnail,
                          fit: BoxFit.cover,
                        )
                      : ColoredBox(
                          color: badgeBg.withValues(alpha: 0.18),
                          child: Icon(
                            Icons.local_movies_rounded,
                            color: badgeBg,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: badgeBg,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            badgeLabel,
                            style: TextStyle(
                              color: badgeFg,
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                        if (watched) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF10B981)
                                  .withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              '✓ Vista',
                              style: TextStyle(
                                color: Color(0xFF10B981),
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      entry.item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: headingColor,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        height: 1.2,
                      ),
                    ),
                    if (subtitleLabel.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitleLabel,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: subColor,
                          fontSize: 11.5,
                          height: 1.25,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                color: badgeBg,
                size: 24,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSagaContinuitySection(
    BuildContext context, {
    required List<FranchiseRelatedEntry> entries,
    required Color accent,
    required Color surface,
    required Color border,
    required Color headingColor,
    required Color subColor,
  }) {
    final isSeries = _item.isSeries;
    final sectionTitle = isSeries
        ? 'Películas y continuidad de la saga'
        : 'Serie y saga completa';
    final sectionSubtitle = isSeries
        ? 'Orden recomendado entre temporadas y películas'
        : 'Explora la serie principal y películas de esta historia';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 24),
        Text(
          sectionTitle,
          style: appSectionTitleStyle(context),
        ),
        const SizedBox(height: 2),
        Text(
          sectionSubtitle,
          style: TextStyle(
            color: subColor,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 274,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: entries.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, idx) {
              final entry = entries[idx];
              final maxSeason =
                  _item.isSeries && _seasons.isNotEmpty ? _seasons.last : null;
              final badgeLabel = entry.effectiveBadgeText(maxSeason: maxSeason);
              final watched =
                  _history.progressForItem(entry.item)?.finished == true;
              final badgeBg = _continuityBadgeColor(entry.role, accent);
              final badgeFg = badgeBg.computeLuminance() > 0.55
                  ? Colors.black
                  : Colors.white;
              final metaParts = <String>[
                if (entry.item.year.isNotEmpty) entry.item.year,
                if (entry.item.isSeries)
                  (entry.item.seasons.length > 1
                      ? '${entry.item.seasons.length} Temp.'
                      : 'Serie')
                else
                  'Película',
                if (entry.item.genre.toLowerCase().contains('lat')) 'Lat',
              ];
              return SizedBox(
                width: 150,
                child: TvFocusable(
                  onTap: () => _openSagaEntry(context, entry.item),
                  borderRadius: BorderRadius.circular(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: 150,
                          height: 202,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (entry.item.poster.isNotEmpty)
                                FastArtwork(
                                  url: entry.item.poster,
                                  tier: ArtworkTier.poster,
                                  fit: BoxFit.cover,
                                )
                              else
                                ColoredBox(
                                  color: surface,
                                  child: Icon(
                                    entry.item.isSeries
                                        ? Icons.tv_rounded
                                        : Icons.local_movies_rounded,
                                    color: subColor,
                                    size: 32,
                                  ),
                                ),
                              // Gradiente inferior sutil para legibilidad del badge
                              const Positioned.fill(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      stops: [0.0, 0.5, 1.0],
                                      colors: [
                                        Color(0x55000000),
                                        Colors.transparent,
                                        Color(0xCC000000),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              if (watched)
                                Positioned(
                                  top: 6,
                                  right: 6,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF10B981),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text(
                                      '✓ Vista',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ),
                              Positioned(
                                left: 6,
                                right: 6,
                                bottom: 6,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeBg.withValues(alpha: 0.96),
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                  child: Text(
                                    badgeLabel,
                                    maxLines: 2,
                                    softWrap: true,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: badgeFg,
                                      fontSize: 10.2,
                                      fontWeight: FontWeight.w800,
                                      height: 1.15,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        entry.item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: headingColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          height: 1.18,
                        ),
                      ),
                      if (metaParts.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          metaParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: subColor,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  void _applyState(VoidCallback fn) {
    if (mounted) setState(fn);
  }
}
