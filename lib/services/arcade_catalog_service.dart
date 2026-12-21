import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'profile_service.dart';

/// Consola retro soportada por Inutix Arcade (EmulatorJS + Archive.org).
class ArcadeConsole {
  final String id;
  final String shortName;
  final String fullName;
  final String ejsCore;
  final String archiveId;
  final String libretroRepo;
  final List<String> extensions;
  final int accentHex;
  final String yearRange;

  const ArcadeConsole({
    required this.id,
    required this.shortName,
    required this.fullName,
    required this.ejsCore,
    required this.archiveId,
    required this.libretroRepo,
    required this.extensions,
    required this.accentHex,
    required this.yearRange,
  });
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
  });

  String get downloadUrl =>
      'https://archive.org/download/$archiveId/${Uri.encodeComponent(fileName)}';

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
      };

  factory ArcadeGame.fromJson(Map<String, dynamic> j) => ArcadeGame(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        consoleId: (j['consoleId'] ?? 'snes').toString(),
        fileName: (j['fileName'] ?? '').toString(),
        archiveId: (j['archiveId'] ?? '').toString(),
        sizeBytes: (j['sizeBytes'] as num?)?.toInt() ?? 0,
        genre: (j['genre'] ?? 'Clásico').toString(),
        year: (j['year'] ?? '').toString(),
        region: (j['region'] ?? 'USA').toString(),
        description: (j['description'] ?? '').toString(),
        boxartUrl: (j['boxartUrl'] ?? '').toString(),
        isFeatured: j['isFeatured'] == true,
      );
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

  static const List<ArcadeConsole> consoles = [
    ArcadeConsole(
      id: 'snes',
      shortName: 'SNES',
      fullName: 'Super Nintendo',
      ejsCore: 'snes',
      archiveId: 'No-Intro_Super_Nintendo_SNES',
      libretroRepo: 'Nintendo_-_Super_Nintendo_Entertainment_System',
      extensions: ['.zip', '.sfc', '.smc'],
      accentHex: 0xFF7C5CFF,
      yearRange: '1990–1999',
    ),
    ArcadeConsole(
      id: 'ps1',
      shortName: 'PS1',
      fullName: 'PlayStation 1',
      ejsCore: 'psx',
      archiveId: 'psxgames',
      libretroRepo: 'Sony_-_PlayStation',
      extensions: ['.chd', '.pbp', '.bin', '.iso', '.zip'],
      accentHex: 0xFF0EA5E9,
      yearRange: '1994–2006',
    ),
    ArcadeConsole(
      id: 'gba',
      shortName: 'GBA',
      fullName: 'Game Boy Advance',
      ejsCore: 'gba',
      archiveId: 'ef_gba_no-intro_2024-02-21',
      libretroRepo: 'Nintendo_-_Game_Boy_Advance',
      extensions: ['.zip', '.gba'],
      accentHex: 0xFF4F46E5,
      yearRange: '2001–2008',
    ),
    ArcadeConsole(
      id: 'n64',
      shortName: 'N64',
      fullName: 'Nintendo 64',
      ejsCore: 'n64',
      archiveId: 'N64ROMsPACK',
      libretroRepo: 'Nintendo_-_Nintendo_64',
      extensions: ['.z64', '.n64', '.v64', '.zip'],
      accentHex: 0xFF10B981,
      yearRange: '1996–2002',
    ),
    ArcadeConsole(
      id: 'nes',
      shortName: 'NES',
      fullName: 'Nintendo NES',
      ejsCore: 'nes',
      archiveId: 'No-Intro_NES',
      libretroRepo: 'Nintendo_-_Nintendo_Entertainment_System',
      extensions: ['.zip', '.nes'],
      accentHex: 0xFFEF4444,
      yearRange: '1983–1995',
    ),
    ArcadeConsole(
      id: 'md',
      shortName: 'Genesis',
      fullName: 'Sega Genesis',
      ejsCore: 'segaMD',
      archiveId: 'sega-genesis-mega-drive-usa',
      libretroRepo: 'Sega_-_Mega_Drive_-_Genesis',
      extensions: ['.md', '.gen', '.bin', '.zip'],
      accentHex: 0xFF2563EB,
      yearRange: '1988–1997',
    ),
    ArcadeConsole(
      id: 'gbc',
      shortName: 'GBC',
      fullName: 'Game Boy Color',
      // EmulatorJS 4.2.3 mapea 'gb' → núcleo 'gambatte' (soporta GB y GBC).
      // Usar 'gbc' provocaría 404 en cores/gbc-wasm.data al iniciar offline.
      ejsCore: 'gb',
      archiveId: 'game-boy-and-game-boy-color-complete-collection',
      libretroRepo: 'Nintendo_-_Game_Boy_Color',
      extensions: ['.gbc', '.zip'],
      accentHex: 0xFFF59E0B,
      yearRange: '1998–2003',
    ),
    ArcadeConsole(
      id: 'gb',
      shortName: 'GB',
      fullName: 'Game Boy',
      ejsCore: 'gb',
      archiveId: 'CentralArquivista-GameBoy',
      libretroRepo: 'Nintendo_-_Game_Boy',
      extensions: ['.gb', '.zip'],
      accentHex: 0xFF64748B,
      yearRange: '1989–2000',
    ),
  ];

  static ArcadeConsole consoleById(String id) => consoles.firstWhere(
        (c) => c.id == id,
        orElse: () => consoles.first,
      );

  /// Construye la URL oficial de carátula HD en Libretro Thumbnails.
  static String buildLibretroBoxartUrl(String libretroRepo, String rawName) {
    var base = rawName.replaceAll(
      RegExp(
          r'\.(zip|sfc|smc|gba|gbc|gb|nes|z64|n64|v64|md|gen|bin|chd|pbp|iso)$',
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
    var s = rawFileName.replaceAll(
      RegExp(r'\.(zip|sfc|smc|gba|gbc|gb|nes|z64|n64|v64|md|gen|bin)$',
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

  static String extractRegion(String rawFileName) {
    final lower = rawFileName.toLowerCase();
    if (lower.contains('(world)') || lower.contains('(w)')) return 'Mundo';
    if (lower.contains('(usa, europe)') || lower.contains('(usa)')) return 'USA';
    if (lower.contains('(u)')) return 'USA';
    if (lower.contains('(europe)') || lower.contains('(e)')) return 'Europa';
    if (lower.contains('(spain)') || lower.contains('(es)')) return 'Español';
    if (lower.contains('(japan)') || lower.contains('(j)')) return 'Japón';
    return 'Global';
  }

  /// Clásicos legendarios pre-verificados en Archive.org para carga en 0 ms.
  static final List<ArcadeGame> featuredClassics = _buildFeaturedClassics();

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
    }) {
      final c = consoleById(consoleId);
      return ArcadeGame(
        id: id,
        title: title,
        consoleId: consoleId,
        fileName: fileName,
        archiveId: archiveIdOverride ?? c.archiveId,
        sizeBytes: sizeKb * 1024,
        genre: genre,
        year: year,
        region: extractRegion(boxartOverrideName ?? fileName),
        description: desc,
        boxartUrl: buildLibretroBoxartUrl(
          c.libretroRepo,
          boxartOverrideName ?? fileName,
        ),
        isFeatured: featured,
      );
    }

    return [
      // SNES
      g(
        id: 'snes_smw',
        title: 'Super Mario World',
        consoleId: 'snes',
        fileName: 'Super Mario World (USA).zip',
        sizeKb: 340,
        genre: 'Plataformas',
        year: '1990',
        desc: 'La aventura definitiva de Mario y Yoshi en Dinosaur Land con 96 salidas secretas.',
      ),
      g(
        id: 'snes_zelda_alttp',
        title: 'The Legend of Zelda: A Link to the Past',
        consoleId: 'snes',
        fileName: 'Legend of Zelda, The - A Link to the Past (USA).zip',
        sizeKb: 680,
        genre: 'Aventura / RPG',
        year: '1991',
        desc: 'Explora el Mundo de la Luz y el Mundo Oscuro para rescatar a los siete sabios de Hyrule.',
      ),
      g(
        id: 'snes_dkc',
        title: 'Donkey Kong Country',
        consoleId: 'snes',
        fileName: 'Donkey Kong Country (USA).zip',
        sizeKb: 2800,
        genre: 'Plataformas',
        year: '1994',
        desc: 'Donkey y Diddy Kong recorren la jungla para recuperar su tesoro de bananas del Rey K. Rool.',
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
        fileName: 'Super Metroid (Japan, USA) (En,Ja).zip',
        sizeKb: 2100,
        genre: 'Acción',
        year: '1994',
        desc: 'Samus Aran regresa al planeta Zebes en el clásico que definió el género Metroidvania.',
      ),
      g(
        id: 'snes_mmx',
        title: 'Mega Man X',
        consoleId: 'snes',
        fileName: 'Mega Man X (USA).zip',
        sizeKb: 1050,
        genre: 'Acción',
        year: '1993',
        desc: 'Acción futurista rápida con armaduras ocultas y ocho Mavericks por derrotar.',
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

      // GBA
      g(
        id: 'gba_emerald',
        title: 'Pokémon Emerald',
        consoleId: 'gba',
        fileName: 'Pokemon - Emerald Version (USA, Europe).zip',
        sizeKb: 6900,
        genre: 'Aventura / RPG',
        year: '2004',
        desc: 'La edición definitiva de la región Hoenn con Rayquaza y el Frente de Batalla.',
      ),
      g(
        id: 'gba_firered',
        title: 'Pokémon FireRed',
        consoleId: 'gba',
        fileName: 'Pokemon - FireRed Version (USA, Europe).zip',
        sizeKb: 5300,
        genre: 'Aventura / RPG',
        year: '2004',
        desc: 'Revive la aventura clásica de Kanto con gráficos mejorados y las Islas Sete.',
      ),
      g(
        id: 'gba_metroid_fusion',
        title: 'Metroid Fusion',
        consoleId: 'gba',
        fileName: 'Metroid Fusion (USA).zip',
        sizeKb: 4600,
        genre: 'Acción',
        year: '2002',
        desc: 'Sobrevive al parásito X a bordo de la estación espacial BSL.',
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
        fileName: 'Legend of Zelda, The - The Minish Cap (USA).zip',
        sizeKb: 8900,
        genre: 'Aventura / RPG',
        year: '2004',
        desc: 'Encoge al tamaño de los Minish junto a Ezlo para restaurar la Espada Cuádruple.',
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
        title: 'Kirby: Nightmare in Dream Land',
        consoleId: 'gba',
        fileName: 'Kirby - Nightmare in Dream Land (USA).zip',
        sizeKb: 4800,
        genre: 'Plataformas',
        year: '2002',
        desc: 'Colorida aventura de plataformas perfecta también para jugar en Perfil Niños.',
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
        boxartOverrideName: 'Resident Evil 3 - Nemesis (USA)',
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
  List<ArcadeGame> _recentGames = [];

  List<ArcadeGame> get recentGames => List.unmodifiable(_recentGames);
  List<ArcadeGame> get downloadedGames =>
      List.unmodifiable(_downloadedGames.values);

  bool isConsoleLoading(String consoleId) =>
      _loadingConsoles.contains(consoleId);

  ArcadeDownloadState downloadStateOf(String gameId) =>
      _downloads[gameId] ?? const ArcadeDownloadState();

  bool isDownloaded(ArcadeGame game) {
    if (_downloadedGames.containsKey(game.id)) return true;
    final f = localRomFileSync(game);
    return f != null && f.existsSync() && f.lengthSync() > 1024;
  }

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

      final sp = await SharedPreferences.getInstance();
      final rawRecent = sp.getString(_kRecentKey);
      if (rawRecent != null && rawRecent.isNotEmpty) {
        final list = jsonDecode(rawRecent);
        if (list is List) {
          _recentGames = list
              .whereType<Map>()
              .map((m) => ArcadeGame.fromJson(Map<String, dynamic>.from(m)))
              .toList();
        }
      }

      final rawDl = sp.getString(_kDownloadedMetaKey);
      if (rawDl != null && rawDl.isNotEmpty) {
        final decoded = jsonDecode(rawDl);
        if (decoded is List) {
          for (final item in decoded.whereType<Map>()) {
            final g = ArcadeGame.fromJson(Map<String, dynamic>.from(item));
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
  }

  static String localRomFileName(ArcadeGame game) {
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

  Future<List<ArcadeGame>> loadConsoleCatalog(
    String consoleId, {
    bool forceRefresh = false,
  }) async {
    await initialize();
    if (!forceRefresh && _consoleCatalogs.containsKey(consoleId)) {
      return _consoleCatalogs[consoleId]!;
    }
    if (_loadingConsoles.contains(consoleId)) {
      return _consoleCatalogs[consoleId] ?? const [];
    }

    _loadingConsoles.add(consoleId);
    notifyListeners();

    try {
      final console = consoleById(consoleId);
      final cacheFile =
          File(p.join(_baseDir!.path, 'index', '${console.id}.json'));

      // 1) Índice en disco (válido 7 días -> carga en <30ms)
      if (!forceRefresh && await cacheFile.exists()) {
        final stat = await cacheFile.stat();
        if (DateTime.now().difference(stat.modified) <
            const Duration(days: 7)) {
          final raw = await cacheFile.readAsString();
          final decoded = jsonDecode(raw);
          if (decoded is List && decoded.isNotEmpty) {
            final parsed = decoded
                .whereType<Map>()
                .map((m) => ArcadeGame.fromJson(Map<String, dynamic>.from(m)))
                .toList();
            _consoleCatalogs[consoleId] = parsed;
            _loadingConsoles.remove(consoleId);
            notifyListeners();
            return parsed;
          }
        }
      }

      // 2) Descargar índice real desde Archive.org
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
        final uri = Uri.parse(
            'https://archive.org/metadata/${console.archiveId}/files');
        final res = await http
            .get(uri, headers: const {'User-Agent': _ua})
            .timeout(const Duration(seconds: 22));
        if (res.statusCode == 200) {
          final games = parseArchiveFilesJson(res.body, console);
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
      }
    } catch (e) {
      debugPrint('[Arcade] loadConsoleCatalog($consoleId) error: $e');
    }

    _loadingConsoles.remove(consoleId);
    notifyListeners();
    return _consoleCatalogs[consoleId] ?? const [];
  }

  /// Parsea la lista de archivos de Archive.org, filtra betas/protos/basura
  /// y deduplica revisiones priorizando USA/World/Europe.
  static List<ArcadeGame> parseArchiveFilesJson(
    String rawJson,
    ArcadeConsole console,
  ) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return const [];
    final files = decoded['result'];
    if (files is! List) return const [];

    final badRe = RegExp(
      r'\((?:beta|proto|demo|sample|pirate|unl|aftermarket|virtual console|switch online|arcade|kiosk|test program|bios)\b|'
      r'\[(?:b\d*|h\d*|t\d*|o\d*|f\d*)\]',
      caseSensitive: false,
    );

    final bestByTitle = <String, (int, ArcadeGame)>{};
    for (final raw in files) {
      if (raw is! Map) continue;
      final name = (raw['name'] ?? '').toString().trim();
      if (name.isEmpty || name.contains('/')) continue;
      final lower = name.toLowerCase();
      if (!console.extensions.any((ext) => lower.endsWith(ext))) continue;
      if (badRe.hasMatch(name)) continue;

      final size = int.tryParse((raw['size'] ?? '0').toString()) ?? 0;
      if (size < 4096 || size > 128 * 1024 * 1024) continue;

      final cleanTitle = cleanDisplayTitle(name);
      if (cleanTitle.length < 2) continue;

      // Prioridad regional: World/USA > Europe > Spain > otros > Japan
      int priority = 5;
      if (lower.contains('(usa, europe)') || lower.contains('(world)')) {
        priority = 0;
      } else if (lower.contains('(usa)') || lower.contains('(u)')) {
        priority = 1;
      } else if (lower.contains('(spain)') || lower.contains('(es)')) {
        priority = 2;
      } else if (lower.contains('(europe)') || lower.contains('(e)')) {
        priority = 3;
      } else if (lower.contains('(japan)') || lower.contains('(j)')) {
        priority = 6;
      }

      final key = cleanTitle.toLowerCase();
      final existing = bestByTitle[key];
      if (existing != null && existing.$1 <= priority) continue;

      final id =
          '${console.id}_${key.replaceAll(RegExp(r'[^a-z0-9]+'), '_')}';
      bestByTitle[key] = (
        priority,
        ArcadeGame(
          id: id,
          title: cleanTitle,
          consoleId: console.id,
          fileName: name,
          archiveId: console.archiveId,
          sizeBytes: size,
          genre: inferGenre(cleanTitle),
          region: extractRegion(name),
          boxartUrl: buildLibretroBoxartUrl(console.libretroRepo, name),
        ),
      );
    }

    final list = bestByTitle.values.map((e) => e.$2).toList()
      ..sort((a, b) {
        final ra = a.region == 'USA' || a.region == 'Mundo' ? 0 : 1;
        final rb = b.region == 'USA' || b.region == 'Mundo' ? 0 : 1;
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
      out.add(
        ArcadeGame(
          id: 'ps1_${identifier.toLowerCase()}',
          title: cleanTitle,
          consoleId: console.id,
          fileName: 'playstationdisc.chd',
          archiveId: identifier,
          sizeBytes: estimatedChdBytes,
          genre: inferGenre(cleanTitle),
          region: extractRegion(rawTitle.contains('(') ? rawTitle : '(USA)'),
          boxartUrl: buildLibretroBoxartUrl(console.libretroRepo, boxartBase),
        ),
      );
    }
    return out;
  }

  static String inferGenre(String title) {
    final l = title.toLowerCase();
    if (l.contains('mario kart') ||
        l.contains('f-zero') ||
        l.contains('need for speed') ||
        l.contains('gran turismo') ||
        l.contains('crash team racing') ||
        l.contains('racing') ||
        l.contains('rally') ||
        l.contains('grand prix') ||
        l.contains('ridge racer') ||
        l.contains('outrun')) {
      return 'Carreras';
    }
    if (l.contains('street fighter') ||
        l.contains('mortal kombat') ||
        l.contains('king of fighters') ||
        l.contains('smash') ||
        l.contains('tekken') ||
        l.contains('fatal fury') ||
        l.contains('streets of rage') ||
        l.contains('double dragon') ||
        l.contains('final fight')) {
      return 'Peleas';
    }
    if (l.contains('pokemon') ||
        l.contains('zelda') ||
        l.contains('final fantasy') ||
        l.contains('chrono') ||
        l.contains('dragon quest') ||
        l.contains('fire emblem') ||
        l.contains('golden sun') ||
        l.contains('earthbound') ||
        l.contains('breath of fire') ||
        l.contains('castlevania') ||
        l.contains('harvest moon')) {
      return 'Aventura / RPG';
    }
    if (l.contains('mario') ||
        l.contains('sonic') ||
        l.contains('donkey kong') ||
        l.contains('kirby') ||
        l.contains('yoshi') ||
        l.contains('rayman') ||
        l.contains('aladdin') ||
        l.contains('crash') ||
        l.contains('spyro') ||
        l.contains('banjo')) {
      return 'Plataformas';
    }
    if (l.contains('fifa') ||
        l.contains('nba') ||
        l.contains('nfl') ||
        l.contains('soccer') ||
        l.contains('tennis') ||
        l.contains('golf') ||
        l.contains('baseball') ||
        l.contains('tony hawk') ||
        l.contains('boxing')) {
      return 'Deportes';
    }
    if (l.contains('metroid') ||
        l.contains('contra') ||
        l.contains('mega man') ||
        l.contains('metal slug') ||
        l.contains('star fox') ||
        l.contains('goldeneye') ||
        l.contains('doom') ||
        l.contains('resident evil')) {
      return 'Acción';
    }
    return 'Clásico';
  }

  // ── Descarga real de ROMs con progreso y offline ───────────────────────────

  Future<File?> downloadRom(ArcadeGame game) async {
    await initialize();
    final target = await localRomFile(game);
    if (await target.exists() && await target.length() > 1024) {
      _downloadedGames[game.id] = game;
      await _persistDownloadedMeta();
      notifyListeners();
      return target;
    }

    if (_downloads[game.id]?.isDownloading == true) return null;
    _downloads[game.id] = ArcadeDownloadState(
      progress: 0.02,
      totalBytes: game.sizeBytes,
      isDownloading: true,
    );
    notifyListeners();

    final client = http.Client();
    final tmpFile = File('${target.path}.part');
    try {
      final req = http.Request('GET', Uri.parse(game.downloadUrl))
        ..headers['User-Agent'] = _ua;
      final res = await client.send(req).timeout(const Duration(seconds: 45));
      if (res.statusCode != 200) {
        throw HttpException('HTTP ${res.statusCode}');
      }
      final total = res.contentLength ?? game.sizeBytes;
      final sink = tmpFile.openWrite();
      var received = 0;
      var lastNotify = DateTime.now();

      await for (final chunk in res.stream) {
        sink.add(chunk);
        received += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastNotify).inMilliseconds >= 120) {
          lastNotify = now;
          _downloads[game.id] = ArcadeDownloadState(
            progress: total > 0 ? (received / total).clamp(0.0, 0.99) : 0.5,
            receivedBytes: received,
            totalBytes: total,
            isDownloading: true,
          );
          notifyListeners();
        }
      }
      await sink.flush();
      await sink.close();

      if (await target.exists()) await target.delete();
      await tmpFile.rename(target.path);

      _downloads.remove(game.id);
      _downloadedGames[game.id] = ArcadeGame(
        id: game.id,
        title: game.title,
        consoleId: game.consoleId,
        fileName: game.fileName,
        archiveId: game.archiveId,
        sizeBytes: await target.length(),
        genre: game.genre,
        year: game.year,
        region: game.region,
        description: game.description,
        boxartUrl: game.boxartUrl,
        isFeatured: game.isFeatured,
      );
      await _persistDownloadedMeta();
      notifyListeners();
      return target;
    } catch (e) {
      debugPrint('[Arcade] downloadRom(${game.title}) failed: $e');
      try {
        if (await tmpFile.exists()) await tmpFile.delete();
      } catch (_) {}
      _downloads[game.id] = const ArcadeDownloadState(
        isDownloading: false,
        error: 'No se pudo descargar la ROM. Intenta de nuevo.',
      );
      notifyListeners();
      return null;
    } finally {
      client.close();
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
    final pool = <ArcadeGame>[
      ...featuredClassics,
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
