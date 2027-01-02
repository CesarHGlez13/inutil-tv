import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/arcade_catalog_service.dart';
import '../services/arcade_daily_usage_service.dart';
import '../services/arcade_device_kind_service.dart';
import '../services/arcade_emulator_manager_service.dart';
import '../services/arcade_game_mode_service.dart';
import '../services/arcade_multiplayer_service.dart';
import '../services/arcade_native_retro_service.dart';
import '../services/artwork_cache_service.dart';
import '../services/profile_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../theme/inutil_icons.dart';
import '../widgets/arcade/arcade_console_showcase.dart';
import '../widgets/arcade/arcade_mod_download_pill.dart';
import '../widgets/arcade_detail_modal.dart';
import '../widgets/arcade_poster_card.dart';
import '../widgets/fast_artwork.dart';
import '../widgets/subscription_sheet.dart';
import '../widgets/tv_focusable.dart';
import 'arcade_console_mode_screen.dart';
import 'arcade_emulator_manager_screen.dart';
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

enum ArcadeSortMode {
  featured('Populares', Icons.auto_awesome_rounded),
  multiplayer('Más jugadores', Icons.groups_rounded),
  alpha('A – Z', Icons.sort_by_alpha_rounded),
  lightest('Más ligeros', Icons.bolt_rounded);

  final String label;
  final IconData icon;
  const ArcadeSortMode(this.label, this.icon);
}

class _ArcadeScreenState extends State<ArcadeScreen> {
  final _service = ArcadeCatalogService.instance;
  final _deviceKindService = ArcadeDeviceKindService.instance;
  final _emulatorManager = ArcadeEmulatorManagerService.instance;
  final _searchCtrl = TextEditingController();
  late final FocusNode _searchFocus = TvFocusable.createTextFieldFocusNode(
    controller: _searchCtrl,
    tvKeyboardTitle: 'Buscar juegos en Inutix Arcade',
    onChanged: _onSearchChanged,
  );
  final _scrollCtrl = ScrollController();

  static const _allGenres = [
    'Peleas',
    'Acción',
    'Plataformas',
    'Carreras',
    'Aventura / RPG',
    'Deportes',
    'Puzzle / Estrategia',
    'Clásico',
  ];

  // Estado combinable real (Consola + Facetas + Género + Saga + Ordenamiento)
  String _selectedConsole = 'all';
  bool _onlyMultiplayer = false;
  bool _onlySpanish = false;
  bool _onlyFavorites = false;
  bool _onlyDownloaded = false;
  bool _onlyFeatured = false;
  String? _selectedGenre;
  String? _selectedSaga;
  ArcadeSortMode _sortMode = ArcadeSortMode.featured;
  String _searchQuery = '';
  int _visibleLimit = 60;
  int _lastFilteredCount = 0;

  // Caché memoizada de pool, filtros y contadores: evita re-ordenar O(N log N)
  // más de 22,000 juegos en cada rebuild o tick de interfaz.
  String? _cachedPoolKey;
  List<ArcadeGame> _cachedBasePool = const [];
  int _cachedMpCount = 0;
  int _cachedEspCount = 0;
  int _cachedFavCount = 0;
  int _cachedDlCount = 0;
  String? _cachedFilterKey;
  List<ArcadeGame> _cachedFilteredGames = const [];
  bool _rebuildScheduled = false;

  bool get _hasAnyFilter =>
      _onlyMultiplayer ||
      _onlySpanish ||
      _onlyFavorites ||
      _onlyDownloaded ||
      _onlyFeatured ||
      _selectedGenre != null ||
      _selectedSaga != null ||
      _searchQuery.isNotEmpty;

  bool get _consoleSupportsMp =>
      _selectedConsole == 'all' ||
      ArcadeCatalogService.consoleSupportsMultiplayer(_selectedConsole);

  ArcadeDeviceKind get _deviceKind => _deviceKindService.current;

  Set<String>? get _abiSupportedConsoles =>
      _emulatorManager.abiSupportedConsoleIdsOrNull;

  bool _isConsoleVisible(String consoleId) => _deviceKind.isConsoleVisible(
        consoleId,
        abiSupportedConsoleIds: _abiSupportedConsoles,
      );

  List<ArcadeConsole> get _visibleConsoles =>
      ArcadeCatalogService.consolesForDevice(
        _deviceKind,
        abiSupportedConsoleIds: _abiSupportedConsoles,
      );

  List<ArcadeGame> get _visibleClassics =>
      ArcadeCatalogService.catalogClassicsForDevice(
        _deviceKind,
        abiSupportedConsoleIds: _abiSupportedConsoles,
      );

  List<ArcadeGame> get _heroGames {
    final all = _visibleClassics.where((g) => !g.isPendingRom).toList();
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
      ArcadeCatalogService.featuredClassics
          .where((g) => _isConsoleVisible(g.consoleId))
          .take(10)
          .toList();

  @override
  void initState() {
    super.initState();
    unawaited(_gateArcadeTrial());
    unawaited(ArcadeGameModeService.instance.enterMenu(incrementDepth: true));
    _service.addListener(_onServiceChanged);
    _deviceKindService.addListener(_onDeviceKindChanged);
    _emulatorManager.addListener(_onDeviceKindChanged);
    _scrollCtrl.addListener(_onScroll);
    unawaited(_bootstrap());
  }

  void _onDeviceKindChanged() {
    if (!mounted) return;
    setState(() {
      if (_selectedConsole != 'all' &&
          !_isConsoleVisible(_selectedConsole)) {
        _selectedConsole = 'all';
      }
    });
  }

  /// Arcade es extra de alto valor: tras 2 dias de prueba (primera
  /// partida) solo entra con suscripcion paga. TV/series/peliculas no
  /// se tocan: este gate es solo Arcade.
  Future<void> _gateArcadeTrial() async {
    if (await ArcadeDailyUsageService.instance.isArcadeUnlocked()) return;
    if (!mounted) return;
    final openPlans = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Arcade es Pro'),
        content: const Text(
            'Tu prueba de 2 días de Arcade terminó. TV, series y películas '
            'siguen gratis; Arcade (local y en línea) requiere suscripción.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Entendido'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(Icons.workspace_premium_rounded, size: 18),
            label: const Text('Ver planes Pro'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (openPlans == true) {
      await showSubscriptionSheet(context);
      if (!mounted) return;
      if (await ArcadeDailyUsageService.instance.isArcadeUnlocked()) {
        return;
      }
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _bootstrap() async {
    final kind = await _deviceKindService.getDeviceKind();
    await _emulatorManager.initialize(refreshManifest: true);
    await _service.initialize();
    if (!mounted) return;
    for (final cid in const ['arcade', 'ps1', 'snes', 'gba']) {
      if (kind.isConsoleVisible(
        cid,
        abiSupportedConsoleIds: _abiSupportedConsoles,
      )) {
        unawaited(_service.loadConsoleCatalog(cid));
      }
    }
  }

  void _onServiceChanged() {
    if (!mounted || _rebuildScheduled) return;
    _rebuildScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rebuildScheduled = false;
      if (mounted) setState(() {});
    });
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
    unawaited(ArcadeGameModeService.instance.exitArcade(decrementDepth: true));
    _service.removeListener(_onServiceChanged);
    _deviceKindService.removeListener(_onDeviceKindChanged);
    _emulatorManager.removeListener(_onDeviceKindChanged);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToTop() {
    if (_scrollCtrl.hasClients && _scrollCtrl.offset > 220) {
      _scrollCtrl.animateTo(
        0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _selectConsole(String consoleId) {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedConsole = consoleId;
      // Si el usuario entra a una portátil (1J local), desactivar filtro multijugador
      // para nunca mostrar una pantalla fantasma de 0 juegos.
      if (consoleId != 'all' &&
          !ArcadeCatalogService.consoleSupportsMultiplayer(consoleId)) {
        _onlyMultiplayer = false;
      }
      _visibleLimit = 60;
    });
    if (consoleId != 'all') {
      unawaited(_service.loadConsoleCatalog(consoleId));
    }
    _scrollToTop();
  }

  void _toggleMultiplayerFilter() {
    HapticFeedback.selectionClick();
    if (!_consoleSupportsMp) {
      final cname = ArcadeCatalogService.consoleById(_selectedConsole).shortName;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 3),
            content: Text(
              '$cname es consola portátil (1 jugador local). Multijugador 2–4J disponible en PS1, Maquinitas, N64, SNES, Genesis y NES.',
            ),
          ),
        );
      return;
    }
    setState(() {
      _onlyMultiplayer = !_onlyMultiplayer;
      if (_onlyMultiplayer && _sortMode == ArcadeSortMode.featured) {
        _sortMode = ArcadeSortMode.multiplayer;
      }
      _visibleLimit = 60;
    });
    if (_onlyMultiplayer && _selectedConsole == 'all') {
      for (final cid in const ['arcade', 'ps1', 'n64', 'snes', 'md', 'nes']) {
        unawaited(_service.loadConsoleCatalog(cid));
      }
    }
  }

  void _selectMultiplayerSection() {
    HapticFeedback.selectionClick();
    setState(() {
      if (_selectedConsole != 'all' &&
          !ArcadeCatalogService.consoleSupportsMultiplayer(_selectedConsole)) {
        _selectedConsole = 'all';
      }
      _onlyMultiplayer = true;
      _sortMode = ArcadeSortMode.multiplayer;
      _visibleLimit = 60;
    });
    if (_selectedConsole == 'all') {
      for (final cid in const ['arcade', 'ps1', 'n64', 'snes', 'md', 'nes']) {
        unawaited(_service.loadConsoleCatalog(cid));
      }
    } else {
      unawaited(_service.loadConsoleCatalog(_selectedConsole));
    }
    _scrollToTop();
  }

  void _clearAllFilters() {
    HapticFeedback.selectionClick();
    _searchCtrl.clear();
    setState(() {
      _onlyMultiplayer = false;
      _onlySpanish = false;
      _onlyFavorites = false;
      _onlyDownloaded = false;
      _onlyFeatured = false;
      _selectedGenre = null;
      _selectedSaga = null;
      _searchQuery = '';
      _sortMode = ArcadeSortMode.featured;
      _visibleLimit = 60;
    });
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
        for (final c in _visibleConsoles) {
          unawaited(_service.loadConsoleCatalog(c.id));
        }
      }
    }
  }

  /// Pool deduplicado de la consola seleccionada (o todas) respetando Perfil Niños,
  /// hardware (`TV` vs teléfono Android) y búsqueda.
  List<ArcadeGame> _consoleBasePool() {
    final isKids = ProfileService.instance.isKidsMode;
    final out = <ArcadeGame>[];
    final seen = <String>{};

    void add(ArcadeGame g) {
      if (!_isConsoleVisible(g.consoleId)) return;
      if (isKids && !ArcadeCatalogService.isAllowedForKids(g)) return;
      if (_selectedConsole != 'all' && g.consoleId != _selectedConsole) return;
      if (!_matchesQuery(g)) return;
      final key = '${g.consoleId}|${g.title.toLowerCase()}';
      if (seen.add(key)) out.add(g);
    }

    for (final g in _visibleClassics) {
      add(g);
    }
    for (final g in _service.favoriteGames) {
      add(g);
    }
    for (final g in _service.downloadedGames) {
      add(g);
    }
    final consoleIds = _selectedConsole == 'all'
        ? _visibleConsoles.map((c) => c.id)
        : [_selectedConsole];
    for (final cid in consoleIds) {
      for (final g in _service.cachedGamesForConsole(cid)) {
        add(g);
      }
    }
    return out;
  }

  List<ArcadeGame> _computeFilteredGames(List<ArcadeGame> pool) {
    final favIds = _service.favoriteIds;
    final out = pool.where((g) {
      if (_onlyMultiplayer && !g.isMultiplayer) return false;
      if (_onlySpanish && !g.isSpanish) return false;
      if (_onlyFavorites && !favIds.contains(g.id)) return false;
      if (_onlyDownloaded && !_service.isDownloadedFast(g)) return false;
      if (_onlyFeatured && !g.isFeatured) return false;
      if (_selectedGenre != null && g.genre != _selectedGenre) return false;
      if (_selectedSaga != null &&
          ArcadeCatalogService.inferSagaId(g.title) != _selectedSaga) {
        return false;
      }
      return true;
    }).toList();

    switch (_sortMode) {
      case ArcadeSortMode.featured:
        out.sort((a, b) {
          if (a.isFeatured != b.isFeatured) return a.isFeatured ? -1 : 1;
          if (a.isSpanish != b.isSpanish) return a.isSpanish ? -1 : 1;
          return a.title.compareTo(b.title);
        });
        break;
      case ArcadeSortMode.multiplayer:
        out.sort((a, b) {
          if (a.maxPlayers != b.maxPlayers) {
            return b.maxPlayers.compareTo(a.maxPlayers);
          }
          if (a.isFeatured != b.isFeatured) return a.isFeatured ? -1 : 1;
          return a.title.compareTo(b.title);
        });
        break;
      case ArcadeSortMode.alpha:
        out.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
        break;
      case ArcadeSortMode.lightest:
        out.sort((a, b) {
          final sa = a.sizeBytes <= 0 ? 1 << 30 : a.sizeBytes;
          final sb = b.sizeBytes <= 0 ? 1 << 30 : b.sizeBytes;
          if (sa != sb) return sa.compareTo(sb);
          return a.title.compareTo(b.title);
        });
        break;
    }

    return out;
  }

  List<ArcadeGame> _railMultiplayerGames({
    String? consoleId,
    int limit = 16,
  }) {
    final isKids = ProfileService.instance.isKidsMode;
    final seen = <String>{};
    final out = <ArcadeGame>[];
    for (final g in _visibleClassics) {
      if (!g.isMultiplayer) continue;
      if (consoleId != null && g.consoleId != consoleId) continue;
      if (isKids && !ArcadeCatalogService.isAllowedForKids(g)) continue;
      final key = '${g.consoleId}|${g.title.toLowerCase()}';
      if (seen.add(key)) out.add(g);
    }
    final cids = consoleId != null
        ? [consoleId]
        : const ['arcade', 'n64', 'ps1', 'snes', 'md', 'nes'];
    for (final cid in cids) {
      if (!_isConsoleVisible(cid)) continue;
      for (final g in _service.cachedGamesForConsole(cid)) {
        if (!g.isMultiplayer) continue;
        if (isKids && !ArcadeCatalogService.isAllowedForKids(g)) continue;
        final key = '${g.consoleId}|${g.title.toLowerCase()}';
        if (seen.add(key)) out.add(g);
        if (out.length >= limit * 2) break;
      }
    }
    out.sort((a, b) {
      if (a.isFeatured != b.isFeatured) return a.isFeatured ? -1 : 1;
      if (a.maxPlayers != b.maxPlayers) {
        return b.maxPlayers.compareTo(a.maxPlayers);
      }
      return a.title.compareTo(b.title);
    });
    return out.take(limit).toList();
  }

  List<ArcadeGame> _railGamesForConsoles(List<String> consoleIds,
      {int limit = 12}) {
    final isKids = ProfileService.instance.isKidsMode;
    final seen = <String>{};
    final out = <ArcadeGame>[];
    for (final g in _visibleClassics) {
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

  bool _matchesQuery(ArcadeGame g) {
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
    if (game.isPendingRom) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'ROM pendiente para ${game.title}. Aún no hay enlace verificado.',
          ),
        ),
      );
      return;
    }
    final hasCore =
        await ArcadeNativeRetroService.getCoreExists(game.consoleId);
    if (!hasCore) {
      if (!mounted) return;
      final installedNow = await _ensureEmulatorDownloadedDialog(game.consoleId);
      if (!installedNow || !mounted) return;
    }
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

  /// Muestra un diálogo interactivo para descargar el emulador bajo demanda la
  /// primera vez que el usuario abre un juego de esa consola (sin inflar el APK).
  Future<bool> _ensureEmulatorDownloadedDialog(String consoleId) async {
    await _emulatorManager.initialize(refreshManifest: true);
    if (!mounted) return false;
    final console = ArcadeCatalogService.consoleById(consoleId);
    final entry = _emulatorManager.entryForConsole(consoleId);
    if (entry == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No hay emulador configurado para ${console.shortName} en este dispositivo.',
          ),
        ),
      );
      return false;
    }

    final asset = entry.assetForAbis(_emulatorManager.supportedAbis);
    final sizeLabel = asset != null
        ? ArcadeEmulatorManagerService.formatBytes(asset.sizeBytes)
        : '';

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        var started = false;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AnimatedBuilder(
              animation: _emulatorManager,
              builder: (_, __) {
                final dlState = _emulatorManager.downloadStateFor(entry.id);
                final isBusy = dlState.isBusy;
                final hasErr = dlState.phase == EmulatorDownloadPhase.error &&
                    dlState.errorMessage.isNotEmpty;
                return AlertDialog(
                  title: Text(
                    isBusy
                        ? 'Descargando ${entry.name}'
                        : 'Descargar emulador',
                  ),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isBusy
                            ? (dlState.phase == EmulatorDownloadPhase.installing
                                ? 'Verificando SHA-256 e instalando…'
                                : 'Descargando ${ArcadeEmulatorManagerService.formatBytes(dlState.receivedBytes)} / ${ArcadeEmulatorManagerService.formatBytes(dlState.totalBytes > 0 ? dlState.totalBytes : (asset?.sizeBytes ?? 0))}')
                            : 'Para jugar ${console.shortName} necesitas descargar ${entry.name}${sizeLabel.isNotEmpty ? ' ($sizeLabel)' : ''}. Solo se baja una vez y puedes borrarlo cuando quieras.',
                      ),
                      if (isBusy) ...[
                        const SizedBox(height: 14),
                        LinearProgressIndicator(
                          value: dlState.phase == EmulatorDownloadPhase.installing
                              ? null
                              : (dlState.totalBytes > 0 ? dlState.progress : null),
                        ),
                      ],
                      if (hasErr) ...[
                        const SizedBox(height: 10),
                        Text(
                          dlState.errorMessage,
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () {
                        if (isBusy) {
                          _emulatorManager.cancelDownload(entry.id);
                        }
                        Navigator.of(dialogCtx).pop(false);
                      },
                      child: const Text('Cancelar'),
                    ),
                    if (!isBusy)
                      TextButton(
                        onPressed: () {
                          Navigator.of(dialogCtx).pop(false);
                          unawaited(
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    const ArcadeEmulatorManagerScreen(),
                              ),
                            ),
                          );
                        },
                        child: const Text('Ver todos'),
                      ),
                    if (!isBusy)
                      FilledButton(
                        onPressed: started && isBusy
                            ? null
                            : () async {
                                setDialogState(() => started = true);
                                final ok = await _emulatorManager
                                    .downloadAndInstall(entry);
                                if (ok && dialogCtx.mounted) {
                                  Navigator.of(dialogCtx).pop(true);
                                }
                              },
                        child: Text(
                          hasErr
                              ? 'Reintentar'
                              : 'Descargar${sizeLabel.isNotEmpty ? ' ($sizeLabel)' : ''}',
                        ),
                      ),
                  ],
                );
              },
            );
          },
        );
      },
    );
    return result == true;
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

  String _activeSummaryTitle() {
    final parts = <String>[];
    if (_selectedConsole != 'all') {
      parts.add(ArcadeCatalogService.consoleById(_selectedConsole).fullName);
    }
    if (_selectedSaga != null) {
      final s = ArcadeCatalogService.sagas
          .where((x) => x.id == _selectedSaga)
          .firstOrNull;
      if (s != null) parts.add('Saga ${s.label}');
    }
    if (_onlyMultiplayer) parts.add('Multijugador');
    if (_onlySpanish) parts.add('Español');
    if (_onlyFavorites) parts.add('Favoritos');
    if (_onlyDownloaded) parts.add('Descargados');
    if (_onlyFeatured) parts.add('Destacados');
    if (_selectedGenre != null) parts.add(_selectedGenre!);
    if (_searchQuery.isNotEmpty) {
      return '«$_searchQuery»${parts.isNotEmpty ? ' · ${parts.join(' · ')}' : ''}';
    }
    if (parts.isEmpty) return 'Explorar catálogo';
    return parts.join(' · ');
  }

  Future<void> _openGenrePicker(List<ArcadeGame> pool) async {
    HapticFeedback.selectionClick();
    final counts = <String, int>{};
    for (final g in pool) {
      if (_onlyMultiplayer && !g.isMultiplayer) continue;
      if (_onlySpanish && !g.isSpanish) continue;
      counts[g.genre] = (counts[g.genre] ?? 0) + 1;
    }
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.elevatedSurfaceFor(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.category_rounded, color: accent, size: 19),
                  const SizedBox(width: 8),
                  Text(
                    'Filtrar por género',
                    style: TextStyle(
                      color: heading,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _modalPill(
                    label: 'Todos los géneros (${pool.length})',
                    active: _selectedGenre == null,
                    accent: accent,
                    onAccent: onAccent,
                    subtitle: subtitle,
                    onTap: () {
                      setState(() {
                        _selectedGenre = null;
                        _visibleLimit = 60;
                      });
                      Navigator.of(ctx).pop();
                    },
                  ),
                  for (final genre in _allGenres)
                    if ((counts[genre] ?? 0) > 0)
                      _modalPill(
                        label: '$genre (${counts[genre]})',
                        active: _selectedGenre == genre,
                        accent: accent,
                        onAccent: onAccent,
                        subtitle: subtitle,
                        onTap: () {
                          setState(() {
                            _selectedGenre = genre;
                            _visibleLimit = 60;
                          });
                          Navigator.of(ctx).pop();
                        },
                      ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openSortPicker() async {
    HapticFeedback.selectionClick();
    final accent = AppColors.accentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.elevatedSurfaceFor(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.swap_vert_rounded, color: accent, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    'Ordenar catálogo',
                    style: TextStyle(
                      color: heading,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (final m in ArcadeSortMode.values)
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                  leading: Icon(
                    m.icon,
                    color: _sortMode == m ? accent : subtitle,
                    size: 20,
                  ),
                  title: Text(
                    m.label,
                    style: TextStyle(
                      color: _sortMode == m ? accent : heading,
                      fontWeight:
                          _sortMode == m ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                  trailing: _sortMode == m
                      ? Icon(Icons.check_rounded, color: accent, size: 18)
                      : null,
                  onTap: () {
                    setState(() => _sortMode = m);
                    Navigator.of(ctx).pop();
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _modalPill({
    required String label,
    required bool active,
    required Color accent,
    required Color onAccent,
    required Color subtitle,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: active ? accent : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: active ? accent : Colors.white.withValues(alpha: 0.14),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? onAccent : subtitle,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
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

    final poolKey =
        '${_service.catalogVersion}|${_emulatorManager.installedFilterVersion}|'
        '${_deviceKind.isTv}|${_deviceKind.totalRamGb}|'
        '${ProfileService.instance.isKidsMode}|$_selectedConsole|$_searchQuery';
    if (_cachedPoolKey != poolKey) {
      final pool = _consoleBasePool();
      final favIds = _service.favoriteIds;
      var mp = 0;
      var esp = 0;
      var fav = 0;
      var dl = 0;
      for (final g in pool) {
        if (g.isMultiplayer) mp++;
        if (g.isSpanish) esp++;
        if (favIds.contains(g.id)) fav++;
        if (_service.isDownloadedFast(g)) dl++;
      }
      _cachedPoolKey = poolKey;
      _cachedBasePool = pool;
      _cachedMpCount = mp;
      _cachedEspCount = esp;
      _cachedFavCount = fav;
      _cachedDlCount = dl;
      _cachedFilterKey = null;
    }
    final basePool = _cachedBasePool;
    final filterKey =
        '$poolKey|$_onlyMultiplayer|$_onlySpanish|$_onlyFavorites|'
        '$_onlyDownloaded|$_onlyFeatured|$_selectedGenre|$_selectedSaga|${_sortMode.index}';
    if (_cachedFilterKey != filterKey) {
      _cachedFilteredGames = _computeFilteredGames(basePool);
      _cachedFilterKey = filterKey;
    }
    final games = _cachedFilteredGames;
    _lastFilteredCount = games.length;
    final visibleGames = games.take(_visibleLimit).toList();

    // Contadores reales en vivo para la consola seleccionada (memoizados)
    final mpCount = _cachedMpCount;
    final espCount = _cachedEspCount;
    final favCount = _cachedFavCount;
    final dlCount = _cachedDlCount;

    final showEditorialDiscovery =
        _selectedConsole == 'all' && !_hasAnyFilter;
    final showConsoleHub = _selectedConsole != 'all' && !_hasAnyFilter;
    final mpConsoleGames = (showConsoleHub && _consoleSupportsMp)
        ? _railMultiplayerGames(consoleId: _selectedConsole)
        : const <ArcadeGame>[];
    final essentialsConsoleGames = showConsoleHub
        ? _railGamesForConsoles([_selectedConsole], limit: 12)
        : const <ArcadeGame>[];
    final mpAllGames =
        showEditorialDiscovery ? _railMultiplayerGames() : const <ArcadeGame>[];
    final isConsoleLoading = _selectedConsole != 'all' &&
        _service.isConsoleLoading(_selectedConsole);
    final screenW = MediaQuery.of(context).size.width;
    final cols = screenW > 900 ? 6 : (screenW > 600 ? 4 : 3);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          SafeArea(
            bottom: false,
            child: RefreshIndicator(
          color: accent,
          backgroundColor: elevated,
          onRefresh: () async {
            if (_selectedConsole != 'all') {
              await _service.loadConsoleCatalog(_selectedConsole);
            } else {
              await _service.loadConsoleCatalog('arcade');
              await _service.loadConsoleCatalog('ps1');
              await _service.loadConsoleCatalog('snes');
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
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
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
                      ),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: 'Modo consola (Batocera / R36S)',
                        child: TvFocusable(
                          key: const ValueKey('arcade-console-mode-btn'),
                          borderRadius: BorderRadius.circular(18),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => ArcadeConsoleModeScreen(
                                    initialConsoleId: _selectedConsole == 'all'
                                        ? null
                                        : _selectedConsole,
                                    onPlayGame: _playGame,
                                    onOpenGameDetails: _showGameDetails,
                                  ),
                                ),
                              ),
                            );
                          },
                          child: Container(
                            height: 34,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: cardSurface,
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
                                  Icons.tv_rounded,
                                  size: 16,
                                  color: accent,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  'Modo consola',
                                  style: TextStyle(
                                    color: heading,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: 'Gestor de emuladores',
                        child: TvFocusable(
                          key: const ValueKey('arcade-emulator-manager-btn'),
                          borderRadius: BorderRadius.circular(18),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      const ArcadeEmulatorManagerScreen(),
                                ),
                              ),
                            );
                          },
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
                              Icons.extension_rounded,
                              size: 18,
                              color: accent,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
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
                        Tooltip(
                          message:
                              'Descargados (${_service.downloadedGames.length} · ${_formatStorage(_service.totalDownloadedBytes)})',
                          child: TvFocusable(
                            borderRadius: BorderRadius.circular(18),
                            onTap: () => setState(() {
                              _onlyDownloaded = !_onlyDownloaded;
                              _visibleLimit = 60;
                            }),
                            child: Container(
                              height: 34,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                              ),
                              decoration: BoxDecoration(
                                color: _onlyDownloaded ? accent : cardSurface,
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(
                                  color: _onlyDownloaded ? accent : border,
                                  width: 0.8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.download_done_rounded,
                                    size: 15,
                                    color: _onlyDownloaded ? onAccent : accent,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    '${_service.downloadedGames.length}',
                                    style: TextStyle(
                                      color:
                                          _onlyDownloaded ? onAccent : heading,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // ── Buscador sobrio ──────────────────────────────────────────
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
                          hintText: _selectedConsole == 'all'
                              ? 'Buscar entre +22,000 juegos (PS1, KOF, Mario, PSP…)'
                              : 'Buscar en ${ArcadeCatalogService.consoleById(_selectedConsole).fullName}…',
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

              // ── FILA 1: Plataformas limpias (SIN mezclar filtros globales) ──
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
                        selected: _selectedConsole == 'all',
                        onTap: () => _selectConsole('all'),
                      ),
                      for (final c in _visibleConsoles)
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

              // ── FILA 2: Filtros Combinables Pro (aplican a LA CONSOLA ACTIVA) ──
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 6),
                  child: SizedBox(
                    height: 34,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: appPagePaddingHorizontal,
                      ),
                      children: [
                        _facetChip(
                          context,
                          icon: _consoleSupportsMp
                              ? Icons.groups_rounded
                              : Icons.person_rounded,
                          label: _consoleSupportsMp
                              ? (mpCount > 0
                                  ? 'Multijugador ($mpCount)'
                                  : 'Multijugador')
                              : 'Solo 1J (portátil)',
                          selected: _onlyMultiplayer,
                          disabled: !_consoleSupportsMp,
                          onTap: _toggleMultiplayerFilter,
                        ),
                        _facetChip(
                          context,
                          icon: Icons.translate_rounded,
                          label: espCount > 0
                              ? 'Español ($espCount)'
                              : 'Español',
                          selected: _onlySpanish,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() {
                              _onlySpanish = !_onlySpanish;
                              _visibleLimit = 60;
                            });
                            if (_onlySpanish && _selectedConsole == 'all') {
                              for (final cid in const [
                                'snes',
                                'gba',
                                'nds',
                                'psp',
                                'ps1',
                                'nes',
                              ]) {
                                unawaited(_service.loadConsoleCatalog(cid));
                              }
                            }
                          },
                        ),
                        _facetChip(
                          context,
                          icon: _onlyFavorites
                              ? Icons.favorite_rounded
                              : Icons.favorite_border_rounded,
                          label: favCount > 0
                              ? 'Favoritos ($favCount)'
                              : 'Favoritos',
                          selected: _onlyFavorites,
                          activeColor: const Color(0xFFEF4444),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() {
                              _onlyFavorites = !_onlyFavorites;
                              _visibleLimit = 60;
                            });
                          },
                        ),
                        _facetChip(
                          context,
                          icon: Icons.category_rounded,
                          label: _selectedGenre ?? 'Género',
                          selected: _selectedGenre != null,
                          trailingChevron: true,
                          onTap: () => _openGenrePicker(basePool),
                        ),
                        _facetChip(
                          context,
                          icon: Icons.star_rounded,
                          label: 'Destacados',
                          selected: _onlyFeatured,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() {
                              _onlyFeatured = !_onlyFeatured;
                              _visibleLimit = 60;
                            });
                          },
                        ),
                        if (dlCount > 0 || _onlyDownloaded)
                          _facetChip(
                            context,
                            icon: Icons.offline_pin_rounded,
                            label: 'Descargados ($dlCount)',
                            selected: _onlyDownloaded,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() {
                                _onlyDownloaded = !_onlyDownloaded;
                                _visibleLimit = 60;
                              });
                            },
                          ),
                        _facetChip(
                          context,
                          icon: _sortMode.icon,
                          label: _sortMode.label,
                          selected: _sortMode != ArcadeSortMode.featured,
                          trailingChevron: true,
                          onTap: _openSortPicker,
                        ),
                        if (_hasAnyFilter)
                          _facetChip(
                            context,
                            icon: Icons.close_rounded,
                            label: 'Limpiar',
                            selected: false,
                            onTap: _clearAllFilters,
                          ),
                      ],
                    ),
                  ),
                ),
              ),

              // ── HUB DEDICADO POR CONSOLA (al elegir PS1, Maquinitas, PSP, SNES…) ──
              if (showConsoleHub) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      appPagePaddingHorizontal,
                      8,
                      appPagePaddingHorizontal,
                      12,
                    ),
                    child: _ConsoleHubBanner(
                      console:
                          ArcadeCatalogService.consoleById(_selectedConsole),
                      totalGames: basePool.length,
                      mpCount: mpCount,
                      espCount: espCount,
                      dlCount: dlCount,
                      loading: isConsoleLoading,
                      onTapMultiplayer: _consoleSupportsMp && mpCount > 0
                          ? _toggleMultiplayerFilter
                          : null,
                      onTapSpanish: espCount > 0
                          ? () => setState(() {
                                _onlySpanish = true;
                                _visibleLimit = 60;
                              })
                          : null,
                    ),
                  ),
                ),
                if (mpConsoleGames.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title:
                          'Multijugador en ${ArcadeCatalogService.consoleById(_selectedConsole).shortName} (2–4J)',
                      games: mpConsoleGames,
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: _toggleMultiplayerFilter,
                    ),
                  ),
                if (essentialsConsoleGames.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title:
                          'Imprescindibles de ${ArcadeCatalogService.consoleById(_selectedConsole).fullName}',
                      games: essentialsConsoleGames,
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: () => setState(() {
                        _onlyFeatured = true;
                        _visibleLimit = 60;
                      }),
                    ),
                  ),
              ],

              // ── Descubrimiento Editorial Home (cuando Todo y sin filtros) ──
              if (showEditorialDiscovery) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 8),
                    child: _ArcadeHeroCarousel(
                      games: _heroGames,
                      service: _service,
                      onPlay: _playGame,
                      onDetails: _showGameDetails,
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: ArcadeConsoleShowcase(
                      selectedConsoleId: _selectedConsole,
                      onSelectConsole: _selectConsole,
                      consoles: _visibleConsoles,
                    ),
                  ),
                ),
                if (_service.recentGames.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _ArcadeContinuePlayingRail(
                      games: _service.recentGames,
                      service: _service,
                      onPlay: _playGame,
                      onDetails: _showGameDetails,
                    ),
                  ),
                if (_service.favoriteGames.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'Tus Favoritos',
                      games: _service.favoriteGames,
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: () => setState(() {
                        _onlyFavorites = true;
                        _visibleLimit = 60;
                      }),
                    ),
                  ),
                // Riel visual de Sagas / Colecciones (Mario, Pokémon, KOF, Metal Slug, DBZ…)
                SliverToBoxAdapter(
                  child: _ArcadeSagasRail(
                    selectedSaga: _selectedSaga,
                    onSelectSaga: (sagaId) {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _selectedSaga = sagaId;
                        _visibleLimit = 60;
                      });
                      for (final c in _visibleConsoles) {
                        unawaited(_service.loadConsoleCatalog(c.id));
                      }
                      _scrollToTop();
                    },
                  ),
                ),
                if (mpAllGames.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'Multijugador (2–4J · En Línea y Local)',
                      games: mpAllGames,
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: _selectMultiplayerSection,
                    ),
                  ),
                SliverToBoxAdapter(
                  child: _ArcadeTop10Rail(
                    games: _top10Games,
                    onTap: _showGameDetails,
                  ),
                ),
                if (_isConsoleVisible('arcade'))
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'Maquinitas · Neo Geo y Capcom',
                      games: _railGamesForConsoles(const ['arcade']),
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: () => _selectConsole('arcade'),
                    ),
                  ),
                if (_isConsoleVisible('ps2'))
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'PlayStation 2 · Regalo Año Nuevo',
                      games: _railGamesForConsoles(const ['ps2']),
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: () => _selectConsole('ps2'),
                    ),
                  ),
                if (_isConsoleVisible('wii'))
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'Nintendo Wii · Dolphin (4 GB+ RAM)',
                      games: _railGamesForConsoles(const ['wii']),
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: () => _selectConsole('wii'),
                    ),
                  ),
                if (!_deviceKind.isTv && !kTvLight)
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'Xbox, Wii U y Switch (Solo teléfono · Vulkan / 8 GB RAM)',
                      games: _railGamesForConsoles(
                        const ['xbox', 'xbox360', 'xbox_one', 'wiiu', 'switch'],
                        limit: 16,
                      ),
                      service: _service,
                      onTap: _showGameDetails,
                    ),
                  ),
                if (_isConsoleVisible('psp'))
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'PlayStation Portable (PSP · 2× HD)',
                      games: _railGamesForConsoles(const ['psp']),
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: () => _selectConsole('psp'),
                    ),
                  ),
                if (_isConsoleVisible('ps1'))
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'PlayStation 1 · Clásicos 32-bit HD',
                      games: _railGamesForConsoles(const ['ps1']),
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: () => _selectConsole('ps1'),
                    ),
                  ),
                if (_isConsoleVisible('snes'))
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'Imprescindibles de Super Nintendo',
                      games: _railGamesForConsoles(const ['snes']),
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: () => _selectConsole('snes'),
                    ),
                  ),
                if (_isConsoleVisible('n64'))
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: 'Clásicos de Nintendo 64',
                      games: _railGamesForConsoles(const ['n64']),
                      service: _service,
                      onTap: _showGameDetails,
                      onMore: () => _selectConsole('n64'),
                    ),
                  ),
                if (_isConsoleVisible('nds') || _isConsoleVisible('gba'))
                  SliverToBoxAdapter(
                    child: _ArcadeContentRail(
                      title: _isConsoleVisible('nds')
                          ? 'Nintendo DS y Game Boy Advance'
                          : 'Game Boy Advance',
                      games: _railGamesForConsoles(const ['nds', 'gba']),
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

              // ── Encabezado de Cuadrícula ─────────────────────────────────
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal,
                    10,
                    appPagePaddingHorizontal,
                    8,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          _activeSummaryTitle(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: appListCardTitleStyle(context),
                        ),
                      ),
                      const SizedBox(width: 8),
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

              // ── Cuadrícula Editorial 2:3 ─────────────────────────────────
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
                                : 'No hay juegos que coincidan con estos filtros.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: heading,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (_hasAnyFilter && !isConsoleLoading) ...[
                            const SizedBox(height: 12),
                            FilledButton.tonal(
                              onPressed: _clearAllFilters,
                              child: const Text('Limpiar filtros'),
                            ),
                          ],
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
                          downloaded: _service.isDownloadedFast(g),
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
          const Positioned(
            bottom: 16,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Center(child: ArcadeModDownloadPill()),
            ),
          ),
        ],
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
    Color? accentOverride,
  }) {
    final accent = accentOverride ?? AppColors.accentFor(context);
    final onAccent =
        accent.computeLuminance() > 0.55 ? Colors.black : Colors.white;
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
            width: 0.85,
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

  Widget _facetChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    bool disabled = false,
    bool trailingChevron = false,
    Color? activeColor,
  }) {
    final accent = activeColor ?? AppColors.accentFor(context);
    final onAccent =
        accent.computeLuminance() > 0.55 ? Colors.black : Colors.white;
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final subColor = AppColors.contentSubtitleFor(context);

    final fg = selected
        ? onAccent
        : (disabled ? subColor.withValues(alpha: 0.48) : subColor);

    return TvFocusable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      margin: const EdgeInsets.only(right: 7),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? accent
              : (disabled ? surface.withValues(alpha: 0.45) : surface),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? accent
                : (disabled ? border.withValues(alpha: 0.45) : border),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: fg),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
            if (trailingChevron) ...[
              const SizedBox(width: 2),
              Icon(Icons.keyboard_arrow_down_rounded, size: 14, color: fg),
            ],
          ],
        ),
      ),
    );
  }
}

/// Hub Editorial por Consola con fondo real de imagen de la plataforma y
/// paleta 100% sobria nativa de Inutix TV (cero bloques de color neón de IA).
class _ConsoleHubBanner extends StatelessWidget {
  final ArcadeConsole console;
  final int totalGames;
  final int mpCount;
  final int espCount;
  final int dlCount;
  final bool loading;
  final VoidCallback? onTapMultiplayer;
  final VoidCallback? onTapSpanish;

  const _ConsoleHubBanner({
    required this.console,
    required this.totalGames,
    required this.mpCount,
    required this.espCount,
    required this.dlCount,
    required this.loading,
    this.onTapMultiplayer,
    this.onTapSpanish,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final cardSurface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final supportsMp =
        ArcadeCatalogService.consoleSupportsMultiplayer(console.id);
    final bgUrl = ArcadeConsoleShowcase.backdropUrlForConsole(console.id);
    final baseShade = isDark ? const Color(0xFF0E1016) : const Color(0xFF141720);

    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Container(
        decoration: BoxDecoration(
          color: baseShade,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: border, width: 0.9),
        ),
        child: Stack(
          children: [
            // Imagen de fondo real de la consola (estilo categorías de Cine / Hero)
            if (bgUrl != null && bgUrl.isNotEmpty)
              Positioned.fill(
                child: Opacity(
                  opacity: 0.42,
                  child: FastArtwork(
                    url: bgUrl,
                    tier: ArtworkTier.backdrop,
                    cacheWidth: 720,
                    fit: BoxFit.cover,
                    errorWidget: const SizedBox.shrink(),
                  ),
                ),
              ),
            // Velo editorial oscuro (68–92%) para contraste impecable sin ruido de color
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      baseShade.withValues(alpha: 0.94),
                      baseShade.withValues(alpha: 0.78),
                      baseShade.withValues(alpha: 0.42),
                    ],
                    stops: const [0.0, 0.58, 1.0],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          console.shortName.toUpperCase(),
                          style: TextStyle(
                            color: onAccent,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.6,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.14),
                            width: 0.6,
                          ),
                        ),
                        child: Text(
                          ArcadeCatalogService.consoleCoreName(console.id),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const Spacer(),
                      Text(
                        console.yearRange,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.72),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 9),
                  Text(
                    console.fullName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -0.4,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    console.isHeavyPlatform
                        ? '${console.statusBadge.contains('GB') ? '${console.statusBadge} RAM recomendada' : '${console.statusBadge} · ${console.minRamGb} GB RAM recomendada'}\n${console.capacityNote}'
                        : loading
                            ? 'Cargando biblioteca completa…'
                            : '$totalGames juegos${supportsMp ? ' · $mpCount multijugador' : ' · Portátil 1J'}${espCount > 0 ? ' · $espCount en español' : ''}${dlCount > 0 ? ' · $dlCount offline' : ''}',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.78),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (onTapMultiplayer != null || onTapSpanish != null) ...[
                    const SizedBox(height: 11),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (onTapMultiplayer != null)
                          GestureDetector(
                            onTap: onTapMultiplayer,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6.5,
                              ),
                              decoration: BoxDecoration(
                                color: accent,
                                borderRadius: BorderRadius.circular(18),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.groups_rounded,
                                    size: 14,
                                    color: onAccent,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    'Multijugador ($mpCount)',
                                    style: TextStyle(
                                      color: onAccent,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        if (onTapSpanish != null)
                          GestureDetector(
                            onTap: onTapSpanish,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6.5,
                              ),
                              decoration: BoxDecoration(
                                color: cardSurface.withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.22),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.translate_rounded,
                                    size: 13.5,
                                    color: Colors.white,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    'En Español ($espCount)',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11.5,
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
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Riel horizontal de Sagas Icónicas con carátula real inclinada a la derecha
/// y superficie sobria del tema de la app (idéntico a Categorías en Buscar).
class _ArcadeSagasRail extends StatelessWidget {
  final String? selectedSaga;
  final ValueChanged<String> onSelectSaga;

  const _ArcadeSagasRail({
    required this.selectedSaga,
    required this.onSelectSaga,
  });

  static String? _artworkForSaga(String sagaId) {
    for (final g in ArcadeCatalogService.featuredClassics) {
      if (ArcadeCatalogService.inferSagaId(g.title) == sagaId &&
          g.boxartUrl.isNotEmpty) {
        return g.boxartUrl;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final cardSurface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = AppColors.cardRadiusFor(context);

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              appPagePaddingHorizontal,
              0,
              appPagePaddingHorizontal,
              8,
            ),
            child: Text(
              'Explorar por Saga',
              style: appSectionTitleStyle(context),
            ),
          ),
          SizedBox(
            height: 62,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: appPagePaddingHorizontal,
              ),
              itemCount: ArcadeCatalogService.sagas.length,
              separatorBuilder: (_, __) => const SizedBox(width: 9),
              itemBuilder: (context, idx) {
                final s = ArcadeCatalogService.sagas[idx];
                final active = selectedSaga == s.id;
                final artUrl = _artworkForSaga(s.id);
                return TvFocusable(
                  borderRadius: BorderRadius.circular(radius),
                  onTap: () => onSelectSaga(s.id),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(radius),
                    child: Container(
                      width: 148,
                      decoration: BoxDecoration(
                        color: cardSurface,
                        borderRadius: BorderRadius.circular(radius),
                        border: Border.all(
                          color: active ? accent : border,
                          width: active ? 1.4 : 0.85,
                        ),
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (artUrl != null && artUrl.isNotEmpty)
                            Positioned(
                              right: -8,
                              top: -4,
                              bottom: -4,
                              width: 72,
                              child: Transform.rotate(
                                angle: 0.14,
                                child: Opacity(
                                  opacity: isDark ? 0.58 : 0.48,
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: FastArtwork(
                                      url: artUrl,
                                      tier: ArtworkTier.thumbnail,
                                      cacheWidth: 180,
                                      fit: BoxFit.cover,
                                      errorWidget: const SizedBox.shrink(),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.centerLeft,
                                  end: Alignment.centerRight,
                                  colors: [
                                    cardSurface.withValues(alpha: 0.96),
                                    cardSurface.withValues(alpha: 0.70),
                                    Colors.transparent,
                                  ],
                                  stops: const [0.0, 0.56, 1.0],
                                ),
                              ),
                            ),
                          ),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 12, right: 44),
                              child: Text(
                                s.label,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: active ? accent : heading,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                  height: 1.15,
                                  letterSpacing: -0.1,
                                ),
                              ),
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
        ],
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
                    final downloaded = widget.service.isDownloadedFast(game);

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
                            showFallbackTitle: false,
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
                                          if (dl.isDownloading)
                                            ValueListenableBuilder<int>(
                                              valueListenable: widget.service
                                                  .downloadProgressNotifier,
                                              builder: (_, __, ___) {
                                                final live = widget.service
                                                    .downloadStateOf(game.id);
                                                final pct =
                                                    (live.progress * 100)
                                                        .round();
                                                return Text(
                                                  '$pct%',
                                                  style: const TextStyle(
                                                    color: AppColors
                                                        .playbackPrimaryForeground,
                                                    fontSize: 13.5,
                                                    fontWeight: FontWeight.w800,
                                                  ),
                                                );
                                              },
                                            )
                                          else
                                            const Text(
                                              'Jugar',
                                              style: TextStyle(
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
              final downloaded = service.isDownloadedFast(g);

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
                        showFallbackTitle: false,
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
                downloaded: service.isDownloadedFast(g),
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
        if (!mounted) {
          client.dispose();
          return;
        }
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
