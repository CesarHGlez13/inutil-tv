import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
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
  final bool resumed;
  final String? error;

  const ArcadeModDownloadProgress({
    required this.modId,
    required this.name,
    required this.progress,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.speedBytesPerSec = 0.0,
    this.resumed = false,
    this.error,
  });

  int get percent => (progress.clamp(0.0, 1.0) * 100).round();

  String get speedLabel {
    if (speedBytesPerSec <= 0) return '';
    if (speedBytesPerSec >= 1024 * 1024) {
      return '${(speedBytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
    }
    if (speedBytesPerSec >= 1024) {
      return '${(speedBytesPerSec / 1024).round()} KB/s';
    }
    return '${speedBytesPerSec.round()} B/s';
  }
}

/// Resultado de una instalación local de un mod de la tienda.
@immutable
class ArcadeModStoreInstallResult {
  final bool success;
  final String modId;
  final String localPath;
  final String cheatPath;
  final int bytesWritten;
  final Map<String, String> appliedCoreOptions;
  final String? error;

  const ArcadeModStoreInstallResult({
    required this.success,
    required this.modId,
    this.localPath = '',
    this.cheatPath = '',
    this.bytesWritten = 0,
    this.appliedCoreOptions = const {},
    this.error,
  });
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
  static const Duration _progressNotifyInterval = Duration(milliseconds: 120);

  List<ArcadeModStoreItem> _items = const [];
  List<String> _categories = defaultCategories;
  Set<String> _installedIds = <String>{};
  final Map<String, double> _progressById = <String, double>{};
  final Map<String, ArcadeModDownloadProgress> _activeById =
      <String, ArcadeModDownloadProgress>{};
  final Map<String, String> _errorById = <String, String>{};
  bool _loaded = false;

  /// Notificador global del mod actualmente descargándose (o `null`).
  final ValueNotifier<ArcadeModDownloadProgress?> activeDownloadNotifier =
      ValueNotifier<ArcadeModDownloadProgress?>(null);

  /// Notificador global de todas las descargas activas en background.
  final ValueNotifier<List<ArcadeModDownloadProgress>> activeDownloadsNotifier =
      ValueNotifier<List<ArcadeModDownloadProgress>>(const []);

  List<ArcadeModStoreItem> get items => _items;
  List<String> get categories => _categories;
  Set<String> get installedIds => Set<String>.unmodifiable(_installedIds);
  bool get isLoaded => _loaded;
  bool get hasActiveDownloads => _activeById.isNotEmpty;
  ArcadeModDownloadProgress? get primaryActiveDownload =>
      _activeById.values.isEmpty ? null : _activeById.values.first;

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

  /// Etiqueta de estado lista para UI (`Instalado ✓`, `Pendiente`, `Descargando 42% · 2.4 MB/s`, etc.).
  String statusLabelFor(ArcadeModStoreItem item) {
    final st = stateFor(item);
    if (st == ArcadeModStoreInstallState.downloading) {
      final pct = (progressFor(item.id) * 100).round();
      final speed = speedLabelFor(item.id);
      return speed.isNotEmpty
          ? 'Descargando $pct% · $speed'
          : 'Descargando $pct%';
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
    } catch (_) {}
  }

  Future<void> _persistPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList(installedPrefsKey, _installedIds.toList()..sort());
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
    void Function(ArcadeModStoreInstallResult result)? onComplete,
  }) {
    unawaited(
      installMod(item, systemDir: systemDir, client: client).then((res) {
        onComplete?.call(res);
      }),
    );
  }

  /// Descarga e instala un mod en `<systemDir>/gta_sa/mods/<id>/` con:
  /// - reanudación `Range: bytes=` cuando existe `.part` y el servidor anuncia
  ///   `Accept-Ranges: bytes` en `HEAD`,
  /// - timeout de 30 s solo para conexión/cabeceras (no corta streams grandes),
  /// - velocidad real en bytes/s (`MB/s` / `KB/s`) y progreso throttled,
  /// - copia de `.pnach`/`.cht` a `<systemDir>/pcsx2/cheats/`,
  /// - sincronización inmediata con `ArcadePs2ModsService.installedAssetMods`
  ///   y persistencia en `SharedPreferences`.
  Future<ArcadeModStoreInstallResult> installMod(
    ArcadeModStoreItem item, {
    Directory? systemDir,
    http.Client? client,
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
          ? 'Mod pendiente de fuente verificada (sin URL).'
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
    final httpClient = client ?? http.Client();
    IOSink? sink;
    File? tmpFile;
    var received = 0;

    try {
      final resolvedSystemDir = systemDir ??
          Directory(
            p.join((await getApplicationSupportDirectory()).path, 'retro_system'),
          );
      final modDir = Directory(
        p.join(resolvedSystemDir.path, 'gta_sa', 'mods', item.id),
      );
      await modDir.create(recursive: true);

      final uri = Uri.parse(item.sourceUrl);
      final fileName = _resolveLocalFileName(item, uri);
      final destFile = File(p.join(modDir.path, fileName));
      tmpFile = File('${destFile.path}.part');

      var existingBytes = 0;
      if (await tmpFile.exists()) {
        existingBytes = await tmpFile.length();
        received = existingBytes;
      }

      var canResume = false;
      var probedTotal = 0;
      if (existingBytes > 0) {
        try {
          final headReq = http.Request('HEAD', uri);
          final headRes = await httpClient.send(headReq).timeout(connectTimeout);
          final acceptRanges =
              (headRes.headers['accept-ranges'] ?? '').toLowerCase();
          probedTotal = headRes.contentLength ?? 0;
          await headRes.stream.drain<void>();
          canResume = acceptRanges.contains('bytes') &&
              (probedTotal <= 0 || existingBytes < probedTotal);
        } catch (_) {
          // Si HEAD falla o no está permitido (405), se reinicia limpio desde 0.
          canResume = false;
        }
      }

      final req = http.Request('GET', uri);
      if (canResume && existingBytes > 0) {
        req.headers['Range'] = 'bytes=$existingBytes-';
      }

      var res = await httpClient.send(req).timeout(connectTimeout);
      if (res.statusCode == 416 && canResume) {
        // Rango inválido o archivo parcial corrupto: reiniciar descarga limpia.
        await res.stream.drain<void>();
        if (await tmpFile.exists()) await tmpFile.delete();
        existingBytes = 0;
        canResume = false;
        res = await httpClient
            .send(http.Request('GET', uri))
            .timeout(connectTimeout);
      }

      final isPartial = res.statusCode == 206 && canResume && existingBytes > 0;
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

      final openMode = isPartial ? FileMode.append : FileMode.write;
      sink = tmpFile.openWrite(mode: openMode);
      received = isPartial ? existingBytes : 0;
      var sessionReceived = 0;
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
        );
        _syncActiveNotifiers();
        notifyListeners();
      }

      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        sessionReceived += chunk.length;
        final elapsedMs = sw.elapsedMilliseconds;
        final speedBps =
            elapsedMs > 0 ? (sessionReceived * 1000.0 / elapsedMs) : 0.0;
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
      tmpFile = null;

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
      }

      _installedIds = Set<String>.from(_installedIds)..add(item.id);
      await _persistPrefs();

      final ps2Mods = ArcadePs2ModsService.instance;
      if (item.linkedModId.isNotEmpty) {
        await ps2Mods.markAssetModInstalled(item.linkedModId, enable: true);
      }

      // Aplica y devuelve coreOptions válidas actualizadas.
      final appliedOpts = <String, String>{
        ...ps2Mods.coreOptionsForMods(),
        ...installedCoreOptions(),
        ...item.coreOptions,
      };
      appliedOpts.removeWhere(
        (k, _) => !ArcadePs2ModsService.validCoreOptionKeys.contains(k),
      );

      _progressById.remove(item.id);
      _activeById.remove(item.id);
      _syncActiveNotifiers();
      notifyListeners();

      return ArcadeModStoreInstallResult(
        success: true,
        modId: item.id,
        localPath: destFile.path,
        cheatPath: cheatPath,
        bytesWritten: size,
        appliedCoreOptions: appliedOpts,
      );
    } catch (e) {
      _errorById[item.id] = e.toString();
      _progressById.remove(item.id);
      _activeById.remove(item.id);
      try {
        await sink?.close();
      } catch (_) {}
      // Conserva el archivo .part si ya tiene bytes para permitir reanudación;
      // si está vacío (0 B) se elimina para evitar estado corrupto.
      if (tmpFile != null && await tmpFile.exists()) {
        try {
          if (received <= 0 || await tmpFile.length() <= 0) {
            await tmpFile.delete();
          }
        } catch (_) {}
      }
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
  }) {
    _items = items != null ? List<ArcadeModStoreItem>.unmodifiable(items) : const [];
    _categories = defaultCategories;
    _installedIds = installedIds != null ? Set<String>.from(installedIds) : <String>{};
    _progressById.clear();
    _activeById.clear();
    _errorById.clear();
    _syncActiveNotifiers();
    _loaded = true;
    notifyListeners();
  }
}
