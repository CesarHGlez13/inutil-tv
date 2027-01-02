import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/arcade_device_kind_service.dart';
import '../services/arcade_emulator_manager_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../widgets/tv_focusable.dart';

/// Pantalla "Gestor de Emuladores":
/// - Muestra los cores compatibles con la ABI real del dispositivo.
/// - En TV Light oculta por defecto cores pesados (`ps2`, `dolphin`, `citra`,
///   `flycast`, `yabasanshiro`, `cemu`, `xbox`, `switch`) mostrando solo
///   2D base + ligeros (`ps1`, `nds`, `n64`, `psp`), con toggle opcional para
///   mostrar los demás si la ABI lo permite.
/// - Permite descargar con progreso en vivo, cancelar, verificar SHA-256 e
///   instalar dinámicamente en `filesDir/inutix_cores/<abi>/` o eliminar
///   cores descargados para liberar espacio.
class ArcadeEmulatorManagerScreen extends StatefulWidget {
  final bool? tvLightOverride;
  final List<String>? abisOverride;

  const ArcadeEmulatorManagerScreen({
    super.key,
    this.tvLightOverride,
    this.abisOverride,
  });

  @override
  State<ArcadeEmulatorManagerScreen> createState() =>
      _ArcadeEmulatorManagerScreenState();
}

enum _CoreFilter { all, d2, d3, heavy, installed }

class _ArcadeEmulatorManagerScreenState
    extends State<ArcadeEmulatorManagerScreen> {
  final _manager = ArcadeEmulatorManagerService.instance;
  _CoreFilter _filter = _CoreFilter.all;
  bool _showHeavyInTvLight = false;

  bool get _isTvLight =>
      widget.tvLightOverride ??
      (kTvLight ||
          TvModeService.of(context) ||
          ArcadeDeviceKindService.instance.current.isTv);

  @override
  void initState() {
    super.initState();
    _manager.addListener(_onChanged);
    unawaited(_manager.initialize(refreshManifest: true));
  }

  @override
  void dispose() {
    _manager.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  String _sourceLabel(EmulatorManifestSource source) {
    switch (source) {
      case EmulatorManifestSource.server:
        return 'Servidor en vivo';
      case EmulatorManifestSource.cache:
        return 'Caché local';
      case EmulatorManifestSource.builtin:
        return 'Catálogo base';
    }
  }

  Future<void> _onDownload(EmulatorManifestEntry entry) async {
    HapticFeedback.selectionClick();
    final ok = await _manager.downloadAndInstall(entry);
    if (!mounted) return;
    final state = _manager.downloadStateFor(entry.id);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '${entry.name} instalado y listo en Arcade.'
              : (state.errorMessage.isNotEmpty
                  ? state.errorMessage
                  : 'Descarga cancelada.'),
        ),
      ),
    );
  }

  Future<void> _onDelete(EmulatorManifestEntry entry) async {
    final rec = _manager.downloadedRecord(entry);
    final sizeLabel = ArcadeEmulatorManagerService.formatBytes(
      rec?.sizeBytes ??
          entry.assetForAbis(widget.abisOverride ?? _manager.supportedAbis)?.sizeBytes ??
          0,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Eliminar ${entry.name}'),
        content: Text(
          'Se liberarán $sizeLabel de almacenamiento interno y la consola dejará de mostrarse en Arcade hasta volver a descargarla. Tus ROMs guardadas no se borran.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await _manager.deleteCore(entry);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '${entry.name} eliminado ($sizeLabel liberados).'
              : 'No se pudo eliminar ${entry.name}.',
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

    final abis = widget.abisOverride ?? _manager.supportedAbis;
    final hiddenHeavy = _manager.hiddenHeavyCountForDevice(
      abisOverride: abis,
      tvLightMode: _isTvLight,
    );
    final hasArm64Hidden = _manager.hasArm64OnlyEntriesHidden(abisOverride: abis);
    final visibleAll = _manager.visibleEntriesForDevice(
      abisOverride: abis,
      tvLightMode: _isTvLight,
      showHeavyInTvLight: _showHeavyInTvLight,
    );
    final filtered = visibleAll.where((e) {
      switch (_filter) {
        case _CoreFilter.all:
          return true;
        case _CoreFilter.d2:
          return e.type == '2d';
        case _CoreFilter.d3:
          return e.type == '3d';
        case _CoreFilter.heavy:
          return e.type == 'pesado';
        case _CoreFilter.installed:
          return _manager.isInstalled(e);
      }
    }).toList(growable: false);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            // ── Encabezado ────────────────────────────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  isTv ? 18 : 10,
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
                        child: Icon(
                          Icons.arrow_back_rounded,
                          color: heading,
                          size: 22,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Gestor de Emuladores',
                            style: appTabTitleStyle(context).copyWith(
                              fontSize: isTv ? 22 : 19,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _isTvLight
                                ? 'Modo TV · Emuladores 2D ligeros bajo demanda'
                                : 'Descarga solo los emuladores que quieras jugar',
                            style: TextStyle(color: subtitle, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    TvFocusable(
                      key: const ValueKey('emulator-manager-refresh-btn'),
                      borderRadius: BorderRadius.circular(18),
                      onTap: _manager.isLoadingManifest
                          ? null
                          : () {
                              HapticFeedback.selectionClick();
                              unawaited(_manager.refreshNativeState());
                              unawaited(_manager.fetchRemoteManifest());
                            },
                      child: Container(
                        width: 36,
                        height: 36,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: cardSurface,
                          shape: BoxShape.circle,
                          border: Border.all(color: border, width: 0.8),
                        ),
                        child: _manager.isLoadingManifest
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: accent,
                                ),
                              )
                            : Icon(
                                Icons.refresh_rounded,
                                color: accent,
                                size: 19,
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── Resumen ABI / Espacio / Fuente ────────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  appPagePaddingHorizontal,
                  4,
                  appPagePaddingHorizontal,
                  10,
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _summaryPill(
                      icon: Icons.memory_rounded,
                      label: 'ABI: ${abis.firstOrNull ?? _manager.primaryAbi}',
                      bg: cardSurface,
                      fg: heading,
                      border: border,
                    ),
                    _summaryPill(
                      icon: Icons.storage_rounded,
                      label: _manager.freeBytes > 0
                          ? 'Libre: ${ArcadeEmulatorManagerService.formatBytes(_manager.freeBytes)}'
                          : 'Espacio: --',
                      bg: cardSurface,
                      fg: heading,
                      border: border,
                    ),
                    _summaryPill(
                      icon: Icons.download_done_rounded,
                      label:
                          'Descargados: ${ArcadeEmulatorManagerService.formatBytes(_manager.totalDownloadedCoreBytes)}',
                      bg: cardSurface,
                      fg: accent,
                      border: accent.withValues(alpha: 0.4),
                    ),
                    _summaryPill(
                      icon: Icons.cloud_done_rounded,
                      label: _sourceLabel(_manager.manifestSource),
                      bg: elevated,
                      fg: subtitle,
                      border: border,
                    ),
                  ],
                ),
              ),
            ),

            // ── Aviso si el manifiesto no está publicado aún ──────────────
            if (_manager.lastManifestError.isNotEmpty &&
                _manager.manifestSource != EmulatorManifestSource.server)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal,
                    0,
                    appPagePaddingHorizontal,
                    10,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x22F59E0B),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: const Color(0x66F59E0B),
                        width: 0.8,
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.info_outline_rounded,
                          color: Color(0xFFFCD34D),
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${_manager.lastManifestError} Mostrando catálogo local de referencia.',
                            style: const TextStyle(
                              color: Color(0xFFFDE68A),
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // ── Filtros + toggle pesados en TV Light ─────────────────────
            SliverToBoxAdapter(
              child: SizedBox(
                height: 36,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: appPagePaddingHorizontal,
                  ),
                  children: [
                    _filterChip(
                      label: _isTvLight && !_showHeavyInTvLight
                          ? '2D + Ligeros (${visibleAll.length})'
                          : 'Todos (${visibleAll.length})',
                      selected: _filter == _CoreFilter.all,
                      accent: accent,
                      onAccent: onAccent,
                      cardSurface: cardSurface,
                      heading: heading,
                      border: border,
                      onTap: () => setState(() => _filter = _CoreFilter.all),
                    ),
                    _filterChip(
                      label: '2D Base',
                      selected: _filter == _CoreFilter.d2,
                      accent: accent,
                      onAccent: onAccent,
                      cardSurface: cardSurface,
                      heading: heading,
                      border: border,
                      onTap: () => setState(() => _filter = _CoreFilter.d2),
                    ),
                    _filterChip(
                      label: _isTvLight && !_showHeavyInTvLight
                          ? 'Ligeros 3D'
                          : '3D',
                      selected: _filter == _CoreFilter.d3,
                      accent: accent,
                      onAccent: onAccent,
                      cardSurface: cardSurface,
                      heading: heading,
                      border: border,
                      onTap: () => setState(() => _filter = _CoreFilter.d3),
                    ),
                    if (!_isTvLight || _showHeavyInTvLight)
                      _filterChip(
                        label: 'Pesados',
                        selected: _filter == _CoreFilter.heavy,
                        accent: accent,
                        onAccent: onAccent,
                        cardSurface: cardSurface,
                        heading: heading,
                        border: border,
                        onTap: () => setState(() => _filter = _CoreFilter.heavy),
                      ),
                    _filterChip(
                      label: 'Instalados',
                      selected: _filter == _CoreFilter.installed,
                      accent: accent,
                      onAccent: onAccent,
                      cardSurface: cardSurface,
                      heading: heading,
                      border: border,
                      onTap: () =>
                          setState(() => _filter = _CoreFilter.installed),
                    ),
                    if (_isTvLight && hiddenHeavy > 0)
                      _filterChip(
                        key: const ValueKey('emulator-toggle-heavy-btn'),
                        label: _showHeavyInTvLight
                            ? 'Ocultar 3D/pesados'
                            : 'Mostrar 3D/pesados (+$hiddenHeavy)',
                        selected: _showHeavyInTvLight,
                        accent: const Color(0xFFF59E0B),
                        onAccent: Colors.black,
                        cardSurface: cardSurface,
                        heading: heading,
                        border: const Color(0x66F59E0B),
                        onTap: () => setState(() {
                          _showHeavyInTvLight = !_showHeavyInTvLight;
                          if (!_showHeavyInTvLight &&
                              _filter == _CoreFilter.heavy) {
                            _filter = _CoreFilter.all;
                          }
                        }),
                      ),
                  ],
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 12)),

            // ── Lista de Emuladores ───────────────────────────────────────
            if (filtered.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: Text(
                      'No hay emuladores para este filtro.',
                      style: TextStyle(color: subtitle, fontSize: 13.5),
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
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, idx) {
                    final entry = filtered[idx];
                    final asset = entry.assetForAbis(abis)!;
                    return _buildCoreCard(
                      context,
                      entry: entry,
                      asset: asset,
                      accent: accent,
                      onAccent: onAccent,
                      heading: heading,
                      subtitle: subtitle,
                      cardSurface: cardSurface,
                      elevated: elevated,
                      border: border,
                    );
                  },
                ),
              ),

            if (hasArm64Hidden)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    appPagePaddingHorizontal,
                    0,
                    appPagePaddingHorizontal,
                    28,
                  ),
                  child: Text(
                    'Nota: Los núcleos exclusivos de arm64-v8a (Saturn, Dreamcast, Wii/GC, 3DS, PS2, Wii U, Xbox, Switch) están ocultos porque este dispositivo ejecuta arquitectura 32-bit (${abis.firstOrNull ?? _manager.primaryAbi}).',
                    style: TextStyle(color: subtitle, fontSize: 11.5),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCoreCard(
    BuildContext context, {
    required EmulatorManifestEntry entry,
    required EmulatorAbiAsset asset,
    required Color accent,
    required Color onAccent,
    required Color heading,
    required Color subtitle,
    required Color cardSurface,
    required Color elevated,
    required Color border,
  }) {
    final bundled = _manager.isBundled(entry);
    final downloaded = _manager.isDownloaded(entry);
    final dlState = _manager.downloadStateFor(entry.id);
    final sizeText = ArcadeEmulatorManagerService.formatBytes(asset.sizeBytes);
    final typeLabel = entry.type == '2d'
        ? '2D'
        : (entry.type == 'pesado' ? 'PESADO' : '3D');
    final typeColor = entry.type == '2d'
        ? const Color(0xFF10B981)
        : (entry.type == 'pesado'
            ? const Color(0xFFF59E0B)
            : const Color(0xFF38BDF8));

    return Container(
      key: ValueKey('emulator-card-${entry.id}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (bundled || downloaded)
              ? accent.withValues(alpha: 0.4)
              : border,
          width: 0.9,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: typeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: typeColor.withValues(alpha: 0.35)),
                ),
                child: Icon(
                  entry.type == '2d'
                      ? Icons.grid_view_rounded
                      : (entry.type == 'pesado'
                          ? Icons.bolt_rounded
                          : Icons.view_in_ar_rounded),
                  color: typeColor,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.name,
                      style: TextStyle(
                        color: heading,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (entry.description.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        entry.description,
                        style: TextStyle(color: subtitle, fontSize: 12),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _tag(typeLabel, typeColor),
                        _tag(asset.abi, subtitle, bg: elevated),
                        _tag(sizeText, subtitle, bg: elevated),
                        if (entry.light && entry.type != '2d')
                          _tag('Ligero', const Color(0xFF34D399)),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (dlState.isBusy) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                minHeight: 6,
                value: dlState.phase == EmulatorDownloadPhase.installing ||
                        dlState.totalBytes <= 0
                    ? null
                    : dlState.progress,
                backgroundColor: elevated,
                valueColor: AlwaysStoppedAnimation<Color>(accent),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    dlState.phase == EmulatorDownloadPhase.installing
                        ? 'Verificando SHA-256 e instalando…'
                        : '${ArcadeEmulatorManagerService.formatBytes(dlState.receivedBytes)} / ${ArcadeEmulatorManagerService.formatBytes(dlState.totalBytes)} (${(dlState.progress * 100).round()}%)',
                    style: TextStyle(color: subtitle, fontSize: 11.5),
                  ),
                ),
                if (dlState.phase == EmulatorDownloadPhase.downloading)
                  TvFocusable(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _manager.cancelDownload(entry.id),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      child: Text(
                        'Cancelar',
                        style: TextStyle(
                          color: Color(0xFFFCA5A5),
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ] else ...[
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    dlState.phase == EmulatorDownloadPhase.error &&
                            dlState.errorMessage.isNotEmpty
                        ? dlState.errorMessage
                        : (bundled
                            ? 'Base incluida en APK'
                            : (downloaded
                                ? 'Instalado bajo demanda (visible en Arcade)'
                                : (entry.bundledOnly
                                    ? 'Solo disponible en APK teléfono'
                                    : (asset.hasDownloadUrl
                                        ? 'Disponible para descarga'
                                        : 'Pendiente de enlace en servidor')))),
                    style: TextStyle(
                      color: dlState.phase == EmulatorDownloadPhase.error
                          ? const Color(0xFFFCA5A5)
                          : ((bundled || downloaded)
                              ? const Color(0xFF34D399)
                              : subtitle),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (bundled)
                  _statusButton(
                    label: 'Incluido',
                    bg: const Color(0x2410B981),
                    fg: const Color(0xFF34D399),
                    onTap: null,
                  )
                else if (downloaded)
                  _statusButton(
                    key: ValueKey('emulator-delete-${entry.id}'),
                    label: 'Eliminar',
                    bg: const Color(0x24EF4444),
                    fg: const Color(0xFFFCA5A5),
                    onTap: () => _onDelete(entry),
                  )
                else if (entry.bundledOnly)
                  _statusButton(
                    label: 'APK Teléfono',
                    bg: elevated,
                    fg: subtitle,
                    onTap: null,
                  )
                else if (asset.hasDownloadUrl)
                  _statusButton(
                    key: ValueKey('emulator-download-${entry.id}'),
                    label: 'Descargar · $sizeText',
                    bg: accent,
                    fg: onAccent,
                    onTap: () => _onDownload(entry),
                  )
                else
                  _statusButton(
                    label: 'Pendiente',
                    bg: elevated,
                    fg: subtitle,
                    onTap: null,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _summaryPill({
    required IconData icon,
    required String label,
    required Color bg,
    required Color fg,
    required Color border,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: border, width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip({
    Key? key,
    required String label,
    required bool selected,
    required Color accent,
    required Color onAccent,
    required Color cardSurface,
    required Color heading,
    required Color border,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: TvFocusable(
        key: key,
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? accent : cardSurface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? accent : border,
              width: 0.85,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? onAccent : heading,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  Widget _tag(String label, Color color, {Color? bg}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: bg ?? color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.3), width: 0.7),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _statusButton({
    Key? key,
    required String label,
    required Color bg,
    required Color fg,
    required VoidCallback? onTap,
  }) {
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    if (onTap == null) return pill;
    return TvFocusable(
      key: key,
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: pill,
    );
  }
}
