import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../constants/app_info.dart';
import '../models/models.dart';
import '../services/adult_content_filter.dart';
import '../services/app_remote_config_service.dart';
import '../services/app_settings_service.dart';
import '../services/artwork_cache_service.dart';
import '../services/firebase_auth_service.dart';
import '../services/my_list_service.dart';
import '../services/network_config_service.dart';
import '../services/offline_vault_service.dart';
import '../services/play_target.dart';
import '../services/profile_service.dart';
import '../services/remote_catalog_service.dart';
import '../services/remote_providers_config.dart';
import '../services/tmdb_enrichment_service.dart';
import '../services/tv_mode_service.dart';
import '../services/tv_remote_service.dart';
import '../services/tv_taste_profile_service.dart';
import '../services/vod_catalog_service.dart';
import '../services/vod_playback_warmup_service.dart';
import '../services/watch_history.dart';
import '../services/xuper_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../theme/inutil_icons.dart';
import '../theme/inutix_seasonal_theme.dart';
import '../theme/new_year_countdown.dart';
import '../widgets/catalog_empty_state.dart';
import '../widgets/content_rail.dart';
import '../widgets/continue_watching_rail.dart';
import '../widgets/fast_artwork.dart';
import '../widgets/hero_carousel.dart';
import '../widgets/new_year_countdown_banner.dart';
import '../widgets/subscription_sheet.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/vod_detail_modal.dart';
import 'arcade_screen.dart';
import 'downloads_screen.dart';
import 'player_screen.dart';
import 'search_screen.dart';

/// Pestaña Inicio de InútilTV v3.0 — estilo editorial Inútil Music:
/// - Hero HD con estrenos reales de TMDB.
/// - Seguir viendo + Mi Lista persistente.
/// - Accesos directos a Deportes en Vivo y Canales de México verificados.
/// - Rieles editoriales limpios con espacio inferior para la barra flotante Liquid Glass.
class HomeTab extends StatefulWidget {
  final void Function(Channel channel)? onPlayChannel;
  final VoidCallback? onGoLiveTv;
  final void Function(String category)? onGoLiveCategory;
  final VoidCallback? onGoMovies;
  final VoidCallback? onGoSeries;
  final VoidCallback? onGoAnime;
  final bool isTabActive;

  const HomeTab({
    super.key,
    this.onPlayChannel,
    this.onGoLiveTv,
    this.onGoLiveCategory,
    this.onGoMovies,
    this.onGoSeries,
    this.onGoAnime,
    this.isTabActive = true,
  });

  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  final _service = XuperService();
  final _history = WatchHistory();
  final _myList = MyListService.instance;
  final _vault = OfflineVaultService.instance;
  final _homeScrollController = ScrollController();
  final _heroPlayFocusNode = FocusNode(debugLabel: 'heroPlayFocus');

  bool _loading = true;
  bool _catalogLoadFailed = false;
  bool _heroInView = true;
  Timer? _loadWatchdog;
  int _featuredSeed = 0;
  List<Channel> _sportsChannels = [];
  List<Channel> _mexicoChannels = [];
  String _quickFilter = 'Todo';
  Timer? _idleWarmupTimer;
  String _lastIdleWarmupKey = '';

  static const List<String> _quickFilters = [
    'Todo',
    'En Vivo',
    'Cine',
    'Series',
    'Anime',
    'Arcade',
    'Mi Lista',
    'Descargas',
  ];

  String _greetingText() {
    final now = DateTime.now();
    final hour = now.hour;
    final prefix = hour < 12
        ? 'Buenos días'
        : (hour < 19 ? 'Buenas tardes' : 'Buenas noches');
    final user = InutilAuthService.instance.currentUser;
    final rawName = user?.displayName.trim() ?? '';
    final firstName = rawName.isNotEmpty
        ? rawName.split(' ').first
        : (user?.email.split('@').first ?? '');
    if (AppSettingsService.instance.seasonalDecorationsEnabled) {
      final isSpanish = !PlatformDispatcher.instance.locale.languageCode
          .toLowerCase()
          .startsWith('en');
      final seasonal = resolveSeasonalGreeting(
        now: now,
        countryCode: detectDeviceCountryCode(),
        spanish: isSpanish,
        firstName: firstName.isNotEmpty ? firstName : null,
      );
      if (seasonal != null) return seasonal;
    }
    return firstName.isNotEmpty ? '$prefix, $firstName' : prefix;
  }

  @override
  void initState() {
    super.initState();
    _homeScrollController.addListener(_onHomeScroll);
    _loadData();
  }

  void _onHomeScroll() {
    if (!_homeScrollController.hasClients) return;
    final visible = _homeScrollController.offset < 340;
    if (visible != _heroInView && mounted) {
      setState(() => _heroInView = visible);
    }
  }

  @override
  void dispose() {
    _idleWarmupTimer?.cancel();
    _loadWatchdog?.cancel();
    _homeScrollController.removeListener(_onHomeScroll);
    _homeScrollController.dispose();
    _heroPlayFocusNode.dispose();
    super.dispose();
  }

  /// Precalienta silenciosamente en Wi-Fi (1.5 s después de cargar Inicio) la
  /// película #1 de Seguir viendo o el Hero #1, para que pulsar Reproducir
  /// arranque en <1 s desde RAM/proxy local (0 MB en datos móviles).
  void _scheduleIdleHomeWarmup() {
    if (NetworkConfigService.instance.isCellular) return;
    if (!VodPlaybackWarmupService.instance.enabled) return;
    _idleWarmupTimer?.cancel();
    _idleWarmupTimer = Timer(const Duration(milliseconds: 1500), () {
      if (!mounted || NetworkConfigService.instance.isCellular) return;
      final profileSvc = ProfileService.instance;
      final isKids = profileSvc.isKidsMode;

      VodItem? candidate;
      for (final p in _history.continueWatchingItems) {
        final v = p.toVodItem();
        if (!v.isSeries && (!isKids || !ProfileService.isExplicitAdult(v))) {
          candidate = v;
          break;
        }
      }
      if (candidate == null) {
        final featured = _service.getFeaturedVod(seed: _featuredSeed);
        for (final v in featured) {
          if (!v.isSeries && (!isKids || !ProfileService.isExplicitAdult(v))) {
            candidate = v;
            break;
          }
        }
      }
      if (candidate == null) return;
      final key = VodPlaybackWarmupService.keyFor(candidate.id, null);
      if (_lastIdleWarmupKey == key) return;
      _lastIdleWarmupKey = key;
      VodPlaybackWarmupService.instance.warmUp(item: candidate);
    });
  }

  Future<void> _loadData() => _refreshHomeData(shuffle: false);

  Future<void> _refreshHomeData({bool shuffle = false}) async {
    _loadWatchdog?.cancel();
    _loadWatchdog = Timer(const Duration(seconds: 12), () {
      if (!mounted || !_loading) return;
      setState(() {
        _catalogLoadFailed = true;
        _loading = false;
      });
    });

    var hadNetworkFailure = false;
    try {
      await Future.wait([
        _history.load(),
        _myList.load(),
        TvTasteProfileService.instance.load(),
        _vault.initialize(),
        _service.refreshLiveCatalog(forceShuffle: shuffle),
      ]);
    } catch (_) {
      hadNetworkFailure = true;
    }

    List<Channel> channels = const [];
    try {
      channels = await _service.getLiveChannels();
    } catch (_) {
      hadNetworkFailure = true;
      channels = _service.channels;
    }
    _loadWatchdog?.cancel();
    _loadWatchdog = null;
    if (!mounted) return;

    final sports = channels
        .where((c) => c.group.toLowerCase().contains('deport'))
        .take(12)
        .toList();

    final mex = channels
        .where((c) =>
            c.group == 'México' ||
            c.country == 'MX' ||
            c.id.contains('azteca') ||
            c.id.contains('once') ||
            c.id.contains('estrellas'))
        .take(12)
        .toList();

    setState(() {
      _sportsChannels = sports;
      _mexicoChannels = mex.isNotEmpty ? mex : channels.take(10).toList();
      if (shuffle) {
        _featuredSeed = DateTime.now().millisecondsSinceEpoch;
      }
      _catalogLoadFailed = hadNetworkFailure;
      _loading = false;
    });
    _scheduleIdleHomeWarmup();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return _buildSkeleton(context);
    final accent = AppColors.accentFor(context);

    return ListenableBuilder(
      listenable: Listenable.merge([
        _service,
        _history,
        _myList,
        _vault,
        ProfileService.instance,
        AdultContentFilter.instance,
        TvTasteProfileService.instance,
        AppSettingsService.instance,
        DeviceTimeZoneResolver.instance,
        AppRemoteConfigService.instance,
      ]),
      builder: (context, _) {
        final profileSvc = ProfileService.instance;
        final tasteSvc = TvTasteProfileService.instance;
        final isKids = profileSvc.isKidsMode;
        // Modo Niños: filtra contenido adulto (BD JKAnime + TMDB + géneros + regex)
        // en O(1) sin red en el render.
        List<VodItem> filterVod(List<VodItem> src) => src
            .where(
              (v) =>
                  !RemoteProvidersConfig.instance.isItemDeadOrBlocked(v) &&
                  !tasteSvc.isDisliked(v.id) &&
                  (!isKids || !ProfileService.isExplicitAdult(v)),
            )
            .toList();
        List<Channel> filterCh(List<Channel> src) =>
            isKids ? src.where(profileSvc.isChannelAllowed).toList() : src;

        final liveMovies = filterVod(_service.getLiveMovies());
        final series = filterVod(_service.getSeries());
        final anime = filterVod(_service.getAnime());
        final rawRails = _service.getVodCategories();
        final rails = <String, List<VodItem>>{};
        for (final entry in rawRails.entries) {
          final filtered = filterVod(entry.value);
          if (filtered.isNotEmpty) rails[entry.key] = filtered;
        }
        final resume = _history.continueWatchingItems
            .where(
              (p) => !isKids || !ProfileService.isExplicitAdult(p.toVodItem()),
            )
            .toList();
        final myListItems = filterVod(_myList.items);
        final isTv = TvModeService.of(context);
        final visibleQuickFilters = _quickFilters.where((f) {
          if (f == 'En Vivo' && !profileSvc.isSectionAllowed(AppSection.liveTv)) {
            return false;
          }
          if (f == 'Cine' && !profileSvc.isSectionAllowed(AppSection.movies)) {
            return false;
          }
          if (f == 'Series' && !profileSvc.isSectionAllowed(AppSection.series)) {
            return false;
          }
          if (f == 'Anime' && !profileSvc.isSectionAllowed(AppSection.anime)) {
            return false;
          }
          if (f == 'Arcade' && !profileSvc.isSectionAllowed(AppSection.arcade)) {
            return false;
          }
          if (f == 'Descargas' &&
              (!profileSvc.isSectionAllowed(AppSection.downloads) ||
                  (isTv && _vault.items.isEmpty))) {
            return false;
          }
          return true;
        }).toList();
        final effectiveFilter =
            visibleQuickFilters.contains(_quickFilter) ? _quickFilter : 'Todo';
        if (effectiveFilter != _quickFilter) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _quickFilter != effectiveFilter) {
              setState(() => _quickFilter = effectiveFilter);
            }
          });
        }
        final liveNow = filterCh(_service.channels);
        final sportsNow = liveNow.isNotEmpty
            ? liveNow
                .where((c) => c.group.toLowerCase().contains('deport'))
                .take(12)
                .toList()
            : filterCh(_sportsChannels);
        final mexNow = liveNow.isNotEmpty
            ? liveNow.where((c) => c.group == 'México').take(12).toList()
            : filterCh(_mexicoChannels);

        final poolFeatured =
            filterVod(_service.getFeaturedVod(seed: _featuredSeed));
        final featured = poolFeatured.isNotEmpty
            ? poolFeatured
            : <VodItem>[
                ...liveMovies.take(4),
                ...series.take(2),
                ...anime.take(1),
              ]
                .where((v) => v.backdrop.isNotEmpty || v.poster.isNotEmpty)
                .take(6)
                .toList();

        final showHero = effectiveFilter == 'Todo';
        final showLive = profileSvc.isSectionAllowed(AppSection.liveTv) &&
            (effectiveFilter == 'Todo' || effectiveFilter == 'En Vivo');
        final showMyList =
            (effectiveFilter == 'Todo' || effectiveFilter == 'Mi Lista') &&
                myListItems.isNotEmpty;

        final allowMovies = profileSvc.isSectionAllowed(AppSection.movies);
        final allowSeries = profileSvc.isSectionAllowed(AppSection.series);
        final allowAnime = profileSvc.isSectionAllowed(AppSection.anime);
        bool vodSectionAllowed(VodItem v) {
          if (v.isAnime) return allowAnime;
          if (v.isSeries) return allowSeries;
          return allowMovies;
        }

        // Top 10 Hoy en Inutix: selección editorial combinada sin duplicados
        final top10Items = <VodItem>[];
        if (showHero) {
          final seenTop = <String>{};
          final buckets = <List<VodItem>>[
            if (allowMovies) liveMovies,
            if (allowSeries) series,
            if (allowAnime) anime,
          ];
          for (var round = 0; round < 5 && top10Items.length < 10; round++) {
            for (final b in buckets) {
              if (round < b.length &&
                  seenTop.add(b[round].id) &&
                  top10Items.length < 10) {
                top10Items.add(b[round]);
              }
            }
          }
        }

        final filteredRails = <MapEntry<String, List<VodItem>>>[];
        for (final rail in rails.entries) {
          final allowedItems = rail.value.where(vodSectionAllowed).toList();
          if (allowedItems.isEmpty) continue;
          final k = rail.key.toLowerCase();
          final isPersonalized = k.contains('novedades') ||
              k.contains('especialmente') ||
              k.contains('porque viste') ||
              k.contains('descubrimientos');
          if (effectiveFilter == 'Todo') {
            filteredRails.add(MapEntry(rail.key, allowedItems));
          } else if (effectiveFilter == 'Cine') {
            if (isPersonalized) {
              final onlyMovies =
                  allowedItems.where((v) => !v.isSeries && !v.isAnime).toList();
              if (onlyMovies.isNotEmpty) {
                filteredRails.add(MapEntry(rail.key, onlyMovies));
              }
            } else if (!k.contains('serie') && !k.contains('anime')) {
              filteredRails.add(MapEntry(rail.key, allowedItems));
            }
          } else if (effectiveFilter == 'Series') {
            if (isPersonalized) {
              final onlySeries =
                  allowedItems.where((v) => v.isSeries && !v.isAnime).toList();
              if (onlySeries.isNotEmpty) {
                filteredRails.add(MapEntry(rail.key, onlySeries));
              }
            } else if (k.contains('serie')) {
              filteredRails.add(MapEntry(rail.key, allowedItems));
            }
          } else if (effectiveFilter == 'Anime') {
            if (isPersonalized) {
              final onlyAnime = allowedItems.where((v) => v.isAnime).toList();
              if (onlyAnime.isNotEmpty) {
                filteredRails.add(MapEntry(rail.key, onlyAnime));
              }
            } else if (k.contains('anime')) {
              filteredRails.add(MapEntry(rail.key, allowedItems));
            }
          }
        }

        final userZoneSpec = DeviceTimeZoneResolver.instance
            .currentOrFallback(countryCode: detectDeviceCountryCode())
            .spec;
        final activeSeasonalTheme = resolveActiveSeasonalTheme(
          AppSettingsService.instance.seasonalEffectMode,
          userZoneSpec: userZoneSpec,
        );

        return Stack(
          children: [
            RefreshIndicator(
              color: accent,
              backgroundColor: AppColors.elevatedSurfaceFor(context),
              onRefresh: () => _refreshHomeData(shuffle: true),
              child: ListView(
                controller: _homeScrollController,
                cacheExtent: TvModeService.instance.isTv ? 320 : 700,
                padding: const EdgeInsets.only(top: 10, bottom: 112),
                children: [
                  // 0. Saludo contextual + píldoras rápidas (estilo Inútil Music v2.2+)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: appPagePaddingHorizontal,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              _greetingText(),
                              key: const ValueKey('home-contextual-greeting'),
                              maxLines: 1,
                              softWrap: false,
                              style: appSectionTitleStyle(context).copyWith(
                                fontSize: 23.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.55,
                                height: 1.14,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TvFocusable(
                          key: const ValueKey(
                              'home-refresh-recommendations-btn'),
                          onTap: () async {
                            await _refreshHomeData(shuffle: true);
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Recomendaciones y catálogo actualizados al instante',
                                ),
                                duration: Duration(seconds: 2),
                              ),
                            );
                          },
                          borderRadius: BorderRadius.circular(20),
                          child: Tooltip(
                            message: 'Actualizar recomendaciones',
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: AppColors.elevatedSurfaceFor(context),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: AppColors.cardBorderFor(context),
                                  width: 0.8,
                                ),
                              ),
                              child: Icon(
                                Icons.refresh_rounded,
                                size: 18,
                                color: AppColors.contentSubtitleFor(context),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  const NewYearCountdownBanner(
                    horizontalPadding: appPagePaddingHorizontal,
                  ),
                  const TrialStatusBanner(
                    horizontalPadding: appPagePaddingHorizontal,
                  ),
                  Focus(
                    onKeyEvent: (node, event) {
                      if (showHero &&
                          event is KeyDownEvent &&
                          event.logicalKey == LogicalKeyboardKey.arrowDown) {
                        _heroPlayFocusNode.requestFocus();
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: SizedBox(
                      height: 36,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(
                          horizontal: appPagePaddingHorizontal,
                        ),
                        itemCount: visibleQuickFilters.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (context, idx) {
                          final f = visibleQuickFilters[idx];
                          final selected = f == _quickFilter;
                          return TvFocusable(
                            key: ValueKey('home-filter-$f'),
                            onTap: () {
                              if (f == 'Arcade') {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => const ArcadeScreen(),
                                  ),
                                );
                                return;
                              }
                              setState(() => _quickFilter = f);
                            },
                            borderRadius: BorderRadius.circular(18),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 14),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: selected
                                    ? accent
                                    : AppColors.elevatedSurfaceFor(context),
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(
                                  color: selected
                                      ? accent
                                      : AppColors.cardBorderFor(context),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                f,
                                style: TextStyle(
                                  color: selected
                                      ? AppColors.onAccentFor(context)
                                      : AppColors.contentSubtitleFor(context),
                                  fontSize: 12,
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
                  ),
                  const SizedBox(height: 12),

                  if (featured.isEmpty &&
                      liveMovies.isEmpty &&
                      series.isEmpty &&
                      anime.isEmpty &&
                      liveNow.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 28),
                      child: CatalogEmptyState(
                        fallaRed: true,
                        onRetry: () {
                          setState(() {
                            _loading = true;
                            _catalogLoadFailed = false;
                          });
                          unawaited(_refreshHomeData(shuffle: false));
                        },
                        tituloSinResultados: 'No llegó el catálogo',
                      ),
                    )
                  else if (_catalogLoadFailed)
                    CatalogDegradedBanner(
                      onRetry: () {
                        setState(() => _catalogLoadFailed = false);
                        unawaited(_refreshHomeData(shuffle: false));
                      },
                    ),

                  // 1. Hero Carousel con Estrenos TMDB HD
                  if (showHero) ...[
                    HeroCarousel(
                      featured: featured,
                      active: widget.isTabActive && _heroInView,
                      onPlay: _playVod,
                      onDetails: _showDetails,
                      playFocusNode: _heroPlayFocusNode,
                      onHeroFocused: () {
                        // Scroll al tope para que el hero se vea completo
                        if (_homeScrollController.hasClients) {
                          _homeScrollController.animateTo(
                            0,
                            duration: const Duration(milliseconds: 250),
                            curve: Curves.easeOutCubic,
                          );
                        }
                      },
                    ),
                    const SizedBox(height: 8),
                  ],

                  // 2. Seguir viendo
                  if (showHero)
                    ContinueWatchingRail(
                      history: resume,
                      onResume: _resumeWatching,
                      onRemove: (e) => _history.remove(e.id),
                      onClear: () => _history.clear(),
                      upFocusNode: _heroPlayFocusNode,
                    ),

                  // 2.5 Hubs / Colecciones editoriales (estilo HBO Max / Disney+)
                  if (showHero) ...[
                    _buildEditorialHubsRail(context),
                    const SizedBox(height: 10),
                  ],

                  // 2.7 Top 10 Hoy en Inutix (estilo Netflix con números editoriales)
                  if (showHero && top10Items.length >= 3) ...[
                    _buildTop10Rail(context, top10Items),
                    const SizedBox(height: 10),
                  ],

                  // 3. Mi Lista
                  if (showMyList) ...[
                    ContentRail(
                      title: 'Mi Lista',
                      items: myListItems,
                      onTap: _showDetails,
                    ),
                    const SizedBox(height: 6),
                  ] else if (effectiveFilter == 'Mi Lista') ...[
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Aún no tienes títulos en Mi Lista. Toca "Mi Lista" en cualquier película, serie o anime para guardarlo y respaldarlo en la nube.',
                        textAlign: TextAlign.center,
                        style: appListCardSubtitleStyle(context),
                      ),
                    ),
                  ],

                  // 3.5 Bóveda de Descargas sin conexión (cuando el filtro es Descargas)
                  if (effectiveFilter == 'Descargas')
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: appPagePaddingHorizontal,
                        vertical: 8,
                      ),
                      child: Material(
                        color: AppColors.cardSurfaceFor(context),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(appCardRadius),
                          side: BorderSide(
                            color: AppColors.cardBorderFor(context),
                            width: 0.85,
                          ),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(appCardRadius),
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const DownloadsScreen(),
                              ),
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: Row(
                              children: [
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Center(
                                    child: InutilIcon(
                                      InutilGlyph.download,
                                      size: 22,
                                      color: accent,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Descargas sin conexión',
                                        style: appListCardTitleStyle(context),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        _vault.items.isEmpty
                                            ? 'Descarga películas, series o anime para verlos sin internet.'
                                            : '${_vault.completedCount} disponibles · ${_vault.activeCount} en curso · ${OfflineVaultService.formatBytes(_vault.totalVaultBytes)}',
                                        style:
                                            appListCardSubtitleStyle(context),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: AppColors.contentSubtitleFor(context),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 4. Deportes en Vivo
                  if (showLive && sportsNow.isNotEmpty) ...[
                    _sectionHeader(
                      context,
                      title: 'Deportes en Vivo',
                      actionLabel: 'Ver guía',
                      onAction: () {
                        if (widget.onGoLiveCategory != null) {
                          widget.onGoLiveCategory!('Deportes');
                        } else {
                          widget.onGoLiveTv?.call();
                        }
                      },
                    ),
                    SizedBox(
                      height: 112,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(
                          horizontal: appPagePaddingHorizontal,
                        ),
                        itemCount: sportsNow.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 10),
                        itemBuilder: (context, index) =>
                            _buildLiveChannelCard(context, sportsNow[index]),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],

                  // 5. Rieles editoriales VOD
                  for (final rail in filteredRails) ...[
                    ContentRail(
                      title: rail.key,
                      items: rail.value,
                      onTap: _showDetails,
                      onMore: rail.key.toLowerCase().contains('anime')
                          ? widget.onGoAnime
                          : rail.key.toLowerCase().contains('serie')
                              ? widget.onGoSeries
                              : widget.onGoMovies,
                    ),
                    const SizedBox(height: 8),
                  ],

                  // 6. Canales de México
                  if (showLive && mexNow.isNotEmpty) ...[
                    _sectionHeader(
                      context,
                      title: 'Canales de México',
                      actionLabel: 'Ver todos',
                      onAction: () {
                        if (widget.onGoLiveCategory != null) {
                          widget.onGoLiveCategory!('México');
                        } else {
                          widget.onGoLiveTv?.call();
                        }
                      },
                    ),
                    SizedBox(
                      height: 112,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(
                          horizontal: appPagePaddingHorizontal,
                        ),
                        itemCount: mexNow.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 10),
                        itemBuilder: (context, index) =>
                            _buildLiveChannelCard(context, mexNow[index]),
                      ),
                    ),
                  ],

                  const SizedBox(height: 26),

                  Center(
                    child: Text(
                      '${AppInfo.appName} v${AppInfo.appVersion} · Familia Inutix',
                      style: TextStyle(
                        color: AppColors.contentSubtitleFor(context)
                            .withValues(alpha: 0.55),
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (activeSeasonalTheme != ActiveSeasonalTheme.none)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 175,
                child: IgnorePointer(
                  child: InutixSeasonalOverlay(
                    key: const ValueKey('home-seasonal-header-overlay'),
                    theme: activeSeasonalTheme,
                    variant: SeasonalSurfaceVariant.homeHeader,
                    userZoneSpec: userZoneSpec,
                    enabled: widget.isTabActive && _heroInView,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _sectionHeader(
    BuildContext context, {
    required String title,
    required String actionLabel,
    VoidCallback? onAction,
  }) {
    final subColor = AppColors.contentSubtitleFor(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        appPagePaddingHorizontal,
        10,
        10,
        appSectionTitleGap,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: appSectionTitleStyle(context),
            ),
          ),
          if (onAction != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                foregroundColor: subColor,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    actionLabel,
                    style: TextStyle(
                      color: subColor,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(Icons.chevron_right_rounded, size: 17, color: subColor),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSkeleton(BuildContext context) {
    final surface = AppColors.elevatedSurfaceFor(context);
    return ListView(
      padding: const EdgeInsets.only(top: 12, bottom: 112),
      physics: const NeverScrollableScrollPhysics(),
      children: [
        Container(
          height: 310,
          margin:
              const EdgeInsets.symmetric(horizontal: appPagePaddingHorizontal),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Center(
            child: SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(
                color: AppColors.accentFor(context),
                strokeWidth: 2.2,
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        ContentRail(
          title: 'Cargando catálogo',
          items: const [],
          loading: true,
          onTap: (_) {},
        ),
      ],
    );
  }

  Widget _buildLiveChannelCard(BuildContext context, Channel ch) {
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final titleColor = AppColors.contentHeadingFor(context);
    final subColor = AppColors.contentSubtitleFor(context);

    return TvFocusable(
      onTap: () {
        if (widget.onPlayChannel != null) {
          widget.onPlayChannel!(ch);
        } else {
          _playLiveDirect(ch);
        }
      },
      borderRadius: BorderRadius.circular(appCardRadius),
      focusScale: 1.04,
      child: Container(
        width: 158,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(appCardRadius),
          border: Border.all(color: border, width: 0.8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  width: 38,
                  height: 38,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.42),
                    borderRadius: BorderRadius.circular(10),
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
                            size: 20,
                          ),
                        )
                      : Icon(Icons.tv_rounded, color: subColor, size: 20),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.liveRed.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: AppColors.liveRed.withValues(alpha: 0.45),
                      width: 0.6,
                    ),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircleAvatar(
                        radius: 2.4,
                        backgroundColor: AppColors.liveRed,
                      ),
                      SizedBox(width: 4),
                      Text(
                        'EN VIVO',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 8.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ch.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: titleColor,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  ch.sources.length > 1
                      ? '${ch.group} · ${ch.sources.length} señales'
                      : ch.group,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: subColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showDetails(VodItem item) {
    final isKids = ProfileService.instance.isKidsMode;
    final rawPool = [
      ..._service.getLiveMovies(),
      ..._service.getSeries(),
      ..._service.getAnime(),
    ];
    final pool = isKids
        ? rawPool.where((v) => !ProfileService.isExplicitAdult(v)).toList()
        : rawPool;
    final similar = VodCatalogService.findSimilarItems(item, pool, limit: 18);

    VodDetailModal.show(
      context,
      item,
      recommendations: similar,
      onSelectSimilar: _showDetails,
    );
  }

  void _playVod(VodItem item, {Duration? initialPosition}) {
    if (item.isSeries) {
      _showDetails(item);
      return;
    }

    // "Destino: TV" activo → la película arranca en la Smart TV, no aquí.
    if (PlayTarget.isTvDestination(context)) {
      unawaited(_playVodOnTv(item, initialPosition: initialPosition));
      return;
    }

    _openVodPlayer(item, initialPosition: initialPosition);
  }

  Future<void> _playVodOnTv(VodItem item, {Duration? initialPosition}) async {
    final ok = await PlayTarget.sendVod(item, position: initialPosition);
    if (!mounted) return;
    PlayTarget.report(context, ok: ok);
    if (ok) {
      unawaited(TvRemoteService.instance.refreshTvStateNow());
    } else {
      // Sin TV que responda no dejamos al usuario sin reproducción.
      _openVodPlayer(item, initialPosition: initialPosition);
    }
  }

  void _openVodPlayer(VodItem item, {Duration? initialPosition}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          title: item.title,
          subtitle:
              '${item.year.isNotEmpty ? "${item.year} · " : ""}${item.genre}',
          posterUrl: item.backdrop.isNotEmpty ? item.backdrop : item.poster,
          playables: [
            for (final s in item.sources)
              Playable(
                s.quality.isEmpty ? 'Servidor Directo' : s.quality,
                s.url,
                headers: s.headers,
              ),
          ],
          isVod: true,
          isAnime: item.isAnime,
          animeId: item.isAnime ? item.id : null,
          vodItem: item,
          initialPosition: initialPosition,
        ),
      ),
    );
  }

  void _resumeWatching(WatchProgress entry) {
    final pool = [
      ..._service.getMovies(),
      ..._service.getSeries(),
      ..._service.getAnime(),
    ];
    final match = pool.where((v) => v.id == entry.id).toList();
    final item = match.isNotEmpty ? match.first : entry.toVodItem();
    final resumePos = entry.positionSec > 10 && !entry.finished
        ? Duration(seconds: entry.positionSec.round())
        : null;

    if (entry.isSeries || item.isSeries) {
      _showDetails(item);
    } else {
      _playVod(item, initialPosition: resumePos);
    }
  }

  void _playLiveDirect(Channel ch) {
    if (ch.sources.isEmpty) return;

    // "Destino: TV" activo → la señal sintoniza en la Smart TV.
    if (PlayTarget.isTvDestination(context)) {
      unawaited(_playLiveOnTv(ch));
      return;
    }

    _openLivePlayer(ch);
  }

  Future<void> _playLiveOnTv(Channel ch) async {
    final ok = await PlayTarget.sendChannel(ch);
    if (!mounted) return;
    PlayTarget.report(context, ok: ok);
    if (ok) {
      unawaited(TvRemoteService.instance.refreshTvStateNow());
    } else {
      _openLivePlayer(ch);
    }
  }

  void _openLivePlayer(Channel ch) {
    if (ProfileService.instance.isKidsMode &&
        !ProfileService.instance.isChannelAllowed(ch)) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('Este canal no está disponible en el Perfil Niños'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    final rawList = _sportsChannels.any((c) => c.id == ch.id)
        ? _sportsChannels
        : _mexicoChannels;
    final list = ProfileService.instance.isKidsMode
        ? rawList.where(ProfileService.instance.isChannelAllowed).toList()
        : rawList;
    final idx = list.indexWhere((c) => c.id == ch.id);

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
          channelList: list.isNotEmpty ? list : [ch],
          initialChannelIndex: idx >= 0 ? idx : 0,
        ),
      ),
    );
  }

  Widget _buildEditorialHubsRail(BuildContext context) {
    final profileSvc = ProfileService.instance;
    final showArcadeHub = profileSvc.isSectionAllowed(AppSection.arcade);
    final showStudioHubs = profileSvc.isSectionAllowed(AppSection.search);
    if (!showArcadeHub && !showStudioHubs) return const SizedBox.shrink();
    final hubs = showStudioHubs ? TmdbEnrichmentService.hubs : const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            appPagePaddingHorizontal,
            8,
            appPagePaddingHorizontal,
            8,
          ),
          child: Text(
            'Colecciones y Estudios',
            style: appSectionTitleStyle(context),
          ),
        ),
        SizedBox(
          height: 76,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: appPagePaddingHorizontal,
            ),
            itemCount: hubs.length + (showArcadeHub ? 1 : 0),
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (context, idx) {
              if (showArcadeHub && idx == 0) {
                const base = Color(0xFF6D28D9);
                return TvFocusable(
                  key: const ValueKey('home-hub-arcade'),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ArcadeScreen(),
                      ),
                    );
                  },
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    width: 168,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          base.withValues(alpha: 0.92),
                          Color.lerp(base, Colors.black, 0.58)!,
                        ],
                      ),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.22),
                        width: 0.9,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Row(
                          children: [
                            Icon(
                              Icons.sports_esports_rounded,
                              color: Colors.white,
                              size: 15,
                            ),
                            SizedBox(width: 5),
                            Expanded(
                              child: Text(
                                'Inutix Arcade',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.2,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '7 consolas · +17,500 ROMs',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.85),
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }
              final hub = hubs[showArcadeHub ? idx - 1 : idx];
              final base = Color(hub.accentColorValue);
              return TvFocusable(
                key: ValueKey('home-hub-${hub.id}'),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => SearchScreen(
                        initialQuery: hub.searchQuery,
                        initialFilter: hub.isAnimeOnly ? 'Anime' : 'Todos',
                      ),
                    ),
                  );
                },
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  width: 158,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        base.withValues(alpha: 0.88),
                        Color.lerp(base, Colors.black, 0.62)!,
                      ],
                    ),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.18),
                      width: 0.8,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        hub.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        hub.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.82),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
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
    );
  }

  Widget _buildTop10Rail(BuildContext context, List<VodItem> items) {
    final isTv = TvModeService.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final headingColor = AppColors.contentHeadingFor(context);
    final cardW = isTv ? 116.0 : 104.0;
    final cardH = cardW * 1.48;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            appPagePaddingHorizontal,
            8,
            appPagePaddingHorizontal,
            8,
          ),
          child: Text(
            'Top 10 hoy en Inutix',
            style: appSectionTitleStyle(context),
          ),
        ),
        SizedBox(
          height: cardH + 34,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: appPagePaddingHorizontal,
            ),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, idx) {
              final item = items[idx];
              final rank = idx + 1;
              return TvFocusable(
                key: ValueKey('home-top10-$rank'),
                onTap: () => _showDetails(item),
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: cardW + 34,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      SizedBox(
                        height: cardH,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Positioned(
                              left: -4,
                              bottom: -8,
                              child: Text(
                                '$rank',
                                style: TextStyle(
                                  fontSize: rank == 10 ? 64 : 74,
                                  fontWeight: FontWeight.w900,
                                  height: 0.9,
                                  letterSpacing: -4,
                                  color: isDark
                                      ? Colors.white.withValues(alpha: 0.16)
                                      : Colors.black.withValues(alpha: 0.12),
                                ),
                              ),
                            ),
                            Positioned(
                              right: 0,
                              top: 0,
                              bottom: 0,
                              width: cardW,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: FastArtwork(
                                  url: item.poster.isNotEmpty
                                      ? item.poster
                                      : item.backdrop,
                                  tier: ArtworkTier.poster,
                                  fit: BoxFit.cover,
                                  errorWidget: ColoredBox(
                                    color:
                                        AppColors.elevatedSurfaceFor(context),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 5),
                      SizedBox(
                        width: cardW,
                        child: Text(
                          item.title,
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
            },
          ),
        ),
      ],
    );
  }
}
