import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  final List<String> modIds;
  final int verifiedStatus;
  final String verifiedAt;

  const ArcadePs2ModDownload({
    required this.id,
    required this.title,
    required this.url,
    required this.kind,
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
  final bool verifiedSource;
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
    this.verifiedSource = false,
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
    final rawCore = j['coreOptions'];
    final rawIni = j['iniSettings'];
    final paths = rawPaths is List
        ? rawPaths.map((e) => e.toString()).toList()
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
      verifiedSource: j['verifiedSource'] == true,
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

/// Resultado real de aplicar mods al directorio de la ROM y al sistema PCSX2.
@immutable
class ArcadePs2ModsApplyResult {
  final List<String> appliedFiles;
  final List<String> missingAssetMods;
  final Map<String, bool> activeFlags;
  final Map<String, String> coreOptions;
  final String iniPath;

  const ArcadePs2ModsApplyResult({
    required this.appliedFiles,
    required this.missingAssetMods,
    required this.activeFlags,
    required this.coreOptions,
    required this.iniPath,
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
  };

  static const List<ArcadePs2ModItem> defaultMods = [
    ArcadePs2ModItem(
      id: 'widescreen_16x9',
      title: 'Widescreen 16:9 + HUD Fix',
      description:
          'Activa parche panorámico 16:9 nativo en PCSX2 al instante; archivo .pnach opcional para radar y HUD.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: true,
      verifiedSource: true,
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
      id: 'no_loading_screens',
      title: 'Inicio rápido / Omitir duplicados',
      description:
          'Activa pcsx2_skip_duplicate_frames en vivo para reducir pausas de carga y frames repetidos (solo core).',
      category: 'performance',
      modType: 'core',
      defaultEnabled: true,
      verifiedSource: true,
      iniSettings: {'no_loading_screens': '1', 'fast_boot': '1'},
      coreOptions: {'pcsx2_skip_duplicate_frames': 'enabled'},
    ),
    ArcadePs2ModItem(
      id: 'spanish_audio_text',
      title: 'Idioma / Subtítulos Español',
      description:
          'El motor pide español (RETRO_LANGUAGE_SPANISH); text/spanish.gxt personalizado queda pendiente si se aporta.',
      category: 'locale',
      modType: 'hybrid',
      defaultEnabled: true,
      relativePaths: ['text/spanish.gxt'],
      iniSettings: {'language': 'es', 'subtitles': '1'},
    ),
    ArcadePs2ModItem(
      id: 'hd_textures',
      title: 'Texturas HD (SA HD Remaster)',
      description:
          'Habilita carga de reemplazos en PCSX2 al instante; el pack HD (~6 GB) requiere descarga manual en pcsx2/textures/$gameSerial/replacements/.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: false,
      verifiedSource: true,
      sourceUrl: 'https://archive.org/details/pcsx2-hd-texture-packs',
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
      verifiedSource: true,
      sourceUrl:
          'https://raw.githubusercontent.com/CookiePLMonster/Console-Cheat-Codes/master/PS2/Grand%20Theft%20Auto%20San%20Andreas/Sharp%20Post%20Effects/SLUS-20946_2C6BE434_postfx.pnach',
      relativePaths: ['patches/SLUS-20946_2C6BE434_postfx.pnach'],
      iniSettings: {'sharp_post_fx': '1', 'motion_blur': '0'},
    ),
    ArcadePs2ModItem(
      id: 'high_fps_patch',
      title: 'Parche 60 FPS (SLUS-20946)',
      description:
          'Ajusta opciones PCSX2 (EE nominal, sin cycle skip ni handover bloqueante); el parche 60 FPS real requiere gta_sa_60fps.pnach.',
      category: 'performance',
      modType: 'hybrid',
      defaultEnabled: false,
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
      id: 'ee_perf_boost',
      title: 'Perfil Fluidez EE (CPU ligera)',
      description:
          'Underclock EE (-1), cycle skip 2 y descargas desactivadas para gama media/baja en GS software (solo core).',
      category: 'performance',
      modType: 'core',
      defaultEnabled: false,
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
      verifiedSource: true,
      iniSettings: {'deinterlace_mode': 'auto'},
      coreOptions: {'pcsx2_deinterlace_mode': '0'},
    ),
    ArcadePs2ModItem(
      id: 'draw_distance',
      title: 'Distancia de dibujo / LOD ampliada',
      description:
          'Fija reloj EE nominal y genera user.ini con LOD 2.0×; ampliar draw distance dentro del motor requiere gta_sa_lod.pnach.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: false,
      relativePaths: ['user.ini', 'gta_sa.ini', 'patches/gta_sa_lod.pnach'],
      iniSettings: {'draw_distance': '1.75', 'lod_scale': '2.0'},
      coreOptions: {'pcsx2_ee_cycle_rate': '0'},
    ),
    ArcadePs2ModItem(
      id: 'weather_overhaul',
      title: 'Atmósfera y clima SkyGFX PS2',
      description:
          'Ajusta blending básico y deinterlace Auto; requiere data/timecyc.dat / timecycp.dat para iluminación personalizada.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: false,
      verifiedSource: true,
      sourceUrl: 'https://github.com/AAP/skygfx',
      relativePaths: ['data/timecyc.dat', 'data/timecycp.dat'],
      iniSettings: {'weather_overhaul': '1', 'ps2_sun_glare': '1'},
      coreOptions: {
        'pcsx2_blending_accuracy': 'basic',
        'pcsx2_deinterlace_mode': '0',
      },
    ),
    ArcadePs2ModItem(
      id: 'reshade_color',
      title: 'Color Vibrante PS2 / Sin neblina',
      description:
          'Activa blending básico, trilinear PS2 y mipmapping; presets/reshade_sa.ini y parche sin neblina requieren archivo local.',
      category: 'visual',
      modType: 'hybrid',
      defaultEnabled: false,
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
      id: 'realistic_handling',
      title: 'Handling realista (física PS2+)',
      description:
          'Pendiente de archivo: requiere data/handling.cfg personalizado en ISO parcheada o loader externo.',
      category: 'gameplay',
      modType: 'file',
      defaultEnabled: false,
      relativePaths: ['data/handling.cfg'],
      iniSettings: {'realistic_handling': '1', 'grip_multiplier': '1.2'},
    ),
    ArcadePs2ModItem(
      id: 'ped_density',
      title: 'Densidad peatonal y tráfico',
      description:
          'Pendiente de archivo: requiere data/popcycle.dat para aumentar peatones y vehículos (1.5× / 1.35×).',
      category: 'gameplay',
      modType: 'file',
      defaultEnabled: false,
      relativePaths: ['data/popcycle.dat'],
      iniSettings: {'ped_density': '1.5', 'traffic_density': '1.35'},
    ),
    ArcadePs2ModItem(
      id: 'traffic_chaos',
      title: 'Variedad vehicular / Cargrp',
      description:
          'Pendiente de archivo: requiere data/cargrp.dat y data/vehicles.ide para ampliar variedad de vehículos.',
      category: 'gameplay',
      modType: 'file',
      defaultEnabled: false,
      relativePaths: ['data/cargrp.dat', 'data/vehicles.ide'],
      iniSettings: {'traffic_ai': 'improved', 'vehicle_spawn_variety': '1.6'},
    ),
    ArcadePs2ModItem(
      id: 'cutscene_skip',
      title: 'Saltar cinemáticas rápido',
      description:
          'Habilita VU1 instantáneo en core; el salto automático de intros requiere patches/gta_sa_skip_cutscene.pnach.',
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
          'Pendiente de archivo: prepara cleo/ y scripts/cleo.ini para cargadores externos compatibles (referencia CLEO4).',
      category: 'scripts',
      modType: 'file',
      defaultEnabled: false,
      verifiedSource: true,
      sourceUrl: 'https://github.com/cleolibrary/CLEO4',
      relativePaths: ['cleo', 'scripts/cleo.ini'],
      iniSettings: {'cleo_enabled': '1', 'asi_loader': '1'},
    ),
    ArcadePs2ModItem(
      id: 'silentpatch_fixes',
      title: 'Correcciones estilo SilentPatch',
      description:
          'Pendiente de archivo: requiere parche .pnach adaptado a SLUS-20946 (repo oficial es referencia de bugs PC/PS2).',
      category: 'fixes',
      modType: 'file',
      defaultEnabled: false,
      verifiedSource: true,
      sourceUrl: 'https://github.com/CookiePLMonster/SilentPatch',
      relativePaths: ['patches/gta_sa_fixes.pnach'],
      iniSettings: {'silentpatch_style': '1'},
    ),
    ArcadePs2ModItem(
      id: 'camera_free_fov',
      title: 'FOV / Cámara libre en vehículos',
      description:
          'Pendiente de archivo: requiere patches/gta_sa_fov.pnach para ajustar campo de visión y altura de cámara.',
      category: 'controls',
      modType: 'file',
      defaultEnabled: false,
      relativePaths: ['patches/gta_sa_fov.pnach'],
      iniSettings: {'camera_fov': '1.15'},
    ),
    ArcadePs2ModItem(
      id: 'low_latency_audio',
      title: 'Audio estable (100 ms) / Radio',
      description:
          'Mantiene buffer PCSX2 en 100 ms (>= auto) para evitar underruns y audio lento; streams en audio/streams/ opcionales.',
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
          'Pendiente de archivo: usa cheats .cht verificados de PS2-Widescreen/OPL-Widescreen-Cheats colocados en cht/.',
      category: 'visual',
      modType: 'file',
      defaultEnabled: false,
      verifiedSource: true,
      sourceUrl:
          'https://raw.githubusercontent.com/PS2-Widescreen/OPL-Widescreen-Cheats/main/CHT/SLUS_209.46.cht',
      relativePaths: ['cht/SLUS_209.46.cht'],
      iniSettings: {'opl_widescreen_cht': '1'},
    ),
    ArcadePs2ModItem(
      id: 'hd_ui_radar',
      title: 'Radar y HUD HD (Reemplazos UI)',
      description:
          'Pendiente de archivo: reemplaza texturas de minimapa, iconos y menús en pcsx2/textures/$gameSerial/replacements/ui/.',
      category: 'visual',
      modType: 'file',
      defaultEnabled: false,
      verifiedSource: true,
      sourceUrl: 'https://archive.org/details/pcsx2-hd-texture-packs',
      relativePaths: ['pcsx2/textures/$gameSerial/replacements/ui'],
      iniSettings: {'hd_ui_radar': '1'},
    ),
  ];

  List<ArcadePs2ModItem> _mods = List<ArcadePs2ModItem>.unmodifiable(defaultMods);
  List<ArcadePs2ModDownload> _downloads = const [];
  Map<String, bool> _enabled = defaultEnabledMap();
  Set<String> _installedAssetMods = <String>{};
  Set<String> _missingAssetMods = <String>{};
  String _modPackUrl = defaultModPackUrl;
  bool _loaded = false;
  bool _downloading = false;
  double _downloadProgress = 0.0;
  String? _lastError;

  List<ArcadePs2ModItem> get mods => _mods;
  List<ArcadePs2ModDownload> get downloads => _downloads;
  Map<String, bool> get enabledMap => Map<String, bool>.unmodifiable(_enabled);
  Set<String> get installedAssetMods => Set<String>.unmodifiable(_installedAssetMods);
  Set<String> get missingAssetMods => Set<String>.unmodifiable(_missingAssetMods);
  String get modPackUrl => _modPackUrl;
  bool get isDownloading => _downloading;
  double get downloadProgress => _downloadProgress;
  String? get lastError => _lastError;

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
    _enabled = defaultEnabledMap(_mods);
    await _persistPrefs();
    notifyListeners();
  }

  Future<void> _persistPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(prefsKey, jsonEncode(_enabled));
    } catch (_) {}
  }

  /// Calcula las opciones Libretro `pcsx2_*` derivadas de los mods activos.
  Map<String, String> coreOptionsForMods([Map<String, bool>? overrideFlags]) {
    final flags = overrideFlags ?? _enabled;
    // `vulkan`/`parallel-gs` (GSDeviceVK) requieren presentación Vulkan aún no implementada
    // en el motor nativo actual (solo HW Render GLES); `software` funciona sin Vulkan.
    final opts = <String, String>{
      'pcsx2_renderer': 'software',
    };
    for (final mod in _mods) {
      final active = flags[mod.id] ?? false;
      if (active) {
        for (final entry in mod.coreOptions.entries) {
          if (validCoreOptionKeys.contains(entry.key)) {
            opts[entry.key] = entry.value;
          }
        }
      } else if (mod.id == 'widescreen_16x9') {
        opts['pcsx2_widescreen_patches'] = 'disabled';
        opts['pcsx2_aspect_ratio'] = '4:3';
      }
    }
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
    final installedAssetMods = <String>{};
    final missingAssetMods = <String>[];
    final iniLines = <String>[
      '; Generado por ArcadePs2ModsService (Inutix Arcade)',
      '[gta_sa]',
      'serial=$gameSerial',
    ];

    for (final mod in _mods) {
      final active = flags[mod.id] ?? false;
      iniLines.add('mod_${mod.id}=${active ? 1 : 0}');
      if (!active) continue;

      for (final entry in mod.iniSettings.entries) {
        iniLines.add('${entry.key}=${entry.value}');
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
            if (count > 0) copiedAnyForMod = true;
          }
          break;
        }
      }
      if (copiedAnyForMod) {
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
          '[Display]\ndraw_distance=1.75\nlod_scale=2.0\n',
          flush: true,
        );
        appliedFiles.add(userIni.path);
      }
    }

    final iniFile = File(p.join(modOutDir.path, 'gta_sa_mods.ini'));
    await iniFile.writeAsString('${iniLines.join('\n')}\n', flush: true);
    appliedFiles.add(iniFile.path);

    final coreOpts = coreOptionsForMods(flags);
    final metaFile = File(p.join(modOutDir.path, 'pcsx2_mods.json'));
    await metaFile.writeAsString(
      jsonEncode({
        'serial': gameSerial,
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
    notifyListeners();

    debugPrint(
      '[PS2Mods] Aplicados ${appliedFiles.length} archivos '
      '(sin assets locales: ${missingAssetMods.join(', ')})',
    );
    return ArcadePs2ModsApplyResult(
      appliedFiles: appliedFiles,
      missingAssetMods: missingAssetMods,
      activeFlags: Map<String, bool>.from(flags),
      coreOptions: coreOpts,
      iniPath: iniFile.path,
    );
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
  void resetForTest({Map<String, bool>? enabled}) {
    _mods = List<ArcadePs2ModItem>.unmodifiable(defaultMods);
    _downloads = const [];
    _enabled = enabled != null
        ? Map<String, bool>.from(enabled)
        : defaultEnabledMap(_mods);
    _installedAssetMods = <String>{};
    _missingAssetMods = <String>{};
    _loaded = true;
    _lastError = null;
  }
}
