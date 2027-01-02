import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'arcade_catalog_service.dart';

/// Fuentes verificadas del catálogo independiente **Homebrew Legal**.
enum ArcadeHomebrewSource {
  github('github', 'GitHub Releases'),
  oscwii('oscwii', 'Open Shop Channel'),
  fortheusers('fortheusers', 'ForTheUsers Store'),
  libretro('libretro', 'Libretro Buildbot');

  final String id;
  final String label;
  const ArcadeHomebrewSource(this.id, this.label);

  static String labelOf(String sourceId) {
    final key = sourceId.toLowerCase().trim();
    for (final s in values) {
      if (s.id == key) return s.label;
    }
    return sourceId.isEmpty ? 'Fuente directa' : sourceId;
  }
}

/// Servicio dedicado al catálogo **Homebrew Legal** de Inutix Arcade.
///
/// Separado por completo del catálogo comercial:
/// - Usa únicamente enlaces directos HTTP(S) verificados (sin login, sin Archive.org).
/// - Reutiliza [ArcadeGame] (`sourceUrl != ''` => `downloadUrl = sourceUrl`).
/// - Permite descarga directa offline y lanzamiento mediante [ArcadeCatalogService].
class ArcadeHomebrewService extends ChangeNotifier {
  ArcadeHomebrewService._();
  static final ArcadeHomebrewService instance = ArcadeHomebrewService._();

  static const String kLegalBadge = 'Homebrew legal';
  static const String kGenre = 'Homebrew';
  static const String kCachePrefsKey = 'inutix_arcade_homebrew_v1';
  static const Duration kCacheTtl = Duration(hours: 24);

  static const String oscCatalogUrl = 'https://hbb1.oscwii.org/osc.json';
  static const String switchHealthUrl = 'https://switch.cdn.fortheusers.org/';
  static const String wiiuHealthUrl = 'https://wiiu.cdn.fortheusers.org/';

  static const String sourceGithub = 'github';
  static const String sourceOscwii = 'oscwii';
  static const String sourceForTheUsers = 'fortheusers';
  static const String sourceLibretro = 'libretro';

  /// Orden canónico de consolas mostradas en los filtros de Homebrew Legal.
  static const List<String> supportedConsoles = [
    'wii',
    'wiiu',
    'switch',
    'ps2',
    'xbox',
    'xbox360',
  ];

  /// Catálogo base curado con metadatos y tamaños verificados.
  ///
  /// Nota: Las 4 entradas de Libretro Buildbot apuntan a la base
  /// `https://buildbot.libretro.com/stable/1.22.2/` con subruta verificada HTTP 200 y
  /// `sizeBytes` exactos verificados en vivo.
  static const List<ArcadeGame> curatedItems = [
    // ── GitHub Releases (302 -> 200/206, octet-stream) ───────────────────────
    ArcadeGame(
      id: 'hb_gh_xodi',
      title: 'Xodi (XBMC4Xbox Redux 4.0.0)',
      consoleId: 'xbox',
      fileName: 'Xodi.zip',
      archiveId: sourceGithub,
      sizeBytes: 30656286,
      genre: kGenre,
      year: '4.0.0',
      region: 'Global',
      description: 'Dashboard multimedia homebrew de código abierto para Xbox Clásico.',
      boxartUrl: '',
      isFeatured: true,
      badge: kLegalBadge,
      sourceUrl:
          'https://github.com/antonic901/xbmc4xbox-redux/releases/download/4.0.0/Xodi.zip',
    ),
    ArcadeGame(
      id: 'hb_gh_xbox360_badupdate',
      title: 'Xbox360 BadUpdate v1.3',
      consoleId: 'xbox360',
      fileName: 'Xbox360BadUpdate-Retail-USB-v1.3.zip',
      archiveId: sourceGithub,
      sizeBytes: 27996626,
      genre: kGenre,
      year: 'v1.3',
      region: 'Global',
      description: 'Utilidad homebrew USB publicada vía GitHub Releases para Xbox 360.',
      boxartUrl: '',
      isFeatured: true,
      badge: kLegalBadge,
      sourceUrl:
          'https://github.com/grimdoomer/Xbox360BadUpdate/releases/download/BadUpdate-v1.3/Xbox360BadUpdate-Retail-USB-v1.3.zip',
    ),
    ArcadeGame(
      id: 'hb_gh_wiiu_hbappstore',
      title: 'Homebrew App Store (Wii U)',
      consoleId: 'wiiu',
      fileName: 'wiiu-extracttosd.zip',
      archiveId: sourceGithub,
      sizeBytes: 10128199,
      genre: kGenre,
      year: 'v2.3.2',
      region: 'Global',
      description: 'Tienda oficial de aplicaciones homebrew para Wii U (paquete SD).',
      boxartUrl: '',
      isFeatured: true,
      badge: kLegalBadge,
      sourceUrl:
          'https://github.com/fortheusers/hb-appstore/releases/download/v2.3.2/wiiu-extracttosd.zip',
    ),
    ArcadeGame(
      id: 'hb_gh_switch_hbappstore',
      title: 'Homebrew App Store (Switch)',
      consoleId: 'switch',
      fileName: 'appstore.nro',
      archiveId: sourceGithub,
      sizeBytes: 11104808,
      genre: kGenre,
      year: 'v2.3.2',
      region: 'Global',
      description: 'Tienda oficial de aplicaciones homebrew para Nintendo Switch (.nro).',
      boxartUrl: '',
      isFeatured: true,
      badge: kLegalBadge,
      sourceUrl:
          'https://github.com/fortheusers/hb-appstore/releases/download/v2.3.2/appstore.nro',
    ),
    ArcadeGame(
      id: 'hb_gh_freedoom',
      title: 'Freedoom v0.13.0 (Multi)',
      consoleId: 'ps2',
      fileName: 'freedoom-0.13.0.zip',
      archiveId: sourceGithub,
      sizeBytes: 24143781,
      genre: kGenre,
      year: 'v0.13.0',
      region: 'Global',
      description:
          'Juego libre estilo Doom 100% legal, multiplataforma y compatible con cores RetroArch.',
      boxartUrl: '',
      isFeatured: false,
      badge: kLegalBadge,
      sourceUrl:
          'https://github.com/freedoom/freedoom/releases/download/v0.13.0/freedoom-0.13.0.zip',
    ),

    // ── Open Shop Channel (hbb1.oscwii.org, 200/206, octet-stream) ───────────
    ArcadeGame(
      id: 'hb_osc_neverball',
      title: 'Neverball',
      consoleId: 'wii',
      fileName: 'neverball.zip',
      archiveId: sourceOscwii,
      sizeBytes: 54868562,
      genre: kGenre,
      year: 'OSC',
      region: 'Global',
      description: 'Juego arcade 3D libre de física y plataformas desde Open Shop Channel.',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl: 'https://hbb1.oscwii.org/apps/neverball.zip',
    ),
    ArcadeGame(
      id: 'hb_osc_openttd',
      title: 'OpenTTD',
      consoleId: 'wii',
      fileName: 'openttd.zip',
      archiveId: sourceOscwii,
      sizeBytes: 48179513,
      genre: kGenre,
      year: 'OSC',
      region: 'Global',
      description: 'Simulador de transporte y gestión de código abierto vía Open Shop Channel.',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl: 'https://hbb1.oscwii.org/apps/openttd.zip',
    ),
    ArcadeGame(
      id: 'hb_osc_mame4wii',
      title: 'MAME4Wii',
      consoleId: 'wii',
      fileName: 'mame4wii.zip',
      archiveId: sourceOscwii,
      sizeBytes: 78687769,
      genre: kGenre,
      year: 'OSC',
      region: 'Global',
      description: 'Port homebrew de emulación arcade clásica para Nintendo Wii.',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl: 'https://hbb1.oscwii.org/apps/mame4wii.zip',
    ),

    // ── ForTheUsers Homebrew App Store (hb-app.store CDN) ────────────────────
    ArcadeGame(
      id: 'hb_ftu_taisei',
      title: 'Taisei Project',
      consoleId: 'switch',
      fileName: 'taisei.zip',
      archiveId: sourceForTheUsers,
      sizeBytes: 227764250,
      genre: kGenre,
      year: 'FTU',
      region: 'Global',
      description: 'Shoot ’em up danmaku de código abierto (CDN ForTheUsers Switch).',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl: 'https://switch.cdn.fortheusers.org/taisei.zip',
    ),
    ArcadeGame(
      id: 'hb_ftu_srb2',
      title: 'Sonic Robo Blast 2',
      consoleId: 'switch',
      fileName: 'sonicroboblast2.zip',
      archiveId: sourceForTheUsers,
      sizeBytes: 178350749,
      genre: kGenre,
      year: 'FTU',
      region: 'Global',
      description: 'Fangame 3D libre basado en motor Doom Legacy para Switch.',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl: 'https://switch.cdn.fortheusers.org/sonicroboblast2.zip',
    ),
    ArcadeGame(
      id: 'hb_ftu_cafxplorer',
      title: 'CafXplorer',
      consoleId: 'wiiu',
      fileName: 'CafXplorer.zip',
      archiveId: sourceForTheUsers,
      sizeBytes: 85045802,
      genre: kGenre,
      year: 'FTU',
      region: 'Global',
      description: 'Explorador de archivos homebrew para Wii U (CDN ForTheUsers).',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl: 'https://wiiu.cdn.fortheusers.org/CafXplorer.zip',
    ),
    ArcadeGame(
      id: 'hb_ftu_retroarch_wiiu',
      title: 'RetroArch (ForTheUsers Wii U)',
      consoleId: 'wiiu',
      fileName: 'retroarch.zip',
      archiveId: sourceForTheUsers,
      sizeBytes: 34227001,
      genre: kGenre,
      year: 'FTU',
      region: 'Global',
      description: 'Frontend libretro open-source empaquetado para Wii U App Store.',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl: 'https://wiiu.cdn.fortheusers.org/retroarch.zip',
    ),

    // ── Libretro Buildbot 1.22.2 (subrutas verificadas HTTP 200) ──────────────
    ArcadeGame(
      id: 'hb_lr_ps2',
      title: 'RetroArch PS2 (ELF)',
      consoleId: 'ps2',
      fileName: 'RetroArch_elf.7z',
      archiveId: sourceLibretro,
      sizeBytes: 59050290,
      genre: kGenre,
      year: '1.22.2',
      region: 'Global',
      description: 'Frontend Libretro estable 1.22.2 (ELF).',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl:
          'https://buildbot.libretro.com/stable/1.22.2/playstation/ps2/RetroArch_elf.7z',
    ),
    ArcadeGame(
      id: 'hb_lr_wii',
      title: 'RetroArch Wii',
      consoleId: 'wii',
      fileName: 'RetroArch.7z',
      archiveId: sourceLibretro,
      sizeBytes: 68443486,
      genre: kGenre,
      year: '1.22.2',
      region: 'Global',
      description: 'Frontend Libretro estable 1.22.2 para Wii.',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl: 'https://buildbot.libretro.com/stable/1.22.2/nintendo/wii/RetroArch.7z',
    ),
    ArcadeGame(
      id: 'hb_lr_wiiu',
      title: 'RetroArch Wii U (RPX)',
      consoleId: 'wiiu',
      fileName: 'RetroArch_rpx.7z',
      archiveId: sourceLibretro,
      sizeBytes: 740679215,
      genre: kGenre,
      year: '1.22.2',
      region: 'Global',
      description: 'Frontend Libretro estable 1.22.2 (RPX) para Wii U.',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl:
          'https://buildbot.libretro.com/stable/1.22.2/nintendo/wiiu/RetroArch_rpx.7z',
    ),
    ArcadeGame(
      id: 'hb_lr_switch',
      title: 'RetroArch Switch',
      consoleId: 'switch',
      fileName: 'RetroArch.7z',
      archiveId: sourceLibretro,
      sizeBytes: 308863490,
      genre: kGenre,
      year: '1.22.2',
      region: 'Global',
      description: 'Frontend Libretro estable 1.22.2 para Switch.',
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl:
          'https://buildbot.libretro.com/stable/1.22.2/nintendo/switch/libnx/RetroArch.7z',
    ),
  ];

  List<ArcadeGame> _items = List<ArcadeGame>.from(curatedItems);
  bool _isLoading = false;
  DateTime? _lastSyncAt;
  final Map<String, bool> _sourceHealth = {};

  List<ArcadeGame> get items => List<ArcadeGame>.unmodifiable(_items);
  bool get isLoading => _isLoading;
  DateTime? get lastSyncAt => _lastSyncAt;
  Map<String, bool> get sourceHealth => Map<String, bool>.unmodifiable(_sourceHealth);
  int get totalCount => _items.length;

  Map<String, int> get countsByConsole {
    final map = <String, int>{};
    for (final item in _items) {
      map[item.consoleId] = (map[item.consoleId] ?? 0) + 1;
    }
    return Map<String, int>.unmodifiable(map);
  }

  bool isLegalHomebrew(ArcadeGame g) {
    if (g.badge != kLegalBadge) return false;
    if (g.sourceUrl.isEmpty) return false;
    final lowerArchive = g.archiveId.toLowerCase();
    final lowerUrl = g.sourceUrl.toLowerCase();
    return !lowerArchive.contains('archive.org') &&
        !lowerUrl.contains('archive.org');
  }

  /// True cuando la entrada apunta a un directorio base pendiente de subruta directa.
  bool needsDirectPathVerification(ArcadeGame g) {
    return g.archiveId == sourceLibretro && g.sourceUrl.endsWith('/');
  }

  bool isInstalled(ArcadeGame g) =>
      ArcadeCatalogService.instance.isDownloaded(g);

  Future<File?> download(ArcadeGame g) async {
    if (needsDirectPathVerification(g)) {
      debugPrint(
        '[ArcadeHomebrew] download(${g.title}) omitida: subruta directa pendiente (${g.sourceUrl}${g.fileName})',
      );
      return null;
    }
    return ArcadeCatalogService.instance.downloadRom(g);
  }

  /// Carga únicamente la caché local (<24h) si existe, sin bloquear ni abrir red.
  Future<List<ArcadeGame>> loadCachedOrCurated() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final cached = _readValidCache(sp);
      if (cached != null) {
        _items = cached.items;
        _lastSyncAt = cached.timestamp;
        notifyListeners();
        return items;
      }
    } catch (e) {
      debugPrint('[ArcadeHomebrew] Error leyendo caché: $e');
    }
    return items;
  }

  /// Actualiza catálogo desde Open Shop Channel (`osc.json`) con respaldo curado
  /// y sonda ligera de disponibilidad en los CDNs de ForTheUsers (Switch / Wii U).
  Future<List<ArcadeGame>> fetchLiveCatalog({
    bool forceRefresh = false,
    http.Client? client,
  }) async {
    SharedPreferences? sp;
    try {
      sp = await SharedPreferences.getInstance();
      if (!forceRefresh) {
        final cached = _readValidCache(sp);
        if (cached != null) {
          _items = cached.items;
          _lastSyncAt = cached.timestamp;
          notifyListeners();
          return items;
        }
      }
    } catch (e) {
      debugPrint('[ArcadeHomebrew] Error inicializando caché: $e');
    }

    _isLoading = true;
    notifyListeners();

    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    final merged = <ArcadeGame>[...curatedItems];
    final seenUrls = curatedItems.map((g) => g.sourceUrl).toSet();

    try {
      final oscOk = await _fetchOscApps(httpClient, merged, seenUrls);
      _sourceHealth[sourceOscwii] = oscOk;
    } catch (_) {
      _sourceHealth[sourceOscwii] = false;
    }

    await Future.wait([
      _probeEndpoint(httpClient, switchHealthUrl).then((ok) {
        _sourceHealth['${sourceForTheUsers}_switch'] = ok;
      }),
      _probeEndpoint(httpClient, wiiuHealthUrl).then((ok) {
        _sourceHealth['${sourceForTheUsers}_wiiu'] = ok;
      }),
    ]);

    if (ownsClient) {
      httpClient.close();
    }

    _items = merged;
    _lastSyncAt = DateTime.now();
    _isLoading = false;

    if (sp != null) {
      try {
        await sp.setString(
          kCachePrefsKey,
          jsonEncode({
            'ts': _lastSyncAt!.millisecondsSinceEpoch,
            'items': _items.map((g) => g.toJson()).toList(),
          }),
        );
      } catch (e) {
        debugPrint('[ArcadeHomebrew] No se pudo guardar caché: $e');
      }
    }

    notifyListeners();
    return items;
  }

  _CachedHomebrew? _readValidCache(SharedPreferences sp) {
    final raw = sp.getString(kCachePrefsKey);
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final tsMs = (decoded['ts'] as num?)?.toInt();
    if (tsMs == null) return null;
    final ts = DateTime.fromMillisecondsSinceEpoch(tsMs);
    if (DateTime.now().difference(ts) >= kCacheTtl) return null;
    final rawItems = decoded['items'];
    if (rawItems is! List || rawItems.isEmpty) return null;
    final parsed = <ArcadeGame>[];
    for (final entry in rawItems) {
      if (entry is! Map) continue;
      final g = ArcadeGame.fromJson(Map<String, dynamic>.from(entry));
      if (g.id.isNotEmpty && isLegalHomebrew(g)) {
        parsed.add(g);
      }
    }
    if (parsed.isEmpty) return null;
    return _CachedHomebrew(timestamp: ts, items: parsed);
  }

  Future<bool> _fetchOscApps(
    http.Client client,
    List<ArcadeGame> out,
    Set<String> seenUrls,
  ) async {
    final res = await client
        .get(Uri.parse(oscCatalogUrl))
        .timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) return false;

    final decoded = jsonDecode(res.body);
    List<dynamic>? rawList;
    if (decoded is List) {
      rawList = decoded;
    } else if (decoded is Map) {
      final candidate = decoded['apps'] ?? decoded['packages'] ?? decoded['items'];
      if (candidate is List) {
        rawList = candidate;
      }
    }
    if (rawList == null) return false;

    var added = 0;
    const maxExtra = 60;
    for (final entry in rawList) {
      if (added >= maxExtra) break;
      if (entry is! Map) continue;
      final map = Map<String, dynamic>.from(entry);
      final parsed = _tryParseOscEntry(map);
      if (parsed == null) continue;
      if (!seenUrls.add(parsed.sourceUrl)) continue;
      out.add(parsed);
      added++;
    }
    return true;
  }

  ArcadeGame? _tryParseOscEntry(Map<String, dynamic> map) {
    final name = (map['name'] ?? map['display_name'] ?? map['title'] ?? '')
        .toString()
        .trim();
    final slug = (map['slug'] ?? map['internal_name'] ?? map['id'] ?? '')
        .toString()
        .trim();
    if (name.isEmpty && slug.isEmpty) return null;

    var url = (map['zip_url'] ?? map['url'] ?? map['download_url'] ?? '')
        .toString()
        .trim();
    if (url.isEmpty && slug.isNotEmpty) {
      url = 'https://hbb1.oscwii.org/apps/${Uri.encodeComponent(slug)}.zip';
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) return null;
    if (url.toLowerCase().contains('archive.org')) return null;

    final rawSize = map['size'] ?? map['zip_size'] ?? map['sizeBytes'];
    final sizeBytes = rawSize is num
        ? rawSize.toInt()
        : int.tryParse(rawSize?.toString() ?? '') ?? 0;
    final desc = (map['short_description'] ??
            map['description'] ??
            'Aplicación homebrew legal desde Open Shop Channel.')
        .toString()
        .trim();
    final safeId = (slug.isNotEmpty ? slug : name)
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_]+'), '_');
    final fileName = slug.isNotEmpty ? '$slug.zip' : '$safeId.zip';

    return ArcadeGame(
      id: 'hb_osc_live_$safeId',
      title: name.isNotEmpty ? name : slug,
      consoleId: 'wii',
      fileName: fileName,
      archiveId: sourceOscwii,
      sizeBytes: sizeBytes > 0 ? sizeBytes : 0,
      genre: kGenre,
      year: (map['version'] ?? 'OSC').toString(),
      region: 'Global',
      description: desc,
      boxartUrl: '',
      badge: kLegalBadge,
      sourceUrl: url,
    );
  }

  Future<bool> _probeEndpoint(http.Client client, String url) async {
    try {
      final res = await client
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 8));
      return res.statusCode == 200 || res.statusCode == 206;
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  void resetForTest() {
    _items = List<ArcadeGame>.from(curatedItems);
    _isLoading = false;
    _lastSyncAt = null;
    _sourceHealth.clear();
  }
}

class _CachedHomebrew {
  final DateTime timestamp;
  final List<ArcadeGame> items;

  const _CachedHomebrew({
    required this.timestamp,
    required this.items,
  });
}
