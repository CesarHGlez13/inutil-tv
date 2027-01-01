import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'arcade_native_retro_service.dart';

/// Preset de mods GTA San Andreas (PS2) según gama del dispositivo.
enum ArcadePs2ModPreset {
  base('base', 'Base', 'Solo opciones core pcsx2_* sin descargas (gama baja).'),
  balanced(
    'balanced',
    'Balanceado',
    'Core + mods livianos: widescreen, SilentPatch, handling, clima.',
  ),
  hyperrealistic(
    'hyperrealistic',
    'Hyperrealista',
    'Todo HD (texturas, peds, armas, vehículos, UI) + Post-FX (gama alta).',
  );

  final String id;
  final String label;
  final String description;

  const ArcadePs2ModPreset(this.id, this.label, this.description);

  static ArcadePs2ModPreset fromId(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    for (final value in ArcadePs2ModPreset.values) {
      if (value.id == normalized) return value;
    }
    return ArcadePs2ModPreset.balanced;
  }
}

/// Estado honesto de aplicación de un mod PS2.
enum ArcadePs2ModStatus {
  /// Desactivado por el usuario.
  disabled,

  /// Aplicado de inmediato mediante opciones `pcsx2_*` del núcleo.
  appliedCore,

  /// Opciones `pcsx2_*` activas, pero faltan archivos/parches externos locales.
  coreActiveFilePending,

  /// Mod basado en archivos que aún no tiene pack/archivo local instalado.
  pendingFile,

  /// Archivos locales verificados/copiados en `<romDir>/gta_sa_mods/` o `<systemDir>/pcsx2/`.
  appliedFile,
}

/// Referencia verificada (HTTP 200) de descarga o repositorio comunitario.
@immutable
class ArcadePs2ModDownload {
  final String id;
  final String title;
  final String url;
  final String kind;
  final String approxSize;
  final List<String> modIds;
  final int verifiedStatus;
  final String verifiedAt;

  const ArcadePs2ModDownload({
    required this.id,
    required this.title,
    required this.url,
    required this.kind,
    this.approxSize = '',
    this.modIds = const [],
    this.verifiedStatus = 0,
    this.verifiedAt = '',
  });

  factory ArcadePs2ModDownload.fromJson(Map<String, dynamic> j) {
    final rawIds = j['modIds'];
    return ArcadePs2ModDownload(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      url: (j['url'] ?? '').toString(),
      kind: (j['kind'] ?? 'reference_repo').toString(),
      approxSize: (j['approxSize'] ?? '').toString(),
      modIds: rawIds is List
          ? rawIds.map((e) => e.toString()).toList()
          : const [],
      verifiedStatus: (j['verifiedStatus'] as num?)?.toInt() ?? 0,
      verifiedAt: (j['verifiedAt'] ?? '').toString(),
    );
  }
}

/// Definición de un mod configurable para GTA San Andreas (PS2).
@immutable
class ArcadePs2ModItem {
  final String id;
  final String title;
  final String description;
  final String category;
  /// `'core'` (solo opciones `pcsx2_*`), `'file'` (requiere archivos externos) o `'hybrid'`.
  final String modType;
  final bool defaultEnabled;
  final List<String> presets;
  final bool verifiedSource;
  final String downloadId;
  final String sourceUrl;
  final List<String> relativePaths;
  final Map<String, String> coreOptions;
  final Map<String, String> iniSettings;

  const ArcadePs2ModItem({
    required this.id,
    required this.title,
    required this.description,
    required this.defaultEnabled,
    this.category = 'general',
    this.modType = 'file',
    this.presets = const [],
    this.verifiedSource = false,
    this.downloadId = '',
    this.sourceUrl = '',
    this.relativePaths = const [],
    this.coreOptions = const {},
    this.iniSettings = const {},
  });

  bool get isCoreOnly => modType == 'core';
  bool get requiresFiles => relativePaths.isNotEmpty;
  bool get hasCoreOptions => coreOptions.isNotEmpty;

  factory ArcadePs2ModItem.fromJson(Map<String, dynamic> j) {
    final rawPaths = j['relativePaths'];
    final rawPresets = j['presets'];
    final rawCore = j['coreOptions'];
    final rawIni = j['iniSettings'];
    final paths = rawPaths is List
        ? rawPaths.map((e) => e.toString()).toList()
        : const <String>[];
    final presets = rawPresets is List
        ? rawPresets.map((e) => e.toString()).toList()
        : const <String>[];
    final core = rawCore is Map
        ? {
            for (final e in rawCore.entries)
              e.key.toString(): e.value.toString(),
          }
        : const <String, String>{};
    final rawType = (j['modType'] ?? '').toString().trim();
    final resolvedType = rawType.isNotEmpty
        ? rawType
        : (core.isNotEmpty && paths.isEmpty
            ? 'core'
            : (core.isNotEmpty && paths.isNotEmpty ? 'hybrid' : 'file'));
    return ArcadePs2ModItem(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      description: (j['description'] ?? '').toString(),
      category: (j['category'] ?? 'general').toString(),
      modType: resolvedType,
      defaultEnabled: j['defaultEnabled'] == true,
      presets: presets,
      verifiedSource: j['verifiedSource'] == true,
      downloadId: (j['downloadId'] ?? '').toString(),
      sourceUrl: (j['sourceUrl'] ?? '').toString(),
      relativePaths: paths,
      coreOptions: core,
      iniSettings: rawIni is Map
          ? {
              for (final e in rawIni.entries)
                e.key.toString(): e.value.toString(),
            }
          : const {},
    );
  }
}

/// Truco oficial de GTA San Andreas (PS2) expresado como secuencia de índices
/// Libretro (`X=0, □=1, ▲=4, ▼=5, ◀=6, ▶=7, ○=8, △=9, L1=10, R1=11, L2=12, R2=13`).
@immutable
class ArcadeGtaSaCheat {
  final String id;
  final String title;
  final String comboLabel;
  final String category;
  final List<int> sequence;

  const ArcadeGtaSaCheat({
    required this.id,
    required this.title,
    required this.comboLabel,
    required this.category,
    required this.sequence,
  });
}

/// Resultado real de aplicar mods al directorio de la ROM y al sistema PCSX2.
@immutable
class ArcadePs2ModsApplyResult {
  final List<String> appliedFiles;
  final List<String> missingAssetMods;
  final Map<String, bool> activeFlags;
  final Map<String, String> coreOptions;
  final String iniPath;
  final ArcadePs2ModPreset preset;
  final bool hyperLowTierClamped;

  const ArcadePs2ModsApplyResult({
    required this.appliedFiles,
    required this.missingAssetMods,
    required this.activeFlags,
    required this.coreOptions,
    required this.iniPath,
    this.preset = ArcadePs2ModPreset.balanced,
    this.hyperLowTierClamped = false,
  });
}

/// Gestor real de mods para GTA San Andreas (PS2 · `SLUS-20946`).
///
/// - Persiste toggles en `SharedPreferences` bajo la clave `ps2_gta_sa_mods`.
/// - Carga el manifiesto desde `assets/mods/gta_sa/manifest.json` (con respaldo
///   integrado para pruebas unitarias o entornos sin bundle de assets).
/// - Copia archivos reales desde el directorio local de mods (o descargados
///   desde Archive.org mediante descompresor ZIP en Dart puro sin dependencias extra)
///   hacia `<romDir>/gta_sa_mods/` y `<systemDir>/pcsx2/`.
/// - Genera `gta_sa_mods.ini` y `pcsx2_mods.json` con los ajustes activos.
class ArcadePs2ModsService extends ChangeNotifier {
  ArcadePs2ModsService._();
  static final ArcadePs2ModsService instance = ArcadePs2ModsService._();

  static const String prefsKey = 'ps2_gta_sa_mods';
  static const String presetPrefsKey = 'ps2_gta_sa_preset';
  static const String installedAssetsPrefsKey = 'ps2_gta_sa_installed_assets_v1';
  static const String gameSerial = 'SLUS-20946';
  static const String defaultModPackUrl =
      '';
  static const String manifestAssetPath = 'assets/mods/gta_sa/manifest.json';

  /// Claves `pcsx2_*` verificadas directamente contra `libretro_pcsx2.so` (PCEE2 arm64-v8a).
  static const Set<String> validCoreOptionKeys = {
    'pcsx2_renderer',
    'pcsx2_cpu_recompiler',
    'pcsx2_rec_ee',
    'pcsx2_rec_iop',
    'pcsx2_rec_vu0',
    'pcsx2_rec_vu1',
    'pcsx2_mtvu',
    'pcsx2_instant_vu1',
    'pcsx2_frame_limiter',
    'pcsx2_widescreen_patches',
    'pcsx2_aspect_ratio',
    'pcsx2_texture_replacements',
    'pcsx2_upscale_multiplier',
    'pcsx2_ee_cycle_rate',
    'pcsx2_ee_cycle_skip',
    'pcsx2_frame_handover',
    'pcsx2_skip_duplicate_frames',
    'pcsx2_hw_download_mode',
    'pcsx2_blending_accuracy',
    'pcsx2_texture_filtering',
    'pcsx2_trilinear_filtering',
    'pcsx2_anisotropic_filtering',
    'pcsx2_mipmapping',
    'pcsx2_deinterlace_mode',
    'pcsx2_audio_buffer_ms',
    'pcsx2_cheats',
    'pcsx2_memcard_slot1_enable',
  };

  /// Variantes de nombre `.pnach` reconocidas por PCSX2/LRPS2 para GTA SA USA
  /// (v1.03 CRC `399A49CA` y v2.01/v3.00 CRC `2C6BE434`, con y sin prefijo serial).
  static const List<String> gtaSaUsaPnachNames = [
    'SLUS-20946_2C6BE434.pnach',
    'SLUS-20946_399A49CA.pnach',
    '2C6BE434.pnach',
    '399A49CA.pnach',
  ];

  /// 12 trucos oficiales verificados de GTA San Andreas (PS2) listos para
  /// inyectarse cuadro a cuadro en DualShock 2 (con cruceta digital real).
  static const List<ArcadeGtaSaCheat> gtaSaPs2Cheats = [
    ArcadeGtaSaCheat(
      id: 'health_armor_money',
      title: 'Salud, Armadura y \$250,000',
      comboLabel: 'R1 R2 L1 × ◀ ▼ ▶ ▲ ◀ ▼ ▶ ▲',
      category: 'Jugador',
      sequence: [11, 13, 10, 0, 6, 5, 7, 4, 6, 5, 7, 4],
    ),
    ArcadeGtaSaCheat(
      id: 'weapons_1',
      title: 'Pack Armas 1 (Básico)',
      comboLabel: 'R1 R2 L1 R2 ◀ ▼ ▶ ▲ ◀ ▼ ▶ ▲',
      category: 'Armas',
      sequence: [11, 13, 10, 13, 6, 5, 7, 4, 6, 5, 7, 4],
    ),
    ArcadeGtaSaCheat(
      id: 'weapons_2',
      title: 'Pack Armas 2 (Profesional)',
      comboLabel: 'R1 R2 L1 R2 ◀ ▼ ▶ ▲ ◀ ▼ ▼ ◀',
      category: 'Armas',
      sequence: [11, 13, 10, 13, 6, 5, 7, 4, 6, 5, 5, 6],
    ),
    ArcadeGtaSaCheat(
      id: 'weapons_3',
      title: 'Pack Armas 3 (Loco)',
      comboLabel: 'R1 R2 L1 R2 ◀ ▼ ▶ ▲ ◀ ▼ ▼ ▼',
      category: 'Armas',
      sequence: [11, 13, 10, 13, 6, 5, 7, 4, 6, 5, 5, 5],
    ),
    ArcadeGtaSaCheat(
      id: 'infinite_ammo',
      title: 'Munición Infinita',
      comboLabel: 'L1 R1 □ R1 ◀ R2 R1 ◀ □ ▼ L1 L1',
      category: 'Armas',
      sequence: [10, 11, 1, 11, 6, 13, 11, 6, 1, 5, 10, 10],
    ),
    ArcadeGtaSaCheat(
      id: 'jetpack',
      title: 'Jetpack',
      comboLabel: 'L1 L2 R1 R2 ▲ ▼ ◀ ▶ L1 L2 R1 R2 ▲ ▼ ◀ ▶',
      category: 'Vehículos',
      sequence: [10, 12, 11, 13, 4, 5, 6, 7, 10, 12, 11, 13, 4, 5, 6, 7],
    ),
    ArcadeGtaSaCheat(
      id: 'tank_rhino',
      title: 'Tanque Rhino',
      comboLabel: '○ ○ L1 ○ ○ ○ L1 L2 R1 △ ○ △',
      category: 'Vehículos',
      sequence: [8, 8, 10, 8, 8, 8, 10, 12, 11, 9, 8, 9],
    ),
    ArcadeGtaSaCheat(
      id: 'jet_hydra',
      title: 'Avión Hydra',
      comboLabel: '△ △ □ ○ × L1 L1 ▼ ▲',
      category: 'Vehículos',
      sequence: [9, 9, 1, 8, 0, 10, 10, 5, 4],
    ),
    ArcadeGtaSaCheat(
      id: 'clear_wanted',
      title: 'Sin Policía (Bajar estrellas)',
      comboLabel: 'R1 R1 ○ R2 ▲ ▼ ▲ ▼ ▲ ▼',
      category: 'Jugador',
      sequence: [11, 11, 8, 13, 4, 5, 4, 5, 4, 5],
    ),
    ArcadeGtaSaCheat(
      id: 'super_jump',
      title: 'Super Salto',
      comboLabel: '▲ ▲ △ △ ▲ ▲ ◀ ▶ □ R2 R2',
      category: 'Jugador',
      sequence: [4, 4, 9, 9, 4, 4, 6, 7, 1, 13, 13],
    ),
    ArcadeGtaSaCheat(
      id: 'flying_cars',
      title: 'Autos Voladores',
      comboLabel: '□ ▼ L2 ▲ L1 ○ ▲ × ◀',
      category: 'Mundo',
      sequence: [1, 5, 12, 4, 10, 8, 4, 0, 6],
    ),
    ArcadeGtaSaCheat(
      id: 'sunny_weather',
      title: 'Día Soleado',
      comboLabel: 'R2 × L1 L1 L2 L2 L2 △',
      category: 'Mundo',
      sequence: [13, 0, 10, 10, 12, 12, 12, 9],
    ),
  ];

  static const List<ArcadePs2ModItem> defaultMods = [
    ArcadePs2ModItem(
      id: 'core_widescreen_base',
      title: 'Widescreen 16:9 base (core)',
      description:
          'Activa parche panorámico 16:9 y relación de aspecto nativos en PCSX2 sin depender de archivos externos.',
      category: 'visual',
      modType: 'core',
      defaultEnabled: true,
      presets: ['base', 'balanced', 'hyperrealistic'],
      verifiedSource: true,
      iniSettings: {'core_widescreen_base': '1'},
      coreOptions: {
        'pcsx2_widescreen_patches': 'enabled',
        'pcsx2_aspect_ratio': '16:9',
      },
    ),
    ArcadePs2ModItem(
      id: 'no_loading_screens',
      title: 'Inicio rápido / Omitir duplicados',
      description:
          'Activa pcsx2_skip_duplicate_frames en vivo para reducir pausas de carga y frames repetidos (solo core).',
      category: 'performance',
      modType: 'core',
      defaultEnabled: true,
      presets: ['base', 'balanced', 'hyperrealistic'],
      verifiedSource: true,
      iniSettings: {'no_loading_screens': '1', 'fast_boot': '1'},
      coreOptions: {'pcsx2_skip_duplicate_frames': 'enabled'},
    ),
    ArcadePs2ModItem(
      id: 'core_audio_stable',
      title: 'Audio estable base (100 ms)',
      description:
          'Fija buffer PCSX2 en 100 ms (>= auto) para evitar cortes y audio lento bajo GS software (solo core).',
      category: 'audio',
      modType: 'core',
      defaultEnabled: true,
      presets: ['base', 'balanced', 'hyperrealistic'],
      verifiedSource: true,
      iniSettings: {'core_audio_stable': '1'},
      coreOptions: {'pcsx2_audio_buffer_ms': '100'},
    ),
    ArcadePs2ModItem(
      id: 'ee_perf_boost',
      title: 'Perfil Fluidez EE (CPU ligera)',
      description:
          'Underclock EE (-1), cycle skip 2 y descargas desactivadas para gama baja en GS software (solo core).',
      category: 'performance',
      modType: 'core',
      defaultEnabled: false,
      presets: ['base'],
      verifiedSource: true,
      iniSettings: {'ee_perf_boost': '1'},
      coreOptions: {
        'pcsx2_ee_cycle_rate': '-1',
        'pcsx2_ee_cycle_skip': '2',
        'pcsx2_hw_download_mode': 'disabled',
      },
    ),
    ArcadePs2ModItem(
      id: 'ps2_bilinear_sharpen',
      title: 'Filtrado Bilineal + Mipmapping PS2',
      description:
          'Aplica bilinear_forced, trilinear PS2, mipmapping y AF 2× al instante sin requerir archivos externos (solo core).',
      category: 'visual',
      modType: 'core',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      iniSettings: {'bilinear_sharpen': '1'},
      coreOptions: {
        'pcsx2_texture_filtering': 'bilinear_forced',
        'pcsx2_trilinear_filtering': 'ps2',
        'pcsx2_mipmapping': 'enabled',
        'pcsx2_anisotropic_filtering': '2',
      },
    ),
    ArcadePs2ModItem(
      id: 'deinterlace_auto',
      title: 'Desentrelazado progresivo Auto',
      description:
          'Activa pcsx2_deinterlace_mode=0 (Automático) para suavizar vibración de imagen entrelazada (solo core).',
      category: 'visual',
      modType: 'core',
      defaultEnabled: false,
      presets: ['balanced', 'hyperrealistic'],
      verifiedSource: true,
      iniSettings: {'deinterlace_mode': 'auto'},
      coreOptions: {'pcsx2_deinterlace_mode': '0'},
    ),
    ArcadePs2ModItem(
      id: 'widescreen_16x9',
      title: 'Widescreen 16:9 + HUD Fix (.pnach)',
      description:
          'Parche oficial PCSX2 SLUS-20946_2C6BE434.pnach para HUD/radar 16:9; sus coreOptions solo se suman si el archivo está aplicado.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: true,
      presets: ['balanced', 'hyperrealistic'],
      verifiedSource: true,
      downloadId: 'pcsx2_widescreen_pnach',
      sourceUrl:
          'https://raw.githubusercontent.com/PCSX2/pcsx2_patches/main/patches/SLUS-20946_2C6BE434.pnach',
      relativePaths: ['patches/SLUS-20946_2C6BE434.pnach'],
      iniSettings: {'widescreen': '1', 'hud_fix': '1'},
      coreOptions: {
        'pcsx2_widescreen_patches': 'enabled',
        'pcsx2_aspect_ratio': '16:9',
      },
    ),
    ArcadePs2ModItem(
      id: 'spanish_audio_text',
      title: 'Idioma / Subtítulos Español',
      description:
          'El motor pide español (RETRO_LANGUAGE_SPANISH); text/spanish.gxt personalizado queda pendiente si se aporta.',
      category: 'locale',
      modType: 'hybrid',
      defaultEnabled: true,
      presets: ['balanced', 'hyperrealistic'],
      relativePaths: ['text/spanish.gxt'],
      iniSettings: {'language': 'es', 'subtitles': '1'},
    ),
    ArcadePs2ModItem(
      id: 'hd_textures',
      title: 'Texturas HD (SA HD Remaster ~6 GB)',
      description:
          'Reemplazos HD generales en pcsx2/textures/$gameSerial/replacements/. coreOptions de carga solo se activan si el pack está instalado.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'archive_gta_sa_hd_remaster_rar',
      sourceUrl:
          'https://archive.org/download/pcsx2-hd-texture-packs/Grand%20Theft%20Auto%20San%20Andreas%20%28USA%29%20%5BSLUS-20946%5D%20HD%20Remaster.rar',
      relativePaths: [
        'textures',
        'pcsx2/textures/$gameSerial/replacements',
      ],
      iniSettings: {'hd_textures': '1'},
      coreOptions: {
        'pcsx2_texture_replacements': 'auto',
        'pcsx2_texture_filtering': 'bilinear_ps2',
        'pcsx2_anisotropic_filtering': '2',
      },
    ),
    ArcadePs2ModItem(
      id: 'sharp_post_fx',
      title: 'Post-FX nítido (Sin blur/ghosting)',
      description:
          'Elimina motion blur y ghosting de radiosity PS2 mediante .pnach de CookiePLMonster (requiere archivo local).',
      category: 'visual',
      modType: 'file',
      defaultEnabled: false,
      presets: ['balanced', 'hyperrealistic'],
      verifiedSource: true,
      downloadId: 'cookieplmonster_sharp_postfx',
      sourceUrl:
          'https://raw.githubusercontent.com/CookiePLMonster/Console-Cheat-Codes/master/PS2/Grand%20Theft%20Auto%20San%20Andreas/Sharp%20Post%20Effects/SLUS-20946_2C6BE434_postfx.pnach',
      relativePaths: ['patches/SLUS-20946_2C6BE434_postfx.pnach'],
      iniSettings: {'sharp_post_fx': '1', 'motion_blur': '0'},
    ),
    ArcadePs2ModItem(
      id: 'high_fps_patch',
      title: 'Parche 60 FPS (SLUS-20946)',
      description:
          'Parche 60 FPS de Gabominated (requiere EE overclock en PCSX2 real); coreOptions solo se activan si el .pnach existe.',
      category: 'performance',
      modType: 'hybrid',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'gabominated_60fps_pnach',
      sourceUrl:
          'https://raw.githubusercontent.com/Gabominated/PCSX2/main/PCSX2%20Patches/SLUS-20946_2C6BE434.pnach',
      relativePaths: ['patches/gta_sa_60fps.pnach'],
      iniSettings: {'target_fps': '60', 'frame_limiter': 'frontend'},
      coreOptions: {
        'pcsx2_frame_limiter': 'frontend',
        'pcsx2_ee_cycle_rate': '0',
        'pcsx2_ee_cycle_skip': '0',
        'pcsx2_frame_handover': 'previous',
        'pcsx2_skip_duplicate_frames': 'enabled',
      },
    ),
    ArcadePs2ModItem(
      id: 'draw_distance',
      title: 'Distancia de dibujo / LOD ampliada',
      description:
          'Amplía LOD/draw distance (2.0×) cuando existe patches/gta_sa_lod.pnach o user.ini local; en gama baja se recorta a 1.0×.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'project_props_repo',
      sourceUrl: 'https://github.com/user-grinch/Project-Props',
      relativePaths: ['user.ini', 'gta_sa.ini', 'patches/gta_sa_lod.pnach'],
      iniSettings: {'draw_distance': '1.75', 'lod_scale': '2.0'},
      coreOptions: {'pcsx2_ee_cycle_rate': '0'},
    ),
    ArcadePs2ModItem(
      id: 'weather_overhaul',
      title: 'Atmósfera y clima SkyGFX (hybrid)',
      description:
          'Ajusta blending básico y deinterlace Auto solo si existe data/timecyc.dat / timecycp.dat local.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: false,
      presets: ['balanced', 'hyperrealistic'],
      verifiedSource: true,
      downloadId: 'skygfx_repo',
      sourceUrl: 'https://github.com/AAP/skygfx',
      relativePaths: ['data/timecyc.dat', 'data/timecycp.dat'],
      iniSettings: {'weather_overhaul': '1', 'ps2_sun_glare': '1'},
      coreOptions: {
        'pcsx2_blending_accuracy': 'basic',
        'pcsx2_deinterlace_mode': '0',
      },
    ),
    ArcadePs2ModItem(
      id: 'sky_gfx_weather',
      title: 'Cielo y clima realista (timecyc / color)',
      description:
          'Requiere data/timecyc.dat (ISO/recomp) o bloque Remove Color Filter de SLUS-20946_2C6BE434.pnach (ref AAP/skygfx).',
      category: 'visual',
      modType: 'file',
      defaultEnabled: false,
      presets: ['balanced', 'hyperrealistic'],
      verifiedSource: true,
      downloadId: 'skygfx_repo',
      sourceUrl: 'https://github.com/AAP/skygfx',
      relativePaths: [
        'data/timecyc.dat',
        'patches/SLUS-20946_2C6BE434_colorfilter.pnach',
      ],
      iniSettings: {'sky_gfx_weather': '1', 'natural_sky': '1'},
    ),
    ArcadePs2ModItem(
      id: 'reshade_color',
      title: 'Color Vibrante PS2 / Sin neblina',
      description:
          'Solo activa blending/trilinear/mipmapping si presets/reshade_sa.ini o parche sin neblina están presentes.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'pcsx2_widescreen_pnach',
      sourceUrl:
          'https://raw.githubusercontent.com/PCSX2/pcsx2_patches/main/patches/SLUS-20946_2C6BE434.pnach',
      relativePaths: ['presets/reshade_sa.ini', 'patches/gta_sa_no_haze.pnach'],
      iniSettings: {
        'color_grading': 'vibrant',
        'contrast': '1.12',
        'saturation': '1.18',
      },
      coreOptions: {
        'pcsx2_blending_accuracy': 'basic',
        'pcsx2_trilinear_filtering': 'ps2',
        'pcsx2_mipmapping': 'enabled',
      },
    ),
    ArcadePs2ModItem(
      id: 'hd_ped_models',
      title: 'Personajes y peds HD (reemplazos)',
      description:
          'Texturas HD para CJ, personajes principales y peatones en pcsx2/textures/$gameSerial/replacements/peds/ (extraídas del pack HD ~6.0 GiB).',
      category: 'models',
      modType: 'file',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'archive_gta_sa_hd_remaster_rar',
      sourceUrl:
          'https://archive.org/download/pcsx2-hd-texture-packs/Grand%20Theft%20Auto%20San%20Andreas%20%28USA%29%20%5BSLUS-20946%5D%20HD%20Remaster.rar',
      relativePaths: [
        'pcsx2/textures/$gameSerial/replacements/peds',
        'models/peds.img',
      ],
      iniSettings: {'hd_ped_models': '1'},
    ),
    ArcadePs2ModItem(
      id: 'hd_weapons',
      title: 'Armas HD (reemplazos)',
      description:
          'Texturas/modelos HD de arsenal en pcsx2/textures/$gameSerial/replacements/weapons/ (o weapon.dat en ISO/recomp).',
      category: 'models',
      modType: 'file',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'archive_gta_sa_hd_remaster_rar',
      sourceUrl:
          'https://archive.org/download/pcsx2-hd-texture-packs/Grand%20Theft%20Auto%20San%20Andreas%20%28USA%29%20%5BSLUS-20946%5D%20HD%20Remaster.rar',
      relativePaths: [
        'pcsx2/textures/$gameSerial/replacements/weapons',
        'data/weapon.dat',
      ],
      iniSettings: {'hd_weapons': '1'},
    ),
    ArcadePs2ModItem(
      id: 'hd_vehicles',
      title: 'Vehículos HD (reemplazos)',
      description:
          'Texturas HD para autos, motos y aeronaves en pcsx2/textures/$gameSerial/replacements/vehicles/ (extraídas del pack HD ~6.0 GiB).',
      category: 'models',
      modType: 'file',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'archive_gta_sa_hd_remaster_rar',
      sourceUrl:
          'https://archive.org/download/pcsx2-hd-texture-packs/Grand%20Theft%20Auto%20San%20Andreas%20%28USA%29%20%5BSLUS-20946%5D%20HD%20Remaster.rar',
      relativePaths: [
        'pcsx2/textures/$gameSerial/replacements/vehicles',
        'models/vehicles.img',
      ],
      iniSettings: {'hd_vehicles': '1'},
    ),
    ArcadePs2ModItem(
      id: 'realistic_handling',
      title: 'Handling realista (handling.cfg)',
      description:
          'Requiere data/handling.cfg ajustado (ISO parcheada o recomp). Ver editor gtahandler y ejemplo gist.',
      category: 'gameplay',
      modType: 'file',
      defaultEnabled: false,
      presets: ['balanced', 'hyperrealistic'],
      verifiedSource: true,
      downloadId: 'handling_cfg_gist',
      sourceUrl:
          'https://gist.githubusercontent.com/phoikoi/33d8477a4d1eaaef7bb05247abc20bd4/raw',
      relativePaths: ['data/handling.cfg'],
      iniSettings: {'realistic_handling': '1', 'grip_multiplier': '1.2'},
    ),
    ArcadePs2ModItem(
      id: 'ped_density',
      title: 'Densidad peatonal y tráfico',
      description:
          'Requiere data/popcycle.dat para aumentar peatones y vehículos (1.5× / 1.35×; ISO/recomp).',
      category: 'gameplay',
      modType: 'file',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'batinium_sa_recomp_repo',
      sourceUrl: 'https://github.com/batinium/gta-sa-ps2-recompiled',
      relativePaths: ['data/popcycle.dat'],
      iniSettings: {'ped_density': '1.5', 'traffic_density': '1.35'},
    ),
    ArcadePs2ModItem(
      id: 'traffic_chaos',
      title: 'Variedad vehicular / Cargrp',
      description:
          'Requiere data/cargrp.dat y data/vehicles.ide para ampliar variedad de vehículos (ISO/recomp).',
      category: 'gameplay',
      modType: 'file',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'batinium_sa_recomp_repo',
      sourceUrl: 'https://github.com/batinium/gta-sa-ps2-recompiled',
      relativePaths: ['data/cargrp.dat', 'data/vehicles.ide'],
      iniSettings: {'traffic_ai': 'improved', 'vehicle_spawn_variety': '1.6'},
    ),
    ArcadePs2ModItem(
      id: 'cutscene_skip',
      title: 'Saltar cinemáticas rápido',
      description:
          'Habilita VU1 instantáneo solo si patches/gta_sa_skip_cutscene.pnach está instalado localmente.',
      category: 'gameplay',
      modType: 'hybrid',
      defaultEnabled: false,
      relativePaths: ['patches/gta_sa_skip_cutscene.pnach'],
      iniSettings: {'cutscene_skip': '1'},
      coreOptions: {'pcsx2_instant_vu1': 'enabled'},
    ),
    ArcadePs2ModItem(
      id: 'cleo_asi_loader',
      title: 'Scripts CLEO / Loader externo',
      description:
          'Prepara cleo/ y scripts/cleo.ini para cargadores externos compatibles (referencia CLEO4).',
      category: 'scripts',
      modType: 'file',
      defaultEnabled: false,
      verifiedSource: true,
      downloadId: 'cleo4_repo',
      sourceUrl: 'https://github.com/cleolibrary/CLEO4',
      relativePaths: ['cleo', 'scripts/cleo.ini'],
      iniSettings: {'cleo_enabled': '1', 'asi_loader': '1'},
    ),
    ArcadePs2ModItem(
      id: 'silentpatch_fixes',
      title: 'Correcciones SilentPatch Lite (.pnach)',
      description:
          'Incluye bloque [Silentpatch Lite Fixes] dentro de SLUS-20946_2C6BE434.pnach (ref CookiePLMonster/SilentPatch).',
      category: 'fixes',
      modType: 'file',
      defaultEnabled: false,
      presets: ['balanced', 'hyperrealistic'],
      verifiedSource: true,
      downloadId: 'pcsx2_widescreen_pnach',
      sourceUrl:
          'https://raw.githubusercontent.com/PCSX2/pcsx2_patches/main/patches/SLUS-20946_2C6BE434.pnach',
      relativePaths: ['patches/gta_sa_fixes.pnach'],
      iniSettings: {'silentpatch_style': '1'},
    ),
    ArcadePs2ModItem(
      id: 'camera_free_fov',
      title: 'FOV / Cámara libre en vehículos',
      description:
          'Requiere patches/gta_sa_fov.pnach para ajustar campo de visión (ref WidescreenFixesPack).',
      category: 'controls',
      modType: 'file',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'widescreen_fixes_repo',
      sourceUrl: 'https://github.com/ThirteenAG/WidescreenFixesPack',
      relativePaths: ['patches/gta_sa_fov.pnach'],
      iniSettings: {'camera_fov': '1.15'},
    ),
    ArcadePs2ModItem(
      id: 'low_latency_audio',
      title: 'Audio radio personalizado / 100 ms',
      description:
          'Mantiene buffer 100 ms si audio/streams/ está instalado localmente (para solo core usa core_audio_stable).',
      category: 'audio',
      modType: 'hybrid',
      defaultEnabled: false,
      relativePaths: ['audio/streams'],
      iniSettings: {'audio_mode': 'balanced_100ms', 'radio_eq': 'bass_boost'},
      coreOptions: {'pcsx2_audio_buffer_ms': '100'},
    ),
    ArcadePs2ModItem(
      id: 'opl_widescreen_cht',
      title: 'Cheat panorámico OPL (SLUS_209.46)',
      description:
          'Usa cheats .cht verificados de PS2-Widescreen/OPL-Widescreen-Cheats colocados en cht/.',
      category: 'visual',
      modType: 'file',
      defaultEnabled: false,
      presets: ['balanced', 'hyperrealistic'],
      verifiedSource: true,
      downloadId: 'opl_widescreen_cht',
      sourceUrl:
          'https://raw.githubusercontent.com/PS2-Widescreen/OPL-Widescreen-Cheats/main/CHT/SLUS_209.46.cht',
      relativePaths: ['cht/SLUS_209.46.cht'],
      iniSettings: {'opl_widescreen_cht': '1'},
    ),
    ArcadePs2ModItem(
      id: 'hd_ui_radar',
      title: 'Radar y HUD HD (Reemplazos UI)',
      description:
          'Reemplaza texturas de minimapa, iconos y menús en pcsx2/textures/$gameSerial/replacements/ui/.',
      category: 'visual',
      modType: 'file',
      defaultEnabled: false,
      presets: ['hyperrealistic'],
      verifiedSource: true,
      downloadId: 'archive_gta_sa_hd_remaster_rar',
      sourceUrl:
          'https://archive.org/download/pcsx2-hd-texture-packs/Grand%20Theft%20Auto%20San%20Andreas%20%28USA%29%20%5BSLUS-20946%5D%20HD%20Remaster.rar',
      relativePaths: ['pcsx2/textures/$gameSerial/replacements/ui'],
      iniSettings: {'hd_ui_radar': '1'},
    ),
  ];

  List<ArcadePs2ModItem> _mods = List<ArcadePs2ModItem>.unmodifiable(defaultMods);
  List<ArcadePs2ModDownload> _downloads = const [];
  Map<String, bool> _enabled = defaultEnabledMap();
  ArcadePs2ModPreset _defaultPreset = ArcadePs2ModPreset.balanced;
  ArcadePs2ModPreset _preset = ArcadePs2ModPreset.balanced;
  bool _presetPersisted = false;
  ArcadeDeviceTier _deviceTier = const ArcadeDeviceTier();
  Set<String> _installedAssetMods = <String>{};
  Set<String> _missingAssetMods = <String>{};
  String _modPackUrl = defaultModPackUrl;
  bool _loaded = false;
  bool _downloading = false;
  double _downloadProgress = 0.0;
  String? _lastError;

  List<ArcadePs2ModItem> get mods => _mods;
  List<ArcadePs2ModItem> get baseMods =>
      List<ArcadePs2ModItem>.unmodifiable(_mods.where((m) => m.isCoreOnly));
  List<ArcadePs2ModItem> get fileAndHybridMods =>
      List<ArcadePs2ModItem>.unmodifiable(_mods.where((m) => !m.isCoreOnly));
  List<ArcadePs2ModDownload> get downloads => _downloads;
  Map<String, bool> get enabledMap => Map<String, bool>.unmodifiable(_enabled);
  ArcadePs2ModPreset get preset => _preset;
  ArcadeDeviceTier get deviceTier => _deviceTier;
  bool get isHyperOnLowTier =>
      _preset == ArcadePs2ModPreset.hyperrealistic &&
      (_deviceTier.tier == 'low' || _deviceTier.shouldForcePerformance);
  String get effectiveDrawDistance => isHyperOnLowTier ? '1.0' : '1.75';
  String get effectiveLodScale => isHyperOnLowTier ? '1.0' : '2.0';
  Set<String> get installedAssetMods => Set<String>.unmodifiable(_installedAssetMods);
  Set<String> get missingAssetMods => Set<String>.unmodifiable(_missingAssetMods);
  String get modPackUrl => _modPackUrl;
  bool get isDownloading => _downloading;
  double get downloadProgress => _downloadProgress;
  String? get lastError => _lastError;

  /// Recomienda preset según el hardware detectado por `ArcadeDeviceTier`.
  static ArcadePs2ModPreset recommendedPresetForTier(ArcadeDeviceTier tier) {
    if (tier.shouldForcePerformance || tier.tier == 'low') {
      return ArcadePs2ModPreset.base;
    }
    if (tier.tier == 'high') {
      return ArcadePs2ModPreset.hyperrealistic;
    }
    return ArcadePs2ModPreset.balanced;
  }

  /// Recomienda preset según el perfTier actual (`ArcadeFpsGovernor` / `perfMode`).
  static ArcadePs2ModPreset recommendedPresetForPerfTier(String perfTier) {
    switch (perfTier.trim().toLowerCase()) {
      case 'ultra_low':
      case 'performance':
        return ArcadePs2ModPreset.base;
      case 'quality':
        return ArcadePs2ModPreset.hyperrealistic;
      default:
        return ArcadePs2ModPreset.balanced;
    }
  }

  /// Mapa de flags habilitados para un preset dado (estricto: `base` solo activa `core`).
  static Map<String, bool> enabledMapForPreset(
    ArcadePs2ModPreset preset, [
    List<ArcadePs2ModItem>? items,
  ]) {
    final list = items ?? defaultMods;
    return {
      for (final m in list)
        m.id: preset == ArcadePs2ModPreset.base
            ? (m.isCoreOnly && m.presets.contains(preset.id))
            : m.presets.contains(preset.id),
    };
  }

  /// Devuelve el estado real de un mod (nunca finge que un mod de archivo está aplicado).
  ArcadePs2ModStatus statusForMod(String modId) {
    final mod = _mods.cast<ArcadePs2ModItem?>().firstWhere(
          (m) => m?.id == modId,
          orElse: () => null,
        );
    if (mod == null || !isEnabled(modId)) {
      return ArcadePs2ModStatus.disabled;
    }
    if (mod.isCoreOnly) {
      return ArcadePs2ModStatus.appliedCore;
    }
    final hasInstalledFile = _installedAssetMods.contains(modId);
    if (hasInstalledFile) {
      return ArcadePs2ModStatus.appliedFile;
    }
    if (mod.hasCoreOptions) {
      return ArcadePs2ModStatus.coreActiveFilePending;
    }
    return ArcadePs2ModStatus.pendingFile;
  }

  static Map<String, bool> defaultEnabledMap([List<ArcadePs2ModItem>? items]) {
    final list = items ?? defaultMods;
    return {for (final m in list) m.id: m.defaultEnabled};
  }

  bool isEnabled(String modId) => _enabled[modId] ?? false;

  bool isAssetModInstalled(String modId) => _installedAssetMods.contains(modId);

  bool get widescreenEnabled => isEnabled('widescreen_16x9');
  bool get hdTexturesEnabled => isEnabled('hd_textures');
  bool get drawDistanceEnabled => isEnabled('draw_distance');
  bool get noLoadingScreensEnabled => isEnabled('no_loading_screens');
  bool get spanishEnabled => isEnabled('spanish_audio_text');

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    await _loadManifest();
    await _loadPrefs();
    _loaded = true;
    notifyListeners();
  }

  Future<void> _loadManifest() async {
    try {
      final raw = await rootBundle.loadString(manifestAssetPath);
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final rawUrl = (decoded['modPackUrl'] ?? '').toString().trim();
        if (rawUrl.startsWith('https://')) {
          _modPackUrl = rawUrl;
        }
        final rawDownloads = decoded['downloads'];
        if (rawDownloads is List) {
          _downloads = List<ArcadePs2ModDownload>.unmodifiable(
            rawDownloads
                .whereType<Map>()
                .map((d) =>
                    ArcadePs2ModDownload.fromJson(Map<String, dynamic>.from(d)))
                .where((d) => d.url.startsWith('https://'))
                .toList(),
          );
        }
        final rawDefaultPreset = (decoded['defaultPreset'] ?? '').toString().trim();
        if (rawDefaultPreset.isNotEmpty) {
          _defaultPreset = ArcadePs2ModPreset.fromId(rawDefaultPreset);
          if (!_presetPersisted) {
            _preset = _defaultPreset;
          }
        }
        final rawMods = decoded['mods'];
        if (rawMods is List && rawMods.isNotEmpty) {
          final parsed = rawMods
              .whereType<Map>()
              .map((m) => ArcadePs2ModItem.fromJson(Map<String, dynamic>.from(m)))
              .where((m) => m.id.isNotEmpty)
              .toList();
          if (parsed.isNotEmpty) {
            _mods = List<ArcadePs2ModItem>.unmodifiable(parsed);
            _enabled = defaultEnabledMap(_mods);
          }
        }
      }
    } catch (_) {
      // Fallback a defaultMods cuando no hay asset bundle (ej. pruebas unitarias).
    }
  }

  Future<void> _loadPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final savedPreset = sp.getString(presetPrefsKey);
      if (savedPreset != null && savedPreset.isNotEmpty) {
        _preset = ArcadePs2ModPreset.fromId(savedPreset);
        _presetPersisted = true;
      }
      final savedInstalled = sp.getStringList(installedAssetsPrefsKey);
      if (savedInstalled != null && savedInstalled.isNotEmpty) {
        _installedAssetMods = {..._installedAssetMods, ...savedInstalled};
      }
      final raw = sp.getString(prefsKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final next = Map<String, bool>.from(_enabled);
        for (final entry in decoded.entries) {
          final key = entry.key.toString();
          if (next.containsKey(key) && entry.value is bool) {
            next[key] = entry.value as bool;
          }
        }
        _enabled = next;
      }
    } catch (_) {}
  }

  /// Actualiza el tier de hardware en memoria; si no hay preset persistido,
  /// adopta y aplica automáticamente la recomendación para el dispositivo.
  void setDeviceTier(ArcadeDeviceTier tier) {
    _deviceTier = tier;
    if (!_presetPersisted) {
      _preset = recommendedPresetForTier(tier);
      _enabled = enabledMapForPreset(_preset, _mods);
    }
    notifyListeners();
  }

  /// Cambia el preset activo y opcionalmente sincroniza todos los flags de mods.
  Future<void> setPreset(
    ArcadePs2ModPreset preset, {
    bool applyToFlags = true,
  }) async {
    await ensureLoaded();
    _preset = preset;
    _presetPersisted = true;
    if (applyToFlags) {
      _enabled = enabledMapForPreset(preset, _mods);
    }
    await _persistPrefs();
    notifyListeners();
  }

  Future<void> setModEnabled(String modId, bool enabled) async {
    await ensureLoaded();
    if (!_enabled.containsKey(modId) && !_mods.any((m) => m.id == modId)) {
      return;
    }
    _enabled = Map<String, bool>.from(_enabled)..[modId] = enabled;
    await _persistPrefs();
    notifyListeners();
  }

  Future<void> resetDefaults() async {
    await ensureLoaded();
    _preset = _defaultPreset;
    _presetPersisted = false;
    _enabled = defaultEnabledMap(_mods);
    await _persistPrefs();
    notifyListeners();
  }

  /// Marca uno o varios mods de archivo como instalados de forma síncrona en memoria
  /// para que la UI pase al instante a `INSTALADO ✓` sin cerrar ni reabrir hojas.
  void markInstalledAssetsSync(
    Iterable<String> modIds, {
    bool enable = true,
  }) {
    final nextInstalled = Set<String>.from(_installedAssetMods);
    final nextMissing = Set<String>.from(_missingAssetMods);
    final nextEnabled = Map<String, bool>.from(_enabled);
    var changed = false;
    for (final raw in modIds) {
      final id = raw.trim();
      if (id.isEmpty) continue;
      if (nextInstalled.add(id)) changed = true;
      if (nextMissing.remove(id)) changed = true;
      if (enable &&
          (nextEnabled.containsKey(id) || _mods.any((m) => m.id == id)) &&
          nextEnabled[id] != true) {
        nextEnabled[id] = true;
        changed = true;
      }
    }
    if (!changed) return;
    _installedAssetMods = nextInstalled;
    _missingAssetMods = nextMissing;
    _enabled = nextEnabled;
    notifyListeners();
  }

  Future<void> markAssetModInstalled(
    String modId, {
    bool enable = true,
  }) async {
    await ensureLoaded();
    final id = modId.trim();
    if (id.isEmpty) return;
    _installedAssetMods = Set<String>.from(_installedAssetMods)..add(id);
    _missingAssetMods = Set<String>.from(_missingAssetMods)..remove(id);
    if (enable && (_enabled.containsKey(id) || _mods.any((m) => m.id == id))) {
      _enabled = Map<String, bool>.from(_enabled)..[id] = true;
    }
    await _persistPrefs();
    notifyListeners();
  }

  Future<void> _persistPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(prefsKey, jsonEncode(_enabled));
      await sp.setString(presetPrefsKey, _preset.id);
      await sp.setStringList(
        installedAssetsPrefsKey,
        _installedAssetMods.toList()..sort(),
      );
    } catch (_) {}
  }

  /// Calcula las opciones Libretro `pcsx2_*` derivadas de los mods activos.
  ///
  /// Separación estricta BASE vs MOD:
  /// - Los mods `core` siempre aportan sus `coreOptions` si están activos.
  /// - Los mods `hybrid` / `file` solo aportan `coreOptions` si están activos
  ///   Y (si requieren archivos) su archivo ya está instalado en `installedAssetMods`.
  /// - Si `preset == hyperrealistic` en gama baja, recorta upscale/EE/AF.
  Map<String, String> coreOptionsForMods([
    Map<String, bool>? overrideFlags,
    Set<String>? installedAssetMods,
    ArcadePs2ModPreset? overridePreset,
    ArcadeDeviceTier? overrideDeviceTier,
  ]) {
    final flags = overrideFlags ?? _enabled;
    final installed = installedAssetMods ?? _installedAssetMods;
    final activePreset = overridePreset ?? _preset;
    final activeTier = overrideDeviceTier ?? _deviceTier;

    // `software` mantiene 60 FPS verificados en móvil; `pcsx2_cheats` habilita
    // parches `.pnach` y `pcsx2_memcard_slot1_enable` asegura guardado en Memory Card.
    final opts = <String, String>{
      'pcsx2_renderer': 'software',
      'pcsx2_cheats': 'enabled',
      'pcsx2_memcard_slot1_enable': 'enabled',
    };

    // 1) BASE (solo core): siempre sin descargas ni archivos externos.
    for (final mod in _mods) {
      if (!mod.isCoreOnly) continue;
      if (!(flags[mod.id] ?? false)) continue;
      for (final entry in mod.coreOptions.entries) {
        if (validCoreOptionKeys.contains(entry.key)) {
          opts[entry.key] = entry.value;
        }
      }
    }

    // 2) MOD (hybrid / file): solo aporta coreOptions si su archivo existe.
    for (final mod in _mods) {
      if (mod.isCoreOnly) continue;
      final active = flags[mod.id] ?? false;
      if (active) {
        if (mod.requiresFiles && !installed.contains(mod.id)) {
          continue;
        }
        for (final entry in mod.coreOptions.entries) {
          if (validCoreOptionKeys.contains(entry.key)) {
            opts[entry.key] = entry.value;
          }
        }
      } else if (mod.id == 'widescreen_16x9' &&
          activePreset != ArcadePs2ModPreset.base) {
        opts['pcsx2_widescreen_patches'] = 'disabled';
        opts['pcsx2_aspect_ratio'] = '4:3';
      }
    }

    // 3) Protección de gama baja cuando el usuario fuerza Hyperrealista.
    if (activePreset == ArcadePs2ModPreset.hyperrealistic &&
        (activeTier.tier == 'low' || activeTier.shouldForcePerformance)) {
      opts['pcsx2_upscale_multiplier'] = '1';
      opts['pcsx2_ee_cycle_rate'] = '-1';
      opts['pcsx2_ee_cycle_skip'] = '2';
      opts['pcsx2_hw_download_mode'] = 'disabled';
      opts['pcsx2_anisotropic_filtering'] = '0';
    }

    opts.removeWhere((k, _) => !validCoreOptionKeys.contains(k));
    return opts;
  }

  /// Directorio local donde se almacenan los archivos descargados del pack de mods.
  Future<Directory> modsStorageDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'inutix_arcade', 'mods', 'gta_sa'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Descarga y descomprime el pack de mods ZIP desde `url` (por defecto `modPackUrl`).
  Future<bool> downloadModPack({String? url}) async {
    if (_downloading) return false;
    await ensureLoaded();
    _downloading = true;
    _downloadProgress = 0.0;
    _lastError = null;
    notifyListeners();

    final targetUrl = (url ?? _modPackUrl).trim();
    http.Client? client;
    if (targetUrl.isEmpty) {
      _lastError = 'Sin pack de mods (mods locales desde manifest).';
      return false;
    }
    try {
      client = http.Client();
      final req = http.Request('GET', Uri.parse(targetUrl));
      final res = await client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        _lastError = 'Pack de mods no disponible (HTTP ${res.statusCode}).';
        return false;
      }
      final total = res.contentLength ?? 0;
      final builder = BytesBuilder(copy: false);
      var received = 0;
      await for (final chunk in res.stream) {
        builder.add(chunk);
        received += chunk.length;
        if (total > 0) {
          _downloadProgress = (received / total).clamp(0.0, 1.0);
          notifyListeners();
        }
      }
      final targetDir = await modsStorageDir();
      final extracted = extractZipBytes(builder.takeBytes(), targetDir);
      if (extracted.isEmpty) {
        _lastError = 'El archivo ZIP no contenía archivos de mod válidos.';
        return false;
      }
      _downloadProgress = 1.0;
      debugPrint('[PS2Mods] Extraídos ${extracted.length} archivos en ${targetDir.path}');
      return true;
    } catch (e) {
      _lastError = 'No se pudo descargar el pack de mods: $e';
      debugPrint('[PS2Mods] downloadModPack error: $e');
      return false;
    } finally {
      client?.close();
      _downloading = false;
      notifyListeners();
    }
  }

  /// Copia archivos reales de mods habilitados desde `sourceModsDir` hacia
  /// `<romDir>/gta_sa_mods/` y `<systemDir>/pcsx2/`, y genera `gta_sa_mods.ini`
  /// y `pcsx2_mods.json` con los ajustes activos.
  Future<ArcadePs2ModsApplyResult> applyModsToRomDir({
    required Directory romDir,
    required Directory systemDir,
    Directory? sourceModsDir,
    Map<String, bool>? overrideFlags,
  }) async {
    if (overrideFlags == null) {
      await ensureLoaded();
    }
    final flags = overrideFlags ?? _enabled;
    final srcRoot = sourceModsDir ?? await modsStorageDir();
    final modOutDir = Directory(p.join(romDir.path, 'gta_sa_mods'));
    if (!await modOutDir.exists()) await modOutDir.create(recursive: true);

    final appliedFiles = <String>[];
    final installedAssetMods = <String>{..._installedAssetMods};
    final missingAssetMods = <String>[];
    final cheatsDir = Directory(p.join(systemDir.path, 'pcsx2', 'cheats'));
    final storeModsRoot = Directory(p.join(systemDir.path, 'gta_sa', 'mods'));
    final effDrawDistance = effectiveDrawDistance;
    final effLodScale = effectiveLodScale;
    final clampedLowTier = isHyperOnLowTier;
    final iniLines = <String>[
      '; Generado por ArcadePs2ModsService (Inutix Arcade)',
      '[gta_sa]',
      'serial=$gameSerial',
      'preset=${_preset.id}',
      'hyper_low_tier_clamped=${clampedLowTier ? 1 : 0}',
    ];

    for (final mod in _mods) {
      final active = flags[mod.id] ?? false;
      iniLines.add('mod_${mod.id}=${active ? 1 : 0}');
      if (!active) continue;

      for (final entry in mod.iniSettings.entries) {
        final val = entry.key == 'draw_distance'
            ? effDrawDistance
            : (entry.key == 'lod_scale' ? effLodScale : entry.value);
        iniLines.add('${entry.key}=$val');
      }

      if (mod.relativePaths.isEmpty) continue;
      var copiedAnyForMod = false;
      for (final rel in mod.relativePaths) {
        final candidates = <String>[
          p.join(srcRoot.path, mod.id, rel),
          p.join(srcRoot.path, rel),
        ];
        for (final cand in candidates) {
          final fType = FileSystemEntity.typeSync(cand);
          if (fType == FileSystemEntityType.notFound) continue;

          if (rel.startsWith('pcsx2/')) {
            final dstPath = p.join(systemDir.path, rel);
            final count = await _copyPath(cand, dstPath, appliedFiles);
            if (count > 0) copiedAnyForMod = true;
          } else {
            final dstPath = p.join(modOutDir.path, rel);
            final count = await _copyPath(cand, dstPath, appliedFiles);
            if (count > 0) {
              copiedAnyForMod = true;
              if (rel.toLowerCase().endsWith('.pnach')) {
                await cheatsDir.create(recursive: true);
                final srcFile = File(cand);
                if (await srcFile.exists()) {
                  final base = p.basename(rel);
                  final targets = base.toUpperCase().contains('SLES')
                      ? <String>[base]
                      : <String>{base, ...gtaSaUsaPnachNames}.toList();
                  for (final name in targets) {
                    final cheatDst = File(p.join(cheatsDir.path, name));
                    await srcFile.copy(cheatDst.path);
                    appliedFiles.add(cheatDst.path);
                  }
                }
              }
            }
          }
          break;
        }
      }
      if (copiedAnyForMod) {
        installedAssetMods.add(mod.id);
      } else if (_hasSystemAssetForMod(mod, cheatsDir, storeModsRoot) ||
          _installedAssetMods.contains(mod.id)) {
        installedAssetMods.add(mod.id);
      } else {
        missingAssetMods.add(mod.id);
      }
    }

    // Escribir user.ini / gta_sa.ini si draw_distance está activo y no venía archivo propio.
    if (flags['draw_distance'] == true) {
      final userIni = File(p.join(modOutDir.path, 'user.ini'));
      if (!await userIni.exists()) {
        await userIni.writeAsString(
          '[Display]\ndraw_distance=$effDrawDistance\nlod_scale=$effLodScale\n',
          flush: true,
        );
        appliedFiles.add(userIni.path);
      }
    }

    final iniFile = File(p.join(modOutDir.path, 'gta_sa_mods.ini'));
    await iniFile.writeAsString('${iniLines.join('\n')}\n', flush: true);
    appliedFiles.add(iniFile.path);

    final coreOpts = coreOptionsForMods(
      flags,
      installedAssetMods,
      _preset,
      _deviceTier,
    );
    final metaFile = File(p.join(modOutDir.path, 'pcsx2_mods.json'));
    await metaFile.writeAsString(
      jsonEncode({
        'serial': gameSerial,
        'preset': _preset.id,
        'hyperLowTierClamped': clampedLowTier,
        'activeFlags': flags,
        'coreOptions': coreOpts,
        'appliedFiles': appliedFiles,
        'missingAssetMods': missingAssetMods,
        'updatedAt': DateTime.now().toIso8601String(),
      }),
      flush: true,
    );
    appliedFiles.add(metaFile.path);

    _installedAssetMods = installedAssetMods;
    _missingAssetMods = Set<String>.from(missingAssetMods);
    await _persistPrefs();
    notifyListeners();

    debugPrint(
      '[PS2Mods] Preset=${_preset.id} · Aplicados ${appliedFiles.length} archivos '
      '(sin assets locales: ${missingAssetMods.join(', ')})',
    );
    return ArcadePs2ModsApplyResult(
      appliedFiles: appliedFiles,
      missingAssetMods: missingAssetMods,
      activeFlags: Map<String, bool>.from(flags),
      coreOptions: coreOpts,
      iniPath: iniFile.path,
      preset: _preset,
      hyperLowTierClamped: clampedLowTier,
    );
  }

  bool _hasSystemAssetForMod(
    ArcadePs2ModItem mod,
    Directory cheatsDir,
    Directory storeModsRoot,
  ) {
    if (cheatsDir.existsSync()) {
      for (final rel in mod.relativePaths) {
        final low = rel.toLowerCase();
        if (low.endsWith('.pnach') || low.endsWith('.cht')) {
          final cheatCandidate = File(p.join(cheatsDir.path, p.basename(rel)));
          if (cheatCandidate.existsSync() && cheatCandidate.lengthSync() > 0) {
            return true;
          }
        }
      }
    }
    if (storeModsRoot.existsSync()) {
      final modDir = Directory(p.join(storeModsRoot.path, mod.id));
      if (modDir.existsSync()) {
        for (final entry in modDir.listSync(recursive: true)) {
          if (entry is File &&
              !entry.path.endsWith('.part') &&
              entry.lengthSync() > 0) {
            return true;
          }
        }
      }
    }
    return false;
  }

  Future<int> _copyPath(
    String srcPath,
    String dstPath,
    List<String> appliedFiles,
  ) async {
    final type = FileSystemEntity.typeSync(srcPath);
    var copied = 0;
    if (type == FileSystemEntityType.file) {
      final dst = File(dstPath);
      await dst.parent.create(recursive: true);
      await File(srcPath).copy(dst.path);
      appliedFiles.add(dst.path);
      copied++;
    } else if (type == FileSystemEntityType.directory) {
      final srcDir = Directory(srcPath);
      await for (final entity in srcDir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final rel = p.relative(entity.path, from: srcDir.path);
        final dst = File(p.join(dstPath, rel));
        await dst.parent.create(recursive: true);
        await entity.copy(dst.path);
        appliedFiles.add(dst.path);
        copied++;
      }
    }
    return copied;
  }

  /// Descompresor ZIP mínimo en Dart puro (soporta Store=0 y Deflate=8) con
  /// protección contra Zip-Slip (`..` o rutas absolutas).
  @visibleForTesting
  static List<String> extractZipBytes(Uint8List bytes, Directory outDir) {
    final extracted = <String>[];
    final bd = ByteData.sublistView(bytes);
    final rootCanonical = p.normalize(outDir.absolute.path);
    var offset = 0;

    while (offset + 30 <= bytes.length) {
      final sig = bd.getUint32(offset, Endian.little);
      if (sig != 0x04034b50) break; // Local file header signature

      final method = bd.getUint16(offset + 8, Endian.little);
      final compSize = bd.getUint32(offset + 18, Endian.little);
      final nameLen = bd.getUint16(offset + 26, Endian.little);
      final extraLen = bd.getUint16(offset + 28, Endian.little);
      final nameStart = offset + 30;
      final dataStart = nameStart + nameLen + extraLen;
      final dataEnd = dataStart + compSize;
      if (dataEnd > bytes.length) break;

      final entryName = utf8.decode(
        bytes.sublist(nameStart, nameStart + nameLen),
        allowMalformed: true,
      );
      offset = dataEnd;

      if (entryName.isEmpty || entryName.endsWith('/')) continue;
      final sanitized = entryName.replaceAll('\\', '/');
      if (sanitized.startsWith('/') || sanitized.contains('..')) continue;

      final outPath = p.normalize(p.join(rootCanonical, sanitized));
      if (!p.isWithin(rootCanonical, outPath)) continue;

      final rawPayload = bytes.sublist(dataStart, dataEnd);
      List<int> content;
      if (method == 0) {
        content = rawPayload;
      } else if (method == 8) {
        content = ZLibCodec(raw: true).decode(rawPayload);
      } else {
        continue;
      }

      final file = File(outPath);
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(content, flush: true);
      extracted.add(outPath);
    }

    return extracted;
  }

  /// Permite sobrescribir estado en memoria para pruebas unitarias aisladas.
  @visibleForTesting
  void resetForTest({
    Map<String, bool>? enabled,
    ArcadePs2ModPreset preset = ArcadePs2ModPreset.balanced,
    Set<String>? installedAssetMods,
    ArcadeDeviceTier deviceTier = const ArcadeDeviceTier(),
  }) {
    _mods = List<ArcadePs2ModItem>.unmodifiable(defaultMods);
    _downloads = const [];
    _defaultPreset = ArcadePs2ModPreset.balanced;
    _preset = preset;
    _presetPersisted = false;
    _deviceTier = deviceTier;
    _enabled = enabled != null
        ? Map<String, bool>.from(enabled)
        : defaultEnabledMap(_mods);
    _installedAssetMods = installedAssetMods != null
        ? Set<String>.from(installedAssetMods)
        : <String>{};
    _missingAssetMods = <String>{};
    _loaded = true;
    _lastError = null;
  }
}
