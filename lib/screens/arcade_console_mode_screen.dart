import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/arcade_catalog_service.dart';
import '../services/arcade_console_profiles.dart';
import '../services/arcade_device_kind_service.dart';
import '../services/arcade_mod_store_service.dart';
import '../services/arcade_native_retro_service.dart';
import '../services/arcade_ps2_mods_service.dart';
import '../services/artwork_cache_service.dart';
import '../widgets/arcade/arcade_console_showcase.dart';
import '../widgets/arcade/arcade_mod_download_pill.dart';
import '../widgets/arcade_detail_modal.dart';
import '../widgets/arcade_poster_card.dart';
import '../widgets/fast_artwork.dart';

/// Modo Consola full-screen inspirado en Batocera (`es-theme-carbon` /
/// `art-book-next-es`) y R36S / ArkOS (`es-theme-sagabox` / `art-book-next-4x3`):
/// - Fondo OLED oscuro degradado con arte difuminado y acento por consola.
/// - Sin `AppBar` ni tarjetas blancas.
/// - Barra superior (consola, sistemas, acceso Mods GTA SA, RAM, tier y hora real).
/// - Split-pane sublime tanto en horizontal como en vertical:
///   banner hero grande a la izquierda + carrusel de carátulas a la derecha con
///   focus scale y glow de acento.
/// - Barra inferior con filtros (`Todos` + consolas) y navegación D-pad/flechas/táctil.
class ArcadeConsoleModeScreen extends StatefulWidget {
  final String? initialConsoleId;
  final ArcadeDeviceKind? deviceKindOverride;
  final ArcadeDeviceTier? deviceTierOverride;
  final Future<void> Function(ArcadeGame game)? onPlayGame;
  final void Function(ArcadeGame game)? onOpenGameDetails;

  const ArcadeConsoleModeScreen({
    super.key,
    this.initialConsoleId,
    this.deviceKindOverride,
    this.deviceTierOverride,
    this.onPlayGame,
    this.onOpenGameDetails,
  });

  @override
  State<ArcadeConsoleModeScreen> createState() =>
      _ArcadeConsoleModeScreenState();
}

class _ArcadeConsoleModeScreenState extends State<ArcadeConsoleModeScreen> {
  static const int _allFilterIndex = 0;

  final _catalog = ArcadeCatalogService.instance;
  final _deviceKindSvc = ArcadeDeviceKindService.instance;
  final _focusNode = FocusNode();
  final _gamesScrollCtrl = ScrollController();
  final _filterScrollCtrl = ScrollController();

  ArcadeDeviceTier _deviceTier = const ArcadeDeviceTier();
  // 0 = Todos; 1.._consoles.length = consola específica (_consoles[idx - 1]).
  int _filterIndex = 1;
  int _gameIndex = 0;
  bool _lastIsPortraitNarrow = false;
  late DateTime _now;
  Timer? _clockTimer;

  ArcadeDeviceKind get _deviceKind =>
      widget.deviceKindOverride ?? _deviceKindSvc.current;

  List<ArcadeConsole> get _consoles =>
      ArcadeCatalogService.consolesForDevice(_deviceKind);

  bool get _isAllFilter => _filterIndex == _allFilterIndex;

  ArcadeConsole get _selectedConsole {
    final list = _consoles;
    if (list.isEmpty) return ArcadeCatalogService.consoleById('snes');
    if (_isAllFilter) return list.first;
    final safeIdx = (_filterIndex - 1).clamp(0, list.length - 1);
    return list[safeIdx];
  }

  ArcadeConsole _consoleForGame(ArcadeGame game) {
    for (final c in _consoles) {
      if (c.id == game.consoleId) return c;
    }
    return ArcadeCatalogService.consoleById(game.consoleId);
  }

  List<ArcadeGame> _gamesForActiveFilter() {
    final seen = <String>{};
    final out = <ArcadeGame>[];
    final classics = ArcadeCatalogService.catalogClassicsForDevice(_deviceKind);
    if (_isAllFilter) {
      final allowedIds = _consoles.map((c) => c.id).toSet();
      for (final g in classics) {
        if (allowedIds.contains(g.consoleId) && seen.add(g.id)) {
          out.add(g);
        }
      }
      for (final c in _consoles) {
        for (final g in _catalog.cachedGamesForConsole(c.id)) {
          if (seen.add(g.id)) out.add(g);
        }
      }
      return out;
    }
    final console = _selectedConsole;
    for (final g in classics) {
      if (g.consoleId == console.id && seen.add(g.id)) {
        out.add(g);
      }
    }
    for (final g in _catalog.cachedGamesForConsole(console.id)) {
      if (g.consoleId == console.id && seen.add(g.id)) {
        out.add(g);
      }
    }
    return out;
  }

  @override
  void initState() {
    super.initState();
    _now = DateTime.now();
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) {
        setState(() => _now = DateTime.now());
      }
    });
    _deviceTier = widget.deviceTierOverride ?? const ArcadeDeviceTier();
    final consoles = _consoles;
    if (widget.initialConsoleId == 'all' || widget.initialConsoleId == 'todos') {
      _filterIndex = _allFilterIndex;
    } else if (widget.initialConsoleId != null) {
      final idx = consoles.indexWhere((c) => c.id == widget.initialConsoleId);
      _filterIndex = idx >= 0 ? idx + 1 : (consoles.isEmpty ? 0 : 1);
    } else {
      final ps2Idx = consoles.indexWhere((c) => c.id == 'ps2');
      _filterIndex = ps2Idx >= 0 ? ps2Idx + 1 : (consoles.isEmpty ? 0 : 1);
    }
    _catalog.addListener(_onStateChanged);
    _deviceKindSvc.addListener(_onStateChanged);
    if (widget.deviceKindOverride == null) {
      unawaited(_deviceKindSvc.getDeviceKind());
    }
    if (widget.deviceTierOverride == null) {
      unawaited(_loadDeviceTier());
    }
    if (!_isAllFilter) {
      unawaited(_ensureConsoleCatalog(_selectedConsole.id));
    }
  }

  Future<void> _loadDeviceTier() async {
    try {
      final tier = await ArcadeNativeRetroService().getDeviceTier();
      if (mounted) {
        setState(() => _deviceTier = tier);
      }
    } catch (_) {}
  }

  Future<void> _ensureConsoleCatalog(String consoleId) async {
    try {
      await _catalog.loadConsoleCatalog(consoleId);
    } catch (_) {}
  }

  void _onStateChanged() {
    if (!mounted) return;
    final maxIdx = _consoles.length;
    setState(() {
      if (_filterIndex > maxIdx) _filterIndex = maxIdx > 0 ? 1 : 0;
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _catalog.removeListener(_onStateChanged);
    _deviceKindSvc.removeListener(_onStateChanged);
    _focusNode.dispose();
    _gamesScrollCtrl.dispose();
    _filterScrollCtrl.dispose();
    super.dispose();
  }

  void _selectFilterIndex(int nextIndex) {
    final totalFilters = _consoles.length + 1;
    final wrapped = (nextIndex % totalFilters + totalFilters) % totalFilters;
    if (wrapped == _filterIndex) return;
    HapticFeedback.selectionClick();
    setState(() {
      _filterIndex = wrapped;
      _gameIndex = 0;
    });
    if (_gamesScrollCtrl.hasClients) {
      _gamesScrollCtrl.jumpTo(0);
    }
    if (_filterScrollCtrl.hasClients) {
      final target = (wrapped * 72.0 - 90.0)
          .clamp(0.0, _filterScrollCtrl.position.maxScrollExtent);
      _filterScrollCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
    if (wrapped != _allFilterIndex) {
      unawaited(_ensureConsoleCatalog(_selectedConsole.id));
    }
  }

  /// Cicla estrictamente entre consolas reales (omitiendo `Todos`) para las flechas
  /// del banner hero.
  void _cycleConsoleOnly(int delta) {
    final list = _consoles;
    if (list.isEmpty) return;
    final currentConsolePos = _isAllFilter ? (delta > 0 ? -1 : 0) : _filterIndex - 1;
    final wrapped = ((currentConsolePos + delta) % list.length + list.length) % list.length;
    _selectFilterIndex(wrapped + 1);
  }

  void _selectGameIndex(int nextIndex, List<ArcadeGame> games, {double itemExtent = 180.0}) {
    if (games.isEmpty) return;
    final clamped = nextIndex.clamp(0, games.length - 1);
    if (clamped == _gameIndex) return;
    HapticFeedback.selectionClick();
    setState(() => _gameIndex = clamped);
    if (_gamesScrollCtrl.hasClients) {
      final targetOffset = (clamped * itemExtent - itemExtent * 0.45)
          .clamp(0.0, _gamesScrollCtrl.position.maxScrollExtent);
      _gamesScrollCtrl.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _openGame(ArcadeGame game) {
    final onDetails = widget.onOpenGameDetails;
    if (onDetails != null) {
      onDetails(game);
      return;
    }
    unawaited(
      ArcadeDetailModal.show(
        context,
        game: game,
        onPlay: (g) async {
          final play = widget.onPlayGame;
          if (play != null) {
            await play(g);
          } else {
            Navigator.of(context).pop(g);
          }
        },
        onPlayMultiplayer: (g) async {
          final play = widget.onPlayGame;
          if (play != null) {
            await play(g);
          } else {
            Navigator.of(context).pop(g);
          }
        },
        onSelectSimilar: _openGame,
      ),
    );
  }

  Future<void> _openGtaSaModsSheet() async {
    HapticFeedback.selectionClick();
    final mods = ArcadePs2ModsService.instance;
    final store = ArcadeModStoreService.instance;
    await Future.wait([mods.ensureLoaded(), store.ensureLoaded()]);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF090C12),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _ConsoleModePs2ModsSheet(mods: mods, store: store),
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final games = _gamesForActiveFilter();

    if (key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.gameButtonLeft1) {
      _selectFilterIndex(_filterIndex - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.gameButtonRight1) {
      _selectFilterIndex(_filterIndex + 1);
      return KeyEventResult.handled;
    }

    if (_lastIsPortraitNarrow) {
      if (key == LogicalKeyboardKey.arrowUp) {
        _selectGameIndex(_gameIndex - 1, games);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _selectGameIndex(_gameIndex + 1, games);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        _selectFilterIndex(_filterIndex - 1);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        _selectFilterIndex(_filterIndex + 1);
        return KeyEventResult.handled;
      }
    } else {
      if (key == LogicalKeyboardKey.arrowLeft) {
        _selectGameIndex(_gameIndex - 1, games);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        _selectGameIndex(_gameIndex + 1, games);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        _selectFilterIndex(_filterIndex - 1);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        _selectFilterIndex(_filterIndex + 1);
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.gameButtonA) {
      if (games.isNotEmpty) {
        _openGame(games[_gameIndex.clamp(0, games.length - 1)]);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.gameButtonB) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _ramLabel() {
    final gb = _deviceKind.totalRamGb;
    if (gb <= 0) return 'RAM auto';
    final formatted =
        gb == gb.roundToDouble() ? gb.round().toString() : gb.toStringAsFixed(1);
    return '$formatted GB RAM';
  }

  String _clockLabel() {
    final h = _now.hour.toString().padLeft(2, '0');
    final m = _now.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Color _onColor(Color bg) =>
      bg.computeLuminance() > 0.52 ? const Color(0xFF0A0D12) : Colors.white;

  @override
  Widget build(BuildContext context) {
    final consoles = _consoles;
    final games = _gamesForActiveFilter();
    final safeGameIdx = games.isEmpty ? 0 : _gameIndex.clamp(0, games.length - 1);
    final activeGame = games.isEmpty ? null : games[safeGameIdx];
    final heroConsole = _isAllFilter
        ? (activeGame != null ? _consoleForGame(activeGame) : _selectedConsole)
        : _selectedConsole;
    final accent = _isAllFilter
        ? (activeGame != null
            ? Color(heroConsole.accentHex)
            : const Color(0xFF0094FF))
        : Color(heroConsole.accentHex);

    final profile = ArcadeConsoleProfiles.findAny(heroConsole.id) ??
        ArcadeConsoleProfiles.byId(heroConsole.id);
    final autoTier = ArcadeConsoleProfiles.perfTierLabel(
      profile.perfTierForDevice(_deviceTier),
    );
    final bgArtUrl = (activeGame != null && activeGame.backdropUrl.isNotEmpty)
        ? activeGame.backdropUrl
        : (ArcadeConsoleShowcase.backdropUrlForConsole(heroConsole.id) ??
            ArcadeConsoleShowcase.artworkUrlForConsole(heroConsole.id));
    final hasGtaSa = games.any((g) => g.id == 'ps2_gta_sa');
    final showModsBtn = heroConsole.id == 'ps2' || hasGtaSa;

    return Scaffold(
      backgroundColor: const Color(0xFF000000),
      body: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // ── Fondo OLED estilo Art Book Next + halo radial de acento ────
            AnimatedContainer(
              duration: const Duration(milliseconds: 360),
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.45, -0.30),
                  radius: 1.35,
                  colors: [
                    accent.withValues(alpha: 0.36),
                    const Color(0xFF0B0E15),
                    const Color(0xFF000000),
                  ],
                ),
              ),
            ),
            if (bgArtUrl != null && bgArtUrl.isNotEmpty)
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 380),
                  child: Opacity(
                    key: ValueKey('console-bg-${heroConsole.id}-${activeGame?.id ?? 'none'}'),
                    opacity: 0.28,
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                      child: FastArtwork(
                        url: bgArtUrl,
                        tier: ArtworkTier.backdrop,
                        fit: BoxFit.cover,
                        errorWidget: const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
              ),
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xB8000000),
                      Color(0x4D05070B),
                      Color(0xCC030508),
                      Color(0xF5000000),
                    ],
                    stops: [0.0, 0.36, 0.72, 1.0],
                  ),
                ),
              ),
            ),

            // ── Contenido principal responsive sin AppBar ──────────────────
            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final maxW = constraints.maxWidth;
                  final maxH = constraints.maxHeight;
                  final isPortraitNarrow = maxW < 560;
                  _lastIsPortraitNarrow = isPortraitNarrow;
                  final isCompactH = maxH < 520;
                  final hPad = isPortraitNarrow ? 10.0 : 16.0;
                  final paneGap = isPortraitNarrow ? 10.0 : 16.0;

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildTopBar(
                        consoles: consoles,
                        heroConsole: heroConsole,
                        accent: accent,
                        autoTier: autoTier,
                        showModsBtn: showModsBtn,
                        isNarrow: maxW < 720,
                        isCompactH: isCompactH,
                        activeIndex: safeGameIdx,
                        gameCount: games.length,
                      ),
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            hPad,
                            isCompactH ? 8 : 12,
                            hPad,
                            isCompactH ? 8 : 12,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Izquierda: Banner Hero grande
                              Expanded(
                                flex: isPortraitNarrow ? 48 : 45,
                                child: _buildHeroBanner(
                                  heroConsole: heroConsole,
                                  activeGame: activeGame,
                                  gamesCount: games.length,
                                  accent: accent,
                                  autoTier: autoTier,
                                  isPortraitNarrow: isPortraitNarrow,
                                  isCompactH: isCompactH,
                                  canCycleConsoles: consoles.length > 1,
                                  showModsBtn: showModsBtn,
                                ),
                              ),
                              SizedBox(width: paneGap),
                              // Derecha: Carrusel de carátulas con focus scale
                              Expanded(
                                flex: isPortraitNarrow ? 52 : 55,
                                child: _buildCoverCarousel(
                                  games: games,
                                  safeGameIdx: safeGameIdx,
                                  accent: accent,
                                  isPortraitNarrow: isPortraitNarrow,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      _buildBottomFilterBar(
                        consoles: consoles,
                        isWide: maxW >= 780,
                        isCompactH: isCompactH,
                      ),
                    ],
                  );
                },
              ),
            ),

            // ── Píldora flotante global de descargas de mods ───────────────
            const Positioned(
              bottom: 58,
              left: 0,
              right: 0,
              child: Center(child: ArcadeModDownloadPill()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar({
    required List<ArcadeConsole> consoles,
    required ArcadeConsole heroConsole,
    required Color accent,
    required String autoTier,
    required bool showModsBtn,
    required bool isNarrow,
    required bool isCompactH,
    required int activeIndex,
    required int gameCount,
  }) {
    final systemsLabel =
        '${consoles.length} sistemas · ${_deviceKind.isTv ? 'TV' : 'Android'}';
    final clockText = Text(
      _clockLabel(),
      key: const ValueKey('console-mode-clock'),
      style: const TextStyle(
        color: Colors.white,
        fontSize: 12.5,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.4,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );

    final statusPills = <Widget>[
      _TopStatusChip(
        label: _ramLabel(),
        fg: Colors.white70,
        border: Colors.white.withValues(alpha: 0.14),
      ),
      _TopStatusChip(
        label: 'Tier: $autoTier',
        fg: const Color(0xFF6EE7B7),
        border: const Color(0xFF10B981).withValues(alpha: 0.35),
      ),
    ];

    final modsBtn = showModsBtn
        ? TextButton.icon(
            key: const ValueKey('console-mode-gta-mods-top'),
            onPressed: _openGtaSaModsSheet,
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFF93C5FD),
              backgroundColor: const Color(0xFF2563EB).withValues(alpha: 0.24),
              side: BorderSide(
                color: const Color(0xFF3B82F6).withValues(alpha: 0.42),
              ),
              padding: EdgeInsets.symmetric(
                horizontal: isNarrow ? 8 : 10,
                vertical: 4,
              ),
              minimumSize: const Size(0, 30),
              visualDensity: VisualDensity.compact,
            ),
            icon: const Icon(Icons.extension_rounded, size: 14),
            label: Text(
              isNarrow ? 'Mods' : 'Mods GTA SA',
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
              ),
            ),
          )
        : null;

    return Container(
      key: const ValueKey('console-mode-top-bar'),
      padding: EdgeInsets.fromLTRB(
        isNarrow ? 8 : 14,
        isCompactH ? 4 : 7,
        isNarrow ? 10 : 16,
        isCompactH ? 4 : 7,
      ),
      decoration: BoxDecoration(
        color: const Color(0xB307090E),
        border: Border(
          bottom: BorderSide(color: Colors.white.withValues(alpha: 0.09)),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                key: const ValueKey('console-mode-back-btn'),
                tooltip: 'Salir del modo consola',
                onPressed: () => Navigator.of(context).pop(),
                style: IconButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  foregroundColor: Colors.white,
                  minimumSize: const Size(34, 34),
                  padding: EdgeInsets.zero,
                ),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            _isAllFilter
                                ? 'MODO CONSOLA · TODOS'
                                : 'MODO CONSOLA · ${heroConsole.shortName.toUpperCase()}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: accent.withValues(alpha: 0.96),
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      systemsLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (modsBtn != null) ...[
                const SizedBox(width: 6),
                modsBtn,
              ],
              if (!isNarrow) ...[
                const SizedBox(width: 8),
                statusPills[0],
                const SizedBox(width: 6),
                statusPills[1],
              ],
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),
                child: clockText,
              ),
            ],
          ),
          if (isNarrow) ...[
            const SizedBox(height: 5),
            Row(
              children: [
                statusPills[0],
                const SizedBox(width: 6),
                Flexible(child: statusPills[1]),
                const Spacer(),
                if (gameCount > 0)
                  Text(
                    '${activeIndex + 1}/$gameCount',
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHeroBanner({
    required ArcadeConsole heroConsole,
    required ArcadeGame? activeGame,
    required int gamesCount,
    required Color accent,
    required String autoTier,
    required bool isPortraitNarrow,
    required bool isCompactH,
    required bool canCycleConsoles,
    required bool showModsBtn,
  }) {
    final bannerArt = (activeGame != null && activeGame.backdropUrl.isNotEmpty)
        ? activeGame.backdropUrl
        : (activeGame != null && activeGame.boxartUrl.isNotEmpty)
            ? activeGame.boxartUrl
            : (ArcadeConsoleShowcase.backdropUrlForConsole(heroConsole.id) ??
                ArcadeConsoleShowcase.artworkUrlForConsole(heroConsole.id));
    final consoleTitle = _isAllFilter ? 'Todos los sistemas' : heroConsole.fullName;
    final titleSize = isPortraitNarrow ? 18.0 : (isCompactH ? 24.0 : 34.0);
    final pad = isPortraitNarrow ? 11.0 : (isCompactH ? 14.0 : 20.0);

    return Container(
      key: const ValueKey('console-mode-hero-banner'),
      decoration: BoxDecoration(
        color: const Color(0xFF0A0E16),
        borderRadius: BorderRadius.circular(isPortraitNarrow ? 16 : 20),
        border: Border.all(
          color: accent.withValues(alpha: 0.42),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.22),
            blurRadius: 30,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (bannerArt != null && bannerArt.isNotEmpty)
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              child: FastArtwork(
                key: ValueKey('hero-art-${heroConsole.id}-${activeGame?.id ?? 'none'}'),
                url: bannerArt,
                tier: ArtworkTier.backdrop,
                fit: BoxFit.cover,
                errorWidget: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        accent.withValues(alpha: 0.45),
                        const Color(0xFF0B0E17),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    accent.withValues(alpha: 0.45),
                    const Color(0xFF0B0E17),
                  ],
                ),
              ),
            ),

          // Scrim editorial de alto contraste (Batocera / Art Book Next)
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x9906080D),
                  Color(0x3306080D),
                  Color(0xCC05070B),
                  Color(0xF504060A),
                ],
                stops: [0.0, 0.30, 0.66, 1.0],
              ),
            ),
          ),

          Padding(
            padding: EdgeInsets.all(pad),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Cabecera del banner: año/badge + flechas de consola
                Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.22),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: accent.withValues(alpha: 0.6),
                            ),
                          ),
                          child: Text(
                            _isAllFilter ? 'CATÁLOGO' : heroConsole.yearRange,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: accent,
                              fontSize: isPortraitNarrow ? 9.5 : 10.5,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.1,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      key: const ValueKey('console-mode-prev-btn'),
                      tooltip: 'Consola anterior',
                      onPressed:
                          canCycleConsoles ? () => _cycleConsoleOnly(-1) : null,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black.withValues(alpha: 0.50),
                        foregroundColor: Colors.white,
                        minimumSize: Size(
                          isPortraitNarrow ? 28 : 34,
                          isPortraitNarrow ? 28 : 34,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                      icon: Icon(
                        Icons.chevron_left_rounded,
                        size: isPortraitNarrow ? 18 : 22,
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      key: const ValueKey('console-mode-next-btn'),
                      tooltip: 'Siguiente consola',
                      onPressed:
                          canCycleConsoles ? () => _cycleConsoleOnly(1) : null,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black.withValues(alpha: 0.50),
                        foregroundColor: Colors.white,
                        minimumSize: Size(
                          isPortraitNarrow ? 28 : 34,
                          isPortraitNarrow ? 28 : 34,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                      icon: Icon(
                        Icons.chevron_right_rounded,
                        size: isPortraitNarrow ? 18 : 22,
                      ),
                    ),
                  ],
                ),

                const Spacer(),

                // Cuerpo editorial principal
                Flexible(
                  flex: 0,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        consoleTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: titleSize,
                          height: 1.03,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.7,
                        ),
                      ),
                      SizedBox(height: isPortraitNarrow ? 5 : 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _ConsoleMetaTag(
                            label: '$gamesCount juegos',
                            accent: accent,
                          ),
                          if (!_isAllFilter && heroConsole.minRamGb > 1)
                            _ConsoleMetaTag(
                              label: '${heroConsole.minRamGb} GB+ RAM',
                              accent: Colors.white70,
                            ),
                          if (!isPortraitNarrow)
                            _ConsoleMetaTag(
                              label: heroConsole.isHeavyPlatform
                                  ? heroConsole.statusBadge
                                  : autoTier,
                              accent: Colors.white70,
                            ),
                        ],
                      ),
                      if (activeGame != null) ...[
                        SizedBox(height: isPortraitNarrow ? 7 : 11),
                        if (_isAllFilter)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Text(
                              heroConsole.shortName.toUpperCase(),
                              style: TextStyle(
                                color: accent,
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 1.1,
                              ),
                            ),
                          ),
                        Text(
                          activeGame.title,
                          maxLines: isPortraitNarrow ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: isPortraitNarrow ? 12.5 : 15.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        SizedBox(height: isPortraitNarrow ? 8 : 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            FilledButton.icon(
                              key: const ValueKey('console-mode-play-btn'),
                              onPressed: () => _openGame(activeGame),
                              style: FilledButton.styleFrom(
                                backgroundColor: accent,
                                foregroundColor: _onColor(accent),
                                padding: EdgeInsets.symmetric(
                                  horizontal: isPortraitNarrow ? 12 : 16,
                                  vertical: isPortraitNarrow ? 6 : 9,
                                ),
                                minimumSize: const Size(0, 32),
                                visualDensity: VisualDensity.compact,
                              ),
                              icon: const Icon(Icons.play_arrow_rounded, size: 17),
                              label: const Text(
                                'JUGAR',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.7,
                                ),
                              ),
                            ),
                            if (showModsBtn && !isPortraitNarrow)
                              OutlinedButton.icon(
                                onPressed: _openGtaSaModsSheet,
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFF93C5FD),
                                  side: BorderSide(
                                    color: const Color(0xFF3B82F6)
                                        .withValues(alpha: 0.55),
                                  ),
                                  backgroundColor:
                                      Colors.black.withValues(alpha: 0.35),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  minimumSize: const Size(0, 32),
                                  visualDensity: VisualDensity.compact,
                                ),
                                icon: const Icon(Icons.extension_rounded, size: 14),
                                label: const Text(
                                  'Mods',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCoverCarousel({
    required List<ArcadeGame> games,
    required int safeGameIdx,
    required Color accent,
    required bool isPortraitNarrow,
  }) {
    if (games.isEmpty) {
      return Container(
        key: const ValueKey('console-mode-cover-carousel'),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'Sin juegos indexados en ${_selectedConsole.shortName}.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white54,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      key: const ValueKey('console-mode-cover-carousel'),
      builder: (context, constraints) {
        final availW = constraints.maxWidth;
        final availH = constraints.maxHeight;

        if (isPortraitNarrow) {
          // Vertical wheel carousel en la mitad derecha para pantallas estrechas (360x640)
          final cardW = (availW - 8).clamp(96.0, 220.0);
          final cardH = (cardW * 1.12).clamp(124.0, (availH * 0.46).clamp(124.0, 230.0));
          return ListView.separated(
            key: ValueKey('console-games-${_isAllFilter ? 'all' : _selectedConsole.id}'),
            controller: _gamesScrollCtrl,
            scrollDirection: Axis.vertical,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            itemCount: games.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, idx) {
              final g = games[idx];
              final gConsole = _consoleForGame(g);
              final gAccent = _isAllFilter ? Color(gConsole.accentHex) : accent;
              final selected = idx == safeGameIdx;
              return _CarouselCoverCard(
                game: g,
                consoleShort: gConsole.shortName,
                accent: gAccent,
                selected: selected,
                width: cardW,
                height: cardH,
                focusedScale: 1.03,
                unfocusedScale: 0.90,
                showConsoleBadge: _isAllFilter,
                onTap: () {
                  if (selected) {
                    _openGame(g);
                  } else {
                    _selectGameIndex(idx, games, itemExtent: cardH + 10);
                  }
                },
              );
            },
          );
        }

        // Horizontal cover carousel en la mitad derecha (Batocera / R36S 640x480 / 1280x720 / 1920x1080)
        final cardH = (availH - 18).clamp(140.0, 420.0);
        final cardW = (cardH * 0.70).clamp(102.0, (availW * 0.48).clamp(102.0, 290.0));
        return ListView.separated(
          key: ValueKey('console-games-${_isAllFilter ? 'all' : _selectedConsole.id}'),
          controller: _gamesScrollCtrl,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          itemCount: games.length,
          separatorBuilder: (_, __) => const SizedBox(width: 14),
          itemBuilder: (_, idx) {
            final g = games[idx];
            final gConsole = _consoleForGame(g);
            final gAccent = _isAllFilter ? Color(gConsole.accentHex) : accent;
            final selected = idx == safeGameIdx;
            return Align(
              alignment: Alignment.center,
              child: _CarouselCoverCard(
                game: g,
                consoleShort: gConsole.shortName,
                accent: gAccent,
                selected: selected,
                width: cardW,
                height: cardH * 0.92,
                focusedScale: 1.06,
                unfocusedScale: 0.87,
                showConsoleBadge: _isAllFilter,
                onTap: () {
                  if (selected) {
                    _openGame(g);
                  } else {
                    _selectGameIndex(idx, games, itemExtent: cardW + 14);
                  }
                },
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildBottomFilterBar({
    required List<ArcadeConsole> consoles,
    required bool isWide,
    required bool isCompactH,
  }) {
    final totalCount = consoles.length + 1;
    return Container(
      key: const ValueKey('console-mode-bottom-bar'),
      height: isCompactH ? 46 : 50,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: const Color(0xDB05070B),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.11)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              controller: _filterScrollCtrl,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: totalCount,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (_, idx) {
                final isAll = idx == _allFilterIndex;
                final selected = idx == _filterIndex;
                final label = isAll ? 'Todos' : consoles[idx - 1].shortName;
                final chipColor = isAll
                    ? const Color(0xFF0094FF)
                    : Color(consoles[idx - 1].accentHex);
                return InkWell(
                  key: ValueKey(
                    isAll
                        ? 'console-filter-all'
                        : 'console-filter-${consoles[idx - 1].id}',
                  ),
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _selectFilterIndex(idx),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    decoration: BoxDecoration(
                      color: selected
                          ? chipColor
                          : Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected
                            ? Colors.white.withValues(alpha: 0.65)
                            : Colors.white.withValues(alpha: 0.11),
                        width: selected ? 1.2 : 0.8,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!selected) ...[
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: chipColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                        Text(
                          label,
                          style: TextStyle(
                            color: selected ? _onColor(chipColor) : Colors.white70,
                            fontSize: 11,
                            fontWeight:
                                selected ? FontWeight.w900 : FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          if (isWide) ...[
            const SizedBox(width: 12),
            const _HelpGlyph(keys: '◀▶', label: 'Juegos'),
            const SizedBox(width: 8),
            const _HelpGlyph(keys: '▲▼', label: 'Consola'),
            const SizedBox(width: 8),
            const _HelpGlyph(keys: 'OK', label: 'Jugar'),
            const SizedBox(width: 8),
            const _HelpGlyph(keys: 'ATRÁS', label: 'Salir'),
          ],
        ],
      ),
    );
  }
}

class _CarouselCoverCard extends StatelessWidget {
  final ArcadeGame game;
  final String consoleShort;
  final Color accent;
  final bool selected;
  final double width;
  final double height;
  final double focusedScale;
  final double unfocusedScale;
  final bool showConsoleBadge;
  final VoidCallback onTap;

  const _CarouselCoverCard({
    required this.game,
    required this.consoleShort,
    required this.accent,
    required this.selected,
    required this.width,
    required this.height,
    required this.focusedScale,
    required this.unfocusedScale,
    required this.showConsoleBadge,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: ValueKey('console-game-card-${game.id}'),
      onTap: onTap,
      child: AnimatedScale(
        scale: selected ? focusedScale : unfocusedScale,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        child: AnimatedOpacity(
          opacity: selected ? 1.0 : 0.72,
          duration: const Duration(milliseconds: 200),
          child: SizedBox(
            width: width,
            height: height,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF0E121A),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected
                            ? accent
                            : Colors.white.withValues(alpha: 0.14),
                        width: selected ? 2.4 : 0.9,
                      ),
                      boxShadow: selected
                          ? [
                              BoxShadow(
                                color: accent.withValues(alpha: 0.42),
                                blurRadius: 22,
                                offset: const Offset(0, 8),
                              ),
                            ]
                          : null,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ArcadeBoxartCanvas(
                          game: game,
                          consoleColor: accent,
                          consoleShort: consoleShort,
                        ),
                        if (showConsoleBadge)
                          Positioned(
                            top: 6,
                            left: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.76),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.65),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                consoleShort,
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  game.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? Colors.white : Colors.white70,
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w900 : FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TopStatusChip extends StatelessWidget {
  final String label;
  final Color fg;
  final Color border;

  const _TopStatusChip({
    required this.label,
    required this.fg,
    required this.border,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: fg,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _HelpGlyph extends StatelessWidget {
  final String keys;
  final String label;

  const _HelpGlyph({required this.keys, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            keys,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 9.5,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(
            color: Colors.white54,
            fontSize: 10,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class _ConsoleMetaTag extends StatelessWidget {
  final String label;
  final Color accent;

  const _ConsoleMetaTag({required this.label, required this.accent});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: accent.withValues(alpha: 0.45)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: accent,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

/// Sheet OLED oscuro integrado para gestionar/descargar mods GTA SA sin salir
/// del Modo Consola; cambia de estado a `Instalado ✓` en vivo sin reabrir.
class _ConsoleModePs2ModsSheet extends StatelessWidget {
  final ArcadePs2ModsService mods;
  final ArcadeModStoreService store;

  const _ConsoleModePs2ModsSheet({
    required this.mods,
    required this.store,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([mods, store]),
      builder: (context, _) {
        final items = store.items.where((i) => i.isDownloadable).toList();
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.extension_rounded,
                      color: Color(0xFF60A5FA),
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Mods GTA San Andreas (PS2)',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: Colors.white70,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.56,
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: items.length,
                    itemBuilder: (_, idx) {
                      final item = items[idx];
                      final st = store.stateFor(item);
                      final isDl = st == ArcadeModStoreInstallState.downloading;
                      final isInstalled = st == ArcadeModStoreInstallState.installed;
                      return Container(
                        key: ValueKey('console-mod-row-${item.id}'),
                        margin: const EdgeInsets.only(bottom: 7),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: isInstalled
                              ? const Color(0xFF10B981).withValues(alpha: 0.10)
                              : Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isInstalled
                                ? const Color(0xFF10B981).withValues(alpha: 0.40)
                                : Colors.white.withValues(alpha: 0.09),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        item.name,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        '${item.category} · ${item.sizeLabel} · ${store.statusLabelFor(item)}',
                                        style: TextStyle(
                                          color: isInstalled
                                              ? const Color(0xFF6EE7B7)
                                              : Colors.white60,
                                          fontSize: 10.5,
                                          fontWeight: isInstalled
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (isInstalled)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF10B981)
                                          .withValues(alpha: 0.22),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.check_circle_rounded,
                                          color: Color(0xFF6EE7B7),
                                          size: 14,
                                        ),
                                        SizedBox(width: 4),
                                        Text(
                                          'Instalado',
                                          style: TextStyle(
                                            color: Color(0xFF6EE7B7),
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else
                                  FilledButton.tonal(
                                    style: FilledButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 4,
                                      ),
                                      backgroundColor: const Color(0xFF2563EB)
                                          .withValues(alpha: 0.36),
                                      foregroundColor: Colors.white,
                                    ),
                                    onPressed: isDl
                                        ? null
                                        : () =>
                                            store.startBackgroundInstall(item),
                                    child: Text(
                                      isDl
                                          ? '${(store.progressFor(item.id) * 100).round()}%'
                                          : 'Descargar',
                                      style: const TextStyle(fontSize: 10.5),
                                    ),
                                  ),
                              ],
                            ),
                            if (isDl) ...[
                              const SizedBox(height: 6),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: store.progressFor(item.id) > 0
                                      ? store.progressFor(item.id)
                                      : null,
                                  minHeight: 3,
                                  backgroundColor:
                                      Colors.white.withValues(alpha: 0.12),
                                  color: const Color(0xFF3B82F6),
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
