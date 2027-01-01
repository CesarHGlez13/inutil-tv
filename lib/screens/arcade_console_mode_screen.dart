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

/// Modo Consola full-screen estilo Batocera / R36S:
/// - Minimalista, fondo oscuro degradado con arte grande de la consola/juego.
/// - Sin `AppBar` ni tarjetas blancas.
/// - Navegación por consola (flechas, clic, táctil o cruceta D-pad arriba/abajo)
///   y carrusel horizontal de juegos con carátulas grandes (izquierda/derecha).
/// - Barra inferior con consola, RAM, tier automático y acceso directo a Mods GTA SA.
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
  final _catalog = ArcadeCatalogService.instance;
  final _deviceKindSvc = ArcadeDeviceKindService.instance;
  final _focusNode = FocusNode();
  final _gamesScrollCtrl = ScrollController();

  ArcadeDeviceTier _deviceTier = const ArcadeDeviceTier();
  int _consoleIndex = 0;
  int _gameIndex = 0;

  ArcadeDeviceKind get _deviceKind =>
      widget.deviceKindOverride ?? _deviceKindSvc.current;

  List<ArcadeConsole> get _consoles =>
      ArcadeCatalogService.consolesForDevice(_deviceKind);

  ArcadeConsole get _selectedConsole {
    final list = _consoles;
    if (list.isEmpty) return ArcadeCatalogService.consoleById('snes');
    final safeIdx = _consoleIndex.clamp(0, list.length - 1);
    return list[safeIdx];
  }

  List<ArcadeGame> _gamesFor(ArcadeConsole console) {
    final seen = <String>{};
    final out = <ArcadeGame>[];
    for (final g in ArcadeCatalogService.catalogClassicsForDevice(_deviceKind)) {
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
    _deviceTier = widget.deviceTierOverride ?? const ArcadeDeviceTier();
    final consoles = _consoles;
    if (widget.initialConsoleId != null) {
      final idx = consoles.indexWhere((c) => c.id == widget.initialConsoleId);
      if (idx >= 0) _consoleIndex = idx;
    } else {
      final ps2Idx = consoles.indexWhere((c) => c.id == 'ps2');
      _consoleIndex = ps2Idx >= 0 ? ps2Idx : 0;
    }
    _catalog.addListener(_onStateChanged);
    _deviceKindSvc.addListener(_onStateChanged);
    if (widget.deviceKindOverride == null) {
      unawaited(_deviceKindSvc.getDeviceKind());
    }
    if (widget.deviceTierOverride == null) {
      unawaited(_loadDeviceTier());
    }
    unawaited(_ensureConsoleCatalog(_selectedConsole.id));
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
    final maxIdx = _consoles.isEmpty ? 0 : _consoles.length - 1;
    setState(() {
      if (_consoleIndex > maxIdx) _consoleIndex = 0;
    });
  }

  @override
  void dispose() {
    _catalog.removeListener(_onStateChanged);
    _deviceKindSvc.removeListener(_onStateChanged);
    _focusNode.dispose();
    _gamesScrollCtrl.dispose();
    super.dispose();
  }

  void _selectConsoleIndex(int nextIndex) {
    final list = _consoles;
    if (list.isEmpty) return;
    final wrapped = (nextIndex % list.length + list.length) % list.length;
    if (wrapped == _consoleIndex) return;
    HapticFeedback.selectionClick();
    setState(() {
      _consoleIndex = wrapped;
      _gameIndex = 0;
    });
    if (_gamesScrollCtrl.hasClients) {
      _gamesScrollCtrl.jumpTo(0);
    }
    unawaited(_ensureConsoleCatalog(_selectedConsole.id));
  }

  void _selectGameIndex(int nextIndex, List<ArcadeGame> games) {
    if (games.isEmpty) return;
    final clamped = nextIndex.clamp(0, games.length - 1);
    if (clamped == _gameIndex) return;
    HapticFeedback.selectionClick();
    setState(() => _gameIndex = clamped);
    if (_gamesScrollCtrl.hasClients) {
      final targetOffset = (clamped * 156.0 - 80.0)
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
      backgroundColor: const Color(0xFF0C0F16),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _ConsoleModePs2ModsSheet(mods: mods, store: store),
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final games = _gamesFor(_selectedConsole);
    if (key == LogicalKeyboardKey.arrowLeft) {
      _selectGameIndex(_gameIndex - 1, games);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _selectGameIndex(_gameIndex + 1, games);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _selectConsoleIndex(_consoleIndex - 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _selectConsoleIndex(_consoleIndex + 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.space) {
      if (games.isNotEmpty) {
        _openGame(games[_gameIndex.clamp(0, games.length - 1)]);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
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

  @override
  Widget build(BuildContext context) {
    final consoles = _consoles;
    final console = _selectedConsole;
    final accent = Color(console.accentHex);
    final games = _gamesFor(console);
    final safeGameIdx = games.isEmpty ? 0 : _gameIndex.clamp(0, games.length - 1);
    final activeGame = games.isEmpty ? null : games[safeGameIdx];
    final profile = ArcadeConsoleProfiles.findAny(console.id) ??
        ArcadeConsoleProfiles.byId(console.id);
    final autoTier = ArcadeConsoleProfiles.perfTierLabel(
      profile.perfTierForDevice(_deviceTier),
    );
    final heroArtUrl = ArcadeConsoleShowcase.backdropUrlForConsole(console.id) ??
        ArcadeConsoleShowcase.artworkUrlForConsole(console.id);
    final consoleCoverUrl =
        ArcadeConsoleShowcase.artworkUrlForConsole(console.id);
    final isPs2 = console.id == 'ps2';
    final hasGtaSa = games.any((g) => g.id == 'ps2_gta_sa');

    return Scaffold(
      backgroundColor: const Color(0xFF05070B),
      body: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // ── Fondo atmosférico oscuro + arte grande de la consola ───────
            AnimatedContainer(
              duration: const Duration(milliseconds: 380),
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.35, -0.35),
                  radius: 1.3,
                  colors: [
                    accent.withValues(alpha: 0.34),
                    const Color(0xFF0B0E17),
                    const Color(0xFF040508),
                  ],
                ),
              ),
            ),
            if (heroArtUrl != null && heroArtUrl.isNotEmpty)
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 380),
                  child: Opacity(
                    key: ValueKey('console-bg-${console.id}'),
                    opacity: 0.24,
                    child: ImageFiltered(
                      imageFilter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                      child: FastArtwork(
                        url: heroArtUrl,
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
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0xB805070B),
                      Color(0x4005070B),
                      Color(0xD605070B),
                      Color(0xF5040508),
                    ],
                    stops: [0.0, 0.35, 0.72, 1.0],
                  ),
                ),
              ),
            ),

            // ── Contenido principal responsive sin AppBar ──────────────────
            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compactH = constraints.maxHeight < 520;
                  final compactW = constraints.maxWidth < 420;
                  final titleSize = compactH ? 24.0 : (compactW ? 26.0 : 38.0);
                  final carouselHeight =
                      (constraints.maxHeight * (compactH ? 0.36 : 0.38))
                          .clamp(128.0, 238.0);
                  final cardWidth = (carouselHeight * 0.68).clamp(88.0, 162.0);
                  final consoleArtSize =
                      (constraints.maxHeight * 0.22).clamp(72.0, 152.0);

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Barra superior minimalista (sin AppBar)
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          14,
                          compactH ? 6 : 12,
                          14,
                          compactH ? 4 : 6,
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              key: const ValueKey('console-mode-back-btn'),
                              tooltip: 'Salir del modo consola',
                              onPressed: () => Navigator.of(context).pop(),
                              style: IconButton.styleFrom(
                                backgroundColor:
                                    Colors.white.withValues(alpha: 0.08),
                                foregroundColor: Colors.white,
                              ),
                              icon: const Icon(Icons.arrow_back_rounded, size: 20),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'MODO CONSOLA · INUTIX',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: accent.withValues(alpha: 0.95),
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 1.8,
                                    ),
                                  ),
                                  Text(
                                    '${consoles.length} sistemas · ${_deviceKind.isTv ? 'TV' : 'Android'}',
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
                            if (isPs2 || hasGtaSa)
                              TextButton.icon(
                                key: const ValueKey('console-mode-gta-mods-top'),
                                onPressed: _openGtaSaModsSheet,
                                style: TextButton.styleFrom(
                                  foregroundColor: const Color(0xFF93C5FD),
                                  backgroundColor: const Color(0xFF2563EB)
                                      .withValues(alpha: 0.24),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                                icon: const Icon(Icons.extension_rounded, size: 15),
                                label: const Text(
                                  'Mods GTA SA',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),

                      // Selector de consola con flechas grandes + carátula hero
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Row(
                            children: [
                              IconButton(
                                key: const ValueKey('console-mode-prev-btn'),
                                tooltip: 'Consola anterior',
                                onPressed: consoles.length > 1
                                    ? () => _selectConsoleIndex(_consoleIndex - 1)
                                    : null,
                                style: IconButton.styleFrom(
                                  backgroundColor:
                                      Colors.white.withValues(alpha: 0.08),
                                  foregroundColor: Colors.white,
                                ),
                                icon: const Icon(
                                  Icons.chevron_left_rounded,
                                  size: 28,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: SingleChildScrollView(
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.center,
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              console.yearRange,
                                              style: TextStyle(
                                                color: accent,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w800,
                                                letterSpacing: 1.4,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              console.fullName,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: titleSize,
                                                height: 1.04,
                                                fontWeight: FontWeight.w900,
                                                letterSpacing: -0.9,
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Wrap(
                                              spacing: 8,
                                              runSpacing: 4,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              children: [
                                                _ConsoleMetaTag(
                                                  label: '${games.length} juegos',
                                                  accent: accent,
                                                ),
                                                _ConsoleMetaTag(
                                                  label: console.isHeavyPlatform
                                                      ? console.statusBadge
                                                      : autoTier,
                                                  accent: Colors.white70,
                                                ),
                                                if (console.minRamGb > 1)
                                                  _ConsoleMetaTag(
                                                    label:
                                                        '${console.minRamGb} GB+ RAM',
                                                    accent: Colors.white60,
                                                  ),
                                              ],
                                            ),
                                            if (activeGame != null &&
                                                !compactH) ...[
                                              const SizedBox(height: 10),
                                              Text(
                                                activeGame.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 15,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      if (!compactW &&
                                          consoleCoverUrl != null &&
                                          consoleCoverUrl.isNotEmpty) ...[
                                        const SizedBox(width: 14),
                                        Container(
                                          width: consoleArtSize * 0.78,
                                          height: consoleArtSize,
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                              color:
                                                  accent.withValues(alpha: 0.5),
                                              width: 1.2,
                                            ),
                                            boxShadow: [
                                              BoxShadow(
                                                color: accent.withValues(
                                                    alpha: 0.28),
                                                blurRadius: 28,
                                                offset: const Offset(0, 10),
                                              ),
                                            ],
                                          ),
                                          clipBehavior: Clip.antiAlias,
                                          child: FastArtwork(
                                            url: consoleCoverUrl,
                                            tier: ArtworkTier.poster,
                                            fit: BoxFit.cover,
                                            errorWidget: DecoratedBox(
                                              decoration: BoxDecoration(
                                                gradient: LinearGradient(
                                                  colors: [
                                                    accent.withValues(
                                                        alpha: 0.45),
                                                    const Color(0xFF0E121B),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              IconButton(
                                key: const ValueKey('console-mode-next-btn'),
                                tooltip: 'Siguiente consola',
                                onPressed: consoles.length > 1
                                    ? () => _selectConsoleIndex(_consoleIndex + 1)
                                    : null,
                                style: IconButton.styleFrom(
                                  backgroundColor:
                                      Colors.white.withValues(alpha: 0.08),
                                  foregroundColor: Colors.white,
                                ),
                                icon: const Icon(
                                  Icons.chevron_right_rounded,
                                  size: 28,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      // Píldoras compactas de consolas (clic / táctil directo)
                      SizedBox(
                        height: 30,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: consoles.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 6),
                          itemBuilder: (_, idx) {
                            final c = consoles[idx];
                            final selected = c.id == console.id;
                            return InkWell(
                              borderRadius: BorderRadius.circular(14),
                              onTap: () => _selectConsoleIndex(idx),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 160),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? Color(c.accentHex).withValues(alpha: 0.9)
                                      : Colors.white.withValues(alpha: 0.07),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: selected
                                        ? Colors.white.withValues(alpha: 0.55)
                                        : Colors.white.withValues(alpha: 0.1),
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Text(
                                  c.shortName,
                                  style: TextStyle(
                                    color: selected
                                        ? (Color(c.accentHex).computeLuminance() >
                                                0.55
                                            ? Colors.black
                                            : Colors.white)
                                        : Colors.white70,
                                    fontSize: 10.5,
                                    fontWeight: selected
                                        ? FontWeight.w900
                                        : FontWeight.w600,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      SizedBox(height: compactH ? 8 : 12),

                      // Carrusel horizontal de juegos con carátulas grandes
                      SizedBox(
                        height: carouselHeight,
                        child: games.isEmpty
                            ? Center(
                                child: Text(
                                  'Sin juegos indexados en ${console.shortName}.',
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              )
                            : ListView.separated(
                                key: ValueKey('console-games-${console.id}'),
                                controller: _gamesScrollCtrl,
                                scrollDirection: Axis.horizontal,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 16),
                                itemCount: games.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(width: 12),
                                itemBuilder: (_, idx) {
                                  final g = games[idx];
                                  final selected = idx == safeGameIdx;
                                  return GestureDetector(
                                    onTap: () {
                                      setState(() => _gameIndex = idx);
                                      _openGame(g);
                                    },
                                    child: AnimatedScale(
                                      scale: selected ? 1.0 : 0.93,
                                      duration:
                                          const Duration(milliseconds: 180),
                                      child: SizedBox(
                                        width: cardWidth,
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(
                                              child: Container(
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(14),
                                                  border: Border.all(
                                                    color: selected
                                                        ? accent
                                                        : Colors.white
                                                            .withValues(
                                                                alpha: 0.14),
                                                    width: selected ? 2.2 : 0.9,
                                                  ),
                                                  boxShadow: selected
                                                      ? [
                                                          BoxShadow(
                                                            color: accent
                                                                .withValues(
                                                                    alpha: 0.35),
                                                            blurRadius: 18,
                                                            offset: const Offset(
                                                                0, 6),
                                                          ),
                                                        ]
                                                      : null,
                                                ),
                                                clipBehavior: Clip.antiAlias,
                                                child: ArcadeBoxartCanvas(
                                                  game: g,
                                                  consoleColor: accent,
                                                  consoleShort:
                                                      console.shortName,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              g.title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: selected
                                                    ? Colors.white
                                                    : Colors.white70,
                                                fontSize: 11.5,
                                                fontWeight: selected
                                                    ? FontWeight.w800
                                                    : FontWeight.w600,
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
                      SizedBox(height: compactH ? 6 : 10),

                      // Barra inferior (Consola / RAM / Tier automático / Mods GTA SA)
                      Container(
                        key: const ValueKey('console-mode-bottom-bar'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.68),
                          border: Border(
                            top: BorderSide(
                              color: Colors.white.withValues(alpha: 0.12),
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Wrap(
                                spacing: 10,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    console.shortName.toUpperCase(),
                                    style: TextStyle(
                                      color: accent,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 1.0,
                                    ),
                                  ),
                                  Text(
                                    _ramLabel(),
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    'Tier: $autoTier',
                                    style: const TextStyle(
                                      color: Color(0xFF6EE7B7),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isPs2 || hasGtaSa)
                              InkWell(
                                onTap: _openGtaSaModsSheet,
                                borderRadius: BorderRadius.circular(10),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.extension_rounded,
                                        size: 14,
                                        color: Color(0xFF93C5FD),
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        compactW ? 'Mods' : 'Mods GTA SA',
                                        style: const TextStyle(
                                          color: Color(0xFF93C5FD),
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
                    ],
                  );
                },
              ),
            ),

            // ── Píldora flotante global de descargas de mods ───────────────
            const Positioned(
              bottom: 52,
              left: 0,
              right: 0,
              child: Center(child: ArcadeModDownloadPill()),
            ),
          ],
        ),
      ),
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
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: accent,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

/// Sheet oscuro integrado para gestionar/descargar mods GTA SA sin salir
/// del Modo Consola (y sin bloquear el cierre ni perder el progreso global).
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
                    maxHeight: MediaQuery.of(context).size.height * 0.52,
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: items.length,
                    itemBuilder: (_, idx) {
                      final item = items[idx];
                      final st = store.stateFor(item);
                      final isDl =
                          st == ArcadeModStoreInstallState.downloading;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 7),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.09),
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
                                        style: const TextStyle(
                                          color: Colors.white60,
                                          fontSize: 10.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (st == ArcadeModStoreInstallState.installed)
                                  const Icon(
                                    Icons.check_circle_rounded,
                                    color: Color(0xFF10B981),
                                    size: 20,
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
