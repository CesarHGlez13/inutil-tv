import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/arcade_catalog_service.dart';
import '../services/arcade_console_profiles.dart';
import '../services/arcade_device_kind_service.dart';
import '../services/arcade_native_retro_service.dart';
import '../screens/arcade_emulator_manager_screen.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import 'arcade_poster_card.dart';
import 'tv_focusable.dart';

/// Ficha editorial a pantalla completa de un juego de Inutix Arcade —
/// diseñada con la misma estética cinematográfica que `VodDetailModal`
/// (Películas, Series y Anime):
/// - Lienzo superior inmersivo (~42% del alto) con captura real del juego +
///   carátula oficial nítida y viñeta hacia el fondo del tema activo.
/// - Botón primario píldora blanca pura (`▶ Jugar ahora`) + botón secundario
///   de descarga offline / eliminar ROM.
/// - Metadatos claros, capacidades del emulador y riel «Títulos similares».
class ArcadeDetailModal extends StatefulWidget {
  final ArcadeGame game;
  final Future<void> Function(ArcadeGame game) onPlay;
  final Future<void> Function(ArcadeGame game)? onPlayMultiplayer;
  final void Function(ArcadeGame game) onSelectSimilar;

  const ArcadeDetailModal({
    super.key,
    required this.game,
    required this.onPlay,
    this.onPlayMultiplayer,
    required this.onSelectSimilar,
  });

  static Future<void> show(
    BuildContext context, {
    required ArcadeGame game,
    required Future<void> Function(ArcadeGame game) onPlay,
    Future<void> Function(ArcadeGame game)? onPlayMultiplayer,
    required void Function(ArcadeGame game) onSelectSimilar,
  }) {
    final isTv = TvModeService.of(context);
    return Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        fullscreenDialog: true,
        opaque: true,
        pageBuilder: (_, __, ___) => ArcadeDetailModal(
          game: game,
          onPlay: onPlay,
          onPlayMultiplayer: onPlayMultiplayer,
          onSelectSimilar: onSelectSimilar,
        ),
        transitionsBuilder: (_, animation, __, child) {
          if (isTv) {
            return FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
              ),
              child: child,
            );
          }
          final tween = Tween(
            begin: const Offset(0, 1),
            end: Offset.zero,
          ).chain(CurveTween(curve: Curves.easeOutCubic));
          return SlideTransition(position: animation.drive(tween), child: child);
        },
      ),
    );
  }

  @override
  State<ArcadeDetailModal> createState() => _ArcadeDetailModalState();
}

class _ArcadeDetailModalState extends State<ArcadeDetailModal> {
  final _service = ArcadeCatalogService.instance;
  bool _hasSave = false;
  bool? _coreInstalled;
  bool? _switchKeysPresent;
  bool _importingSwitchKeys = false;
  ArcadeDeviceKind? _deviceKind;
  late List<ArcadeGame> _similar;

  @override
  void initState() {
    super.initState();
    _similar = _service.findSimilarGames(widget.game, limit: 10);
    unawaited(_checkSaveState());
    unawaited(_checkCoreInstalled());
  }

  Future<void> _checkSaveState() async {
    final exists = await _service.hasSaveState(widget.game.id);
    if (mounted) setState(() => _hasSave = exists);
  }

  Future<void> _checkCoreInstalled() async {
    final console = ArcadeCatalogService.consoleById(widget.game.consoleId);
    final kind = await ArcadeDeviceKindService.instance.getDeviceKind();
    final exists =
        await ArcadeNativeRetroService.getCoreExists(widget.game.consoleId);
    if (!console.isHeavyPlatform && exists) return;
    bool? switchKeys;
    if (widget.game.consoleId == 'switch') {
      final st = await ArcadeNativeRetroService.getSwitchRuntimeStatus();
      switchKeys = st['keysPresent'] == true;
    }
    if (mounted) {
      setState(() {
        _deviceKind = kind;
        _coreInstalled = exists;
        if (switchKeys != null) _switchKeysPresent = switchKeys;
      });
    }
  }

  Future<void> _importSwitchKeys() async {
    if (_importingSwitchKeys || !mounted) return;
    setState(() => _importingSwitchKeys = true);
    try {
      final res = await ArcadeNativeRetroService.pickSwitchKeys();
      if (!mounted) return;
      if (res['cancelled'] == true) return;
      final ok = res['ok'] == true || res['keysPresent'] == true;
      setState(() => _switchKeysPresent = ok);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Llaves prod.keys importadas en el motor Switch.'
                : 'No se detectaron llaves válidas en el archivo seleccionado.',
          ),
        ),
      );
    } on PlatformException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e.message?.trim().isNotEmpty == true
                ? e.message!
                : 'No se pudieron importar las llaves prod.keys.',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _importingSwitchKeys = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final game = widget.game;
    final console = ArcadeCatalogService.consoleById(game.consoleId);
    final consoleColor = Color(console.accentHex);
    final scaffoldBg = Theme.of(context).scaffoldBackgroundColor;
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final elevated = AppColors.elevatedSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final accent = AppColors.accentFor(context);
    final screenH = MediaQuery.of(context).size.height;
    final heroH = (screenH * 0.42).clamp(250.0, 390.0);

    return Scaffold(
      backgroundColor: scaffoldBg,
      body: ListenableBuilder(
        listenable: Listenable.merge([
          _service,
          _service.downloadProgressNotifier,
        ]),
        builder: (context, _) {
          final downloaded = _service.isDownloaded(game);
          final dl = _service.downloadStateOf(game.id);

          return Stack(
            children: [
              CustomScrollView(
                slivers: [
                  // ── Lienzo Hero Cinematográfico (captura + degradado + carátula) ──
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: heroH,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ArcadeBoxartCanvas(
                            game: game,
                            consoleColor: consoleColor,
                            consoleShort: console.shortName,
                            preferBackdrop: true,
                            showFallbackTitle: false,
                          ),
                          // Viñeta cinematográfica hacia el color del scaffold
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.48),
                                  Colors.black.withValues(alpha: 0.16),
                                  scaffoldBg.withValues(alpha: 0.84),
                                  scaffoldBg,
                                ],
                                stops: const [0.0, 0.35, 0.78, 1.0],
                              ),
                            ),
                          ),
                          // Carátula oficial flotante + título centrado (igual que VodDetailModal)
                          Positioned(
                            left: appPagePaddingHorizontal,
                            right: appPagePaddingHorizontal,
                            bottom: 12,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: game.hasLandscapeBoxart ? 168 : 114,
                                  height: game.hasLandscapeBoxart ? 118 : 148,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: Colors.white.withValues(alpha: 0.2),
                                      width: 1,
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color:
                                            Colors.black.withValues(alpha: 0.65),
                                        blurRadius: 24,
                                        offset: const Offset(0, 10),
                                      ),
                                    ],
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: ArcadeBoxartCanvas(
                                    game: game,
                                    consoleColor: consoleColor,
                                    consoleShort: console.shortName,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  game.title,
                                  textAlign: TextAlign.center,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: heading,
                                    fontSize: 22,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.6,
                                    height: 1.12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // ── Metadatos + Chips editoriales ────────────────────────────
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        appPagePaddingHorizontal,
                        4,
                        appPagePaddingHorizontal,
                        0,
                      ),
                      child: Column(
                        children: [
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              _MetaPill(
                                label: console.fullName,
                                bg: consoleColor.withValues(alpha: 0.18),
                                fg: consoleColor,
                                border: consoleColor.withValues(alpha: 0.35),
                              ),
                              if (game.year.isNotEmpty)
                                _MetaPill(
                                  label: game.year,
                                  bg: elevated,
                                  fg: subtitle,
                                  border: border,
                                ),
                              _MetaPill(
                                label: game.genre,
                                bg: elevated,
                                fg: subtitle,
                                border: border,
                              ),
                              if (game.isSpanish)
                                const _MetaPill(
                                  label: 'Español',
                                  bg: Color(0x28059669),
                                  fg: Color(0xFF6EE7B7),
                                  border: Color(0x66059669),
                                ),
                              _MetaPill(
                                label: game.isMultiplayer
                                    ? (game.multiplayerNote.isNotEmpty &&
                                            !game.multiplayerNote
                                                .toLowerCase()
                                                .contains('core ') &&
                                            !game.multiplayerNote
                                                .toLowerCase()
                                                .contains('solo teléfono')
                                        ? '${game.playersBadge} · ${game.multiplayerNote}'
                                        : game.playersLabel)
                                    : '1 jugador',
                                bg: game.isMultiplayer
                                    ? const Color(0x284F46E5)
                                    : elevated,
                                fg: game.isMultiplayer
                                    ? const Color(0xFFA5B4FC)
                                    : subtitle,
                                border: game.isMultiplayer
                                    ? const Color(0x666366F1)
                                    : border,
                              ),
                              if (game.sizeLabel.isNotEmpty)
                                _MetaPill(
                                  label: game.sizeLabel,
                                  bg: elevated,
                                  fg: subtitle,
                                  border: border,
                                ),
                              if (downloaded)
                                const _MetaPill(
                                  label: '✓ Listo offline',
                                  bg: Color(0x2810B981),
                                  fg: Color(0xFF34D399),
                                  border: Color(0x6610B981),
                                ),
                              if (_hasSave)
                                _MetaPill(
                                  label: 'Partida guardada',
                                  bg: accent.withValues(alpha: 0.16),
                                  fg: accent,
                                  border: accent.withValues(alpha: 0.35),
                                ),
                              if (console.isHeavyPlatform) ...[
                                _MetaPill(
                                  label: console.statusBadge,
                                  bg: const Color(0x28F59E0B),
                                  fg: const Color(0xFFFCD34D),
                                  border: const Color(0x66F59E0B),
                                ),
                                if (!console.statusBadge.contains('GB'))
                                  _MetaPill(
                                    label: '${console.minRamGb} GB RAM rec.',
                                    bg: elevated,
                                    fg: subtitle,
                                    border: border,
                                  ),
                                if (_coreInstalled == false)
                                  GestureDetector(
                                    onTap: () {
                                      unawaited(
                                        Navigator.of(context)
                                            .push(
                                              MaterialPageRoute<void>(
                                                builder: (_) =>
                                                    const ArcadeEmulatorManagerScreen(),
                                              ),
                                            )
                                            .then((_) {
                                          if (mounted) {
                                            unawaited(_checkCoreInstalled());
                                          }
                                        }),
                                      );
                                    },
                                    child: const _MetaPill(
                                      label: 'Core no instalado · Descargar',
                                      bg: Color(0x28EF4444),
                                      fg: Color(0xFFFCA5A5),
                                      border: Color(0x66EF4444),
                                    ),
                                  ),
                                if (game.consoleId == 'switch' &&
                                    _switchKeysPresent == true)
                                  const _MetaPill(
                                    label: '✓ prod.keys listas',
                                    bg: Color(0x2810B981),
                                    fg: Color(0xFF34D399),
                                    border: Color(0x6610B981),
                                  ),
                                if (game.consoleId == 'switch' &&
                                    _switchKeysPresent == false)
                                  GestureDetector(
                                    onTap: _importingSwitchKeys
                                        ? null
                                        : _importSwitchKeys,
                                    child: _MetaPill(
                                      label: _importingSwitchKeys
                                          ? 'Importando llaves…'
                                          : 'Importar prod.keys',
                                      bg: accent.withValues(alpha: 0.18),
                                      fg: accent,
                                      border: accent.withValues(alpha: 0.45),
                                    ),
                                  ),
                              ],
                              if (game.isPendingRom)
                                const _MetaPill(
                                  label: 'ROM pendiente',
                                  bg: Color(0x28F59E0B),
                                  fg: Color(0xFFFCD34D),
                                  border: Color(0x66F59E0B),
                                ),
                            ],
                          ),
                          const SizedBox(height: 18),

                          // Progreso de descarga en tiempo real si está bajando
                          if (dl.isDownloading) ...[
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: LinearProgressIndicator(
                                value: dl.progress > 0 ? dl.progress : null,
                                minHeight: 5,
                                backgroundColor: elevated,
                                color: accent,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              dl.totalBytes > 0
                                  ? 'Descargando ROM… ${(dl.progress * 100).round()}% · '
                                      '${(dl.receivedBytes / (1024 * 1024)).toStringAsFixed(0)} / '
                                      '${(dl.totalBytes / (1024 * 1024)).toStringAsFixed(0)} MB'
                                  : 'Descargando ROM… ${(dl.progress * 100).round()}%',
                              style: TextStyle(
                                color: subtitle,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 14),
                          ],

                          // Sinopsis editorial
                          if (game.description.isNotEmpty)
                            Text(
                              game.description,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: subtitle,
                                fontSize: 13.5,
                                height: 1.48,
                              ),
                            )
                          else
                            Text(
                              'Clásico oficial de ${console.fullName} (región ${game.region}). Descarga la ROM una sola vez para jugar sin conexión con controles táctiles Pro o mando Bluetooth/USB.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: subtitle,
                                fontSize: 13.5,
                                height: 1.48,
                              ),
                            ),

                          const SizedBox(height: 20),

                          // Tarjeta sobria de compatibilidad del emulador
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              color: surface,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: border, width: 0.8),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: _FeatureBadge(
                                    icon: Icons.touch_app_rounded,
                                    label: 'Táctil Pro',
                                    color: heading,
                                    sub: subtitle,
                                  ),
                                ),
                                Expanded(
                                  child: _FeatureBadge(
                                    icon: Icons.sports_esports_rounded,
                                    label: 'Mando BT',
                                    color: heading,
                                    sub: subtitle,
                                  ),
                                ),
                                Expanded(
                                  child: _FeatureBadge(
                                    icon: Icons.save_rounded,
                                    label: 'Guardado',
                                    color: heading,
                                    sub: subtitle,
                                  ),
                                ),
                                Expanded(
                                  child: _FeatureBadge(
                                    icon: Icons.wifi_off_rounded,
                                    label: 'Offline',
                                    color: heading,
                                    sub: subtitle,
                                  ),
                                ),
                              ],
                            ),
                          ),

                          if (game.isMultiplayer &&
                              widget.onPlayMultiplayer != null) ...[
                            const SizedBox(height: 12),
                            TvFocusable(
                              key: const ValueKey(
                                  'arcade-detail-multiplayer-cta'),
                              borderRadius: BorderRadius.circular(14),
                              onTap: dl.isDownloading
                                  ? null
                                  : () async {
                                      HapticFeedback.mediumImpact();
                                      Navigator.of(context).pop();
                                      await widget.onPlayMultiplayer!(game);
                                    },
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: [
                                      accent.withValues(alpha: 0.22),
                                      const Color(0xFF4F46E5)
                                          .withValues(alpha: 0.16),
                                    ],
                                  ),
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: accent.withValues(alpha: 0.45),
                                    width: 0.9,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 38,
                                      height: 38,
                                      decoration: BoxDecoration(
                                        color: accent.withValues(alpha: 0.2),
                                        borderRadius: BorderRadius.circular(11),
                                      ),
                                      child: Icon(
                                        Icons.groups_rounded,
                                        color: accent,
                                        size: 21,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Jugar con amigos (${game.playersBadge})',
                                            style: TextStyle(
                                              color: heading,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            'Crea una sala En Línea (código 6 letras) o Local Wi-Fi',
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: subtitle,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: accent,
                                        borderRadius: BorderRadius.circular(18),
                                      ),
                                      child: Text(
                                        'Crear sala',
                                        style: TextStyle(
                                          color: AppColors.onAccentFor(context),
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                        ),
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

                  // ── Carrusel «Títulos similares» (igual que VodDetailModal) ──
                  if (_similar.isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 24),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: appPagePaddingHorizontal,
                              ),
                              child: Text(
                                'Títulos Similares',
                                style: appSectionTitleStyle(context),
                              ),
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              height: 246,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: appPagePaddingHorizontal,
                                  vertical: 6,
                                ),
                                itemCount: _similar.length,
                                separatorBuilder: (_, __) =>
                                    const SizedBox(width: 14),
                                itemBuilder: (_, i) {
                                  final s = _similar[i];
                                  return ArcadePosterCard(
                                    key: ValueKey('sim-${s.id}'),
                                    game: s,
                                    downloaded: _service.isDownloaded(s),
                                    downloadState:
                                        _service.downloadStateOf(s.id),
                                    width: 124,
                                    height: 184,
                                    onTap: () {
                                      Navigator.of(context).pop();
                                      widget.onSelectSimilar(s);
                                    },
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                  const SliverToBoxAdapter(child: SizedBox(height: 112)),
                ],
              ),

              // ── Botón cerrar superior izquierda (idéntico a VodDetailModal) ──
              Positioned(
                top: 8,
                left: 12,
                child: SafeArea(
                  child: TvFocusable(
                    borderRadius: BorderRadius.circular(22),
                    onTap: () => Navigator.of(context).pop(),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.56),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.16),
                        ),
                      ),
                      child: const Icon(
                        Icons.close_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ),

              // ── Botón Favorito (❤️) superior derecha ──────────────────────
              Positioned(
                top: 8,
                right: 12,
                child: SafeArea(
                  child: Builder(
                    builder: (_) {
                      final isFav = _service.isFavorite(game.id);
                      return TvFocusable(
                        borderRadius: BorderRadius.circular(22),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          unawaited(_service.toggleFavorite(game));
                        },
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: isFav
                                ? const Color(0xFFEF4444).withValues(alpha: 0.85)
                                : Colors.black.withValues(alpha: 0.56),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isFav
                                  ? Colors.white.withValues(alpha: 0.55)
                                  : Colors.white.withValues(alpha: 0.16),
                            ),
                          ),
                          child: Icon(
                            isFav
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

              // ── Barra CTA inferior fija (píldora blanca Jugar + Descargar/Borrar) ──
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        scaffoldBg.withValues(alpha: 0.0),
                        scaffoldBg.withValues(alpha: 0.94),
                        scaffoldBg,
                      ],
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        appPagePaddingHorizontal,
                        14,
                        appPagePaddingHorizontal,
                        14,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Builder(
                              builder: (_) {
                                final profile =
                                    ArcadeConsoleProfiles.findAny(game.consoleId);
                                final dev = _deviceKind;
                                final missingVulkan = console.requiresVulkan &&
                                    dev != null &&
                                    dev.apiLevel > 0 &&
                                    !dev.supportsVulkan;
                                final lowApi = console.isHeavyPlatform &&
                                    dev != null &&
                                    dev.apiLevel > 0 &&
                                    dev.apiLevel < console.minApi;
                                final noCoreAtAll = console.isHeavyPlatform &&
                                    profile?.coreFile.isEmpty == true;
                                final blockedHeavy = console.isHeavyPlatform &&
                                    (noCoreAtAll || missingVulkan || lowApi);
                                final blocked =
                                    game.isPendingRom || blockedHeavy;
                                final String label;
                                if (dl.isDownloading) {
                                  label = 'Descargando ${(dl.progress * 100).round()}%';
                                } else if (game.isPendingRom) {
                                  label = 'ROM pendiente';
                                } else if (missingVulkan) {
                                  label = 'Requiere Vulkan';
                                } else if (lowApi) {
                                  label = 'Requiere Android API ${console.minApi}+';
                                } else if (noCoreAtAll) {
                                  label = 'Sin core estable';
                                } else if (_coreInstalled == false) {
                                  label = 'Descargar emulador y jugar';
                                } else if (_hasSave) {
                                  label = 'Continuar partida';
                                } else if (downloaded) {
                                  label = 'Jugar ahora';
                                } else {
                                  label = 'Descargar y jugar';
                                }
                                return TvFocusable(
                                  borderRadius: BorderRadius.circular(28),
                                  onTap: (dl.isDownloading || blocked)
                                      ? null
                                      : () async {
                                          Navigator.of(context).pop();
                                          await widget.onPlay(game);
                                        },
                                  child: Container(
                                    height: 50,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14),
                                    decoration: BoxDecoration(
                                      color: blocked
                                          ? elevated
                                          : AppColors.playbackPrimaryBackground,
                                      borderRadius: BorderRadius.circular(28),
                                      border: blocked
                                          ? Border.all(color: border)
                                          : null,
                                    ),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          dl.isDownloading
                                              ? Icons.downloading_rounded
                                              : (blocked
                                                  ? Icons.info_outline_rounded
                                                  : Icons.play_arrow_rounded),
                                          size: 22,
                                          color: blocked
                                              ? subtitle
                                              : AppColors
                                                  .playbackPrimaryForeground,
                                        ),
                                        const SizedBox(width: 6),
                                        Flexible(
                                          child: Text(
                                            label,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: blocked
                                                  ? subtitle
                                                  : AppColors
                                                      .playbackPrimaryForeground,
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w900,
                                              letterSpacing: -0.2,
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
                          if (game.isMultiplayer &&
                              widget.onPlayMultiplayer != null) ...[
                            const SizedBox(width: 10),
                            Tooltip(
                              message: 'Jugar con amigos (${game.playersBadge})',
                              child: TvFocusable(
                                borderRadius: BorderRadius.circular(25),
                                onTap: dl.isDownloading
                                    ? null
                                    : () async {
                                        HapticFeedback.mediumImpact();
                                        Navigator.of(context).pop();
                                        await widget.onPlayMultiplayer!(game);
                                      },
                                child: Container(
                                  width: 50,
                                  height: 50,
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.18),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: accent.withValues(alpha: 0.55),
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.groups_rounded,
                                    color: accent,
                                    size: 22,
                                  ),
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 10),
                          TvFocusable(
                            borderRadius: BorderRadius.circular(25),
                            onTap: (dl.isDownloading || game.isPendingRom)
                                ? null
                                : () async {
                                    HapticFeedback.selectionClick();
                                    if (downloaded) {
                                      await _service.deleteRom(game);
                                    } else {
                                      await _service.downloadRom(game);
                                    }
                                  },
                            child: Container(
                              width: 50,
                              height: 50,
                              decoration: BoxDecoration(
                                color: elevated,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: downloaded
                                      ? AppColors.liveRed.withValues(alpha: 0.45)
                                      : border,
                                ),
                              ),
                              child: Icon(
                                downloaded
                                    ? Icons.delete_outline_rounded
                                    : Icons.download_rounded,
                                color:
                                    downloaded ? AppColors.liveRed : heading,
                                size: 22,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _MetaPill extends StatelessWidget {
  final String label;
  final Color bg;
  final Color fg;
  final Color border;

  const _MetaPill({
    required this.label,
    required this.bg,
    required this.fg,
    required this.border,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: border, width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _FeatureBadge extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final Color sub;

  const _FeatureBadge({
    required this.icon,
    required this.label,
    required this.color,
    required this.sub,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 19, color: color),
        const SizedBox(height: 5),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: sub,
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
