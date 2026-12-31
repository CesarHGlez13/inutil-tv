import 'dart:async';
import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/artwork_cache_service.dart';
import '../services/jkanime_service.dart';
import '../services/adult_content_filter.dart';
import '../services/profile_service.dart';
import '../services/remote_providers_config.dart';
import '../services/tv_mode_service.dart';
import '../services/vod_catalog_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../theme/inutil_icons.dart';
import '../widgets/catalog_empty_state.dart';
import '../widgets/poster_card.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/vod_detail_modal.dart';
import 'simulcast_calendar_screen.dart';

/// Pestaña dedicada de Anime de InútilTV v3.0 (+5,000 títulos HD):
/// - Portadas HD reales (sin miniaturas borrosas de 60px).
/// - Búsqueda sin sensibilidad a acentos ("dragón ball" encuentra DBZ y Super).
/// - Cuadrícula 2:3 sin empalmes (`expandInGrid: true`) y respaldo automático TioAnime.
class AnimeScreen extends StatefulWidget {
  const AnimeScreen({super.key});

  @override
  State<AnimeScreen> createState() => _AnimeScreenState();
}

class _AnimeScreenState extends State<AnimeScreen> {
  final _catalog = VodCatalogService();
  final _scrollCtl = ScrollController();
  final _searchCtl = TextEditingController();
  late final FocusNode _searchFocus = TvFocusable.createTextFieldFocusNode(
    controller: _searchCtl,
    tvKeyboardTitle: 'Buscar anime',
    onChanged: _onSearchChanged,
  );

  List<VodItem> _items = [];
  int _page = 1;
  int _requestToken = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _falloDeRed = false;
  bool _hasMore = true;
  bool _isSearching = false;
  String _selectedGenrePath = 'estado:emision';
  String _selectedGenreLabel = 'En Emisión';
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    ProfileService.instance.addListener(_onProfileChanged);
    AdultContentFilter.instance.addListener(_onProfileChanged);
    RemoteProvidersConfig.instance.addListener(_onProfileChanged);
    _loadPage(page: 1, reset: true);
    _scrollCtl.addListener(_onScroll);
  }

  @override
  void dispose() {
    ProfileService.instance.removeListener(_onProfileChanged);
    AdultContentFilter.instance.removeListener(_onProfileChanged);
    RemoteProvidersConfig.instance.removeListener(_onProfileChanged);
    _debounce?.cancel();
    _scrollCtl.removeListener(_onScroll);
    _scrollCtl.dispose();
    _searchCtl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onProfileChanged() {
    if (!mounted) return;
    if (ProfileService.instance.isKidsMode &&
        _selectedGenrePath != 'estado:emision' &&
        !ProfileService.instance.isGenreChipAllowed(_selectedGenreLabel)) {
      _selectedGenrePath = 'estado:emision';
      _selectedGenreLabel = 'En Emisión';
      _loadPage(page: 1, reset: true);
      return;
    }
    setState(() {});
  }

  /// Modo Niños: se oculta SOLO contenido para adultos (hentai/ecchi/+18 o
  /// marcado adulto por TMDB). Sin red en el render: 0 latencia.
  List<VodItem> get _visibleItems {
    final isKids = ProfileService.instance.isKidsMode;
    final cfg = RemoteProvidersConfig.instance;
    return _items
        .where((v) =>
            !cfg.isItemDeadOrBlocked(v) &&
            (!isKids || !ProfileService.isExplicitAdult(v)))
        .toList();
  }

  void _onScroll() {
    if (_isSearching || _loadingMore || _loading || !_hasMore) return;
    if (_scrollCtl.position.pixels >=
        _scrollCtl.position.maxScrollExtent - 600) {
      _loadPage(page: _page + 1);
    }
  }

  /// Vuelve a la red tras un catálogo que no llegó (descarta los cachés).
  Future<void> _reintentar() async {
    _catalog.clearPageCaches();
    setState(() {
      _loading = true;
      _falloDeRed = false;
    });
    await _loadPage(page: 1, reset: true);
  }

  Future<void> _loadPage({required int page, bool reset = false}) async {
    final token = ++_requestToken;
    if (reset) {
      setState(() {
        _loading = true;
        _loadingMore = false;
        _page = 1;
        _hasMore = true;
      });
    } else {
      setState(() => _loadingMore = true);
    }

    final list = await _catalog.getAnime(
      page: page,
      genre: _selectedGenrePath.isEmpty ? null : _selectedGenrePath,
    );
    final cayoLaRed = _catalog.ultimoErrorDeRed;
    if (!mounted || token != _requestToken) return;

    setState(() {
      _falloDeRed = cayoLaRed;
      if (reset) {
        _items = list;
        _hasMore = list.length >= 12;
      } else {
        final seen = _items.map((e) => e.id).toSet();
        final added = list.where((e) => seen.add(e.id)).toList();
        _items.addAll(added);
        _hasMore = added.isNotEmpty;
      }
      _page = page;
      _loading = false;
      _loadingMore = false;
    });
    unawaited(
      ArtworkCacheService.instance.prefetchUrls(
        list.map((e) => e.poster),
        tier: ArtworkTier.poster,
        maxConcurrent: 6,
        limit: 24,
      ),
    );
  }

  void _onSearchChanged(String q) {
    _debounce?.cancel();
    final trimmed = q.trim();
    if (trimmed.isEmpty) {
      setState(() => _isSearching = false);
      _loadPage(page: 1, reset: true);
      return;
    }
    if (trimmed.length < 2) return;
    final token = ++_requestToken;
    _debounce = Timer(const Duration(milliseconds: 520), () async {
      if (!mounted || token != _requestToken) return;
      setState(() {
        _isSearching = true;
        _loading = true;
      });
      final results = await _catalog.searchAnime(trimmed);
      if (!mounted || token != _requestToken) return;
      setState(() {
        _items = results;
        _hasMore = false;
        _loading = false;
      });
      unawaited(
        ArtworkCacheService.instance.prefetchUrls(
          results.map((e) => e.poster),
          tier: ArtworkTier.poster,
          maxConcurrent: TvModeService.instance.isTv ? 3 : 5,
          limit: TvModeService.instance.isTv ? 12 : 18,
        ),
      );
    });
  }

  void _showDetails(VodItem item) {
    final similar = VodCatalogService.findSimilarItems(
      item,
      [..._items, ..._catalog.cachedAllVod],
      limit: 18,
    );
    VodDetailModal.show(
      context,
      item,
      recommendations: similar,
      onSelectSimilar: _showDetails,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isTv = TvModeService.of(context);
    final w = MediaQuery.of(context).size.width;
    final columns = w > 900 ? 6 : (w > 600 ? 4 : 3);
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final subColor = AppColors.contentSubtitleFor(context);

    return Column(
      children: [
        if (isTv)
          const SizedBox(height: 14)
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(
              appPagePaddingHorizontal,
              12,
              appPagePaddingHorizontal,
              10,
            ),
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: AppColors.inputSurfaceFor(context),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: border, width: 0.8),
              ),
              child: TextField(
                controller: _searchCtl,
                focusNode: _searchFocus,
                onChanged: _onSearchChanged,
                style: TextStyle(
                  color: AppColors.contentHeadingFor(context),
                  fontSize: 13.5,
                ),
                decoration: InputDecoration(
                  filled: false,
                  hintText: 'Buscar anime (Dragon Ball, One Piece, Jujutsu)...',
                  hintStyle: TextStyle(color: subColor, fontSize: 13),
                  prefixIcon: Padding(
                    padding: const EdgeInsets.all(12),
                    child: InutilIcon(
                      InutilGlyph.search,
                      size: 18,
                      color: subColor,
                    ),
                  ),
                  suffixIcon: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _searchCtl,
                    builder: (_, val, __) {
                      if (val.text.isEmpty) return const SizedBox.shrink();
                      return IconButton(
                        icon: Icon(Icons.close_rounded,
                            color: subColor, size: 18),
                        onPressed: () {
                          _searchCtl.clear();
                          _onSearchChanged('');
                        },
                      );
                    },
                  ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 11),
                ),
              ),
            ),
          ),
        if (!_isSearching) ...[
          SizedBox(
            height: 36,
            child: Builder(
              builder: (context) {
                final visibleGenres = ProfileService.instance.isKidsMode
                    ? JkAnimeService.genres
                        .where(
                          (g) => ProfileService.instance
                              .isGenreChipAllowed(g['label']!),
                        )
                        .toList()
                    : JkAnimeService.genres;
                return ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: appPagePaddingHorizontal,
                  ),
                  itemCount: visibleGenres.length + 1,
                  itemBuilder: (context, idx) {
                    if (idx == 0) {
                      return TvFocusable(
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const SimulcastCalendarScreen(),
                          ),
                        ),
                        borderRadius: BorderRadius.circular(18),
                        margin: const EdgeInsets.only(right: 8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: accent.withValues(alpha: 0.45),
                              width: 0.85,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.calendar_month_rounded,
                                size: 14,
                                color: accent,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                'Calendario',
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                    final g = visibleGenres[idx - 1];
                    final path = g['path']!;
                    final label = g['label']!;
                    final selected = path == _selectedGenrePath;
                    return TvFocusable(
                      onTap: () {
                        setState(() {
                          _selectedGenrePath = path;
                          _selectedGenreLabel = label;
                        });
                        _loadPage(page: 1, reset: true);
                      },
                      borderRadius: BorderRadius.circular(18),
                      margin: const EdgeInsets.only(right: 8),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected ? accent : surface,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: selected ? accent : border,
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          label,
                          style: TextStyle(
                            color: selected ? onAccent : subColor,
                            fontSize: 12,
                            fontWeight:
                                selected ? FontWeight.w800 : FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          const SizedBox(height: 8),
        ],
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: appPagePaddingHorizontal,
            vertical: 2,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _isSearching
                    ? 'Resultados para "${_searchCtl.text.trim()}"'
                    : _selectedGenrePath.startsWith('sk:')
                        ? '$_selectedGenreLabel · Latino / Sub'
                        : '$_selectedGenreLabel · Sub Español',
                style: appListCardTitleStyle(context),
              ),
              Text(
                '${_visibleItems.length} animes',
                style: TextStyle(
                  color: subColor,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        if (_falloDeRed &&
            !_loading &&
            _visibleItems.isNotEmpty &&
            !_isSearching)
          CatalogDegradedBanner(onRetry: _reintentar),
        Expanded(
          child: _loading
              ? Center(
                  child: SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(
                      color: accent,
                      strokeWidth: 2.2,
                    ),
                  ),
                )
              : _visibleItems.isEmpty
                  ? CatalogEmptyState(
                      fallaRed: _falloDeRed,
                      onRetry: _reintentar,
                      tituloSinResultados: ProfileService.instance.isKidsMode
                          ? 'Perfil Niños: sólo se muestran animes aptos para niños'
                          : 'No se encontraron animes',
                      icono: InutilGlyph.anime,
                    )
                  : RefreshIndicator(
                      color: accent,
                      backgroundColor: AppColors.elevatedSurfaceFor(context),
                      onRefresh: () {
                        _catalog.clearPageCaches();
                        return _loadPage(page: 1, reset: true);
                      },
                      child: GridView.builder(
                        controller: _scrollCtl,
                        cacheExtent: isTv ? 240 : 650,
                        addAutomaticKeepAlives: false,
                        padding: const EdgeInsets.fromLTRB(
                          appPagePaddingHorizontal,
                          4,
                          appPagePaddingHorizontal,
                          112,
                        ),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          childAspectRatio: 0.56,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 14,
                        ),
                        itemCount:
                            _visibleItems.length + (_loadingMore ? columns : 0),
                        itemBuilder: (context, index) {
                          if (index >= _visibleItems.length) {
                            return Container(
                              decoration: BoxDecoration(
                                color: AppColors.elevatedSurfaceFor(context),
                                borderRadius:
                                    BorderRadius.circular(appArtworkRadius),
                              ),
                            );
                          }
                          final item = _visibleItems[index];
                          return PosterCard(
                            key: ValueKey(item.id),
                            item: item,
                            expandInGrid: true,
                            onTap: () => _showDetails(item),
                          );
                        },
                      ),
                    ),
        ),
      ],
    );
  }
}
