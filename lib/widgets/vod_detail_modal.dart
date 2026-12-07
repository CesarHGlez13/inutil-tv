import 'dart:async';
import 'package:flutter/material.dart';

import '../models/models.dart';
import '../screens/downloads_screen.dart';
import '../screens/player_screen.dart';
import '../services/artwork_cache_service.dart';
import '../services/media_vault/media_vault_bridge.dart';
import '../services/my_list_service.dart';
import '../services/offline_vault_service.dart';
import '../services/title_logo_service.dart';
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
  }) {
    if (TvModeService.of(context)) {
      // Smart TV / Android TV: Pantalla completa inmersiva estilo Crunchyroll TV (10-foot UI)
      Navigator.of(context).push(
        PageRouteBuilder<void>(
          fullscreenDialog: true,
          opaque: true,
          pageBuilder: (context, animation, secondaryAnimation) => VodDetailModal(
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
}

class _VodDetailModalState extends State<VodDetailModal>
    with SingleTickerProviderStateMixin {
  static const _pageChunk = 50;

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
  List<VodEpisode> _episodes = [];
  String? _titleLogoUrl;

  late final ScrollController _scrollController;
  late final ScrollController _tvScrollController;

  bool _loadingEpisodes = false;
  int _requestToken = 0;
  Timer? _warmupDebounce;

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
    // Consumo del Inutix Media Vault: portada HD principal
    // (cover1200 ?? cover1024 ?? cover512) cuando el Vault la tenga.
    unawaited(
      InutixMediaVaultBridge.instance.resolvePrimaryCover(_item),
    );
    _initForCurrentItem();
    if (!_reduceMotion) {
      _reveal = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 760),
      )..forward();
    }
  }

  @override
  void dispose() {
    _warmupDebounce?.cancel();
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
    final saved = _history.progressFor(_item.id);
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
      _item = widget.item;
      _titleLogoUrl = _item.titleLogo.isNotEmpty ? _item.titleLogo : null;
      _episodes = [];
      _selectedSeason = 1;
      _episodeChunkIndex = 0;
      _loadingEpisodes = false;
      _initForCurrentItem();
    }
  }

  void _initForCurrentItem() {
    final token = ++_requestToken;
    _loadTitleLogo(token);
    _hydrateMetadata(token);
    if (_item.isSeries) {
      if (_item.episodes.isNotEmpty) {
        _episodes = _item.episodes;
        _selectedSeason = _item.seasons.first;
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
    final logo = await TitleLogoService.instance.getLogoUrl(_item);
    if (!mounted || token != _requestToken) return;
    if (logo != null && logo.isNotEmpty) {
      setState(() {
        _titleLogoUrl = logo;
        _item = _item.copyWith(titleLogo: logo);
      });
    }
  }

  Future<void> _hydrateMetadata(int token) async {
    final enriched = await _catalog.enrichDetail(_item);
    TvTasteProfileService.instance.registerEnrichedItem(enriched);
    if (!mounted || token != _requestToken) return;
    setState(() {
      _item = enriched;
      if (_episodes.isEmpty && enriched.episodes.isNotEmpty) {
        _episodes = enriched.episodes;
        _selectedSeason = enriched.seasons.first;
      }
    });
  }

  Future<void> _loadEpisodes(int token) async {
    setState(() => _loadingEpisodes = true);
    final eps = await _catalog.fetchEpisodes(_item);
    if (!mounted || token != _requestToken) return;
    final saved = _history.progressFor(_item.id);
    setState(() {
      _episodes = eps;
      _loadingEpisodes = false;
      if (eps.isNotEmpty) {
        final seasons = eps.map((e) => e.seasonNumber).toSet().toList()..sort();
        if (saved != null && seasons.contains(saved.seasonNumber)) {
          _selectedSeason = saved.seasonNumber;
          _episodeChunkIndex =
              ((saved.episodeNumber - 1) ~/ _pageChunk).clamp(0, 999);
        } else {
          _selectedSeason = seasons.first;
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

  List<VodEpisode> get _episodesForCurrentSeason =>
      _episodes.where((e) => e.seasonNumber == _selectedSeason).toList();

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
    final saved = _history.progressFor(_item.id);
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

  void _playMainAction() {
    final saved = _history.progressFor(_item.id);
    final tvState = TvRemoteService.instance.tvState;
    // Si la TV estaba reproduciendo este contenido, transferimos su segundo exacto al celular
    final isSameContentOnTv = tvState.isPlaying &&
        (tvState.title.toLowerCase().contains(_item.title.toLowerCase()) ||
            _item.title.toLowerCase().contains(tvState.title.toLowerCase()));

    final resumePos = (isSameContentOnTv && tvState.positionSec > 5)
        ? Duration(seconds: tvState.positionSec)
        : ((saved != null && saved.positionSec > 10 && !saved.finished)
            ? Duration(seconds: saved.positionSec.round())
            : null);

    if (!TvModeService.of(context) && TvRemoteService.instance.playOnTv) {
      if (_item.isSeries) {
        final allEps = _episodes;
        var idx = 0;
        if (saved != null && allEps.isNotEmpty) {
          final found = allEps.indexWhere(
            (e) =>
                e.seasonNumber == saved.seasonNumber &&
                e.episodeNumber == saved.episodeNumber,
          );
          if (found >= 0) idx = found;
        }
        final targetEp = allEps.isNotEmpty
            ? allEps[idx]
            : VodEpisode(
                id: _item.isAnime
                    ? 'https://jkanime.net/${_item.slug}/1/'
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
        var idx = 0;
        if (saved != null) {
          final found = allEps.indexWhere(
            (e) =>
                e.seasonNumber == saved.seasonNumber &&
                e.episodeNumber == saved.episodeNumber,
          );
          if (found >= 0) idx = found;
        }
        _openPlayer(
          episode: allEps[idx],
          episodeList: allEps,
          initialEpisodeIndex: idx,
          resumePosition: resumePos,
        );
        return;
      }
      final ep1 = VodEpisode(
        id: _item.isAnime
            ? 'https://jkanime.net/${_item.slug}/1/'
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
      listenable: Listenable.merge([_myList, _history, _vault, InutixMediaVaultBridge.instance]),
      builder: (context, _) {
        final inMyList = _myList.contains(item.id);
        final saved = _history.progressFor(item.id);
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
                    backgroundColor: sheetBg.withValues(
                      alpha: Curves.easeIn.transform(
                        _collapseFraction(context).clamp(0.0, 1.0),
                      ),
                    ),
                    elevation: 0,
                    leading: IconButton(
                      tooltip: 'Cerrar',
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                        size: 26,
                      ),
                      onPressed: () => Navigator.of(context).pop(),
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
                                              color: AppColors.onAccentFor(context),
                                            ),
                                            const SizedBox(width: 3),
                                            Text(
                                              canResume ? 'Seguir' : 'Ver',
                                              style: TextStyle(
                                                color: AppColors.onAccentFor(context),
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
                        IconButton(
                          tooltip: 'Transmitir / Smart TV',
                          icon: Icon(
                            TvRemoteService.instance.isTvOnline
                                ? Icons.cast_connected_rounded
                                : Icons.cast_rounded,
                            color: TvRemoteService.instance.isTvOnline
                                ? const Color(0xFF18C75A)
                                : Colors.white,
                            size: 23,
                          ),
                          onPressed: () => TvRemoteSheet.show(context),
                        ),
                      IconButton(
                        tooltip: 'Más opciones',
                        icon: const Icon(
                          Icons.more_vert_rounded,
                          color: Colors.white,
                          size: 23,
                        ),
                        onPressed: () => _showMoreOptions(context),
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
                      final settings = context.dependOnInheritedWidgetOfExactType<
                          FlexibleSpaceBarSettings>();
                      final k = _collapseFraction(context);
                      final scrollDelta = settings != null
                          ? (settings.maxExtent - settings.currentExtent)
                              .clamp(0.0, double.infinity)
                          : 0.0;
                      final coverHeight =
                          heroH + (isTv ? 0.0 : MediaQuery.paddingOf(context).top);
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
                                        errorWidget: ColoredBox(color: surface),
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
                                            errorWidget: _buildHeroTitleText(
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
                                color: Colors.white.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.25),
                                  width: 0.6,
                                ),
                              ),
                              child: Text(
                                item.isAnime
                                    ? '14+'
                                    : (item.isSeries ? 'SERIE' : 'PELÍCULA'),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.6,
                                ),
                              ),
                            ),
                            const Text('•', style: TextStyle(color: Colors.white38)),
                            Text(
                              item.isAnime
                                  ? 'Dob Español | Sub Español'
                                  : (item.year.isNotEmpty
                                      ? item.year
                                      : 'HD 1080p'),
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (item.genre.isNotEmpty) ...[
                              const Text('•', style: TextStyle(color: Colors.white38)),
                              Text(
                                item.genre.replaceAll(
                                    RegExp(r'^[🎬📺⚡🔥🎞️✨🧸]+\s*'), ''),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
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
                            if (item.duration.isNotEmpty)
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
                        if (item.isSeries) ...[
                          const SizedBox(height: 22),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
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
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (!isTv && seasonEpisodes.isNotEmpty)
                                    TextButton.icon(
                                      key: const ValueKey(
                                          'vod-batch-download-btn'),
                                      onPressed: () => _showBatchDownloadSheet(
                                        context,
                                        seasonEpisodes,
                                      ),
                                      style: TextButton.styleFrom(
                                        foregroundColor: accent,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        minimumSize: Size.zero,
                                        tapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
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
                                  if (seasons.length > 1) ...[
                                    const SizedBox(width: 4),
                                    DropdownButton<int>(
                                      value: seasons.contains(_selectedSeason)
                                          ? _selectedSeason
                                          : seasons.first,
                                      dropdownColor: surface,
                                      underline: const SizedBox.shrink(),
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
                                            child: Text('Temporada $s'),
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
                                ],
                              ),
                            ],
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
                                        horizontal: 13,
                                      ),
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: active ? accent : surface,
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(
                                          color: active ? accent : border,
                                          width: 0.85,
                                        ),
                                      ),
                                      child: Text(
                                        'T$s',
                                        style: TextStyle(
                                          color: active ? onAccent : subColor,
                                          fontSize: 12,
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
                            if (_item.seasonLabelFor(_selectedSeason) != null &&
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
                                  final start = idx * _pageChunk + 1;
                                  final end = ((idx + 1) * _pageChunk)
                                      .clamp(1, seasonEpisodes.length);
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
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(
                                          color: active ? accent : border,
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Text(
                                        'Ep. $start–$end',
                                        style: TextStyle(
                                          color: active ? onAccent : subColor,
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
                              ],
                            ),
                        ],
                        if (widget.recommendations.isNotEmpty) ...[
                          const SizedBox(height: 24),
                          Text(
                            'Títulos Similares',
                            style: appSectionTitleStyle(context),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 224,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: widget.recommendations.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(width: 12),
                              itemBuilder: (_, idx) {
                                final sim = widget.recommendations[idx];
                                return PosterCard(
                                  item: sim,
                                  width: 118,
                                  height: 174,
                                  onTap: () {
                                    Navigator.of(context).pop();
                                    widget.onSelectSimilar?.call(sim);
                                  },
                                );
                              },
                            ),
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

  void _applyState(VoidCallback fn) {
    if (mounted) setState(fn);
  }
}
