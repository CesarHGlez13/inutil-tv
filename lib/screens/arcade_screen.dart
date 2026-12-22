import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/arcade_catalog_service.dart';
import '../services/arcade_multiplayer_service.dart';
import '../services/arcade_native_retro_service.dart';
import '../services/profile_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../theme/inutil_icons.dart';
import '../widgets/arcade/arcade_console_showcase.dart';
import '../widgets/arcade_detail_modal.dart';
import '../widgets/arcade_poster_card.dart';
import '../widgets/tv_focusable.dart';
import 'arcade_emulator_screen.dart';
import 'arcade_multiplayer_controller_screen.dart';
import 'arcade_qr_scanner_screen.dart';

/// Inutix Arcade — Catálogo cinematográfico de videojuegos retro alineado 1:1
/// con la estética editorial de Inicio, Películas, Series y Anime:
/// - Hero Carousel deslizable full-bleed con capturas reales, Ken Burns y botones
///   píldora (`▶ Jugar` blanco puro + `ⓘ Detalles`).
/// - Riel «Seguir jugando» panorámico estilo «Seguir viendo».
/// - Riel «Top 10 hoy en Arcade» con números editoriales gigantes.
/// - Rieles curados por consola estilo `ContentRail` con «Ver todo >».
/// - Cuadrícula editorial 2:3 (`childAspectRatio: 0.56`) y ficha full-screen
///   estilo `VodDetailModal` con «Títulos Similares».
class ArcadeScreen extends StatefulWidget {
  const ArcadeScreen({super.key});

  @override
  State<ArcadeScreen> createState() => _ArcadeScreenState();
}

class _ArcadeScreenState extends State<ArcadeScreen> {
  final _service = ArcadeCatalogService.instance;
  final _searchCtrl = TextEditingController();
  late final FocusNode _searchFocus = TvFocusable.createTextFieldFocusNode(
    controller: _searchCtrl,
    tvKeyboardTitle: 'Buscar juegos en Inutix Arcade',
    onChanged: _onSearchChanged,
  );
  final _scrollCtrl = ScrollController();

  static const _genres = [
    'Todos',
    'Español',
    'Destacados',
    'Plataformas',
    'Aventura / RPG',
    'Acción',
    'Carreras',
    'Peleas',
    'Deportes',
    'Descargados',
  ];

  String _selectedConsole = 'all';
  String _selectedGenre = 'Todos';
  String _searchQuery = '';
  int _visibleLimit = 60;
  int _lastFilteredCount = 0;

  List<ArcadeGame> get _heroGames {
    // Selección variada de consolas para el Hero deslizable
    final all = ArcadeCatalogService.featuredClassics;
    final picked = <ArcadeGame>[];
    final preferred = [
      'Dragon Ball Z: Tenkaichi Tag Team',
      'The King of Fighters ’98',
      'GTA: Liberty City Stories (Español)',
      'Marvel vs. Capcom',
      'Crash Team Racing',
      'Super Mario World',
      'New Super Mario Bros.',
      'Metal Slug',
    ];
    for (final title in preferred) {
      final match = all.where((g) => g.title == title).firstOrNull;
      if (match != null) picked.add(match);
    }
    if (picked.length < 5) {
      for (final g in all) {
        if (!picked.any((p) => p.id == g.id)) picked.add(g);
        if (picked.length >= 7) break;
      }
    }
    return picked;
  }

  List<ArcadeGame> get _top10Games =>
      ArcadeCatalogService.featuredClassics.take(10).toList();

  @override
  void initState() {
    super.initState();
    _service.addListener(_onServiceChanged);
    _scrollCtrl.addListener(_onScroll);
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    await _service.initialize();
    unawaited(_service.loadConsoleCatalog('snes'));
    unawaited(_service.loadConsoleCatalog('gba'));
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients || _visibleLimit >= _lastFilteredCount) return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 600) {
      setState(() => _visibleLimit += 60);
    }
  }

  @override
  void dispose() {
    _service.removeListener(_onServiceChanged);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _selectConsole(String consoleId) {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedConsole = consoleId;
      if (_selectedGenre == 'Multijugador' ||
          (consoleId == 'all' && _selectedGenre == 'Español')) {
        _selectedGenre = 'Todos';
      }
      _visibleLimit = 60;
    });
    if (consoleId != 'all') {
      unawaited(_service.loadConsoleCatalog(consoleId));
    }
    if (_scrollCtrl.hasClients && _scrollCtrl.offset > 220) {
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _selectSpanishSection() {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedConsole = 'all';
      _selectedGenre = 'Español';
      _visibleLimit = 60;
    });
    for (final cid in const ['snes', 'gba', 'nds', 'psp', 'gbc', 'nes']) {
      unawaited(_service.loadConsoleCatalog(cid));
    }
    if (_scrollCtrl.hasClients && _scrollCtrl.offset > 220) {
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _selectMultiplayerSection() {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedConsole = 'all';
      _selectedGenre = 'Multijugador';
      _visibleLimit = 60;
    });
    for (final cid in const ['arcade', 'n64', 'ps1', 'snes', 'md', 'nes']) {
      unawaited(_service.loadConsoleCatalog(cid));
    }
    if (_scrollCtrl.hasClients && _scrollCtrl.offset > 220) {
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _onSearchChanged(String raw) {
    final q = raw.trim();
    setState(() {
      _searchQuery = q;
      _visibleLimit = 60;
    });
    if (q.length >= 2) {
      if (_selectedConsole != 'all') {
        unawaited(_service.loadConsoleCatalog(_selectedConsole));
      } else {
        for (final c in ArcadeCatalogService.consoles) {
          unawaited(_service.loadConsoleCatalog(c.id));
        }
      }
    }
  }

  List<ArcadeGame> _computeFilteredGames() {
    if (_selectedGenre == 'Descargados') {
      return _service.downloadedGames.where(_matchesConsoleAndQuery).toList();
    }

    final out = <ArcadeGame>[];
    final seenKeys = <String>{};

    void addIfMatches(ArcadeGame g) {
      final key = '${g.consoleId}|${g.title.toLowerCase()}';
      if (seenKeys.contains(key)) return;
      if (!_matchesConsoleAndQuery(g)) return;
      if (_selectedGenre == 'Destacados' && !g.isFeatured) return;
      if (_selectedGenre == 'Multijugador' && !g.isMultiplayer) return;
      if (_selectedGenre == 'Español' && !g.isSpanish) return;
      if (_selectedGenre != 'Todos' &&
          _selectedGenre != 'Destacados' &&
          _selectedGenre != 'Multijugador' &&
          _selectedGenre != 'Español' &&
          g.genre != _selectedGenre) {
        return;
      }
      seenKeys.add(key);
      out.add(g);
    }

    for (final g in ArcadeCatalogService.featuredClassics) {
      addIfMatches(g);
    }

    if (_selectedGenre != 'Destacados') {
      final consoleIds = _selectedConsole == 'all'
          ? ArcadeCatalogService.consoles.map((c) => c.id)
          : [_selectedConsole];
      for (final cid in consoleIds) {
        for (final g in _service.cachedGamesForConsole(cid)) {
          addIfMatches(g);
        }
      }
    }

    if (_selectedGenre == 'Multijugador') {
      out.sort((a, b) {
        if (a.isFeatured != b.isFeatured) return a.isFeatured ? -1 : 1;
        if (a.maxPlayers != b.maxPlayers) {
          return b.maxPlayers.compareTo(a.maxPlayers);
        }
        return a.title.compareTo(b.title);
      });
    }

    return out;
  }

  List<ArcadeGame> _railMultiplayerGames({int limit = 16}) {
    final isKids = ProfileService.instance.isKidsMode;
    final seen = <String>{};
    final out = <ArcadeGame>[];
    for (final g in ArcadeCatalogService.featuredClassics) {
      if (!g.isMultiplayer) continue;
      if (isKids && !ArcadeCatalogService.isAllowedForKids(g)) continue;
      final key = '${g.consoleId}|${g.title.toLowerCase()}';
      if (seen.add(key)) out.add(g);
    }
    out.sort((a, b) {
      if (a.maxPlayers != b.maxPlayers) {
        return b.maxPlayers.compareTo(a.maxPlayers);
      }
      return a.title.compareTo(b.title);
    });
    if (out.length >= limit) return out.take(limit).toList();
    for (final cid in const ['n64', 'ps1', 'snes', 'md', 'nes']) {
      for (final g in _service.cachedGamesForConsole(cid)) {
        if (!g.isMultiplayer) continue;
        if (isKids && !ArcadeCatalogService.isAllowedForKids(g)) continue;
        final key = '${g.consoleId}|${g.title.toLowerCase()}';
        if (seen.add(key)) out.add(g);
        if (out.length >= limit) return out;
      }
    }
    return out;
  }

  List<ArcadeGame> _railGamesForConsoles(List<String> consoleIds,
      {int limit = 12}) {
    final isKids = ProfileService.instance.isKidsMode;
    final seen = <String>{};
    final out = <ArcadeGame>[];
    for (final g in ArcadeCatalogService.featuredClassics) {
      if (!consoleIds.contains(g.consoleId)) continue;
      if (isKids && !ArcadeCatalogService.isAllowedForKids(g)) continue;
      final key = '${g.consoleId}|${g.title.toLowerCase()}';
      if (seen.add(key)) out.add(g);
      if (out.length >= limit) return out;
    }
    for (final cid in consoleIds) {
      for (final g in _service.cachedGamesForConsole(cid)) {
        if (isKids && !ArcadeCatalogService.isAllowedForKids(g)) continue;
        final key = '${g.consoleId}|${g.title.toLowerCase()}';
        if (seen.add(key)) out.add(g);
        if (out.length >= limit) return out;
      }
    }
    return out;
  }

  bool _matchesConsoleAndQuery(ArcadeGame g) {
    if (ProfileService.instance.isKidsMode &&
        !ArcadeCatalogService.isAllowedForKids(g)) {
      return false;
    }
    if (_selectedConsole != 'all' && g.consoleId != _selectedConsole) {
      return false;
    }
    if (_searchQuery.isEmpty) return true;
    final q = _searchQuery.toLowerCase();
    final c = ArcadeCatalogService.consoleById(g.consoleId);
    return g.title.toLowerCase().contains(q) ||
        g.genre.toLowerCase().contains(q) ||
        c.shortName.toLowerCase().contains(q) ||
        c.fullName.toLowerCase().contains(q);
  }

  Future<void> _playGame(
    ArcadeGame game, {
    bool autoOpenMultiplayer = false,
  }) async {
    HapticFeedback.mediumImpact();
    var romFile = await _service.localRomFile(game);
    if (!await romFile.exists() || await romFile.length() <= 1024) {
      final downloaded = await _service.downloadRom(game);
      if (downloaded == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No se pudo descargar la ROM. Verifica tu conexión e intenta de nuevo.',
            ),
          ),
        );
        return;
      }
      romFile = downloaded;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ArcadeEmulatorScreen(
          game: game,
          romFile: romFile,
          autoOpenMultiplayer: autoOpenMultiplayer,
        ),
      ),
    );
  }

  void _showGameDetails(ArcadeGame game) {
    unawaited(
      ArcadeDetailModal.show(
        context,
        game: game,
        onPlay: _playGame,
        onPlayMultiplayer: (g) => _playGame(g, autoOpenMultiplayer: true),
        onSelectSimilar: _showGameDetails,
      ),
    );
  }

  String _formatStorage(int bytes) {
    if (bytes <= 0) return '0 MB';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).round()} KB';
  }

  @override
  Widget build(BuildContext context) {
    final isTv = TvModeService.of(context);
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final cardSurface = AppColors.cardSurfaceFor(context);
    final elevated = AppColors.elevatedSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);

    final games = _computeFilteredGames();
    _lastFilteredCount = games.length;
    final visibleGames = games.take(_visibleLimit).toList();
    final showEditorialDiscovery = _searchQuery.isEmpty &&
        _selectedConsole == 'all' &&
        _selectedGenre == 'Todos';
    final isConsoleLoading = _selectedConsole != 'all' &&
        _service.isConsoleLoading(_selectedConsole);
    final screenW = MediaQuery.of(context).size.width;
    final cols = screenW > 900 ? 6 : (screenW > 600 ? 4 : 3);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: accent,
          backgroundColor: elevated,
          onRefresh: () async {
            if (_selectedConsole != 'all') {
              await _service.loadConsoleCatalog(_selectedConsole);
            } else {
              await _service.loadConsoleCatalog('snes');
              await _service.loadConsoleCatalog('gba');
            }
          },
          child: CustomScrollView(
            controller: _scrollCtrl,
            cacheExtent: isTv ? 260 : 650,
            slivers: [
              // ── Header editorial sobrio (Inutix ARCADE) ──────────────────
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal - 6,
                    8,
                    appPagePaddingHorizontal,
                    6,
                  ),
                  child: Row(
                    children: [
                      TvFocusable(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => Navigator.of(context).pop(),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Icon(
                            Icons.arrow_back_rounded,
                            color: heading,
                            size: 22,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Row(
                          children: [
                            Text(
                              'Inutix',
                              style: appTabTitleStyle(context).copyWith(
                                fontSize: 21,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.7,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: accent,
                                borderRadius: BorderRadius.circular(7),
                              ),
                              child: Text(
                                'ARCADE',
                                style: TextStyle(
                                  color: onAccent,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.6,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Tooltip(
                        message: 'Multijugador · Unirse a partida',
                        child: TvFocusable(
                          key: const ValueKey('arcade-join-multiplayer-btn'),
                          borderRadius: BorderRadius.circular(18),
                          onTap: () => _openJoinMultiplayerSheet(context),
                          child: Container(
                            width: 34,
                            height: 34,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: cardSurface,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: accent.withValues(alpha: 0.45),
                                width: 0.85,
                              ),
                            ),
                            child: Icon(
                              Icons.groups_rounded,
                              size: 18,
                              color: accent,
                            ),
                          ),
                        ),
                      ),
                      if (_service.downloadedGames.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        TvFocusable(
                          borderRadius: BorderRadius.circular(18),
                          onTap: () => setState(() {
                            if (_selectedGenre == 'Descargados') {
                              _selectedGenre = 'Todos';
                            } else {
                              _selectedConsole = 'all';
                              _selectedGenre = 'Descargados';
                            }
                          }),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: _selectedGenre == 'Descargados'
                                  ? accent
                                  : cardSurface,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: _selectedGenre == 'Descargados'
                                    ? accent
                                    : border,
                                width: 0.8,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.download_done_rounded,
                                  size: 14,
                                  color: _selectedGenre == 'Descargados'
                                      ? onAccent
                                      : accent,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '${_service.downloadedGames.length} · ${_formatStorage(_service.totalDownloadedBytes)}',
                                  style: TextStyle(
                                    color: _selectedGenre == 'Descargados'
                                        ? onAccent
                                        : heading,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // ── Buscador sobrio idéntico a Películas / Series / Anime ────
              if (!isTv)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      appPagePaddingHorizontal,
                      4,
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
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        onChanged: _onSearchChanged,
                        textInputAction: TextInputAction.search,
                        style: TextStyle(color: heading, fontSize: 13.5),
                        decoration: InputDecoration(
                          filled: false,
                          hintText:
                              'Buscar entre +22,000 juegos (PSP, KOF, PS1, Mario…)',
                          hintStyle: TextStyle(color: subtitle, fontSize: 13),
                          prefixIcon: Padding(
                            padding: const EdgeInsets.all(12),
                            child: InutilIcon(
                              InutilGlyph.search,
                              size: 18,
                              color: subtitle,
                            ),
                          ),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: Icon(
                                    Icons.close_rounded,
                                    color: subtitle,
                                    size: 18,
                                  ),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    _onSearchChanged('');
                                  },
                                )
                              : null,
                          border: InputBorder.none,
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 11),
                        ),
                      ),
                    ),
                  ),
                ),

              // ── Chips limpios de Consolas (mismo estilo que Películas) ───
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 36,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: appPagePaddingHorizontal,
                    ),
                    children: [
                      _editorialChip(
                        context,
                        label: 'Todo',
                        selected: _selectedConsole == 'all' &&
                            _selectedGenre != 'Multijugador' &&
                            _selectedGenre != 'Español',
                        onTap: () => _selectConsole('all'),
                      ),
                      _editorialChip(
                        context,
                        label: 'Español',
                        selected: _selectedConsole == 'all' &&
                            _selectedGenre == 'Español',
                        onTap: _selectSpanishSection,
                      ),
                      _editorialChip(
                        context,
                        label: 'Multijugador',
                        selected: _selectedConsole == 'all' &&
                            _selectedGenre == 'Multijugador',
                        onTap: _selectMultiplayerSection,
                      ),
                      for (final c in ArcadeCatalogService.consoles)
                        _editorialChip(
                          context,
                          label: c.shortName,
                          selected: _selectedConsole == c.id,
                          onTap: () => _selectConsole(c.id),
                        ),
                    ],
                  ),
                ),
              ),

              // ── Descubrimiento Cinematográfico (estilo Inicio + Cine) ────
              if (showEditorialDiscovery) ...[
                // 1) Hero Carousel Full-Bleed deslizable
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 14, bottom: 8),
                    child: _ArcadeHeroCarousel(
                      games: _heroGames,
                      service: _service,
                      onPlay: _playGame,
                      onDetails: _showGameDetails,
                    ),
                  ),
                ),

                // 1b) Carrusel visual de Consolas (PSP, Maquinitas, PS1, SNES, N64, NDS…)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: ArcadeConsoleShowcase(
                      selectedConsoleId: _selectedConsole,
                      onSelectConsole: _selectConsole,
                    ),
                  ),
                ),

                // 2) Seguir jugando (estilo «Seguir viendo» con tarjetas 16:10)
                if (_service.recentGames.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _ArcadeContinuePlayingRail(
                      games: _service.recentGames,
                      service: _service,
                      onPlay: _playGame,
                      onDetails: _showGameDetails,
                    ),
                  ),

                // 2.5) Sección Multijugador (2–4J En Línea y Local Wi-Fi)
                if (_railMultiplayerGames().isNotEmpty)
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'Multijugador (2–4J)',
                      games: _railMultiplayerGames(),
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: _selectMultiplayerSection,
                    ),
                  ),

                // 3) Top 10 hoy en Arcade (estilo Netflix / Top 10 Inicio)
                SliverToBoxAdapter(
                  child: _ArcadeTop10Rail(
                    games: _top10Games,
                    onTap: _showGameDetails,
                  ),
                ),

                // 4) Rieles curados por consola estilo ContentRail
                SliverToBoxAdapter(
                  child: _ArcadeContentRail(
                    title: 'PlayStation 1 · Clásicos 32-bit',
                    games: _railGamesForConsoles(const ['ps1']),
                    service: _service,
                    onTap: _showGameDetails,
                    onMore: () => _selectConsole('ps1'),
                  ),
                ),
                SliverToBoxAdapter(
                  child: _ArcadeContentRail(
                    title: 'Imprescindibles de Super Nintendo',
                    games: _railGamesForConsoles(const ['snes']),
                    service: _service,
                    onTap: _showGameDetails,
                    onMore: () => _selectConsole('snes'),
                  ),
                ),
                SliverToBoxAdapter(
                  child: _ArcadeContentRail(
                    title: 'Clásicos de Nintendo 64',
                    games: _railGamesForConsoles(const ['n64']),
                    service: _service,
                    onTap: _showGameDetails,
                    onMore: () => _selectConsole('n64'),
                  ),
                ),
                SliverToBoxAdapter(
                  child: _ArcadeContentRail(
                    title: 'Joyas de Game Boy Advance',
                    games: _railGamesForConsoles(const ['gba']),
                    service: _service,
                    onTap: _showGameDetails,
                    onMore: () => _selectConsole('gba'),
                  ),
                ),
                SliverToBoxAdapter(
                  child: _ArcadeContentRail(
                    title: 'Sega Genesis, NES y Game Boy',
                    games:
                        _railGamesForConsoles(const ['md', 'nes', 'gbc', 'gb']),
                    service: _service,
                    onTap: _showGameDetails,
                    onMore: () => _selectConsole('md'),
                  ),
                ),

                if (_service.downloadedGames.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'Mis ROMs descargadas (Offline)',
                      games: _service.downloadedGames,
                      service: _service,
                      onTap: _showGameDetails,
                    ),
                  ),
              ],

              // ── Chips de Género (estilo Películas) ───────────────────────
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 8),
                  child: SizedBox(
                    height: 36,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: appPagePaddingHorizontal,
                      ),
                      children: [
                        for (final g in _genres)
                          _editorialChip(
                            context,
                            label: g,
                            selected: _selectedGenre == g,
                            onTap: () => setState(() {
                              _selectedGenre = g;
                              _visibleLimit = 60;
                            }),
                          ),
                      ],
                    ),
                  ),
                ),
              ),

              // ── Encabezado de Cuadrícula (idéntico a MoviesScreen) ───────
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal,
                    2,
                    appPagePaddingHorizontal,
                    8,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          _searchQuery.isNotEmpty
                              ? 'Resultados para «$_searchQuery»'
                              : (_selectedConsole == 'all'
                                  ? (_selectedGenre == 'Todos'
                                      ? 'Explorar catálogo'
                                      : _selectedGenre)
                                  : '${ArcadeCatalogService.consoleById(_selectedConsole).fullName} · $_selectedGenre'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: appListCardTitleStyle(context),
                        ),
                      ),
                      if (isConsoleLoading)
                        SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: accent,
                          ),
                        )
                      else
                        Text(
                          '${games.length} juegos',
                          style: TextStyle(
                            color: subtitle,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ),
              ),

              // ── Cuadrícula Editorial 2:3 (aspectRatio 0.56 como Cine) ────
              if (visibleGames.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.sports_esports_outlined,
                            size: 46,
                            color: subtitle.withValues(alpha: 0.45),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            isConsoleLoading
                                ? 'Indexando catálogo completo de la consola…'
                                : 'No se encontraron juegos con este filtro.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: heading,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal,
                    4,
                    appPagePaddingHorizontal,
                    72,
                  ),
                  sliver: SliverGrid(
                    delegate: SliverChildBuilderDelegate(
                      (_, idx) {
                        final g = visibleGames[idx];
                        return ArcadePosterCard(
                          key: ValueKey('grid-${g.id}'),
                          game: g,
                          downloaded: _service.isDownloaded(g),
                          downloadState: _service.downloadStateOf(g.id),
                          expandInGrid: true,
                          onTap: () => _showGameDetails(g),
                        );
                      },
                      childCount: visibleGames.length,
                    ),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      childAspectRatio: 0.56,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 14,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openJoinMultiplayerSheet(BuildContext context) async {
    if (!TvModeService.instance.isTv) {
      HapticFeedback.selectionClick();
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.elevatedSurfaceFor(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => _ArcadeJoinMultiplayerSheet(
        onExploreMultiplayer: _selectMultiplayerSection,
      ),
    );
  }

  Widget _editorialChip(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final subColor = AppColors.contentSubtitleFor(context);

    return TvFocusable(
      onTap: onTap,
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
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// Hero Carousel Full-Bleed cinematográfico para Inutix Arcade —
/// hermano gemelo de `HeroCarousel` en Inicio (mismo layout, degradado,
/// botones píldora `▶ Jugar` blanco puro + `ⓘ Detalles` e indicadores).
class _ArcadeHeroCarousel extends StatefulWidget {
  final List<ArcadeGame> games;
  final ArcadeCatalogService service;
  final Future<void> Function(ArcadeGame) onPlay;
  final void Function(ArcadeGame) onDetails;

  const _ArcadeHeroCarousel({
    required this.games,
    required this.service,
    required this.onPlay,
    required this.onDetails,
  });

  @override
  State<_ArcadeHeroCarousel> createState() => _ArcadeHeroCarouselState();
}

class _ArcadeHeroCarouselState extends State<_ArcadeHeroCarousel>
    with SingleTickerProviderStateMixin {
  static const _autoMs = 8000;
  late final PageController _pageCtrl;
  late final AnimationController _kenBurns;
  Timer? _autoTimer;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _pageCtrl = PageController();
    _kenBurns = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: _autoMs),
    );
    _startAutoAdvance();
  }

  void _startAutoAdvance() {
    _autoTimer?.cancel();
    if (widget.games.length <= 1) return;
    _kenBurns.forward(from: 0);
    _autoTimer = Timer.periodic(const Duration(milliseconds: _autoMs), (_) {
      if (!mounted || !_pageCtrl.hasClients) return;
      final next = (_index + 1) % widget.games.length;
      _pageCtrl.animateToPage(
        next,
        duration: const Duration(milliseconds: 480),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _kenBurns.dispose();
    _pageCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.games.isEmpty) return const SizedBox.shrink();
    final isTv = TvModeService.of(context);
    final accent = AppColors.accentFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final heroH = isTv ? 348.0 : 284.0;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: appPagePaddingHorizontal,
          ),
          child: Container(
            height: heroH,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.12),
                width: 0.8,
              ),
              boxShadow: isTv
                  ? null
                  : [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.42),
                        blurRadius: 20,
                        offset: const Offset(0, 8),
                      ),
                    ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              children: [
                PageView.builder(
                  controller: _pageCtrl,
                  itemCount: widget.games.length,
                  onPageChanged: (i) {
                    setState(() => _index = i);
                    _kenBurns.forward(from: 0);
                  },
                  itemBuilder: (context, i) {
                    final game = widget.games[i];
                    final console =
                        ArcadeCatalogService.consoleById(game.consoleId);
                    final consoleColor = Color(console.accentHex);
                    final dl = widget.service.downloadStateOf(game.id);
                    final downloaded = widget.service.isDownloaded(game);

                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        // Fondo cinematográfico a sangre completa con Ken Burns suave
                        AnimatedBuilder(
                          animation: _kenBurns,
                          builder: (_, child) => Transform.scale(
                            scale: 1.0 + (_kenBurns.value * 0.06),
                            child: child,
                          ),
                          child: ArcadeBoxartCanvas(
                            game: game,
                            consoleColor: consoleColor,
                            consoleShort: console.shortName,
                            preferBackdrop: true,
                          ),
                        ),

                        // Doble viñeta Carbon cinematográfica (igual a HeroCarousel)
                        const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Color(0x38000000),
                                Color(0x18000000),
                                Color(0xC807080C),
                                Color(0xF507080C),
                              ],
                              stops: [0.0, 0.28, 0.68, 1.0],
                            ),
                          ),
                        ),

                        // Contenido editorial sobre el degradado inferior
                        Positioned(
                          left: 18,
                          right: 18,
                          bottom: 18,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.white.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: Colors.white
                                            .withValues(alpha: 0.2),
                                        width: 0.7,
                                      ),
                                    ),
                                    child: Text(
                                      console.fullName.toUpperCase(),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.7,
                                      ),
                                    ),
                                  ),
                                  if (game.year.isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    Text(
                                      '${game.year} · ${game.genre}',
                                      style: TextStyle(
                                        color:
                                            Colors.white.withValues(alpha: 0.76),
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                game.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 23,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.6,
                                  height: 1.12,
                                ),
                              ),
                              if (game.description.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(
                                  game.description,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.74),
                                    fontSize: 12.5,
                                    height: 1.32,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  // Botón blanco puro idéntico a "▶ Reproducir" en Inicio
                                  TvFocusable(
                                    borderRadius: BorderRadius.circular(24),
                                    onTap: dl.isDownloading
                                        ? null
                                        : () => widget.onPlay(game),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 18,
                                        vertical: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color:
                                            AppColors.playbackPrimaryBackground,
                                        borderRadius: BorderRadius.circular(24),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(
                                            Icons.play_arrow_rounded,
                                            color: AppColors
                                                .playbackPrimaryForeground,
                                            size: 20,
                                          ),
                                          const SizedBox(width: 5),
                                          Text(
                                            dl.isDownloading
                                                ? '${(dl.progress * 100).round()}%'
                                                : 'Jugar',
                                            style: const TextStyle(
                                              color: AppColors
                                                  .playbackPrimaryForeground,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  // Botón Detalles en vidrio oscuro translúcido
                                  TvFocusable(
                                    borderRadius: BorderRadius.circular(24),
                                    onTap: () => widget.onDetails(game),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.white
                                            .withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(24),
                                        border: Border.all(
                                          color: Colors.white
                                              .withValues(alpha: 0.2),
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            downloaded
                                                ? Icons.download_done_rounded
                                                : Icons.info_outline_rounded,
                                            color: Colors.white,
                                            size: 16,
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            downloaded
                                                ? 'Offline'
                                                : 'Detalles',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 13,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),

                // Barra de progreso fina al pie (idéntica a HeroCarousel)
                if (widget.games.length > 1)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 2,
                    child: ColoredBox(
                      color: Colors.white.withValues(alpha: 0.08),
                      child: AnimatedBuilder(
                        animation: _kenBurns,
                        builder: (_, __) => Align(
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: _kenBurns.value,
                            child: ColoredBox(
                              color: accent.withValues(alpha: 0.85),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),

        // Indicadores de diapositiva animados debajo del Hero (— • • • •)
        if (widget.games.length > 1) ...[
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(widget.games.length, (i) {
              final active = i == _index;
              return AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: active ? 20 : 6,
                height: 5,
                decoration: BoxDecoration(
                  color: active
                      ? AppColors.contentHeadingFor(context)
                      : subColor.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(4),
                ),
              );
            }),
          ),
        ],
      ],
    );
  }
}

/// Riel «Seguir jugando» panorámico (222×136) idéntico a `ContinueWatchingRail`
/// en Inicio: captura panorámica del juego + botón Play circular blanco al centro.
class _ArcadeContinuePlayingRail extends StatelessWidget {
  final List<ArcadeGame> games;
  final ArcadeCatalogService service;
  final Future<void> Function(ArcadeGame) onPlay;
  final void Function(ArcadeGame) onDetails;

  const _ArcadeContinuePlayingRail({
    required this.games,
    required this.service,
    required this.onPlay,
    required this.onDetails,
  });

  @override
  Widget build(BuildContext context) {
    final border = AppColors.cardBorderFor(context);
    final elevated = AppColors.elevatedSurfaceFor(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            appPagePaddingHorizontal,
            12,
            appPagePaddingHorizontal,
            appSectionTitleGap,
          ),
          child: Text('Seguir jugando', style: appSectionTitleStyle(context)),
        ),
        SizedBox(
          height: 152,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: appPagePaddingHorizontal,
              vertical: 6,
            ),
            itemCount: games.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (_, i) {
              final g = games[i];
              final console = ArcadeCatalogService.consoleById(g.consoleId);
              final consoleColor = Color(console.accentHex);
              final downloaded = service.isDownloaded(g);

              return TvFocusable(
                onTap: () => onPlay(g),
                onLongPress: () => onDetails(g),
                borderRadius: BorderRadius.circular(14),
                focusScale: 1.04,
                child: Container(
                  width: 222,
                  decoration: BoxDecoration(
                    color: elevated,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: border, width: 0.8),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ArcadeBoxartCanvas(
                        game: g,
                        consoleColor: consoleColor,
                        consoleShort: console.shortName,
                        preferBackdrop: true,
                      ),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color(0x28000000),
                              Color(0x18000000),
                              Color(0xD8000000),
                            ],
                          ),
                        ),
                      ),
                      // Botón circular Play blanco idéntico a ContinueWatchingRail
                      Center(
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.92),
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.45),
                                blurRadius: 12,
                              ),
                            ],
                          ),
                          child: const Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.black,
                            size: 26,
                          ),
                        ),
                      ),
                      Positioned(
                        left: 11,
                        right: 11,
                        bottom: 10,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${console.shortName}${downloaded ? ' · Listo offline' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              g.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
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
      ],
    );
  }
}

/// Riel «Top 10 hoy en Arcade» con números editoriales gigantes —
/// idéntico al Top 10 de Inicio (`home_tab.dart`).
class _ArcadeTop10Rail extends StatelessWidget {
  final List<ArcadeGame> games;
  final void Function(ArcadeGame) onTap;

  const _ArcadeTop10Rail({
    required this.games,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (games.isEmpty) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final heading = AppColors.contentHeadingFor(context);
    const cardW = 104.0;
    const cardH = 152.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            appPagePaddingHorizontal,
            12,
            appPagePaddingHorizontal,
            8,
          ),
          child: Text(
            'Top 10 hoy en Arcade',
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
            itemCount: games.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, idx) {
              final g = games[idx];
              final rank = idx + 1;
              final console = ArcadeCatalogService.consoleById(g.consoleId);
              final consoleColor = Color(console.accentHex);

              return TvFocusable(
                key: ValueKey('arcade-top10-$rank'),
                onTap: () => onTap(g),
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
                                child: ArcadeBoxartCanvas(
                                  game: g,
                                  consoleColor: consoleColor,
                                  consoleShort: console.shortName,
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
                          g.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: heading,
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

/// Riel horizontal editorial de juegos estilo `ContentRail` (pósters 128×188 +
/// encabezado limpio y botón opcional «Ver todo >»).
class _ArcadeContentRail extends StatelessWidget {
  final String title;
  final List<ArcadeGame> games;
  final ArcadeCatalogService service;
  final void Function(ArcadeGame) onTap;
  final VoidCallback? onMore;

  const _ArcadeContentRail({
    required this.title,
    required this.games,
    required this.service,
    required this.onTap,
    this.onMore,
  });

  @override
  Widget build(BuildContext context) {
    if (games.isEmpty) return const SizedBox.shrink();
    final subColor = AppColors.contentSubtitleFor(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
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
              if (onMore != null)
                TextButton(
                  onPressed: onMore,
                  style: TextButton.styleFrom(
                    foregroundColor: subColor,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Ver todo',
                        style: TextStyle(
                          color: subColor,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 17,
                        color: subColor,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        SizedBox(
          height: 252,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            cacheExtent: TvModeService.instance.isTv ? 360 : 640,
            addAutomaticKeepAlives: false,
            padding: const EdgeInsets.symmetric(
              horizontal: appPagePaddingHorizontal,
              vertical: 8,
            ),
            itemCount: games.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (_, i) {
              final g = games[i];
              return ArcadePosterCard(
                key: ValueKey('rail-$title-${g.id}'),
                game: g,
                downloaded: service.isDownloaded(g),
                downloadState: service.downloadStateOf(g.id),
                width: 128,
                height: 188,
                onTap: () => onTap(g),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ArcadeJoinMultiplayerSheet extends StatefulWidget {
  final VoidCallback? onExploreMultiplayer;

  const _ArcadeJoinMultiplayerSheet({this.onExploreMultiplayer});

  @override
  State<_ArcadeJoinMultiplayerSheet> createState() =>
      _ArcadeJoinMultiplayerSheetState();
}

class _ArcadeJoinMultiplayerSheetState
    extends State<_ArcadeJoinMultiplayerSheet> {
  final _discovery = ArcadeLanDiscovery();
  final _codeCtrl = TextEditingController();
  bool _connecting = false;
  bool _joinAsSpectator = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _discovery.addListener(_onChanged);
    unawaited(_discovery.start());
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _discovery.removeListener(_onChanged);
    _discovery.stop();
    _discovery.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanQrAndJoin() async {
    if (_connecting) return;
    HapticFeedback.selectionClick();
    final scanned = await Navigator.of(context).push<ArcadeLanRoom>(
      MaterialPageRoute<ArcadeLanRoom>(
        builder: (_) => const ArcadeQrScannerScreen(),
      ),
    );
    if (scanned == null || !mounted) return;
    if (scanned.host == 'online') {
      setState(() {
        _error = null;
        _codeCtrl.text = scanned.code;
      });
      await _joinOnline();
      return;
    }
    await _joinRoom(
      host: scanned.host,
      port: scanned.port,
      code: scanned.code,
    );
  }

  Future<void> _joinOnline() async {
    if (_connecting) return;
    final raw = _codeCtrl.text.trim();
    final qrRoom = ArcadeLanRoom.tryParseQrPayload(raw);
    if (qrRoom != null && qrRoom.host != 'online') {
      await _joinRoom(
        host: qrRoom.host,
        port: qrRoom.port,
        code: qrRoom.code,
      );
      return;
    }
    final code = (qrRoom != null ? qrRoom.code : raw).trim().toUpperCase();
    // Si coincide con una sala local ya detectada en el Wi-Fi, entra directo por LAN
    final lanMatch = _discovery.rooms
        .where((r) => r.code.toUpperCase() == code)
        .firstOrNull;
    if (lanMatch != null) {
      await _joinRoom(
        host: lanMatch.host,
        port: lanMatch.port,
        code: lanMatch.code,
      );
      return;
    }
    if (code.length < 4) {
      setState(() => _error = 'Escribe el código de sala (6 letras)');
      return;
    }
    setState(() {
      _connecting = true;
      _error = null;
    });
    final client = ArcadeMultiplayerClient();
    final playerName = ProfileService.instance.activeProfile.name;
    final ok = await client.connectOnline(
      code: code,
      playerName: playerName,
      autoMirror: true,
      spectator: _joinAsSpectator,
    );
    if (!mounted) {
      client.dispose();
      return;
    }
    if (!ok) {
      final msg = client.disconnectReason ?? 'No se pudo unir a la sala';
      client.dispose();
      setState(() {
        _connecting = false;
        _error = msg;
      });
      return;
    }
    await _openJoinedSession(client);
  }

  Future<void> _openJoinedSession(ArcadeMultiplayerClient client) async {
    // ── LIGA 2 (GGPO Rollback Nativo C++): si la sala soporta rollback y el
    // invitado no es espectador, obtenemos/usamos la ROM local y ejecutamos
    // ambos equipos en C++ nativo a 60 FPS (cero video, ~2.8 KB/s, 0 lag).
    if (!client.isSpectator &&
        client.supportsGgpoRollback &&
        await ArcadeNativeRetroService.isCoreSupported(client.consoleId)) {
      final game = ArcadeGame(
        id: client.gameId.isNotEmpty
            ? client.gameId
            : '${client.consoleId}_${client.fileName.hashCode}',
        title: client.gameTitle.isNotEmpty ? client.gameTitle : 'Partida GGPO',
        consoleId: client.consoleId,
        fileName: client.fileName,
        archiveId: client.archiveId,
        sizeBytes: 0,
        boxartUrl: '',
        genre: 'Multijugador',
        maxPlayers: 4,
      );
      var romFile = await ArcadeCatalogService.instance.localRomFile(game);
      if (!await romFile.exists()) {
        if (mounted) {
          setState(() {
            _error = 'Preparando el juego para unirte…';
          });
        }
        final downloaded = await ArcadeCatalogService.instance.downloadRom(game);
        if (downloaded != null && await downloaded.exists()) {
          romFile = downloaded;
        }
      }
      if (!mounted) {
        client.dispose();
        return;
      }
      if (await romFile.exists()) {
        client.setMirrorEnabled(false);
        final nav = Navigator.of(context);
        nav.pop();
        unawaited(
          nav.push(
            MaterialPageRoute<void>(
              builder: (_) => ArcadeEmulatorScreen(
                game: game,
                romFile: romFile,
                rollbackClient: client,
              ),
            ),
          ),
        );
        return;
      }
    }

    if (!mounted) {
      client.dispose();
      return;
    }
    final nav = Navigator.of(context);
    nav.pop();
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => ArcadeMultiplayerControllerScreen(client: client),
        ),
      ),
    );
  }

  Future<void> _joinRoom({
    required String host,
    required int port,
    required String code,
  }) async {
    if (_connecting) return;
    setState(() {
      _connecting = true;
      _error = null;
    });
    final client = ArcadeMultiplayerClient();
    final playerName = ProfileService.instance.activeProfile.name;
    final ok = await client.connect(
      host: host,
      port: port,
      code: code,
      playerName: playerName,
    );
    if (!mounted) {
      client.dispose();
      return;
    }
    if (!ok) {
      final msg = client.disconnectReason ?? 'No se pudo unir a la sala';
      client.dispose();
      setState(() {
        _connecting = false;
        _error = msg;
      });
      return;
    }
    await _openJoinedSession(client);
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final cardBg = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final rooms = _discovery.rooms;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Icon(Icons.groups_rounded, color: accent, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Unirse a partida (Jugador 2–4)',
                          style: TextStyle(
                            color: heading,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Escanea el QR o escribe el código — funciona por Internet o en tu casa',
                          style: TextStyle(color: sub, fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // 1) Acción principal móvil: Escanear QR (detecta En Línea y Wi-Fi solo)
              if (!TvModeService.of(context)) ...[
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const ValueKey('arcade-scan-qr-btn'),
                    onPressed: _connecting ? null : _scanQrAndJoin,
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: onAccent,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 20),
                    label: const Text(
                      'Escanear código QR',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],

              // 2) Código único de sala
              Text(
                'O ingresa el código de sala',
                style: TextStyle(
                  color: heading,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _codeCtrl,
                      textCapitalization: TextCapitalization.characters,
                      textAlign: TextAlign.center,
                      maxLength: 6,
                      onSubmitted: (_) {
                        if (!_connecting) unawaited(_joinOnline());
                      },
                      style: TextStyle(
                        color: heading,
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 5,
                      ),
                      decoration: InputDecoration(
                        counterText: '',
                        hintText: 'K7M4P2',
                        hintStyle: TextStyle(
                          color: sub.withValues(alpha: 0.45),
                          fontSize: 20,
                          letterSpacing: 5,
                        ),
                        filled: true,
                        fillColor: AppColors.inputSurfaceFor(context),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: border),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: _connecting ? null : _joinOnline,
                    style: FilledButton.styleFrom(
                      backgroundColor: TvModeService.of(context)
                          ? accent
                          : cardBg,
                      foregroundColor: TvModeService.of(context)
                          ? onAccent
                          : heading,
                      side: TvModeService.of(context)
                          ? null
                          : BorderSide(color: accent.withValues(alpha: 0.55)),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 15,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: _connecting
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: accent,
                            ),
                          )
                        : const Text(
                            'Unirse',
                            style: TextStyle(fontWeight: FontWeight.w800),
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: FilterChip(
                  selected: _joinAsSpectator,
                  avatar: Icon(
                    _joinAsSpectator
                        ? Icons.visibility_rounded
                        : Icons.sports_esports_rounded,
                    size: 16,
                    color: _joinAsSpectator ? accent : sub,
                  ),
                  label: Text(
                    _joinAsSpectator
                        ? 'Entrar como Espectador (solo ver partida)'
                        : 'Entrar como Jugador (toca para modo Espectador)',
                    style: TextStyle(
                      color: _joinAsSpectator ? heading : sub,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  selectedColor: accent.withValues(alpha: 0.18),
                  backgroundColor: cardBg,
                  side: BorderSide(
                    color: _joinAsSpectator
                        ? accent.withValues(alpha: 0.65)
                        : border,
                  ),
                  onSelected: (v) {
                    HapticFeedback.selectionClick();
                    setState(() => _joinAsSpectator = v);
                  },
                ),
              ),

              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: const TextStyle(
                    color: AppColors.liveRed,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],

              // 3) Salas detectadas automáticamente en tu Wi-Fi (solo si hay activas)
              if (rooms.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  'En tu Wi-Fi ahora (${rooms.length})',
                  style: TextStyle(
                    color: heading,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                for (final r in rooms)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: cardBg,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: accent.withValues(alpha: 0.4)),
                      ),
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor: accent.withValues(alpha: 0.18),
                          child: Icon(Icons.sports_esports_rounded,
                              color: accent, size: 19),
                        ),
                        title: Text(
                          r.gameTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: heading,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        subtitle: Text(
                          '${r.consoleName} · ${r.hostName} · ${r.playersCount}/${r.maxPlayers}J',
                          style: TextStyle(color: sub, fontSize: 11.5),
                        ),
                        trailing: FilledButton(
                          onPressed: (_connecting || r.isFull)
                              ? null
                              : () => _joinRoom(
                                    host: r.host,
                                    port: r.port,
                                    code: r.code,
                                  ),
                          style: FilledButton.styleFrom(
                            backgroundColor: accent,
                            foregroundColor: onAccent,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                          ),
                          child: Text(r.isFull ? 'Llena' : 'Unirse'),
                        ),
                      ),
                    ),
                  ),
              ],

              if (widget.onExploreMultiplayer != null) ...[
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onExploreMultiplayer!();
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: heading,
                      side: BorderSide(color: border),
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: Icon(
                      Icons.sports_esports_rounded,
                      size: 17,
                      color: accent,
                    ),
                    label: const Text(
                      'Ver juegos compatibles Multijugador (2–4J)',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
