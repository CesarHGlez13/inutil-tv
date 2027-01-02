import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'arcade_boxart_index.dart';
import 'arcade_console_profiles.dart';
import 'arcade_device_kind_service.dart';
import 'background_download_service.dart';
import 'profile_service.dart';

/// Consola soportada o listada por Inutix Arcade.
class ArcadeConsole {
  final String id;
  final String shortName;
  final String fullName;
  final String ejsCore;
  final String archiveId;
  final List<String> archiveIds;
  final String libretroRepo;
  final List<String> extensions;
  final int accentHex;
  final String yearRange;
  final bool isRetroOnly;
  final String capacityNote;
  final String recommendedPerfMode;
  final bool isHeavyPlatform;
  final int minRamGb;
  final bool requiresVulkan;
  final String statusBadge;
  final String coreFile;
  final int minApi;

  const ArcadeConsole({
    required this.id,
    required this.shortName,
    required this.fullName,
    required this.ejsCore,
    required this.archiveId,
    this.archiveIds = const [],
    required this.libretroRepo,
    required this.extensions,
    required this.accentHex,
    required this.yearRange,
    this.isRetroOnly = true,
    this.capacityNote = '',
    this.recommendedPerfMode = 'auto',
    this.isHeavyPlatform = false,
    this.minRamGb = 1,
    this.requiresVulkan = false,
    this.statusBadge = 'Soportada',
    this.coreFile = '',
    this.minApi = 21,
  });

  List<String> get effectiveArchiveIds => archiveIds.isNotEmpty
      ? archiveIds
      : (archiveId.isNotEmpty ? [archiveId] : const <String>[]);
}

class ArcadeGame {
  final String id;
  final String title;
  final String consoleId;
  final String fileName;
  final String archiveId;
  final int sizeBytes;
  final String genre;
  final String year;
  final String region;
  final String description;
  final String boxartUrl;
  final bool isFeatured;
  final bool isNewYearGift;
  final String badge;
  final double rating;
  final int maxPlayers;
  final String multiplayerNote;
  final String sourceUrl;

  const ArcadeGame({
    required this.id,
    required this.title,
    required this.consoleId,
    required this.fileName,
    required this.archiveId,
    required this.sizeBytes,
    this.genre = 'Clásico',
    this.year = '',
    this.region = 'USA',
    this.description = '',
    required this.boxartUrl,
    this.isFeatured = false,
    this.isNewYearGift = false,
    this.badge = '',
    this.rating = 0.0,
    this.maxPlayers = 1,
    this.multiplayerNote = '',
    this.sourceUrl = '',
  });

  bool get isMultiplayer => maxPlayers >= 2;
  bool get isSpanish => region == 'Español';
  bool get isPendingRom => downloadUrl.isEmpty;

  String get playersBadge => maxPlayers >= 2 ? '${maxPlayers}J' : '1J';

  String get playersLabel =>
      maxPlayers >= 2 ? 'Hasta $maxPlayers jugadores' : '1 jugador';

  String get downloadUrl {
    if (sourceUrl.isNotEmpty) return sourceUrl;
    if (archiveId.isEmpty || fileName.isEmpty) return '';
    final encodedPath =
        fileName.split('/').map(Uri.encodeComponent).join('/');
    return 'https://archive.org/download/$archiveId/$encodedPath';
  }

  /// Captura panorámica real del gameplay en Libretro (`Named_Snaps`) con
  /// respaldo automático a la carátula si no aplica.
  String get backdropUrl => boxartUrl.contains('/Named_Boxarts/')
      ? boxartUrl.replaceFirst('/Named_Boxarts/', '/Named_Snaps/')
      : boxartUrl;

  /// Pantalla de título oficial del juego en Libretro (`Named_Titles`).
  String get titleScreenUrl => boxartUrl.contains('/Named_Boxarts/')
      ? boxartUrl.replaceFirst('/Named_Boxarts/', '/Named_Titles/')
      : boxartUrl;

  /// Las cajas de SNES y N64 son apaisadas (4:3); el resto son cuadradas/verticales.
  bool get hasLandscapeBoxart => consoleId == 'snes' || consoleId == 'n64';

  String get sizeLabel {
    if (sizeBytes <= 0) return '';
    if (sizeBytes >= 1024 * 1024) {
      return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(sizeBytes / 1024).round()} KB';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'consoleId': consoleId,
        'fileName': fileName,
        'archiveId': archiveId,
        'sizeBytes': sizeBytes,
        'genre': genre,
        'year': year,
        'region': region,
        'description': description,
        'boxartUrl': boxartUrl,
        'isFeatured': isFeatured,
        'isNewYearGift': isNewYearGift,
        'badge': badge,
        'rating': rating,
        'maxPlayers': maxPlayers,
        'multiplayerNote': multiplayerNote,
        'sourceUrl': sourceUrl,
      };

  factory ArcadeGame.fromJson(Map<String, dynamic> j) {
    final title = (j['title'] ?? '').toString();
    final consoleId = (j['consoleId'] ?? 'snes').toString();
    final genre = (j['genre'] ?? 'Clásico').toString();
    final rawPlayers = (j['maxPlayers'] as num?)?.toInt();
    final maxPlayers = (rawPlayers != null && rawPlayers >= 1)
        ? rawPlayers.clamp(1, 4)
        : ArcadeCatalogService.inferMaxPlayers(consoleId, title, genre);
    final rawNote = (j['multiplayerNote'] ?? '').toString().trim();
    final multiplayerNote = rawNote.isNotEmpty
        ? rawNote
        : ArcadeCatalogService.inferMultiplayerNote(
            consoleId,
            title,
            maxPlayers,
            genre,
          );
    return ArcadeGame(
      id: (j['id'] ?? '').toString(),
      title: title,
      consoleId: consoleId,
      fileName: (j['fileName'] ?? '').toString(),
      archiveId: (j['archiveId'] ?? '').toString(),
      sizeBytes: (j['sizeBytes'] as num?)?.toInt() ?? 0,
      genre: genre,
      year: (j['year'] ?? '').toString(),
      region: (j['region'] ?? 'USA').toString(),
      description: (j['description'] ?? '').toString(),
      boxartUrl: (j['boxartUrl'] ?? '').toString(),
      isFeatured: j['isFeatured'] == true,
      isNewYearGift: j['isNewYearGift'] == true,
      badge: (j['badge'] ?? '').toString(),
      rating: (j['rating'] as num?)?.toDouble() ?? 0.0,
      maxPlayers: maxPlayers,
      multiplayerNote: multiplayerNote,
      sourceUrl: (j['sourceUrl'] ?? '').toString(),
    );
  }
}

class ArcadeDownloadState {
  final double progress;
  final int receivedBytes;
  final int totalBytes;
  final bool isDownloading;
  final String? error;

  const ArcadeDownloadState({
    this.progress = 0,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.isDownloading = false,
    this.error,
  });
}

List<ArcadeGame> _decodeCachedCatalogJson(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! List || decoded.isEmpty) return const [];
  return decoded
      .whereType<Map>()
      .map((m) => ArcadeGame.fromJson(Map<String, dynamic>.from(m)))
      .toList();
}

/// Servicio maestro de Inutix Arcade:
/// - 8 consolas clásicas verificadas (incl. PlayStation 1) con >20,000 ROMs reales en Archive.org
/// - Carátulas oficiales HD vía Libretro Thumbnails
/// - Descarga directa de ROMs con progreso en tiempo real y juego 100% offline
/// - Historial de «Seguir jugando» y almacenamiento persistente de Save States
class ArcadeCatalogService extends ChangeNotifier {
  ArcadeCatalogService._();
  static final ArcadeCatalogService instance = ArcadeCatalogService._();

  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
  static const String _kRecentKey = 'inutix_arcade_recent_v1';
  static const String _kDownloadedMetaKey = 'inutix_arcade_downloaded_meta_v1';
  static const String _kFavoritesKey = 'inutix_arcade_favorites_v1';

  /// Consolas que soportan 2–4 jugadores reales en el emulador (sobremesa / arcade).
  /// Las portátiles (PSP, NDS, GBA, GBC, GB) son de 1 jugador local.
  static bool consoleSupportsMultiplayer(String consoleId) {
    switch (consoleId.toLowerCase().trim()) {
      case 'wii':
      case 'gc':
      case 'dc':
      case 'saturn':
      case 'xbox':
      case 'xbox360':
      case 'wiiu':
      case 'ps2':
      case 'arcade':
      case 'ps1':
      case 'n64':
      case 'snes':
      case 'md':
      case 'nes':
        return true;
      default:
        return false;
    }
  }

  static String consoleCoreName(String consoleId) {
    switch (consoleId.toLowerCase().trim()) {
      case 'wii':
      case 'gc':
        return 'Dolphin';
      case '3ds':
        return 'Citra GLES';
      case 'dc':
        return 'Flycast HLE';
      case 'saturn':
        return 'YabaSanshiro HLE';
      case 'ps2':
        return 'PCSX2 (LRPS2)';
      case 'psp':
        return 'PPSSPP 2× HD';
      case 'arcade':
        return 'FinalBurn Neo';
      case 'ps1':
        return 'PCSX-ReARMed 2× HD';
      case 'n64':
        return 'ParaLLEl N64';
      case 'snes':
        return 'Snes9x';
      case 'nds':
        return 'melonDS Táctil';
      case 'gba':
        return 'mGBA';
      case 'md':
        return 'Genesis Plus GX';
      case 'nes':
        return 'FCEUmm';
      case 'gbc':
      case 'gb':
        return 'Gambatte';
      case 'xbox':
        return 'xemu (Vulkan)';
      case 'xbox360':
        return 'Xendroid+ (Vulkan · Turnip)';
      case 'xbox_one':
        return 'Sin core estable';
      case 'wiiu':
        return 'Cemu (Vulkan)';
      case 'switch':
        return 'Motor Switch Vulkan';
      default:
        return 'Libretro';
    }
  }

  /// Sagas icónicas curadas para descubrimiento editorial (estilo Daijisho / Game Pass).
  static const List<({String id, String label, int colorHex, List<String> keywords})> sagas = [
    (id: 'mario', label: 'Mario', colorHex: 0xFFEF4444, keywords: ['mario', 'yoshi', 'luigi', 'wario']),
    (id: 'pokemon', label: 'Pokémon', colorHex: 0xFFFACC15, keywords: ['pokemon', 'pokémon']),
    (id: 'kof', label: 'King of Fighters', colorHex: 0xFFF97316, keywords: ['king of fighters', 'kof', 'fatal fury', 'garou']),
    (id: 'mslug', label: 'Metal Slug', colorHex: 0xFF22C55E, keywords: ['metal slug']),
    (id: 'dbz', label: 'Dragon Ball', colorHex: 0xFFFB923C, keywords: ['dragon ball', 'dragonball', 'dbz', 'tenkaichi', 'budokai']),
    (id: 'sf', label: 'Street Fighter', colorHex: 0xFF3B82F6, keywords: ['street fighter', 'marvel vs', 'capcom', 'darkstalkers']),
    (id: 'zelda', label: 'Zelda', colorHex: 0xFF10B981, keywords: ['zelda']),
    (id: 'crash', label: 'Crash', colorHex: 0xFFEA580C, keywords: ['crash bandicoot', 'crash team', 'crash bash', 'crash nitro']),
    (id: 'sonic', label: 'Sonic', colorHex: 0xFF2563EB, keywords: ['sonic']),
    (id: 'megaman', label: 'Mega Man', colorHex: 0xFF0EA5E9, keywords: ['mega man', 'megaman', 'rockman']),
    (id: 'ff', label: 'Final Fantasy', colorHex: 0xFF8B5CF6, keywords: ['final fantasy', 'chrono', 'dragon quest', 'kingdom hearts']),
    (id: 're', label: 'Survival Horror', colorHex: 0xFFDC2626, keywords: ['resident evil', 'silent hill', 'dino crisis', 'castlevania', 'parasite eve']),
  ];

  static String? inferSagaId(String title) {
    final l = title.toLowerCase();
    for (final s in sagas) {
      for (final kw in s.keywords) {
        if (l.contains(kw)) return s.id;
      }
    }
    return null;
  }

  /// 16 partes públicas verificadas (HTTP 206) de PS2 Redump USA CHD (697 CHD).
  /// Excluye las 12 partes bloqueadas (401/403): A, D, M, N, O, R, S, T, U, V, W, Y.
  static const List<String> ps2PublicArchiveIds = [
    'ps2-redump-usa-chd-part-g_202207',
    'ps2-redump-usa-chd-part-B',
    'ps2-redump-usa-chd-part-C',
    'ps2-redump-usa-chd-part-E',
    'ps2-redump-usa-chd-part-F',
    'ps2-redump-usa-chd-part-H',
    'ps2-redump-usa-chd-part-I',
    'ps2-redump-usa-chd-part-J',
    'ps2-redump-usa-chd-part-K',
    'ps2-redump-usa-chd-part-L',
    'ps2-redump-usa-chd-part-P',
    'ps2-redump-usa-chd-part-Q',
    'ps2-redump-usa-chd-part-X',
    'ps2-redump-usa-chd-part-Z',
    'ps2-redump-usa-chd-part-0',
    'ps2-redump-usa-chd-part-0_202607',
  ];

  /// 3 colecciones públicas verificadas (HTTP 206) de Wii U eShop WUA (2,919 WUA).
  static const List<String> wiiuPublicArchiveIds = [
    'eshop_wua_archive_1',
    'eshop_wua_archive_2',
    'eshop_wua_archive_3',
  ];

  /// 12 colecciones públicas verificadas (HTTP 206) de Xbox clásico (1,458+ títulos únicos).
  static const List<String> xboxPublicArchiveIds = [
    'XBOX-parte1-Arquivista',
    'XBOX-parte2-Arquivista',
    'XBOX-parte3-Arquivista',
    'XBOX-parte4-Arquivista',
    'XBOX-parte5-Arquivista',
    'XBOX-parte6-Arquivista',
    '007-from-russia-with-love-usa',
    'list-of-xbox-original-games-xiso.iso-format',
    'xbox-xiso-from-redump',
    'microsoft_xbox_o_part1',
    'massive-xbox-usa-rom-set-xemu-ready',
    'xbox_essentials',
  ];

  /// 7 colecciones públicas verificadas (HTTP 206) de Xbox 360 (403+ títulos únicos ISO/XBLA + colección b3tin).
  static const List<String> xbox360PublicArchiveIds = [
    'CentralArquivista-XBOX360-part1',
    'CentralArquivista-XBOX360-part2',
    'CentralArquivista-XBOX360-part3',
    'CentralArquivista-XBOX360-part4',
    'xenia-xbla',
    'XBOX-360-ISO',
    'xbox360-b3tin.cju-collection',
  ];

  /// 3 colecciones públicas verificadas (HTTP 206) de Nintendo Switch (complementadas con clásicos verificados).
  static const List<String> switchPublicArchiveIds = [
    'romset-backup-switch',
    'nspgames',
    'am-2-r-1.5.5-0111110233330000',
  ];

  /// Límite máximo de tamaño de archivo aceptado por consola al parsear índices.
  static int maxAllowedBytesForConsole(String consoleId) {
    switch (consoleId.toLowerCase().trim()) {
      case 'ps2':
        return 5 * 1024 * 1024 * 1024;
      case 'wiiu':
        return 6 * 1024 * 1024 * 1024;
      case 'xbox':
        return 8 * 1024 * 1024 * 1024;
      case 'xbox360':
        return 12 * 1024 * 1024 * 1024;
      case 'switch':
        return 24 * 1024 * 1024 * 1024;
      case 'psp':
        return 2048 * 1024 * 1024;
      default:
        return 256 * 1024 * 1024;
    }
  }

  static const List<ArcadeConsole> consoles = [
    ArcadeConsole(
      id: 'wii',
      shortName: 'Wii',
      fullName: 'Nintendo Wii',
      ejsCore: 'dolphin',
      archiveId: 'my-wii-gamecube-rvz-rom-collection',
      archiveIds: ['my-wii-gamecube-rvz-rom-collection'],
      libretroRepo: 'Nintendo_-_Wii',
      extensions: ['.rvz', '.wbfs', '.iso', '.ciso', '.gcm'],
      accentHex: 0xFF06B6D4,
      yearRange: '2006–2017',
      isRetroOnly: true,
      capacityNote: 'Wii: hasta 4 jugadores (Dolphin), ROM ~650 MB–4.5 GB',
      recommendedPerfMode: 'auto',
      minRamGb: 4,
      coreFile: 'libretro_dolphin.so',
      statusBadge: 'Soportada',
    ),
    ArcadeConsole(
      id: 'gc',
      shortName: 'GameCube',
      fullName: 'Nintendo GameCube',
      ejsCore: 'dolphin',
      archiveId: 'gamecubecollectionbyblopez',
      archiveIds: ['gamecubecollectionbyblopez'],
      libretroRepo: 'Nintendo_-_GameCube',
      extensions: ['.iso', '.rvz', '.ciso', '.gcm', '.zip'],
      accentHex: 0xFF6366F1,
      yearRange: '2001–2007',
      isRetroOnly: true,
      capacityNote: 'GameCube: hasta 4 jugadores (Dolphin), ROM ~1.3 GB',
      recommendedPerfMode: 'auto',
      minRamGb: 3,
      coreFile: 'libretro_dolphin.so',
      statusBadge: 'Soportada',
    ),
    ArcadeConsole(
      id: '3ds',
      shortName: '3DS',
      fullName: 'Nintendo 3DS',
      ejsCore: 'citra',
      archiveId: '3ds-decrypted-roms321com',
      archiveIds: ['3ds-decrypted-roms321com'],
      libretroRepo: 'Nintendo_-_Nintendo_3DS',
      extensions: ['.3ds', '.cci', '.cxi', '.zip'],
      accentHex: 0xFFEF4444,
      yearRange: '2011–2020',
      isRetroOnly: true,
      capacityNote: '3DS: 1 jugador táctil (Citra GLES), ROM ~250 MB–1.5 GB',
      recommendedPerfMode: 'auto',
      minRamGb: 4,
      coreFile: 'libretro_citra.so',
      statusBadge: 'Soportada',
    ),
    ArcadeConsole(
      id: 'dc',
      shortName: 'Dreamcast',
      fullName: 'Sega Dreamcast',
      ejsCore: 'flycast',
      archiveId: 'sega-dreamcast-redump-collection',
      archiveIds: ['sega-dreamcast-redump-collection'],
      libretroRepo: 'Sega_-_Dreamcast',
      extensions: ['.chd', '.cdi', '.gdi', '.zip'],
      accentHex: 0xFFF97316,
      yearRange: '1998–2001',
      isRetroOnly: true,
      capacityNote: 'Dreamcast: hasta 4 jugadores (Flycast HLE), ROM ~100–900 MB',
      recommendedPerfMode: 'auto',
      minRamGb: 2,
      coreFile: 'libretro_flycast.so',
      statusBadge: 'Soportada',
    ),
    ArcadeConsole(
      id: 'saturn',
      shortName: 'Saturn',
      fullName: 'Sega Saturn',
      ejsCore: 'yabasanshiro',
      archiveId: 'sega-saturn-redump-collection',
      archiveIds: ['sega-saturn-redump-collection'],
      libretroRepo: 'Sega_-_Saturn',
      extensions: ['.chd', '.cue', '.iso', '.zip'],
      accentHex: 0xFF8B5CF6,
      yearRange: '1994–2000',
      isRetroOnly: true,
      capacityNote: 'Saturn: hasta 2 jugadores (YabaSanshiro HLE), ROM ~150–450 MB',
      recommendedPerfMode: 'auto',
      minRamGb: 2,
      coreFile: 'libretro_yabasanshiro.so',
      statusBadge: 'Soportada',
    ),
    ArcadeConsole(
      id: 'psp',
      shortName: 'PSP',
      fullName: 'PlayStation Portable',
      ejsCore: 'psp',
      archiveId: 'psp-colleccion-n',
      archiveIds: ['psp-colleccion-n'],
      libretroRepo: 'Sony_-_PlayStation_Portable',
      extensions: ['.chd', '.cso', '.iso', '.pbp'],
      accentHex: 0xFF38BDF8,
      yearRange: '2004–2014',
      isRetroOnly: true,
      capacityNote: 'PSP: 1 jugador, ROM ~300 MB–1.5 GB',
      recommendedPerfMode: 'auto',
    ),
    ArcadeConsole(
      id: 'ps2',
      shortName: 'PS2',
      fullName: 'PlayStation 2',
      ejsCore: 'ps2',
      archiveId: 'ps2-redump-usa-chd-part-g_202207',
      archiveIds: ps2PublicArchiveIds,
      libretroRepo: 'Sony_-_PlayStation_2',
      extensions: ['.chd', '.iso', '.cso', '.gz'],
      accentHex: 0xFF3B82F6,
      yearRange: '2000–2013',
      isRetroOnly: true,
      capacityNote: 'PS2: hasta 2 jugadores, ROM ~2.5 GB',
      recommendedPerfMode: 'auto',
    ),
    ArcadeConsole(
      id: 'arcade',
      shortName: 'Maquinitas',
      fullName: 'Arcade (Neo Geo / Capcom)',
      ejsCore: 'fbneo',
      archiveId: 'fbneo-parent',
      archiveIds: ['fbneo-parent'],
      libretroRepo: 'FBNeo_-_Arcade_Games',
      extensions: ['.zip'],
      accentHex: 0xFFF97316,
      yearRange: '1986–2004',
      isRetroOnly: true,
      capacityNote: 'Arcade: hasta 4 jugadores, ROM ~1–80 MB',
      recommendedPerfMode: 'quality',
    ),
    ArcadeConsole(
      id: 'ps1',
      shortName: 'PS1',
      fullName: 'PlayStation 1',
      ejsCore: 'psx',
      archiveId: 'psxgames',
      archiveIds: ['psxgames'],
      libretroRepo: 'Sony_-_PlayStation',
      extensions: ['.chd', '.pbp', '.bin', '.iso', '.zip'],
      accentHex: 0xFF0EA5E9,
      yearRange: '1994–2006',
      isRetroOnly: true,
      capacityNote: 'PS1: hasta 4 jugadores (Multitap), ROM ~100–650 MB',
      recommendedPerfMode: 'auto',
    ),
    ArcadeConsole(
      id: 'snes',
      shortName: 'SNES',
      fullName: 'Super Nintendo',
      ejsCore: 'snes',
      archiveId: 'No-Intro_Super_Nintendo_SNES',
      archiveIds: ['No-Intro_Super_Nintendo_SNES'],
      libretroRepo: 'Nintendo_-_Super_Nintendo_Entertainment_System',
      extensions: ['.zip', '.sfc', '.smc'],
      accentHex: 0xFF7C5CFF,
      yearRange: '1990–1999',
      isRetroOnly: true,
      capacityNote: 'SNES: hasta 4 jugadores, ROM ~0.3–4 MB',
      recommendedPerfMode: 'quality',
    ),
    ArcadeConsole(
      id: 'n64',
      shortName: 'N64',
      fullName: 'Nintendo 64',
      ejsCore: 'n64',
      archiveId: 'N64ROMsPACK',
      archiveIds: ['N64ROMsPACK'],
      libretroRepo: 'Nintendo_-_Nintendo_64',
      extensions: ['.z64', '.n64', '.v64', '.zip'],
      accentHex: 0xFF10B981,
      yearRange: '1996–2002',
      isRetroOnly: true,
      capacityNote: 'N64: hasta 4 jugadores, ROM ~8–64 MB',
      recommendedPerfMode: 'auto',
    ),
    ArcadeConsole(
      id: 'nds',
      shortName: 'NDS',
      fullName: 'Nintendo DS',
      ejsCore: 'nds',
      archiveId: 'retrocollection-1g1r-nintendo-nds-games-2',
      archiveIds: ['retrocollection-1g1r-nintendo-nds-games-2'],
      libretroRepo: 'Nintendo_-_Nintendo_DS',
      extensions: ['.nds', '.zip'],
      accentHex: 0xFFEC4899,
      yearRange: '2004–2013',
      isRetroOnly: true,
      capacityNote: 'NDS: 1 jugador táctil, ROM ~16–256 MB',
      recommendedPerfMode: 'auto',
    ),
    ArcadeConsole(
      id: 'gba',
      shortName: 'GBA',
      fullName: 'Game Boy Advance',
      ejsCore: 'gba',
      archiveId: 'ef_gba_no-intro_2024-02-21',
      archiveIds: ['ef_gba_no-intro_2024-02-21'],
      libretroRepo: 'Nintendo_-_Game_Boy_Advance',
      extensions: ['.zip', '.gba'],
      accentHex: 0xFF4F46E5,
      yearRange: '2001–2008',
      isRetroOnly: true,
      capacityNote: 'GBA: 1 jugador, ROM ~2–16 MB',
      recommendedPerfMode: 'quality',
    ),
    ArcadeConsole(
      id: 'nes',
      shortName: 'NES',
      fullName: 'Nintendo NES',
      ejsCore: 'nes',
      archiveId: 'No-Intro_NES',
      archiveIds: ['No-Intro_NES'],
      libretroRepo: 'Nintendo_-_Nintendo_Entertainment_System',
      extensions: ['.zip', '.nes'],
      accentHex: 0xFFEF4444,
      yearRange: '1983–1995',
      isRetroOnly: true,
      capacityNote: 'NES: hasta 2 jugadores, ROM ~32–512 KB',
      recommendedPerfMode: 'quality',
    ),
    ArcadeConsole(
      id: 'md',
      shortName: 'Genesis',
      fullName: 'Sega Genesis',
      ejsCore: 'segaMD',
      archiveId: 'sega-genesis-mega-drive-usa',
      archiveIds: ['sega-genesis-mega-drive-usa'],
      libretroRepo: 'Sega_-_Mega_Drive_-_Genesis',
      extensions: ['.md', '.gen', '.bin', '.zip'],
      accentHex: 0xFF2563EB,
      yearRange: '1988–1997',
      isRetroOnly: true,
      capacityNote: 'Genesis: hasta 2 jugadores, ROM ~0.5–4 MB',
      recommendedPerfMode: 'quality',
    ),
    ArcadeConsole(
      id: 'gbc',
      shortName: 'GBC',
      fullName: 'Game Boy Color',
      // EmulatorJS 4.2.3 mapea 'gb' → núcleo 'gambatte' (soporta GB y GBC).
      // Usar 'gbc' provocaría 404 en cores/gbc-wasm.data al iniciar offline.
      ejsCore: 'gb',
      archiveId: 'game-boy-and-game-boy-color-complete-collection',
      archiveIds: ['game-boy-and-game-boy-color-complete-collection'],
      libretroRepo: 'Nintendo_-_Game_Boy_Color',
      extensions: ['.gbc', '.zip'],
      accentHex: 0xFFF59E0B,
      yearRange: '1998–2003',
      isRetroOnly: true,
      capacityNote: 'GBC: 1 jugador, ROM ~0.5–4 MB',
      recommendedPerfMode: 'quality',
    ),
    ArcadeConsole(
      id: 'gb',
      shortName: 'GB',
      fullName: 'Game Boy',
      ejsCore: 'gb',
      archiveId: 'CentralArquivista-GameBoy',
      archiveIds: ['CentralArquivista-GameBoy'],
      libretroRepo: 'Nintendo_-_Game_Boy',
      extensions: ['.gb', '.zip'],
      accentHex: 0xFF64748B,
      yearRange: '1989–2000',
      isRetroOnly: true,
      capacityNote: 'GB: 1 jugador, ROM ~64 KB–2 MB',
      recommendedPerfMode: 'quality',
    ),
  ];

  /// Consolas Vulkan nativas integradas (xemu / xenia_edge / Cemu / Switch Vulkan)
  /// mostradas **solo en teléfono Android** (nunca en TV / TV Box).
  /// `xbox_one` permanece oculta (`isConsoleVisible == false`) al no existir emulador real.
  static const List<ArcadeConsole> heavyConsoles = [
    ArcadeConsole(
      id: 'xbox',
      shortName: 'Xbox',
      fullName: 'Xbox clásico',
      ejsCore: 'xemu',
      archiveId: 'XBOX-parte1-Arquivista',
      archiveIds: xboxPublicArchiveIds,
      libretroRepo: 'Microsoft_-_Xbox',
      extensions: ['.xiso', '.iso', '.7z', '.zip'],
      accentHex: 0xFF107C10,
      yearRange: '2001–2009',
      isRetroOnly: false,
      isHeavyPlatform: true,
      minRamGb: 8,
      requiresVulkan: true,
      minApi: 29,
      statusBadge: 'Vulkan · 8 GB',
      coreFile: 'libhakuxcore.so',
      capacityNote:
          'Xbox clásico: motor nativo hakuX Vulkan + Mesa Turnip (sin BIOS), ROM ~1–4 GB',
      recommendedPerfMode: 'auto',
    ),
    ArcadeConsole(
      id: 'xbox360',
      shortName: 'Xbox 360',
      fullName: 'Xbox 360',
      ejsCore: 'xenia_edge',
      archiveId: 'CentralArquivista-XBOX360-part1',
      archiveIds: xbox360PublicArchiveIds,
      libretroRepo: 'Microsoft_-_Xbox_360',
      extensions: ['.iso', '.xex', '.god', '.7z', '.zip'],
      accentHex: 0xFF22C55E,
      yearRange: '2005–2016',
      isRetroOnly: false,
      isHeavyPlatform: true,
      minRamGb: 8,
      requiresVulkan: true,
      minApi: 28,
      statusBadge: 'Vulkan · 8 GB',
      coreFile: 'libe.so',
      capacityNote:
          'Xbox 360: hasta 4 jugadores (Xendroid+ Vulkan · Turnip), ROM ~3.5–10 GB',
      recommendedPerfMode: 'performance',
    ),
    ArcadeConsole(
      id: 'xbox_one',
      shortName: 'Xbox One',
      fullName: 'Xbox One',
      ejsCore: '',
      archiveId: '',
      archiveIds: [],
      libretroRepo: '',
      extensions: [],
      accentHex: 0xFF16A34A,
      yearRange: '2013–2020',
      isRetroOnly: false,
      isHeavyPlatform: true,
      minRamGb: 12,
      requiresVulkan: true,
      minApi: 29,
      statusBadge: 'Sin emulador',
      coreFile: '',
      capacityNote:
          'Sin core libretro arm64 ni emulador móvil/PC jugable — oculta en UI por honestidad técnica',
      recommendedPerfMode: 'performance',
    ),
    ArcadeConsole(
      id: 'wiiu',
      shortName: 'Wii U',
      fullName: 'Nintendo Wii U',
      ejsCore: 'cemu',
      archiveId: 'eshop_wua_archive_1',
      archiveIds: wiiuPublicArchiveIds,
      libretroRepo: 'Nintendo_-_Wii_U',
      extensions: ['.wua', '.wud', '.wux', '.zip', '.7z'],
      accentHex: 0xFF0EA5E9,
      yearRange: '2012–2017',
      isRetroOnly: false,
      isHeavyPlatform: true,
      minRamGb: 8,
      requiresVulkan: true,
      minApi: 28,
      statusBadge: 'Vulkan · 8 GB',
      coreFile: 'libretro_cemu.so',
      capacityNote:
          'Wii U: hasta 4 jugadores (Cemu Vulkan), ROM ~1.1–4.5 GB (.wua listo)',
      recommendedPerfMode: 'performance',
    ),
    ArcadeConsole(
      id: 'switch',
      shortName: 'Switch',
      fullName: 'Nintendo Switch',
      ejsCore: '',
      archiveId: 'romset-backup-switch',
      archiveIds: switchPublicArchiveIds,
      libretroRepo: '',
      extensions: ['.nsp', '.xci', '.nsz', '.nro'],
      accentHex: 0xFFEF4444,
      yearRange: '2017–2026',
      isRetroOnly: false,
      isHeavyPlatform: true,
      minRamGb: 8,
      requiresVulkan: true,
      minApi: 29,
      statusBadge: 'Vulkan · 8 GB',
      coreFile: 'libyuzu-android.so',
      capacityNote:
          'Switch: motor nativo Vulkan integrado (8 GB RAM recomendados)',
      recommendedPerfMode: 'performance',
    ),
  ];

  /// Todas las consolas (13 retro + 5 pesadas de teléfono Android).
  static List<ArcadeConsole> get allConsoles => [...consoles, ...heavyConsoles];

  /// Consolas visibles según hardware real detectado (`TV` vs `Android teléfono`).
  /// En TV oculta automáticamente las consolas 3D/pesadas dejando las 7 2D;
  /// en teléfono filtra por ABI si [abiSupportedConsoleIds] se provee.
  static List<ArcadeConsole> consolesForDevice(
    ArcadeDeviceKind kind, {
    Set<String>? installedConsoleIds,
    bool tvLightMode = kTvLight,
    Set<String>? abiSupportedConsoleIds,
  }) =>
      allConsoles
          .where((c) => kind.isConsoleVisible(
                c.id,
                installedConsoleIds: installedConsoleIds,
                tvLightMode: tvLightMode,
                abiSupportedConsoleIds: abiSupportedConsoleIds,
              ))
          .toList();

  static ArcadeConsole consoleById(String id) {
    final key = id.toLowerCase().trim();
    for (final c in consoles) {
      if (c.id == key) return c;
    }
    for (final c in heavyConsoles) {
      if (c.id == key) return c;
    }
    return consoles.first;
  }

  /// Construye la URL oficial de carátula HD en Libretro Thumbnails.
  static String buildLibretroBoxartUrl(String libretroRepo, String rawName) {
    var base = rawName.replaceAll(
      RegExp(
          r'\.(zip|7z|sfc|smc|gba|gbc|gb|nes|z64|n64|v64|md|gen|bin|chd|pbp|iso|xiso|xex|god|3ds|cci|cxi|cdi|gdi|rvz|wbfs|ciso|gcm|wua|wud|wux|nsp|xci|nsz)$',
          caseSensitive: false),
      '',
    );
    // Normaliza convenciones de GoodTools (N64ROMsPACK) a No-Intro.
    base = base
        .replaceAll(RegExp(r'\s*\[[^\]]+\]'), '')
        .replaceAll(RegExp(r'\(V\d+\.\d+\)', caseSensitive: false), '')
        .replaceAll('(U)', '(USA)')
        .replaceAll('(E)', '(Europe)')
        .replaceAll('(J)', '(Japan)')
        .replaceAll('(W)', '(World)')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    // Libretro reemplaza caracteres especiales por '_'.
    final sanitized = base.replaceAll(RegExp(r'[&*/:`<>?\\|"]'), '_');
    return 'https://raw.githubusercontent.com/libretro-thumbnails/'
        '$libretroRepo/master/Named_Boxarts/${Uri.encodeComponent(sanitized)}.png';
  }

  /// Limpia un nombre No-Intro/GoodTools para mostrarlo impecable en la UI.
  static String cleanDisplayTitle(String rawFileName) {
    final baseName =
        rawFileName.contains('/') ? rawFileName.split('/').last : rawFileName;
    var s = baseName.replaceAll(
      RegExp(
          r'\.(zip|7z|sfc|smc|gba|gbc|gb|nes|z64|n64|v64|md|gen|bin|chd|nds|3ds|cci|cxi|cdi|gdi|iso|xiso|xex|god|cso|pbp|cue|img|rvz|wbfs|ciso|gcm|wua|wud|wux|nsp|xci|nsz)$',
          caseSensitive: false),
      '',
    );
    s = s
        .replaceAll(RegExp(r'\s*\([^)]*\)'), '')
        .replaceAll(RegExp(r'\s*\[[^\]]*\]'), '')
        .replaceAll('_', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    // "Legend of Zelda, The - A Link to the Past" -> "The Legend of Zelda - A Link to the Past"
    final theMatch = RegExp(r'^([^,-]+),\s*The\b(.*)$').firstMatch(s);
    if (theMatch != null) {
      s = 'The ${theMatch.group(1)!.trim()}${theMatch.group(2) ?? ''}';
    }
    return s;
  }

  static final RegExp _spanishMultiLangRe = RegExp(
    r'\([^)]*(?:\bEs\b|\bSpa\b|\bSpanish\b|\bEspanol\b|\bEspañol\b)[^)]*\)',
    caseSensitive: false,
  );

  static final RegExp _spanishTagRe = RegExp(
    r'\((?:spain|spanish|español|espanol|es|mexico|latino|t[-+]spa[^)]*)\)|\[t[-+]spa[^\]]*\]',
    caseSensitive: false,
  );

  /// Detecta si el archivo ROM está en Español (edición España, Multi-idioma con `Es` o traducción `T+Spa`/`T-Spa`).
  static bool isSpanishRomName(String rawFileName) {
    if (_spanishTagRe.hasMatch(rawFileName)) return true;
    return _spanishMultiLangRe.hasMatch(rawFileName);
  }

  static String extractRegion(String rawFileName) {
    if (isSpanishRomName(rawFileName)) return 'Español';
    final lower = rawFileName.toLowerCase();
    if (lower.contains('(world)') || lower.contains('(w)')) return 'Mundo';
    if (lower.contains('(usa, europe)') || lower.contains('(usa)')) return 'USA';
    if (lower.contains('(u)')) return 'USA';
    if (lower.contains('(europe)') || lower.contains('(e)')) return 'Europa';
    if (lower.contains('(japan)') || lower.contains('(j)')) return 'Japón';
    return 'Global';
  }

  /// Clásicos legendarios pre-verificados en Archive.org para carga en 0 ms.
  static final List<ArcadeGame> featuredClassics = _buildFeaturedClassics();

  /// Catálogo de consolas pesadas (solo visible en Android teléfono).
  /// - URLs de Archive.org verificadas con HTTP HEAD 200.
  /// - Los títulos sin ROM pública verificada llevan `sourceUrl: ''` y badge `'ROM pendiente'`.
  static final List<ArcadeGame> heavyClassics = _buildHeavyClassics();

  /// Clásicos visibles según hardware real (`TV` vs `Android teléfono`).
  /// Cuando [installedConsoleIds] no es nulo, solo incluye juegos de consolas
  /// cuyo core esté instalado (base incluida o descargado).
  static List<ArcadeGame> catalogClassicsForDevice(
    ArcadeDeviceKind kind, {
    Set<String>? installedConsoleIds,
    bool tvLightMode = kTvLight,
    Set<String>? abiSupportedConsoleIds,
  }) =>
      [
        ...featuredClassics,
        ...heavyClassics,
      ]
          .where((g) => kind.isConsoleVisible(
                g.consoleId,
                installedConsoleIds: installedConsoleIds,
                tvLightMode: tvLightMode,
                abiSupportedConsoleIds: abiSupportedConsoleIds,
              ))
          .toList();

  static List<ArcadeGame> _buildHeavyClassics() => const [
        // ── Xbox clásico (xemu libretro arm64 · 7 ROMs HEAD 200 + 7 boxarts 200) ──
        ArcadeGame(
          id: 'xbox_halo2',
          title: 'Halo 2',
          consoleId: 'xbox',
          archiveId: 'xbox_essentials',
          fileName: 'Halo 2.iso',
          sourceUrl:
              'https://archive.org/download/xbox_essentials/Halo%202.iso',
          sizeBytes: 4721000000,
          genre: 'Acción',
          year: '2004',
          region: 'Español',
          description:
              'El icónico shooter de ciencia ficción de Master Chief en su batalla por defender la Tierra.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox/master/Named_Boxarts/Halo%202%20(Spain%2C%20Mexico)%20(En%2CJa%2CFr%2CDe%2CEs%2CIt%2CZh%2CKo).png',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 4,
          multiplayerNote: 'Multijugador',
        ),
        ArcadeGame(
          id: 'xbox_halo_ce',
          title: 'Halo: Combat Evolved',
          consoleId: 'xbox',
          archiveId: 'halo-combat-evolved-usa-rev-2.xiso',
          fileName: 'Halo - Combat Evolved (USA) (Rev 1).xiso.iso',
          sourceUrl:
              'https://archive.org/download/halo-combat-evolved-usa-rev-2.xiso/Halo%20-%20Combat%20Evolved%20%28USA%29%20%28Rev%201%29.xiso.iso',
          sizeBytes: 3546677248,
          genre: 'Acción',
          year: '2001',
          region: 'USA',
          description:
              'El debut de Master Chief en formato XISO nativo listo para xemu (8 GB RAM, API 29).',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox/master/Named_Boxarts/Halo%20-%20Combat%20Evolved%20(USA).png',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 4,
          multiplayerNote: 'Solo teléfono · XISO listo para xemu',
        ),
        ArcadeGame(
          id: 'xbox_jsrf',
          title: 'Jet Set Radio Future',
          consoleId: 'xbox',
          archiveId: 'jsrf-xbox-',
          fileName: 'Jet Set Radio Future (USA).iso',
          sourceUrl:
              'https://archive.org/download/jsrf-xbox-/Jet%20Set%20Radio%20Future%20%28USA%29.iso',
          sizeBytes: 2502426624,
          genre: 'Acción',
          year: '2002',
          region: 'USA',
          description:
              'Clásico exclusivo cel-shaded de SEGA para Xbox original (XISO + XBE, 8 GB RAM, API 29).',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox/master/Named_Boxarts/JSRF%20-%20Jet%20Set%20Radio%20Future%20(USA).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.8,
          maxPlayers: 4,
          multiplayerNote: 'Solo teléfono · Core xemu (API 29)',
        ),
        ArcadeGame(
          id: 'xbox_burnout3',
          title: 'Burnout 3: Takedown',
          consoleId: 'xbox',
          archiveId: 'XBOX-parte1-Arquivista',
          fileName: 'Burnout 3 - Takedown (EU).iso',
          sourceUrl:
              'https://archive.org/download/XBOX-parte1-Arquivista/Burnout%203%20-%20Takedown%20%28EU%29.iso',
          sizeBytes: 2842689536,
          genre: 'Carreras',
          year: '2004',
          region: 'Español',
          description:
              'Velocidad arcade extrema y choques espectaculares en los circuitos urbanos más intensos.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox/master/Named_Boxarts/Burnout%203%20-%20Takedown%20(USA).png',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 2,
          multiplayerNote: 'Multijugador',
        ),
        ArcadeGame(
          id: 'xbox_conker',
          title: 'Conker: Live & Reloaded',
          consoleId: 'xbox',
          archiveId: 'conker-live-and-reloaded_202108',
          fileName: 'Conker Live and Reloaded.iso',
          sourceUrl:
              'https://archive.org/download/conker-live-and-reloaded_202108/Conker%20Live%20and%20Reloaded.iso',
          sizeBytes: 4692725760,
          genre: 'Plataformas',
          year: '2005',
          region: 'Español',
          description:
              'Remake irreverente de Rare para Xbox clásico en ISO lista para xemu (8 GB RAM, API 29).',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox/master/Named_Boxarts/Conker%20-%20Live%20_%20Reloaded%20(USA)%20(En%2CJa%2CFr%2CDe%2CEs%2CIt).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.7,
          maxPlayers: 4,
          multiplayerNote: 'Solo teléfono · Core xemu (API 29)',
        ),
        ArcadeGame(
          id: 'xbox_ninja_gaiden_black',
          title: 'Ninja Gaiden Black',
          consoleId: 'xbox',
          archiveId: 'ninja-gaiden-black',
          fileName: 'Ninja Gaiden Black.iso',
          sourceUrl:
              'https://archive.org/download/ninja-gaiden-black/Ninja%20Gaiden%20Black.iso',
          sizeBytes: 6337134592,
          genre: 'Acción',
          year: '2005',
          region: 'USA',
          description:
              'La edición definitiva de Team Ninja en Xbox original. Requiere 8 GB RAM, API 29 y core xemu.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox/master/Named_Boxarts/Ninja%20Gaiden%20Black%20(USA)%20(En%2CJa).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 1,
          multiplayerNote: 'Solo teléfono · Core xemu (API 29)',
        ),
        ArcadeGame(
          id: 'xbox_panzer_orta',
          title: 'Panzer Dragoon Orta',
          consoleId: 'xbox',
          archiveId: 'panzer-dragoon-orta-eu-jp-us-2002-rail-shooter-iso-xbox',
          fileName:
              'Panzer Dragoon Orta (EU) (2002) (Rail Shooter) (ISO) (Xbox).zip',
          sourceUrl:
              'https://archive.org/download/panzer-dragoon-orta-eu-jp-us-2002-rail-shooter-iso-xbox/Panzer%20Dragoon%20Orta%20%28EU%29%20%282002%29%20%28Rail%20Shooter%29%20%28ISO%29%20%28Xbox%29.zip',
          sizeBytes: 2286636440,
          genre: 'Acción',
          year: '2002',
          region: 'Europa',
          description:
              'Rail shooter clásico exclusivo de SEGA en Xbox original. Requiere 8 GB RAM, API 29 y xemu.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox/master/Named_Boxarts/Panzer%20Dragoon%20Orta%20(USA).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.8,
          maxPlayers: 1,
          multiplayerNote: 'Solo teléfono · Core xemu (API 29)',
        ),
        // ── Xbox 360 (xenia_edge libretro arm64 · 8 ROMs HEAD 200 · 4 boxarts en Libretro) ──
        ArcadeGame(
          id: 'xbox360_gta4',
          title: 'Grand Theft Auto IV',
          consoleId: 'xbox360',
          archiveId: '20261108_20261108_1938',
          fileName: 'Grand Theft Auto 4.zip',
          sourceUrl:
              'https://archive.org/download/20261108_20261108_1938/Grand%20Theft%20Auto%204.zip',
          sizeBytes: 10470075579,
          genre: 'Acción',
          year: '2008',
          region: 'USA',
          description:
              'Aventura de mundo abierto en Liberty City siguiendo la historia de Niko Bellic.',
          boxartUrl:
              'https://cdn.cloudflare.steamstatic.com/steam/apps/12210/library_600x900.jpg',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 1,
          multiplayerNote: '1 jugador',
        ),
        ArcadeGame(
          id: 'xbox360_halo3_odst',
          title: 'Halo 3: ODST',
          consoleId: 'xbox360',
          archiveId: 'halo3odst.7z',
          fileName: 'halo 3 odst.7z',
          sourceUrl:
              'https://archive.org/download/halo3odst.7z/halo%203%20odst.7z',
          sizeBytes: 3685826577,
          genre: 'Acción',
          year: '2009',
          region: 'USA',
          description:
              'Campaña táctica de ciencia ficción en Nueva Mombasa con escuadrones ODST.',
          boxartUrl:
              'https://cdn.cloudflare.steamstatic.com/steam/apps/976730/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.8,
          maxPlayers: 4,
          multiplayerNote: 'Cooperativo',
        ),
        ArcadeGame(
          id: 'xbox360_bayonetta',
          title: 'Bayonetta',
          consoleId: 'xbox360',
          archiveId: 'CentralArquivista-XBOX360-part2',
          fileName: 'Bayonetta (US - EU).iso',
          sourceUrl:
              'https://archive.org/download/CentralArquivista-XBOX360-part2/Bayonetta%20%28US%20-%20EU%29.iso',
          sizeBytes: 7838318592,
          genre: 'Acción',
          year: '2010',
          region: 'USA',
          description:
              'Acción frenética hack and slash de PlatinumGames con combos acrobáticos y Tiempo Brujo.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox_360/master/Named_Boxarts/Bayonetta%20(USA).png',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 1,
          multiplayerNote: '1 jugador',
        ),
        ArcadeGame(
          id: 'xbox360_catherine',
          title: 'Catherine',
          consoleId: 'xbox360',
          archiveId: 'catherine_202205',
          fileName: 'Catherine.iso',
          sourceUrl:
              'https://archive.org/download/catherine_202205/Catherine.iso',
          sizeBytes: 5616439296,
          genre: 'Puzzle',
          year: '2011',
          region: 'USA',
          description:
              'Puzzle narrativo de Atlus para Xbox 360. Requiere 8 GB RAM, solo Vulkan y xenia_edge.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox_360/master/Named_Boxarts/Catherine%20(USA).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.7,
          maxPlayers: 2,
          multiplayerNote: 'Solo teléfono · Core xenia_edge (Vulkan)',
        ),
        ArcadeGame(
          id: 'xbox360_portal2',
          title: 'Portal 2',
          consoleId: 'xbox360',
          archiveId: 'portal-2_202205',
          fileName: 'Portal 2.iso',
          sourceUrl:
              'https://archive.org/download/portal-2_202205/Portal%202.iso',
          sizeBytes: 4952748032,
          genre: 'Puzzle',
          year: '2011',
          region: 'USA',
          description:
              'Aventura de física y cooperativo de Valve en Xbox 360. Requiere 8 GB RAM, solo Vulkan y xenia_edge.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox_360/master/Named_Boxarts/Portal%202%20(USA).png',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 2,
          multiplayerNote: 'Solo teléfono · Core xenia_edge (Vulkan)',
        ),
        ArcadeGame(
          id: 'xbox360_lollipop_chainsaw',
          title: 'Lollipop Chainsaw',
          consoleId: 'xbox360',
          archiveId: 'lollipop-chainsaw',
          fileName: 'Lollipop Chainsaw.iso',
          sourceUrl:
              'https://archive.org/download/lollipop-chainsaw/Lollipop%20Chainsaw.iso',
          sizeBytes: 5478051840,
          genre: 'Acción',
          year: '2012',
          region: 'USA',
          description:
              'Acción arcade de Grasshopper Manufacture en Xbox 360. Requiere 8 GB RAM, solo Vulkan y xenia_edge.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Microsoft_-_Xbox_360/master/Named_Boxarts/Lollipop%20Chainsaw%20(Japan).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Solo teléfono · Core xenia_edge (Vulkan)',
        ),
        ArcadeGame(
          id: 'xbox360_gears2',
          title: 'Gears of War 2',
          consoleId: 'xbox360',
          archiveId: 'gears-of-war-2_202311',
          fileName: 'Gears of War 2.iso',
          sourceUrl:
              'https://archive.org/download/gears-of-war-2_202311/Gears%20of%20War%202.iso',
          sizeBytes: 7835492352,
          genre: 'Acción',
          year: '2008',
          region: 'USA',
          description:
              'Shooter táctico en tercera persona con intensa campaña cooperativa contra la Horda Locust.',
          boxartUrl:
              'https://cdn.cloudflare.steamstatic.com/steam/apps/1097840/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.8,
          maxPlayers: 2,
          multiplayerNote: 'Cooperativo',
        ),
        ArcadeGame(
          id: 'xbox360_dead_rising2',
          title: 'Dead Rising 2',
          consoleId: 'xbox360',
          archiveId: 'DEADRISING2XBOX360GODFORMAT',
          fileName: 'Dead Rising 2 (NTSC).zip',
          sourceUrl:
              'https://archive.org/download/DEADRISING2XBOX360GODFORMAT/Dead%20Rising%202%20%28NTSC%29.zip',
          sizeBytes: 6117370676,
          genre: 'Acción',
          year: '2010',
          region: 'USA',
          description:
              'Supervivencia contra hordas de zombis en Fortune City con cientos de armas combinables.',
          boxartUrl:
              'https://cdn.cloudflare.steamstatic.com/steam/apps/45740/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.6,
          maxPlayers: 2,
          multiplayerNote: 'Cooperativo',
        ),
        // ── Xbox One (sin core libretro ni emulador móvil real) ──
        ArcadeGame(
          id: 'xbox_one_pending',
          title: 'Xbox One (sin core)',
          consoleId: 'xbox_one',
          archiveId: '',
          fileName: '',
          sourceUrl: '',
          sizeBytes: 0,
          genre: 'Clásico',
          year: '2013',
          region: 'Global',
          description:
              'Plataforma listada por transparencia: sin core libretro arm64 (xenia_one/xbone/xwine1 404) ni repo de carátulas (404).',
          boxartUrl: '',
          badge: 'ROM pendiente',
          rating: 0.0,
          maxPlayers: 1,
          multiplayerNote: 'Sin core estable',
        ),
        // ── Nintendo Wii U (cemu libretro arm64 · 8 ROMs HEAD 200 + 8 boxarts 200) ──
        ArcadeGame(
          id: 'wiiu_sm3dw',
          title: 'Super Mario 3D World',
          consoleId: 'wiiu',
          archiveId: 'eshop_wua_archive_3',
          fileName: 'SUPER MARIO 3D WORLD[0005000010145C00][USA][v1].wua',
          sourceUrl:
              'https://archive.org/download/eshop_wua_archive_3/SUPER%20MARIO%203D%20WORLD%5B0005000010145C00%5D%5BUSA%5D%5Bv1%5D.wua',
          sizeBytes: 1490026496,
          genre: 'Plataformas',
          year: '2013',
          region: 'USA',
          description:
              'Aventura de plataformas cooperativa para hasta 4 jugadores con Mario, Luigi, Peach y Toad.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Wii_U/master/Named_Boxarts/Super%20Mario%203D%20World%20(USA)%20(En%2CFr%2CEs).png',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 4,
          multiplayerNote: 'Cooperativo',
        ),
        ArcadeGame(
          id: 'wiiu_wind_waker_hd',
          title: 'The Legend of Zelda: The Wind Waker HD',
          consoleId: 'wiiu',
          archiveId: 'the-wind-waker-hd-us',
          fileName: 'The Wind Waker HD (US).wua',
          sourceUrl:
              'https://archive.org/download/the-wind-waker-hd-us/The%20Wind%20Waker%20HD%20%28US%29.wua',
          sizeBytes: 1489625503,
          genre: 'Aventura / RPG',
          year: '2013',
          region: 'USA',
          description:
              'Navega el Gran Mar con Link en la remasterización en alta definición del clásico de Zelda.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Wii_U/master/Named_Boxarts/Legend%20of%20Zelda%2C%20The%20-%20The%20Wind%20Waker%20HD%20(USA%2C%20Asia)%20(En%2CFr%2CEs).png',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 1,
          multiplayerNote: '1 jugador',
        ),
        ArcadeGame(
          id: 'wiiu_mk8',
          title: 'Mario Kart 8',
          consoleId: 'wiiu',
          archiveId: 'eshop_wua_archive_2',
          fileName: 'MARIO KART 8[000500001010EC00][USA][v81].wua',
          sourceUrl:
              'https://archive.org/download/eshop_wua_archive_2/MARIO%20KART%208%5B000500001010EC00%5D%5BUSA%5D%5Bv81%5D.wua',
          sizeBytes: 4666050434,
          genre: 'Carreras',
          year: '2014',
          region: 'USA',
          description:
              'Carreras antigravedad en circuitos espectaculares con todos los personajes clásicos de Nintendo.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Wii_U/master/Named_Boxarts/Mario%20Kart%208%20(USA)%20(En%2CFr%2CEs).png',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 4,
          multiplayerNote: 'Multijugador',
        ),
        ArcadeGame(
          id: 'wiiu_twilight_princess_hd',
          title: 'The Legend of Zelda: Twilight Princess HD',
          consoleId: 'wiiu',
          archiveId: 'eshop_wua_archive_3',
          fileName: 'THE LEGEND OF ZELDA Twilight Princess HD[000500001019E500][USA][v81].wua',
          sourceUrl:
              'https://archive.org/download/eshop_wua_archive_3/THE%20LEGEND%20OF%20ZELDA%20Twilight%20Princess%20HD%5B000500001019E500%5D%5BUSA%5D%5Bv81%5D.wua',
          sizeBytes: 4545576960,
          genre: 'Aventura / RPG',
          year: '2016',
          region: 'USA',
          description:
              'Remasterización HD de la épica aventura oscura de Hyrule y el Reino del Crepúsculo.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Wii_U/master/Named_Boxarts/Legend%20of%20Zelda%2C%20The%20-%20Twilight%20Princess%20HD%20(USA)%20(En%2CFr%2CEs)%20(Rev%202).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.8,
          maxPlayers: 1,
          multiplayerNote: '1 jugador',
        ),
        ArcadeGame(
          id: 'wiiu_dkc_tf',
          title: 'Donkey Kong Country: Tropical Freeze',
          consoleId: 'wiiu',
          archiveId: 'eshop_wua_archive_1',
          fileName: 'Donkey Kong Country Tropical Freeze[0005000010137F00][USA][v17].wua',
          sourceUrl:
              'https://archive.org/download/eshop_wua_archive_1/Donkey%20Kong%20Country%20Tropical%20Freeze%5B0005000010137F00%5D%5BUSA%5D%5Bv17%5D.wua',
          sizeBytes: 9942600000,
          genre: 'Plataformas',
          year: '2014',
          region: 'USA',
          description:
              'Plataformas de precisión de Retro Studios con niveles helados, jefes épicos y modo cooperativo.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Wii_U/master/Named_Boxarts/Donkey%20Kong%20Country%20-%20Tropical%20Freeze%20(USA)%20(En%2CFr%2CEs).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.8,
          maxPlayers: 2,
          multiplayerNote: 'Cooperativo',
        ),
        ArcadeGame(
          id: 'wiiu_splatoon',
          title: 'Splatoon',
          consoleId: 'wiiu',
          archiveId: 'eshop_wua_archive_3',
          fileName: 'Splatoon[0005000010176900][USA][v288].wua',
          sourceUrl:
              'https://archive.org/download/eshop_wua_archive_3/Splatoon%5B0005000010176900%5D%5BUSA%5D%5Bv288%5D.wua',
          sizeBytes: 2157969408,
          genre: 'Acción',
          year: '2015',
          region: 'USA',
          description:
              'El shooter de tinta original de Nintendo con campaña para un jugador y batallas territoriales.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Wii_U/master/Named_Boxarts/Splatoon%20(USA)%20(En%2CFr%2CEs).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.7,
          maxPlayers: 2,
          multiplayerNote: 'Versus',
        ),
        ArcadeGame(
          id: 'wiiu_pikmin3',
          title: 'Pikmin 3',
          consoleId: 'wiiu',
          archiveId: 'eshop_wua_archive_2',
          fileName: 'PIKMIN 3[000500001012BD00][USA][v96].wua',
          sourceUrl:
              'https://archive.org/download/eshop_wua_archive_2/PIKMIN%203%5B000500001012BD00%5D%5BUSA%5D%5Bv96%5D.wua',
          sizeBytes: 4491051008,
          genre: 'Estrategia',
          year: '2013',
          region: 'USA',
          description:
              'Estrategia y exploración en el planeta PNF-404 liderando escuadrones de Pikmin.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Wii_U/master/Named_Boxarts/Pikmin%203%20(USA).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.7,
          maxPlayers: 2,
          multiplayerNote: 'Cooperativo',
        ),
        ArcadeGame(
          id: 'wiiu_captain_toad',
          title: 'Captain Toad: Treasure Tracker',
          consoleId: 'wiiu',
          archiveId: 'captain-toad-treasure-tracker-us',
          fileName: 'Captain Toad Treasure Tracker (US).wua',
          sourceUrl:
              'https://archive.org/download/captain-toad-treasure-tracker-us/Captain%20Toad%20Treasure%20Tracker%20%28US%29.wua',
          sizeBytes: 1138807061,
          genre: 'Puzzle',
          year: '2014',
          region: 'USA',
          description:
              'Dioramas de ingenio y exploración repletos de secretos junto al Capitán Toad.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Wii_U/master/Named_Boxarts/Captain%20Toad%20-%20Treasure%20Tracker%20(USA)%20(En%2CFr%2CEs).png',
          badge: 'Vulkan · 8 GB',
          rating: 4.7,
          maxPlayers: 1,
          multiplayerNote: '1 jugador',
        ),
        // ── Nintendo Switch (motor nativo Vulkan integrado en Android arm64) ──
        ArcadeGame(
          id: 'switch_cuphead',
          title: 'Cuphead',
          consoleId: 'switch',
          archiveId: 'cuphead-0100-a-5-c-00-d-162000v-0-switch-xci.com',
          fileName: 'Cuphead [0100A5C00D162000][v0] Switch-xci.com.nsp',
          sourceUrl:
              'https://archive.org/download/cuphead-0100-a-5-c-00-d-162000v-0-switch-xci.com/Cuphead%20%5B0100A5C00D162000%5D%5Bv0%5D%20Switch-xci.com.nsp',
          sizeBytes: 3481747904,
          genre: 'Plataformas',
          year: '2019',
          region: 'Global',
          description:
              'Acción y plataformas estilo animación clásica de los años 30 con jefes memorables.',
          boxartUrl:
              'https://cdn.cloudflare.steamstatic.com/steam/apps/268910/library_600x900.jpg',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.8,
          maxPlayers: 2,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_dark_souls_remastered',
          title: 'Dark Souls: Remastered',
          consoleId: 'switch',
          archiveId: 'dark-soulstm-remastered-01004-ab-00-a-260000v-0-nka-nc-nt',
          fileName: 'DARK SOULS™_ REMASTERED [01004AB00A260000][v0] [NKA][NC][NT].xci',
          sourceUrl:
              'https://archive.org/download/dark-soulstm-remastered-01004-ab-00-a-260000v-0-nka-nc-nt/DARK%20SOULS%E2%84%A2_%20REMASTERED%20%5B01004AB00A260000%5D%5Bv0%5D%20%5BNKA%5D%5BNC%5D%5BNT%5D.xci',
          sizeBytes: 7985954816,
          genre: 'Aventura / RPG',
          year: '2018',
          region: 'Global',
          description:
              'Regresa a Lordran en la edición remasterizada del legendario RPG de acción.',
          boxartUrl:
              'https://cdn.cloudflare.steamstatic.com/steam/apps/570940/library_600x900.jpg',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_sports',
          title: 'Nintendo Switch Sports',
          consoleId: 'switch',
          archiveId: 'nintendo-switch-sports-xci-v1.4.0',
          fileName: 'NSS [0100D2F00D5C0000] [v524288] (1G+1U).xci',
          sourceUrl:
              'https://archive.org/download/nintendo-switch-sports-xci-v1.4.0/NSS%20%5B0100D2F00D5C0000%5D%20%5Bv524288%5D%20%281G%2B1U%29.xci',
          sizeBytes: 3232768000,
          genre: 'Deportes',
          year: '2022',
          region: 'Global',
          description:
              'Compite en fútbol, bolos, tenis, voleibol, bádminton y chambara con hasta 4 jugadores.',
          boxartUrl: 'https://art.gametdb.com/switch/coverHQ/US/AS8SA.jpg',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.6,
          maxPlayers: 4,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_grandia_hd',
          title: 'Grandia HD Collection',
          consoleId: 'switch',
          archiveId: 'copy-of-grandia-hd-collection-0100-e-0600-bbc-8000v-0-switch-bounty',
          fileName: 'Copy of GRANDIA HD Collection [0100E0600BBC8000][v0][SwitchBounty].nsp',
          sourceUrl:
              'https://archive.org/download/copy-of-grandia-hd-collection-0100-e-0600-bbc-8000v-0-switch-bounty/Copy%20of%20GRANDIA%20HD%20Collection%20%5B0100E0600BBC8000%5D%5Bv0%5D%5BSwitchBounty%5D.nsp',
          sizeBytes: 8390242191,
          genre: 'RPG',
          year: '2019',
          region: 'Global',
          description:
              'Incluye Grandia y Grandia II remasterizados en alta definición.',
          boxartUrl:
              'https://cdn.cloudflare.steamstatic.com/steam/apps/1034860/library_600x900.jpg',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.6,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_castlevania_sotn',
          title: 'Castlevania: Symphony of the Night',
          consoleId: 'switch',
          archiveId: 'castlevania-symphony-of-the-night-0153950537-f-7-e-000v-0',
          fileName: 'Castlevania Symphony Of The Night [0153950537F7E000][v0].nsp',
          sourceUrl:
              'https://archive.org/download/castlevania-symphony-of-the-night-0153950537-f-7-e-000v-0/Castlevania%20Symphony%20Of%20The%20Night%20%5B0153950537F7E000%5D%5Bv0%5D.nsp',
          sizeBytes: 610892528,
          genre: 'Acción',
          year: '2024',
          region: 'Global',
          description:
              'El clásico inmortal de Alucard en el castillo de Drácula.',
          boxartUrl:
              'https://raw.githubusercontent.com/libretro-thumbnails/Sony_-_PlayStation/master/Named_Boxarts/Castlevania%20-%20Symphony%20of%20the%20Night%20(USA).png',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_warioware_move_it',
          title: 'WarioWare: Move It!',
          consoleId: 'switch',
          archiveId: 'JoOdoru',
          fileName: 'warioware-move-it-[010045b018ec2000][v0].nsp',
          sourceUrl:
              'https://archive.org/download/JoOdoru/warioware-move-it-%5B010045b018ec2000%5D%5Bv0%5D.nsp',
          sizeBytes: 1403913040,
          genre: 'Party',
          year: '2023',
          region: 'Global',
          description:
              'Más de 200 microjuegos frenéticos de Wario para jugar solo o con amigos.',
          boxartUrl: 'https://art.gametdb.com/switch/coverHQ/US/A9QEA.jpg',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.6,
          maxPlayers: 4,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_guilty_gear',
          title: 'Guilty Gear',
          consoleId: 'switch',
          archiveId: 'guilty-gear-010045-b-00-c-702000v-0-switch-xci.com',
          fileName: 'GUILTY GEAR [010045B00C702000][v0] Switch-xci.com.nsp',
          sourceUrl:
              'https://archive.org/download/guilty-gear-010045-b-00-c-702000v-0-switch-xci.com/GUILTY%20GEAR%20%5B010045B00C702000%5D%5Bv0%5D%20Switch-xci.com.nsp',
          sizeBytes: 434854303,
          genre: 'Peleas',
          year: '2019',
          region: 'Global',
          description:
              'El juego de lucha 2D original de Arc System Works con combos frenéticos y rock pesado.',
          boxartUrl:
              'https://cdn.cloudflare.steamstatic.com/steam/apps/1059980/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 2,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_picross_s_genesis',
          title: 'Picross S Genesis and Master System Edition',
          consoleId: 'switch',
          archiveId: 'nspgames',
          fileName: 'Picross S Genesis and Master System Edition [010089701567A000][v0].nsp',
          sourceUrl:
              'https://archive.org/download/nspgames/Picross%20S%20Genesis%20and%20Master%20System%20Edition%20%5B010089701567A000%5D%5Bv0%5D.nsp',
          sizeBytes: 179760464,
          genre: 'Puzzle',
          year: '2021',
          region: 'Global',
          description:
              'Cientos de puzles Picross inspirados en los clásicos de SEGA Genesis y Master System.',
          boxartUrl: 'https://art.gametdb.com/switch/coverHQ/US/A3T8A.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_rec_room',
          title: 'Rec Room',
          consoleId: 'switch',
          archiveId: 'RecRoom-NS1-Base',
          fileName: 'Rec Room [010044901F00E000][v0][Base].nsp',
          sourceUrl:
              'https://archive.org/download/RecRoom-NS1-Base/Rec%20Room%20%5B010044901F00E000%5D%5Bv0%5D%5BBase%5D.nsp',
          sizeBytes: 2511470977,
          genre: 'Acción',
          year: '2024',
          region: 'Global',
          description:
              'Minijuegos sociales y mundos creativos para jugar con amigos.',
          boxartUrl:
              'https://cdn.cloudflare.steamstatic.com/steam/apps/471710/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_botw',
          title: 'The Legend of Zelda: Breath of the Wild',
          consoleId: 'switch',
          archiveId: '',
          fileName: '',
          sourceUrl: '',
          sizeBytes: 0,
          genre: 'Aventura / RPG',
          year: '2017',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (soporta controles táctiles y mando BT/USB).',
          boxartUrl: 'https://art.gametdb.com/switch/coverHQ/US/AAAAA.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.9,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_mk8d',
          title: 'Mario Kart 8 Deluxe',
          consoleId: 'switch',
          archiveId: '',
          fileName: '',
          sourceUrl: '',
          sizeBytes: 0,
          genre: 'Carreras',
          year: '2017',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (soporta controles táctiles y mando BT/USB).',
          boxartUrl: 'https://art.gametdb.com/switch/coverHQ/US/AABPA.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.8,
          maxPlayers: 4,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_lego_worlds',
          title: 'LEGO Worlds',
          consoleId: 'switch',
          archiveId: 'lego-worlds-0100838002-aea-000-usv-0',
          fileName: 'LEGO Worlds[0100838002AEA000][US][v0].nsp',
          sourceUrl:
              'https://archive.org/download/lego-worlds-0100838002-aea-000-usv-0/LEGO%20Worlds%5B0100838002AEA000%5D%5BUS%5D%5Bv0%5D.nsp',
          sizeBytes: 2217408353,
          genre: 'Aventura',
          year: '2017',
          region: 'USA',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: 'https://cdn.cloudflare.steamstatic.com/steam/apps/332310/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 2,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_torchlight_ii',
          title: 'Torchlight II',
          consoleId: 'switch',
          archiveId: 'torchlight-ii-nsp-pt-br',
          fileName: 'Torchlight II [010090400D366000][v0].nsp',
          sourceUrl:
              'https://archive.org/download/torchlight-ii-nsp-pt-br/Torchlight%20II%20%5B010090400D366000%5D%5Bv0%5D.nsp',
          sizeBytes: 1734968074,
          genre: 'RPG',
          year: '2019',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: 'https://cdn.cloudflare.steamstatic.com/steam/apps/200710/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_unrailed',
          title: 'Unrailed!',
          consoleId: 'switch',
          archiveId: 'unrailed-010042-c-011476000v-0-base',
          fileName: 'Unrailed [010042C011476000][v0][Base].nsp',
          sourceUrl:
              'https://archive.org/download/unrailed-010042-c-011476000v-0-base/Unrailed%20%5B010042C011476000%5D%5Bv0%5D%5BBase%5D.nsp',
          sizeBytes: 539183376,
          genre: 'Party',
          year: '2020',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: 'https://cdn.cloudflare.steamstatic.com/steam/apps/1016920/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 4,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_cave_story_plus',
          title: 'Cave Story+',
          consoleId: 'switch',
          archiveId: 'cave-story-nsp',
          fileName: 'Cave Story+ [0100a55003b5c000] [v0] [EU].nsp',
          sourceUrl:
              'https://archive.org/download/cave-story-nsp/Cave%20Story%2B%20%5B0100a55003b5c000%5D%20%5Bv0%5D%20%5BEU%5D.nsp',
          sizeBytes: 141412609,
          genre: 'Plataformas',
          year: '2017',
          region: 'Europa',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: 'https://cdn.cloudflare.steamstatic.com/steam/apps/200900/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 2,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_cave_story_santa',
          title: 'Cave Story\'s Secret Santa',
          consoleId: 'switch',
          archiveId: 'cavestorysecretsantaswitch',
          fileName: 'Cave Story\'s Secret Santa v0 (0100310017088000) (BASE).nsp',
          sourceUrl:
              'https://archive.org/download/cavestorysecretsantaswitch/Cave%20Story%27s%20Secret%20Santa%20v0%20%280100310017088000%29%20%28BASE%29.nsp',
          sizeBytes: 109088000,
          genre: 'Plataformas',
          year: '2021',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_arcaea',
          title: 'Arcaea',
          consoleId: 'switch',
          archiveId: 'arcaea-nsp',
          fileName: 'Arcaea [0100E680149DC000][v0].nsp',
          sourceUrl:
              'https://archive.org/download/arcaea-nsp/Arcaea%20%5B0100E680149DC000%5D%5Bv0%5D.nsp',
          sizeBytes: 882871620,
          genre: 'Ritmo',
          year: '2021',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 2,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_girls_und_panzer',
          title: 'Girls und Panzer: Dream Tank Match DX',
          consoleId: 'switch',
          archiveId: 'girls-und-panzer-dream-tank-match-dx-01006-dd-00-cc-96800v-0',
          fileName: 'GIRLS und PANZER Dream Tank Match DX [01006DD00CC96800][v0].nsp',
          sourceUrl:
              'https://archive.org/download/girls-und-panzer-dream-tank-match-dx-01006-dd-00-cc-96800v-0/GIRLS%20und%20PANZER%20Dream%20Tank%20Match%20DX%20%5B01006DD00CC96800%5D%5Bv0%5D.nsp',
          sizeBytes: 6698508538,
          genre: 'Acción',
          year: '2019',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_last_hope',
          title: 'The Last Hope: Dead Zone Survival',
          consoleId: 'switch',
          archiveId: 'the-last-hope-dead-zone-survival-010088801-bdbc-000v-0-eu',
          fileName: 'The Last Hope - Dead Zone Survival [010088801BDBC000][v0][EU].nsp',
          sourceUrl:
              'https://archive.org/download/the-last-hope-dead-zone-survival-010088801-bdbc-000v-0-eu/The%20Last%20Hope%20-%20Dead%20Zone%20Survival%20%5B010088801BDBC000%5D%5Bv0%5D%5BEU%5D.nsp',
          sizeBytes: 2481444688,
          genre: 'Acción',
          year: '2023',
          region: 'Europa',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_am2r_1_5_5',
          title: 'AM2R 1.5.5',
          consoleId: 'switch',
          archiveId: 'am-2-r-1.5.5-0111110233330000',
          fileName: 'AM2R 1.5.5 [0111110233330000].nsp',
          sourceUrl:
              'https://archive.org/download/am-2-r-1.5.5-0111110233330000/AM2R%201.5.5%20%5B0111110233330000%5D.nsp',
          sizeBytes: 231770840,
          genre: 'Acción',
          year: '2020',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_mina_the_hollower',
          title: 'Mina the Hollower',
          consoleId: 'switch',
          archiveId: 'romset-backup-switch',
          fileName: 'Mina the Hollower [0100DCD01F306000][v0].nsp',
          sourceUrl:
              'https://archive.org/download/romset-backup-switch/Mina%20the%20Hollower%20%5B0100DCD01F306000%5D%5Bv0%5D.nsp',
          sizeBytes: 875425557,
          genre: 'Acción',
          year: '2025',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: 'https://cdn.cloudflare.steamstatic.com/steam/apps/1875580/library_600x900.jpg',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_quake',
          title: 'Quake',
          consoleId: 'switch',
          archiveId: 'romset-backup-switch',
          fileName: 'QUAKE.xci',
          sourceUrl:
              'https://archive.org/download/romset-backup-switch/QUAKE.xci',
          sizeBytes: 1314963456,
          genre: 'Acción',
          year: '2021',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 4,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_super_kirby_clash',
          title: 'Super Kirby Clash',
          consoleId: 'switch',
          archiveId: 'romset-backup-switch',
          fileName: 'Super Kirby Clash.nsp',
          sourceUrl:
              'https://archive.org/download/romset-backup-switch/Super%20Kirby%20Clash.nsp',
          sizeBytes: 1153649488,
          genre: 'Acción',
          year: '2019',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 4,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_jay_and_silent_bob',
          title: 'Jay and Silent Bob: Chronic Blunt Punch',
          consoleId: 'switch',
          archiveId: 'romset-backup-switch',
          fileName: 'Jay and Silent Bob Chronic Blunt Punch.nsp',
          sourceUrl:
              'https://archive.org/download/romset-backup-switch/Jay%20and%20Silent%20Bob%20Chronic%20Blunt%20Punch.nsp',
          sizeBytes: 525845269,
          genre: 'Acción',
          year: '2025',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 2,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_dead_by_daylight',
          title: 'Dead by Daylight',
          consoleId: 'switch',
          archiveId: 'friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000',
          fileName: 'Dead by Daylight [01004C400CF96000][v0].xci',
          sourceUrl:
              'https://archive.org/download/friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000/Dead%20by%20Daylight%20%5B01004C400CF96000%5D%5Bv0%5D.xci',
          sizeBytes: 6395860992,
          genre: 'Acción',
          year: '2019',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_pokemon_brilliant_diamond',
          title: 'Pokémon Brilliant Diamond',
          consoleId: 'switch',
          archiveId: 'friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000',
          fileName: 'Pok__mon Brilliant Diamond [0100000011D90000][v0].xci',
          sourceUrl:
              'https://archive.org/download/friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000/Pok__mon%20Brilliant%20Diamond%20%5B0100000011D90000%5D%5Bv0%5D.xci',
          sizeBytes: 4997734912,
          genre: 'RPG',
          year: '2021',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_civilization_vi',
          title: 'Sid Meier\'s Civilization VI',
          consoleId: 'switch',
          archiveId: 'friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000',
          fileName: 'Sid Meier\'s Civilization VI [010044500C182000][v0].xci',
          sourceUrl:
              'https://archive.org/download/friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000/Sid%20Meier%27s%20Civilization%20VI%20%5B010044500C182000%5D%5Bv0%5D.xci',
          sizeBytes: 5644508672,
          genre: 'Estrategia',
          year: '2018',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 4,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_sonic_mania',
          title: 'Sonic Mania',
          consoleId: 'switch',
          archiveId: 'friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000',
          fileName: 'Sonic Mania v131072 (01009AA000FAA000).xci',
          sourceUrl:
              'https://archive.org/download/friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000/Sonic%20Mania%20v131072%20%2801009AA000FAA000%29.xci',
          sizeBytes: 786139648,
          genre: 'Plataformas',
          year: '2017',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          isFeatured: true,
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 2,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_friday_the_13th',
          title: 'Friday the 13th: The Game',
          consoleId: 'switch',
          archiveId: 'friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000',
          fileName: 'Friday the 13th_ The Game v0 (010092A00C4B6000).xci',
          sourceUrl:
              'https://archive.org/download/friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000/Friday%20the%2013th_%20The%20Game%20v0%20%28010092A00C4B6000%29.xci',
          sizeBytes: 4185388032,
          genre: 'Acción',
          year: '2019',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_zombie_army_4',
          title: 'Zombie Army 4: Dead War',
          consoleId: 'switch',
          archiveId: 'friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000',
          fileName: 'Zombie Army 4 Dead War [BASE].nsp',
          sourceUrl:
              'https://archive.org/download/friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000/Zombie%20Army%204%20Dead%20War%20%5BBASE%5D.nsp',
          sizeBytes: 6480909697,
          genre: 'Acción',
          year: '2022',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_gi_joe',
          title: 'G.I. Joe: Operation Blackout',
          consoleId: 'switch',
          archiveId: 'friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000',
          fileName: 'G.I. Joe_ Operation Blackout [0100EB10108EA000][v0].xci',
          sourceUrl:
              'https://archive.org/download/friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000/G.I.%20Joe_%20Operation%20Blackout%20%5B0100EB10108EA000%5D%5Bv0%5D.xci',
          sizeBytes: 6455008256,
          genre: 'Acción',
          year: '2020',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 4,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_star_wars_pinball',
          title: 'Star Wars Pinball',
          consoleId: 'switch',
          archiveId: 'friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000',
          fileName: 'Star Wars Pinball [BASE].nsp',
          sourceUrl:
              'https://archive.org/download/friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000/Star%20Wars%20Pinball%20%5BBASE%5D.nsp',
          sizeBytes: 1444367919,
          genre: 'Arcade',
          year: '2019',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_fnaf_help_wanted',
          title: 'Five Nights at Freddy\'s: Help Wanted',
          consoleId: 'switch',
          archiveId: 'friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000',
          fileName: 'Five Nights at Freddy\'s_ Help Wanted [0100F7901118C000][v131072].xci',
          sourceUrl:
              'https://archive.org/download/friday-the-13th-the-game-v-0-010092-a-00-c-4-b-6000/Five%20Nights%20at%20Freddy%27s_%20Help%20Wanted%20%5B0100F7901118C000%5D%5Bv131072%5D.xci',
          sizeBytes: 14623289344,
          genre: 'Acción',
          year: '2020',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 1,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_sega_rally',
          title: 'Sega Rally Championship',
          consoleId: 'switch',
          archiveId: 'sega-rally-championship-saturn',
          fileName: 'Sega Rally Championship_saturn.nsp',
          sourceUrl:
              'https://archive.org/download/sega-rally-championship-saturn/Sega%20Rally%20Championship_saturn.nsp',
          sizeBytes: 514206936,
          genre: 'Carreras',
          year: '2024',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 2,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
        ArcadeGame(
          id: 'switch_contra_legacy',
          title: 'Contra: Legacy of War',
          consoleId: 'switch',
          archiveId: 'contra-legacy-of-war-saturn',
          fileName: 'Contra Legacy of War_saturn.nsp',
          sourceUrl:
              'https://archive.org/download/contra-legacy-of-war-saturn/Contra%20Legacy%20of%20War_saturn.nsp',
          sizeBytes: 484666584,
          genre: 'Acción',
          year: '2024',
          region: 'Global',
          description:
              'Ejecútalo directamente dentro de Inutix TV con el motor nativo Vulkan de Nintendo Switch (controles táctiles Pro y mando BT/USB).',
          boxartUrl: '',
          badge: 'Vulkan · 8 GB',
          rating: 4.5,
          maxPlayers: 2,
          multiplayerNote: 'Motor Vulkan integrado',
        ),
      ];

  static List<ArcadeGame> _buildFeaturedClassics() {
    ArcadeGame g({
      required String id,
      required String title,
      required String consoleId,
      required String fileName,
      required int sizeKb,
      required String genre,
      required String year,
      required String desc,
      String? archiveIdOverride,
      String? boxartOverrideName,
      bool featured = true,
      bool isNewYearGift = false,
      String badge = '',
      double rating = 0.0,
      int? maxPlayers,
      String? multiplayerNote,
    }) {
      final c = consoleById(consoleId);
      final resolvedPlayers =
          maxPlayers ?? inferMaxPlayers(consoleId, title, genre);
      final resolvedNote = multiplayerNote ??
          inferMultiplayerNote(consoleId, title, resolvedPlayers, genre);
      return ArcadeGame(
        id: id,
        title: title,
        consoleId: consoleId,
        fileName: fileName,
        archiveId: archiveIdOverride ?? c.archiveId,
        sizeBytes: sizeKb * 1024,
        genre: genre,
        year: year,
        region: extractRegion(fileName),
        description: desc,
        boxartUrl: buildLibretroBoxartUrl(
          c.libretroRepo,
          boxartOverrideName ?? fileName,
        ),
        isFeatured: featured,
        isNewYearGift: isNewYearGift,
        badge: badge,
        rating: rating,
        maxPlayers: resolvedPlayers,
        multiplayerNote: resolvedNote,
      );
    }

    return [
      // SNES (versiones en Español verificadas en Archive.org)
      g(
        id: 'snes_smw',
        title: 'Super Mario World',
        consoleId: 'snes',
        fileName: 'Super Mario World (U) [T+Spa1.0vDefinitive_Logarithmika Magus].zip',
        archiveIdOverride: 'romhackingespanasnes-spa',
        boxartOverrideName: 'Super Mario World (USA)',
        sizeKb: 360,
        genre: 'Plataformas',
        year: '1990',
        desc: 'La aventura definitiva de Mario y Yoshi en Dinosaur Land con 96 salidas secretas, en español.',
      ),
      g(
        id: 'snes_zelda_alttp',
        title: 'The Legend of Zelda: A Link to the Past',
        consoleId: 'snes',
        fileName: 'Legend of Zelda, The - A Link to the Past (U) [T+Spa1.0_Drapos].zip',
        archiveIdOverride: 'romhackingespanasnes-spa',
        boxartOverrideName: 'Legend of Zelda, The - A Link to the Past (USA)',
        sizeKb: 720,
        genre: 'Aventura / RPG',
        year: '1991',
        desc: 'Explora el Mundo de la Luz y el Mundo Oscuro para rescatar a los siete sabios de Hyrule, en español.',
      ),
      g(
        id: 'snes_dkc',
        title: 'Donkey Kong Country',
        consoleId: 'snes',
        fileName: 'Donkey Kong Country (U) (Rev 2) [T-Spa1.0v_Wave].zip',
        archiveIdOverride: 'romhackingespanasnes-spa',
        boxartOverrideName: 'Donkey Kong Country (USA)',
        sizeKb: 2800,
        genre: 'Plataformas',
        year: '1994',
        desc: 'Donkey y Diddy Kong recorren la jungla para recuperar su tesoro de bananas del Rey K. Rool, en español.',
      ),
      g(
        id: 'snes_chrono',
        title: 'Chrono Trigger',
        consoleId: 'snes',
        fileName: 'Chrono Trigger (USA).zip',
        sizeKb: 3100,
        genre: 'Aventura / RPG',
        year: '1995',
        desc: 'Obra maestra de los viajes en el tiempo creada por el equipo soñado de Square.',
      ),
      g(
        id: 'snes_metroid',
        title: 'Super Metroid',
        consoleId: 'snes',
        fileName: 'Super Metroid (JU) (M2) [T+Spa100_lichoxxx].zip',
        archiveIdOverride: 'romhackingespanasnes-spa',
        boxartOverrideName: 'Super Metroid (Japan, USA) (En,Ja)',
        sizeKb: 2100,
        genre: 'Acción',
        year: '1994',
        desc: 'Samus Aran regresa al planeta Zebes en el clásico que definió el género Metroidvania, en español.',
      ),
      g(
        id: 'snes_mmx',
        title: 'Mega Man X',
        consoleId: 'snes',
        fileName: 'Mega Man X (U) [T-Spa1.2v_Max1323].zip',
        archiveIdOverride: 'romhackingespanasnes-spa',
        boxartOverrideName: 'Mega Man X (USA)',
        sizeKb: 1050,
        genre: 'Acción',
        year: '1993',
        desc: 'Acción futurista rápida con armaduras ocultas y ocho Mavericks por derrotar, en español.',
      ),
      g(
        id: 'snes_smrpg',
        title: 'Super Mario RPG',
        consoleId: 'snes',
        fileName: 'Super Mario RPG - Legend of the Seven Stars (U) [T+Spa1.01_Magno].zip',
        archiveIdOverride: 'romhackingespanasnes-spa',
        boxartOverrideName: 'Super Mario RPG - Legend of the Seven Stars (USA)',
        sizeKb: 2800,
        genre: 'Aventura / RPG',
        year: '1996',
        desc: 'El legendario RPG de Mario desarrollado por Square, completamente traducido al español.',
      ),
      g(
        id: 'snes_smk',
        title: 'Super Mario Kart',
        consoleId: 'snes',
        fileName: 'Super Mario Kart (USA).zip',
        sizeKb: 360,
        genre: 'Carreras',
        year: '1992',
        desc: 'El origen de las carreras de karts con copas clásicas y modo batalla.',
      ),
      g(
        id: 'snes_sf2t',
        title: 'Street Fighter II Turbo',
        consoleId: 'snes',
        fileName: 'Street Fighter II Turbo (USA).zip',
        sizeKb: 2100,
        genre: 'Peleas',
        year: '1993',
        desc: 'Combates arcade icónicos con Ryu, Ken, Chun-Li y los doce guerreros mundiales.',
      ),

      // GBA (ediciones oficiales en Español verificadas en Archive.org)
      g(
        id: 'gba_emerald',
        title: 'Pokémon Edición Esmeralda',
        consoleId: 'gba',
        fileName: 'Pokemon - Edicion Esmeralda (Spain).zip',
        boxartOverrideName: 'Pokemon - Emerald Version (USA, Europe)',
        sizeKb: 6900,
        genre: 'Aventura / RPG',
        year: '2004',
        desc: 'La edición definitiva de la región Hoenn con Rayquaza y el Frente de Batalla, 100% en español.',
      ),
      g(
        id: 'gba_firered',
        title: 'Pokémon Edición Rojo Fuego',
        consoleId: 'gba',
        fileName: 'Pokemon - Edicion Rojo Fuego (Spain).zip',
        boxartOverrideName: 'Pokemon - FireRed Version (USA, Europe)',
        sizeKb: 5300,
        genre: 'Aventura / RPG',
        year: '2004',
        desc: 'Revive la aventura clásica de Kanto con gráficos mejorados y las Islas Sete, 100% en español.',
      ),
      g(
        id: 'gba_metroid_fusion',
        title: 'Metroid Fusion',
        consoleId: 'gba',
        fileName: 'Metroid Fusion (Europe) (En,Fr,De,Es,It).zip',
        boxartOverrideName: 'Metroid Fusion (USA)',
        sizeKb: 4600,
        genre: 'Acción',
        year: '2002',
        desc: 'Sobrevive al parásito X a bordo de la estación espacial BSL, con textos en español.',
      ),
      g(
        id: 'gba_castlevania_aos',
        title: 'Castlevania: Aria of Sorrow',
        consoleId: 'gba',
        fileName: 'Castlevania - Aria of Sorrow (USA).zip',
        sizeKb: 5100,
        genre: 'Aventura / RPG',
        year: '2003',
        desc: 'Absorbe almas de enemigos en el castillo de Drácula en el año 2035.',
      ),
      g(
        id: 'gba_minish',
        title: 'The Legend of Zelda: The Minish Cap',
        consoleId: 'gba',
        fileName: 'Legend of Zelda, The - The Minish Cap (Europe) (En,Fr,De,Es,It).zip',
        boxartOverrideName: 'Legend of Zelda, The - The Minish Cap (USA)',
        sizeKb: 8900,
        genre: 'Aventura / RPG',
        year: '2004',
        desc: 'Encoge al tamaño de los Minish junto a Ezlo para restaurar la Espada Cuádruple, en español.',
      ),
      g(
        id: 'gba_golden_sun',
        title: 'Golden Sun',
        consoleId: 'gba',
        fileName: 'Golden Sun (Spain).zip',
        boxartOverrideName: 'Golden Sun (USA, Europe)',
        sizeKb: 5200,
        genre: 'Aventura / RPG',
        year: '2001',
        desc: 'Uno de los mejores RPG de Game Boy Advance, oficialmente en español.',
      ),
      g(
        id: 'gba_advance_wars',
        title: 'Advance Wars',
        consoleId: 'gba',
        fileName: 'Advance Wars (USA) (Rev 1).zip',
        boxartOverrideName: 'Advance Wars (USA) (Rev 1)',
        sizeKb: 2352,
        genre: 'Puzzle / Estrategia',
        year: '2001',
        desc: 'Táctica por turnos brillante y adictiva en el clásico de estrategia de GBA.',
      ),
      g(
        id: 'gba_mksc',
        title: 'Mario Kart: Super Circuit',
        consoleId: 'gba',
        fileName: 'Mario Kart - Super Circuit (USA).zip',
        sizeKb: 2400,
        genre: 'Carreras',
        year: '2001',
        desc: '40 pistas clásicas y nuevas en el primer Mario Kart portátil.',
      ),
      g(
        id: 'gba_kirby',
        title: 'Kirby: Pesadilla en Dream Land',
        consoleId: 'gba',
        fileName: 'Kirby - Nightmare in Dream Land (Europe) (En,Fr,De,Es,It).zip',
        boxartOverrideName: 'Kirby - Nightmare in Dream Land (USA)',
        sizeKb: 4800,
        genre: 'Plataformas',
        year: '2002',
        desc: 'Colorida aventura de plataformas en español, perfecta también para Perfil Niños.',
      ),

      // N64
      g(
        id: 'n64_sm64',
        title: 'Super Mario 64',
        consoleId: 'n64',
        fileName: 'Super Mario 64 (USA).z64',
        sizeKb: 8192,
        genre: 'Plataformas',
        year: '1996',
        desc: 'Salta dentro de los cuadros del Castillo de Peach en el plataformas 3D que cambió la historia.',
        boxartOverrideName: 'Super Mario 64 (USA)',
      ),
      g(
        id: 'n64_mk64',
        title: 'Mario Kart 64',
        consoleId: 'n64',
        fileName: 'Mario Kart 64 (U) [!].z64',
        sizeKb: 12288,
        genre: 'Carreras',
        year: '1996',
        desc: 'Derrapes, caparazones azules y pistas míticas como Rainbow Road y Toad Turnpike.',
        boxartOverrideName: 'Mario Kart 64 (USA)',
      ),
      g(
        id: 'n64_oot',
        title: 'The Legend of Zelda: Ocarina of Time',
        consoleId: 'n64',
        fileName: 'Legend of Zelda, The - Ocarina of Time (U) (V1.2) [!].z64',
        sizeKb: 32768,
        genre: 'Aventura / RPG',
        year: '1998',
        desc: 'La leyenda épica de Link a través del tiempo para detener a Ganondorf.',
        boxartOverrideName: 'Legend of Zelda, The - Ocarina of Time (USA)',
      ),
      g(
        id: 'n64_smash',
        title: 'Super Smash Bros.',
        consoleId: 'n64',
        fileName: 'Super Smash Bros. (U) [!].z64',
        sizeKb: 16384,
        genre: 'Peleas',
        year: '1999',
        desc: 'El primer gran crossover de peleas con Mario, Link, Pikachu, Samus y Kirby.',
        boxartOverrideName: 'Super Smash Bros. (USA)',
      ),
      g(
        id: 'n64_starfox',
        title: 'Star Fox 64',
        consoleId: 'n64',
        fileName: 'Star Fox 64 (U) [!].z64',
        sizeKb: 12288,
        genre: 'Acción',
        year: '1997',
        desc: 'Combate espacial cinematográfico por el sistema Lylat contra Andross.',
        boxartOverrideName: 'Star Fox 64 (USA)',
      ),
      g(
        id: 'n64_goldeneye',
        title: 'GoldenEye 007',
        consoleId: 'n64',
        fileName: 'GoldenEye 007 (U) [!].z64',
        sizeKb: 12288,
        genre: 'Acción',
        year: '1997',
        desc: 'El legendario shooter de espionaje de James Bond en Nintendo 64.',
        boxartOverrideName: 'GoldenEye 007 (USA)',
      ),

      // NES
      g(
        id: 'nes_smb3',
        title: 'Super Mario Bros. 3',
        consoleId: 'nes',
        fileName: 'Super Mario Bros. 3 (USA).zip',
        sizeKb: 240,
        genre: 'Plataformas',
        year: '1988',
        desc: 'Ocho mundos, el traje Tanooki y uno de los mejores juegos de 8 bits jamás creados.',
      ),
      g(
        id: 'nes_smb1',
        title: 'Super Mario Bros.',
        consoleId: 'nes',
        fileName: 'Super Mario Bros. (World).zip',
        sizeKb: 32,
        genre: 'Plataformas',
        year: '1985',
        desc: 'El clásico universal que inició la era moderna de los videojuegos.',
      ),
      g(
        id: 'nes_zelda',
        title: 'The Legend of Zelda',
        consoleId: 'nes',
        fileName: 'Legend of Zelda, The (USA).zip',
        sizeKb: 82,
        genre: 'Aventura / RPG',
        year: '1986',
        desc: 'Aventura abierta clásica para reunir los fragmentos de la Trifuerza.',
      ),
      g(
        id: 'nes_contra',
        title: 'Contra',
        consoleId: 'nes',
        fileName: 'Contra (USA).zip',
        sizeKb: 95,
        genre: 'Acción',
        year: '1988',
        desc: 'Run & gun frenético de culto con el famoso Código Konami.',
      ),
      g(
        id: 'nes_mm2',
        title: 'Mega Man 2',
        consoleId: 'nes',
        fileName: 'Mega Man 2 (USA).zip',
        sizeKb: 150,
        genre: 'Acción',
        year: '1988',
        desc: 'Banda sonora inolvidable y ocho Robot Masters clásicos del Dr. Wily.',
      ),

      // Sega Genesis / Mega Drive
      g(
        id: 'md_sonic2',
        title: 'Sonic The Hedgehog 2',
        consoleId: 'md',
        fileName: 'Sonic The Hedgehog 2 (World).md',
        sizeKb: 1024,
        genre: 'Plataformas',
        year: '1992',
        desc: 'Velocidad pura con Sonic y Tails en zonas icónicas como Chemical Plant y Emerald Hill.',
      ),
      g(
        id: 'md_sonic1',
        title: 'Sonic The Hedgehog',
        consoleId: 'md',
        fileName: 'Sonic The Hedgehog (USA, Europe).md',
        sizeKb: 512,
        genre: 'Plataformas',
        year: '1991',
        desc: 'El debut original del erizo azul contra el Dr. Robotnik en Green Hill Zone.',
      ),
      g(
        id: 'md_sor2',
        title: 'Streets of Rage 2',
        consoleId: 'md',
        fileName: 'Streets of Rage 2 (USA).md',
        sizeKb: 2048,
        genre: 'Peleas',
        year: '1992',
        desc: 'El rey de los beat-em-up callejeros de 16 bits con música legendaria de Yuzo Koshiro.',
      ),
      g(
        id: 'md_mk2',
        title: 'Mortal Kombat II',
        consoleId: 'md',
        fileName: 'Mortal Kombat II (World).md',
        sizeKb: 3072,
        genre: 'Peleas',
        year: '1994',
        desc: 'Torneo clásico del Outworld con Fatalities, Babalities y Friendships.',
      ),
      g(
        id: 'md_aladdin',
        title: 'Disney\'s Aladdin',
        consoleId: 'md',
        fileName: 'Aladdin (USA).md',
        sizeKb: 2048,
        genre: 'Plataformas',
        year: '1993',
        desc: 'Animación fluida dibujada a mano en las calles de Agrabah.',
      ),

      // Game Boy Color
      g(
        id: 'gbc_gold',
        title: 'Pokémon Gold',
        consoleId: 'gbc',
        fileName: 'Pokemon - Gold Version (USA, Europe) (SGB Enhanced) (GB Compatible).gbc',
        sizeKb: 2048,
        genre: 'Aventura / RPG',
        year: '1999',
        desc: 'Viaja por Johto y Kanto con ciclo de día y noche y 16 medallas.',
        boxartOverrideName: 'Pokemon - Gold Version (USA, Europe) (SGB Enhanced) (GB Compatible)',
      ),
      g(
        id: 'gbc_oracle',
        title: 'The Legend of Zelda: Oracle of Ages',
        consoleId: 'gbc',
        fileName: 'Legend of Zelda, The - Oracle of Ages (USA).gbc',
        sizeKb: 1024,
        genre: 'Aventura / RPG',
        year: '2001',
        desc: 'Rompecabezas brillantes entre pasado y presente en la tierra de Labrynna.',
        boxartOverrideName:
            'Legend of Zelda, The - Oracle of Ages (USA, Australia)',
      ),
      g(
        id: 'gbc_smbdx',
        title: 'Super Mario Bros. Deluxe',
        consoleId: 'gbc',
        fileName: 'Super Mario Bros. Deluxe (USA) (Rev-B).gbc',
        sizeKb: 1024,
        genre: 'Plataformas',
        year: '1999',
        desc: 'Edición portátil repleta de retos, The Lost Levels y desbloqueables.',
        boxartOverrideName: 'Super Mario Bros. Deluxe (USA, Europe)',
      ),

      // PlayStation 1 (colección abierta Archive.org psxgames · 1 toque en .chd sin login)
      g(
        id: 'ps1_crash1',
        title: 'Crash Bandicoot',
        consoleId: 'ps1',
        archiveIdOverride: 'crash-bandicoot-usa_202603',
        fileName: 'Crash Bandicoot (USA).chd',
        sizeKb: 453392,
        genre: 'Plataformas',
        year: '1996',
        desc: 'El debut legendario de Crash en las islas Wumpa contra el Dr. Neo Cortex.',
        boxartOverrideName: 'Crash Bandicoot (USA)',
      ),
      g(
        id: 'ps1_ff7',
        title: 'Final Fantasy VII',
        consoleId: 'ps1',
        archiveIdOverride: 'psx-final-fantasy-vii-usa-patched',
        fileName: 'Final Fantasy VII (USA) (patched) (Disc 1).chd',
        sizeKb: 471225,
        genre: 'Aventura / RPG',
        year: '1997',
        desc: 'Cloud Strife, AVALANCHE y Midgar en el RPG que cambió para siempre la era PS1 (Disco 1).',
        boxartOverrideName: 'Final Fantasy VII (USA) (Disc 1)',
      ),
      g(
        id: 'ps1_revil2',
        title: 'Resident Evil 2',
        consoleId: 'ps1',
        archiveIdOverride: 'resident-evil-2-ps1-europe',
        fileName: 'Game/.chd/Resident Evil 2 (Europe) (Disc 1).chd',
        sizeKb: 333582,
        genre: 'Acción',
        year: '1998',
        desc: 'Leon y Claire sobreviven a la caída de Raccoon City en el clásico survival horror (Disco 1).',
        boxartOverrideName: 'Resident Evil 2 (Europe) (Disc 1)',
      ),
      g(
        id: 'ps1_crash2',
        title: 'Crash Bandicoot 2: Cortex Strikes Back',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_crash2',
        fileName: 'playstationdisc.chd',
        sizeKb: 95232,
        genre: 'Plataformas',
        year: '1997',
        desc: 'Salta, deslízate y recolecta cristales en el clásico definitivo de Naughty Dog para PS1.',
        boxartOverrideName: 'Crash Bandicoot 2 - Cortex Strikes Back (USA)',
      ),
      g(
        id: 'ps1_ctr',
        title: 'Crash Team Racing',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_ctr',
        fileName: 'playstationdisc.chd',
        sizeKb: 310272,
        genre: 'Carreras',
        year: '1999',
        desc: 'Derrapes con turbo, armas alocadas y el modo Aventura más adictivo de PlayStation.',
        boxartOverrideName: 'CTR - Crash Team Racing (USA)',
      ),
      g(
        id: 'ps1_spyro',
        title: 'Spyro the Dragon',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_spyro',
        fileName: 'playstationdisc.chd',
        sizeKb: 343040,
        genre: 'Plataformas',
        year: '1998',
        desc: 'Explora mundos 3D llenos de gemas y dragones por rescatar con Spyro y Sparx.',
        boxartOverrideName: 'Spyro the Dragon (USA)',
      ),
      g(
        id: 'ps1_tekken3',
        title: 'Tekken 3',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_tekken3',
        fileName: 'playstationdisc.chd',
        sizeKb: 448512,
        genre: 'Peleas',
        year: '1998',
        desc: 'El rey de la lucha 3D en PS1 a 60 fps con Jin, Eddy, Hwoarang y Tekken Force.',
        boxartOverrideName: 'Tekken 3 (USA)',
      ),
      g(
        id: 'ps1_sotn',
        title: 'Castlevania: Symphony of the Night',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_sotn',
        fileName: 'playstationdisc.chd',
        sizeKb: 374784,
        genre: 'Aventura / RPG',
        year: '1997',
        desc: 'Alucard invade el castillo de Drácula en la obra maestra que definió el Metroidvania.',
        boxartOverrideName: 'Castlevania - Symphony of the Night (USA)',
      ),
      g(
        id: 'ps1_gt1',
        title: 'Gran Turismo',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_gt1',
        fileName: 'playstationdisc.chd',
        sizeKb: 400384,
        genre: 'Carreras',
        year: '1997',
        desc: 'El simulador de conducción real con más de 140 autos reales, licencias y tuning.',
        boxartOverrideName: 'Gran Turismo (USA)',
      ),
      g(
        id: 'ps1_megamnx4',
        title: 'Mega Man X4',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_megamnx4',
        fileName: 'playstationdisc.chd',
        sizeKb: 370688,
        genre: 'Acción',
        year: '1997',
        desc: 'Juega dos campañas completas con X o Zero, sprites 2D gloriosos y jefes memorables.',
        boxartOverrideName: 'Mega Man X4 (USA)',
      ),
      g(
        id: 'ps1_rayman',
        title: 'Rayman',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_rayman',
        fileName: 'playstationdisc.chd',
        sizeKb: 316416,
        genre: 'Plataformas',
        year: '1995',
        desc: 'Plataformas artísticas dibujadas a mano con una banda sonora inolvidable.',
        boxartOverrideName: 'Rayman (USA)',
      ),
      g(
        id: 'ps1_thps',
        title: "Tony Hawk's Pro Skater",
        consoleId: 'ps1',
        archiveIdOverride: 'psx_thps',
        fileName: 'playstationdisc.chd',
        sizeKb: 334848,
        genre: 'Deportes',
        year: '1999',
        desc: 'Combos imposibles, cintas secretas y el soundtrack punk-rock que marcó una generación.',
        boxartOverrideName: "Tony Hawk's Pro Skater (USA)",
      ),
      g(
        id: 'ps1_thps3',
        title: "Tony Hawk's Pro Skater 3",
        consoleId: 'ps1',
        archiveIdOverride: 'psx_thps3',
        fileName: 'playstationdisc.chd',
        sizeKb: 370688,
        genre: 'Deportes',
        year: '2001',
        desc: 'Encadena trucos con Revert en aeropuertos, fundiciones y calles clásicas.',
        boxartOverrideName: "Tony Hawk's Pro Skater 3 (USA)",
      ),
      g(
        id: 'ps1_thps4',
        title: "Tony Hawk's Pro Skater 4",
        consoleId: 'ps1',
        archiveIdOverride: 'psx_thps4',
        fileName: 'playstationdisc.chd',
        sizeKb: 461824,
        genre: 'Deportes',
        year: '2002',
        desc: 'Exploración libre de parques gigantes con retos profesionales y trucos avanzados.',
        boxartOverrideName: "Tony Hawk's Pro Skater 4 (USA)",
      ),
      g(
        id: 'ps1_silenth',
        title: 'Silent Hill',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_silenth',
        fileName: 'playstationdisc.chd',
        sizeKb: 299008,
        genre: 'Acción',
        year: '1999',
        desc: 'Terror psicológico bajo la niebla de Silent Hill con radio estática y finales múltiples.',
        boxartOverrideName: 'Silent Hill (USA)',
      ),
      g(
        id: 'ps1_revildc',
        title: "Resident Evil: Director's Cut",
        consoleId: 'ps1',
        archiveIdOverride: 'psx_revildc',
        fileName: 'playstationdisc.chd',
        sizeKb: 322560,
        genre: 'Acción',
        year: '1997',
        desc: 'Sobrevive a la mansión Spencer con Chris y Jill en la edición definitiva del clásico.',
        boxartOverrideName: "Resident Evil - Director's Cut (USA)",
      ),
      g(
        id: 'ps1_revil3',
        title: 'Resident Evil 3: Nemesis',
        consoleId: 'ps1',
        archiveIdOverride: 'psx_revil3',
        fileName: 'playstationdisc.chd',
        sizeKb: 359424,
        genre: 'Acción',
        year: '1999',
        desc: 'Escapa de Raccoon City mientras Nemesis te persigue sin descanso por toda la ciudad.',
        boxartOverrideName: 'Resident Evil 3 - Nemesis (USA, Canada)',
      ),

      // ── PlayStation Portable (PSP · 100% Nativo GLES3) ─────────────────────
      g(
        id: 'psp_dbz_ttt',
        title: 'Dragon Ball Z: Tenkaichi Tag Team',
        consoleId: 'psp',
        archiveIdOverride: 'final-fantasy-type-0-japan-t-en-by-sky-blade-cloud-v-2-n',
        fileName: 'Dragon Ball Z - Tenkaichi Tag Team (Europe) [Undub by Swosho v1.0].chd',
        sizeKb: 361472,
        genre: 'Lucha',
        year: '2010',
        desc: 'Combate aéreo brutal 2v2 con Ki, transformaciones y escenarios destruibles.',
        boxartOverrideName: 'Dragon Ball Z - Tenkaichi Tag Team (USA)',
      ),
      g(
        id: 'psp_gta_lcs',
        title: 'GTA: Liberty City Stories (Español)',
        consoleId: 'psp',
        archiveIdOverride: 'psp-colleccion-n',
        fileName: 'Grand Theft Auto - Liberty City Stories (Retraducción DChein 1.0) (fandub).chd',
        sizeKb: 544768,
        genre: 'Acción',
        year: '2005',
        desc: 'Toma el control de Toni Cipriani y domina las calles de Liberty City en 3D.',
        boxartOverrideName: 'Grand Theft Auto - Liberty City Stories (USA)',
      ),
      g(
        id: 'psp_kh_bbs',
        title: 'Kingdom Hearts: Birth by Sleep (Español)',
        consoleId: 'psp',
        archiveIdOverride: 'psp-colleccion-n',
        fileName: 'Kingdom Hearts Birth By Sleep Final Mix (J) (T-Spa Svenchu 1.0).chd',
        sizeKb: 1142784,
        genre: 'RPG',
        year: '2010',
        desc: 'Terra, Ventus y Aqua cruzan mundos Disney en la guerra contra la oscuridad.',
        boxartOverrideName: 'Kingdom Hearts - Birth by Sleep (USA)',
      ),
      g(
        id: 'psp_crisis_core',
        title: 'Crisis Core: Final Fantasy VII',
        consoleId: 'psp',
        archiveIdOverride: 'final-fantasy-type-0-japan-t-en-by-sky-blade-cloud-v-2-n',
        fileName: 'Crisis Core - Final Fantasy VII (USA) [Undub by Swosho v1.0a].chd',
        sizeKb: 1112064,
        genre: 'RPG',
        year: '2008',
        desc: 'Vive la historia legendaria de Zack Fair entre SOLDIER, Midgar y el destino.',
        boxartOverrideName: 'Crisis Core - Final Fantasy VII (USA)',
      ),
      g(
        id: 'psp_mhp3',
        title: 'Monster Hunter Portable 3rd (Español)',
        consoleId: 'psp',
        archiveIdOverride: 'psp-colleccion-n',
        fileName: 'Monster Hunter Portable 3rd (JA) (T-Spa ancer282 11.03.25).chd',
        sizeKb: 1100800,
        genre: 'Acción',
        year: '2010',
        desc: 'Caza gigantes, forja tu armadura y enfrenta dragones en la caza definitiva.',
        boxartOverrideName: 'Monster Hunter Portable 3rd (Japan)',
      ),
      g(
        id: 'psp_3rd_birthday',
        title: 'The 3rd Birthday (Español)',
        consoleId: 'psp',
        archiveIdOverride: 'psp-colleccion-n',
        fileName: '3rd Birthday, The (T-Spa TíoVictor 1.5b).chd',
        sizeKb: 1231872,
        genre: 'Acción',
        year: '2010',
        desc: 'Aya Brea regresa en un shooter táctico cinematográfico de Square Enix en Nueva York.',
        boxartOverrideName: '3rd Birthday, The (USA)',
      ),
      g(
        id: 'psp_p3p',
        title: 'Persona 3 Portable',
        consoleId: 'psp',
        archiveIdOverride: 'final-fantasy-type-0-japan-t-en-by-sky-blade-cloud-v-2-n',
        fileName: 'Shin Megami Tensei - Persona 3 Portable (USA) [Undub].chd',
        sizeKb: 774144,
        genre: 'RPG',
        year: '2010',
        desc: 'Estudia de día, despierta tu Persona y escala la torre Tartarus de noche.',
        boxartOverrideName: 'Shin Megami Tensei - Persona 3 Portable (USA)',
      ),
      g(
        id: 'psp_mmx',
        title: 'Mega Man: Maverick Hunter X',
        consoleId: 'psp',
        archiveIdOverride: 'final-fantasy-type-0-japan-t-en-by-sky-blade-cloud-v-2-n',
        fileName: 'Mega Man Maverick Hunter X (USA) [Undub by Swosho v1.1].chd',
        sizeKb: 405504,
        genre: 'Plataformas',
        year: '2006',
        desc: 'El clásico Mega Man X reconstruido en 2.5D con animaciones y modo Vile.',
        boxartOverrideName: 'Mega Man Maverick Hunter X (USA)',
      ),
      g(
        id: 'psp_dissidia',
        title: 'Dissidia 012: Final Fantasy',
        consoleId: 'psp',
        archiveIdOverride: 'final-fantasy-type-0-japan-t-en-by-sky-blade-cloud-v-2-n',
        fileName: 'Dissidia 012 - Duodecim Final Fantasy (Europe) [Undub].chd',
        sizeKb: 1122304,
        genre: 'Lucha',
        year: '2011',
        desc: 'Cloud, Sephiroth, Squall y Lightning chocan en combates 3D a toda velocidad.',
        boxartOverrideName: 'Dissidia 012 - Duodecim Final Fantasy (USA)',
      ),
      g(
        id: 'psp_digimon',
        title: 'Digimon World Re:Digitize (Español)',
        consoleId: 'psp',
        archiveIdOverride: 'psp-colleccion-n',
        fileName: 'Digimon World  -Re Digitize [NPJH50588] [T-Spa1.0.6v_PSPRazor].chd',
        sizeKb: 314368,
        genre: 'RPG',
        year: '2012',
        desc: 'Entrena y evoluciona a tu Digimon en el mundo abierto de la Isla File.',
        boxartOverrideName: 'Digimon World Re-Digitize (Japan)',
      ),

      // ── Regalo de Año Nuevo · PlayStation 2 (PCSX2-Libretro · CHD + Mods) ─
      g(
        id: 'ps2_gta_sa',
        title: 'Grand Theft Auto: San Andreas',
        consoleId: 'ps2',
        archiveIdOverride: 'ps2-redump-usa-chd-part-g_202207',
        fileName: 'Grand Theft Auto - San Andreas (USA) (v3.00).chd',
        sizeKb: 2621440,
        genre: 'Acción / Mundo Abierto',
        year: '2004',
        rating: 4.8,
        isNewYearGift: true,
        badge: 'REGALO AÑO NUEVO',
        featured: true,
        maxPlayers: 1,
        multiplayerNote: '1J · Compatible con mods (Widescreen, HD, Handling)',
        desc: 'Regalo de Año Nuevo: explora Los Santos, San Fierro y Las Venturas con CJ, soporte para mods reales y perfiles adaptativos.',
        boxartOverrideName: 'Grand Theft Auto - San Andreas (USA, Canada) (v3.00)',
      ),
      g(
        id: 'ps2_gow1',
        title: 'God of War',
        consoleId: 'ps2',
        archiveIdOverride: 'ps2-redump-usa-chd-part-g_202207',
        fileName: 'God of War (USA).chd',
        sizeKb: 7114444,
        genre: 'Acción',
        year: '2005',
        rating: 4.9,
        featured: true,
        maxPlayers: 1,
        multiplayerNote: '1J · PCSX2 BIOS incluida',
        desc: 'La epopeya de Kratos en la Grecia mitológica con combates cinematográficos en PS2.',
        boxartOverrideName: 'God of War (USA)',
      ),
      g(
        id: 'ps2_gow2',
        title: 'God of War II',
        consoleId: 'ps2',
        archiveIdOverride: 'ps2-redump-usa-chd-part-g_202207',
        fileName: 'God of War II (USA).chd',
        sizeKb: 6474154,
        genre: 'Acción',
        year: '2007',
        rating: 4.9,
        featured: true,
        maxPlayers: 1,
        multiplayerNote: '1J · PCSX2 BIOS incluida',
        desc: 'El pináculo técnico de PlayStation 2: Kratos desafía al Olimpo entero.',
        boxartOverrideName: 'God of War II (USA)',
      ),
      g(
        id: 'ps2_gt4',
        title: 'Gran Turismo 4',
        consoleId: 'ps2',
        archiveIdOverride: 'ps2-redump-usa-chd-part-g_202207',
        fileName: 'Gran Turismo 4 (USA).chd',
        sizeKb: 4522702,
        genre: 'Carreras',
        year: '2005',
        rating: 4.9,
        maxPlayers: 2,
        multiplayerNote: '2J · Simulación automotriz PS2',
        desc: 'Más de 700 autos y 50 circuitos legendarios en el rey de las carreras de PS2.',
        boxartOverrideName: 'Gran Turismo 4 (USA) (v2.00)',
      ),
      g(
        id: 'ps2_gta3',
        title: 'Grand Theft Auto III',
        consoleId: 'ps2',
        archiveIdOverride: 'ps2-redump-usa-chd-part-g_202207',
        fileName: 'Grand Theft Auto III (USA).chd',
        sizeKb: 1066086,
        genre: 'Acción / Mundo Abierto',
        year: '2001',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Mundo abierto 3D',
        desc: 'El título que revolucionó el mundo abierto 3D en las calles de Liberty City.',
        boxartOverrideName: 'Grand Theft Auto III (USA, Canada)',
      ),
      g(
        id: 'ps2_gta_vcs',
        title: 'Grand Theft Auto: Vice City Stories',
        consoleId: 'ps2',
        archiveIdOverride: 'ps2-redump-usa-chd-part-g_202207',
        fileName: 'Grand Theft Auto - Vice City Stories (USA).chd',
        sizeKb: 1371084,
        genre: 'Acción / Mundo Abierto',
        year: '2007',
        rating: 4.7,
        maxPlayers: 1,
        multiplayerNote: '1J · Neón ochentero en Vice City',
        desc: 'Construye tu imperio criminal en el Vice City de 1984 con Vic Vance.',
        boxartOverrideName: 'Grand Theft Auto - Vice City Stories (USA)',
      ),
      g(
        id: 'ps2_gh3',
        title: 'Guitar Hero III: Legends of Rock',
        consoleId: 'ps2',
        archiveIdOverride: 'ps2-redump-usa-chd-part-g_202207',
        fileName: 'Guitar Hero III - Legends of Rock (USA).chd',
        sizeKb: 2955281,
        genre: 'Clásico',
        year: '2007',
        rating: 4.8,
        maxPlayers: 2,
        multiplayerNote: '2J · Duelo musical',
        desc: 'Más de 70 himnos del rock clásico y moderno en la entrega más icónica de la saga.',
        boxartOverrideName: 'Guitar Hero III - Legends of Rock (USA)',
      ),
      g(
        id: 'ps2_gauntlet_dl',
        title: 'Gauntlet: Dark Legacy',
        consoleId: 'ps2',
        archiveIdOverride: 'ps2-redump-usa-chd-part-g_202207',
        fileName: 'Gauntlet - Dark Legacy (USA).chd',
        sizeKb: 517711,
        genre: 'Aventura / RPG',
        year: '2001',
        rating: 4.6,
        maxPlayers: 4,
        multiplayerNote: 'Hasta 4J · Cooperativo arcade',
        desc: 'Acción dungeon crawler cooperativa en 505 MB ideal para partidas rápidas en PS2.',
        boxartOverrideName: 'Gauntlet - Dark Legacy (USA)',
      ),

      // ── Nintendo GameCube (Dolphin-Libretro · API 21 GLES sin BIOS) ───────
      g(
        id: 'gc_ssbm',
        title: 'Super Smash Bros. Melee',
        consoleId: 'gc',
        archiveIdOverride: 'gamecubecollectionbyblopez',
        fileName: 'Super Smash Bros. Melee (v1.00).iso',
        sizeKb: 1425760,
        genre: 'Lucha',
        year: '2001',
        rating: 4.9,
        featured: true,
        maxPlayers: 4,
        multiplayerNote: 'Hasta 4J · Dolphin GLES sin BIOS',
        desc: 'El Smash competitivo por excelencia a 60 FPS con 25 personajes de Nintendo.',
        boxartOverrideName: 'Super Smash Bros. Melee (USA) (En,Ja)',
      ),
      g(
        id: 'gc_mkdd',
        title: 'Mario Kart: Double Dash!!',
        consoleId: 'gc',
        archiveIdOverride: 'gamecubecollectionbyblopez',
        fileName: 'Mario Kart - Double Dash!! (USA).iso',
        sizeKb: 1425760,
        genre: 'Carreras',
        year: '2003',
        rating: 4.9,
        featured: true,
        maxPlayers: 4,
        multiplayerNote: 'Hasta 4J · Carreras en pareja',
        desc: 'Dos pilotos por kart, objetos especiales únicos y partidas multijugador inolvidables.',
        boxartOverrideName: 'Mario Kart - Double Dash!! (USA)',
      ),
      g(
        id: 'gc_wind_waker',
        title: 'The Legend of Zelda: The Wind Waker',
        consoleId: 'gc',
        archiveIdOverride: 'gamecubecollectionbyblopez',
        fileName: 'Legend of Zelda, The - The Wind Waker.iso',
        sizeKb: 1425760,
        genre: 'Aventura / RPG',
        year: '2003',
        rating: 4.9,
        featured: true,
        maxPlayers: 1,
        multiplayerNote: '1J · Cel-shading atemporal',
        desc: 'Surca el Gran Mar con Link en una de las aventuras más bellas de toda la historia.',
        boxartOverrideName: 'Legend of Zelda, The - The Wind Waker (USA, Canada)',
      ),
      g(
        id: 'gc_sunshine',
        title: 'Super Mario Sunshine',
        consoleId: 'gc',
        archiveIdOverride: 'gamecubecollectionbyblopez',
        fileName: 'Super Mario Sunshine.iso',
        sizeKb: 1425760,
        genre: 'Plataformas',
        year: '2002',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Plataformas 3D tropical',
        desc: 'Limpia Isla Delfino con Mario y A.C.U.A.C. en un clásico veraniego de GameCube.',
        boxartOverrideName: 'Super Mario Sunshine (USA, Canada)',
      ),
      g(
        id: 'gc_luigis_mansion',
        title: "Luigi's Mansion",
        consoleId: 'gc',
        archiveIdOverride: 'gamecubecollectionbyblopez',
        fileName: "Luigi's Mansion.iso",
        sizeKb: 1425760,
        genre: 'Aventura / RPG',
        year: '2001',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Aventura encantada',
        desc: 'Atrapa fantasmas con la Succionaentes 3000 y rescata a Mario en la mansión.',
        boxartOverrideName: "Luigi's Mansion (USA, Canada)",
      ),
      g(
        id: 'gc_re4',
        title: 'Resident Evil 4',
        consoleId: 'gc',
        archiveIdOverride: 'gamecubecollectionbyblopez',
        fileName: 'Resident Evil 4 (Disc 1).iso',
        sizeKb: 1425760,
        genre: 'Acción',
        year: '2005',
        rating: 4.9,
        maxPlayers: 1,
        multiplayerNote: '1J · Obra maestra survival horror',
        desc: 'Leon S. Kennedy redefine los juegos de acción y terror en tercera persona.',
        boxartOverrideName: 'Resident Evil 4 (USA)',
      ),
      g(
        id: 'gc_paper_mario',
        title: 'Paper Mario: The Thousand-Year Door',
        consoleId: 'gc',
        archiveIdOverride: 'gamecubecollectionbyblopez',
        fileName: 'Paper Mario - The Thousand-Year Door.iso',
        sizeKb: 1425760,
        genre: 'Aventura / RPG',
        year: '2004',
        rating: 4.9,
        maxPlayers: 1,
        multiplayerNote: '1J · RPG clásico de culto',
        desc: 'Humor brillante, combates por turnos interactivos y arte de papel legendario.',
        boxartOverrideName: 'Paper Mario - The Thousand-Year Door (USA)',
      ),

      // ── Nintendo 3DS (Citra-Libretro · API 21 GLES sin BIOS · En,Fr,Es) ───
      g(
        id: '3ds_mk7',
        title: 'Mario Kart 7',
        consoleId: '3ds',
        archiveIdOverride: '3ds-decrypted-roms321com',
        fileName: 'all/Mario Kart 7 (USA) (En,Fr,Es).zip',
        sizeKb: 638483,
        genre: 'Carreras',
        year: '2011',
        rating: 4.9,
        featured: true,
        maxPlayers: 1,
        multiplayerNote: '1J · Español incluido · Citra GLES',
        desc: 'Planea por el aire y bucea bajo el agua con karts personalizables en español.',
        boxartOverrideName: 'Mario Kart 7 (USA) (En,Fr,Es)',
      ),
      g(
        id: '3ds_sm3dl',
        title: 'Super Mario 3D Land',
        consoleId: '3ds',
        archiveIdOverride: '3ds-decrypted-roms321com',
        fileName: 'all/Super Mario 3D Land (USA) (En,Fr,Es).zip',
        sizeKb: 285755,
        genre: 'Plataformas',
        year: '2011',
        rating: 4.8,
        featured: true,
        maxPlayers: 1,
        multiplayerNote: '1J · Español incluido · 279 MB',
        desc: 'Fusión perfecta entre Mario 2D clásico y plataformas 3D con el regreso del traje Tanooki.',
        boxartOverrideName: 'Super Mario 3D Land (USA) (En,Fr,Es)',
      ),
      g(
        id: '3ds_oot3d',
        title: 'The Legend of Zelda: Ocarina of Time 3D',
        consoleId: '3ds',
        archiveIdOverride: '3ds-decrypted-roms321com',
        fileName: 'all/Legend of Zelda, The - Ocarina of Time 3D (USA) (En,Fr,Es).zip',
        sizeKb: 307400,
        genre: 'Aventura / RPG',
        year: '2011',
        rating: 4.9,
        featured: true,
        maxPlayers: 1,
        multiplayerNote: '1J · Español incluido · Remaster 3DS',
        desc: 'La obra maestra de Hyrule rehecha con gráficos mejorados, interfaz táctil y español.',
        boxartOverrideName: 'Legend of Zelda, The - Ocarina of Time 3D (USA) (En,Fr,Es)',
      ),
      g(
        id: '3ds_pokemon_x',
        title: 'Pokémon X',
        consoleId: '3ds',
        archiveIdOverride: '3ds-decrypted-roms321com',
        fileName: 'all/Pokemon X (USA) (En,Ja,Fr,De,Es,It,Ko).zip',
        sizeKb: 1376646,
        genre: 'Aventura / RPG',
        year: '2013',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Español incluido · Kalos 3D',
        desc: 'Explora la región de Kalos totalmente en 3D y domina la Megaevolución.',
        boxartOverrideName: 'Pokemon X (USA) (En,Ja,Fr,De,Es,It,Ko)',
      ),
      g(
        id: '3ds_luigis_dark_moon',
        title: "Luigi's Mansion: Dark Moon",
        consoleId: '3ds',
        archiveIdOverride: '3ds-decrypted-roms321com',
        fileName: "all/Luigi's Mansion - Dark Moon (USA) (En,Fr,Es).zip",
        sizeKb: 705011,
        genre: 'Aventura / RPG',
        year: '2013',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Español incluido',
        desc: 'Cinco mansiones llenas de acertijos y fantasmas traviesos en el Valle Sombrío.',
        boxartOverrideName: "Luigi's Mansion - Dark Moon (USA) (En,Fr,Es)",
      ),
      g(
        id: '3ds_nsmb2',
        title: 'New Super Mario Bros. 2',
        consoleId: '3ds',
        archiveIdOverride: '3ds-decrypted-roms321com',
        fileName: 'all/New Super Mario Bros. 2 (USA) (En,Fr,Es).zip',
        sizeKb: 282557,
        genre: 'Plataformas',
        year: '2012',
        rating: 4.7,
        maxPlayers: 1,
        multiplayerNote: '1J · Español incluido · 275 MB',
        desc: 'Plataformas clásicas a 60 FPS con fiebre del oro y flor dorada.',
        boxartOverrideName: 'New Super Mario Bros. 2 (USA) (En,Fr,Es)',
      ),
      g(
        id: '3ds_ac_new_leaf',
        title: 'Animal Crossing: New Leaf',
        consoleId: '3ds',
        archiveIdOverride: '3ds-decrypted-roms321com',
        fileName: 'all/Animal Crossing - New Leaf (USA) (En,Fr,Es).zip',
        sizeKb: 508720,
        genre: 'Clásico',
        year: '2013',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Español incluido',
        desc: 'Conviértete en alcalde de tu propio pueblo con ritmo relajado y cientos de eventos.',
        boxartOverrideName: 'Animal Crossing - New Leaf (USA) (En,Fr,Es)',
      ),
      g(
        id: '3ds_smash',
        title: 'Super Smash Bros. for Nintendo 3DS',
        consoleId: '3ds',
        archiveIdOverride: '3ds-decrypted-roms321com',
        fileName: 'all/Super Smash Bros. for Nintendo 3DS (USA) (En,Fr,Es).zip',
        sizeKb: 1042004,
        genre: 'Lucha',
        year: '2014',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Español incluido · 60 FPS',
        desc: 'El crossover portátil definitivo de Nintendo con más de 50 luchadores en español.',
        boxartOverrideName: 'Super Smash Bros. for Nintendo 3DS (USA) (En,Fr,Es)',
      ),

      // ── Sega Dreamcast (Flycast-Libretro · API 21 GLES HLE BIOS · CHD) ───
      g(
        id: 'dc_sa2',
        title: 'Sonic Adventure 2',
        consoleId: 'dc',
        archiveIdOverride: 'sega-dreamcast-redump-collection',
        fileName: 'Sonic Adventure 2 (USA) (En,Ja,Fr,De,Es).chd',
        sizeKb: 893137,
        genre: 'Plataformas',
        year: '2001',
        rating: 4.9,
        featured: true,
        maxPlayers: 2,
        multiplayerNote: '2J · Español incluido · Flycast HLE',
        desc: 'Sonic vs Shadow a toda velocidad en el gran clásico de Sega Dreamcast en español.',
        boxartOverrideName: 'Sonic Adventure 2 (USA) (En,Ja,Fr,De,Es)',
      ),
      g(
        id: 'dc_crazy_taxi',
        title: 'Crazy Taxi',
        consoleId: 'dc',
        archiveIdOverride: 'sega-dreamcast-redump-collection',
        fileName: 'Crazy Taxi (USA).chd',
        sizeKb: 68448,
        genre: 'Carreras',
        year: '2000',
        rating: 4.8,
        featured: true,
        maxPlayers: 1,
        multiplayerNote: '1J · Arcade puro · 66 MB',
        desc: 'Adrenalina pura llevando pasajeros a contrarreloj al ritmo de The Offspring.',
        boxartOverrideName: 'Crazy Taxi (USA) (En,Ja)',
      ),
      g(
        id: 'dc_mvc2',
        title: 'Marvel vs. Capcom 2',
        consoleId: 'dc',
        archiveIdOverride: 'sega-dreamcast-redump-collection',
        fileName: 'Marvel vs. Capcom 2 (USA).chd',
        sizeKb: 149386,
        genre: 'Lucha',
        year: '2000',
        rating: 4.9,
        featured: true,
        maxPlayers: 2,
        multiplayerNote: '2J · 56 luchadores · 145 MB',
        desc: 'El crossover 3 vs 3 más legendario de los juegos de lucha en versión Dreamcast perfecta.',
        boxartOverrideName: 'Marvel vs. Capcom 2 (USA)',
      ),
      g(
        id: 'dc_soulcalibur',
        title: 'Soulcalibur',
        consoleId: 'dc',
        archiveIdOverride: 'sega-dreamcast-redump-collection',
        fileName: 'Soulcalibur (USA).chd',
        sizeKb: 606577,
        genre: 'Lucha',
        year: '1999',
        rating: 4.9,
        maxPlayers: 2,
        multiplayerNote: '2J · 60 FPS fluidos',
        desc: 'Combates con armas a 60 FPS considerados obra maestra absoluta de la generación.',
        boxartOverrideName: 'Soulcalibur (USA)',
      ),
      g(
        id: 'dc_jsr',
        title: 'Jet Grind Radio',
        consoleId: 'dc',
        archiveIdOverride: 'sega-dreamcast-redump-collection',
        fileName: 'Jet Grind Radio (USA).chd',
        sizeKb: 637568,
        genre: 'Acción',
        year: '2000',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Cel-shading y funk',
        desc: 'Patina por Tokio-to pintando grafitis con estética cel-shading icónica.',
        boxartOverrideName: 'Jet Grind Radio (USA)',
      ),
      g(
        id: 'dc_shenmue',
        title: 'Shenmue',
        consoleId: 'dc',
        archiveIdOverride: 'sega-dreamcast-redump-collection',
        fileName: 'Shenmue (USA) (Disc 1).chd',
        sizeKb: 405325,
        genre: 'Aventura / RPG',
        year: '2000',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Pionero mundo abierto',
        desc: 'La ambiciosa aventura de Ryo Hazuki en el Japón de 1986 creada por Yu Suzuki.',
        boxartOverrideName: 'Shenmue (USA)',
      ),
      g(
        id: 'dc_power_stone2',
        title: 'Power Stone 2',
        consoleId: 'dc',
        archiveIdOverride: 'sega-dreamcast-redump-collection',
        fileName: 'Power Stone 2 (USA).chd',
        sizeKb: 266333,
        genre: 'Lucha',
        year: '2000',
        rating: 4.8,
        maxPlayers: 4,
        multiplayerNote: 'Hasta 4J · Arena caótica Capcom',
        desc: 'Batallas interactivas para 4 jugadores en escenarios cambiantes llenos de armas.',
        boxartOverrideName: 'Power Stone 2 (USA)',
      ),
      g(
        id: 'dc_re_cv',
        title: 'Resident Evil: Code: Veronica',
        consoleId: 'dc',
        archiveIdOverride: 'sega-dreamcast-redump-collection',
        fileName: 'Resident Evil - Code - Veronica (USA) (Disc 1).chd',
        sizeKb: 576618,
        genre: 'Acción',
        year: '2000',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · Survival horror 3D',
        desc: 'Claire Redfield se enfrenta a Umbrella en la primera entrega totalmente en 3D.',
        boxartOverrideName: 'Resident Evil - Code - Veronica (USA)',
      ),

      // ── Sega Saturn (YabaSanshiro-Libretro · API 21 GLES HLE BIOS · CHD) ──
      g(
        id: 'sat_nights',
        title: 'NiGHTS into Dreams...',
        consoleId: 'saturn',
        archiveIdOverride: 'sega-saturn-redump-collection',
        fileName: 'Nights into Dreams... (USA, Brazil).chd',
        sizeKb: 347672,
        genre: 'Plataformas',
        year: '1996',
        rating: 4.8,
        featured: true,
        maxPlayers: 1,
        multiplayerNote: '1J · YabaSanshiro HLE sin BIOS',
        desc: 'Vuela entre sueños acrobáticos en la joya mágica de Sonic Team para Sega Saturn.',
        boxartOverrideName: 'Nights into Dreams... (USA, Brazil)',
      ),
      g(
        id: 'sat_sonic_r',
        title: 'Sonic R',
        consoleId: 'saturn',
        archiveIdOverride: 'sega-saturn-redump-collection',
        fileName: 'Sonic R (USA, Brazil).chd',
        sizeKb: 429692,
        genre: 'Carreras',
        year: '1997',
        rating: 4.6,
        maxPlayers: 2,
        multiplayerNote: '2J · Carreras 3D Sonic',
        desc: 'Carreras frenéticas a pie con Sonic, Tails, Knuckles y una banda sonora legendaria.',
        boxartOverrideName: 'Sonic R (USA, Brazil)',
      ),
      g(
        id: 'sat_sega_rally',
        title: 'Sega Rally Championship',
        consoleId: 'saturn',
        archiveIdOverride: 'sega-saturn-redump-collection',
        fileName: 'Sega Rally Championship (USA).chd',
        sizeKb: 301977,
        genre: 'Carreras',
        year: '1995',
        rating: 4.8,
        maxPlayers: 2,
        multiplayerNote: '2J · Clásico arcade de rally',
        desc: 'Derrapes perfectos sobre tierra y asfalto en la conversión estelar de Sega Saturn.',
        boxartOverrideName: 'Sega Rally Championship (USA)',
      ),
      g(
        id: 'sat_vf2',
        title: 'Virtua Fighter 2',
        consoleId: 'saturn',
        archiveIdOverride: 'sega-saturn-redump-collection',
        fileName: 'Virtua Fighter 2 (USA).chd',
        sizeKb: 399560,
        genre: 'Lucha',
        year: '1995',
        rating: 4.8,
        maxPlayers: 2,
        multiplayerNote: '2J · Lucha 3D a 60 FPS',
        desc: 'Artes marciales técnicas en alta resolución que demostraron el poder de Saturn.',
        boxartOverrideName: 'Virtua Fighter 2 (USA)',
      ),
      g(
        id: 'sat_panzer_saga',
        title: 'Panzer Dragoon Saga',
        consoleId: 'saturn',
        archiveIdOverride: 'sega-saturn-redump-collection',
        fileName: 'Panzer Dragoon Saga (USA) (Disc 1).chd',
        sizeKb: 389491,
        genre: 'Aventura / RPG',
        year: '1998',
        rating: 4.9,
        maxPlayers: 1,
        multiplayerNote: '1J · RPG legendario',
        desc: 'Uno de los RPGs más aclamados y raros de los 90 con combates aéreos sobre dragón.',
        boxartOverrideName: 'Panzer Dragoon Saga (USA) (Disc 1)',
      ),
      g(
        id: 'sat_guardian_heroes',
        title: 'Guardian Heroes',
        consoleId: 'saturn',
        archiveIdOverride: 'sega-saturn-redump-collection',
        fileName: 'Guardian Heroes (USA).chd',
        sizeKb: 373124,
        genre: 'Acción',
        year: '1996',
        rating: 4.9,
        maxPlayers: 2,
        multiplayerNote: '2J · Beat em up RPG de Treasure',
        desc: 'Beat ’em up con múltiples caminos, magias y sprites sublimes obra de Treasure.',
        boxartOverrideName: 'Guardian Heroes (USA)',
      ),
      g(
        id: 'sat_daytona',
        title: 'Daytona USA',
        consoleId: 'saturn',
        archiveIdOverride: 'sega-saturn-redump-collection',
        fileName: 'Daytona USA (USA).chd',
        sizeKb: 278047,
        genre: 'Carreras',
        year: '1995',
        rating: 4.7,
        maxPlayers: 1,
        multiplayerNote: '1J · Rolling Start!',
        desc: 'El rey de las carreras arcade de Sega con sus tres circuitos míticos.',
        boxartOverrideName: 'Daytona USA (USA)',
      ),
      g(
        id: 'sat_shining_force3',
        title: 'Shining Force III',
        consoleId: 'saturn',
        archiveIdOverride: 'sega-saturn-redump-collection',
        fileName: 'Shining Force III (USA).chd',
        sizeKb: 135590,
        genre: 'Aventura / RPG',
        year: '1998',
        rating: 4.8,
        maxPlayers: 1,
        multiplayerNote: '1J · RPG táctico · 132 MB',
        desc: 'Estrategia táctica épica con historia política y batallas 3D en Sega Saturn.',
        boxartOverrideName: 'Shining Force III (USA)',
      ),

      // ── Nintendo Wii (Dolphin-Libretro · RVZ/WBFS sin BIOS) ───────────────
      g(
        id: 'wii_sports_resort',
        title: 'Wii Sports + Wii Sports Resort',
        consoleId: 'wii',
        archiveIdOverride: 'SP2E01',
        fileName: 'Wii Sports + Wii Sports Resort (USA) (En,Fr,Es).rvz',
        sizeKb: 1106555,
        genre: 'Deportes',
        year: '2009',
        rating: 4.8,
        featured: true,
        maxPlayers: 4,
        multiplayerNote: 'Hasta 4J · Dolphin GLES/SW sin BIOS',
        desc: 'Tenis, bolos, boxeo, golf, espada y moto acuática en español con el pack doble oficial de Wii.',
        boxartOverrideName: 'Wii Sports + Wii Sports Resort (USA) (En,Fr,Es)',
      ),
      g(
        id: 'wii_mario_kart',
        title: 'Mario Kart Wii',
        consoleId: 'wii',
        archiveIdOverride: 'mario-kart_202107',
        fileName: 'Mario Kart Wii.wbfs',
        sizeKb: 2922496,
        genre: 'Carreras',
        year: '2008',
        rating: 4.9,
        maxPlayers: 4,
        multiplayerNote: 'Hasta 4J · Dolphin GLES/SW sin BIOS',
        desc: 'Motos, karts, circuitos clásicos y pistas legendarias de Nintendo Wii.',
        boxartOverrideName: 'Mario Kart Wii (USA)',
      ),
      g(
        id: 'wii_ssbb',
        title: 'Super Smash Bros. Brawl',
        consoleId: 'wii',
        archiveIdOverride: 'super-smash-bros-brawl-wbfs-rom',
        fileName: 'Super Smash Bros Brawl.zip',
        sizeKb: 2444625,
        genre: 'Lucha',
        year: '2008',
        rating: 4.9,
        maxPlayers: 4,
        multiplayerNote: 'Hasta 4J · Dolphin GLES/SW sin BIOS',
        desc: 'El crossover definitivo de lucha para 4 jugadores en Nintendo Wii.',
        boxartOverrideName: 'Super Smash Bros. Brawl (USA) (Rev 1)',
      ),
      g(
        id: 'wii_kirby_adventure',
        title: "Kirby's Adventure Wii",
        consoleId: 'wii',
        archiveIdOverride: 'kirbys-adventure-wii-europe-en-fr-de-es-it',
        fileName: "Kirby's Adventure Wii (Europe) (En,Fr,De,Es,It).zip",
        sizeKb: 584504,
        genre: 'Plataformas',
        year: '2011',
        rating: 4.7,
        maxPlayers: 4,
        multiplayerNote: 'Hasta 4J · Dolphin GLES/SW sin BIOS',
        desc: 'Aventura cooperativa de plataformas en español para hasta 4 jugadores en Wii.',
        boxartOverrideName: "Kirby's Adventure Wii (Europe)",
      ),
      g(
        id: 'wii_sports',
        title: 'Wii Sports',
        consoleId: 'wii',
        archiveIdOverride: 'wii-sports-version-1.0',
        fileName: 'Wii Sports Version 1.0.iso',
        sizeKb: 395584,
        genre: 'Deportes',
        year: '2006',
        rating: 4.8,
        maxPlayers: 4,
        multiplayerNote: 'Hasta 4J · Dolphin GLES/SW sin BIOS',
        desc: 'El clásico de tenis, bolos, béisbol, golf y boxeo que definió a Nintendo Wii.',
        boxartOverrideName: 'Wii Sports (USA)',
      ),
      g(
        id: 'wii_smas',
        title: 'Super Mario All-Stars',
        consoleId: 'wii',
        archiveIdOverride: 'supermarioallstarswii',
        fileName: 'Super Mario All-Stars.wbfs',
        sizeKb: 18432,
        genre: 'Plataformas',
        year: '2010',
        rating: 4.8,
        maxPlayers: 2,
        multiplayerNote: 'Hasta 2J · Dolphin GLES/SW sin BIOS',
        desc: 'Edición especial 25 aniversario de Wii con los clásicos Super Mario Bros. en 18 MB.',
        boxartOverrideName: 'Super Mario All-Stars (USA)',
      ),

      // ── Maquinitas Arcade (Neo Geo · CPS1/2/3 · Reyes del Multijugador) ────
      g(
        id: 'arc_kof98',
        title: 'The King of Fighters ’98',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/neogeo/kof98.zip',
        sizeKb: 38912,
        genre: 'Lucha',
        year: '1998',
        desc: 'El pico del combate 2D: equipos de tres, combos perfectos y cero piedad.',
        boxartOverrideName: "The King of Fighters '98 - The Slugfest _ King of Fighters '98 - Dream Match Never Ends (NGM-2420)",
        maxPlayers: 2,
        multiplayerNote: 'Versus 2J · Clásico de maquinitas',
      ),
      g(
        id: 'arc_kof2002',
        title: 'The King of Fighters 2002',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/neogeo/kof2002.zip',
        sizeKb: 79872,
        genre: 'Lucha',
        year: '2002',
        desc: 'El favorito de las retas latinas con Max Mode, cancelaciones y +40 peleadores.',
        boxartOverrideName: 'The King of Fighters 2002',
        maxPlayers: 2,
        multiplayerNote: 'Versus 2J · Retas clásicas',
      ),
      g(
        id: 'arc_mslug',
        title: 'Metal Slug',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/neogeo/mslug.zip',
        sizeKb: 12288,
        genre: 'Acción',
        year: '1996',
        desc: 'Corre, dispara y detona tanques en la aventura de acción más explosiva.',
        boxartOverrideName: 'Metal Slug - Super Vehicle-001',
        maxPlayers: 2,
        multiplayerNote: 'Cooperativo 2J',
      ),
      g(
        id: 'arc_mslug3',
        title: 'Metal Slug 3',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/neogeo/mslug3.zip',
        sizeKb: 77824,
        genre: 'Acción',
        year: '2000',
        desc: 'Rutas secretas, zombis, naves espaciales y la acción cooperativa definitiva.',
        boxartOverrideName: 'Metal Slug 3',
        maxPlayers: 2,
        multiplayerNote: 'Cooperativo 2J',
      ),
      g(
        id: 'arc_mvsc',
        title: 'Marvel vs. Capcom',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/cps2/mvsc.zip',
        sizeKb: 21504,
        genre: 'Lucha',
        year: '1998',
        desc: 'Spider-Man, Mega Man y Ryu en la misma pantalla: supers cinemáticos y caos total.',
        boxartOverrideName: 'Marvel vs. Capcom - Clash of Super Heroes',
        maxPlayers: 2,
        multiplayerNote: 'Versus 2J · Tag Team',
      ),
      g(
        id: 'arc_sf2ce',
        title: 'Street Fighter II: Champion Edition',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/cps1/sf2ce.zip',
        sizeKb: 3072,
        genre: 'Lucha',
        year: '1992',
        desc: 'La leyenda absoluta de las maquinitas con los 12 guerreros y M. Bison jugable.',
        boxartOverrideName: 'Street Fighter II\' - Champion Edition',
        maxPlayers: 2,
        multiplayerNote: 'Versus 2J',
      ),
      g(
        id: 'arc_sfa3',
        title: 'Street Fighter Alpha 3',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/cps2/sfa3.zip',
        sizeKb: 22528,
        genre: 'Lucha',
        year: '1998',
        desc: 'Tres estilos de pelea (ISM), plantel masivo y velocidad endiablada en CPS2.',
        boxartOverrideName: 'Street Fighter Alpha 3',
        maxPlayers: 2,
        multiplayerNote: 'Versus 2J',
      ),
      g(
        id: 'arc_sfiii3',
        title: 'Street Fighter III: 3rd Strike',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/cps3/sfiii3.zip',
        sizeKb: 68608,
        genre: 'Lucha',
        year: '1999',
        desc: 'Parry, supers y la animación pixel-art más espectacular jamás creada.',
        boxartOverrideName: 'Street Fighter III 3rd Strike - Fight for the Future',
        maxPlayers: 2,
        multiplayerNote: 'Versus 2J',
      ),
      g(
        id: 'arc_dino',
        title: 'Cadillacs & Dinosaurs',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/cps1/dino.zip',
        sizeKb: 3072,
        genre: 'Acción',
        year: '1993',
        desc: 'Beat ’em up legendario para hasta 3 jugadores entre pandillas y dinosaurios.',
        boxartOverrideName: 'Cadillacs and Dinosaurs',
        maxPlayers: 3,
        multiplayerNote: 'Cooperativo hasta 3J',
      ),
      g(
        id: 'arc_punisher',
        title: 'The Punisher',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/cps1/punisher.zip',
        sizeKb: 3072,
        genre: 'Acción',
        year: '1993',
        desc: 'Frank Castle y Nick Fury limpian las calles contra Kingpin en cooperativo.',
        boxartOverrideName: 'The Punisher',
        maxPlayers: 2,
        multiplayerNote: 'Cooperativo 2J',
      ),
      g(
        id: 'arc_ffight',
        title: 'Final Fight',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/cps1/ffight.zip',
        sizeKb: 1536,
        genre: 'Acción',
        year: '1989',
        desc: 'Haggar, Cody y Guy rescatan Metro City en el clásico que definió los beat ’em ups.',
        boxartOverrideName: 'Final Fight',
        maxPlayers: 2,
        multiplayerNote: 'Cooperativo 2J',
      ),
      g(
        id: 'arc_garou',
        title: 'Garou: Mark of the Wolves',
        consoleId: 'arcade',
        fileName: 'fbneo_1_0_0_3_Parent/Parent games/neogeo/garou.zip',
        sizeKb: 76800,
        genre: 'Lucha',
        year: '1999',
        desc: 'La obra maestra final de SNK en Neo Geo: Just Defend, T.O.P. y animación sublime.',
        boxartOverrideName: 'Garou - Mark of the Wolves',
        maxPlayers: 2,
        multiplayerNote: 'Versus 2J',
      ),

      // ── Nintendo DS (Doble Pantalla + Táctil Real) ─────────────────────────
      g(
        id: 'nds_mkds',
        title: 'Mario Kart DS',
        consoleId: 'nds',
        archiveIdOverride: 'mario-kart-ds-usa-en-fr-de-es-it',
        fileName: 'Mario Kart DS (USA) (En,Fr,De,Es,It).nds',
        sizeKb: 32768,
        genre: 'Carreras',
        year: '2005',
        desc: '32 pistas clásicas y nuevas, snaking y batallas con Mario y compañía en español.',
        boxartOverrideName: 'Mario Kart DS (USA) (En,Fr,De,Es,It)',
      ),
      g(
        id: 'nds_pkmn_diamond',
        title: 'Pokémon Diamond Version',
        consoleId: 'nds',
        fileName: 'Pokemon - Diamond Version (USA) (Rev 5).nds',
        sizeKb: 65536,
        genre: 'RPG',
        year: '2007',
        desc: 'Explora la región de Sinnoh y descubre la leyenda de Dialga en Nintendo DS.',
        boxartOverrideName: 'Pokemon - Diamond Version (USA) (Rev 5)',
      ),
      g(
        id: 'nds_nsmb',
        title: 'New Super Mario Bros.',
        consoleId: 'nds',
        fileName: 'New Super Mario Bros. (USA, Australia).nds',
        sizeKb: 32768,
        genre: 'Plataformas',
        year: '2006',
        desc: 'Salta, crece con el Mega Champiñón y recorre 8 mundos en el clásico 2D de DS.',
        boxartOverrideName: 'New Super Mario Bros. (USA)',
      ),
      g(
        id: 'nds_sm64ds',
        title: 'Super Mario 64 DS',
        consoleId: 'nds',
        fileName: 'Super Mario 64 DS (USA, Australia) (Rev 1).nds',
        sizeKb: 16384,
        genre: 'Plataformas',
        year: '2004',
        desc: '150 estrellas y 4 personajes jugables (Yoshi, Mario, Luigi y Wario) en 3D.',
        boxartOverrideName: 'Super Mario 64 DS (USA)',
      ),
      g(
        id: 'nds_pkmn_black',
        title: 'Pokémon Black Version',
        consoleId: 'nds',
        fileName: 'Pokemon - Black Version (USA, Europe) (NDSi Enhanced).nds',
        sizeKb: 262144,
        genre: 'RPG',
        year: '2011',
        desc: 'Recorre Teselia, enfrenta a N y conquista la Liga con animaciones continuas.',
        boxartOverrideName: 'Pokemon - Black Version (USA, Europe)',
      ),
      g(
        id: 'nds_ml_bowser',
        title: "Mario & Luigi: Bowser's Inside Story",
        consoleId: 'nds',
        fileName: "Mario & Luigi - Bowser's Inside Story (USA) (En,Fr,Es).nds",
        sizeKb: 131072,
        genre: 'RPG',
        year: '2009',
        desc: 'Aventura RPG llena de humor en español alternando entre Bowser y los hermanos.',
        boxartOverrideName: "Mario & Luigi - Bowser's Inside Story (USA)",
      ),
      g(
        id: 'nds_pvz',
        title: 'Plants vs. Zombies',
        consoleId: 'nds',
        fileName: 'Plants vs. Zombies (USA).nds',
        sizeKb: 65536,
        genre: 'Estrategia',
        year: '2011',
        desc: 'Defiende tu jardín de hordas zombis tocando directo en pantalla.',
        boxartOverrideName: 'Plants vs. Zombies (USA)',
      ),
      g(
        id: 'nds_re_ds',
        title: 'Resident Evil: Deadly Silence',
        consoleId: 'nds',
        fileName: 'Resident Evil - Deadly Silence (USA).nds',
        sizeKb: 131072,
        genre: 'Acción',
        year: '2006',
        desc: 'El clásico de la mansión Spencer con mapa en doble pantalla y combates táctiles.',
        boxartOverrideName: 'Resident Evil - Deadly Silence (USA)',
      ),
      g(
        id: 'nds_layton',
        title: 'Professor Layton & the Curious Village',
        consoleId: 'nds',
        fileName: 'Professor Layton and the Curious Village (USA, Australia).nds',
        sizeKb: 65536,
        genre: 'Aventura',
        year: '2008',
        desc: 'Resuelve más de 130 acertijos interactivos en la misteriosa aldea de St. Mystere.',
        boxartOverrideName: 'Professor Layton and the Curious Village (USA)',
      ),
      g(
        id: 'nds_phoenix',
        title: 'Phoenix Wright: Justice for All',
        consoleId: 'nds',
        fileName: 'Phoenix Wright - Ace Attorney - Justice for All (USA).nds',
        sizeKb: 32768,
        genre: 'Aventura',
        year: '2007',
        desc: '¡Protesto! Investiga escenas del crimen y destruye testimonios en el juzgado.',
        boxartOverrideName: 'Phoenix Wright - Ace Attorney - Justice for All (USA)',
      ),
    ];
  }

  // ── Estado en memoria ──────────────────────────────────────────────────────

  bool _initialized = false;
  Directory? _baseDir;
  final Map<String, List<ArcadeGame>> _consoleCatalogs = {};
  final Set<String> _loadingConsoles = {};
  final Map<String, ArcadeDownloadState> _downloads = {};
  final Map<String, ArcadeGame> _downloadedGames = {};
  final Map<String, ArcadeGame> _favoriteGames = {};
  List<ArcadeGame> _recentGames = [];
  int _catalogVersion = 0;

  /// Versión estructural del catálogo (solo incrementa cuando cambia la lista
  /// de juegos, favoritos, descargados o estado inicio/fin de descarga — NUNCA
  /// en cada chunk de progreso). Permite memoizar filtros/ordenamientos O(N log N).
  int get catalogVersion => _catalogVersion;

  /// Notificador liviano exclusivo para ticks de progreso de descargas ROM.
  /// Evita reconstruir los catálogos de 22,000+ juegos de `ArcadeScreen` y
  /// `ArcadeConsoleModeScreen` en cada paquete de red.
  final ValueNotifier<int> downloadProgressNotifier = ValueNotifier<int>(0);

  @override
  void notifyListeners() {
    _catalogVersion++;
    super.notifyListeners();
  }

  List<ArcadeGame> get recentGames => List.unmodifiable(_recentGames);
  List<ArcadeGame> get downloadedGames =>
      List.unmodifiable(_downloadedGames.values);
  List<ArcadeGame> get favoriteGames =>
      List.unmodifiable(_favoriteGames.values);
  Set<String> get favoriteIds => _favoriteGames.keys.toSet();

  bool isFavorite(String gameId) => _favoriteGames.containsKey(gameId);

  Future<void> toggleFavorite(ArcadeGame game) async {
    await initialize();
    if (_favoriteGames.containsKey(game.id)) {
      _favoriteGames.remove(game.id);
    } else {
      _favoriteGames[game.id] = game;
    }
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _kFavoritesKey,
        jsonEncode(_favoriteGames.values.map((g) => g.toJson()).toList()),
      );
    } catch (_) {}
    notifyListeners();
  }

  int downloadedCountForConsole(String consoleId) =>
      _downloadedGames.values.where((g) => g.consoleId == consoleId).length;

  int downloadedBytesForConsole(String consoleId) {
    var total = 0;
    for (final g in _downloadedGames.values) {
      if (g.consoleId != consoleId) continue;
      final f = localRomFileSync(g);
      if (f != null && f.existsSync()) total += f.lengthSync();
    }
    return total;
  }

  bool isConsoleLoading(String consoleId) =>
      _loadingConsoles.contains(consoleId);

  ArcadeDownloadState downloadStateOf(String gameId) =>
      _downloads[gameId] ?? const ArcadeDownloadState();

  bool isDownloaded(ArcadeGame game) {
    if (_downloadedGames.containsKey(game.id)) return true;
    final f = localRomFileSync(game);
    return f != null && f.existsSync() && f.lengthSync() > 1024;
  }

  /// Comprobación O(1) en memoria (cero syscalls `existsSync`/`lengthSync`)
  /// para loops de filtrado y render de listas/cuadrículas en UI.
  bool isDownloadedFast(ArcadeGame game) => _downloadedGames.containsKey(game.id);

  int get totalDownloadedBytes {
    var total = 0;
    for (final g in _downloadedGames.values) {
      final f = localRomFileSync(g);
      if (f != null && f.existsSync()) {
        total += f.lengthSync();
      }
    }
    return total;
  }

  Future<void> initialize() async {
    if (_initialized) return;
    try {
      final docs = await getApplicationDocumentsDirectory();
      _baseDir = Directory(p.join(docs.path, 'inutix_arcade'));
      await Directory(p.join(_baseDir!.path, 'roms')).create(recursive: true);
      await Directory(p.join(_baseDir!.path, 'saves')).create(recursive: true);
      await Directory(p.join(_baseDir!.path, 'index')).create(recursive: true);

      // Limpiar copia legada incompleta de Burnout 3 (sin _EATrax0.xwb, 2222850048 B)
      // para liberar 2.1 GB y que se descargue la Redump XISO completa en Español.
      try {
        final legacyBurnout = File(
          p.join(_baseDir!.path, 'roms', 'xbox', 'Burnout 3 Takedown.iso'),
        );
        if (legacyBurnout.existsSync() && legacyBurnout.lengthSync() == 2222850048) {
          legacyBurnout.deleteSync();
        }
      } catch (_) {}

      final curatedById = <String, ArcadeGame>{
        for (final g in featuredClassics) g.id: g,
        for (final g in heavyClassics) g.id: g,
      };
      ArcadeGame reconcile(ArcadeGame g) => curatedById[g.id] ?? g;

      final sp = await SharedPreferences.getInstance();
      final rawRecent = sp.getString(_kRecentKey);
      if (rawRecent != null && rawRecent.isNotEmpty) {
        final list = jsonDecode(rawRecent);
        if (list is List) {
          _recentGames = list
              .whereType<Map>()
              .map((m) => reconcile(ArcadeGame.fromJson(Map<String, dynamic>.from(m))))
              .toList();
        }
      }

      final rawFav = sp.getString(_kFavoritesKey);
      if (rawFav != null && rawFav.isNotEmpty) {
        final decoded = jsonDecode(rawFav);
        if (decoded is List) {
          for (final item in decoded.whereType<Map>()) {
            final g = reconcile(ArcadeGame.fromJson(Map<String, dynamic>.from(item)));
            if (g.id.isNotEmpty) _favoriteGames[g.id] = g;
          }
        }
      }

      final rawDl = sp.getString(_kDownloadedMetaKey);
      if (rawDl != null && rawDl.isNotEmpty) {
        final decoded = jsonDecode(rawDl);
        if (decoded is List) {
          for (final item in decoded.whereType<Map>()) {
            final g = reconcile(ArcadeGame.fromJson(Map<String, dynamic>.from(item)));
            final f = localRomFileSync(g);
            if (f != null && f.existsSync() && f.lengthSync() > 1024) {
              _downloadedGames[g.id] = g;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[Arcade] init error: $e');
    }
    _initialized = true;
    notifyListeners();
    // `ArcadeBoxartCanvas` escucha directamente a `ArcadeBoxartIndex.instance`;
    // no re-notificar aquí evita bump innecesario de `_catalogVersion` y rebuild total.
    unawaited(ArcadeBoxartIndex.instance.ensureLoaded());
  }

  static String localRomFileName(ArcadeGame game) {
    // Arcade (FBAlpha/FBNeo) requiere el nombre corto exacto del .zip (ej. kof98.zip)
    if (game.consoleId == 'arcade') {
      return game.fileName.split('/').last.replaceAll(RegExp(r'[\\]'), '_');
    }
    final safeName = game.fileName.replaceAll(RegExp(r'[/\\]'), '_');
    // En la colección abierta `psxgames` cada juego vive en su propio
    // `archiveId` (ej. `psx_ctr`) con el mismo nombre `playstationdisc.chd`.
    // Prefijar con `archiveId` evita que dos juegos de PS1 se sobrescriban.
    if (game.consoleId == 'ps1' || safeName == 'playstationdisc.chd') {
      final safeArchive =
          game.archiveId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      return '${safeArchive}_$safeName';
    }
    return safeName;
  }

  /// Descarga silenciosamente los BIOS esenciales de Maquinitas (`neogeo.zip`,
  /// `qsound.zip`, `qsound_hle.zip` y `pgm.zip` si aplica) para que juegos Neo Geo,
  /// CPS-1/CPS-2 QSound y PGM arranquen sin pedir BIOS al usuario.
  Future<void> ensureArcadeBiosIfNeeded(ArcadeGame game) async {
    if (game.consoleId != 'arcade') return;
    await initialize();
    final dir = Directory(p.join(_baseDir!.path, 'roms', 'arcade'));
    if (!await dir.exists()) await dir.create(recursive: true);

    Future<void> fetchBios(String fileName, String url, int minBytes) async {
      final f = File(p.join(dir.path, fileName));
      if (f.existsSync() && f.lengthSync() >= minBytes) return;
      try {
        final resp = await http
            .get(Uri.parse(url), headers: const {'User-Agent': _ua})
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode == 200 && resp.bodyBytes.length >= minBytes) {
          await f.writeAsBytes(resp.bodyBytes, flush: true);
        }
      } catch (_) {}
    }

    final jobs = <Future<void>>[
      fetchBios(
        'neogeo.zip',
        'https://archive.org/download/fbneo-parent/fbneo_1_0_0_3_Parent/Parent%20games/neogeo/neogeo.zip',
        100000,
      ),
      fetchBios(
        'qsound.zip',
        'https://archive.org/download/mame-merged/mame-merged/qsound.zip',
        1024,
      ),
      fetchBios(
        'qsound_hle.zip',
        'https://archive.org/download/mame-merged/mame-merged/qsound_hle.zip',
        1024,
      ),
    ];

    final hint = '${game.fileName} ${game.id} ${game.title}'.toLowerCase();
    if (hint.contains('pgm') ||
        hint.contains('kov') ||
        hint.contains('knights of valour') ||
        hint.contains('dfront') ||
        hint.contains('demon front') ||
        hint.contains('martmast') ||
        hint.contains('martial masters') ||
        hint.contains('orlegend') ||
        hint.contains('oriental legend') ||
        hint.contains('ddp2')) {
      jobs.add(
        fetchBios(
          'pgm.zip',
          'https://archive.org/download/mame-merged/mame-merged/pgm.zip',
          500000,
        ),
      );
    }

    await Future.wait(jobs);
  }

  static const String bundledPs2BiosAsset = 'assets/bios/scph30001r.bin';
  static const String bundledPs2BiosFileName = 'scph30001r.bin';
  static const String bundledPs1BiosAsset = 'assets/bios/scph1001.bin';
  static const String bundledPs1BiosFileName = 'scph1001.bin';
  static const List<String> bundledNdsBiosFiles = [
    'bios7.bin',
    'bios9.bin',
    'firmware.bin',
  ];

  bool _isValidPs2BiosEntity(FileSystemEntity entity) {
    if (entity is! File) return false;
    final lower = p.basename(entity.path).toLowerCase();
    return lower.startsWith('scph') &&
        lower.endsWith('.bin') &&
        entity.lengthSync() > 1024;
  }

  /// Extrae un único archivo BIOS desde assets de forma atómica (`.tmp -> rename`).
  Future<bool> _extractBundledBiosFile({
    required AssetBundle bundle,
    required String assetPath,
    required File targetFile,
  }) async {
    final tmpFile = File('${targetFile.path}.tmp');
    try {
      final data = await bundle.load(assetPath);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      if (bytes.length <= 1024) {
        debugPrint(
          '[ArcadeBIOS] BIOS incluida inválida (${bytes.length} B): $assetPath',
        );
        return false;
      }
      await tmpFile.writeAsBytes(bytes, flush: true);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await tmpFile.rename(targetFile.path);
      return targetFile.existsSync() && targetFile.lengthSync() > 1024;
    } catch (e) {
      debugPrint('[ArcadeBIOS] Error extrayendo BIOS incluida ($assetPath): $e');
      try {
        if (await tmpFile.exists()) await tmpFile.delete();
      } catch (_) {}
      return false;
    }
  }

  /// Generaliza la extracción automática de BIOS incluidas (`assets/bios/`) para
  /// `ps2`, `ps1` y `nds`. Nunca sobrescribe una BIOS válida instalada por el usuario.
  /// Para consolas con `biosRequired == false` devuelve `true` de inmediato.
  Future<bool> ensureBundledBiosIfNeeded(
    ArcadeGame game, {
    Directory? systemDir,
    AssetBundle? bundle,
  }) async {
    final profile = ArcadeConsoleProfiles.byId(game.consoleId);
    if (!profile.biosRequired) return true;
    if (game.consoleId == 'ps2') {
      return ensureBundledPs2BiosIfNeeded(
        game,
        systemDir: systemDir,
        bundle: bundle,
      );
    }
    final targetSystemDir = systemDir ??
        Directory(
          p.join((await getApplicationSupportDirectory()).path, 'retro_system'),
        );
    final biosDir = profile.biosSubdir.isEmpty
        ? targetSystemDir
        : Directory(p.join(targetSystemDir.path, profile.biosSubdir));
    if (!await biosDir.exists()) {
      await biosDir.create(recursive: true);
    }
    final activeBundle = bundle ?? rootBundle;
    if (game.consoleId == 'ps1') {
      for (final entity in biosDir.listSync()) {
        if (_isValidPs2BiosEntity(entity)) return true;
      }
      return _extractBundledBiosFile(
        bundle: activeBundle,
        assetPath: bundledPs1BiosAsset,
        targetFile: File(p.join(biosDir.path, bundledPs1BiosFileName)),
      );
    }
    if (game.consoleId == 'nds') {
      var allOk = true;
      for (final name in bundledNdsBiosFiles) {
        final target = File(p.join(biosDir.path, name));
        if (target.existsSync() && target.lengthSync() > 1024) {
          continue;
        }
        final ok = await _extractBundledBiosFile(
          bundle: activeBundle,
          assetPath: 'assets/bios/$name',
          targetFile: target,
        );
        if (!ok) allOk = false;
      }
      return allOk;
    }
    return true;
  }

  /// Extrae la BIOS PS2 incluida (`assets/bios/scph30001r.bin`) hacia
  /// `<systemDir>/pcsx2/bios/scph30001r.bin` únicamente si no existe ninguna
  /// BIOS `scph*.bin` válida (>1 KB) en ese directorio. Nunca sobrescribe una
  /// BIOS válida instalada previamente por el usuario.
  Future<bool> ensureBundledPs2BiosIfNeeded(
    ArcadeGame game, {
    Directory? systemDir,
    AssetBundle? bundle,
    String assetPath = bundledPs2BiosAsset,
    String fileName = bundledPs2BiosFileName,
  }) async {
    if (game.consoleId != 'ps2') return true;
    final lowerName = fileName.toLowerCase();
    if (!lowerName.startsWith('scph') || !lowerName.endsWith('.bin')) {
      return false;
    }
    final targetSystemDir = systemDir ??
        Directory(
          p.join((await getApplicationSupportDirectory()).path, 'retro_system'),
        );
    final biosDir = Directory(p.join(targetSystemDir.path, 'pcsx2', 'bios'));
    if (!await biosDir.exists()) {
      await biosDir.create(recursive: true);
    }
    for (final entity in biosDir.listSync()) {
      if (_isValidPs2BiosEntity(entity)) {
        return true;
      }
    }
    final targetFile = File(p.join(biosDir.path, fileName));
    final ok = await _extractBundledBiosFile(
      bundle: bundle ?? rootBundle,
      assetPath: assetPath,
      targetFile: targetFile,
    );
    return ok && _isValidPs2BiosEntity(targetFile);
  }

  /// Verifica y prepara BIOS PS2 (`scph*.bin`) y `GameIndex.yaml` siguiendo el
  /// patrón de [ensureArcadeBiosIfNeeded]. Si se indica [filePath], valida que
  /// sea una `scph*.bin` (>1 KB) y la copia a `<systemDir>/pcsx2/bios/`. No
  /// descarga BIOS con derechos de autor: devuelve `false` si no existe ninguna
  /// `scph*.bin` válida para mostrar error explícito.
  Future<bool> ensurePs2BiosIfNeeded(
    ArcadeGame game, {
    Directory? romDir,
    Directory? systemDir,
    String? filePath,
  }) async {
    if (game.consoleId != 'ps2') return true;
    Directory targetRomDir;
    if (romDir != null) {
      targetRomDir = romDir;
    } else {
      await initialize();
      targetRomDir = Directory(p.join(_baseDir!.path, 'roms', 'ps2'));
    }

    Directory? biosDir;
    Directory? resDir;
    if (systemDir != null) {
      final ps2Sys = Directory(p.join(systemDir.path, 'pcsx2'));
      biosDir = Directory(p.join(ps2Sys.path, 'bios'));
      resDir = Directory(p.join(ps2Sys.path, 'resources'));
      if (!await biosDir.exists()) await biosDir.create(recursive: true);
      if (!await resDir.exists()) await resDir.create(recursive: true);
    }

    var foundBios = false;
    final trimmedPath = filePath?.trim() ?? '';
    if (trimmedPath.isNotEmpty) {
      final picked = File(trimmedPath);
      if (!picked.existsSync() || !_isValidPs2BiosEntity(picked)) {
        return false;
      }
      foundBios = true;
      if (biosDir != null) {
        final dst = File(p.join(biosDir.path, p.basename(picked.path)));
        final sameFile =
            p.normalize(picked.absolute.path) == p.normalize(dst.absolute.path);
        if (!sameFile &&
            (!dst.existsSync() || dst.lengthSync() != picked.lengthSync())) {
          await picked.copy(dst.path);
        }
      }
    }

    if (!foundBios && biosDir != null && await biosDir.exists()) {
      for (final entity in biosDir.listSync()) {
        if (_isValidPs2BiosEntity(entity)) {
          foundBios = true;
          break;
        }
      }
    }

    if (await targetRomDir.exists()) {
      for (final entity in targetRomDir.listSync()) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final lower = name.toLowerCase();
        if (_isValidPs2BiosEntity(entity)) {
          foundBios = true;
          if (biosDir != null) {
            final dst = File(p.join(biosDir.path, name));
            if (!dst.existsSync() || dst.lengthSync() != entity.lengthSync()) {
              await entity.copy(dst.path);
            }
          }
        } else if (lower == 'gameindex.yaml' && resDir != null) {
          final dst = File(p.join(resDir.path, 'GameIndex.yaml'));
          if (!dst.existsSync() || dst.lengthSync() != entity.lengthSync()) {
            await entity.copy(dst.path);
          }
        }
      }
    }

    return foundBios;
  }

  File? localRomFileSync(ArcadeGame game) {
    if (_baseDir == null) return null;
    return File(
      p.join(_baseDir!.path, 'roms', game.consoleId, localRomFileName(game)),
    );
  }

  Future<File> localRomFile(ArcadeGame game) async {
    await initialize();
    final dir = Directory(p.join(_baseDir!.path, 'roms', game.consoleId));
    if (!await dir.exists()) await dir.create(recursive: true);
    return File(p.join(dir.path, localRomFileName(game)));
  }

  Future<File> saveStateFile(String gameId) async {
    await initialize();
    final safe = gameId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return File(p.join(_baseDir!.path, 'saves', '$safe.state'));
  }

  Future<bool> hasSaveState(String gameId) async {
    final f = await saveStateFile(gameId);
    return f.existsSync() && f.lengthSync() > 0;
  }

  // ── Catálogo dinámico por consola (Archive.org) ────────────────────────────

  List<ArcadeGame> cachedGamesForConsole(String consoleId) =>
      _consoleCatalogs[consoleId] ?? const [];

  /// Fusiona múltiples listas de juegos provenientes de colecciones Archive.org,
  /// deduplica por `id` y por `title + fileName` (priorizando Español > USA/Mundo
  /// > resto) y ordena alfabéticamente por título.
  static List<ArcadeGame> mergeArchiveGames(
    List<List<ArcadeGame>> collections,
  ) {
    int regionRank(ArcadeGame g) {
      if (g.isSpanish) return 0;
      if (g.region == 'USA' || g.region == 'Mundo') return 1;
      return 2;
    }

    final merged = <ArcadeGame>[];
    final idToIndex = <String, int>{};
    final keyToIndex = <String, int>{};

    for (final list in collections) {
      for (final game in list) {
        final idKey = game.id.trim().toLowerCase();
        final titleFileKey =
            '${game.title.trim().toLowerCase()}|${game.fileName.trim().toLowerCase()}';
        final existingIdx = (idKey.isNotEmpty ? idToIndex[idKey] : null) ??
            keyToIndex[titleFileKey];
        if (existingIdx != null) {
          if (regionRank(game) < regionRank(merged[existingIdx])) {
            merged[existingIdx] = game;
            if (idKey.isNotEmpty) idToIndex[idKey] = existingIdx;
            keyToIndex[titleFileKey] = existingIdx;
          }
          continue;
        }
        final idx = merged.length;
        merged.add(game);
        if (idKey.isNotEmpty) idToIndex[idKey] = idx;
        keyToIndex[titleFileKey] = idx;
      }
    }

    merged.sort((a, b) {
      final cmp = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      return cmp != 0 ? cmp : a.title.compareTo(b.title);
    });
    return merged;
  }

  Future<List<ArcadeGame>> loadConsoleCatalog(
    String consoleId, {
    bool forceRefresh = false,
  }) async {
    await initialize();
    final console = consoleById(consoleId);
    final archiveIds = console.effectiveArchiveIds;
    if (archiveIds.isEmpty) {
      final list = heavyClassics
          .where((g) => g.consoleId == consoleId.toLowerCase())
          .toList();
      _consoleCatalogs[consoleId] = list;
      return list;
    }
    if (!forceRefresh && _consoleCatalogs.containsKey(consoleId)) {
      return _consoleCatalogs[consoleId]!;
    }
    if (_loadingConsoles.contains(consoleId)) {
      return _consoleCatalogs[consoleId] ?? const [];
    }

    _loadingConsoles.add(consoleId);

    try {
      final cacheFile =
          File(p.join(_baseDir!.path, 'index', '${console.id}_v4_es.json'));

      // 1) Índice en disco (válido 7 días): decodifica en isolate sin disparar
      // rebuild intermedio de carga ni bloquear el hilo UI.
      if (!forceRefresh && await cacheFile.exists()) {
        final stat = await cacheFile.stat();
        if (DateTime.now().difference(stat.modified) <
            const Duration(days: 7)) {
          final raw = await cacheFile.readAsString();
          final parsed = await Isolate.run(() => _decodeCachedCatalogJson(raw));
          if (parsed.isNotEmpty) {
            _consoleCatalogs[consoleId] = parsed;
            _loadingConsoles.remove(consoleId);
            unawaited(ArcadeBoxartIndex.instance.ensureLoaded());
            notifyListeners();
            return parsed;
          }
        }
      }

      // 2) Cache ausente o expirada: notificar estado de carga antes de red.
      notifyListeners();
      await ArcadeBoxartIndex.instance.ensureLoaded();

      // 3) Descargar índice real desde Archive.org
      if (console.id == 'ps1') {
        final uri = Uri.parse(
          'https://archive.org/advancedsearch.php'
          '?q=collection%3Apsxgames+AND+identifier%3Apsx_*'
          '&fl[]=identifier&fl[]=title&fl[]=item_size'
          '&sort[]=downloads+desc&rows=1200&output=json',
        );
        final res = await http
            .get(uri, headers: const {'User-Agent': _ua})
            .timeout(const Duration(seconds: 22));
        if (res.statusCode == 200) {
          final games = parseArchivePsxSearchJson(res.body, console);
          _consoleCatalogs[consoleId] = games;
          try {
            await cacheFile.writeAsString(
              jsonEncode(games.map((g) => g.toJson()).toList()),
            );
          } catch (_) {}
          _loadingConsoles.remove(consoleId);
          notifyListeners();
          return games;
        }
      } else {
        final batches = await Future.wait(
          archiveIds.map((archiveId) async {
            try {
              final uri = Uri.parse(
                  'https://archive.org/metadata/$archiveId/files');
              final res = await http
                  .get(uri, headers: const {'User-Agent': _ua})
                  .timeout(const Duration(seconds: 22));
              if (res.statusCode == 200) {
                return parseArchiveFilesJson(
                  res.body,
                  console,
                  archiveIdOverride: archiveId,
                );
              }
            } catch (e) {
              debugPrint(
                  '[Arcade] loadConsoleCatalog($consoleId/$archiveId) error: $e');
            }
            return const <ArcadeGame>[];
          }),
        );
        if (console.isHeavyPlatform) {
          final verifiedClassics = heavyClassics
              .where((g) => g.consoleId == console.id && !g.isPendingRom)
              .toList();
          if (verifiedClassics.isNotEmpty) {
            batches.add(verifiedClassics);
          }
        }
        var games = mergeArchiveGames(batches);
        if (games.isNotEmpty) {
          // En SNES fusionamos la compilación pública de 600+ traducciones al Español
          // (HTTP 200 directo) reemplazando duplicados en inglés y preservando carátulas HD.
          if (console.id == 'snes') {
            try {
              final esUri = Uri.parse(
                'https://archive.org/metadata/romhackingespanasnes-spa/files',
              );
              final esRes = await http
                  .get(esUri, headers: const {'User-Agent': _ua})
                  .timeout(const Duration(seconds: 15));
              if (esRes.statusCode == 200) {
                final esGames = parseArchiveFilesJson(
                  esRes.body,
                  console,
                  archiveIdOverride: 'romhackingespanasnes-spa',
                  forceSpanish: true,
                );
                if (esGames.isNotEmpty) {
                  final byKey = <String, ArcadeGame>{
                    for (final g in games) g.title.toLowerCase(): g,
                  };
                  for (final es in esGames) {
                    final k = es.title.toLowerCase();
                    final existing = byKey[k];
                    byKey[k] = existing != null
                        ? ArcadeGame(
                            id: es.id,
                            title: es.title,
                            consoleId: es.consoleId,
                            fileName: es.fileName,
                            archiveId: es.archiveId,
                            sizeBytes: es.sizeBytes,
                            genre: es.genre,
                            year: existing.year,
                            region: 'Español',
                            description: existing.description,
                            boxartUrl: existing.boxartUrl,
                            maxPlayers: es.maxPlayers,
                            multiplayerNote: es.multiplayerNote,
                          )
                        : es;
                  }
                  games = byKey.values.toList()
                    ..sort((a, b) {
                      final ra = a.isSpanish
                          ? 0
                          : (a.region == 'USA' || a.region == 'Mundo' ? 1 : 2);
                      final rb = b.isSpanish
                          ? 0
                          : (b.region == 'USA' || b.region == 'Mundo' ? 1 : 2);
                      if (ra != rb) return ra.compareTo(rb);
                      return a.title.compareTo(b.title);
                    });
                }
              }
            } catch (_) {}
          }
          _consoleCatalogs[consoleId] = games;
          try {
            await cacheFile.writeAsString(
              jsonEncode(games.map((g) => g.toJson()).toList()),
            );
          } catch (_) {}
          _loadingConsoles.remove(consoleId);
          notifyListeners();
          return games;
        }
        final fallback = heavyClassics
            .where((g) => g.consoleId == consoleId.toLowerCase())
            .toList();
        if (fallback.isNotEmpty) {
          _consoleCatalogs[consoleId] = fallback;
          _loadingConsoles.remove(consoleId);
          notifyListeners();
          return fallback;
        }
      }
    } catch (e) {
      debugPrint('[Arcade] loadConsoleCatalog($consoleId) error: $e');
      final fallback = heavyClassics
          .where((g) => g.consoleId == consoleId.toLowerCase())
          .toList();
      if (fallback.isNotEmpty) {
        _consoleCatalogs[consoleId] = fallback;
        _loadingConsoles.remove(consoleId);
        notifyListeners();
        return fallback;
      }
    }

    _loadingConsoles.remove(consoleId);
    notifyListeners();
    return _consoleCatalogs[consoleId] ?? const [];
  }

  /// Parsea la lista de archivos de Archive.org, filtra betas/protos/basura
  /// y deduplica revisiones priorizando Español > World/USA > Europe.
  static List<ArcadeGame> parseArchiveFilesJson(
    String rawJson,
    ArcadeConsole console, {
    String? archiveIdOverride,
    bool forceSpanish = false,
  }) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return const [];
    final files = decoded['result'];
    if (files is! List) return const [];

    final badRe = RegExp(
      r'\((?:beta|proto|demo|sample|pirate|unl|aftermarket|virtual console|switch online|arcade|kiosk|test program|bios)\b|'
      r'\[(?:b\d*|h\d*|t\d*|o\d*|f\d*|demo)\]|'
      r'\b(?:campaign soft|testfire|pre-launch|amiibo tap|netflix|youtube|hulu|crunchyroll|amazon instant|nintendo tvii)\b',
      caseSensitive: false,
    );

    const arcadeBiosZips = <String>{
      'neogeo.zip',
      'qsound.zip',
      'pgm.zip',
      'skns.zip',
      'ym2608.zip',
      'cpzn1.zip',
      'cpzn2.zip',
      'decocass.zip',
      'isgsm.zip',
      'megaplay.zip',
      'megatech.zip',
      'nss.zip',
      'playch10.zip',
      'stvbios.zip',
      'taitofx1.zip',
      'tps.zip',
    };
    final maxAllowedBytes = maxAllowedBytesForConsole(console.id);

    final bestByTitle = <String, (int, ArcadeGame)>{};
    for (final raw in files) {
      if (raw is! Map) continue;
      final name = (raw['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      final isArcade = console.id == 'arcade';
      if (name.contains('/') && !isArcade) continue;
      final lower = name.toLowerCase();
      if (!console.extensions.any((ext) => lower.endsWith(ext))) continue;
      if (badRe.hasMatch(name)) continue;

      final baseLower = name.contains('/') ? lower.split('/').last : lower;
      if (isArcade && arcadeBiosZips.contains(baseLower)) continue;

      final size = int.tryParse((raw['size'] ?? '0').toString()) ?? 0;
      if (size < 4096 || size > maxAllowedBytes) continue;

      String? arcadeExactBoxart;
      String cleanTitle;
      if (isArcade) {
        arcadeExactBoxart =
            ArcadeBoxartIndex.instance.resolveArcadeRomExact(name);
        cleanTitle =
            ArcadeBoxartIndex.instance.resolveArcadeDisplayTitle(name) ??
                cleanDisplayTitle(name);
      } else {
        cleanTitle = cleanDisplayTitle(name);
      }
      if (cleanTitle.length < 2) continue;

      // Prioridad regional: Español nativo > Multi-idioma con Español > World/USA > Europe > Japan
      int priority = 5;
      final hasExactEs = forceSpanish || _spanishTagRe.hasMatch(name);
      final hasMultiEs = !hasExactEs && _spanishMultiLangRe.hasMatch(name);
      if (hasExactEs) {
        priority = 0;
      } else if (hasMultiEs) {
        priority = 1;
      } else if (lower.contains('(usa, europe)') || lower.contains('(world)')) {
        priority = 2;
      } else if (lower.contains('(usa)') || lower.contains('(u)')) {
        priority = 3;
      } else if (lower.contains('(europe)') || lower.contains('(e)')) {
        priority = 4;
      } else if (lower.contains('(japan)') || lower.contains('(j)')) {
        priority = 6;
      }

      final key = cleanTitle.toLowerCase();
      final existing = bestByTitle[key];
      if (existing != null && existing.$1 <= priority) continue;

      final id =
          '${console.id}_${key.replaceAll(RegExp(r'[^a-z0-9]+'), '_')}';
      final inferredGenre = inferGenre(cleanTitle);
      final inferredPlayers =
          inferMaxPlayers(console.id, cleanTitle, inferredGenre);
      final resolvedRegion = forceSpanish ? 'Español' : extractRegion(name);
      final boxartBase = forceSpanish
          ? '$cleanTitle (USA)'
          : (arcadeExactBoxart ?? name);
      bestByTitle[key] = (
        priority,
        ArcadeGame(
          id: id,
          title: cleanTitle,
          consoleId: console.id,
          fileName: name,
          archiveId: archiveIdOverride ?? console.archiveId,
          sizeBytes: size,
          genre: inferredGenre,
          region: resolvedRegion,
          boxartUrl: buildLibretroBoxartUrl(
            console.libretroRepo,
            boxartBase,
          ),
          maxPlayers: inferredPlayers,
          multiplayerNote: inferMultiplayerNote(
            console.id,
            cleanTitle,
            inferredPlayers,
            inferredGenre,
          ),
        ),
      );
    }

    final list = bestByTitle.values.map((e) => e.$2).toList()
      ..sort((a, b) {
        final ra = a.isSpanish
            ? 0
            : (a.region == 'USA' || a.region == 'Mundo' ? 1 : 2);
        final rb = b.isSpanish
            ? 0
            : (b.region == 'USA' || b.region == 'Mundo' ? 1 : 2);
        if (ra != rb) return ra.compareTo(rb);
        return a.title.compareTo(b.title);
      });
    return list;
  }

  /// Parsea el catálogo abierto de PlayStation 1 (`collection:psxgames`,
  /// ítems `psx_*` que sirven `playstationdisc.chd` directo sin login).
  static List<ArcadeGame> parseArchivePsxSearchJson(
    String rawJson,
    ArcadeConsole console,
  ) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return const [];
    final response = decoded['response'];
    if (response is! Map) return const [];
    final docs = response['docs'];
    if (docs is! List) return const [];

    final skipIdRe = RegExp(
      r'^(?:psx_crash$|psx_redump|psx_playstation_romset|psx_chd_torrent|psx_extreme|psx_demo|psx_bios|psx_magazine)',
      caseSensitive: false,
    );
    final badTitleRe = RegExp(
      r'\b(demo|beta|proto|sample|sampler|magazine|interactive\s+cd|kiosk|test\s+disc|bios|romset|redump|torrent|pack)\b',
      caseSensitive: false,
    );

    final seenTitles = <String>{};
    final out = <ArcadeGame>[];
    for (final raw in docs) {
      if (raw is! Map) continue;
      final identifier = (raw['identifier'] ?? '').toString().trim();
      if (!identifier.toLowerCase().startsWith('psx_')) continue;
      if (skipIdRe.hasMatch(identifier)) continue;

      final rawTitle = (raw['title'] ?? '').toString().trim();
      if (rawTitle.isEmpty || badTitleRe.hasMatch(rawTitle)) continue;

      // Limpia prefijos/sufijos comunes en Archive.org Console Living Room
      var cleanTitle = rawTitle
          .replaceAll(RegExp(r'\s*\((?:USA|Europe|Japan|World|Rev\s*\d+|Disc\s*\d+|En,[^)]*)\)', caseSensitive: false), '')
          .replaceAll(RegExp(r'\s*\[[^\]]*\]'), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (cleanTitle.length < 2) continue;
      final key = cleanTitle.toLowerCase();
      if (!seenTitles.add(key)) continue;

      final itemSize = (raw['item_size'] as num?)?.toInt() ?? 0;
      // Archive.org guarda BIN/CUE + metadatos + playstationdisc.chd (~50% del item_size)
      final estimatedChdBytes =
          itemSize > 0 ? (itemSize ~/ 2).clamp(20 * 1024 * 1024, 650 * 1024 * 1024) : 250 * 1024 * 1024;
      final boxartBase = '$cleanTitle (USA)';
      final inferredGenre = inferGenre(cleanTitle);
      final inferredPlayers =
          inferMaxPlayers(console.id, cleanTitle, inferredGenre);
      out.add(
        ArcadeGame(
          id: 'ps1_${identifier.toLowerCase()}',
          title: cleanTitle,
          consoleId: console.id,
          fileName: 'playstationdisc.chd',
          archiveId: identifier,
          sizeBytes: estimatedChdBytes,
          genre: inferredGenre,
          region: extractRegion(rawTitle.contains('(') ? rawTitle : '(USA)'),
          boxartUrl: buildLibretroBoxartUrl(console.libretroRepo, boxartBase),
          maxPlayers: inferredPlayers,
          multiplayerNote: inferMultiplayerNote(
            console.id,
            cleanTitle,
            inferredPlayers,
            inferredGenre,
          ),
        ),
      );
    }
    return out;
  }

  static String inferGenre(String title) {
    final l = title.toLowerCase();
    // 1. Carreras
    if (l.contains('mario kart') ||
        l.contains('f-zero') ||
        l.contains('need for speed') ||
        l.contains('gran turismo') ||
        l.contains('crash team racing') ||
        l.contains('crash nitro') ||
        l.contains('diddy kong racing') ||
        l.contains('racing') ||
        l.contains('racer') ||
        l.contains('rally') ||
        l.contains('grand prix') ||
        l.contains('ridge racer') ||
        l.contains('outrun') ||
        l.contains('out run') ||
        l.contains('midnight club') ||
        l.contains('burnout') ||
        l.contains('wipeout') ||
        l.contains('cruis\'n') ||
        l.contains('top gear') ||
        l.contains('road rash') ||
        l.contains('micro machines') ||
        l.contains('excitebike') ||
        l.contains('motocross') ||
        l.contains('formula 1') ||
        l.contains('f1 ') ||
        l.contains('nascar') ||
        l.contains('kart') ||
        l.contains('speedway') ||
        l.contains('drift') ||
        l.contains('daytona') ||
        l.contains('sega rally') ||
        l.contains('initial d') ||
        l.contains('test drive') ||
        l.contains('super off road') ||
        l.contains('wave race') ||
        l.contains('rc pro') ||
        l.contains('driver')) {
      return 'Carreras';
    }
    // 2. Peleas / Beat 'em Up
    if (l.contains('street fighter') ||
        l.contains('mortal kombat') ||
        l.contains('king of fighters') ||
        l.contains('smash') ||
        l.contains('tekken') ||
        l.contains('fatal fury') ||
        l.contains('samurai shodown') ||
        l.contains('art of fighting') ||
        l.contains('garou') ||
        l.contains('last blade') ||
        l.contains('darkstalkers') ||
        l.contains('vampire savior') ||
        l.contains('marvel vs') ||
        l.contains('x-men vs') ||
        l.contains('capcom vs') ||
        l.contains('snk vs') ||
        l.contains('svc chaos') ||
        l.contains('killer instinct') ||
        l.contains('soul blade') ||
        l.contains('soulcalibur') ||
        l.contains('virtua fighter') ||
        l.contains('bloody roar') ||
        l.contains('guilty gear') ||
        l.contains('dead or alive') ||
        l.contains('dragon ball') ||
        l.contains('budokai') ||
        l.contains('tenkaichi') ||
        l.contains('naruto') ||
        l.contains('bleach') ||
        l.contains('streets of rage') ||
        l.contains('double dragon') ||
        l.contains('final fight') ||
        l.contains('cadillacs') ||
        l.contains('captain commando') ||
        l.contains('golden axe') ||
        l.contains('river city') ||
        l.contains('battletoads') ||
        l.contains('turtles in time') ||
        l.contains('teenage mutant ninja') ||
        l.contains('simpsons') ||
        l.contains('x-men') ||
        l.contains('punisher') ||
        l.contains('alien vs') ||
        l.contains('knights of the round') ||
        l.contains('sengoku') ||
        l.contains('world heroes') ||
        l.contains('power stone') ||
        l.contains('fighting') ||
        l.contains('fighter') ||
        l.contains('kombat') ||
        l.contains('brawl') ||
        l.contains('karate') ||
        l.contains('kung fu') ||
        l.contains('wrestle') ||
        l.contains('wwf') ||
        l.contains('wcw') ||
        l.contains('wwe') ||
        l.contains('smackdown') ||
        l.contains('ufc') ||
        l.contains('punch-out') ||
        l.contains('punch out') ||
        l.contains('boxing')) {
      return 'Peleas';
    }
    // 3. Aventura / RPG
    if (l.contains('pokemon') ||
        l.contains('pokémon') ||
        l.contains('zelda') ||
        l.contains('final fantasy') ||
        l.contains('chrono') ||
        l.contains('dragon quest') ||
        l.contains('dragon warrior') ||
        l.contains('fire emblem') ||
        l.contains('golden sun') ||
        l.contains('earthbound') ||
        l.contains('mother ') ||
        l.contains('breath of fire') ||
        l.contains('castlevania') ||
        l.contains('harvest moon') ||
        l.contains('kingdom hearts') ||
        l.contains('persona') ||
        l.contains('shin megami') ||
        l.contains('suikoden') ||
        l.contains('xenogears') ||
        l.contains('vagrant story') ||
        l.contains('legend of dragoon') ||
        l.contains('legend of mana') ||
        l.contains('secret of mana') ||
        l.contains('trials of mana') ||
        l.contains('seiken densetsu') ||
        l.contains('tales of ') ||
        l.contains('star ocean') ||
        l.contains('wild arms') ||
        l.contains('grandia') ||
        l.contains('lunar') ||
        l.contains('lufia') ||
        l.contains('phantasy star') ||
        l.contains('shining force') ||
        l.contains('monster hunter') ||
        l.contains('digimon') ||
        l.contains('yu-gi-oh') ||
        l.contains('yugioh') ||
        l.contains('mario & luigi') ||
        l.contains('paper mario') ||
        l.contains('super mario rpg') ||
        l.contains('phoenix wright') ||
        l.contains('ace attorney') ||
        l.contains('professor layton') ||
        l.contains('animal crossing') ||
        l.contains('tomb raider') ||
        l.contains('legacy of kain') ||
        l.contains('soul reaver') ||
        l.contains('parasite eve') ||
        l.contains('valkyrie profile') ||
        l.contains('tactics ogre') ||
        l.contains('disgaea') ||
        l.contains('ys ') ||
        l.contains('alundra') ||
        l.contains('illusion of gaia') ||
        l.contains('terranigma') ||
        l.contains('rpg') ||
        l.contains('quest') ||
        l.contains('chronicle') ||
        l.contains('fantasy') ||
        l.contains('adventure')) {
      return 'Aventura / RPG';
    }
    // 4. Deportes
    if (l.contains('fifa') ||
        l.contains('winning eleven') ||
        l.contains('pro evolution') ||
        l.contains('pes ') ||
        l.contains('iss ') ||
        l.contains('superstar soccer') ||
        l.contains('soccer') ||
        l.contains('football') ||
        l.contains('futbol') ||
        l.contains('nba') ||
        l.contains('basketball') ||
        l.contains('nfl') ||
        l.contains('madden') ||
        l.contains('nhl') ||
        l.contains('hockey') ||
        l.contains('mlb') ||
        l.contains('baseball') ||
        l.contains('tennis') ||
        l.contains('golf') ||
        l.contains('tony hawk') ||
        l.contains('skate') ||
        l.contains('snowboard') ||
        l.contains('ssx') ||
        l.contains('olympic') ||
        l.contains('track & field') ||
        l.contains('windjammers') ||
        l.contains('sidekicks') ||
        l.contains('tecmo bowl') ||
        l.contains('volleyball') ||
        l.contains('bowling') ||
        l.contains('fishing') ||
        l.contains('billiards') ||
        l.contains('pool')) {
      return 'Deportes';
    }
    // 5. Plataformas
    if (l.contains('mario') ||
        l.contains('sonic') ||
        l.contains('donkey kong') ||
        l.contains('kirby') ||
        l.contains('yoshi') ||
        l.contains('wario') ||
        l.contains('rayman') ||
        l.contains('aladdin') ||
        l.contains('lion king') ||
        l.contains('crash') ||
        l.contains('spyro') ||
        l.contains('banjo') ||
        l.contains('conker') ||
        l.contains('klonoa') ||
        l.contains('ape escape') ||
        l.contains('oddworld') ||
        l.contains('gex') ||
        l.contains('earthworm jim') ||
        l.contains('boogerman') ||
        l.contains('ristar') ||
        l.contains('ducktales') ||
        l.contains('chip \'n dale') ||
        l.contains('mickey') ||
        l.contains('donald') ||
        l.contains('tiny toon') ||
        l.contains('looney tunes') ||
        l.contains('adventure island') ||
        l.contains('wonder boy') ||
        l.contains('bonk') ||
        l.contains('bubsy') ||
        l.contains('joe & mac') ||
        l.contains('prehistorik') ||
        l.contains('prince of persia') ||
        l.contains('flashback') ||
        l.contains('another world') ||
        l.contains('daxter') ||
        l.contains('ratchet') ||
        l.contains('locoroco') ||
        l.contains('tomba') ||
        l.contains('pandemonium') ||
        l.contains('croc') ||
        l.contains('chameleon twist') ||
        l.contains('giana')) {
      return 'Plataformas';
    }
    // 6. Estrategia / Puzzle
    if (l.contains('tetris') ||
        l.contains('puzzle') ||
        l.contains('puyo') ||
        l.contains('dr. mario') ||
        l.contains('columns') ||
        l.contains('arkanoid') ||
        l.contains('bust-a-move') ||
        l.contains('bust a move') ||
        l.contains('bubble bobble') ||
        l.contains('bomberman') ||
        l.contains('pac-man') ||
        l.contains('pacman') ||
        l.contains('lemmings') ||
        l.contains('advance wars') ||
        l.contains('command & conquer') ||
        l.contains('warcraft') ||
        l.contains('starcraft') ||
        l.contains('civilization') ||
        l.contains('simcity') ||
        l.contains('chess') ||
        l.contains('mahjong') ||
        l.contains('monopoly') ||
        l.contains('mario party') ||
        l.contains('lumines') ||
        l.contains('patapon') ||
        l.contains('brain age') ||
        l.contains('picross') ||
        l.contains('lode runner') ||
        l.contains('dig dug') ||
        l.contains('qix')) {
      return 'Puzzle / Estrategia';
    }
    // 7. Acción / Disparos
    if (l.contains('metroid') ||
        l.contains('contra') ||
        l.contains('mega man') ||
        l.contains('megaman') ||
        l.contains('metal slug') ||
        l.contains('metal gear') ||
        l.contains('star fox') ||
        l.contains('starfox') ||
        l.contains('goldeneye') ||
        l.contains('perfect dark') ||
        l.contains('doom') ||
        l.contains('quake') ||
        l.contains('duke nukem') ||
        l.contains('turok') ||
        l.contains('resident evil') ||
        l.contains('silent hill') ||
        l.contains('dino crisis') ||
        l.contains('grand theft auto') ||
        l.contains('gta') ||
        l.contains('god of war') ||
        l.contains('devil may cry') ||
        l.contains('ninja gaiden') ||
        l.contains('shinobi') ||
        l.contains('strider') ||
        l.contains('ghouls') ||
        l.contains('ghosts \'n') ||
        l.contains('gunstar') ||
        l.contains('shock troopers') ||
        l.contains('sunset riders') ||
        l.contains('wild guns') ||
        l.contains('twisted metal') ||
        l.contains('syphon filter') ||
        l.contains('medal of honor') ||
        l.contains('call of duty') ||
        l.contains('spider-man') ||
        l.contains('batman') ||
        l.contains('star wars') ||
        l.contains('007') ||
        l.contains('gradius') ||
        l.contains('r-type') ||
        l.contains('darius') ||
        l.contains('raiden') ||
        l.contains('galaga') ||
        l.contains('1942') ||
        l.contains('1943') ||
        l.contains('1944') ||
        l.contains('blazing star') ||
        l.contains('pulstar') ||
        l.contains('strikers 1945') ||
        l.contains('dodonpachi') ||
        l.contains('ikaruga') ||
        l.contains('einhander') ||
        l.contains('ace combat') ||
        l.contains('after burner') ||
        l.contains('space harrier') ||
        l.contains('robotron') ||
        l.contains('smash tv') ||
        l.contains('gauntlet') ||
        l.contains('medievil') ||
        l.contains('tenchu') ||
        l.contains('splatterhouse') ||
        l.contains('robocop') ||
        l.contains('terminator') ||
        l.contains('rambo') ||
        l.contains('shooter') ||
        l.contains('strike') ||
        l.contains('commando') ||
        l.contains('soldier') ||
        l.contains('war') ||
        l.contains('gun') ||
        l.contains('blast') ||
        l.contains('alien') ||
        l.contains('ninja')) {
      return 'Acción';
    }
    return 'Clásico';
  }

  /// Clasifica el soporte real de multijugador (`1`, `2` o `4` jugadores)
  /// por consola y título. Las portátiles de 1 solo mando (`gba`, `gbc`, `gb`)
  /// se marcan siempre como `1` para no prometer 2J simultáneos sin Link Cable.
  static int inferMaxPlayers(
    String consoleId,
    String title, [
    String genre = '',
  ]) {
    final cid = consoleId.toLowerCase().trim();
    if (cid == 'gba' || cid == 'gbc' || cid == 'gb' || cid == 'nds' || cid == 'psp') {
      return 1;
    }
    if (cid == 'arcade') {
      return 2;
    }

    final l = title.toLowerCase().trim();

    // Títulos 1J estrictos (aventuras/RPG/terror/plataformas individuales)
    const singlePlayerMarkers = [
      'zelda',
      'metroid',
      'castlevania',
      'chrono trigger',
      'chrono cross',
      'pokemon',
      'pokémon',
      'mega man',
      'megaman',
      'final fantasy',
      'dragon quest',
      'earthbound',
      'spyro',
      'crash bandicoot',
      'silent hill',
      'resident evil',
      'metal gear',
      'tomb raider',
      'super mario 64',
      'rayman',
      'aladdin',
      'punch-out',
      'punch out',
      'pilotwings',
      'excitebike',
      'shinobi',
      'banjo-kazooie',
      'banjo kazooie',
      'fire emblem',
      'breath of fire',
      'harvest moon',
      'parasite eve',
      'dino crisis',
      'vagrant story',
      'xenogears',
      'suikoden',
      'medievil',
      'ape escape',
      'klonoa',
      'odyssey',
    ];
    for (final m in singlePlayerMarkers) {
      if (l.contains(m)) return 1;
    }
    // Sonic 1 es 1J; Sonic 2 / 3 / & Knuckles son 2J.
    if (l.contains('sonic the hedgehog') &&
        !l.contains('2') &&
        !l.contains('3') &&
        !l.contains('knuckles') &&
        !l.contains('spinball') &&
        !l.contains('battle')) {
      return 1;
    }

    // Clásicos reales de 4 jugadores (N64 4 puertos / PS1 Multitap / SNES-MD 4J)
    const fourPlayerMarkers = [
      'mario kart 64',
      'super smash bros',
      'smash bros',
      'goldeneye',
      'perfect dark',
      'mario party',
      'star fox 64',
      'starfox 64',
      'diddy kong racing',
      'mario tennis',
      'mario golf',
      'crash team racing',
      'crash bash',
      'bomberman',
      'gauntlet',
      'micro machines',
      'nba jam',
      'nba hangtime',
      'nba live',
      'fifa',
      'winning eleven',
      'pro evolution',
      'international superstar soccer',
      'wwf',
      'wcw',
      'nhl',
      'nfl blitz',
      'madden',
      'twisted metal',
      'vigilante 8',
      'snowboard kids',
      'f-zero x',
      'quake ii',
      'quake 2',
      'duke nukem',
      'poy poy',
      'team buddies',
      'secret of mana',
      'super off road',
      'turok: rage',
      'turok rage',
      'conker',
      'jet force gemini',
    ];
    for (final m in fourPlayerMarkers) {
      if (l.contains(m)) return 4;
    }

    // Clásicos reales de 2 jugadores (versus, cooperativo, carreras, turnos)
    const twoPlayerMarkers = [
      'street fighter',
      'mortal kombat',
      'tekken',
      'king of fighters',
      'killer instinct',
      'fatal fury',
      'samurai shodown',
      'marvel vs',
      'capcom vs',
      'x-men vs',
      'soul blade',
      'soul edge',
      'bloody roar',
      'rival schools',
      'dead or alive',
      'virtua fighter',
      'darkstalkers',
      'guilty gear',
      'contra',
      'metal slug',
      'streets of rage',
      'final fight',
      'double dragon',
      'battletoads',
      'tmnt',
      'turtles',
      'sunset riders',
      'zombies ate my neighbors',
      'gunstar heroes',
      'pocky & rocky',
      'goof troop',
      'kirby super star',
      'donkey kong country',
      'super mario kart',
      'mario kart',
      'gran turismo',
      'need for speed',
      'ridge racer',
      'wipeout',
      'tony hawk',
      'cool boarders',
      'dave mirra',
      'dr. mario',
      'tetris',
      'puyo',
      'bust-a-move',
      'puzzle bobble',
      'bubble bobble',
      'snow bros',
      'chip \'n dale',
      'jackal',
      'life force',
      'gradius',
      'r-type',
      'raiden',
      'sonic the hedgehog 2',
      'sonic 2',
      'sonic the hedgehog 3',
      'sonic 3',
      'sonic & knuckles',
      'toejam',
      'golden axe',
      'altered beast',
      'super mario world',
      'super mario bros',
      'ice climber',
      'balloon fight',
      'joust',
      'rampage',
      'worms',
      'wave race',
      '1080',
      'cruis\'n',
      'nba',
      'soccer',
      'tennis',
      'golf',
      'baseball',
      'boxing',
      'wrestling',
    ];
    for (final m in twoPlayerMarkers) {
      if (l.contains(m)) return 2;
    }

    final g = genre.toLowerCase();
    if (g == 'peleas' || g == 'lucha' || g == 'deportes' || g == 'carreras') {
      return 2;
    }

    return 1;
  }

  /// Etiqueta breve del modo multijugador (ej. `Pantalla dividida`, `Versus`, `Cooperativo`, `Turnos`).
  static String inferMultiplayerNote(
    String consoleId,
    String title,
    int maxPlayers, [
    String genre = '',
  ]) {
    if (maxPlayers < 2) return '';
    final l = title.toLowerCase();
    final g = genre.toLowerCase();
    if (l.contains('mario kart') ||
        l.contains('crash team racing') ||
        l.contains('goldeneye') ||
        l.contains('perfect dark') ||
        l.contains('gran turismo') ||
        l.contains('need for speed') ||
        l.contains('tony hawk') ||
        l.contains('f-zero') ||
        l.contains('diddy kong racing') ||
        l.contains('twisted metal') ||
        l.contains('vigilante 8') ||
        g == 'carreras') {
      return 'Pantalla dividida';
    }
    if (l.contains('street fighter') ||
        l.contains('mortal kombat') ||
        l.contains('tekken') ||
        l.contains('smash') ||
        l.contains('king of fighters') ||
        l.contains('killer instinct') ||
        l.contains('fatal fury') ||
        l.contains('soul blade') ||
        l.contains('bloody roar') ||
        l.contains('star fox') ||
        l.contains('bomberman') ||
        g == 'peleas') {
      return 'Versus';
    }
    if (l.contains('contra') ||
        l.contains('streets of rage') ||
        l.contains('metal slug') ||
        l.contains('double dragon') ||
        l.contains('final fight') ||
        l.contains('turtles') ||
        l.contains('tmnt') ||
        l.contains('battletoads') ||
        l.contains('golden axe') ||
        l.contains('gunstar') ||
        l.contains('sonic the hedgehog 2') ||
        l.contains('sonic 2') ||
        l.contains('secret of mana')) {
      return 'Cooperativo';
    }
    if (l.contains('super mario world') ||
        l.contains('super mario bros') ||
        l.contains('donkey kong country') ||
        l.contains('mario party')) {
      return l.contains('mario party') ? 'Tablero 4J' : 'Turnos / Coop';
    }
    if (g == 'deportes') return 'Versus / Coop';
    return 'Multijugador';
  }

  // ── Descarga real de ROMs con progreso y offline ───────────────────────────

  Future<File?> downloadRom(ArcadeGame game) async {
    if (game.downloadUrl.isEmpty) {
      debugPrint('[Arcade] downloadRom(${game.title}) omitted: ROM pendiente');
      return null;
    }
    await initialize();
    final target = await localRomFile(game);
    if (await target.exists() && await target.length() > 1024) {
      _downloadedGames[game.id] = game;
      await _persistDownloadedMeta();
      notifyListeners();
      return target;
    }

    if (_downloads[game.id]?.isDownloading == true) return null;
    final console = consoleById(game.consoleId);
    final bgTaskId = 'arcade:${game.id}';
    final displayTitle = '${game.title} (${console.shortName})';

    final tmpFile = File('${target.path}.part');
    var existingBytes = 0;
    if (await tmpFile.exists()) {
      existingBytes = await tmpFile.length();
      if (game.sizeBytes > 0 && existingBytes > game.sizeBytes) {
        try {
          await tmpFile.delete();
        } catch (_) {}
        existingBytes = 0;
      }
    }

    _downloads[game.id] = ArcadeDownloadState(
      progress: game.sizeBytes > 0 && existingBytes > 0
          ? (existingBytes / game.sizeBytes).clamp(0.02, 0.98)
          : 0.02,
      receivedBytes: existingBytes,
      totalBytes: game.sizeBytes,
      isDownloading: true,
    );
    notifyListeners();
    BackgroundDownloadService.instance.reportProgress(
      taskId: bgTaskId,
      title: displayTitle,
      subtitle: existingBytes > 0
          ? 'Reanudando descarga…'
          : 'Preparando ROM offline…',
      progress: _downloads[game.id]!.progress,
      indeterminate: existingBytes == 0,
    );

    String fmtMb(int bytes) {
      if (bytes <= 0) return '0 MB';
      if (bytes >= 1024 * 1024) {
        return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
      }
      return '${(bytes / 1024).round()} KB';
    }

    const maxAttempts = 3;
    final receivePort = ReceivePort();
    Isolate? worker;
    try {
      worker = await Isolate.spawn<List<dynamic>>(
        _romDownloadWorkerEntry,
        <dynamic>[
          receivePort.sendPort,
          game.downloadUrl,
          tmpFile.path,
          target.path,
          game.sizeBytes,
          _ua,
          maxAttempts,
        ],
        debugName: 'inutix_rom_dl_${game.id}',
      );

      final completer = Completer<int?>();
      late final StreamSubscription<dynamic> sub;
      sub = receivePort.listen(
        (dynamic msg) {
          if (msg is! List || msg.isEmpty) return;
          final kind = msg[0];
          if (kind == 'progress' && msg.length >= 3) {
            final received = (msg[1] as num).toInt();
            final total = (msg[2] as num).toInt();
            final progress =
                total > 0 ? (received / total).clamp(0.0, 0.99) : 0.5;
            _downloads[game.id] = ArcadeDownloadState(
              progress: progress,
              receivedBytes: received,
              totalBytes: total,
              isDownloading: true,
            );
            downloadProgressNotifier.value++;
            final pct = (progress * 100).round().clamp(0, 100);
            BackgroundDownloadService.instance.reportProgress(
              taskId: bgTaskId,
              title: displayTitle,
              subtitle: total > 0
                  ? '$pct% · ${fmtMb(received)} / ${fmtMb(total)}'
                  : '$pct% · ${fmtMb(received)}',
              progress: progress,
              indeterminate: false,
            );
          } else if (kind == 'retry' && msg.length >= 4) {
            final attempt = (msg[1] as num).toInt();
            final totalAttempts = (msg[2] as num).toInt();
            debugPrint(
              '[Arcade] downloadRom(${game.title}) attempt $attempt/$totalAttempts failed: ${msg[3]}',
            );
            BackgroundDownloadService.instance.reportProgress(
              taskId: bgTaskId,
              title: displayTitle,
              subtitle: 'Reintentando conexión ($attempt/$totalAttempts)…',
              progress: _downloads[game.id]?.progress ?? 0.05,
              indeterminate: true,
            );
          } else if (kind == 'done' && msg.length >= 2) {
            if (!completer.isCompleted) {
              completer.complete((msg[1] as num).toInt());
            }
          } else if (kind == 'error') {
            if (!completer.isCompleted) {
              completer.completeError(
                Exception(msg.length >= 2 ? '${msg[1]}' : 'Download error'),
              );
            }
          }
        },
        onError: (Object err) {
          if (!completer.isCompleted) completer.completeError(err);
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete(null);
        },
      );

      final finalBytes = await completer.future;
      await sub.cancel();
      if (finalBytes == null || finalBytes <= 0) {
        return null;
      }

      _downloads.remove(game.id);
      downloadProgressNotifier.value++;
      _downloadedGames[game.id] = ArcadeGame(
        id: game.id,
        title: game.title,
        consoleId: game.consoleId,
        fileName: game.fileName,
        archiveId: game.archiveId,
        sizeBytes: finalBytes,
        genre: game.genre,
        year: game.year,
        region: game.region,
        description: game.description,
        boxartUrl: game.boxartUrl,
        isFeatured: game.isFeatured,
        isNewYearGift: game.isNewYearGift,
        badge: game.badge,
        rating: game.rating,
        maxPlayers: game.maxPlayers,
        multiplayerNote: game.multiplayerNote,
        sourceUrl: game.sourceUrl,
      );
      await _persistDownloadedMeta();
      notifyListeners();
      BackgroundDownloadService.instance.reportCompleted(
        taskId: bgTaskId,
        title: displayTitle,
        subtitle: 'ROM lista offline (${fmtMb(finalBytes)})',
      );
      return target;
    } catch (e) {
      debugPrint('[Arcade] downloadRom(${game.title}) failed: $e');
      // Conservamos `.part` válido para poder reanudar en el siguiente intento
      _downloads[game.id] = const ArcadeDownloadState(
        isDownloading: false,
        error: 'Descarga pausada por red. Toca de nuevo para reanudar.',
      );
      downloadProgressNotifier.value++;
      notifyListeners();
      return null;
    } finally {
      receivePort.close();
      worker?.kill(priority: Isolate.beforeNextEvent);
      BackgroundDownloadService.instance.finishTask(bgTaskId);
    }
  }

  Future<void> deleteRom(ArcadeGame game) async {
    await initialize();
    final f = await localRomFile(game);
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
    _downloadedGames.remove(game.id);
    _downloads.remove(game.id);
    await _persistDownloadedMeta();
    notifyListeners();
  }

  Future<void> markPlayed(ArcadeGame game) async {
    await initialize();
    _recentGames.removeWhere((g) => g.id == game.id);
    _recentGames.insert(0, game);
    if (_recentGames.length > 16) {
      _recentGames = _recentGames.sublist(0, 16);
    }
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _kRecentKey,
        jsonEncode(_recentGames.map((g) => g.toJson()).toList()),
      );
    } catch (_) {}
    notifyListeners();
  }

  /// Devuelve juegos relacionados (primero misma saga/franquicia, luego misma
  /// consola y género) para el carrusel «Títulos similares» de la ficha Arcade.
  static final RegExp _kidsBlockedGamePattern = RegExp(
    r'\b(mortal\s*kombat|doom|resident\s*evil|conker|grand\s*theft\s*auto|gta|'
    r'duke\s*nukem|splatterhouse|silent\s*hill|killer\s*instinct|castlevania|'
    r'dino\s*crisis|twisted\s*metal|parasite\s*eve|syphon\s*filter|nightmare\s*creatures|'
    r'medal\s*of\s*honor|south\s*park|metal\s*gear\s*solid|blood\s*omen|legacy\s*of\s*kain|'
    r'carmageddon|postal|manhunt|strip|sexy|hentai|adult|erotic|playboy|'
    r'casino|poker|blackjack|roulette|slots|mahjong\s*strip|xxx|18\+)\b',
    caseSensitive: false,
  );

  /// Filtra títulos violentos (+17/M), de apuestas o adultos del catálogo
  /// masivo de Archive.org cuando el Perfil Niños está activo.
  static bool isAllowedForKids(ArcadeGame game) {
    final text = '${game.title} ${game.fileName} ${game.genre}';
    return !_kidsBlockedGamePattern.hasMatch(text);
  }

  List<ArcadeGame> findSimilarGames(ArcadeGame game, {int limit = 10}) {
    final isKids = ProfileService.instance.isKidsMode;
    final kind = ArcadeDeviceKindService.instance.current;
    final pool = <ArcadeGame>[
      ...catalogClassicsForDevice(kind),
      ...cachedGamesForConsole(game.consoleId),
    ].where((g) => !isKids || isAllowedForKids(g));
    final stopWords = <String>{
      'the',
      'super',
      'new',
      'and',
      'of',
      'in',
      'to',
      'for',
      'edition',
      'version',
      'advance',
      'color',
      '64',
      'ii',
      'iii',
      'iv',
      'dx',
    };
    final tokens = game.title
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.length >= 3 && !stopWords.contains(w))
        .toSet();

    final seen = <String>{'${game.consoleId}|${game.title.toLowerCase()}'};
    final scored = <MapEntry<ArcadeGame, int>>[];

    for (final c in pool) {
      final key = '${c.consoleId}|${c.title.toLowerCase()}';
      if (seen.contains(key)) continue;
      seen.add(key);

      var score = 0;
      final lower = c.title.toLowerCase();
      for (final t in tokens) {
        if (lower.contains(t)) score += 30;
      }
      if (c.consoleId == game.consoleId) score += 12;
      if (c.genre == game.genre) score += 10;
      if (c.isFeatured) score += 8;
      if (score > 0) {
        scored.add(MapEntry(c, score));
      }
    }

    scored.sort((a, b) => b.value.compareTo(a.value));
    return scored.take(limit).map((e) => e.key).toList();
  }

  Future<void> _persistDownloadedMeta() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _kDownloadedMetaKey,
        jsonEncode(_downloadedGames.values.map((g) => g.toJson()).toList()),
      );
    } catch (_) {}
  }
}

/// Worker aislado (`Isolate.spawn`) para descargas ROM de varios GB:
/// ejecuta descifrado TLS, streaming HTTP y escritura a disco con buffer de
/// 256 KB en un hilo de fondo dedicado, dejando el hilo principal UI al ~0% CPU.
Future<void> _romDownloadWorkerEntry(List<dynamic> args) async {
  final sendPort = args[0] as SendPort;
  final url = args[1] as String;
  final tmpPath = args[2] as String;
  final targetPath = args[3] as String;
  final fallbackSizeBytes = (args[4] as num).toInt();
  final userAgent = args[5] as String;
  final maxAttempts = (args[6] as num).toInt();

  final tmpFile = File(tmpPath);
  final targetFile = File(targetPath);

  for (var attempt = 1; attempt <= maxAttempts; attempt++) {
    final client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = const Duration(seconds: 30);
    RandomAccessFile? raf;
    try {
      var existingBytes = tmpFile.existsSync() ? tmpFile.lengthSync() : 0;
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 35));
      req.followRedirects = true;
      req.maxRedirects = 6;
      req.headers.set(HttpHeaders.userAgentHeader, userAgent);
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (existingBytes > 0) {
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=$existingBytes-');
      }
      final res = await req.close().timeout(const Duration(seconds: 45));

      if (res.statusCode == 416) {
        try {
          if (tmpFile.existsSync()) tmpFile.deleteSync();
        } catch (_) {}
        await res.drain<void>();
        continue;
      }
      if (res.statusCode != 200 && res.statusCode != 206) {
        await res.drain<void>();
        throw HttpException('HTTP ${res.statusCode}');
      }

      final isResumed = res.statusCode == 206 && existingBytes > 0;
      var total = fallbackSizeBytes;
      if (isResumed) {
        final cr = res.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        final slashIdx = cr.lastIndexOf('/');
        final parsedTotal =
            slashIdx > 0 ? int.tryParse(cr.substring(slashIdx + 1)) : null;
        if (parsedTotal != null && parsedTotal > 0) {
          total = parsedTotal;
        } else if (res.contentLength > 0) {
          total = existingBytes + res.contentLength;
        }
      } else {
        existingBytes = 0;
        if (res.contentLength > 0) {
          total = res.contentLength;
        }
      }

      raf = tmpFile.openSync(
        mode: isResumed ? FileMode.append : FileMode.write,
      );
      var received = existingBytes;
      final writeBuf = BytesBuilder(copy: false);
      const flushThreshold = 256 * 1024;
      final sw = Stopwatch()..start();
      var lastSentMs = 0;

      await for (final chunk in res) {
        if (chunk.isEmpty) continue;
        writeBuf.add(chunk);
        received += chunk.length;
        if (writeBuf.length >= flushThreshold) {
          raf.writeFromSync(writeBuf.takeBytes());
        }
        final elapsed = sw.elapsedMilliseconds;
        if (elapsed - lastSentMs >= 450) {
          lastSentMs = elapsed;
          sendPort.send(<dynamic>['progress', received, total]);
        }
      }

      if (writeBuf.isNotEmpty) {
        raf.writeFromSync(writeBuf.takeBytes());
      }
      raf.flushSync();
      raf.closeSync();
      raf = null;

      if (targetFile.existsSync()) targetFile.deleteSync();
      tmpFile.renameSync(targetPath);

      final finalBytes = targetFile.lengthSync();
      sendPort.send(<dynamic>['done', finalBytes]);
      return;
    } catch (e) {
      try {
        raf?.flushSync();
        raf?.closeSync();
      } catch (_) {}
      raf = null;
      if (attempt < maxAttempts) {
        sendPort.send(<dynamic>['retry', attempt, maxAttempts, '$e']);
        await Future<void>.delayed(Duration(milliseconds: 1400 * attempt));
      } else {
        sendPort.send(<dynamic>['error', '$e']);
        return;
      }
    } finally {
      client.close(force: true);
    }
  }
  sendPort.send(<dynamic>['error', 'Download exhausted attempts']);
}
