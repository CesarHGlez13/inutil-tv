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

  List<ArcadeModStoreItem> _items = const [];
  List<String> _categories = defaultCategories;
  Set<String> _installedIds = <String>{};
  final Map<String, double> _progressById = <String, double>{};
  final Map<String, String> _errorById = <String, String>{};
  bool _loaded = false;

  List<ArcadeModStoreItem> get items => _items;
  List<String> get categories => _categories;
  Set<String> get installedIds => Set<String>.unmodifiable(_installedIds);
  bool get isLoaded => _loaded;

  bool isInstalled(String modId) => _installedIds.contains(modId);

  double progressFor(String modId) => _progressById[modId] ?? 0.0;

  String? errorFor(String modId) => _errorById[modId];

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

  /// Etiqueta de estado lista para UI (`Instalado ✓`, `Pendiente`, `Descargando 42%`, etc.).
  String statusLabelFor(ArcadeModStoreItem item) {
    final st = stateFor(item);
    if (st == ArcadeModStoreInstallState.downloading) {
      return 'Descargando ${(progressFor(item.id) * 100).round()}%';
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

  /// Descarga e instala un mod en `<systemDir>/gta_sa/mods/<id>/`,
  /// verifica tamaño > 0, copia `.pnach`/`.cht` a `<systemDir>/pcsx2/cheats/`,
  /// marca `installedAssetMods` y persiste estado.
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
    notifyListeners();

    final ownClient = client == null;
    final httpClient = client ?? http.Client();
    IOSink? sink;
    File? tmpFile;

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

      final req = http.Request('GET', uri);
      final res =
          await httpClient.send(req).timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) {
        throw HttpException('HTTP ${res.statusCode} al descargar ${item.name}');
      }

      final total = res.contentLength ?? item.sizeBytes;
      sink = tmpFile.openWrite();
      var received = 0;
      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          _progressById[item.id] = (received / total).clamp(0.0, 0.99);
          notifyListeners();
        }
      }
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
            ? item.targetFile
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
        ...item.coreOptions,
      };
      appliedOpts.removeWhere(
        (k, _) => !ArcadePs2ModsService.validCoreOptionKeys.contains(k),
      );

      _progressById.remove(item.id);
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
      try {
        await sink?.close();
      } catch (_) {}
      if (tmpFile != null && await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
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
    _errorById.clear();
    _loaded = true;
    notifyListeners();
  }
}
