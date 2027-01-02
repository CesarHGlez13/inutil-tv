import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'arcade_device_kind_service.dart';
import 'background_download_service.dart';
import 'firebase_auth_service.dart';
import 'firebase_config.dart';
import 'firebase_firestore_service.dart';
import 'shared_http_pool.dart';

part 'arcade_emulator_manifest_defaults.dart';

/// Override opcional de URL base de archivos de emuladores (solo pruebas/espejos).
const String kEmulatorsBaseUrlOverride = String.fromEnvironment(
  'EMULATORS_BASE_URL',
  defaultValue: '',
);

/// Recurso compartido opcional (p. ej. drivers Mesa Turnip para Xbox/X360/Switch).
@immutable
class SharedEmulatorAsset {
  final String id;
  final String relativePath;
  final String url;
  final int sizeBytes;
  final String sha256;

  const SharedEmulatorAsset({
    required this.id,
    required this.relativePath,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });

  bool get hasDownloadUrl =>
      ArcadeEmulatorManagerService.validateDownloadUrl(url) != null;

  Map<String, dynamic> toJson() => {
        'id': id,
        'relativePath': relativePath,
        'url': url,
        'sizeBytes': sizeBytes,
        'sha256': sha256,
      };
}

/// Descriptor binario de un core por ABI (`armeabi-v7a` / `arm64-v8a`).
@immutable
class EmulatorAbiAsset {
  final String abi;
  final String url;
  final int sizeBytes;
  final int installedSizeBytes;
  final String sha256;

  const EmulatorAbiAsset({
    required this.abi,
    required this.url,
    required this.sizeBytes,
    this.installedSizeBytes = 0,
    required this.sha256,
  });

  bool get hasDownloadUrl =>
      ArcadeEmulatorManagerService.validateDownloadUrl(url) != null;

  int get effectiveInstalledBytes =>
      installedSizeBytes > 0 ? installedSizeBytes : sizeBytes;

  Map<String, dynamic> toJson() => {
        'abi': abi,
        'url': url,
        'sizeBytes': sizeBytes,
        'installedSizeBytes': effectiveInstalledBytes,
        'sha256': sha256,
      };
}

/// Entrada del manifiesto de emuladores (`GET /v1/arcade/emulators` / `app_config/emulators`).
@immutable
class EmulatorManifestEntry {
  final String id;
  final List<String> consoleIds;
  final String name;
  final String coreFile;
  final String type; // '2d' | '3d' | 'pesado'
  final bool light;
  final bool bundledInTvLight;
  final bool bundledOnly;
  final bool requiresTurnip;
  final String description;
  final Map<String, EmulatorAbiAsset> abis;

  const EmulatorManifestEntry({
    required this.id,
    required this.consoleIds,
    required this.name,
    required this.coreFile,
    required this.type,
    required this.light,
    required this.bundledInTvLight,
    required this.bundledOnly,
    this.requiresTurnip = false,
    required this.description,
    required this.abis,
  });

  /// En Android TV / TV Light solo los emuladores 2D se muestran por defecto.
  bool get isLightEligible => type == '2d' || light;

  /// Selecciona el primer binario compatible en orden de preferencia de ABIs.
  EmulatorAbiAsset? assetForAbis(List<String> supportedAbis) {
    for (final abi in supportedAbis) {
      final asset = abis[abi];
      if (asset != null) return asset;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'consoleIds': consoleIds,
        'name': name,
        'coreFile': coreFile,
        'type': type,
        'light': light,
        'bundledInTvLight': bundledInTvLight,
        'bundledOnly': bundledOnly,
        'requiresTurnip': requiresTurnip,
        'description': description,
        'abis': {
          for (final e in abis.entries) e.key: e.value.toJson(),
        },
      };

  static EmulatorManifestEntry? fromJson(Map<String, dynamic> map) {
    final id = (map['id'] ?? '').toString().toLowerCase().trim();
    final coreFile =
        (map['coreFile'] ?? map['core_file'] ?? '').toString().trim();
    if (id.isEmpty || coreFile.isEmpty || !coreFile.endsWith('.so')) {
      return null;
    }

    final rawConsoleIds = map['consoleIds'] ?? map['console_ids'];
    final consoleIds = <String>[];
    if (rawConsoleIds is List) {
      for (final item in rawConsoleIds) {
        final cid = item.toString().toLowerCase().trim();
        if (cid.isNotEmpty) consoleIds.add(cid);
      }
    }
    if (consoleIds.isEmpty) consoleIds.add(id);

    final rawType = (map['type'] ?? '3d').toString().toLowerCase().trim();
    final type = (rawType == '2d' || rawType == '3d' || rawType == 'pesado')
        ? rawType
        : '3d';
    final name = (map['name'] ?? id.toUpperCase()).toString().trim();
    final description = (map['description'] ?? '').toString().trim();
    final light = map['light'] == true || type == '2d';
    final bundledInTvLight = map['bundledInTvLight'] == true ||
        map['bundled_in_tv_light'] == true;
    final bundledOnly =
        map['bundledOnly'] == true || map['bundled_only'] == true;
    final requiresTurnip =
        map['requiresTurnip'] == true || map['requires_turnip'] == true;

    final abis = <String, EmulatorAbiAsset>{};
    final rawAbis = map['abis'];
    if (rawAbis is Map) {
      for (final e in rawAbis.entries) {
        final abi = e.key.toString().trim();
        if (e.value is Map) {
          final am = Map<String, dynamic>.from(e.value as Map);
          final url = (am['url'] ?? '').toString().trim();
          final sizeBytes =
              _toInt(am['sizeBytes'] ?? am['size_bytes'] ?? am['size']);
          final installedSizeBytes = _toInt(
            am['installedSizeBytes'] ?? am['installed_size_bytes'] ?? 0,
          );
          final sha = (am['sha256'] ?? '').toString().toLowerCase().trim();
          if (abi.isNotEmpty) {
            abis[abi] = EmulatorAbiAsset(
              abi: abi,
              url: url,
              sizeBytes: sizeBytes,
              installedSizeBytes: installedSizeBytes,
              sha256: sha,
            );
          }
        }
      }
    } else if (map['abi'] != null) {
      final abi = map['abi'].toString().trim();
      final url = (map['url'] ?? '').toString().trim();
      final sizeBytes =
          _toInt(map['sizeBytes'] ?? map['size_bytes'] ?? map['size']);
      final installedSizeBytes = _toInt(
        map['installedSizeBytes'] ?? map['installed_size_bytes'] ?? 0,
      );
      final sha = (map['sha256'] ?? '').toString().toLowerCase().trim();
      if (abi.isNotEmpty) {
        abis[abi] = EmulatorAbiAsset(
          abi: abi,
          url: url,
          sizeBytes: sizeBytes,
          installedSizeBytes: installedSizeBytes,
          sha256: sha,
        );
      }
    }

    return EmulatorManifestEntry(
      id: id,
      consoleIds: consoleIds,
      name: name,
      coreFile: coreFile,
      type: type,
      light: light,
      bundledInTvLight: bundledInTvLight,
      bundledOnly: bundledOnly,
      requiresTurnip: requiresTurnip,
      description: description,
      abis: abis,
    );
  }

  static int _toInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse('${raw ?? ''}') ?? 0;
  }
}

enum EmulatorDownloadPhase {
  idle,
  downloading,
  installing,
  error,
}

@immutable
class EmulatorDownloadState {
  final EmulatorDownloadPhase phase;
  final int receivedBytes;
  final int totalBytes;
  final String errorMessage;

  const EmulatorDownloadState({
    this.phase = EmulatorDownloadPhase.idle,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.errorMessage = '',
  });

  double get progress {
    if (totalBytes <= 0) return 0.0;
    return (receivedBytes / totalBytes).clamp(0.0, 1.0);
  }

  bool get isBusy =>
      phase == EmulatorDownloadPhase.downloading ||
      phase == EmulatorDownloadPhase.installing;
}

@immutable
class DownloadedCoreRecord {
  final String fileName;
  final String abi;
  final String path;
  final int sizeBytes;

  const DownloadedCoreRecord({
    required this.fileName,
    required this.abi,
    required this.path,
    required this.sizeBytes,
  });
}

/// Resultado parseado de un manifiesto completo (emuladores + recursos compartidos).
class ParsedEmulatorManifest {
  final List<EmulatorManifestEntry> entries;
  final Map<String, SharedEmulatorAsset> sharedAssets;

  const ParsedEmulatorManifest({
    required this.entries,
    required this.sharedAssets,
  });
}

/// Fuente del manifiesto mostrado en la UI.
enum EmulatorManifestSource { builtin, cache, server }

/// Gestor unificado de emuladores descargables bajo demanda desde el servidor
/// (`api.inutix.com/v1/arcade/emulators` con respaldo `backup.inutix.com` y
/// `app_config/emulators`), manteniendo el APK único liviano (~25 MB).
class ArcadeEmulatorManagerService extends ChangeNotifier {
  ArcadeEmulatorManagerService._();
  static final ArcadeEmulatorManagerService instance =
      ArcadeEmulatorManagerService._();

  static const MethodChannel _ch = MethodChannel('inutix_arcade/native_retro');
  static const String _manifestCacheKey = 'arcade_emulators_manifest_v2';
  static const int _minFreeSpaceMarginBytes = 20 * 1024 * 1024; // 20 MB

  static const List<EmulatorManifestEntry> defaultManifestEntries =
      _kDefaultManifestEntries;
  static const Map<String, SharedEmulatorAsset> defaultSharedAssets =
      _kDefaultSharedAssets;

  static String get _firestoreManifestUrl =>
      '${FirebaseConfig.firestoreBaseUrl}/app_config/emulators';

  static String _relayApiOrigin() {
    final base = FirebaseConfig.firestoreBaseUrl;
    final idx = base.indexOf('/v1/projects/');
    if (idx > 0) return base.substring(0, idx);
    final relay = FirebaseConfig.inutixRelayFirestoreBaseUrl;
    final rIdx = relay.indexOf('/v1/projects/');
    if (rIdx > 0) return relay.substring(0, rIdx);
    return 'https://api.inutix.com';
  }

  static String get _apiManifestUrl {
    if (kEmulatorsBaseUrlOverride.trim().isNotEmpty) {
      final clean = kEmulatorsBaseUrlOverride.trim().replaceAll(RegExp(r'/+$'), '');
      return clean.endsWith('.json') ? clean : '$clean/emulators_manifest.json';
    }
    return '${_relayApiOrigin()}/v1/arcade/emulators';
  }

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  List<EmulatorManifestEntry> _entries = defaultManifestEntries;
  Map<String, SharedEmulatorAsset> _sharedAssets = defaultSharedAssets;
  EmulatorManifestSource _manifestSource = EmulatorManifestSource.builtin;
  bool _nativeInitialized = false;
  bool _initializing = false;
  bool _loadingManifest = false;
  String _lastManifestError = '';

  String _primaryAbi = 'arm64-v8a';
  List<String> _supportedAbis = const ['arm64-v8a', 'armeabi-v7a'];
  int _freeBytes = 0;
  Set<String> _bundledCoreFiles = const {};
  Map<String, DownloadedCoreRecord> _downloadedCores = const {};
  Set<String> _installedConsoleIds = const {};
  String _turnipVariant = 'none';
  bool _turnipInstalled = true;
  int _installedFilterVersion = 0;

  final Map<String, EmulatorDownloadState> _downloadStates = {};
  final Map<String, http.Client> _activeClients = {};
  final Set<String> _cancelledIds = {};

  List<EmulatorManifestEntry> get entries => List.unmodifiable(_entries);
  Map<String, SharedEmulatorAsset> get sharedAssets =>
      Map.unmodifiable(_sharedAssets);
  EmulatorManifestSource get manifestSource => _manifestSource;
  bool get nativeInitialized => _nativeInitialized;
  bool get isLoadingManifest => _loadingManifest;
  String get lastManifestError => _lastManifestError;
  String get primaryAbi => _primaryAbi;
  List<String> get supportedAbis => List.unmodifiable(_supportedAbis);
  int get freeBytes => _freeBytes;
  Set<String> get bundledCoreFiles => Set.unmodifiable(_bundledCoreFiles);
  Map<String, DownloadedCoreRecord> get downloadedCores =>
      Map.unmodifiable(_downloadedCores);
  Set<String> get installedConsoleIds => Set.unmodifiable(_installedConsoleIds);
  String get turnipVariant => _turnipVariant;
  bool get turnipInstalled => _turnipInstalled;
  int get installedFilterVersion => _installedFilterVersion;

  /// Filtro de consolas instaladas (usado por pruebas/filtros explícitos).
  Set<String>? get installedFilterOrNull =>
      _nativeInitialized ? _installedConsoleIds : null;

  /// Conjunto de consolas soportadas por la ABI real del equipo (para ocultar
  /// consolas arm64-only en equipos 32-bit `armeabi-v7a`).
  Set<String>? get abiSupportedConsoleIdsOrNull {
    if (!_nativeInitialized) return null;
    return supportedConsoleIdsForAbis(_supportedAbis);
  }

  Set<String> supportedConsoleIdsForAbis(List<String> abis) {
    final out = <String>{};
    for (final entry in _entries) {
      if (entry.assetForAbis(abis) != null) {
        out.addAll(entry.consoleIds);
      }
    }
    return out;
  }

  EmulatorManifestEntry? entryForConsole(String consoleId) {
    final cid = consoleId.toLowerCase().trim();
    for (final entry in _entries) {
      if (entry.consoleIds.contains(cid)) return entry;
    }
    return null;
  }

  bool isConsoleInstalled(String consoleId) {
    final cid = consoleId.toLowerCase().trim();
    return _installedConsoleIds.contains(cid);
  }

  int get totalDownloadedCoreBytes {
    var total = 0;
    for (final rec in _downloadedCores.values) {
      total += rec.sizeBytes;
    }
    return total;
  }

  bool isBundled(EmulatorManifestEntry entry) =>
      _bundledCoreFiles.contains(entry.coreFile);

  bool isDownloaded(EmulatorManifestEntry entry) =>
      _downloadedCores.containsKey(entry.coreFile);

  bool isInstalled(EmulatorManifestEntry entry) =>
      isBundled(entry) || isDownloaded(entry);

  DownloadedCoreRecord? downloadedRecord(EmulatorManifestEntry entry) =>
      _downloadedCores[entry.coreFile];

  EmulatorDownloadState downloadStateFor(String entryId) =>
      _downloadStates[entryId] ?? const EmulatorDownloadState();

  /// Valida que la URL sea `https://` o `http://` exclusivamente en LAN/loopback.
  static String? validateDownloadUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
    if (uri.scheme == 'https') return trimmed;
    if (uri.scheme == 'http') {
      final host = uri.host.toLowerCase();
      if (host == '127.0.0.1' ||
          host == 'localhost' ||
          host.startsWith('192.168.') ||
          host.startsWith('10.')) {
        return trimmed;
      }
    }
    return null;
  }

  /// Resuelve la URL efectiva respetando `EMULATORS_BASE_URL` en pruebas locales.
  static String resolveEffectiveAssetUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    final override = kEmulatorsBaseUrlOverride.trim().replaceAll(RegExp(r'/+$'), '');
    if (override.isEmpty || trimmed.isEmpty) return trimmed;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return trimmed;
    final p = uri.path;
    const marker = '/emulators/files/';
    final idx = p.indexOf(marker);
    if (idx >= 0) {
      final tail = p.substring(idx + marker.length);
      return '$override/$tail';
    }
    return trimmed;
  }

  /// Devuelve las entradas visibles en "Gestor de Emuladores" para el dispositivo.
  /// - Siempre filtra por ABI soportada.
  /// - En Android TV / TV Light (`tvLightMode == true`) oculta todos los
  ///   emuladores 3D/pesados salvo que `showHeavyInTvLight == true` o ya estén descargados.
  List<EmulatorManifestEntry> visibleEntriesForDevice({
    List<String>? abisOverride,
    bool? tvLightMode,
    bool showHeavyInTvLight = false,
  }) {
    final isTvMode =
        tvLightMode ?? (kTvLight || ArcadeDeviceKindService.instance.current.isTv);
    final abis = abisOverride ?? _supportedAbis;
    final filtered = <EmulatorManifestEntry>[];
    for (final entry in _entries) {
      if (entry.assetForAbis(abis) == null) continue;
      if (isTvMode &&
          !showHeavyInTvLight &&
          !entry.isLightEligible &&
          !isDownloaded(entry)) {
        continue;
      }
      filtered.add(entry);
    }
    int typeRank(String t) {
      switch (t) {
        case '2d':
          return 0;
        case '3d':
          return 1;
        default:
          return 2;
      }
    }

    filtered.sort((a, b) {
      final ra = typeRank(a.type);
      final rb = typeRank(b.type);
      if (ra != rb) return ra.compareTo(rb);
      if (a.isLightEligible != b.isLightEligible) {
        return a.isLightEligible ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return filtered;
  }

  /// Cantidad de entradas compatibles con la ABI ocultas por el filtro TV.
  int hiddenHeavyCountForDevice({
    List<String>? abisOverride,
    bool? tvLightMode,
  }) {
    final isTvMode =
        tvLightMode ?? (kTvLight || ArcadeDeviceKindService.instance.current.isTv);
    if (!isTvMode) return 0;
    final abis = abisOverride ?? _supportedAbis;
    var count = 0;
    for (final entry in _entries) {
      if (entry.assetForAbis(abis) == null) continue;
      if (!entry.isLightEligible && !isDownloaded(entry)) count++;
    }
    return count;
  }

  /// Indica si el dispositivo 32-bit oculta cores exclusivos de `arm64-v8a`.
  bool hasArm64OnlyEntriesHidden({List<String>? abisOverride}) {
    final abis = abisOverride ?? _supportedAbis;
    if (abis.contains('arm64-v8a')) return false;
    return _entries.any(
      (e) => e.assetForAbis(abis) == null && e.abis.containsKey('arm64-v8a'),
    );
  }

  Future<void> initialize({bool refreshManifest = true}) async {
    if (_initializing) return;
    _initializing = true;
    try {
      await _loadCachedManifest();
      await refreshNativeState();
      if (refreshManifest) {
        unawaited(fetchRemoteManifest());
      }
    } finally {
      _initializing = false;
    }
  }

  Future<void> refreshNativeState() async {
    if (!_isAndroid) return;
    try {
      final raw = await _ch.invokeMethod<Map<Object?, Object?>>('getCoreManagerInfo');
      if (raw == null) return;
      final primary = (raw['primaryAbi'] ?? '').toString().trim();
      final supportedRaw = raw['supportedAbis'];
      final supported = <String>[];
      if (supportedRaw is List) {
        for (final item in supportedRaw) {
          final s = item.toString().trim();
          if (s.isNotEmpty) supported.add(s);
        }
      }
      final freeBytes = (raw['freeBytes'] as num?)?.toInt() ?? 0;

      final bundled = <String>{};
      final bundledRaw = raw['bundledCoreFiles'];
      if (bundledRaw is List) {
        for (final item in bundledRaw) {
          final s = item.toString().trim();
          if (s.isNotEmpty) bundled.add(s);
        }
      }

      final downloaded = <String, DownloadedCoreRecord>{};
      final dlRaw = raw['downloadedCores'];
      if (dlRaw is Map) {
        for (final e in dlRaw.entries) {
          final fileName = e.key.toString().trim();
          if (e.value is Map) {
            final m = e.value as Map;
            downloaded[fileName] = DownloadedCoreRecord(
              fileName: fileName,
              abi: (m['abi'] ?? primary).toString().trim(),
              path: (m['path'] ?? '').toString().trim(),
              sizeBytes: (m['sizeBytes'] as num?)?.toInt() ?? 0,
            );
          }
        }
      }

      final installed = <String>{};
      for (final entry in _entries) {
        if (bundled.contains(entry.coreFile) ||
            downloaded.containsKey(entry.coreFile)) {
          installed.addAll(entry.consoleIds);
        }
      }

      _primaryAbi = primary.isNotEmpty ? primary : _primaryAbi;
      if (supported.isNotEmpty) _supportedAbis = supported;
      _freeBytes = freeBytes;
      _bundledCoreFiles = bundled;
      _downloadedCores = downloaded;
      _installedConsoleIds = installed;
      _turnipVariant = (raw['turnipVariant'] ?? 'none').toString().trim();
      _turnipInstalled = raw['turnipInstalled'] != false;
      _nativeInitialized = true;
      _installedFilterVersion++;
      notifyListeners();
    } catch (e) {
      debugPrint('[EmulatorManager] refreshNativeState error: $e');
    }
  }

  Map<String, String> _authHeadersForUrl(String url) {
    final headers = <String, String>{'Accept': 'application/json'};
    final uri = Uri.tryParse(url);
    final host = uri?.host.toLowerCase() ?? '';
    if (host == 'api.inutix.com' ||
        host == 'backup.inutix.com' ||
        host.endsWith('.inutix.com')) {
      final token = InutilAuthService.instance.currentUser?.idToken ?? '';
      if (token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }
    return headers;
  }

  Future<void> _loadCachedManifest() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_manifestCacheKey);
      if (raw == null || raw.trim().isEmpty) return;
      final parsed = parseFullManifestJson(raw);
      if (parsed.entries.isNotEmpty) {
        _entries = parsed.entries;
        if (parsed.sharedAssets.isNotEmpty) {
          _sharedAssets = parsed.sharedAssets;
        }
        _manifestSource = EmulatorManifestSource.cache;
        _recomputeInstalledConsoleIds();
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<bool> fetchRemoteManifest() async {
    if (_loadingManifest) return false;
    _loadingManifest = true;
    _lastManifestError = '';
    notifyListeners();
    try {
      // 1) Endpoint dedicado del servidor: GET /v1/arcade/emulators
      //    (con failover automático api.inutix.com -> backup.inutix.com).
      http.Response res;
      if (kEmulatorsBaseUrlOverride.trim().isNotEmpty) {
        final url = Uri.parse(_apiManifestUrl);
        res = await SharedHttpPool.metadata.client
            .get(url, headers: _authHeadersForUrl(url.toString()))
            .timeout(const Duration(seconds: 8));
      } else {
        res = await InutilFirestoreService.instance.sendWithRelayFallback(
          label: 'GET /v1/arcade/emulators',
          urlBuilder: () => Uri.parse(_apiManifestUrl),
          send: (url) => SharedHttpPool.metadata.client
              .get(url, headers: _authHeadersForUrl(url.toString()))
              .timeout(const Duration(seconds: 8)),
        );
        // 2) Respaldo Firestore `app_config/emulators` si el endpoint REST aún devuelve 404.
        if (res.statusCode == 404) {
          res = await InutilFirestoreService.instance.sendWithRelayFallback(
            label: 'GET app_config/emulators',
            urlBuilder: () =>
                Uri.parse('$_firestoreManifestUrl?${FirebaseConfig.keyParam}'),
            send: (url) => SharedHttpPool.metadata.client
                .get(url, headers: _authHeadersForUrl(url.toString()))
                .timeout(const Duration(seconds: 8)),
          );
        }
      }

      if (res.statusCode == 200) {
        final body = utf8.decode(res.bodyBytes);
        final parsed = parseFullManifestJson(body);
        if (parsed.entries.isNotEmpty) {
          _entries = parsed.entries;
          if (parsed.sharedAssets.isNotEmpty) {
            _sharedAssets = parsed.sharedAssets;
          }
          _manifestSource = EmulatorManifestSource.server;
          _recomputeInstalledConsoleIds();
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_manifestCacheKey, body);
          return true;
        }
        _lastManifestError = 'Manifiesto vacío o inválido en servidor.';
      } else if (res.statusCode == 404) {
        _lastManifestError = 'Manifiesto aún no publicado en servidor.';
      } else {
        _lastManifestError = 'HTTP ${res.statusCode} al consultar manifiesto.';
      }
    } catch (e) {
      _lastManifestError = 'Sin conexión al manifiesto.';
      debugPrint('[EmulatorManager] fetchRemoteManifest error: $e');
    } finally {
      _loadingManifest = false;
      notifyListeners();
    }
    return false;
  }

  void _recomputeInstalledConsoleIds() {
    if (!_nativeInitialized) return;
    final installed = <String>{};
    for (final entry in _entries) {
      if (_bundledCoreFiles.contains(entry.coreFile) ||
          _downloadedCores.containsKey(entry.coreFile)) {
        installed.addAll(entry.consoleIds);
      }
    }
    _installedConsoleIds = installed;
    _installedFilterVersion++;
  }

  /// Descarga e instala el emulador correspondiente a [consoleId] (p. ej. `snes`, `ps2`).
  Future<bool> downloadAndInstallForConsole(String consoleId) async {
    if (!_nativeInitialized) {
      await initialize(refreshManifest: true);
    }
    final entry = entryForConsole(consoleId);
    if (entry == null) return false;
    return downloadAndInstall(entry);
  }

  Future<bool> downloadAndInstall(EmulatorManifestEntry entry) async {
    if (entry.bundledOnly) {
      _setDownloadState(
        entry.id,
        const EmulatorDownloadState(
          phase: EmulatorDownloadPhase.error,
          errorMessage: 'Este motor solo está disponible integrado en el APK.',
        ),
      );
      return false;
    }
    final existingState = downloadStateFor(entry.id);
    if (existingState.isBusy) return false;

    final asset = entry.assetForAbis(_supportedAbis);
    if (asset == null) {
      _setDownloadState(
        entry.id,
        EmulatorDownloadState(
          phase: EmulatorDownloadPhase.error,
          errorMessage: 'No hay binario compatible para $_primaryAbi.',
        ),
      );
      return false;
    }
    final resolvedUrl = resolveEffectiveAssetUrl(asset.url);
    final validUrl = validateDownloadUrl(resolvedUrl);
    if (validUrl == null) {
      _setDownloadState(
        entry.id,
        const EmulatorDownloadState(
          phase: EmulatorDownloadPhase.error,
          errorMessage: 'Enlace de descarga aún no publicado en el servidor.',
        ),
      );
      return false;
    }
    final neededBytes = asset.effectiveInstalledBytes + _minFreeSpaceMarginBytes;
    if (_freeBytes > 0 && asset.sizeBytes > 0 && _freeBytes < neededBytes) {
      final neededMb = (neededBytes / (1024 * 1024)).ceil();
      _setDownloadState(
        entry.id,
        EmulatorDownloadState(
          phase: EmulatorDownloadPhase.error,
          errorMessage: 'Espacio insuficiente (se requieren ~$neededMb MB libres).',
        ),
      );
      return false;
    }

    _cancelledIds.remove(entry.id);
    final bgTaskId = 'core_${entry.id}';
    final tempDir = await getTemporaryDirectory();
    final isZip = validUrl.toLowerCase().split('?').first.endsWith('.zip');
    final tempFile = File(
      '${tempDir.path}/inutix_core_${entry.id}_${asset.abi}.${isZip ? 'zip' : 'so'}.part',
    );
    final client = http.Client();
    _activeClients[entry.id] = client;

    try {
      if (await tempFile.exists()) await tempFile.delete();
      _setDownloadState(
        entry.id,
        EmulatorDownloadState(
          phase: EmulatorDownloadPhase.downloading,
          receivedBytes: 0,
          totalBytes: asset.sizeBytes,
        ),
      );
      BackgroundDownloadService.instance.reportProgress(
        taskId: bgTaskId,
        title: entry.name,
        subtitle: 'Preparando descarga…',
        progress: 0,
        indeterminate: asset.sizeBytes <= 0,
      );

      final req = http.Request('GET', Uri.parse(validUrl));
      req.headers.addAll(_authHeadersForUrl(validUrl));
      final res = await client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        throw HttpException('HTTP ${res.statusCode}');
      }

      final total = res.contentLength != null && res.contentLength! > 0
          ? res.contentLength!
          : asset.sizeBytes;
      final sink = tempFile.openWrite();
      var received = 0;
      var lastEmitMs = 0;

      try {
        await for (final chunk in res.stream) {
          if (_cancelledIds.contains(entry.id)) {
            throw _DownloadCancelledException();
          }
          sink.add(chunk);
          received += chunk.length;
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (nowMs - lastEmitMs >= 120 || (total > 0 && received >= total)) {
            lastEmitMs = nowMs;
            final pct = total > 0 ? received / total : 0.0;
            _setDownloadState(
              entry.id,
              EmulatorDownloadState(
                phase: EmulatorDownloadPhase.downloading,
                receivedBytes: received,
                totalBytes: total,
              ),
            );
            BackgroundDownloadService.instance.reportProgress(
              taskId: bgTaskId,
              title: entry.name,
              subtitle: total > 0
                  ? '${formatBytes(received)} / ${formatBytes(total)}'
                  : formatBytes(received),
              progress: pct,
              indeterminate: total <= 0,
            );
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (_cancelledIds.contains(entry.id)) {
        throw _DownloadCancelledException();
      }

      _setDownloadState(
        entry.id,
        EmulatorDownloadState(
          phase: EmulatorDownloadPhase.installing,
          receivedBytes: received,
          totalBytes: total > 0 ? total : received,
        ),
      );
      BackgroundDownloadService.instance.reportProgress(
        taskId: bgTaskId,
        title: entry.name,
        subtitle: 'Verificando SHA-256 e instalando…',
        progress: 1.0,
        indeterminate: true,
      );

      final installRes =
          await _ch.invokeMethod<Map<Object?, Object?>>('installDownloadedCore', {
        'tempPath': tempFile.path,
        'fileName': entry.coreFile,
        'abi': asset.abi,
        'expectedSha256': asset.sha256,
      });

      final ok = installRes?['ok'] == true;
      if (!ok) {
        final code = (installRes?['errorCode'] ?? 'install_failed').toString();
        final msg = (installRes?['errorMessage'] ?? 'No se pudo instalar ($code).')
            .toString();
        throw StateError(msg);
      }

      // Si el motor requiere Mesa Turnip (Xbox / Xbox 360 / Switch en Adreno) y aún
      // no está en disco, descargarlo una sola vez automáticamente.
      if (entry.requiresTurnip && _turnipVariant != 'none' && !_turnipInstalled) {
        await _ensureSharedTurnipAsset(client: client, entryId: entry.id);
      }

      await refreshNativeState();
      _setDownloadState(entry.id, const EmulatorDownloadState());
      BackgroundDownloadService.instance.reportCompleted(
        taskId: bgTaskId,
        title: entry.name,
        subtitle: 'Emulador listo en Arcade',
      );
      return true;
    } on _DownloadCancelledException {
      _setDownloadState(entry.id, const EmulatorDownloadState());
      BackgroundDownloadService.instance.finishTask(bgTaskId);
      if (await tempFile.exists()) await tempFile.delete();
      return false;
    } catch (e) {
      if (await tempFile.exists()) {
        runCatchingIgnore(() => tempFile.deleteSync());
      }
      final msg = e
          .toString()
          .replaceFirst('Bad state: ', '')
          .replaceFirst('HttpException: ', '');
      _setDownloadState(
        entry.id,
        EmulatorDownloadState(
          phase: EmulatorDownloadPhase.error,
          errorMessage: msg,
        ),
      );
      BackgroundDownloadService.instance.finishTask(bgTaskId);
      return false;
    } finally {
      _activeClients.remove(entry.id);
      _cancelledIds.remove(entry.id);
      client.close();
    }
  }

  Future<void> _ensureSharedTurnipAsset({
    required http.Client client,
    required String entryId,
  }) async {
    final shared = _sharedAssets[_turnipVariant];
    if (shared == null) return;
    final resolvedUrl = resolveEffectiveAssetUrl(shared.url);
    final validUrl = validateDownloadUrl(resolvedUrl);
    if (validUrl == null) return;

    final tempDir = await getTemporaryDirectory();
    final tempFile = File('${tempDir.path}/inutix_asset_${shared.id}.zip.part');
    try {
      if (await tempFile.exists()) await tempFile.delete();
      final req = http.Request('GET', Uri.parse(validUrl));
      req.headers.addAll(_authHeadersForUrl(validUrl));
      final res = await client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) return;
      final sink = tempFile.openWrite();
      try {
        await for (final chunk in res.stream) {
          if (_cancelledIds.contains(entryId)) return;
          sink.add(chunk);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      await _ch.invokeMethod<Map<Object?, Object?>>('installExtraAsset', {
        'tempPath': tempFile.path,
        'relativePath': shared.relativePath,
        'expectedSha256': shared.sha256,
      });
    } catch (e) {
      debugPrint('[EmulatorManager] Turnip optional download error: $e');
      if (await tempFile.exists()) {
        runCatchingIgnore(() => tempFile.deleteSync());
      }
    }
  }

  void cancelDownload(String entryId) {
    _cancelledIds.add(entryId);
    _activeClients.remove(entryId)?.close();
    _setDownloadState(entryId, const EmulatorDownloadState());
    BackgroundDownloadService.instance.finishTask('core_$entryId');
  }

  Future<bool> deleteCore(EmulatorManifestEntry entry) async {
    if (!_isAndroid || !isDownloaded(entry)) return false;
    try {
      final rec = _downloadedCores[entry.coreFile];
      final res =
          await _ch.invokeMethod<Map<Object?, Object?>>('deleteDownloadedCore', {
        'fileName': entry.coreFile,
        if (rec != null) 'abi': rec.abi,
      });
      final ok = res?['ok'] == true;
      await refreshNativeState();
      return ok;
    } catch (e) {
      debugPrint('[EmulatorManager] deleteCore error: $e');
      return false;
    }
  }

  void _setDownloadState(String entryId, EmulatorDownloadState state) {
    _downloadStates[entryId] = state;
    notifyListeners();
  }

  static void runCatchingIgnore(void Function() fn) {
    try {
      fn();
    } catch (_) {}
  }

  /// Parsea tanto JSON plano (`{ "emulators": [...] }`) como respuesta
  /// Firestore REST (`{ "fields": { "emulators": { "arrayValue": ... } } }`).
  static List<EmulatorManifestEntry> parseManifestJson(String rawJson) =>
      parseFullManifestJson(rawJson).entries;

  static ParsedEmulatorManifest parseFullManifestJson(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) {
      return const ParsedEmulatorManifest(entries: [], sharedAssets: {});
    }
    final map = decoded.containsKey('fields') && decoded['fields'] is Map
        ? _unwrapFirestoreFields(
            Map<String, dynamic>.from(decoded['fields'] as Map),
          )
        : Map<String, dynamic>.from(decoded);

    final shared = <String, SharedEmulatorAsset>{};
    final rawShared = map['sharedAssets'] ?? map['shared_assets'];
    if (rawShared is Map) {
      for (final e in rawShared.entries) {
        if (e.value is! Map) continue;
        final sm = Map<String, dynamic>.from(e.value as Map);
        final id = (sm['id'] ?? e.key).toString().trim();
        final rel =
            (sm['relativePath'] ?? sm['relative_path'] ?? '').toString().trim();
        final url = (sm['url'] ?? '').toString().trim();
        final sizeBytes = EmulatorManifestEntry._toInt(
          sm['sizeBytes'] ?? sm['size_bytes'] ?? 0,
        );
        final sha = (sm['sha256'] ?? '').toString().toLowerCase().trim();
        if (id.isNotEmpty && rel.isNotEmpty) {
          shared[id] = SharedEmulatorAsset(
            id: id,
            relativePath: rel,
            url: url,
            sizeBytes: sizeBytes,
            sha256: sha,
          );
        }
      }
    }

    final rawList = map['emulators'];
    if (rawList is! List) {
      return ParsedEmulatorManifest(entries: const [], sharedAssets: shared);
    }

    final merged = <String, EmulatorManifestEntry>{};
    for (final item in rawList) {
      if (item is! Map) continue;
      final entry =
          EmulatorManifestEntry.fromJson(Map<String, dynamic>.from(item));
      if (entry == null) continue;
      final prev = merged[entry.id];
      if (prev == null) {
        merged[entry.id] = entry;
      } else {
        merged[entry.id] = EmulatorManifestEntry(
          id: prev.id,
          consoleIds: {...prev.consoleIds, ...entry.consoleIds}.toList(),
          name: prev.name,
          coreFile: prev.coreFile,
          type: prev.type,
          light: prev.light || entry.light,
          bundledInTvLight: prev.bundledInTvLight || entry.bundledInTvLight,
          bundledOnly: prev.bundledOnly || entry.bundledOnly,
          requiresTurnip: prev.requiresTurnip || entry.requiresTurnip,
          description:
              prev.description.isNotEmpty ? prev.description : entry.description,
          abis: {...prev.abis, ...entry.abis},
        );
      }
    }
    return ParsedEmulatorManifest(
      entries: merged.values.toList(growable: false),
      sharedAssets: shared,
    );
  }

  static Map<String, dynamic> _unwrapFirestoreFields(
    Map<String, dynamic> fields,
  ) {
    return {
      for (final e in fields.entries) e.key: _unwrapFirestoreValue(e.value),
    };
  }

  static dynamic _unwrapFirestoreValue(dynamic raw) {
    if (raw is! Map) return raw;
    if (raw.containsKey('stringValue')) return raw['stringValue'];
    if (raw.containsKey('booleanValue')) return raw['booleanValue'] == true;
    if (raw.containsKey('integerValue')) {
      final v = raw['integerValue'];
      return v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    }
    if (raw.containsKey('doubleValue')) {
      final v = raw['doubleValue'];
      return v is num ? v.toDouble() : double.tryParse('$v') ?? 0.0;
    }
    if (raw.containsKey('nullValue')) return null;
    if (raw.containsKey('arrayValue')) {
      final av = raw['arrayValue'];
      final vals = av is Map ? av['values'] : null;
      if (vals is List) return vals.map(_unwrapFirestoreValue).toList();
      return const [];
    }
    if (raw.containsKey('mapValue')) {
      final mv = raw['mapValue'];
      final f = mv is Map ? mv['fields'] : null;
      if (f is Map) {
        return _unwrapFirestoreFields(Map<String, dynamic>.from(f));
      }
      return const <String, dynamic>{};
    }
    return raw;
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  @visibleForTesting
  void setStateForTest({
    List<EmulatorManifestEntry>? entries,
    Map<String, SharedEmulatorAsset>? sharedAssets,
    EmulatorManifestSource? source,
    bool nativeInitialized = true,
    String primaryAbi = 'arm64-v8a',
    List<String> supportedAbis = const ['arm64-v8a', 'armeabi-v7a'],
    int freeBytes = 500 * 1024 * 1024,
    Set<String> bundledCoreFiles = const {},
    Map<String, DownloadedCoreRecord> downloadedCores = const {},
    Map<String, EmulatorDownloadState> downloadStates = const {},
  }) {
    if (entries != null) _entries = entries;
    if (sharedAssets != null) _sharedAssets = sharedAssets;
    if (source != null) _manifestSource = source;
    _nativeInitialized = nativeInitialized;
    _primaryAbi = primaryAbi;
    _supportedAbis = supportedAbis;
    _freeBytes = freeBytes;
    _bundledCoreFiles = bundledCoreFiles;
    _downloadedCores = downloadedCores;
    _downloadStates
      ..clear()
      ..addAll(downloadStates);
    _recomputeInstalledConsoleIds();
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    for (final c in _activeClients.values) {
      c.close();
    }
    _activeClients.clear();
    _cancelledIds.clear();
    _downloadStates.clear();
    _entries = defaultManifestEntries;
    _sharedAssets = defaultSharedAssets;
    _manifestSource = EmulatorManifestSource.builtin;
    _nativeInitialized = false;
    _loadingManifest = false;
    _lastManifestError = '';
    _primaryAbi = 'arm64-v8a';
    _supportedAbis = const ['arm64-v8a', 'armeabi-v7a'];
    _freeBytes = 0;
    _bundledCoreFiles = const {};
    _downloadedCores = const {};
    _installedConsoleIds = const {};
    _turnipVariant = 'none';
    _turnipInstalled = true;
    _installedFilterVersion = 0;
    notifyListeners();
  }
}

class _DownloadCancelledException implements Exception {}
