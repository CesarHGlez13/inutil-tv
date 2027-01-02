import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/arcade_catalog_service.dart';
import '../services/arcade_console_profiles.dart';
import '../services/arcade_device_kind_service.dart';
import '../services/arcade_emulator_manager_service.dart';
import '../services/arcade_game_mode_service.dart';
import '../services/arcade_mod_store_service.dart';
import '../services/arcade_native_retro_service.dart';
import '../services/arcade_ps2_mods_service.dart';
import '../services/artwork_cache_service.dart';
import '../widgets/arcade/arcade_console_showcase.dart';
import '../widgets/arcade/arcade_mod_download_pill.dart';
import '../widgets/arcade_detail_modal.dart';
import '../widgets/arcade_poster_card.dart';
import '../widgets/fast_artwork.dart';

enum _ConsoleGameFilter { all, spanish, multiplayer, offline }

/// Modo Consola full-screen inspirado en Batocera (`Art Book Next` / `Carbon`)
/// y consolas portátiles R36S (`ArkOS` / `ES-DE` / `Daijisho`):
/// - Dos vistas auténticas de sistema operativo de consola:
///   1) **Wheel de Sistemas** (carrusel panorámico con arte full-bleed, wordmark
///      por consola, conteo real y tira de destacados).
///   2) **Biblioteca Art Book Next** optimizada por separado para:
///      • **Horizontal (TV / R36S / Tablet):** Showcase hero izquierda + carrusel
///        de carátulas o lista EmulationStation a la derecha, búsqueda en vivo y
///        filtros rápidos.
///      • **Vertical (Teléfono):** Escenario hero cinematográfico full-width arriba
///        con carátula flotante + botón JUGAR, filtros rápidos y coverflow táctil
///        (o lista R36S) abajo + dock de consolas fijo.
/// - Navegación completa por D-pad / mando Bluetooth / teclado / táctil.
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
  final _emulatorManager = ArcadeEmulatorManagerService.instance;
  final _gameModeSvc = ArcadeGameModeService.instance;
  final _focusNode = FocusNode();
  final _gamesScrollCtrl = ScrollController();
  final _filterScrollCtrl = ScrollController();
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final GlobalKey _filterRowKey = GlobalKey();
  final Map<int, GlobalKey> _filterChipKeys = <int, GlobalKey>{};
  PageController? _systemPageCtrl;

  static const double _listRowExtent = 56.0;
  double _lastGameCardWidth = 152.0;
  double _lastGameCardStride = 166.0;

  ArcadeDeviceTier _deviceTier = const ArcadeDeviceTier();
  // 0 = Todos; 1.._consoles.length = consola específica (_consoles[idx - 1]).
  int _filterIndex = 1;
  int _gameIndex = 0;
  int _wheelIndex = 0;
  bool _showSystemWheel = false;
  bool _listViewMode = false;
  bool _searchOpen = false;
  String _searchQuery = '';
  _ConsoleGameFilter _quickFilter = _ConsoleGameFilter.all;
  bool _lastIsPortrait = false;
  late DateTime _now;
  Timer? _clockTimer;

  ArcadeDeviceKind get _deviceKind =>
      widget.deviceKindOverride ?? _deviceKindSvc.current;

  Set<String>? get _abiSupportedConsoles => widget.deviceKindOverride != null
      ? null
      : _emulatorManager.abiSupportedConsoleIdsOrNull;

  List<ArcadeConsole> get _consoles => ArcadeCatalogService.consolesForDevice(
        _deviceKind,
        abiSupportedConsoleIds: _abiSupportedConsoles,
      );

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

  List<ArcadeGame> _gamesForConsole(String consoleId) {
    final seen = <String>{};
    final out = <ArcadeGame>[];
    final classics = ArcadeCatalogService.catalogClassicsForDevice(
      _deviceKind,
      abiSupportedConsoleIds: _abiSupportedConsoles,
    );
    for (final g in classics) {
      if (g.consoleId == consoleId && seen.add(g.id)) {
        out.add(g);
      }
    }
    for (final g in _catalog.cachedGamesForConsole(consoleId)) {
      if (g.consoleId == consoleId && seen.add(g.id)) {
        out.add(g);
      }
    }
    return out;
  }

  String? _cachedGamesKey;
  List<ArcadeGame> _cachedGames = const [];

  List<ArcadeGame> _gamesForActiveFilter() {
    final key =
        '${_catalog.catalogVersion}|${_emulatorManager.installedFilterVersion}|'
        '${_deviceKind.isTv}|${_deviceKind.totalRamGb}|'
        '$_filterIndex|$_searchQuery|${_quickFilter.index}';
    if (_cachedGamesKey == key) return _cachedGames;
    final seen = <String>{};
    final raw = <ArcadeGame>[];
    final classics = ArcadeCatalogService.catalogClassicsForDevice(
      _deviceKind,
      abiSupportedConsoleIds: _abiSupportedConsoles,
    );
    if (_isAllFilter) {
      final allowedIds = _consoles.map((c) => c.id).toSet();
      for (final g in classics) {
        if (allowedIds.contains(g.consoleId) && seen.add(g.id)) {
          raw.add(g);
        }
      }
      for (final c in _consoles) {
        for (final g in _catalog.cachedGamesForConsole(c.id)) {
          if (seen.add(g.id)) raw.add(g);
        }
      }
    } else {
      raw.addAll(_gamesForConsole(_selectedConsole.id));
    }

    final q = _searchQuery.trim().toLowerCase();
    final filtered = raw.where((g) {
      if (q.isNotEmpty) {
        final match = g.title.toLowerCase().contains(q) ||
            g.genre.toLowerCase().contains(q) ||
            g.year.contains(q);
        if (!match) return false;
      }
      switch (_quickFilter) {
        case _ConsoleGameFilter.all:
          return true;
        case _ConsoleGameFilter.spanish:
          return g.isSpanish;
        case _ConsoleGameFilter.multiplayer:
          return g.isMultiplayer;
        case _ConsoleGameFilter.offline:
          return _catalog.isDownloaded(g);
      }
    }).toList();
    _cachedGamesKey = key;
    _cachedGames = filtered;
    return filtered;
  }

  @override
  void initState() {
    super.initState();
    _now = DateTime.now();
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    _deviceTier = widget.deviceTierOverride ?? const ArcadeDeviceTier();
    final consoles = _consoles;
    if (widget.initialConsoleId == 'all' || widget.initialConsoleId == 'todos') {
      _filterIndex = _allFilterIndex;
      _wheelIndex = 0;
      _showSystemWheel = false;
    } else if (widget.initialConsoleId != null) {
      final idx = consoles.indexWhere((c) => c.id == widget.initialConsoleId);
      _wheelIndex = idx >= 0 ? idx : 0;
      _filterIndex = idx >= 0 ? idx + 1 : (consoles.isEmpty ? 0 : 1);
      _showSystemWheel = false;
    } else {
      // Al entrar desde el botón "Modo consola" sin consola forzada, abrir en
      // el icónico Wheel de Sistemas estilo Batocera / R36S.
      final ps2Idx = consoles.indexWhere((c) => c.id == 'ps2');
      _wheelIndex = ps2Idx >= 0 ? ps2Idx : 0;
      _filterIndex = ps2Idx >= 0 ? ps2Idx + 1 : (consoles.isEmpty ? 0 : 1);
      _showSystemWheel = true;
    }
    _catalog.addListener(_onStateChanged);
    _deviceKindSvc.addListener(_onStateChanged);
    _emulatorManager.addListener(_onStateChanged);
    _gameModeSvc.addListener(_onStateChanged);
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    unawaited(_gameModeSvc.enterMenu(incrementDepth: true, immersive: true));
    if (widget.deviceKindOverride == null) {
      unawaited(_deviceKindSvc.getDeviceKind());
      unawaited(_emulatorManager.initialize(refreshManifest: true));
    }
    if (widget.deviceTierOverride == null) {
      unawaited(_loadDeviceTier());
    }
    if (!_isAllFilter && consoles.isNotEmpty) {
      unawaited(_ensureConsoleCatalog(_selectedConsole.id));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _scrollFilterChipIntoView(
          _showSystemWheel ? (_wheelIndex + 1) : _filterIndex,
          jump: true,
        );
      }
    });
  }

  Future<void> _loadDeviceTier() async {
    try {
      final tier = await ArcadeNativeRetroService().getDeviceTier();
      if (mounted) setState(() => _deviceTier = tier);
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
      if (maxIdx > 0 && _wheelIndex >= maxIdx) _wheelIndex = 0;
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _catalog.removeListener(_onStateChanged);
    _deviceKindSvc.removeListener(_onStateChanged);
    _emulatorManager.removeListener(_onStateChanged);
    _gameModeSvc.removeListener(_onStateChanged);
    unawaited(
      _gameModeSvc.exitArcade(decrementDepth: true, decrementImmersive: true),
    );
    if (!_gameModeSvc.isImmersiveActive) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    _focusNode.dispose();
    _gamesScrollCtrl.dispose();
    _filterScrollCtrl.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _systemPageCtrl?.dispose();
    super.dispose();
  }

  GlobalKey _keyForFilterChip(int idx) =>
      _filterChipKeys.putIfAbsent(idx, () => GlobalKey());

  void _scrollFilterChipIntoView(int filterIdx, {bool jump = false}) {
    if (filterIdx == _allFilterIndex) return;

    void applyScroll() {
      if (!mounted || !_filterScrollCtrl.hasClients) return;
      final chipBox = _filterChipKeys[filterIdx]
          ?.currentContext
          ?.findRenderObject() as RenderBox?;
      final rowBox =
          _filterRowKey.currentContext?.findRenderObject() as RenderBox?;
      if (chipBox == null || rowBox == null || !chipBox.hasSize) return;
      final dxInRow = chipBox.localToGlobal(Offset.zero, ancestor: rowBox).dx;
      final chipW = chipBox.size.width;
      final pos = _filterScrollCtrl.position;
      final viewport = pos.viewportDimension;
      final target = (dxInRow + 4.0 - (viewport - chipW) / 2)
          .clamp(0.0, pos.maxScrollExtent);
      if (jump) {
        _filterScrollCtrl.jumpTo(target);
      } else {
        _filterScrollCtrl.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    }

    if (_filterScrollCtrl.hasClients &&
        _filterChipKeys[filterIdx]?.currentContext != null &&
        _filterRowKey.currentContext != null) {
      applyScroll();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => applyScroll());
    }
  }

  void _scrollGameIntoView(int idx, {bool jump = false}) {
    if (!_gamesScrollCtrl.hasClients) return;
    final pos = _gamesScrollCtrl.position;
    final viewport = pos.viewportDimension;
    final double target;
    if (_listViewMode) {
      target = (6.0 + idx * _listRowExtent - (viewport - _listRowExtent) / 2)
          .clamp(0.0, pos.maxScrollExtent);
    } else {
      target = (16.0 +
              idx * _lastGameCardStride -
              (viewport - _lastGameCardWidth) / 2)
          .clamp(0.0, pos.maxScrollExtent);
    }
    if (jump) {
      _gamesScrollCtrl.jumpTo(target);
    } else {
      _gamesScrollCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
  }

  PageController _ensureWheelController(double viewportFraction) {
    final targetPage =
        _wheelIndex.clamp(0, (_consoles.length - 1).clamp(0, 99));
    final existing = _systemPageCtrl;
    if (existing != null &&
        (existing.viewportFraction - viewportFraction).abs() < 0.01) {
      if (existing.hasClients) {
        final cur = existing.page?.round();
        if (cur != null && cur != targetPage) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && existing.hasClients) {
              existing.jumpToPage(targetPage);
            }
          });
        }
        return existing;
      }
      if (existing.initialPage == targetPage) {
        return existing;
      }
    }
    existing?.dispose();
    final ctrl = PageController(
      initialPage: targetPage,
      viewportFraction: viewportFraction,
    );
    _systemPageCtrl = ctrl;
    return ctrl;
  }

  void _selectFilterIndex(int nextIndex, {bool closeWheel = false}) {
    final totalFilters = _consoles.length + 1;
    final wrapped = (nextIndex % totalFilters + totalFilters) % totalFilters;
    HapticFeedback.selectionClick();
    setState(() {
      _filterIndex = wrapped;
      _gameIndex = 0;
      _quickFilter = _ConsoleGameFilter.all;
      if (wrapped > 0) _wheelIndex = wrapped - 1;
      if (closeWheel) _showSystemWheel = false;
    });
    if (_gamesScrollCtrl.hasClients) {
      _gamesScrollCtrl.jumpTo(0);
    }
    _scrollFilterChipIntoView(wrapped);
    if (wrapped != _allFilterIndex) {
      unawaited(_ensureConsoleCatalog(_selectedConsole.id));
    }
  }

  void _cycleConsoleOnly(int delta) {
    final list = _consoles;
    if (list.isEmpty) return;
    if (_showSystemWheel) {
      final next = ((_wheelIndex + delta) % list.length + list.length) % list.length;
      HapticFeedback.selectionClick();
      setState(() {
        _wheelIndex = next;
        _filterIndex = next + 1;
        _gameIndex = 0;
      });
      if (_systemPageCtrl?.hasClients == true) {
        _systemPageCtrl!.animateToPage(
          next,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
      }
      _scrollFilterChipIntoView(next + 1);
      unawaited(_ensureConsoleCatalog(list[next].id));
      return;
    }
    final currentConsolePos =
        _isAllFilter ? (delta > 0 ? -1 : 0) : _filterIndex - 1;
    final wrapped =
        ((currentConsolePos + delta) % list.length + list.length) % list.length;
    _selectFilterIndex(wrapped + 1);
  }

  void _enterSystemFromWheel(int idx) {
    if (_consoles.isEmpty) return;
    final safe = idx.clamp(0, _consoles.length - 1);
    _selectFilterIndex(safe + 1, closeWheel: true);
  }

  void _selectGameIndex(int nextIndex, List<ArcadeGame> games) {
    if (games.isEmpty) return;
    final clamped = nextIndex.clamp(0, games.length - 1);
    if (clamped == _gameIndex) return;
    HapticFeedback.selectionClick();
    setState(() => _gameIndex = clamped);
    _scrollGameIntoView(clamped);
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
    if (_searchFocus.hasFocus) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        setState(() {
          _searchOpen = false;
          _searchQuery = '';
          _searchCtrl.clear();
        });
        _focusNode.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;

    if (_showSystemWheel) {
      if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.gameButtonLeft1) {
        _cycleConsoleOnly(-1);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.gameButtonRight1) {
        _cycleConsoleOnly(1);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.space ||
          key == LogicalKeyboardKey.gameButtonA) {
        _enterSystemFromWheel(_wheelIndex);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.goBack ||
          key == LogicalKeyboardKey.gameButtonB) {
        Navigator.of(context).pop();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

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
    if (key == LogicalKeyboardKey.gameButtonY) {
      setState(() => _listViewMode = !_listViewMode);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.gameButtonX || key == LogicalKeyboardKey.slash) {
      setState(() => _searchOpen = !_searchOpen);
      return KeyEventResult.handled;
    }

    if (_listViewMode) {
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
    } else if (_lastIsPortrait) {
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
    final formatted = gb == gb.roundToDouble()
        ? gb.round().toString()
        : gb.toStringAsFixed(1);
    return '$formatted GB RAM';
  }

  String _clockLabel() {
    final h = _now.hour.toString().padLeft(2, '0');
    final m = _now.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  Color _onColor(Color bg) =>
      bg.computeLuminance() > 0.52 ? const Color(0xFF0A0D12) : Colors.white;

  /// Garantiza contraste AA/AAA para textos e iconos de acento sobre fondo OLED oscuro.
  static Color _readableAccent(Color c) {
    final hsl = HSLColor.fromColor(c);
    if (hsl.lightness >= 0.70) return c;
    return hsl
        .withLightness(0.75)
        .withSaturation((hsl.saturation * 0.92).clamp(0.42, 1.0))
        .toColor();
  }

  /// Proporción natural de carátula por consola (cajas cuadradas ~1:1 vs verticales 2:3).
  static double _boxAspectForConsole(String id) {
    switch (id) {
      case 'gba':
      case 'gb':
      case 'gbc':
      case 'ps1':
      case 'dc':
      case 'nds':
        return 0.96;
      case 'snes':
      case 'n64':
        return 0.74;
      default:
        return 0.71;
    }
  }

  static String _manufacturerFor(String id) {
    switch (id) {
      case 'ps2':
      case 'ps1':
      case 'psp':
        return 'SONY';
      case 'wii':
      case 'wiiu':
      case 'switch':
      case 'gc':
      case '3ds':
      case 'nds':
      case 'n64':
      case 'snes':
      case 'gba':
      case 'nes':
      case 'gbc':
      case 'gb':
        return 'NINTENDO';
      case 'xbox':
      case 'xbox360':
        return 'MICROSOFT';
      case 'dc':
      case 'saturn':
      case 'md':
        return 'SEGA';
      case 'arcade':
        return 'ARCADE';
      default:
        return 'RETRO';
    }
  }

  @override
  Widget build(BuildContext context) {
    final consoles = _consoles;
    final games = _gamesForActiveFilter();
    final safeGameIdx =
        games.isEmpty ? 0 : _gameIndex.clamp(0, games.length - 1);
    final activeGame = games.isEmpty ? null : games[safeGameIdx];

    final wheelConsole = consoles.isEmpty
        ? ArcadeCatalogService.consoleById('snes')
        : consoles[_wheelIndex.clamp(0, consoles.length - 1)];
    final heroConsole = _showSystemWheel
        ? wheelConsole
        : (_isAllFilter
            ? (activeGame != null
                ? _consoleForGame(activeGame)
                : _selectedConsole)
            : _selectedConsole);
    final accent = _showSystemWheel
        ? Color(wheelConsole.accentHex)
        : (_isAllFilter
            ? (activeGame != null
                ? Color(heroConsole.accentHex)
                : const Color(0xFF0094FF))
            : Color(heroConsole.accentHex));

    final profile = ArcadeConsoleProfiles.findAny(heroConsole.id) ??
        ArcadeConsoleProfiles.byId(heroConsole.id);
    final effectiveTier = _gameModeSvc.applyToDeviceTier(_deviceTier);
    final autoTier = ArcadeConsoleProfiles.perfTierLabel(
      profile.perfTierForDevice(effectiveTier),
    );
    final bgArtUrl = (!_showSystemWheel &&
            activeGame != null &&
            activeGame.backdropUrl.isNotEmpty)
        ? activeGame.backdropUrl
        : (ArcadeConsoleShowcase.backdropUrlForConsole(heroConsole.id) ??
            ArcadeConsoleShowcase.artworkUrlForConsole(heroConsole.id));
    final hasGtaSa = games.any((g) => g.id == 'ps2_gta_sa');
    final showModsBtn = heroConsole.id == 'ps2' || hasGtaSa;

    return PopScope(
      canPop: _showSystemWheel,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_showSystemWheel) {
          setState(() => _showSystemWheel = true);
          _scrollFilterChipIntoView(_wheelIndex + 1);
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF000000),
      body: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // ── Fondo OLED cinematográfico estilo Art Book Next / R36S ─────
            AnimatedContainer(
              duration: const Duration(milliseconds: 380),
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.35, -0.40),
                  radius: 1.45,
                  colors: [
                    accent.withValues(alpha: 0.34),
                    const Color(0xFF090D16),
                    const Color(0xFF000000),
                  ],
                ),
              ),
            ),
            if (bgArtUrl != null && bgArtUrl.isNotEmpty)
              Positioned.fill(
                child: RepaintBoundary(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 420),
                    layoutBuilder: (currentChild, previousChildren) => Stack(
                      fit: StackFit.expand,
                      children: [
                        ...previousChildren,
                        if (currentChild != null) currentChild,
                      ],
                    ),
                    child: SizedBox.expand(
                      key: ValueKey(
                        'console-bg-${heroConsole.id}-${_showSystemWheel ? 'wheel' : activeGame?.id ?? 'none'}',
                      ),
                      child: Opacity(
                        opacity: _showSystemWheel ? 0.34 : 0.28,
                        child: ImageFiltered(
                          imageFilter: ImageFilter.blur(
                            sigmaX: _showSystemWheel ? 14 : 20,
                            sigmaY: _showSystemWheel ? 14 : 20,
                          ),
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
                ),
              ),
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0xC2000000),
                      Color(0x4A05070D),
                      Color(0xC904060B),
                      Color(0xFA000000),
                    ],
                    stops: [0.0, 0.32, 0.72, 1.0],
                  ),
                ),
              ),
            ),

            // ── Cuerpo responsive full-bleed inmersivo (sin barras de sistema) ─
            LayoutBuilder(
              builder: (context, constraints) {
                final viewPad = MediaQuery.paddingOf(context);
                final maxW = constraints.maxWidth;
                final maxH = constraints.maxHeight;
                final isPortrait = maxW < 560;
                _lastIsPortrait = isPortrait;
                final isCompactH = maxH < 520;
                final bodyW = (maxW - viewPad.left - viewPad.right)
                    .clamp(240.0, maxW);

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildTopBar(
                      consoles: consoles,
                      heroConsole: heroConsole,
                      accent: accent,
                      autoTier: autoTier,
                      showModsBtn: showModsBtn,
                      isNarrow: bodyW < (showModsBtn ? 820 : 720),
                      isCompactH: isCompactH,
                      activeIndex: safeGameIdx,
                      gameCount: games.length,
                      insetLeft: viewPad.left,
                      insetRight: viewPad.right,
                      insetTop: isPortrait ? viewPad.top : 0,
                    ),
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          left: viewPad.left,
                          right: viewPad.right,
                        ),
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 260),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          child: _showSystemWheel
                              ? _buildSystemWheelView(
                                  key: const ValueKey('console-wheel-view'),
                                  consoles: consoles,
                                  wheelConsole: wheelConsole,
                                  accent: accent,
                                  autoTier: autoTier,
                                  isPortrait: isPortrait,
                                  isCompactH: isCompactH,
                                  maxW: bodyW,
                                  maxH: maxH,
                                )
                              : _buildLibraryView(
                                  key: const ValueKey('console-library-view'),
                                  consoles: consoles,
                                  heroConsole: heroConsole,
                                  games: games,
                                  safeGameIdx: safeGameIdx,
                                  activeGame: activeGame,
                                  accent: accent,
                                  autoTier: autoTier,
                                  showModsBtn: showModsBtn,
                                  isPortrait: isPortrait,
                                  isCompactH: isCompactH,
                                ),
                        ),
                      ),
                    ),
                    _buildBottomFilterBar(
                      consoles: consoles,
                      isWide: bodyW >= 780,
                      isCompactH: isCompactH,
                      insetLeft: viewPad.left,
                      insetRight: viewPad.right,
                      insetBottom: isPortrait ? viewPad.bottom : 0,
                    ),
                  ],
                );
              },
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
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  //  BARRA SUPERIOR ESTILO CONSOLA OS (Batocera / R36S / Switch)
  // ═══════════════════════════════════════════════════════════════════════════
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
    double insetLeft = 0,
    double insetRight = 0,
    double insetTop = 0,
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
                color: const Color(0xFF3B82F6).withValues(alpha: 0.46),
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
        (isNarrow ? 8 : 14) + insetLeft,
        (isCompactH ? 4 : 7) + insetTop,
        (isNarrow ? 10 : 16) + insetRight,
        isCompactH ? 4 : 7,
      ),
      decoration: BoxDecoration(
        color: const Color(0xC206090F),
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
              const SizedBox(width: 6),
              // Botón conmutador Wheel de Sistemas ↔ Biblioteca
              InkWell(
                key: const ValueKey('console-mode-systems-toggle'),
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _showSystemWheel = !_showSystemWheel);
                  _scrollFilterChipIntoView(
                    _showSystemWheel ? (_wheelIndex + 1) : _filterIndex,
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: _showSystemWheel
                        ? accent.withValues(alpha: 0.24)
                        : Colors.white.withValues(alpha: 0.07),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _showSystemWheel
                          ? accent.withValues(alpha: 0.65)
                          : Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _showSystemWheel
                            ? Icons.grid_view_rounded
                            : Icons.view_carousel_rounded,
                        size: 14,
                        color: _showSystemWheel
                            ? _readableAccent(accent)
                            : Colors.white,
                      ),
                      if (!isNarrow) ...[
                        const SizedBox(width: 5),
                        Text(
                          _showSystemWheel ? 'Biblioteca' : 'Sistemas',
                          style: TextStyle(
                            color: _showSystemWheel
                                ? _readableAccent(accent)
                                : Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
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
                            color: _readableAccent(accent),
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: accent.withValues(alpha: 0.8),
                                blurRadius: 8,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            _showSystemWheel
                                ? 'CONSOLE OS · SISTEMAS'
                                : (_isAllFilter
                                    ? 'MODO CONSOLA · TODOS'
                                    : 'MODO CONSOLA · ${heroConsole.shortName.toUpperCase()}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: _readableAccent(accent),
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.3,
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
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(10),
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
                if (!_showSystemWheel && gameCount > 0)
                  Text(
                    '${activeIndex + 1}/$gameCount',
                    style: const TextStyle(
                      color: Colors.white60,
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

  // ═══════════════════════════════════════════════════════════════════════════
  //  VISTA 1: WHEEL DE SISTEMAS (BATOCERA / R36S ARKOS HOME)
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildSystemWheelView({
    required Key key,
    required List<ArcadeConsole> consoles,
    required ArcadeConsole wheelConsole,
    required Color accent,
    required String autoTier,
    required bool isPortrait,
    required bool isCompactH,
    required double maxW,
    required double maxH,
  }) {
    final wheelFraction = isPortrait ? 0.78 : (maxW > 1100 ? 0.40 : 0.52);
    final pageCtrl = _ensureWheelController(wheelFraction);
    final wheelGames = _gamesForConsole(wheelConsole.id);

    return Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // ── Carrusel panorámico de consolas ───────────────────────────────
        Expanded(
          flex: isPortrait ? 56 : (isCompactH ? 55 : 60),
          child: Padding(
            padding: EdgeInsets.only(top: isCompactH ? 4 : 12),
            child: Stack(
              alignment: Alignment.center,
              children: [
                PageView.builder(
                  key: const ValueKey('console-system-wheel-pager'),
                  controller: pageCtrl,
                  clipBehavior: Clip.none,
                  itemCount: consoles.length,
                  onPageChanged: (idx) {
                    HapticFeedback.selectionClick();
                    setState(() {
                      _wheelIndex = idx;
                      _filterIndex = idx + 1;
                      _gameIndex = 0;
                    });
                    _scrollFilterChipIntoView(idx + 1);
                    unawaited(_ensureConsoleCatalog(consoles[idx].id));
                  },
                  itemBuilder: (context, idx) {
                    final c = consoles[idx];
                    final focused = idx == _wheelIndex;
                    final cAccent = Color(c.accentHex);
                    final cGames = _gamesForConsole(c.id);
                    final art =
                        ArcadeConsoleShowcase.backdropUrlForConsole(c.id) ??
                            ArcadeConsoleShowcase.artworkUrlForConsole(c.id);
                    final box = ArcadeConsoleShowcase.artworkUrlForConsole(c.id);
                    final isLandscapeBox = c.id == 'snes' || c.id == 'n64';
                    final boxH = isLandscapeBox
                        ? (isCompactH ? 58.0 : 74.0)
                        : (isCompactH ? 70.0 : 92.0);
                    final boxW = isLandscapeBox
                        ? (boxH * 1.42)
                        : (boxH * _boxAspectForConsole(c.id))
                            .clamp(52.0, isCompactH ? 74.0 : 92.0);
                    return Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: isPortrait ? 8 : 10,
                        vertical: isCompactH ? 8 : 12,
                      ),
                      child: GestureDetector(
                        key: ValueKey('system-wheel-card-${c.id}'),
                        onTap: () {
                          if (focused) {
                            _enterSystemFromWheel(idx);
                          } else {
                            pageCtrl.animateToPage(
                              idx,
                              duration: const Duration(milliseconds: 280),
                              curve: Curves.easeOutCubic,
                            );
                          }
                        },
                        child: AnimatedScale(
                          scale: focused ? 1.0 : 0.88,
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          child: AnimatedOpacity(
                            opacity: focused ? 1.0 : 0.56,
                            duration: const Duration(milliseconds: 220),
                            child: Container(
                              decoration: BoxDecoration(
                                color: const Color(0xFF0A0E17),
                                borderRadius: BorderRadius.circular(20),
                                boxShadow: focused
                                    ? [
                                        BoxShadow(
                                          color: cAccent.withValues(alpha: 0.38),
                                          blurRadius: 18,
                                          offset: const Offset(0, 6),
                                        ),
                                      ]
                                    : null,
                              ),
                              foregroundDecoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: focused
                                      ? cAccent
                                      : Colors.white.withValues(alpha: 0.14),
                                  width: focused ? 2.2 : 1.0,
                                ),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(20),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    if (art != null && art.isNotEmpty)
                                      FastArtwork(
                                        url: art,
                                        tier: ArtworkTier.backdrop,
                                        fit: BoxFit.cover,
                                        errorWidget: const SizedBox.shrink(),
                                      ),
                                    DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [
                                            cAccent.withValues(alpha: 0.22),
                                            const Color(0x66060911),
                                            const Color(0xEA05070D),
                                            const Color(0xFA030509),
                                          ],
                                          stops: const [0.0, 0.35, 0.72, 1.0],
                                        ),
                                      ),
                                    ),
                                    // Carátula flotante emblemática arriba-derecha
                                    if (box != null && box.isNotEmpty)
                                      Positioned(
                                        right: 16,
                                        top: 14,
                                        child: Transform.rotate(
                                          angle: 0.06,
                                          child: Container(
                                            width: boxW,
                                            height: boxH,
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              boxShadow: [
                                                BoxShadow(
                                                  color: Colors.black
                                                      .withValues(alpha: 0.65),
                                                  blurRadius: 14,
                                                  offset: const Offset(0, 6),
                                                ),
                                              ],
                                            ),
                                            foregroundDecoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              border: Border.all(
                                                color: Colors.white
                                                    .withValues(alpha: 0.36),
                                                width: 1.0,
                                              ),
                                            ),
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              child: FastArtwork(
                                                url: box,
                                                tier: ArtworkTier.thumbnail,
                                                fit: BoxFit.cover,
                                                errorWidget:
                                                    const SizedBox.shrink(),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    Padding(
                                      padding: EdgeInsets.all(
                                          isCompactH ? 12 : 18),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 3,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: const Color(0xC8080B14),
                                                  borderRadius:
                                                      BorderRadius.circular(7),
                                                  border: Border.all(
                                                    color: cAccent.withValues(
                                                        alpha: 0.72),
                                                  ),
                                                ),
                                                child: Text(
                                                  '${_manufacturerFor(c.id)} · ${c.yearRange}',
                                                  style: TextStyle(
                                                    color: Colors.white
                                                        .withValues(alpha: 0.94),
                                                    fontSize: 9.5,
                                                    fontWeight: FontWeight.w900,
                                                    letterSpacing: 1.1,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const Spacer(),
                                          Padding(
                                            padding: EdgeInsets.only(
                                              right: focused ? 0 : 28,
                                            ),
                                            child: Text(
                                              c.fullName,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: isCompactH
                                                    ? 20
                                                    : (isPortrait ? 24 : 28),
                                                fontWeight: FontWeight.w900,
                                                letterSpacing: -0.6,
                                                height: 1.05,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 4,
                                            children: [
                                              _ConsoleMetaTag(
                                                label: '${cGames.length} juegos',
                                                accent: cAccent,
                                              ),
                                              _ConsoleMetaTag(
                                                label: ArcadeCatalogService
                                                    .consoleCoreName(c.id),
                                                accent: Colors.white70,
                                              ),
                                              if (focused)
                                                const _ConsoleMetaTag(
                                                  label: 'Listo sin config',
                                                  accent: Color(0xFF6EE7B7),
                                                ),
                                            ],
                                          ),
                                        ],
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
                // Flechas laterales suaves en horizontal
                if (!isPortrait && consoles.length > 1) ...[
                  Positioned(
                    left: 10,
                    child: IconButton(
                      key: const ValueKey('console-mode-prev-btn'),
                      onPressed: () => _cycleConsoleOnly(-1),
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black.withValues(alpha: 0.65),
                        foregroundColor: Colors.white,
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.18),
                        ),
                      ),
                      icon: const Icon(Icons.chevron_left_rounded, size: 26),
                    ),
                  ),
                  Positioned(
                    right: 10,
                    child: IconButton(
                      key: const ValueKey('console-mode-next-btn'),
                      onPressed: () => _cycleConsoleOnly(1),
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black.withValues(alpha: 0.65),
                        foregroundColor: Colors.white,
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.18),
                        ),
                      ),
                      icon: const Icon(Icons.chevron_right_rounded, size: 26),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),

        // ── Tira de destacados + botón EXPLORAR SISTEMA ───────────────────
        Expanded(
          flex: isPortrait ? 44 : (isCompactH ? 45 : 40),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              isPortrait ? 12 : 20,
              isCompactH ? 2 : 4,
              isPortrait ? 12 : 20,
              isCompactH ? 4 : 10,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Destacados en ${wheelConsole.shortName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: isCompactH ? 12.5 : 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      key: const ValueKey('console-wheel-enter-btn'),
                      onPressed: () => _enterSystemFromWheel(_wheelIndex),
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: _onColor(accent),
                        padding: EdgeInsets.symmetric(
                          horizontal: isCompactH ? 11 : 14,
                          vertical: isCompactH ? 4 : 8,
                        ),
                        minimumSize: Size(0, isCompactH ? 28 : 34),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: Icon(
                        Icons.sports_esports_rounded,
                        size: isCompactH ? 14 : 16,
                      ),
                      label: Text(
                        'EXPLORAR (${wheelGames.length})',
                        style: TextStyle(
                          fontSize: isCompactH ? 10.5 : 11.5,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: isCompactH ? 5 : 8),
                Expanded(
                  child: wheelGames.isEmpty
                      ? Center(
                          child: Text(
                            'Cargando catálogo de ${wheelConsole.fullName}…',
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        )
                      : LayoutBuilder(
                          builder: (context, stripBox) {
                            final availH = stripBox.maxHeight;
                            final boxAspect =
                                _boxAspectForConsole(wheelConsole.id);
                            // En horizontal compacto (teléfonos rotados), usar tarjetas
                            // horizontales estilo Steam Deck / Daijisho para evitar
                            // miniaturas aplastadas de 15px.
                            final useCompactHorizontalCards = availH < 118;
                            return ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: wheelGames.take(12).length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(width: 10),
                              itemBuilder: (_, i) {
                                final g = wheelGames[i];
                                if (useCompactHorizontalCards) {
                                  final thumbH = (availH - 12).clamp(40.0, 92.0);
                                  final thumbW = (thumbH * boxAspect)
                                      .clamp(34.0, 88.0);
                                  final downloaded = _catalog.isDownloaded(g);
                                  return GestureDetector(
                                    onTap: () => _openGame(g),
                                    child: Container(
                                      width: 210,
                                      padding: const EdgeInsets.all(5),
                                      decoration: BoxDecoration(
                                        color: const Color(0xCC0C101A),
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      foregroundDecoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: accent.withValues(alpha: 0.34),
                                          width: 1.0,
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          SizedBox(
                                            width: thumbW,
                                            height: thumbH,
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(7),
                                              child: DecoratedBox(
                                                decoration: const BoxDecoration(
                                                  color: Color(0xFF0A0D14),
                                                ),
                                                child: ArcadeBoxartCanvas(
                                                  game: g,
                                                  consoleColor: accent,
                                                  consoleShort:
                                                      wheelConsole.shortName,
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  g.title,
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 11,
                                                    height: 1.15,
                                                    fontWeight: FontWeight.w800,
                                                  ),
                                                ),
                                                const SizedBox(height: 3),
                                                Row(
                                                  children: [
                                                    Flexible(
                                                      child: Text(
                                                        g.year.isNotEmpty
                                                            ? '${g.genre} · ${g.year}'
                                                            : g.genre,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: const TextStyle(
                                                          color: Colors.white54,
                                                          fontSize: 9.5,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                        ),
                                                      ),
                                                    ),
                                                    if (downloaded) ...[
                                                      const SizedBox(width: 4),
                                                      const Icon(
                                                        Icons
                                                            .offline_pin_rounded,
                                                        size: 12,
                                                        color:
                                                            Color(0xFF34D399),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                }

                                // En vertical o TV: calcular ancho exacto a partir de
                                // la altura disponible y proporción natural de la consola
                                // para cero barras negras y cero recorte lateral.
                                final imgH = (availH - 22).clamp(90.0, 250.0);
                                final cardW = (imgH * boxAspect)
                                    .clamp(92.0, isPortrait ? 168.0 : 152.0);
                                return GestureDetector(
                                  onTap: () => _openGame(g),
                                  child: SizedBox(
                                    width: cardW,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: Container(
                                            decoration: BoxDecoration(
                                              color: const Color(0xFF0A0D14),
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                            ),
                                            foregroundDecoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                color: accent.withValues(
                                                    alpha: 0.38),
                                                width: 1.0,
                                              ),
                                            ),
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              child: ArcadeBoxartCanvas(
                                                game: g,
                                                consoleColor: accent,
                                                consoleShort:
                                                    wheelConsole.shortName,
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          g.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  //  VISTA 2: BIBLIOTECA ART BOOK NEXT / R36S (VERTICAL & HORIZONTAL SUBLIME)
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildLibraryView({
    required Key key,
    required List<ArcadeConsole> consoles,
    required ArcadeConsole heroConsole,
    required List<ArcadeGame> games,
    required int safeGameIdx,
    required ArcadeGame? activeGame,
    required Color accent,
    required String autoTier,
    required bool showModsBtn,
    required bool isPortrait,
    required bool isCompactH,
  }) {
    if (isPortrait) {
      // ── VERTICAL SUBLIME (Teléfono): Hero full-width arriba + filtros +
      //    Coverflow horizontal (o lista R36S) abajo. ¡Cero columnas apretadas!
      return Padding(
        key: key,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 46,
              child: _buildHeroBanner(
                heroConsole: heroConsole,
                activeGame: activeGame,
                gamesCount: games.length,
                accent: accent,
                autoTier: autoTier,
                isPortrait: true,
                isCompactH: isCompactH,
                canCycleConsoles: consoles.length > 1,
                showModsBtn: showModsBtn,
              ),
            ),
            const SizedBox(height: 8),
            _buildFilterAndSearchStrip(accent: accent, compact: true),
            const SizedBox(height: 6),
            Expanded(
              flex: 54,
              child: _buildCoverOrListStage(
                games: games,
                safeGameIdx: safeGameIdx,
                accent: accent,
                isPortrait: true,
              ),
            ),
          ],
        ),
      );
    }

    // ── HORIZONTAL SUBLIME (TV / R36S 640×480 / 1280×720 / 1920×1080) ──────
    return Padding(
      key: key,
      padding: EdgeInsets.fromLTRB(
        16,
        isCompactH ? 6 : 10,
        16,
        isCompactH ? 6 : 10,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Izquierda: Showcase cinematográfico del juego y consola
          Expanded(
            flex: 45,
            child: _buildHeroBanner(
              heroConsole: heroConsole,
              activeGame: activeGame,
              gamesCount: games.length,
              accent: accent,
              autoTier: autoTier,
              isPortrait: false,
              isCompactH: isCompactH,
              canCycleConsoles: consoles.length > 1,
              showModsBtn: showModsBtn,
            ),
          ),
          const SizedBox(width: 14),
          // Derecha: Barra rápida de filtros/búsqueda + Coverflow o Lista R36S
          Expanded(
            flex: 55,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildFilterAndSearchStrip(accent: accent, compact: isCompactH),
                SizedBox(height: isCompactH ? 6 : 10),
                Expanded(
                  child: _buildCoverOrListStage(
                    games: games,
                    safeGameIdx: safeGameIdx,
                    accent: accent,
                    isPortrait: false,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterAndSearchStrip({
    required Color accent,
    required bool compact,
  }) {
    return SizedBox(
      height: compact ? 32 : 36,
      child: Row(
        children: [
          if (_searchOpen)
            Expanded(
              child: Container(
                height: compact ? 32 : 36,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: accent.withValues(alpha: 0.65)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.search_rounded, size: 15, color: accent),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TextField(
                        key: const ValueKey('console-mode-search-input'),
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        autofocus: true,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                        decoration: const InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          hintText: 'Buscar juego...',
                          hintStyle: TextStyle(
                            color: Colors.white38,
                            fontSize: 12,
                          ),
                        ),
                        onChanged: (v) => setState(() {
                          _searchQuery = v;
                          _gameIndex = 0;
                        }),
                      ),
                    ),
                    GestureDetector(
                      onTap: () {
                        setState(() {
                          _searchOpen = false;
                          _searchQuery = '';
                          _searchCtrl.clear();
                          _gameIndex = 0;
                        });
                        _focusNode.requestFocus();
                      },
                      child: const Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: Colors.white70,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            InkWell(
              key: const ValueKey('console-mode-search-btn'),
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _searchOpen = true),
              child: Container(
                height: compact ? 32 : 36,
                padding: const EdgeInsets.symmetric(horizontal: 9),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.12),
                  ),
                ),
                child: const Icon(
                  Icons.search_rounded,
                  size: 16,
                  color: Colors.white70,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final entry in const [
                    (_ConsoleGameFilter.all, 'Catálogo'),
                    (_ConsoleGameFilter.spanish, 'Español'),
                    (_ConsoleGameFilter.multiplayer, 'Multi'),
                    (_ConsoleGameFilter.offline, 'Offline'),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          setState(() {
                            _quickFilter = entry.$1;
                            _gameIndex = 0;
                          });
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _quickFilter == entry.$1
                                ? accent.withValues(alpha: 0.28)
                                : Colors.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: _quickFilter == entry.$1
                                  ? accent.withValues(alpha: 0.78)
                                  : Colors.white.withValues(alpha: 0.11),
                            ),
                          ),
                          child: Text(
                            entry.$2,
                            style: TextStyle(
                              color: _quickFilter == entry.$1
                                  ? Colors.white
                                  : Colors.white60,
                              fontSize: 11,
                              fontWeight: _quickFilter == entry.$1
                                  ? FontWeight.w900
                                  : FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(width: 6),
          InkWell(
            key: const ValueKey('console-mode-view-toggle'),
            borderRadius: BorderRadius.circular(10),
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _listViewMode = !_listViewMode);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _scrollGameIntoView(_gameIndex, jump: true);
              });
            },
            child: Container(
              height: compact ? 32 : 36,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(
                color: _listViewMode
                    ? accent.withValues(alpha: 0.22)
                    : Colors.white.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _listViewMode
                      ? accent.withValues(alpha: 0.65)
                      : Colors.white.withValues(alpha: 0.12),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _listViewMode
                        ? Icons.view_carousel_rounded
                        : Icons.format_list_bulleted_rounded,
                    size: 15,
                    color: _listViewMode
                        ? _readableAccent(accent)
                        : Colors.white70,
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 4),
                    Text(
                      _listViewMode ? 'Carátulas' : 'Lista',
                      style: TextStyle(
                        color: _listViewMode
                            ? _readableAccent(accent)
                            : Colors.white70,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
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
    required bool isPortrait,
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
    final consoleTitle =
        _isAllFilter ? 'Todos los sistemas' : heroConsole.fullName;
    final pad = isPortrait ? 12.0 : (isCompactH ? 13.0 : 18.0);
    final downloaded = activeGame != null && _catalog.isDownloaded(activeGame);

    final heroRadius = isPortrait ? 18.0 : 20.0;
    return Container(
      key: const ValueKey('console-mode-hero-banner'),
      decoration: BoxDecoration(
        color: const Color(0xFF0A0E16),
        borderRadius: BorderRadius.circular(heroRadius),
        boxShadow: [
          BoxShadow(
            color: accent.withValues(alpha: 0.22),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(heroRadius),
        border: Border.all(
          color: accent.withValues(alpha: 0.50),
          width: 1.4,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(heroRadius),
        child: Stack(
        fit: StackFit.expand,
        children: [
          if (activeGame != null)
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              layoutBuilder: (currentChild, previousChildren) => Stack(
                fit: StackFit.expand,
                children: [
                  ...previousChildren,
                  if (currentChild != null) currentChild,
                ],
              ),
              child: SizedBox.expand(
                key: ValueKey('hero-art-${heroConsole.id}-${activeGame.id}'),
                child: ArcadeBoxartCanvas(
                  game: activeGame,
                  consoleColor: accent,
                  consoleShort: heroConsole.shortName,
                  preferBackdrop: true,
                  showFallbackTitle: false,
                ),
              ),
            )
          else if (bannerArt != null && bannerArt.isNotEmpty)
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              layoutBuilder: (currentChild, previousChildren) => Stack(
                fit: StackFit.expand,
                children: [
                  ...previousChildren,
                  if (currentChild != null) currentChild,
                ],
              ),
              child: SizedBox.expand(
                key: ValueKey('hero-art-${heroConsole.id}-none'),
                child: FastArtwork(
                  url: bannerArt,
                  tier: ArtworkTier.backdrop,
                  fit: BoxFit.cover,
                  errorWidget: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          accent.withValues(alpha: 0.42),
                          const Color(0xFF0B0E17),
                        ],
                      ),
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
                    accent.withValues(alpha: 0.42),
                    const Color(0xFF0B0E17),
                  ],
                ),
              ),
            ),

          // Scrim cinematográfico Art Book Next
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xA605070C),
                  Color(0x4505070C),
                  Color(0xD604060B),
                  Color(0xFA030509),
                ],
                stops: [0.0, 0.30, 0.68, 1.0],
              ),
            ),
          ),

          Padding(
            padding: EdgeInsets.all(isPortrait ? 10.0 : pad),
            child: LayoutBuilder(
              builder: (context, heroBox) {
                final tightPortrait = isPortrait && heroBox.maxHeight < 210;
                final boxH = isPortrait
                    ? (heroBox.maxHeight - 96).clamp(54.0, 96.0)
                    : 98.0;
                final boxAspect = _boxAspectForConsole(heroConsole.id);
                final boxW = (boxH * boxAspect).roundToDouble().clamp(52.0, 102.0);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Cabecera: marca + año + flechas consola
                    Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xCC080B14),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.78),
                                ),
                              ),
                              child: Text(
                                _isAllFilter
                                    ? 'CATÁLOGO COMPLETO'
                                    : '${_manufacturerFor(heroConsole.id)} · ${heroConsole.yearRange}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.94),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 1.1,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton(
                          key: const ValueKey('console-mode-prev-btn'),
                          tooltip: 'Consola anterior',
                          onPressed: canCycleConsoles
                              ? () => _cycleConsoleOnly(-1)
                              : null,
                          constraints: BoxConstraints.tightFor(
                            width: tightPortrait ? 28 : 32,
                            height: tightPortrait ? 28 : 32,
                          ),
                          style: IconButton.styleFrom(
                            backgroundColor: const Color(0xB8080B14),
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.22),
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          icon: Icon(
                            Icons.chevron_left_rounded,
                            size: tightPortrait ? 18 : 20,
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          key: const ValueKey('console-mode-next-btn'),
                          tooltip: 'Siguiente consola',
                          onPressed: canCycleConsoles
                              ? () => _cycleConsoleOnly(1)
                              : null,
                          constraints: BoxConstraints.tightFor(
                            width: tightPortrait ? 28 : 32,
                            height: tightPortrait ? 28 : 32,
                          ),
                          style: IconButton.styleFrom(
                            backgroundColor: const Color(0xB8080B14),
                            foregroundColor: Colors.white,
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.22),
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ),
                          icon: Icon(
                            Icons.chevron_right_rounded,
                            size: tightPortrait ? 18 : 20,
                          ),
                        ),
                      ],
                    ),

                    const Spacer(),

                    // Contenido principal: en vertical incluye carátula flotante al lado
                    if (isPortrait && activeGame != null)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Container(
                            width: boxW,
                            height: boxH,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.72),
                                  blurRadius: 14,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            foregroundDecoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: accent.withValues(alpha: 0.78),
                                width: 1.5,
                              ),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: ArcadeBoxartCanvas(
                                game: activeGame,
                                consoleColor: accent,
                                consoleShort: heroConsole.shortName,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  consoleTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: _readableAccent(accent),
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  activeGame.title,
                                  maxLines: tightPortrait ? 1 : 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: tightPortrait ? 14.5 : 16.5,
                                    height: 1.08,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.3,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      _ConsoleMetaTag(
                                        label: '$gamesCount juegos',
                                        accent: accent,
                                      ),
                                      if (activeGame.rating > 0) ...[
                                        const SizedBox(width: 5),
                                        _ConsoleMetaTag(
                                          label:
                                              '★ ${activeGame.rating.toStringAsFixed(1)}',
                                          accent: const Color(0xFFFACC15),
                                        ),
                                      ],
                                      if (activeGame.isSpanish) ...[
                                        const SizedBox(width: 5),
                                        const _ConsoleMetaTag(
                                          label: 'ESP',
                                          accent: Color(0xFF6EE7B7),
                                        ),
                                      ],
                                      if (downloaded) ...[
                                        const SizedBox(width: 5),
                                        const _ConsoleMetaTag(
                                          label: 'Offline ✓',
                                          accent: Color(0xFF34D399),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            consoleTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: isCompactH ? 22 : 30,
                              height: 1.04,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.7,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              _ConsoleMetaTag(
                                label: '$gamesCount juegos',
                                accent: accent,
                              ),
                              _ConsoleMetaTag(
                                label: ArcadeCatalogService.consoleCoreName(
                                    heroConsole.id),
                                accent: Colors.white70,
                              ),
                              if (activeGame != null && activeGame.isSpanish)
                                const _ConsoleMetaTag(
                                  label: 'Español',
                                  accent: Color(0xFF6EE7B7),
                                ),
                              if (downloaded)
                                const _ConsoleMetaTag(
                                  label: 'Offline ✓',
                                  accent: Color(0xFF34D399),
                                ),
                            ],
                          ),
                          if (activeGame != null) ...[
                            SizedBox(height: isCompactH ? 6 : 10),
                            Text(
                              activeGame.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: isCompactH ? 14 : 17.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            if (!isCompactH &&
                                activeGame.description.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                activeGame.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 11.5,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ],
                        ],
                      ),

                    if (activeGame != null) ...[
                      SizedBox(
                        height: tightPortrait
                            ? 6
                            : (isPortrait ? 9 : (isCompactH ? 8 : 12)),
                      ),
                      Row(
                        children: [
                          Expanded(
                            flex: isPortrait ? 1 : 0,
                            child: FilledButton.icon(
                              key: const ValueKey('console-mode-play-btn'),
                              onPressed: () => _openGame(activeGame),
                              style: FilledButton.styleFrom(
                                backgroundColor: accent,
                                foregroundColor: _onColor(accent),
                                padding: EdgeInsets.symmetric(
                                  horizontal: isPortrait ? 12 : 18,
                                  vertical: tightPortrait
                                      ? 5
                                      : (isCompactH ? 7 : 10),
                                ),
                                minimumSize:
                                    Size(0, tightPortrait ? 32 : 36),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(11),
                                ),
                              ),
                              icon: Icon(
                                Icons.play_arrow_rounded,
                                size: tightPortrait ? 17 : 19,
                              ),
                              label: Text(
                                downloaded ? 'JUGAR AHORA' : 'JUGAR',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.7,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildCoverOrListStage({
    required List<ArcadeGame> games,
    required int safeGameIdx,
    required Color accent,
    required bool isPortrait,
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
            _searchQuery.isNotEmpty
                ? 'Sin resultados para "$_searchQuery".'
                : 'Sin juegos para este filtro en ${_selectedConsole.shortName}.',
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

    if (_listViewMode) {
      // ── Lista auténtica EmulationStation / R36S ArkOS Art Book Next ──────
      return Container(
        key: const ValueKey('console-mode-cover-carousel'),
        decoration: BoxDecoration(
          color: const Color(0x99070A12),
          borderRadius: BorderRadius.circular(16),
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: ListView.builder(
            key: ValueKey(
                'console-games-${_isAllFilter ? 'all' : _selectedConsole.id}'),
            controller: _gamesScrollCtrl,
            padding: const EdgeInsets.all(6),
            itemExtent: _listRowExtent,
            itemCount: games.length,
            itemBuilder: (_, idx) {
              final g = games[idx];
              final gConsole = _consoleForGame(g);
              final gAccent = _isAllFilter ? Color(gConsole.accentHex) : accent;
              final selected = idx == safeGameIdx;
              final downloaded = _catalog.isDownloaded(g);
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: InkWell(
                  key: ValueKey('console-game-card-${g.id}'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    if (selected) {
                      _openGame(g);
                    } else {
                      _selectGameIndex(idx, games);
                    }
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: selected
                          ? gAccent.withValues(alpha: 0.20)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    foregroundDecoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: selected
                            ? gAccent.withValues(alpha: 0.80)
                            : Colors.transparent,
                        width: 1.4,
                      ),
                    ),
                    child: Row(
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          width: 4,
                          height: 26,
                          decoration: BoxDecoration(
                            color: selected
                                ? _readableAccent(gAccent)
                                : Colors.white12,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                g.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color:
                                      selected ? Colors.white : Colors.white70,
                                  fontSize: 13,
                                  fontWeight: selected
                                      ? FontWeight.w900
                                      : FontWeight.w600,
                                ),
                              ),
                              Text(
                                '${_isAllFilter ? '${gConsole.shortName} · ' : ''}${g.genre}${g.year.isNotEmpty ? ' · ${g.year}' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 10.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (g.isSpanish)
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0x2810B981),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: const Text(
                              'ESP',
                              style: TextStyle(
                                color: Color(0xFF6EE7B7),
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        if (downloaded)
                          const Padding(
                            padding: EdgeInsets.only(right: 4),
                            child: Icon(
                              Icons.offline_pin_rounded,
                              size: 15,
                              color: Color(0xFF34D399),
                            ),
                          ),
                        if (selected)
                          Icon(
                            Icons.play_arrow_rounded,
                            size: 18,
                            color: _readableAccent(gAccent),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
    }

    // ── Coverflow horizontal nítido (en portrait Y landscape) ──────────────
    return LayoutBuilder(
      key: const ValueKey('console-mode-cover-carousel'),
      builder: (context, constraints) {
        final availW = constraints.maxWidth;
        final availH = constraints.maxHeight;
        final boxAspect =
            _isAllFilter ? 0.74 : _boxAspectForConsole(_selectedConsole.id);
        final cardH = (availH - 20).clamp(128.0, 390.0);
        final titleReserve = cardH >= 190 ? 34.0 : 20.0;
        final coverH = (cardH * 0.90 - titleReserve).clamp(88.0, 326.0);
        final cardW = isPortrait
            ? (coverH * boxAspect)
                .clamp(116.0, (availW * 0.56).clamp(116.0, 240.0))
            : (coverH * boxAspect)
                .clamp(112.0, (availW * 0.48).clamp(112.0, 280.0));
        final gap = isPortrait ? 14.0 : 16.0;
        _lastGameCardWidth = cardW;
        _lastGameCardStride = cardW + gap;

        return ShaderMask(
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: [
              Colors.transparent,
              Colors.white,
              Colors.white,
              Colors.transparent,
            ],
            stops: [0.0, 0.03, 0.97, 1.0],
          ).createShader(bounds),
          blendMode: BlendMode.dstIn,
          child: ListView.separated(
            key: ValueKey(
                'console-games-${_isAllFilter ? 'all' : _selectedConsole.id}'),
            controller: _gamesScrollCtrl,
            scrollDirection: Axis.horizontal,
            clipBehavior: Clip.hardEdge,
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
            itemCount: games.length,
            separatorBuilder: (_, __) => SizedBox(width: gap),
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
                  downloaded: _catalog.isDownloaded(g),
                  width: cardW,
                  height: cardH * 0.86,
                  focusedScale: 1.05,
                  unfocusedScale: 0.89,
                  showConsoleBadge: _isAllFilter,
                  onTap: () {
                    if (selected) {
                      _openGame(g);
                    } else {
                      _selectGameIndex(idx, games);
                    }
                  },
                ),
              );
            },
          ),
        );
      },
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  //  BARRA INFERIOR DE SISTEMAS + GLIFOS DE MANDO BATOCERA / R36S
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildBottomFilterBar({
    required List<ArcadeConsole> consoles,
    required bool isWide,
    required bool isCompactH,
    double insetLeft = 0,
    double insetRight = 0,
    double insetBottom = 0,
  }) {
    final totalCount = consoles.length + 1;
    Widget buildFilterChip(int idx) {
      final isAll = idx == _allFilterIndex;
      final selected = !_showSystemWheel && idx == _filterIndex ||
          (_showSystemWheel && !isAll && idx - 1 == _wheelIndex);
      final label = isAll ? 'Todos' : consoles[idx - 1].shortName;
      final chipColor = isAll
          ? const Color(0xFF0094FF)
          : Color(consoles[idx - 1].accentHex);
      return KeyedSubtree(
        key: _keyForFilterChip(idx),
        child: InkWell(
          key: ValueKey(
            isAll
                ? 'console-filter-all'
                : 'console-filter-${consoles[idx - 1].id}',
          ),
          borderRadius: BorderRadius.circular(999),
          onTap: () => _selectFilterIndex(idx, closeWheel: true),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            height: isCompactH ? 30 : 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: selected
                  ? chipColor
                  : Colors.white.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(999),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: chipColor.withValues(alpha: 0.38),
                        blurRadius: 10,
                      ),
                    ]
                  : null,
            ),
            foregroundDecoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected
                    ? Colors.white.withValues(alpha: 0.78)
                    : Colors.white.withValues(alpha: 0.12),
                width: selected ? 1.4 : 0.9,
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
                    fontWeight: selected ? FontWeight.w900 : FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('console-mode-bottom-bar'),
      height: (isCompactH ? 46 : 52) + insetBottom,
      padding: EdgeInsets.fromLTRB(
        12 + insetLeft,
        0,
        12 + insetRight,
        insetBottom,
      ),
      decoration: BoxDecoration(
        color: const Color(0xE005070C),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.11)),
        ),
      ),
      child: Row(
        children: [
          buildFilterChip(_allFilterIndex),
          Container(
            width: 1,
            height: 22,
            margin: const EdgeInsets.symmetric(horizontal: 8),
            color: Colors.white.withValues(alpha: 0.14),
          ),
          Expanded(
            child: ShaderMask(
              shaderCallback: (bounds) => LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: const [
                  Colors.transparent,
                  Colors.white,
                  Colors.white,
                  Colors.transparent,
                ],
                stops: isWide
                    ? const [0.0, 0.03, 0.93, 1.0]
                    : const [0.0, 0.03, 0.97, 1.0],
              ).createShader(bounds),
              blendMode: BlendMode.dstIn,
              child: SingleChildScrollView(
                controller: _filterScrollCtrl,
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.fromLTRB(4, 7, isWide ? 18 : 6, 7),
                child: Row(
                  key: _filterRowKey,
                  children: [
                    for (var idx = 1; idx < totalCount; idx++) ...[
                      if (idx > 1) const SizedBox(width: 6),
                      buildFilterChip(idx),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (isWide) ...[
            Container(
              width: 1,
              height: 22,
              margin: const EdgeInsets.only(left: 4, right: 10),
              color: Colors.white.withValues(alpha: 0.14),
            ),
            _HelpGlyph(
              icon: Icons.swap_horiz_rounded,
              label: _showSystemWheel ? 'Sistema' : 'Juegos',
            ),
            const SizedBox(width: 8),
            const _HelpGlyph(keys: 'L1/R1', label: 'Consola'),
            const SizedBox(width: 8),
            const _HelpGlyph(keys: 'A', label: 'Jugar'),
            const SizedBox(width: 8),
            const _HelpGlyph(keys: 'B', label: 'Salir'),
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
  final bool downloaded;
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
    required this.downloaded,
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
                      boxShadow: selected
                          ? [
                              BoxShadow(
                                color: accent.withValues(alpha: 0.40),
                                blurRadius: 16,
                                offset: const Offset(0, 5),
                              ),
                            ]
                          : null,
                    ),
                    foregroundDecoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected
                            ? accent
                            : Colors.white.withValues(alpha: 0.14),
                        width: selected ? 2.2 : 1.0,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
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
                                  color: Colors.black.withValues(alpha: 0.78),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: accent.withValues(alpha: 0.7),
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  consoleShort,
                                  style: TextStyle(
                                    color: _ArcadeConsoleModeScreenState
                                        ._readableAccent(accent),
                                    fontSize: 9,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),
                          if (downloaded)
                            const Positioned(
                              top: 6,
                              right: 6,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: Color(0xD9052E16),
                                  shape: BoxShape.circle,
                                ),
                                child: Padding(
                                  padding: EdgeInsets.all(3),
                                  child: Icon(
                                    Icons.check_rounded,
                                    size: 12,
                                    color: Color(0xFF34D399),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  game.title,
                  maxLines: height >= 170 ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? Colors.white : Colors.white70,
                    fontSize: 11,
                    height: 1.15,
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
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(10),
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
  final String? keys;
  final IconData? icon;
  final String label;

  const _HelpGlyph({this.keys, this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(5),
          ),
          child: icon != null
              ? Icon(icon, size: 12, color: Colors.white)
              : Text(
                  keys ?? '',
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
            color: Colors.white60,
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
    final fg = _ArcadeConsoleModeScreenState._readableAccent(accent);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.56),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: fg.withValues(alpha: 0.52)),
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
        final items = store.items
            .where(
              (i) =>
                  i.isDownloadable &&
                  !i.targetFile.toLowerCase().endsWith('.cpp') &&
                  !i.targetFile.toLowerCase().endsWith('.md'),
            )
            .toList();
        final screenH = MediaQuery.of(context).size.height;
        return SafeArea(
          child: SizedBox(
            height: (screenH * 0.85).clamp(260.0, screenH),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
              child: Column(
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
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white70,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: ListView.builder(
                      itemCount: items.length,
                      itemBuilder: (_, idx) {
                        final item = items[idx];
                        final st = store.stateFor(item);
                        final isDl =
                            st == ArcadeModStoreInstallState.downloading;
                        final isInstalled =
                            st == ArcadeModStoreInstallState.installed;
                        final isActiveEdition =
                            item.isDirectlyBootableRomEdition &&
                                store.activeModdedRomId == item.id;
                        return Container(
                          key: ValueKey('console-mod-row-${item.id}'),
                          margin: const EdgeInsets.only(bottom: 7),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: isInstalled
                                ? const Color(0xFF10B981)
                                    .withValues(alpha: 0.10)
                                : Colors.white.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isInstalled
                                  ? const Color(0xFF10B981)
                                      .withValues(alpha: 0.40)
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
                                          '${item.category} · ${item.sizeLabel} · ${isActiveEdition ? 'Edición activa ✓' : store.statusLabelFor(item)}',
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
                                  if (isInstalled &&
                                      item.isDirectlyBootableRomEdition &&
                                      !isActiveEdition)
                                    FilledButton.tonalIcon(
                                      style: FilledButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        backgroundColor: const Color(0xFF10B981)
                                            .withValues(alpha: 0.25),
                                        foregroundColor:
                                            const Color(0xFF6EE7B7),
                                      ),
                                      onPressed: () => unawaited(
                                        store.setActiveModdedRom(item.id),
                                      ),
                                      icon: const Icon(
                                        Icons.play_arrow_rounded,
                                        size: 15,
                                      ),
                                      label: const Text(
                                        'Usar',
                                        style: TextStyle(fontSize: 10.5),
                                      ),
                                    )
                                  else if (isInstalled)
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
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(
                                            Icons.check_circle_rounded,
                                            color: Color(0xFF6EE7B7),
                                            size: 14,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            isActiveEdition
                                                ? 'Activa'
                                                : 'Instalado',
                                            style: const TextStyle(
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
                                          : () => store
                                              .startBackgroundInstall(item),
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
          ),
        );
      },
    );
  }
}
