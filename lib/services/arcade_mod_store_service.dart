import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'arcade_ps2_mods_service.dart';

/// Estado visible e instantáneo de un mod dentro de la Tienda de mods GTA SA.
enum ArcadeModStoreInstallState {
  installed('Instalado ✓'),
  downloading('Descargando'),
  available('Disponible'),
  reference('Referencia'),
  pending('Pendiente'),
  error('Error');

  final String label;
  const ArcadeModStoreInstallState(this.label);
}

/// Entrada del índice local curado (`assets/mods/gta_sa/store_index.json`).
@immutable
class ArcadeModStoreItem {
  final String id;
  final String name;
  final String description;
  final String category;
  final String sizeLabel;
  final int sizeBytes;
  final String source;
  final String sourceUrl;
  final String kind;
  final String targetFile;
  final String linkedModId;
  final String status;
  final int verifiedStatus;
  final String platform;
  final List<String> tags;
  final Map<String, String> coreOptions;

  const ArcadeModStoreItem({
    required this.id,
    required this.name,
    required this.description,
    required this.category,
    required this.sizeLabel,
    this.sizeBytes = 0,
    required this.source,
    required this.sourceUrl,
    required this.kind,
    this.targetFile = '',
    this.linkedModId = '',
    required this.status,
    this.verifiedStatus = 0,
    this.platform = 'ps2',
    this.tags = const [],
    this.coreOptions = const {},
  });

  bool get isPs2Compatible => platform.toLowerCase().trim() == 'ps2';
  bool get isPending => status == 'pendiente' || sourceUrl.trim().isEmpty;
  bool get isReference => kind == 'reference_repo' && !isPending;
  bool get isDownloadable =>
      isPs2Compatible &&
      !isPending &&
      !isReference &&
      sourceUrl.trim().startsWith('https://');
  bool get isCheatPatch => kind == 'pnach' || kind == 'cht';

  /// Indica si el paquete representa una edición PS2 modificada completa
  /// (ISO/CHD/ZIP con CHD o 7z de conversión total, excluyendo packs `.rar` de texturas).
  bool get isFullRomEdition {
    final low = targetFile.toLowerCase();
    if (low.endsWith('.rar')) return false;
    return sizeBytes >= 500 * 1024 * 1024 &&
        (low.endsWith('.iso') ||
            low.endsWith('.chd') ||
            low.endsWith('.zip') ||
            low.endsWith('.7z'));
  }

  /// Indica si la edición modificada puede arrancar directamente en PCSX2
  /// (`.iso`, `.chd`, o `.zip` con CHD que `InutixRetroPlugin.prepareRomPath` extrae).
  bool get isDirectlyBootableRomEdition {
    final low = targetFile.toLowerCase();
    return isFullRomEdition &&
        (low.endsWith('.iso') || low.endsWith('.chd') || low.endsWith('.zip'));
  }

  factory ArcadeModStoreItem.fromJson(Map<String, dynamic> j) {
    final rawTags = j['tags'];
    final rawCore = j['coreOptions'];
    return ArcadeModStoreItem(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      description: (j['description'] ?? '').toString(),
      category: (j['category'] ?? 'Gameplay').toString(),
      sizeLabel: (j['sizeLabel'] ?? '').toString(),
      sizeBytes: (j['sizeBytes'] as num?)?.toInt() ?? 0,
      source: (j['source'] ?? '').toString(),
      sourceUrl: (j['sourceUrl'] ?? '').toString().trim(),
      kind: (j['kind'] ?? 'pending').toString().trim(),
      targetFile: (j['targetFile'] ?? '').toString().trim(),
      linkedModId: (j['linkedModId'] ?? '').toString().trim(),
      status: (j['status'] ?? 'pendiente').toString().trim(),
      verifiedStatus: (j['verifiedStatus'] as num?)?.toInt() ?? 0,
      platform: (j['platform'] ?? 'ps2').toString().trim().toLowerCase(),
      tags: rawTags is List
          ? rawTags.map((e) => e.toString()).toList()
          : const [],
      coreOptions: rawCore is Map
          ? {
              for (final e in rawCore.entries)
                if (ArcadePs2ModsService.validCoreOptionKeys
                    .contains(e.key.toString()))
                  e.key.toString(): e.value.toString(),
            }
          : const {},
    );
  }
}

/// Instantánea reactiva de progreso de una descarga en background.
@immutable
class ArcadeModDownloadProgress {
  final String modId;
  final String name;
  final double progress;
  final int receivedBytes;
  final int totalBytes;
  final double speedBytesPerSec;
  final int activeConnections;
  final bool resumed;
  final bool fromCache;
  final String transportLabel;
  final String? error;

  const ArcadeModDownloadProgress({
    required this.modId,
    required this.name,
    required this.progress,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0.0,
    this.activeConnections = 1,
    this.resumed = false,
    this.fromCache = false,
    this.transportLabel = '',
    this.error,
  });

  int get percent => (progress.clamp(0.0, 1.0) * 100).round();

  String get speedLabel => formatSpeed(speedBytesPerSec);

  static String formatSpeed(double bps) {
    if (bps <= 0) return '';
    if (bps >= 1024 * 1024) {
      return '${(bps / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    if (bps >= 1024) {
      return '${(bps / 1024).round()} KB/s';
    }
    return '${bps.round()} B/s';
  }
}

/// Resumen agregado global de todas las descargas activas en background.
@immutable
class ArcadeModGlobalDownloadSummary {
  final int activeCount;
  final int receivedBytes;
  final int totalBytes;
  final double progress;
  final double speedBytesPerSec;
  final int maxConnections;
  final bool anyResumed;
  final bool anyFromCache;

  const ArcadeModGlobalDownloadSummary({
    required this.activeCount,
    required this.receivedBytes,
    required this.totalBytes,
    required this.progress,
    required this.speedBytesPerSec,
    required this.maxConnections,
    required this.anyResumed,
    required this.anyFromCache,
  });

  int get percent => (progress.clamp(0.0, 1.0) * 100).round();
  String get speedLabel => ArcadeModDownloadProgress.formatSpeed(speedBytesPerSec);
}

/// Resultado de una instalación local de un mod de la tienda.
@immutable
class ArcadeModStoreInstallResult {
  final bool success;
  final String modId;
  final String localPath;
  final String cheatPath;
  final int bytesWritten;
  final int connectionsUsed;
  final bool resumed;
  final bool fromCache;
  final Map<String, String> appliedCoreOptions;
  final String? error;

  const ArcadeModStoreInstallResult({
    required this.success,
    required this.modId,
    this.localPath = '',
    this.cheatPath = '',
    this.bytesWritten = 0,
    this.connectionsUsed = 1,
    this.resumed = false,
    this.fromCache = false,
    this.appliedCoreOptions = const {},
    this.error,
  });
}

class _ProbeCacheEntry {
  final Uri resolvedUri;
  final int totalBytes;
  final bool acceptRanges;
  final String etag;
  final String transportLabel;
  final DateTime cachedAt;

  const _ProbeCacheEntry({
    required this.resolvedUri,
    required this.totalBytes,
    required this.acceptRanges,
    required this.etag,
    required this.transportLabel,
    required this.cachedAt,
  });
}

class _ParallelUnsupportedException implements Exception {
  final String reason;
  const _ParallelUnsupportedException(this.reason);
  @override
  String toString() => reason;
}

class _RollingSpeedTracker {
  static const int _windowMs = 2500;
  final List<(int ms, int bytes)> _samples = [];
  int _windowBytes = 0;

  double add(int elapsedMs, int deltaBytes) {
    if (deltaBytes > 0) {
      _samples.add((elapsedMs, deltaBytes));
      _windowBytes += deltaBytes;
    }
    final cutoff = elapsedMs - _windowMs;
    while (_samples.isNotEmpty && _samples.first.$1 < cutoff) {
      _windowBytes -= _samples.removeAt(0).$2;
    }
    if (_samples.isEmpty || _windowBytes <= 0) return 0.0;
    final spanMs = (elapsedMs - _samples.first.$1).clamp(100, _windowMs);
    return _windowBytes * 1000.0 / spanMs;
  }
}

/// Tienda y buscador local de mods para GTA San Andreas (PS2 · `SLUS-20946`).
///
/// - Búsqueda instantánea 100% offline sobre `assets/mods/gta_sa/store_index.json`
///   (sin tráfico de red mientras el usuario escribe).
/// - Descarga streaming con `package:http` (el repo no usa `dio`) hacia
///   `<systemDir>/gta_sa/mods/<id>/`, verificación de tamaño > 0 y copia de
///   `.pnach`/`.cht` hacia `<systemDir>/pcsx2/cheats/`.
/// - Marca `installedAssetMods`, combina `coreOptions` válidos y persiste en
///   `SharedPreferences`.
class ArcadeModStoreService extends ChangeNotifier {
  ArcadeModStoreService._();
  static final ArcadeModStoreService instance = ArcadeModStoreService._();

  static const String indexAssetPath = 'assets/mods/gta_sa/store_index.json';
  static const String installedPrefsKey = 'ps2_gta_sa_store_installed_v1';
  static const String activeModdedRomPrefsKey = 'ps2_gta_sa_active_modded_rom_v1';
  static const String defaultPnachName = 'SLUS-20946_2C6BE434.pnach';
  static const String defaultChtName = 'SLUS_209.46.cht';

  static const List<String> defaultCategories = [
    'Gráficos',
    'Personajes',
    'Armas',
    'Vehículos',
    'Gameplay',
    'Clima',
    'UI',
  ];

  static const Duration connectTimeout = Duration(seconds: 30);
  static const Duration probeCacheTtl = Duration(minutes: 10);
  static const int defaultParallelConnections = 4;
  static const int defaultMinParallelBytes = 1024 * 1024;
  static const Duration _progressNotifyInterval = Duration(milliseconds: 120);

  List<ArcadeModStoreItem> _items = const [];
  List<String> _categories = defaultCategories;
  Set<String> _installedIds = <String>{};
  String? _activeModdedRomId;
  final Map<String, double> _progressById = <String, double>{};
  final Map<String, ArcadeModDownloadProgress> _activeById =
      <String, ArcadeModDownloadProgress>{};
  final Map<String, String> _errorById = <String, String>{};
  final Map<String, _ProbeCacheEntry> _probeCache = <String, _ProbeCacheEntry>{};
  bool _loaded = false;

  /// Notificador global del mod actualmente descargándose (o `null`).
  final ValueNotifier<ArcadeModDownloadProgress?> activeDownloadNotifier =
      ValueNotifier<ArcadeModDownloadProgress?>(null);

  /// Notificador global de todas las descargas activas en background.
  final ValueNotifier<List<ArcadeModDownloadProgress>> activeDownloadsNotifier =
      ValueNotifier<List<ArcadeModDownloadProgress>>(const []);

  /// Notificador global agregado (`%` total, `MB/s` combinado, conexiones paralelas).
  final ValueNotifier<ArcadeModGlobalDownloadSummary?>
      globalDownloadSummaryNotifier =
      ValueNotifier<ArcadeModGlobalDownloadSummary?>(null);

  List<ArcadeModStoreItem> get items => _items;
  List<String> get categories => _categories;
  Set<String> get installedIds => Set<String>.unmodifiable(_installedIds);
  String? get activeModdedRomId => _activeModdedRomId;
  bool get isLoaded => _loaded;

  /// Ediciones ROM modificadas ya descargadas (deduplicadas por `sourceUrl`),
  /// p. ej. *GTA V Legacy PS2 (ISO)*, *Anime Legend PS2 (CHD)*, *True Definitive v1.1*.
  List<ArcadeModStoreItem> get installedModdedRomEditions {
    final seenUrls = <String>{};
    final out = <ArcadeModStoreItem>[];
    for (final item in _items) {
      if (!item.isFullRomEdition || !_installedIds.contains(item.id)) continue;
      final key = item.sourceUrl.isNotEmpty ? item.sourceUrl : item.id;
      if (seenUrls.add(key)) out.add(item);
    }
    return out;
  }

  /// Devuelve el ítem de la edición modificada actualmente activa (o `null` si se usa la ROM original).
  ArcadeModStoreItem? get activeModdedRomItem {
    final id = _activeModdedRomId;
    if (id == null || id.isEmpty) return null;
    for (final item in _items) {
      if (item.id == id && _installedIds.contains(item.id)) return item;
    }
    return null;
  }

  /// Selecciona la edición ROM modificada activa (`null` vuelve a GTA SA original).
  Future<void> setActiveModdedRom(String? modId) async {
    await ensureLoaded();
    final cleaned = (modId ?? '').trim();
    _activeModdedRomId = cleaned.isEmpty ? null : cleaned;
    await _persistPrefs();
    notifyListeners();
  }

  Future<Directory> _defaultSystemDir() async {
    final supportDir = await getApplicationSupportDirectory();
    return Directory(p.join(supportDir.path, 'retro_system'));
  }

  /// Resuelve la ruta en disco de la edición ROM modificada activa para que PCSX2
  /// la arranque directamente en lugar de la ROM original. Devuelve `null` si está
  /// seleccionada la edición original o si el archivo no existe / no es bootable.
  Future<String?> resolveActiveModdedRomPath({Directory? systemDir}) async {
    await ensureLoaded();
    final active = activeModdedRomItem;
    if (active == null) return null;
    final resolvedSystemDir = systemDir ?? await _defaultSystemDir();
    final modsRoot = Directory(p.join(resolvedSystemDir.path, 'gta_sa', 'mods'));
    if (!await modsRoot.exists()) return null;

    // Buscar en la carpeta del ítem o en cualquier ítem hermano que comparta URL.
    final candidateIds = <String>{active.id};
    if (active.sourceUrl.isNotEmpty) {
      for (final other in _items) {
        if (other.sourceUrl == active.sourceUrl) candidateIds.add(other.id);
      }
    }

    const bootableExts = {'.iso', '.chd', '.cso', '.gz', '.zip'};
    for (final id in candidateIds) {
      final dir = Directory(p.join(modsRoot.path, id));
      if (!await dir.exists()) continue;
      // Prioridad 1: archivo exacto `targetFile` si es bootable.
      if (active.targetFile.isNotEmpty) {
        final exact = File(p.join(dir.path, p.basename(active.targetFile)));
        final ext = p.extension(exact.path).toLowerCase();
        if (bootableExts.contains(ext) &&
            await exact.exists() &&
            await exact.length() > 1024 * 1024) {
          return exact.path;
        }
      }
      // Prioridad 2: cualquier `.iso`/`.chd`/`.cso`/`.zip` grande dentro del directorio.
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final lower = entity.path.toLowerCase();
        if (lower.endsWith('.part') || lower.endsWith('.assembling')) continue;
        final ext = p.extension(lower);
        if (bootableExts.contains(ext) && await entity.length() > 1024 * 1024) {
          return entity.path;
        }
      }
    }
    return null;
  }
  bool get hasActiveDownloads => _activeById.isNotEmpty;
  ArcadeModDownloadProgress? get primaryActiveDownload =>
      _activeById.values.isEmpty ? null : _activeById.values.first;
  ArcadeModGlobalDownloadSummary? get globalDownloadSummary =>
      globalDownloadSummaryNotifier.value;

  static ArcadeModGlobalDownloadSummary? summarizeDownloads(
    List<ArcadeModDownloadProgress> downloads,
  ) {
    if (downloads.isEmpty) return null;
    var received = 0;
    var total = 0;
    var speed = 0.0;
    var maxConn = 1;
    var anyResumed = false;
    var anyFromCache = false;
    var progressSum = 0.0;
    for (final d in downloads) {
      received += d.receivedBytes;
      total += d.totalBytes;
      speed += d.speedBytesPerSec;
      if (d.activeConnections > maxConn) maxConn = d.activeConnections;
      if (d.resumed) anyResumed = true;
      if (d.fromCache) anyFromCache = true;
      progressSum += d.progress.clamp(0.0, 1.0);
    }
    final aggregateProgress = total > 0 && received > 0
        ? (received / total).clamp(0.0, 1.0)
        : (progressSum / downloads.length).clamp(0.0, 1.0);
    return ArcadeModGlobalDownloadSummary(
      activeCount: downloads.length,
      receivedBytes: received,
      totalBytes: total,
      progress: aggregateProgress,
      speedBytesPerSec: speed,
      maxConnections: maxConn,
      anyResumed: anyResumed,
      anyFromCache: anyFromCache,
    );
  }

  static http.Client _createTunedHttpClient() {
    final io = HttpClient()
      ..maxConnectionsPerHost = 8
      ..connectionTimeout = connectTimeout
      ..idleTimeout = const Duration(seconds: 15)
      ..autoUncompress = false
      ..userAgent = 'InutixArcade/3.3.118';
    return IOClient(io);
  }

  bool isInstalled(String modId) => _installedIds.contains(modId);

  double progressFor(String modId) => _progressById[modId] ?? 0.0;

  double speedFor(String modId) => _activeById[modId]?.speedBytesPerSec ?? 0.0;

  String speedLabelFor(String modId) => _activeById[modId]?.speedLabel ?? '';

  ArcadeModDownloadProgress? activeProgressFor(String modId) =>
      _activeById[modId];

  String? errorFor(String modId) => _errorById[modId];

  void _syncActiveNotifiers() {
    final list = List<ArcadeModDownloadProgress>.unmodifiable(
      _activeById.values,
    );
    activeDownloadsNotifier.value = list;
    activeDownloadNotifier.value = list.isEmpty ? null : list.first;
    globalDownloadSummaryNotifier.value = summarizeDownloads(list);
  }

  ArcadeModStoreInstallState stateFor(ArcadeModStoreItem item) {
    if (_progressById.containsKey(item.id)) {
      return ArcadeModStoreInstallState.downloading;
    }
    if (_installedIds.contains(item.id)) {
      return ArcadeModStoreInstallState.installed;
    }
    if (_errorById.containsKey(item.id)) {
      return ArcadeModStoreInstallState.error;
    }
    if (item.isPending) {
      return ArcadeModStoreInstallState.pending;
    }
    if (item.isReference) {
      return ArcadeModStoreInstallState.reference;
    }
    return ArcadeModStoreInstallState.available;
  }

  /// Etiqueta de estado lista para UI (`Instalado ✓`, `Pendiente`, `Descargando 42% · 2.4 MB/s · 4×`, etc.).
  String statusLabelFor(ArcadeModStoreItem item) {
    final st = stateFor(item);
    if (st == ArcadeModStoreInstallState.downloading) {
      final active = _activeById[item.id];
      final pct = (progressFor(item.id) * 100).round();
      final parts = <String>[
        'Descargando $pct%',
        if (active != null && active.speedLabel.isNotEmpty) active.speedLabel,
        if (active != null && active.activeConnections > 1)
          '${active.activeConnections}×',
        if (active != null && active.resumed) 'reanudado',
      ];
      return parts.join(' · ');
    }
    return st.label;
  }

  /// Devuelve el primer mod descargable asociado a un `linkedModId` de `ArcadePs2ModsService`.
  ArcadeModStoreItem? findDownloadForLinkedMod(String linkedModId) {
    final key = linkedModId.trim();
    if (key.isEmpty) return null;
    for (final item in _items) {
      if (item.linkedModId == key && item.isDownloadable) return item;
    }
    return null;
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    await _loadIndex();
    await _loadPrefs();
    _loaded = true;
    // Sincroniza mods ya persistidos en la tienda con ArcadePs2ModsService
    // para evitar que reaparezcan como "pendiente archivo" tras reiniciar.
    if (_installedIds.isNotEmpty) {
      final ps2Mods = ArcadePs2ModsService.instance;
      for (final item in _items) {
        if (!_installedIds.contains(item.id)) continue;
        if (item.linkedModId.isEmpty) continue;
        if (!ps2Mods.isAssetModInstalled(item.linkedModId)) {
          await ps2Mods.markAssetModInstalled(item.linkedModId, enable: false);
        }
      }
    }
    notifyListeners();
  }

  Future<void> _loadIndex() async {
    try {
      final raw = await rootBundle.loadString(indexAssetPath);
      loadFromJsonString(raw, notify: false);
    } catch (_) {
      // Mantiene lista vacía si el bundle no está disponible (ej. tests unitarios sin asset).
    }
  }

  @visibleForTesting
  void loadFromJsonString(String rawJson, {bool notify = true}) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return;
    final rawCats = decoded['categories'];
    if (rawCats is List && rawCats.isNotEmpty) {
      _categories = List<String>.unmodifiable(
        rawCats.map((e) => e.toString()),
      );
    }
    final rawMods = decoded['mods'];
    if (rawMods is List) {
      _items = List<ArcadeModStoreItem>.unmodifiable(
        rawMods
            .whereType<Map>()
            .map((m) => ArcadeModStoreItem.fromJson(Map<String, dynamic>.from(m)))
            .where((m) => m.id.isNotEmpty),
      );
    }
    _loaded = true;
    if (notify) notifyListeners();
  }

  Future<void> _loadPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final saved = sp.getStringList(installedPrefsKey);
      if (saved != null) {
        _installedIds = Set<String>.from(saved);
      }
      final activeRom = sp.getString(activeModdedRomPrefsKey);
      _activeModdedRomId =
          (activeRom != null && activeRom.trim().isNotEmpty) ? activeRom.trim() : null;
    } catch (_) {}
  }

  Future<void> _persistPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList(installedPrefsKey, _installedIds.toList()..sort());
      if (_activeModdedRomId == null || _activeModdedRomId!.isEmpty) {
        await sp.remove(activeModdedRomPrefsKey);
      } else {
        await sp.setString(activeModdedRomPrefsKey, _activeModdedRomId!);
      }
    } catch (_) {}
  }

  static String _normalize(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'[áàäâã]'), 'a')
        .replaceAll(RegExp(r'[éèëê]'), 'e')
        .replaceAll(RegExp(r'[íìïî]'), 'i')
        .replaceAll(RegExp(r'[óòöôõ]'), 'o')
        .replaceAll(RegExp(r'[úùüû]'), 'u')
        .replaceAll('ñ', 'n')
        .replaceAll(RegExp(r'[^a-z0-9.\s_-]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Búsqueda local instantánea sin red por texto y categoría.
  List<ArcadeModStoreItem> search({
    String query = '',
    String? category,
  }) {
    final normCat = _normalize(category ?? '');
    final filterCat = normCat.isNotEmpty && normCat != 'todos';
    final normQuery = _normalize(query);
    final tokens = normQuery.isEmpty
        ? const <String>[]
        : normQuery.split(' ').where((t) => t.isNotEmpty).toList();

    final scored = <(ArcadeModStoreItem, int)>[];
    for (final item in _items) {
      if (filterCat && _normalize(item.category) != normCat) continue;
      if (tokens.isEmpty) {
        scored.add((item, item.isDownloadable ? 2 : (item.isReference ? 1 : 0)));
        continue;
      }

      final haystack = _normalize([
        item.id,
        item.name,
        item.description,
        item.category,
        item.source,
        ...item.tags,
      ].join(' '));
      final normName = _normalize(item.name);
      final normTags = _normalize(item.tags.join(' '));

      var matched = 0;
      var score = 0;
      for (final tok in tokens) {
        if (haystack.contains(tok)) {
          matched++;
          if (normName.contains(tok)) score += 6;
          if (normTags.contains(tok)) score += 4;
          score += 1;
        }
      }
      if (matched == 0) continue;
      if (matched == tokens.length) score += 20;
      if (item.isDownloadable) score += 3;
      if (_installedIds.contains(item.id)) score += 2;
      scored.add((item, score));
    }

    scored.sort((a, b) {
      final cmp = b.$2.compareTo(a.$2);
      if (cmp != 0) return cmp;
      return a.$1.name.compareTo(b.$1.name);
    });
    return scored.map((e) => e.$1).toList(growable: false);
  }

  /// Combina las `coreOptions` de los mods instalados desde la tienda
  /// (filtrando siempre contra `ArcadePs2ModsService.validCoreOptionKeys`).
  Map<String, String> installedCoreOptions() {
    final merged = <String, String>{};
    for (final item in _items) {
      if (!_installedIds.contains(item.id)) continue;
      for (final entry in item.coreOptions.entries) {
        if (ArcadePs2ModsService.validCoreOptionKeys.contains(entry.key)) {
          merged[entry.key] = entry.value;
        }
      }
    }
    return merged;
  }

  /// Inicia la descarga e instalación en segundo plano sin bloquear la UI.
  ///
  /// El progreso se publica globalmente vía [activeDownloadNotifier],
  /// [activeDownloadsNotifier] y [ChangeNotifier] para seguir visible aunque
  /// el usuario cierre el sheet.
  void startBackgroundInstall(
    ArcadeModStoreItem item, {
    Directory? systemDir,
    http.Client? client,
    int parallelConnections = defaultParallelConnections,
    int minParallelBytes = defaultMinParallelBytes,
    bool useCache = true,
    void Function(ArcadeModStoreInstallResult result)? onComplete,
  }) {
    unawaited(
      installMod(
        item,
        systemDir: systemDir,
        client: client,
        parallelConnections: parallelConnections,
        minParallelBytes: minParallelBytes,
        useCache: useCache,
      ).then((res) {
        onComplete?.call(res);
      }),
    );
  }

  /// Descarga e instala un mod en `<systemDir>/gta_sa/mods/<id>/` con:
  /// - caché local (archivo completo existente o hermano con mismo `targetFile` y tamaño),
  /// - caché de `HEAD`/redirect (`_probeCache`, TTL 10 min),
  /// - descarga paralela con 4 conexiones `Range` (`.part.0..3` + `.parts.json`)
  ///   cuando el servidor anuncia `Accept-Ranges: bytes` y el archivo supera el umbral,
  /// - fallback automático a stream único y reanudación `Range: bytes=` en `.part`,
  /// - velocidad real en ventana deslizante (`MB/s` / `KB/s`) y progreso global,
  /// - sincronización inmediata (sin cerrar/reabrir) con `ArcadePs2ModsService` y UI.
  Future<ArcadeModStoreInstallResult> installMod(
    ArcadeModStoreItem item, {
    Directory? systemDir,
    http.Client? client,
    int parallelConnections = defaultParallelConnections,
    int minParallelBytes = defaultMinParallelBytes,
    bool useCache = true,
  }) async {
    if (!item.isPs2Compatible) {
      return ArcadeModStoreInstallResult(
        success: false,
        modId: item.id,
        error: 'Mod solo compatible con ${item.platform.toUpperCase()}; no aplicable en PS2.',
      );
    }
    if (item.isPending || !item.isDownloadable) {
      final msg = item.isPending
          ? 'Mod en preparación (disponible próximamente).'
          : 'Este elemento es solo referencia; no tiene descarga directa.';
      return ArcadeModStoreInstallResult(
        success: false,
        modId: item.id,
        error: msg,
      );
    }
    if (_progressById.containsKey(item.id)) {
      return ArcadeModStoreInstallResult(
        success: false,
        modId: item.id,
        error: 'Descarga ya en progreso.',
      );
    }

    _errorById.remove(item.id);
    _progressById[item.id] = 0.0;
    _activeById[item.id] = ArcadeModDownloadProgress(
      modId: item.id,
      name: item.name,
      progress: 0.0,
      totalBytes: item.sizeBytes,
    );
    _syncActiveNotifiers();
    notifyListeners();

    final ownClient = client == null;
    final httpClient = client ?? _createTunedHttpClient();
    var connectionsUsed = 1;
    var resumedAny = false;
    var fromCache = false;

    try {
      final resolvedSystemDir = systemDir ??
          Directory(
            p.join((await getApplicationSupportDirectory()).path, 'retro_system'),
          );
      final modsBaseDir = Directory(
        p.join(resolvedSystemDir.path, 'gta_sa', 'mods'),
      );
      final modDir = Directory(p.join(modsBaseDir.path, item.id));
      await modDir.create(recursive: true);

      final uri = Uri.parse(item.sourceUrl);
      final fileName = _resolveLocalFileName(item, uri);
      final destFile = File(p.join(modDir.path, fileName));
      final legacyPartFile = File('${destFile.path}.part');
      final partsManifestFile = File('${destFile.path}.parts.json');

      // 1) Caché local instantánea antes de abrir sockets.
      if (useCache) {
        final cached = await _tryReuseLocalCache(
          item: item,
          modsBaseDir: modsBaseDir,
          destFile: destFile,
          fileName: fileName,
          legacyPartFile: legacyPartFile,
          partsManifestFile: partsManifestFile,
          expectedTotal: item.sizeBytes,
        );
        if (cached != null) {
          fromCache = true;
          return await _finalizeInstalledMod(
            item: item,
            resolvedSystemDir: resolvedSystemDir,
            destFile: destFile,
            fileName: fileName,
            size: cached,
            connectionsUsed: 0,
            resumed: false,
            fromCache: true,
          );
        }
      }

      final hasLegacyPart =
          await legacyPartFile.exists() && await legacyPartFile.length() > 0;
      final hasPartsManifest = await partsManifestFile.exists();
      final shouldProbe = hasLegacyPart ||
          hasPartsManifest ||
          (parallelConnections > 1 &&
              (item.sizeBytes <= 0 || item.sizeBytes >= minParallelBytes));

      _ProbeCacheEntry? probe;
      if (shouldProbe) {
        probe = await _probeUrl(
          httpClient,
          uri,
          bypassCache: client != null,
        );
      }

      final effectiveUri = probe?.resolvedUri ?? uri;
      final acceptRanges = probe?.acceptRanges ?? false;
      final probedTotal = probe?.totalBytes ?? 0;
      final effectiveTotal = probedTotal > 0 ? probedTotal : item.sizeBytes;
      final transportLabel = probe?.transportLabel ?? 'HTTP/1.1';

      // 2) Segunda verificación de caché si HEAD reveló el tamaño exacto.
      if (useCache && probedTotal > 0 && probedTotal != item.sizeBytes) {
        final cached = await _tryReuseLocalCache(
          item: item,
          modsBaseDir: modsBaseDir,
          destFile: destFile,
          fileName: fileName,
          legacyPartFile: legacyPartFile,
          partsManifestFile: partsManifestFile,
          expectedTotal: probedTotal,
        );
        if (cached != null) {
          fromCache = true;
          return await _finalizeInstalledMod(
            item: item,
            resolvedSystemDir: resolvedSystemDir,
            destFile: destFile,
            fileName: fileName,
            size: cached,
            connectionsUsed: 0,
            resumed: false,
            fromCache: true,
          );
        }
      }

      // 3) Ruta paralela (4 conexiones Range) cuando aplica.
      final canParallel = parallelConnections > 1 &&
          !hasLegacyPart &&
          (acceptRanges || hasPartsManifest) &&
          effectiveTotal >= minParallelBytes;
      var downloaded = false;

      if (canParallel) {
        final parallelCount = parallelConnections.clamp(2, 8);
        try {
          final outcome = await _downloadParallel(
            item: item,
            httpClient: httpClient,
            uri: effectiveUri,
            destFile: destFile,
            manifestFile: partsManifestFile,
            totalBytes: effectiveTotal,
            etag: probe?.etag ?? '',
            parallelCount: parallelCount,
            transportLabel: transportLabel,
          );
          connectionsUsed = outcome.connectionsUsed;
          resumedAny = outcome.resumed;
          downloaded = true;
        } on _ParallelUnsupportedException {
          await _cleanupParallelArtifacts(destFile, partsManifestFile);
          downloaded = false;
        }
      }

      // 4) Ruta stream único (con reanudación Range sobre `.part`).
      if (!downloaded) {
        final outcome = await _downloadSingleStream(
          item: item,
          httpClient: httpClient,
          uri: effectiveUri,
          destFile: destFile,
          tmpFile: legacyPartFile,
          canResume: acceptRanges && hasLegacyPart,
          probedTotal: probedTotal,
          transportLabel: transportLabel,
        );
        connectionsUsed = 1;
        resumedAny = outcome.resumed;
      }

      final size = await destFile.length();
      if (size <= 0) {
        throw const FileSystemException('El archivo descargado está vacío (0 B).');
      }

      return await _finalizeInstalledMod(
        item: item,
        resolvedSystemDir: resolvedSystemDir,
        destFile: destFile,
        fileName: fileName,
        size: size,
        connectionsUsed: connectionsUsed,
        resumed: resumedAny,
        fromCache: fromCache,
      );
    } catch (e) {
      _errorById[item.id] = e.toString();
      _progressById.remove(item.id);
      _activeById.remove(item.id);
      _syncActiveNotifiers();
      notifyListeners();
      return ArcadeModStoreInstallResult(
        success: false,
        modId: item.id,
        error: e.toString(),
      );
    } finally {
      if (ownClient) {
        httpClient.close();
      }
    }
  }

  Future<int?> _tryReuseLocalCache({
    required ArcadeModStoreItem item,
    required Directory modsBaseDir,
    required File destFile,
    required String fileName,
    required File legacyPartFile,
    required File partsManifestFile,
    required int expectedTotal,
  }) async {
    if (await destFile.exists() &&
        !await legacyPartFile.exists() &&
        !await partsManifestFile.exists()) {
      final len = await destFile.length();
      final sizeOk = expectedTotal > 0 ? len == expectedTotal : len > 0;
      if (sizeOk) return len;
    }

    if (expectedTotal <= 0 || !await modsBaseDir.exists()) return null;
    await for (final entity in modsBaseDir.list(followLinks: false)) {
      if (entity is! Directory) continue;
      if (p.basename(entity.path) == item.id) continue;
      final candidate = File(p.join(entity.path, fileName));
      if (!await candidate.exists()) continue;
      if (await File('${candidate.path}.part').exists()) continue;
      if (await File('${candidate.path}.parts.json').exists()) continue;
      final candLen = await candidate.length();
      if (candLen != expectedTotal) continue;
      try {
        if (await destFile.exists()) await destFile.delete();
        await Link(destFile.path).create(candidate.path);
      } catch (_) {
        await candidate.copy(destFile.path);
      }
      if (await destFile.exists() && await destFile.length() == expectedTotal) {
        return expectedTotal;
      }
    }
    return null;
  }

  Future<_ProbeCacheEntry?> _probeUrl(
    http.Client httpClient,
    Uri uri, {
    bool bypassCache = false,
  }) async {
    final key = uri.toString();
    if (!bypassCache) {
      final cached = _probeCache[key];
      if (cached != null &&
          DateTime.now().difference(cached.cachedAt) < probeCacheTtl) {
        return cached;
      }
    }
    try {
      final headReq = http.Request('HEAD', uri);
      final headRes = await httpClient.send(headReq).timeout(connectTimeout);
      final status = headRes.statusCode;
      final acceptRanges =
          (headRes.headers['accept-ranges'] ?? '').toLowerCase().contains('bytes');
      final total = headRes.contentLength ?? 0;
      final etag = (headRes.headers['etag'] ?? '').trim();
      final resolved = headRes.request?.url ?? uri;
      final altSvc = (headRes.headers['alt-svc'] ?? '').toLowerCase();
      final transportLabel = altSvc.contains('h2') ? 'HTTP/2' : 'HTTP/1.1';
      await headRes.stream.drain<void>();
      if (status >= 200 && status < 400) {
        final entry = _ProbeCacheEntry(
          resolvedUri: resolved,
          totalBytes: total,
          acceptRanges: acceptRanges,
          etag: etag,
          transportLabel: transportLabel,
          cachedAt: DateTime.now(),
        );
        if (!bypassCache) {
          _probeCache[key] = entry;
        }
        return entry;
      }
      return null;
    } catch (_) {
      // Si HEAD falla o devuelve 405, se continúa con GET limpio.
      return null;
    }
  }

  Future<({int connectionsUsed, bool resumed})> _downloadParallel({
    required ArcadeModStoreItem item,
    required http.Client httpClient,
    required Uri uri,
    required File destFile,
    required File manifestFile,
    required int totalBytes,
    required String etag,
    required int parallelCount,
    required String transportLabel,
  }) async {
    List<({int start, int end})> segments;
    var resumed = false;

    // Cargar manifiesto previo si coincide tamaño y etag.
    segments = [];
    if (await manifestFile.exists()) {
      try {
        final raw = jsonDecode(await manifestFile.readAsString());
        if (raw is Map &&
            raw['total'] == totalBytes &&
            (raw['etag'] ?? '') == etag &&
            raw['segments'] is List) {
          final parsed = <({int start, int end})>[];
          for (final s in raw['segments'] as List) {
            if (s is Map) {
              final st = (s['start'] as num?)?.toInt();
              final en = (s['end'] as num?)?.toInt();
              if (st != null && en != null && en >= st) {
                parsed.add((start: st, end: en));
              }
            }
          }
          if (parsed.isNotEmpty) {
            segments = parsed;
          }
        }
      } catch (_) {
        segments = [];
      }
    }

    if (segments.isEmpty) {
      await _cleanupParallelArtifacts(destFile, manifestFile);
      final count = parallelCount.clamp(2, 8);
      final baseSize = totalBytes ~/ count;
      var cursor = 0;
      for (var i = 0; i < count; i++) {
        final isLast = i == count - 1;
        final end = isLast ? totalBytes - 1 : cursor + baseSize - 1;
        segments.add((start: cursor, end: end));
        cursor = end + 1;
      }
      await manifestFile.writeAsString(
        jsonEncode({
          'total': totalBytes,
          'etag': etag,
          'segments': [
            for (final s in segments) {'start': s.start, 'end': s.end},
          ],
        }),
        flush: true,
      );
    }

    final segFiles = <File>[
      for (var i = 0; i < segments.length; i++) File('${destFile.path}.part.$i'),
    ];
    final segExisting = <int>[
      for (final f in segFiles)
        await f.exists() ? await f.length() : 0,
    ];
    for (var i = 0; i < segments.length; i++) {
      final expectedLen = segments[i].end - segments[i].start + 1;
      if (segExisting[i] > expectedLen) {
        if (await segFiles[i].exists()) await segFiles[i].delete();
        segExisting[i] = 0;
      } else if (segExisting[i] > 0) {
        resumed = true;
      }
    }

    var totalReceived = segExisting.fold<int>(0, (acc, v) => acc + v);
    final tracker = _RollingSpeedTracker();
    final sw = Stopwatch()..start();
    var lastNotifyMs = -_progressNotifyInterval.inMilliseconds;
    var lastProgress = -1.0;

    void emitProgress(int deltaBytes, {bool force = false}) {
      totalReceived += deltaBytes;
      final elapsedMs = sw.elapsedMilliseconds;
      final speedBps = tracker.add(elapsedMs, deltaBytes);
      final nextProgress = (totalReceived / totalBytes).clamp(0.0, 0.99);
      _progressById[item.id] = nextProgress;
      final shouldNotify = force ||
          (elapsedMs - lastNotifyMs) >= _progressNotifyInterval.inMilliseconds ||
          (nextProgress - lastProgress).abs() >= 0.02;
      if (shouldNotify) {
        lastNotifyMs = elapsedMs;
        lastProgress = nextProgress;
        _activeById[item.id] = ArcadeModDownloadProgress(
          modId: item.id,
          name: item.name,
          progress: nextProgress,
          receivedBytes: totalReceived,
          totalBytes: totalBytes,
          speedBytesPerSec: speedBps,
          activeConnections: segments.length,
          resumed: resumed,
          transportLabel: transportLabel,
        );
        _syncActiveNotifiers();
        notifyListeners();
      }
    }

    emitProgress(0, force: true);

    Future<void> fetchSegment(int index) async {
      final seg = segments[index];
      final expectedLen = seg.end - seg.start + 1;
      final file = segFiles[index];
      var have = segExisting[index];
      if (have >= expectedLen) return;

      Object? lastErr;
      for (var attempt = 0; attempt < 3; attempt++) {
        IOSink? segSink;
        try {
          if (await file.exists()) {
            have = await file.length();
          } else {
            have = 0;
          }
          if (have >= expectedLen) return;
          final rangeStart = seg.start + have;
          final req = http.Request('GET', uri);
          req.headers['Range'] = 'bytes=$rangeStart-${seg.end}';
          final res = await httpClient.send(req).timeout(connectTimeout);
          if (res.statusCode == 200) {
            await res.stream.drain<void>();
            throw const _ParallelUnsupportedException(
              'El servidor ignoró cabecera Range (devolvió HTTP 200).',
            );
          }
          if (res.statusCode == 416) {
            await res.stream.drain<void>();
            if (await file.exists()) await file.delete();
            have = 0;
            continue;
          }
          if (res.statusCode != 206) {
            await res.stream.drain<void>();
            throw HttpException('HTTP ${res.statusCode} en segmento $index');
          }

          segSink = file.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
          await for (final chunk in res.stream) {
            final remaining = expectedLen - have;
            if (remaining <= 0) break;
            final slice = chunk.length > remaining
                ? chunk.sublist(0, remaining)
                : chunk;
            segSink.add(slice);
            have += slice.length;
            emitProgress(slice.length);
            if (have >= expectedLen) break;
          }
          await segSink.flush();
          await segSink.close();
          segSink = null;

          if (have >= expectedLen) return;
          lastErr = FileSystemException(
            'Segmento $index incompleto ($have/$expectedLen B).',
          );
        } on _ParallelUnsupportedException {
          try {
            await segSink?.close();
          } catch (_) {}
          rethrow;
        } catch (e) {
          try {
            await segSink?.close();
          } catch (_) {}
          lastErr = e;
          if (attempt < 2) {
            await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
          }
        }
      }
      throw lastErr ??
          FileSystemException('Fallo persistente descargando segmento $index.');
    }

    await Future.wait(
      [for (var i = 0; i < segments.length; i++) fetchSegment(i)],
      eagerError: true,
    );
    sw.stop();

    // Ensamblado streaming constante en RAM.
    final assemblingFile = File('${destFile.path}.assembling');
    final outSink = assemblingFile.openWrite(mode: FileMode.write);
    try {
      for (final f in segFiles) {
        await outSink.addStream(f.openRead());
      }
      await outSink.flush();
      await outSink.close();
    } catch (e) {
      await outSink.close();
      if (await assemblingFile.exists()) await assemblingFile.delete();
      rethrow;
    }

    final assembledSize = await assemblingFile.length();
    if (assembledSize != totalBytes) {
      if (await assemblingFile.exists()) await assemblingFile.delete();
      throw FileSystemException(
        'Tamaño ensamblado inválido ($assembledSize != $totalBytes B).',
      );
    }
    if (await destFile.exists()) await destFile.delete();
    await assemblingFile.rename(destFile.path);
    await _cleanupParallelArtifacts(destFile, manifestFile);

    return (connectionsUsed: segments.length, resumed: resumed);
  }

  Future<void> _cleanupParallelArtifacts(File destFile, File manifestFile) async {
    if (await manifestFile.exists()) {
      try {
        await manifestFile.delete();
      } catch (_) {}
    }
    final dir = destFile.parent;
    final prefix = '${p.basename(destFile.path)}.part.';
    if (await dir.exists()) {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && p.basename(entity.path).startsWith(prefix)) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    }
  }

  Future<({bool resumed})> _downloadSingleStream({
    required ArcadeModStoreItem item,
    required http.Client httpClient,
    required Uri uri,
    required File destFile,
    required File tmpFile,
    required bool canResume,
    required int probedTotal,
    required String transportLabel,
  }) async {
    IOSink? sink;
    var existingBytes = 0;
    var resumeActive = canResume;
    if (await tmpFile.exists()) {
      existingBytes = await tmpFile.length();
    }
    var received = existingBytes;

    try {
      final req = http.Request('GET', uri);
      if (resumeActive && existingBytes > 0) {
        req.headers['Range'] = 'bytes=$existingBytes-';
      }

      var res = await httpClient.send(req).timeout(connectTimeout);
      if (res.statusCode == 416 && resumeActive) {
        await res.stream.drain<void>();
        if (await tmpFile.exists()) await tmpFile.delete();
        existingBytes = 0;
        resumeActive = false;
        res = await httpClient
            .send(http.Request('GET', uri))
            .timeout(connectTimeout);
      }

      final isPartial = res.statusCode == 206 && resumeActive && existingBytes > 0;
      if (res.statusCode != 200 && !isPartial) {
        await res.stream.drain<void>();
        throw HttpException('HTTP ${res.statusCode} al descargar ${item.name}');
      }

      final total = isPartial
          ? _parseContentRangeTotal(res.headers['content-range']) ??
              (probedTotal > 0
                  ? probedTotal
                  : existingBytes + (res.contentLength ?? 0))
          : (res.contentLength ?? item.sizeBytes);

      sink = tmpFile.openWrite(
        mode: isPartial ? FileMode.append : FileMode.write,
      );
      received = isPartial ? existingBytes : 0;
      final tracker = _RollingSpeedTracker();
      final sw = Stopwatch()..start();
      var lastNotifyMs = -_progressNotifyInterval.inMilliseconds;
      var lastProgress = -1.0;

      if (isPartial && total > 0) {
        final initialProgress = (received / total).clamp(0.0, 0.99);
        _progressById[item.id] = initialProgress;
        _activeById[item.id] = ArcadeModDownloadProgress(
          modId: item.id,
          name: item.name,
          progress: initialProgress,
          receivedBytes: received,
          totalBytes: total,
          resumed: true,
          transportLabel: transportLabel,
        );
        _syncActiveNotifiers();
        notifyListeners();
      }

      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        final elapsedMs = sw.elapsedMilliseconds;
        final speedBps = tracker.add(elapsedMs, chunk.length);
        final nextProgress =
            total > 0 ? (received / total).clamp(0.0, 0.99) : 0.0;
        _progressById[item.id] = nextProgress;
        final shouldNotify =
            (elapsedMs - lastNotifyMs) >= _progressNotifyInterval.inMilliseconds ||
                (nextProgress - lastProgress).abs() >= 0.02;
        if (shouldNotify) {
          lastNotifyMs = elapsedMs;
          lastProgress = nextProgress;
          _activeById[item.id] = ArcadeModDownloadProgress(
            modId: item.id,
            name: item.name,
            progress: nextProgress,
            receivedBytes: received,
            totalBytes: total,
            speedBytesPerSec: speedBps,
            resumed: isPartial,
            transportLabel: transportLabel,
          );
          _syncActiveNotifiers();
          notifyListeners();
        }
      }
      sw.stop();
      await sink.flush();
      await sink.close();
      sink = null;

      final size = await tmpFile.length();
      if (size <= 0) {
        throw const FileSystemException('El archivo descargado está vacío (0 B).');
      }
      if (await destFile.exists()) {
        await destFile.delete();
      }
      await tmpFile.rename(destFile.path);
      return (resumed: isPartial);
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      if (await tmpFile.exists()) {
        try {
          if (received <= 0 || await tmpFile.length() <= 0) {
            await tmpFile.delete();
          }
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<ArcadeModStoreInstallResult> _finalizeInstalledMod({
    required ArcadeModStoreItem item,
    required Directory resolvedSystemDir,
    required File destFile,
    required String fileName,
    required int size,
    required int connectionsUsed,
    required bool resumed,
    required bool fromCache,
  }) async {
    var cheatPath = '';
    if (item.isCheatPatch ||
        fileName.toLowerCase().endsWith('.pnach') ||
        fileName.toLowerCase().endsWith('.cht')) {
      final cheatsDir = Directory(
        p.join(resolvedSystemDir.path, 'pcsx2', 'cheats'),
      );
      await cheatsDir.create(recursive: true);
      final isCht = item.kind == 'cht' ||
          fileName.toLowerCase().endsWith('.cht');
      final cheatName = item.targetFile.isNotEmpty
          ? p.basename(item.targetFile)
          : (isCht ? defaultChtName : defaultPnachName);
      final cheatFile = File(p.join(cheatsDir.path, cheatName));
      await destFile.copy(cheatFile.path);
      cheatPath = cheatFile.path;
      // Para parches `.pnach` USA de GTA SA, replicar bajo las 4 variantes de CRC
      // (v1.03 `399A49CA` y v2.01/v3.00 `2C6BE434`) para que PCSX2 los aplique siempre.
      if (!isCht && !cheatName.toUpperCase().contains('SLES')) {
        for (final alias in ArcadePs2ModsService.gtaSaUsaPnachNames) {
          if (alias == cheatName) continue;
          final aliasFile = File(p.join(cheatsDir.path, alias));
          await destFile.copy(aliasFile.path);
        }
      }
    }

    // Marcar también entradas hermanas que comparten exactamente el mismo paquete remoto.
    final nextInstalled = Set<String>.from(_installedIds)..add(item.id);
    if (item.isDirectlyBootableRomEdition) {
      _activeModdedRomId = item.id;
    }
    final linkedModIds = <String>{
      if (item.linkedModId.isNotEmpty) item.linkedModId,
    };
    if (item.sourceUrl.isNotEmpty && item.sizeBytes > 0) {
      for (final other in _items) {
        if (other.isDownloadable &&
            other.sourceUrl == item.sourceUrl &&
            other.sizeBytes == item.sizeBytes) {
          nextInstalled.add(other.id);
          if (other.linkedModId.isNotEmpty) {
            linkedModIds.add(other.linkedModId);
          }
        }
      }
    }

    // Actualización SÍNCRONA inmediata para que las hojas abiertas pasen a
    // "Instalado ✓" al instante sin cerrar ni reabrir.
    _installedIds = nextInstalled;
    _progressById.remove(item.id);
    _activeById.remove(item.id);
    _errorById.remove(item.id);
    final ps2Mods = ArcadePs2ModsService.instance;
    if (linkedModIds.isNotEmpty) {
      ps2Mods.markInstalledAssetsSync(linkedModIds, enable: true);
    }
    _syncActiveNotifiers();
    notifyListeners();

    await _persistPrefs();
    for (final modId in linkedModIds) {
      await ps2Mods.markAssetModInstalled(modId, enable: true);
    }

    final appliedOpts = <String, String>{
      ...ps2Mods.coreOptionsForMods(),
      ...installedCoreOptions(),
      ...item.coreOptions,
    };
    appliedOpts.removeWhere(
      (k, _) => !ArcadePs2ModsService.validCoreOptionKeys.contains(k),
    );

    return ArcadeModStoreInstallResult(
      success: true,
      modId: item.id,
      localPath: destFile.path,
      cheatPath: cheatPath,
      bytesWritten: size,
      connectionsUsed: connectionsUsed,
      resumed: resumed,
      fromCache: fromCache,
      appliedCoreOptions: appliedOpts,
    );
  }

  static int? _parseContentRangeTotal(String? header) {
    if (header == null || header.isEmpty) return null;
    final slash = header.lastIndexOf('/');
    if (slash < 0 || slash + 1 >= header.length) return null;
    final raw = header.substring(slash + 1).trim();
    if (raw == '*') return null;
    return int.tryParse(raw);
  }

  String _resolveLocalFileName(ArcadeModStoreItem item, Uri uri) {
    if (item.targetFile.isNotEmpty) {
      return p.basename(item.targetFile);
    }
    final seg = uri.pathSegments.isNotEmpty
        ? Uri.decodeComponent(uri.pathSegments.last)
        : '';
    if (seg.isNotEmpty && seg != 'raw') {
      return p.basename(seg);
    }
    return '${item.id}.${item.kind == 'pnach' ? 'pnach' : item.kind == 'cht' ? 'cht' : 'bin'}';
  }

  @visibleForTesting
  void resetForTest({
    List<ArcadeModStoreItem>? items,
    Set<String>? installedIds,
    String? activeModdedRomId,
  }) {
    _items = items != null ? List<ArcadeModStoreItem>.unmodifiable(items) : const [];
    _categories = defaultCategories;
    _installedIds = installedIds != null ? Set<String>.from(installedIds) : <String>{};
    _activeModdedRomId = activeModdedRomId;
    _progressById.clear();
    _activeById.clear();
    _errorById.clear();
    _probeCache.clear();
    _syncActiveNotifiers();
    _loaded = true;
    notifyListeners();
  }
}
