import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/adult_catalog_service.dart';
import '../services/profile_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../theme/inutil_icons.dart';
import '../widgets/fast_artwork.dart';
import '../widgets/private_vault_gate.dart';
import '../widgets/tv_focusable.dart';
import 'player_screen.dart';

/// Bóveda Privada (+18) de Inutix TV.
///
/// - Diseño 100% integrado al tema activo de Inutix TV (Carbon Black, Azul,
///   Modo Claro, acento dinámico del usuario y navegación D-pad para Smart TV).
/// - Motor dual real: Eporner API v2 (4.6M+ videos 4K/HD) + XVideos (Español).
/// - Privacidad total: no guarda historial, no contamina "Seguir viendo",
///   oculta títulos en notificación del sistema y se cierra automáticamente
///   si se activa el Perfil Niños.
class AdultZoneScreen extends StatefulWidget {
  const AdultZoneScreen({super.key});

  @override
  State<AdultZoneScreen> createState() => _AdultZoneScreenState();
}

class _AdultZoneScreenState extends State<AdultZoneScreen> {
  final _service = AdultCatalogService.instance;
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  AdultSource _source = AdultSource.all;
  AdultSort _sort = AdultSort.trending;
  AdultCategory _selectedCategory = AdultCatalogService.categories.first;
  String _activeSearchQuery = '';

  List<AdultVideo> _videos = [];
  int _totalEstimate = 0;
  int _page = 1;
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _resolvingVideo = false;
  int _requestGen = 0;

  @override
  void initState() {
    super.initState();
    ProfileService.instance.addListener(_onProfileChanged);
    _scrollCtrl.addListener(_onScroll);
    _loadFirstPage();
  }

  @override
  void dispose() {
    ProfileService.instance.removeListener(_onProfileChanged);
    _service.clearSessionCache();
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onProfileChanged() {
    if (!mounted) return;
    if (ProfileService.instance.isKidsMode) {
      Navigator.of(context).pop();
    }
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 500) {
      _loadNextPage();
    }
  }

  String get _effectiveQuery =>
      _activeSearchQuery.isNotEmpty ? _activeSearchQuery : _selectedCategory.query;

  String get _effectiveCategoryLabel =>
      _activeSearchQuery.isNotEmpty ? _activeSearchQuery : _selectedCategory.label;

  Future<void> _loadFirstPage() async {
    final gen = ++_requestGen;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _page = 1;
      _hasMore = true;
    });
    if (_scrollCtrl.hasClients) {
      _scrollCtrl.jumpTo(0);
    }

    final result = await _service.fetchCatalog(
      source: _source,
      query: _effectiveQuery,
      sort: _sort,
      page: 1,
      categoryLabel: _effectiveCategoryLabel,
    );
    if (!mounted || gen != _requestGen) return;
    setState(() {
      _videos = result.videos;
      _totalEstimate = result.totalEstimate;
      _hasMore = result.hasMore;
      _page = 2;
      _loading = false;
    });
  }

  Future<void> _loadNextPage() async {
    if (_loading || _loadingMore || !_hasMore) return;
    final gen = _requestGen;
    setState(() => _loadingMore = true);

    final result = await _service.fetchCatalog(
      source: _source,
      query: _effectiveQuery,
      sort: _sort,
      page: _page,
      categoryLabel: _effectiveCategoryLabel,
    );
    if (!mounted || gen != _requestGen) return;

    final existing = _videos.map((v) => v.uniqueKey).toSet();
    final fresh =
        result.videos.where((v) => existing.add(v.uniqueKey)).toList();

    setState(() {
      _videos = [..._videos, ...fresh];
      if (result.totalEstimate > _totalEstimate) {
        _totalEstimate = result.totalEstimate;
      }
      _hasMore = result.hasMore && fresh.isNotEmpty;
      _page++;
      _loadingMore = false;
    });
  }

  void _selectCategory(AdultCategory cat) {
    HapticFeedback.selectionClick();
    _searchCtrl.clear();
    setState(() {
      _activeSearchQuery = '';
      _selectedCategory = cat;
    });
    _loadFirstPage();
  }

  void _submitSearch(String raw) {
    final q = raw.trim();
    HapticFeedback.selectionClick();
    setState(() {
      _activeSearchQuery = q;
    });
    _loadFirstPage();
  }

  Future<void> _openVideo(AdultVideo video) async {
    if (_resolvingVideo) return;
    HapticFeedback.lightImpact();
    setState(() => _resolvingVideo = true);

    try {
      final sources = await _service.resolveStreams(video);
      if (!mounted) return;
      setState(() => _resolvingVideo = false);

      if (sources.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No se pudo conectar con este video. Intenta con otro título.',
            ),
          ),
        );
        return;
      }

      final playables = sources
          .map((s) => Playable(
                s.server.isNotEmpty ? s.server : s.quality,
                s.url,
                headers: s.headers,
                subtitles: s.subtitles,
              ))
          .toList();

      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            title: video.title,
            subtitle:
                '${video.source.label}${video.duration.isNotEmpty ? ' · ${video.duration}' : ''}',
            playables: playables,
            posterUrl: video.thumbUrl,
            isVod: true,
            isPrivate: true,
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _resolvingVideo = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Error al abrir el video. Verifica tu conexión.'),
        ),
      );
    }
  }

  Future<void> _showAllCategoriesSheet() async {
    final groups = <String, List<AdultCategory>>{};
    for (final cat in AdultCatalogService.categories) {
      groups.putIfAbsent(cat.group, () => []).add(cat);
    }

    final accent = AppColors.accentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final elevated = AppColors.elevatedSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.78,
        minChildSize: 0.45,
        maxChildSize: 0.92,
        builder: (_, sheetScroll) => Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: subtitle.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 16, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Todas las categorías',
                          style: appSectionTitleStyle(context),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${AdultCatalogService.categories.length} categorías en catálogo',
                          style: TextStyle(color: subtitle, fontSize: 12.5),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close, color: heading),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            Divider(color: AppColors.dividerFor(context), height: 1),
            Expanded(
              child: ListView(
                controller: sheetScroll,
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 28),
                children: [
                  for (final entry in groups.entries) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 10),
                      child: Text(
                        entry.key,
                        style: TextStyle(
                          color: heading,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final cat in entry.value)
                          TvFocusable(
                            borderRadius: BorderRadius.circular(
                              AppColors.pillRadiusFor(context),
                            ),
                            onTap: () {
                              Navigator.of(ctx).pop();
                              _selectCategory(cat);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: (_activeSearchQuery.isEmpty &&
                                        _selectedCategory.id == cat.id)
                                    ? accent
                                    : elevated,
                                borderRadius: BorderRadius.circular(
                                  AppColors.pillRadiusFor(context),
                                ),
                                border: Border.all(
                                  color: (_activeSearchQuery.isEmpty &&
                                          _selectedCategory.id == cat.id)
                                      ? accent
                                      : border,
                                ),
                              ),
                              child: Text(
                                cat.label,
                                style: TextStyle(
                                  color: (_activeSearchQuery.isEmpty &&
                                          _selectedCategory.id == cat.id)
                                      ? AppColors.onAccentFor(context)
                                      : heading,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showVaultOptions() async {
    final surface = AppColors.cardSurfaceFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final accent = AppColors.accentFor(context);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: subtitle.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(height: 12),
              ListTile(
                leading: Icon(Icons.pin_outlined, color: accent),
                title: Text('Cambiar PIN de acceso',
                    style: TextStyle(color: heading, fontWeight: FontWeight.w700)),
                subtitle: Text('Actualiza tu código de 4 dígitos',
                    style: TextStyle(color: subtitle, fontSize: 12)),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final ok = await PrivateVaultGate.showChangePinDialog(context);
                  if (ok && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('PIN actualizado.')),
                    );
                  }
                },
              ),
              ListTile(
                leading: Icon(Icons.cleaning_services_outlined, color: accent),
                title: Text('Limpiar caché de sesión',
                    style: TextStyle(color: heading, fontWeight: FontWeight.w700)),
                subtitle: Text('Recarga catálogo fresco desde los servidores',
                    style: TextStyle(color: subtitle, fontSize: 12)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _service.clearSessionCache();
                  _loadFirstPage();
                },
              ),
              ListTile(
                leading: const Icon(Icons.lock_outline, color: AppColors.liveRed),
                title: Text('Bloquear y salir',
                    style: TextStyle(color: heading, fontWeight: FontWeight.w700)),
                subtitle: Text('Cierra la Bóveda Privada inmediatamente',
                    style: TextStyle(color: subtitle, fontSize: 12)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  Navigator.of(context).pop();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatEstimate(int count) {
    if (count >= 1000000) {
      return '${(count / 1000000).toStringAsFixed(1)}M+ videos';
    }
    if (count >= 1000) {
      return '${(count / 1000).toStringAsFixed(0)}K+ videos';
    }
    if (count > 0) return '$count videos';
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final isTv = TvModeService.of(context);
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final elevated = AppColors.elevatedSurfaceFor(context);
    final inputSurface = AppColors.inputSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final pillRadius = AppColors.pillRadiusFor(context);
    final screenW = MediaQuery.of(context).size.width;
    final cols = isTv ? 4 : (screenW >= 780 ? 3 : 2);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          SafeArea(
            child: Column(
              children: [
                // ── Top Bar estilo nativo Inutix TV ──────────────────────────
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal - 4,
                    8,
                    appPagePaddingHorizontal - 4,
                    6,
                  ),
                  child: Row(
                    children: [
                      TvFocusable(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => Navigator.of(context).pop(),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Icon(Icons.arrow_back_rounded,
                              color: heading, size: 22),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                'Bóveda Privada',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: appTabTitleStyle(context)
                                    .copyWith(fontSize: 20),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.4),
                                ),
                              ),
                              child: Text(
                                '+18',
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      TvFocusable(
                        borderRadius: BorderRadius.circular(pillRadius),
                        onTap: _showAllCategoriesSheet,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: elevated,
                            borderRadius: BorderRadius.circular(pillRadius),
                            border: Border.all(color: border),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.grid_view_rounded,
                                  size: 15, color: accent),
                              const SizedBox(width: 5),
                              Text(
                                'Categorías',
                                style: TextStyle(
                                  color: heading,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      TvFocusable(
                        borderRadius: BorderRadius.circular(12),
                        onTap: _showVaultOptions,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: InutilIcon(
                            InutilGlyph.lock,
                            size: 19,
                            color: subtitle,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // ── Buscador nativo píldora ──────────────────────────────────
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal,
                    4,
                    appPagePaddingHorizontal,
                    8,
                  ),
                  child: TextField(
                    controller: _searchCtrl,
                    style: TextStyle(color: heading, fontSize: 14),
                    textInputAction: TextInputAction.search,
                    onSubmitted: _submitSearch,
                    decoration: InputDecoration(
                      hintText: 'Buscar videos, categorías o estrellas…',
                      hintStyle: TextStyle(color: subtitle, fontSize: 13.5),
                      prefixIcon:
                          Icon(Icons.search_rounded, color: subtitle, size: 20),
                      suffixIcon: _searchCtrl.text.isNotEmpty ||
                              _activeSearchQuery.isNotEmpty
                          ? IconButton(
                              icon: Icon(Icons.close_rounded,
                                  color: subtitle, size: 19),
                              onPressed: () {
                                _searchCtrl.clear();
                                _submitSearch('');
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: inputSurface,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(pillRadius),
                        borderSide: BorderSide(color: border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(pillRadius),
                        borderSide: BorderSide(color: border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(pillRadius),
                        borderSide: BorderSide(color: accent, width: 1.4),
                      ),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),

                // ── Fuentes + Orden ──────────────────────────────────────────
                SizedBox(
                  height: 36,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: appPagePaddingHorizontal,
                    ),
                    children: [
                      for (final s in AdultSource.values) ...[
                        _FilterPill(
                          label: s.label,
                          selected: _source == s,
                          accent: accent,
                          onAccent: onAccent,
                          elevated: elevated,
                          border: border,
                          heading: heading,
                          onTap: () {
                            if (_source == s) return;
                            setState(() => _source = s);
                            _loadFirstPage();
                          },
                        ),
                        const SizedBox(width: 6),
                      ],
                      Container(
                        width: 1,
                        margin: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 6),
                        color: AppColors.dividerFor(context),
                      ),
                      for (final o in AdultSort.values) ...[
                        _FilterPill(
                          label: o.label,
                          selected: _sort == o,
                          accent: accent,
                          onAccent: onAccent,
                          elevated: elevated,
                          border: border,
                          heading: heading,
                          outlinedSelected: true,
                          onTap: () {
                            if (_sort == o) return;
                            setState(() => _sort = o);
                            _loadFirstPage();
                          },
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),

                const SizedBox(height: 8),

                // ── Carrusel rápido de categorías ────────────────────────────
                SizedBox(
                  height: 34,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: appPagePaddingHorizontal,
                    ),
                    itemCount: 22,
                    separatorBuilder: (_, __) => const SizedBox(width: 7),
                    itemBuilder: (_, idx) {
                      if (idx == 21) {
                        return _FilterPill(
                          label: 'Ver todas (${AdultCatalogService.categories.length})',
                          selected: false,
                          accent: accent,
                          onAccent: onAccent,
                          elevated: elevated,
                          border: accent.withValues(alpha: 0.45),
                          heading: accent,
                          onTap: _showAllCategoriesSheet,
                        );
                      }
                      final cat = AdultCatalogService.categories[idx];
                      final isSelected = _activeSearchQuery.isEmpty &&
                          _selectedCategory.id == cat.id;
                      return _FilterPill(
                        label: cat.label,
                        selected: isSelected,
                        accent: accent,
                        onAccent: onAccent,
                        elevated: elevated,
                        border: border,
                        heading: heading,
                        onTap: () => _selectCategory(cat),
                      );
                    },
                  ),
                ),

                // ── Barra de estado y total de catálogo ──────────────────────
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal,
                    10,
                    appPagePaddingHorizontal,
                    6,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _activeSearchQuery.isNotEmpty
                              ? 'Resultados para «$_activeSearchQuery»'
                              : '${_selectedCategory.label} · ${_sort.label}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: heading,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      if (_totalEstimate > 0)
                        Text(
                          _formatEstimate(_totalEstimate),
                          style: TextStyle(
                            color: subtitle,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),

                // ── Grid panorámico 16:9 con scroll infinito ─────────────────
                Expanded(
                  child: _buildBody(
                    cols: cols,
                    accent: accent,
                    heading: heading,
                    subtitle: subtitle,
                    elevated: elevated,
                    border: border,
                  ),
                ),
              ],
            ),
          ),

          // ── Overlay de resolución de stream ────────────────────────────────
          if (_resolvingVideo)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.65),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 18,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.cardSurfaceFor(context),
                      borderRadius: BorderRadius.circular(
                        AppColors.cardRadiusFor(context),
                      ),
                      border: Border.all(color: border),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.6,
                            color: accent,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Conectando stream HD…',
                          style: TextStyle(
                            color: heading,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody({
    required int cols,
    required Color accent,
    required Color heading,
    required Color subtitle,
    required Color elevated,
    required Color border,
  }) {
    if (_loading && _videos.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: accent, strokeWidth: 2.6),
            const SizedBox(height: 12),
            Text(
              'Cargando catálogo…',
              style: TextStyle(color: subtitle, fontSize: 13),
            ),
          ],
        ),
      );
    }

    if (_videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.video_library_outlined,
                  size: 48, color: subtitle.withValues(alpha: 0.5)),
              const SizedBox(height: 12),
              Text(
                'No se encontraron videos en esta búsqueda.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: heading,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Prueba otra categoría, cambia de fuente o recarga.',
                textAlign: TextAlign.center,
                style: TextStyle(color: subtitle, fontSize: 12.5),
              ),
              const SizedBox(height: 16),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: AppColors.onAccentFor(context),
                ),
                onPressed: _loadFirstPage,
                child: const Text('Reintentar'),
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      color: accent,
      onRefresh: () async {
        _service.clearSessionCache();
        await _loadFirstPage();
      },
      child: GridView.builder(
        controller: _scrollCtrl,
        padding: const EdgeInsets.fromLTRB(
          appPagePaddingHorizontal,
          4,
          appPagePaddingHorizontal,
          28,
        ),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.08,
        ),
        itemCount: _videos.length + (_loadingMore ? cols : 0),
        itemBuilder: (_, idx) {
          if (idx >= _videos.length) {
            return Container(
              decoration: BoxDecoration(
                color: elevated,
                borderRadius: BorderRadius.circular(
                  AppColors.cardRadiusFor(context),
                ),
                border: Border.all(color: border),
              ),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: accent,
                  ),
                ),
              ),
            );
          }
          final v = _videos[idx];
          return _AdultVideoCard(
            video: v,
            accent: accent,
            heading: heading,
            subtitle: subtitle,
            elevated: elevated,
            border: border,
            onTap: () => _openVideo(v),
          );
        },
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  final String label;
  final bool selected;
  final bool outlinedSelected;
  final Color accent;
  final Color onAccent;
  final Color elevated;
  final Color border;
  final Color heading;
  final VoidCallback onTap;

  const _FilterPill({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onAccent,
    required this.elevated,
    required this.border,
    required this.heading,
    required this.onTap,
    this.outlinedSelected = false,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppColors.pillRadiusFor(context));
    final bg = selected
        ? (outlinedSelected ? accent.withValues(alpha: 0.16) : accent)
        : elevated;
    final fg = selected
        ? (outlinedSelected ? accent : onAccent)
        : heading;
    final bd = selected ? accent : border;

    return TvFocusable(
      borderRadius: radius,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: radius,
          border: Border.all(color: bd, width: 0.9),
        ),
        child: Center(
          child: Text(
            label,
            maxLines: 1,
            style: TextStyle(
              color: fg,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class _AdultVideoCard extends StatelessWidget {
  final AdultVideo video;
  final Color accent;
  final Color heading;
  final Color subtitle;
  final Color elevated;
  final Color border;
  final VoidCallback onTap;

  const _AdultVideoCard({
    required this.video,
    required this.accent,
    required this.heading,
    required this.subtitle,
    required this.elevated,
    required this.border,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final radius = AppColors.cardRadiusFor(context);
    final is4k = video.quality.toUpperCase().contains('4K') ||
        video.quality.toUpperCase().contains('1440');

    return TvFocusable(
      borderRadius: BorderRadius.circular(radius),
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: elevated,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: border, width: 0.8),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Miniatura 16:9 real
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  FastArtwork(
                    url: video.thumbUrl,
                    fit: BoxFit.cover,
                    placeholder: Container(
                      color: AppColors.cardSurfaceFor(context),
                      child: Center(
                        child: Icon(
                          Icons.play_circle_outline_rounded,
                          color: subtitle.withValues(alpha: 0.35),
                          size: 32,
                        ),
                      ),
                    ),
                  ),
                  // Badge calidad arriba izquierda
                  if (video.quality.isNotEmpty)
                    Positioned(
                      top: 6,
                      left: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: is4k
                              ? accent
                              : Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          video.quality,
                          style: TextStyle(
                            color: is4k
                                ? AppColors.onAccentFor(context)
                                : Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                  // Duración abajo derecha
                  if (video.duration.isNotEmpty)
                    Positioned(
                      bottom: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          video.duration,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // Título + metadata limpia
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      video.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: heading,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        height: 1.22,
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            video.viewsLabel.isNotEmpty
                                ? video.viewsLabel
                                : video.source.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: subtitle,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (video.rating.isNotEmpty && video.rating != '0.00')
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.star_rounded,
                                size: 12,
                                color: AppColors.ratingGold,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                video.rating,
                                style: TextStyle(
                                  color: subtitle,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
