import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/arcade_catalog_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../widgets/fast_artwork.dart';
import '../widgets/tv_focusable.dart';
import 'arcade_emulator_screen.dart';

/// Inutix Arcade — Catálogo cinematográfico de videojuegos retro para emulación.
///
/// - 7 consolas clásicas (SNES, GBA, N64, NES, Genesis, GBC, GB) con más de
///   17,500 ROMs reales descargables con 1 toque desde Archive.org.
/// - Carátulas oficiales HD (Libretro Thumbnails) y tarjetas editoriales de
///   respaldo cuando una ROM rara no tiene boxart.
/// - Descarga con progreso real, juego offline, «Seguir jugando» y Save States.
/// - Diseño 100% integrado al tema activo de Inutix TV (móvil y Smart TV).
class ArcadeScreen extends StatefulWidget {
  const ArcadeScreen({super.key});

  @override
  State<ArcadeScreen> createState() => _ArcadeScreenState();
}

class _ArcadeScreenState extends State<ArcadeScreen> {
  final _service = ArcadeCatalogService.instance;
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  static const _genres = [
    'Todos',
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
  int _heroIndex = 0;
  int _visibleLimit = 60;
  Timer? _heroTimer;

  List<ArcadeGame> get _heroGames =>
      ArcadeCatalogService.featuredClassics.take(7).toList();

  @override
  void initState() {
    super.initState();
    _service.addListener(_onServiceChanged);
    _scrollCtrl.addListener(_onScroll);
    unawaited(_bootstrap());
    _heroTimer = Timer.periodic(const Duration(seconds: 7), (_) {
      if (!mounted) return;
      setState(() => _heroIndex = (_heroIndex + 1) % _heroGames.length);
    });
  }

  Future<void> _bootstrap() async {
    await _service.initialize();
    // Precarga en segundo plano SNES y GBA para búsqueda instantánea.
    unawaited(_service.loadConsoleCatalog('snes'));
    unawaited(_service.loadConsoleCatalog('gba'));
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 600) {
      setState(() => _visibleLimit += 60);
    }
  }

  @override
  void dispose() {
    _heroTimer?.cancel();
    _service.removeListener(_onServiceChanged);
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _selectConsole(String consoleId) {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedConsole = consoleId;
      _visibleLimit = 60;
    });
    if (consoleId != 'all') {
      unawaited(_service.loadConsoleCatalog(consoleId));
    }
  }

  void _onSearchChanged(String raw) {
    final q = raw.trim();
    setState(() {
      _searchQuery = q;
      _visibleLimit = 60;
    });
    if (q.length >= 2) {
      // Asegura índices cargados para buscar sobre miles de ROMs reales.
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

    // Construimos el pool combinando los clásicos destacados primero + el índice
    // completo de la(s) consola(s) seleccionada(s) sin duplicar por título.
    final out = <ArcadeGame>[];
    final seenKeys = <String>{};

    void addIfMatches(ArcadeGame g) {
      final key = '${g.consoleId}|${g.title.toLowerCase()}';
      if (seenKeys.contains(key)) return;
      if (!_matchesConsoleAndQuery(g)) return;
      if (_selectedGenre == 'Destacados' && !g.isFeatured) return;
      if (_selectedGenre != 'Todos' &&
          _selectedGenre != 'Destacados' &&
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

    return out;
  }

  bool _matchesConsoleAndQuery(ArcadeGame g) {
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

  Future<void> _playGame(ArcadeGame game) async {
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
        builder: (_) => ArcadeEmulatorScreen(game: game, romFile: romFile),
      ),
    );
  }

  Future<void> _showGameDetails(ArcadeGame game) async {
    final console = ArcadeCatalogService.consoleById(game.consoleId);
    final hasSave = await _service.hasSaveState(game.id);
    if (!mounted) return;

    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final elevated = AppColors.elevatedSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final consoleColor = Color(console.accentHex);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => ListenableBuilder(
        listenable: _service,
        builder: (_, __) {
          final downloaded = _service.isDownloaded(game);
          final dl = _service.downloadStateOf(game.id);
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: subtitle.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Carátula HD
                      Container(
                        width: 112,
                        height: 112,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          color: elevated,
                          border: Border.all(color: border),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: _GameBoxart(
                          game: game,
                          consoleColor: consoleColor,
                          consoleShort: console.shortName,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                _MiniBadge(
                                  label: console.fullName,
                                  bg: consoleColor.withValues(alpha: 0.18),
                                  fg: consoleColor,
                                ),
                                if (game.year.isNotEmpty)
                                  _MiniBadge(
                                    label: game.year,
                                    bg: elevated,
                                    fg: subtitle,
                                  ),
                                if (game.sizeLabel.isNotEmpty)
                                  _MiniBadge(
                                    label: game.sizeLabel,
                                    bg: elevated,
                                    fg: subtitle,
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              game.title,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: heading,
                                fontSize: 17,
                                fontWeight: FontWeight.w900,
                                height: 1.2,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${game.genre} · Región ${game.region}'
                              '${downloaded ? ' · ✓ Listo offline' : ''}'
                              '${hasSave ? ' · Partida guardada' : ''}',
                              style: TextStyle(
                                color: subtitle,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (game.description.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      game.description,
                      style: TextStyle(
                        color: subtitle,
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                  ],
                  if (dl.isDownloading) ...[
                    const SizedBox(height: 14),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: dl.progress,
                        minHeight: 6,
                        backgroundColor: elevated,
                        color: accent,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Descargando ROM ${(dl.progress * 100).round()}%…',
                      style: TextStyle(
                        color: accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                  if (dl.error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      dl.error!,
                      style: const TextStyle(
                        color: AppColors.liveRed,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: TvFocusable(
                          borderRadius: BorderRadius.circular(14),
                          onTap: dl.isDownloading
                              ? null
                              : () {
                                  Navigator.of(ctx).pop();
                                  _playGame(game);
                                },
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            decoration: BoxDecoration(
                              color: accent,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.play_arrow_rounded,
                                  color: onAccent,
                                  size: 20,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  downloaded
                                      ? 'Jugar ahora'
                                      : 'Descargar y jugar',
                                  style: TextStyle(
                                    color: onAccent,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      TvFocusable(
                        borderRadius: BorderRadius.circular(14),
                        onTap: dl.isDownloading
                            ? null
                            : () async {
                                if (downloaded) {
                                  await _service.deleteRom(game);
                                } else {
                                  await _service.downloadRom(game);
                                }
                              },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 13,
                          ),
                          decoration: BoxDecoration(
                            color: elevated,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: border),
                          ),
                          child: Icon(
                            downloaded
                                ? Icons.delete_outline_rounded
                                : Icons.download_rounded,
                            color: downloaded ? AppColors.liveRed : heading,
                            size: 20,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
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
    final elevated = AppColors.elevatedSurfaceFor(context);
    final inputSurface = AppColors.inputSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final pillRadius = AppColors.pillRadiusFor(context);

    final games = _computeFilteredGames();
    final visibleGames = games.take(_visibleLimit).toList();
    final hero = _heroGames[_heroIndex % _heroGames.length];
    final showHeroAndRails = _searchQuery.isEmpty &&
        _selectedConsole == 'all' &&
        _selectedGenre == 'Todos';
    final isConsoleLoading = _selectedConsole != 'all' &&
        _service.isConsoleLoading(_selectedConsole);
    final screenW = MediaQuery.of(context).size.width;
    final cols = isTv ? 5 : (screenW >= 780 ? 4 : 3);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: CustomScrollView(
          controller: _scrollCtrl,
          slivers: [
            // ── Header Inutix Arcade ───────────────────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal - 4,
                  8,
                  appPagePaddingHorizontal,
                  8,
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
                    if (_service.downloadedGames.isNotEmpty)
                      TvFocusable(
                        borderRadius: BorderRadius.circular(pillRadius),
                        onTap: () => setState(() {
                          _selectedGenre = _selectedGenre == 'Descargados'
                              ? 'Todos'
                              : 'Descargados';
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: _selectedGenre == 'Descargados'
                                ? accent
                                : elevated,
                            borderRadius: BorderRadius.circular(pillRadius),
                            border: Border.all(
                              color: _selectedGenre == 'Descargados'
                                  ? accent
                                  : border,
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
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),

            // ── Buscador global sobre las 7 consolas ───────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  2,
                  appPagePaddingHorizontal,
                  10,
                ),
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: _onSearchChanged,
                  style: TextStyle(color: heading, fontSize: 14),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Buscar entre +17,500 juegos (Mario, Zelda, Pokémon…)',
                    hintStyle: TextStyle(color: subtitle, fontSize: 13),
                    prefixIcon: Icon(Icons.search_rounded,
                        color: subtitle, size: 20),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: Icon(Icons.close_rounded,
                                color: subtitle, size: 19),
                            onPressed: () {
                              _searchCtrl.clear();
                              _onSearchChanged('');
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
                ),
              ),
            ),

            // ── Selector de Consolas ───────────────────────────────────────
            SliverToBoxAdapter(
              child: SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: appPagePaddingHorizontal,
                  ),
                  children: [
                    _ConsolePill(
                      label: 'Todas las consolas',
                      selected: _selectedConsole == 'all',
                      dotColor: accent,
                      accent: accent,
                      onAccent: onAccent,
                      elevated: elevated,
                      border: border,
                      heading: heading,
                      onTap: () => _selectConsole('all'),
                    ),
                    const SizedBox(width: 7),
                    for (final c in ArcadeCatalogService.consoles) ...[
                      _ConsolePill(
                        label: c.shortName,
                        selected: _selectedConsole == c.id,
                        dotColor: Color(c.accentHex),
                        accent: accent,
                        onAccent: onAccent,
                        elevated: elevated,
                        border: border,
                        heading: heading,
                        onTap: () => _selectConsole(c.id),
                      ),
                      const SizedBox(width: 7),
                    ],
                  ],
                ),
              ),
            ),

            // ── Hero Cinematográfico ───────────────────────────────────────
            if (showHeroAndRails)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal,
                    14,
                    appPagePaddingHorizontal,
                    6,
                  ),
                  child: _ArcadeHeroCard(
                    game: hero,
                    isDownloaded: _service.isDownloaded(hero),
                    downloadState: _service.downloadStateOf(hero.id),
                    accent: accent,
                    onAccent: onAccent,
                    onPlay: () => _playGame(hero),
                    onDetails: () => _showGameDetails(hero),
                  ),
                ),
              ),

            // ── Rail «Seguir jugando» ──────────────────────────────────────
            if (showHeroAndRails && _service.recentGames.isNotEmpty)
              SliverToBoxAdapter(
                child: _ArcadeHorizontalRail(
                  title: 'Seguir jugando',
                  games: _service.recentGames,
                  service: _service,
                  accent: accent,
                  heading: heading,
                  subtitle: subtitle,
                  elevated: elevated,
                  border: border,
                  onTap: _showGameDetails,
                ),
              ),

            // ── Rail «Mis ROMs offline» ────────────────────────────────────
            if (showHeroAndRails && _service.downloadedGames.isNotEmpty)
              SliverToBoxAdapter(
                child: _ArcadeHorizontalRail(
                  title: 'Mis ROMs descargadas (Offline)',
                  games: _service.downloadedGames,
                  service: _service,
                  accent: accent,
                  heading: heading,
                  subtitle: subtitle,
                  elevated: elevated,
                  border: border,
                  onTap: _showGameDetails,
                ),
              ),

            // ── Chips de Género ────────────────────────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 6),
                child: SizedBox(
                  height: 34,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: appPagePaddingHorizontal,
                    ),
                    itemCount: _genres.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 7),
                    itemBuilder: (_, i) {
                      final g = _genres[i];
                      final sel = _selectedGenre == g;
                      return TvFocusable(
                        borderRadius: BorderRadius.circular(pillRadius),
                        onTap: () => setState(() {
                          _selectedGenre = g;
                          _visibleLimit = 60;
                        }),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: sel
                                ? accent.withValues(alpha: 0.16)
                                : elevated,
                            borderRadius: BorderRadius.circular(pillRadius),
                            border: Border.all(
                              color: sel ? accent : border,
                              width: 0.9,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              g,
                              style: TextStyle(
                                color: sel ? accent : heading,
                                fontSize: 12,
                                fontWeight:
                                    sel ? FontWeight.w800 : FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),

            // ── Encabezado de sección + conteo real ────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  8,
                  appPagePaddingHorizontal,
                  8,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _searchQuery.isNotEmpty
                            ? 'Resultados para «$_searchQuery»'
                            : (_selectedConsole == 'all'
                                ? 'Catálogo Arcade · $_selectedGenre'
                                : '${ArcadeCatalogService.consoleById(_selectedConsole).fullName} · $_selectedGenre'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: appSectionTitleStyle(context)
                            .copyWith(fontSize: 16),
                      ),
                    ),
                    if (isConsoleLoading)
                      SizedBox(
                        width: 16,
                        height: 16,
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
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
            ),

            // ── Grid de Juegos con carátula HD + descarga directa ──────────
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
                  2,
                  appPagePaddingHorizontal,
                  36,
                ),
                sliver: SliverGrid(
                  delegate: SliverChildBuilderDelegate(
                    (_, idx) {
                      final g = visibleGames[idx];
                      return _ArcadeGameTile(
                        game: g,
                        downloaded: _service.isDownloaded(g),
                        downloadState: _service.downloadStateOf(g.id),
                        accent: accent,
                        heading: heading,
                        subtitle: subtitle,
                        elevated: elevated,
                        border: border,
                        onTap: () => _showGameDetails(g),
                      );
                    },
                    childCount: visibleGames.length,
                  ),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.72,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ArcadeHeroCard extends StatelessWidget {
  final ArcadeGame game;
  final bool isDownloaded;
  final ArcadeDownloadState downloadState;
  final Color accent;
  final Color onAccent;
  final VoidCallback onPlay;
  final VoidCallback onDetails;

  const _ArcadeHeroCard({
    required this.game,
    required this.isDownloaded,
    required this.downloadState,
    required this.accent,
    required this.onAccent,
    required this.onPlay,
    required this.onDetails,
  });

  @override
  Widget build(BuildContext context) {
    final console = ArcadeCatalogService.consoleById(game.consoleId);
    final consoleColor = Color(console.accentHex);
    final radius = AppColors.cardRadiusFor(context) + 4;

    return Container(
      height: 224,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            consoleColor.withValues(alpha: 0.28),
            AppColors.cardSurfaceFor(context),
            AppColors.carbonScaffold,
          ],
        ),
        border: Border.all(
          color: consoleColor.withValues(alpha: 0.35),
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            _MiniBadge(
                              label: console.shortName,
                              bg: consoleColor,
                              fg: Colors.white,
                            ),
                            const SizedBox(width: 6),
                            _MiniBadge(
                              label: game.genre,
                              bg: Colors.white.withValues(alpha: 0.1),
                              fg: Colors.white,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          game.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 19,
                            fontWeight: FontWeight.w900,
                            height: 1.15,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          game.description.isNotEmpty
                              ? game.description
                              : '${console.fullName} · ${game.sizeLabel}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFFB5BBC6),
                            fontSize: 12,
                            height: 1.3,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            TvFocusable(
                              borderRadius: BorderRadius.circular(24),
                              onTap:
                                  downloadState.isDownloading ? null : onPlay,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 15,
                                  vertical: 9,
                                ),
                                decoration: BoxDecoration(
                                  color: accent,
                                  borderRadius: BorderRadius.circular(24),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.play_arrow_rounded,
                                        size: 18, color: onAccent),
                                    const SizedBox(width: 4),
                                    Text(
                                      downloadState.isDownloading
                                          ? '${(downloadState.progress * 100).round()}%'
                                          : 'Jugar',
                                      style: TextStyle(
                                        color: onAccent,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            TvFocusable(
                              borderRadius: BorderRadius.circular(24),
                              onTap: onDetails,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 9,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(24),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.18),
                                  ),
                                ),
                                child: Text(
                                  isDownloaded ? '✓ Offline' : 'Detalles',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    width: 112,
                    height: 148,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.45),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: _GameBoxart(
                      game: game,
                      consoleColor: consoleColor,
                      consoleShort: console.shortName,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ArcadeHorizontalRail extends StatelessWidget {
  final String title;
  final List<ArcadeGame> games;
  final ArcadeCatalogService service;
  final Color accent;
  final Color heading;
  final Color subtitle;
  final Color elevated;
  final Color border;
  final void Function(ArcadeGame) onTap;

  const _ArcadeHorizontalRail({
    required this.title,
    required this.games,
    required this.service,
    required this.accent,
    required this.heading,
    required this.subtitle,
    required this.elevated,
    required this.border,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            appPagePaddingHorizontal,
            14,
            appPagePaddingHorizontal,
            8,
          ),
          child: Text(title, style: appSectionTitleStyle(context)),
        ),
        SizedBox(
          height: 176,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: appPagePaddingHorizontal,
            ),
            itemCount: games.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (_, i) {
              final g = games[i];
              return SizedBox(
                width: 122,
                child: _ArcadeGameTile(
                  game: g,
                  downloaded: service.isDownloaded(g),
                  downloadState: service.downloadStateOf(g.id),
                  accent: accent,
                  heading: heading,
                  subtitle: subtitle,
                  elevated: elevated,
                  border: border,
                  onTap: () => onTap(g),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ArcadeGameTile extends StatelessWidget {
  final ArcadeGame game;
  final bool downloaded;
  final ArcadeDownloadState downloadState;
  final Color accent;
  final Color heading;
  final Color subtitle;
  final Color elevated;
  final Color border;
  final VoidCallback onTap;

  const _ArcadeGameTile({
    required this.game,
    required this.downloaded,
    required this.downloadState,
    required this.accent,
    required this.heading,
    required this.subtitle,
    required this.elevated,
    required this.border,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final console = ArcadeCatalogService.consoleById(game.consoleId);
    final consoleColor = Color(console.accentHex);
    final radius = AppColors.cardRadiusFor(context);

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
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _GameBoxart(
                    game: game,
                    consoleColor: consoleColor,
                    consoleShort: console.shortName,
                  ),
                  Positioned(
                    top: 6,
                    left: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: consoleColor.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        console.shortName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
                  if (downloaded)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        padding: const EdgeInsets.all(3.5),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.download_done_rounded,
                          size: 12,
                          color: accent,
                        ),
                      ),
                    ),
                  if (downloadState.isDownloading)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: downloadState.progress,
                        minHeight: 4,
                        backgroundColor: Colors.black54,
                        color: accent,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 7, 8, 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    game.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: heading,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      height: 1.18,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    game.sizeLabel.isNotEmpty
                        ? '${game.genre} · ${game.sizeLabel}'
                        : game.genre,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: subtitle,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GameBoxart extends StatelessWidget {
  final ArcadeGame game;
  final Color consoleColor;
  final String consoleShort;

  const _GameBoxart({
    required this.game,
    required this.consoleColor,
    required this.consoleShort,
  });

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            consoleColor.withValues(alpha: 0.42),
            const Color(0xFF14151D),
          ],
        ),
      ),
      padding: const EdgeInsets.all(10),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.sports_esports_rounded,
            size: 28,
            color: Colors.white.withValues(alpha: 0.72),
          ),
          const SizedBox(height: 6),
          Text(
            game.title,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );

    if (game.boxartUrl.isEmpty) return fallback;
    return FastArtwork(
      url: game.boxartUrl,
      fit: BoxFit.cover,
      placeholder: fallback,
    );
  }
}

class _ConsolePill extends StatelessWidget {
  final String label;
  final bool selected;
  final Color dotColor;
  final Color accent;
  final Color onAccent;
  final Color elevated;
  final Color border;
  final Color heading;
  final VoidCallback onTap;

  const _ConsolePill({
    required this.label,
    required this.selected,
    required this.dotColor,
    required this.accent,
    required this.onAccent,
    required this.elevated,
    required this.border,
    required this.heading,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppColors.pillRadiusFor(context));
    return TvFocusable(
      borderRadius: radius,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? accent : elevated,
          borderRadius: radius,
          border: Border.all(color: selected ? accent : border, width: 0.9),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: selected ? onAccent : dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 7),
            Text(
              label,
              style: TextStyle(
                color: selected ? onAccent : heading,
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniBadge extends StatelessWidget {
  final String label;
  final Color bg;
  final Color fg;

  const _MiniBadge({
    required this.label,
    required this.bg,
    required this.fg,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
