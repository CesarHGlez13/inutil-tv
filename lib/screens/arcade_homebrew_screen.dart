import 'dart:async';
import 'package:flutter/material.dart';

import '../services/arcade_catalog_service.dart';
import '../services/arcade_homebrew_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../widgets/tv_focusable.dart';
import 'arcade_emulator_screen.dart';

/// Sección independiente **Homebrew Legal** de Inutix Arcade.
///
/// Reúne software homebrew 100% legal con enlaces directos verificados
/// (sin login, sin Archive.org), separado del catálogo comercial.
class ArcadeHomebrewScreen extends StatefulWidget {
  const ArcadeHomebrewScreen({super.key});

  @override
  State<ArcadeHomebrewScreen> createState() => _ArcadeHomebrewScreenState();
}

class _ArcadeHomebrewScreenState extends State<ArcadeHomebrewScreen> {
  final _service = ArcadeHomebrewService.instance;
  final _catalog = ArcadeCatalogService.instance;
  final _searchCtrl = TextEditingController();
  late final FocusNode _searchFocus = TvFocusable.createTextFieldFocusNode(
    controller: _searchCtrl,
    tvKeyboardTitle: 'Buscar en Homebrew Legal',
    onChanged: (v) => setState(() => _query = v),
  );

  String _selectedConsole = 'all';
  String _query = '';

  @override
  void initState() {
    super.initState();
    unawaited(_service.loadCachedOrCurated());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<ArcadeGame> get _filteredItems {
    final q = _query.trim().toLowerCase();
    return _service.items.where((g) {
      if (_selectedConsole != 'all' && g.consoleId != _selectedConsole) {
        return false;
      }
      if (q.isEmpty) return true;
      final console = ArcadeCatalogService.consoleById(g.consoleId);
      final sourceLabel = ArcadeHomebrewSource.labelOf(g.archiveId);
      return g.title.toLowerCase().contains(q) ||
          g.fileName.toLowerCase().contains(q) ||
          g.description.toLowerCase().contains(q) ||
          console.shortName.toLowerCase().contains(q) ||
          console.fullName.toLowerCase().contains(q) ||
          sourceLabel.toLowerCase().contains(q);
    }).toList();
  }

  Future<void> _onRefresh() async {
    await _service.fetchLiveCatalog(forceRefresh: true);
  }

  Future<void> _handleAction(ArcadeGame game) async {
    if (_service.needsDirectPathVerification(game)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Ruta directa pendiente de verificación para ${game.title} (${game.fileName}).',
          ),
        ),
      );
      return;
    }

    if (_service.isInstalled(game)) {
      final romFile = await _catalog.localRomFile(game);
      if (!mounted) return;
      if (await romFile.exists() && await romFile.length() > 1024) {
        if (!mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ArcadeEmulatorScreen(
              game: game,
              romFile: romFile,
            ),
          ),
        );
        return;
      }
    }

    final dlState = _catalog.downloadStateOf(game.id);
    if (dlState.isDownloading) return;

    final file = await _service.download(game);
    if (!mounted) return;
    if (file == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No se pudo descargar ${game.title}. Verifica tu conexión e intenta de nuevo.',
          ),
        ),
      );
      return;
    }

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArcadeEmulatorScreen(
          game: game,
          romFile: file,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final cardSurface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        surfaceTintColor: Colors.transparent,
        iconTheme: IconThemeData(color: heading),
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Homebrew Legal',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: heading,
                fontSize: 18,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 2),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF10B981).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: const Color(0xFF10B981).withValues(alpha: 0.45),
                  width: 0.8,
                ),
              ),
              child: const Text(
                '100% legal · sin login',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Color(0xFF10B981),
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.2,
                ),
              ),
            ),
          ],
        ),
        actions: [
          ListenableBuilder(
            listenable: _service,
            builder: (context, _) {
              return IconButton(
                tooltip: 'Actualizar catálogo OSCWii',
                onPressed: _service.isLoading ? null : _onRefresh,
                icon: _service.isLoading
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: accent,
                        ),
                      )
                    : Icon(Icons.refresh_rounded, color: heading),
              );
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([_service, _catalog]),
        builder: (context, _) {
          final counts = _service.countsByConsole;
          final items = _filteredItems;

          return RefreshIndicator(
            onRefresh: _onRefresh,
            color: accent,
            backgroundColor: AppColors.elevatedSurfaceFor(context),
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                // ── Banner explicativo ──────────────────────────────────────
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      appPagePaddingHorizontal,
                      8,
                      appPagePaddingHorizontal,
                      10,
                    ),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: cardSurface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: const Color(0xFF10B981).withValues(alpha: 0.35),
                          width: 0.9,
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: const Color(0xFF10B981)
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(
                              Icons.verified_user_rounded,
                              color: Color(0xFF10B981),
                              size: 19,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Catálogo aparte · ${_service.totalCount} paquetes verificados',
                                  style: TextStyle(
                                    color: heading,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Software homebrew y herramientas open-source con enlaces directos HTTP (GitHub, Open Shop Channel, ForTheUsers y Libretro). Sin login ni Archive.org.',
                                  style: TextStyle(
                                    color: subtitle,
                                    fontSize: 11.2,
                                    height: 1.32,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                // ── Buscador simple ─────────────────────────────────────────
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      appPagePaddingHorizontal,
                      0,
                      appPagePaddingHorizontal,
                      10,
                    ),
                    child: Container(
                      height: 42,
                      decoration: BoxDecoration(
                        color: AppColors.inputSurfaceFor(context),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: border, width: 0.8),
                      ),
                      child: TextField(
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        onChanged: (v) => setState(() => _query = v),
                        textInputAction: TextInputAction.search,
                        style: TextStyle(color: heading, fontSize: 13),
                        decoration: InputDecoration(
                          filled: false,
                          hintText: 'Buscar homebrew, consola o fuente…',
                          hintStyle: TextStyle(color: subtitle, fontSize: 12.5),
                          prefixIcon: Icon(
                            Icons.search_rounded,
                            color: subtitle,
                            size: 18,
                          ),
                          suffixIcon: _query.isNotEmpty
                              ? IconButton(
                                  icon: Icon(
                                    Icons.close_rounded,
                                    color: subtitle,
                                    size: 18,
                                  ),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() => _query = '');
                                  },
                                )
                              : null,
                          border: InputBorder.none,
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 10),
                        ),
                      ),
                    ),
                  ),
                ),

                // ── Filtros por consola ─────────────────────────────────────
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 36,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: appPagePaddingHorizontal,
                      ),
                      children: [
                        _ConsoleFilterChip(
                          label: 'Todas',
                          count: _service.totalCount,
                          selected: _selectedConsole == 'all',
                          accent: accent,
                          onAccent: onAccent,
                          surface: cardSurface,
                          border: border,
                          textColor: heading,
                          onTap: () =>
                              setState(() => _selectedConsole = 'all'),
                        ),
                        for (final id in ArcadeHomebrewService.supportedConsoles)
                          _ConsoleFilterChip(
                            label: ArcadeCatalogService.consoleById(id)
                                .shortName,
                            count: counts[id] ?? 0,
                            selected: _selectedConsole == id,
                            accent: Color(
                              ArcadeCatalogService.consoleById(id).accentHex,
                            ),
                            onAccent: Colors.white,
                            surface: cardSurface,
                            border: border,
                            textColor: heading,
                            onTap: () =>
                                setState(() => _selectedConsole = id),
                          ),
                      ],
                    ),
                  ),
                ),

                const SliverToBoxAdapter(child: SizedBox(height: 10)),

                // ── Lista de tarjetas ───────────────────────────────────────
                if (items.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Center(
                        child: Text(
                          'Sin paquetes homebrew para ese filtro.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: subtitle, fontSize: 13),
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(
                      appPagePaddingHorizontal,
                      0,
                      appPagePaddingHorizontal,
                      24,
                    ),
                    sliver: SliverList.separated(
                      itemCount: items.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, idx) {
                        final game = items[idx];
                        return _HomebrewCard(
                          game: game,
                          installed: _service.isInstalled(game),
                          needsPathCheck:
                              _service.needsDirectPathVerification(game),
                          downloadState: _catalog.downloadStateOf(game.id),
                          onAction: () => unawaited(_handleAction(game)),
                        );
                      },
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _ConsoleFilterChip extends StatelessWidget {
  final String label;
  final int count;
  final bool selected;
  final Color accent;
  final Color onAccent;
  final Color surface;
  final Color border;
  final Color textColor;
  final VoidCallback onTap;

  const _ConsoleFilterChip({
    required this.label,
    required this.count,
    required this.selected,
    required this.accent,
    required this.onAccent,
    required this.surface,
    required this.border,
    required this.textColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: TvFocusable(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? accent : surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? accent : border,
              width: 0.85,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: selected ? onAccent : textColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                '$count',
                style: TextStyle(
                  color: (selected ? onAccent : textColor)
                      .withValues(alpha: 0.72),
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HomebrewCard extends StatelessWidget {
  final ArcadeGame game;
  final bool installed;
  final bool needsPathCheck;
  final ArcadeDownloadState downloadState;
  final VoidCallback onAction;

  const _HomebrewCard({
    required this.game,
    required this.installed,
    required this.needsPathCheck,
    required this.downloadState,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final console = ArcadeCatalogService.consoleById(game.consoleId);
    final consoleColor = Color(console.accentHex);
    final sourceLabel = ArcadeHomebrewSource.labelOf(game.archiveId);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final cardSurface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final isDownloading = downloadState.isDownloading;

    final String actionLabel;
    final IconData actionIcon;
    final Color actionBg;
    if (needsPathCheck) {
      actionLabel = 'Verificar ruta';
      actionIcon = Icons.link_rounded;
      actionBg = const Color(0xFFF59E0B);
    } else if (isDownloading) {
      actionLabel = '${(downloadState.progress * 100).round()}%';
      actionIcon = Icons.downloading_rounded;
      actionBg = consoleColor;
    } else if (installed) {
      actionLabel = 'Jugar';
      actionIcon = Icons.play_arrow_rounded;
      actionBg = const Color(0xFF10B981);
    } else {
      actionLabel = 'Descargar';
      actionIcon = Icons.download_rounded;
      actionBg = consoleColor;
    }

    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: cardSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border, width: 0.85),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Portada tipográfica local (sin peticiones a Archive.org)
              Container(
                width: 56,
                height: 70,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      consoleColor.withValues(alpha: 0.55),
                      const Color(0xFF141824),
                    ],
                  ),
                  border: Border.all(
                    color: consoleColor.withValues(alpha: 0.45),
                    width: 0.8,
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      Icons.code_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      console.shortName.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 8.5,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      game.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: heading,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        _MetaBadge(
                          label: game.badge,
                          color: const Color(0xFF10B981),
                        ),
                        _MetaBadge(
                          label: console.shortName,
                          color: consoleColor,
                        ),
                        _MetaBadge(
                          label: sourceLabel,
                          color: subtitle,
                        ),
                        if (game.sizeLabel.isNotEmpty)
                          _MetaBadge(
                            label: game.sizeLabel,
                            color: subtitle,
                          ),
                        if (needsPathCheck)
                          const _MetaBadge(
                            label: 'Ruta pendiente',
                            color: Color(0xFFF59E0B),
                          ),
                      ],
                    ),
                    if (game.description.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        game.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: subtitle,
                          fontSize: 11.2,
                          height: 1.28,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          if (isDownloading) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: downloadState.progress.clamp(0.0, 1.0),
                minHeight: 4,
                backgroundColor: border,
                valueColor: AlwaysStoppedAnimation<Color>(consoleColor),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              Expanded(
                child: Text(
                  game.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: subtitle,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TvFocusable(
                borderRadius: BorderRadius.circular(10),
                onTap: isDownloading ? null : onAction,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: actionBg,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(actionIcon, size: 15, color: Colors.white),
                      const SizedBox(width: 5),
                      Text(
                        actionLabel,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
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
    );
  }
}

class _MetaBadge extends StatelessWidget {
  final String label;
  final Color color;

  const _MetaBadge({
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: color.withValues(alpha: 0.35),
          width: 0.7,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: color,
          fontSize: 9.8,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
