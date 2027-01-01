import 'package:flutter/foundation.dart';

import 'arcade_native_retro_service.dart';

/// Perfil automático verificado por consola retro (cero configuración manual).
///
/// Todas las claves en [coreOptions] fueron verificadas literalmente
/// (`\x00key\x00`) dentro del ELF `arm64-v8a` correspondiente en `jniLibs/`.
@immutable
class ArcadeConsoleProfile {
  final String consoleId;
  final String coreSo;
  final Map<String, String> perfTierByDeviceTier;
  final Map<String, String> coreOptions;
  final Map<String, Map<String, String>> coreOptionsByTier;
  final bool biosRequired;
  final List<String> biosFiles;
  final String biosSubdir;
  final List<String> romExtensions;
  final int maxPlayers;
  final bool needsAnalogSticks;
  final String defaultModsPreset;
  final String capacityNote;
  final bool isHeavy3d;
  final bool supported;
  final String coreFile;
  final int minRamGb;
  final int recommendedRamGb;
  final bool requiresVulkan;
  final int minApi;
  final String statusBadge;

  const ArcadeConsoleProfile({
    required this.consoleId,
    required this.coreSo,
    required this.perfTierByDeviceTier,
    required this.coreOptions,
    this.coreOptionsByTier = const {},
    required this.biosRequired,
    this.biosFiles = const [],
    this.biosSubdir = '',
    required this.romExtensions,
    required this.maxPlayers,
    required this.needsAnalogSticks,
    this.defaultModsPreset = '',
    required this.capacityNote,
    this.isHeavy3d = false,
    this.supported = true,
    this.coreFile = '',
    this.minRamGb = 1,
    this.recommendedRamGb = 1,
    this.requiresVulkan = false,
    this.minApi = 21,
    this.statusBadge = 'Soportada',
  });

  String get effectiveCoreFile => coreFile.isNotEmpty ? coreFile : coreSo;

  /// Calcula el tier inicial de rendimiento a partir de la gama del equipo,
  /// batería (<20%) y estado térmico.
  ///
  /// Regla de oro:
  /// - Nunca asigna `quality` a `ps2`, `psp`, `n64`, `nds` ni `ps1`.
  /// - `low`/`mid`: `performance` (o `ultra_low` en 2D ligero con batería <20% o throttling).
  /// - `high`: `auto` en 3D/NDS o `quality` solo en 2D ligero.
  String perfTierForDevice(ArcadeDeviceTier device) {
    if (device.shouldForcePerformance) {
      return isHeavy3d ? 'performance' : 'ultra_low';
    }
    final deviceKey = switch (device.tier.toLowerCase().trim()) {
      'high' => 'high',
      'low' => 'low',
      _ => 'mid',
    };
    final candidate = perfTierByDeviceTier[deviceKey] ??
        (isHeavy3d ? 'performance' : 'performance');
    if (isHeavy3d && candidate == 'quality') {
      return 'auto';
    }
    return candidate;
  }

  /// Opciones efectivas del core según tier del equipo, batería (<20%) y estado térmico.
  Map<String, String> coreOptionsForDevice(ArcadeDeviceTier device) {
    final tier = perfTierForDevice(device);
    final override = coreOptionsByTier[tier];
    if (override == null || override.isEmpty) return coreOptions;
    return {...coreOptions, ...override};
  }
}

/// Registro maestro de perfiles automáticos para las 13 consolas retro de TV.
class ArcadeConsoleProfiles {
  ArcadeConsoleProfiles._();

  /// Consolas que nunca deben usar tier `quality` por costo CPU/GPU.
  static const Set<String> noQualityConsoleIds = {
    'wii',
    'gc',
    'ps2',
    '3ds',
    'dc',
    'saturn',
    'psp',
    'n64',
    'nds',
    'ps1',
  };

  /// Etiqueta legible en español del tier activo para mostrar en HUD informativo.
  static String perfTierLabel(String tier) {
    switch (tier.toLowerCase().trim()) {
      case 'ultra_low':
        return 'Ultra fluido';
      case 'performance':
        return 'Fluido';
      case 'quality':
        return 'Alta calidad';
      default:
        return 'Balanceado';
    }
  }

  /// Opciones verificadas de PCSX2 (las 25 claves reales de `libretro_pcsx2.so`).
  static const Map<String, String> _pcsx2AutoOptions = {
    'pcsx2_renderer': 'software',
    'pcsx2_cpu_recompiler': 'enabled',
    'pcsx2_rec_ee': 'enabled',
    'pcsx2_rec_iop': 'enabled',
    'pcsx2_rec_vu0': 'enabled',
    'pcsx2_rec_vu1': 'enabled',
    'pcsx2_mtvu': 'enabled',
    'pcsx2_instant_vu1': 'enabled',
    'pcsx2_frame_limiter': 'frontend',
    'pcsx2_widescreen_patches': 'enabled',
    'pcsx2_aspect_ratio': '16:9',
    'pcsx2_texture_replacements': 'disabled',
    'pcsx2_upscale_multiplier': '1',
    'pcsx2_ee_cycle_rate': '-1',
    'pcsx2_ee_cycle_skip': '1',
    'pcsx2_frame_handover': 'previous',
    'pcsx2_skip_duplicate_frames': 'enabled',
    'pcsx2_hw_download_mode': 'unsynchronized',
    'pcsx2_blending_accuracy': 'basic',
    'pcsx2_texture_filtering': 'bilinear_ps2',
    'pcsx2_trilinear_filtering': 'off',
    'pcsx2_anisotropic_filtering': '0',
    'pcsx2_mipmapping': 'enabled',
    'pcsx2_deinterlace_mode': '1',
    'pcsx2_audio_buffer_ms': '100',
  };

  static const Map<String, ArcadeConsoleProfile> all = {
    'wii': ArcadeConsoleProfile(
      consoleId: 'wii',
      coreSo: 'libretro_dolphin.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'dolphin_renderer': 'Hardware',
        'dolphin_cpu_core': 'JITARM64',
        'dolphin_efb_scale': '1x (640x528)',
        'dolphin_dsp_hle': 'enabled',
        'dolphin_dsp_jit': 'enabled',
        'dolphin_fastmem': 'enabled',
        'dolphin_widescreen': 'enabled',
        'dolphin_progressive_scan': 'enabled',
        'dolphin_shader_compilation_mode': 'Synchronous',
        'dolphin_skip_dupe_frames': 'enabled',
        'dolphin_language': 'Spanish',
      },
      biosRequired: false,
      romExtensions: ['.rvz', '.wbfs', '.iso', '.ciso', '.gcm'],
      maxPlayers: 4,
      needsAnalogSticks: true,
      capacityNote: 'Wii: hasta 4 jugadores (Dolphin), ROM ~650 MB–4.5 GB',
      isHeavy3d: true,
      minRamGb: 4,
      recommendedRamGb: 4,
      statusBadge: 'Soportada',
    ),
    'gc': ArcadeConsoleProfile(
      consoleId: 'gc',
      coreSo: 'libretro_dolphin.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'dolphin_renderer': 'Hardware',
        'dolphin_cpu_core': 'JITARM64',
        'dolphin_efb_scale': '1x (640x528)',
        'dolphin_dsp_hle': 'enabled',
        'dolphin_dsp_jit': 'enabled',
        'dolphin_fastmem': 'enabled',
        'dolphin_widescreen': 'enabled',
        'dolphin_progressive_scan': 'enabled',
        'dolphin_shader_compilation_mode': 'Synchronous',
        'dolphin_skip_dupe_frames': 'enabled',
        'dolphin_language': 'Spanish',
      },
      biosRequired: false,
      romExtensions: ['.iso', '.rvz', '.ciso', '.gcm', '.zip'],
      maxPlayers: 4,
      needsAnalogSticks: true,
      capacityNote: 'GameCube: hasta 4 jugadores (Dolphin), ROM ~1.3 GB',
      isHeavy3d: true,
      minRamGb: 3,
      recommendedRamGb: 4,
      statusBadge: 'Soportada',
    ),
    '3ds': ArcadeConsoleProfile(
      consoleId: '3ds',
      coreSo: 'libretro_citra.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'citra_use_cpu_jit': 'enabled',
        'citra_use_hw_shaders': 'enabled',
        'citra_use_hw_shader_cache': 'enabled',
        'citra_use_shader_jit': 'enabled',
        'citra_resolution_factor': '1x (Native)',
        'citra_layout_option': 'Large Screen, Small Screen',
        'citra_touch_touchscreen': 'enabled',
        'citra_is_new_3ds': 'enabled',
        'citra_use_acc_mul': 'disabled',
        'citra_language': 'Spanish',
      },
      coreOptionsByTier: {
        'performance': {'citra_use_acc_mul': 'disabled'},
        'auto': {'citra_use_acc_mul': 'enabled'},
      },
      biosRequired: false,
      romExtensions: ['.3ds', '.cci', '.cxi', '.zip'],
      maxPlayers: 1,
      needsAnalogSticks: true,
      capacityNote: '3DS: 1 jugador táctil (Citra GLES), ROM ~250 MB–1.5 GB',
      isHeavy3d: true,
      minRamGb: 4,
      recommendedRamGb: 6,
      statusBadge: 'Soportada',
    ),
    'dc': ArcadeConsoleProfile(
      consoleId: 'dc',
      coreSo: 'libretro_flycast.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'reicast_hle_bios': 'enabled',
        'reicast_threaded_rendering': 'enabled',
        'reicast_internal_resolution': '640x480',
        'reicast_anisotropic_filtering': 'off',
        'reicast_auto_skip_frame': 'disabled',
        'reicast_widescreen_hack': 'enabled',
        'reicast_alpha_sorting': 'per-triangle (normal)',
        'reicast_mipmapping': 'enabled',
        'reicast_language': 'Spanish',
      },
      coreOptionsByTier: {
        'performance': {
          'reicast_internal_resolution': '640x480',
          'reicast_anisotropic_filtering': 'off',
          'reicast_auto_skip_frame': 'some',
        },
        'auto': {
          'reicast_internal_resolution': '960x720',
          'reicast_anisotropic_filtering': '2',
          'reicast_auto_skip_frame': 'disabled',
        },
      },
      biosRequired: false,
      romExtensions: ['.chd', '.cdi', '.gdi', '.zip'],
      maxPlayers: 4,
      needsAnalogSticks: true,
      capacityNote: 'Dreamcast: hasta 4 jugadores (Flycast HLE), ROM ~100–900 MB',
      isHeavy3d: true,
      minRamGb: 2,
      recommendedRamGb: 3,
      statusBadge: 'Soportada',
    ),
    'saturn': ArcadeConsoleProfile(
      consoleId: 'saturn',
      coreSo: 'libretro_yabasanshiro.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'yabasanshiro_force_hle_bios': 'enabled',
        'yabasanshiro_sh2coretype': 'dynarec',
        'yabasanshiro_frameskip': 'disabled',
        'yabasanshiro_rbg_resolution_mode': 'original',
        'yabasanshiro_rbg_use_compute_shader': 'disabled',
        'yabasanshiro_system_language': 'Spanish',
      },
      coreOptionsByTier: {
        'performance': {'yabasanshiro_frameskip': 'enabled'},
        'auto': {'yabasanshiro_frameskip': 'disabled'},
      },
      biosRequired: false,
      romExtensions: ['.chd', '.cue', '.iso', '.zip'],
      maxPlayers: 2,
      needsAnalogSticks: false,
      capacityNote: 'Saturn: hasta 2 jugadores (YabaSanshiro HLE), ROM ~150–450 MB',
      isHeavy3d: true,
      minRamGb: 2,
      recommendedRamGb: 2,
      statusBadge: 'Soportada',
    ),
    'ps2': ArcadeConsoleProfile(
      consoleId: 'ps2',
      coreSo: 'libretro_pcsx2.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: _pcsx2AutoOptions,
      biosRequired: true,
      biosFiles: ['scph30001r.bin'],
      biosSubdir: 'pcsx2/bios',
      romExtensions: ['.chd', '.iso', '.cso', '.gz'],
      maxPlayers: 2,
      needsAnalogSticks: true,
      defaultModsPreset: 'balanced',
      capacityNote: 'PS2: hasta 2 jugadores, ROM ~2.5 GB',
      isHeavy3d: true,
      minRamGb: 2,
      recommendedRamGb: 4,
      statusBadge: 'Soportada',
    ),
    'psp': ArcadeConsoleProfile(
      consoleId: 'psp',
      coreSo: 'libretro_ppsspp.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'ppsspp_cpu_core': 'JIT',
        'ppsspp_backend': 'opengl',
        'ppsspp_software_rendering': 'disabled',
        'ppsspp_fast_memory': 'enabled',
        'ppsspp_ignore_bad_memory_access': 'enabled',
        'ppsspp_io_timing_method': 'Fast',
        'ppsspp_force_lag_sync': 'disabled',
        'ppsspp_frame_duplication': 'enabled',
        'ppsspp_detect_vsync_swap_interval': 'disabled',
        'ppsspp_inflight_frames': 'Up to 2',
        'ppsspp_depth_raster': 'off',
        'ppsspp_skip_buffer_effects': 'disabled',
        'ppsspp_skip_gpu_readbacks': 'enabled',
        'ppsspp_mulitsample_level': 'Disabled',
        'ppsspp_texture_filtering': 'Auto',
        'ppsspp_texture_scaling_level': 'disabled',
        'ppsspp_texture_deposterize': 'disabled',
        'ppsspp_texture_shader': 'disabled',
        'ppsspp_cropto16x9': 'enabled',
        'ppsspp_psp_model': 'psp_2000_3000',
        'ppsspp_language': 'Spanish',
      },
      biosRequired: false,
      romExtensions: ['.chd', '.cso', '.iso', '.pbp'],
      maxPlayers: 1,
      needsAnalogSticks: true,
      capacityNote: 'PSP: 1 jugador, ROM ~300 MB–1.5 GB',
      isHeavy3d: true,
    ),
    'ps1': ArcadeConsoleProfile(
      consoleId: 'ps1',
      coreSo: 'libretro_pcsx_rearmed.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'pcsx_rearmed_bios': 'auto',
        'pcsx_rearmed_drc': 'enabled',
        'pcsx_rearmed_drc_thread': 'disabled',
        'pcsx_rearmed_gpu_thread_rendering': 'disabled',
        'pcsx_rearmed_spu_thread': 'disabled',
        'pcsx_rearmed_cd_readahead': '0',
        'pcsx_rearmed_cd_turbo': 'disabled',
        'pcsx_rearmed_memcard2': 'disabled',
        'pcsx_rearmed_neon_enhancement_enable': 'enabled',
        'pcsx_rearmed_neon_enhancement_no_main': 'disabled',
        'pcsx_rearmed_neon_interlace_enable_v2': 'disabled',
        'pcsx_rearmed_dithering': 'disabled',
        'pcsx_rearmed_frameskip_type': 'disabled',
        'pcsx_rearmed_multitap': 'auto',
        'pcsx_rearmed_multitap1': 'auto',
        'pcsx_rearmed_multitap2': 'disabled',
      },
      biosRequired: true,
      biosFiles: ['scph1001.bin'],
      biosSubdir: '',
      romExtensions: ['.chd', '.pbp', '.bin', '.iso', '.zip'],
      maxPlayers: 4,
      needsAnalogSticks: false,
      capacityNote: 'PS1: hasta 4 jugadores (Multitap), ROM ~100–650 MB',
      isHeavy3d: true,
    ),
    'n64': ArcadeConsoleProfile(
      consoleId: 'n64',
      coreSo: 'libretro_parallel_n64.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'parallel-n64-cpucore': 'dynamic_recompiler',
        'parallel-n64-gfxplugin': 'gln64',
        'parallel-n64-rspplugin': 'hle',
        'parallel-n64-screensize': '640x480',
        'parallel-n64-filtering': 'automatic',
      },
      biosRequired: false,
      romExtensions: ['.z64', '.n64', '.v64', '.zip'],
      maxPlayers: 4,
      needsAnalogSticks: true,
      capacityNote: 'N64: hasta 4 jugadores, ROM ~8–64 MB',
      isHeavy3d: true,
    ),
    'nds': ArcadeConsoleProfile(
      consoleId: 'nds',
      coreSo: 'libretro_melonds.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'melonds_screen_layout': 'Top/Bottom',
        'melonds_touch_mode': 'Touch',
        'melonds_jit_enable': 'enabled',
        'melonds_language': 'Spanish',
        'melonds_boot_directly': 'enabled',
      },
      biosRequired: true,
      biosFiles: ['bios7.bin', 'bios9.bin', 'firmware.bin'],
      biosSubdir: '',
      romExtensions: ['.nds', '.zip'],
      maxPlayers: 1,
      needsAnalogSticks: false,
      capacityNote: 'NDS: 1 jugador táctil, ROM ~16–256 MB',
      isHeavy3d: true,
    ),
    'arcade': ArcadeConsoleProfile(
      consoleId: 'arcade',
      coreSo: 'libretro_fbneo.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'quality',
      },
      coreOptions: {
        'fbneo-cpu-speed-adjust': '100%',
        'fbneo-frameskip-type': 'disabled',
        'fbneo-diagnostic-input': 'None',
        'fbneo-neogeo-mode': 'DIPSWITCH',
        'fbneo-allow-depth-32': 'enabled',
        'fbneo-memcard-mode': 'per-game',
        'fbneo-vertical-mode': 'disabled',
      },
      biosRequired: false,
      romExtensions: ['.zip'],
      maxPlayers: 4,
      needsAnalogSticks: false,
      capacityNote: 'Arcade: hasta 4 jugadores, ROM ~1–80 MB',
    ),
    'snes': ArcadeConsoleProfile(
      consoleId: 'snes',
      coreSo: 'libretro_snes9x.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'quality',
      },
      coreOptions: {
        'snes9x_hires_blend': 'disabled',
        'snes9x_gfx_transp': 'enabled',
        'snes9x_blargg': 'disabled',
        'snes9x_reduce_sprite_flicker': 'disabled',
      },
      biosRequired: false,
      romExtensions: ['.zip', '.sfc', '.smc'],
      maxPlayers: 4,
      needsAnalogSticks: false,
      capacityNote: 'SNES: hasta 4 jugadores, ROM ~0.3–4 MB',
    ),
    'gba': ArcadeConsoleProfile(
      consoleId: 'gba',
      coreSo: 'libretro_mgba.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'quality',
      },
      coreOptions: {
        'mgba_frameskip': '0',
        'mgba_use_bios': 'OFF',
        'mgba_skip_bios': 'ON',
        'mgba_color_correction': 'OFF',
      },
      biosRequired: false,
      romExtensions: ['.zip', '.gba'],
      maxPlayers: 1,
      needsAnalogSticks: false,
      capacityNote: 'GBA: 1 jugador, ROM ~2–16 MB',
    ),
    'nes': ArcadeConsoleProfile(
      consoleId: 'nes',
      coreSo: 'libretro_fceumm.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'quality',
      },
      coreOptions: {
        'fceumm_nospritelimit': 'disabled',
        'fceumm_ntsc_filter': 'disabled',
        'fceumm_overclocking': 'disabled',
        'fceumm_region': 'Auto',
      },
      biosRequired: false,
      romExtensions: ['.zip', '.nes'],
      maxPlayers: 2,
      needsAnalogSticks: false,
      capacityNote: 'NES: hasta 2 jugadores, ROM ~32–512 KB',
    ),
    'md': ArcadeConsoleProfile(
      consoleId: 'md',
      coreSo: 'libretro_genesis_plus_gx.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'quality',
      },
      coreOptions: {
        'genesis_plus_gx_blargg_ntsc_filter': 'disabled',
        'genesis_plus_gx_frameskip': 'disabled',
        'genesis_plus_gx_no_sprite_limit': 'disabled',
        'genesis_plus_gx_region_detect': 'auto',
      },
      biosRequired: false,
      romExtensions: ['.md', '.gen', '.bin', '.zip'],
      maxPlayers: 2,
      needsAnalogSticks: false,
      capacityNote: 'Genesis: hasta 2 jugadores, ROM ~0.5–4 MB',
    ),
    'gbc': ArcadeConsoleProfile(
      consoleId: 'gbc',
      coreSo: 'libretro_gambatte.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'quality',
      },
      coreOptions: {
        'gambatte_gb_colorization': 'auto',
        'gambatte_gbc_color_correction': 'disabled',
        'gambatte_mix_frames': 'disabled',
        'gambatte_gb_bootloader': 'enabled',
      },
      biosRequired: false,
      romExtensions: ['.gbc', '.zip'],
      maxPlayers: 1,
      needsAnalogSticks: false,
      capacityNote: 'GBC: 1 jugador, ROM ~0.5–4 MB',
    ),
    'gb': ArcadeConsoleProfile(
      consoleId: 'gb',
      coreSo: 'libretro_gambatte.so',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'quality',
      },
      coreOptions: {
        'gambatte_gb_colorization': 'auto',
        'gambatte_gbc_color_correction': 'disabled',
        'gambatte_mix_frames': 'disabled',
        'gambatte_gb_bootloader': 'enabled',
      },
      biosRequired: false,
      romExtensions: ['.gb', '.zip'],
      maxPlayers: 1,
      needsAnalogSticks: false,
      capacityNote: 'GB: 1 jugador, ROM ~64 KB–2 MB',
    ),
  };

  /// Plataformas investigadas que NO cuentan con core libretro arm64 estable
  /// compatible con este motor (minSdk 24 + OpenGL ES 3.0 sin Vulkan).
  ///
  /// Las claves y valores de [coreOptions] / [coreOptionsByTier] para `xbox`,
  /// `xbox360` y `wiiu` fueron verificados literalmente contra el ELF
  /// `arm64-v8a` (`retro_core_option_v2_definition`) en `jniLibs/arm64-v8a/`.
  static const Map<String, ArcadeConsoleProfile> unsupported = {
    'xbox': ArcadeConsoleProfile(
      consoleId: 'xbox',
      coreSo: '',
      coreFile: 'libretro_xemu.so',
      minRamGb: 8,
      recommendedRamGb: 8,
      requiresVulkan: true,
      minApi: 29,
      statusBadge: 'Requiere Vulkan',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'xemu_renderer': 'opengl',
        'xemu_cpu_boost': 'enabled',
        'xemu_hard_fpu': 'enabled',
        'xemu_memory': '64',
        'xemu_vp_workers': '2',
        'xemu_audio_thread': 'enabled',
        'xemu_use_dsp': 'enabled',
        'xemu_hrtf': 'disabled',
        'xemu_async_pipelines': 'enabled',
        'xemu_skip_boot_anim': 'enabled',
        'xemu_display_sync': 'disabled',
        'xemu_surface_scale': '1',
        'xemu_anisotropic_filtering': '1',
        'xemu_texture_upscaling': 'nearest',
        'xemu_aspect_ratio': '16:9',
        'xemu_language': 'spanish',
        'xemu_vk_fast_paths': 'auto',
        'xemu_fog_carry': 'auto',
        'xemu_half_pixel_offset': 'disabled',
        'xemu_overscan_crop': 'auto',
      },
      coreOptionsByTier: {
        'performance': {
          'xemu_vp_workers': '1',
          'xemu_surface_scale': '1',
          'xemu_anisotropic_filtering': '1',
          'xemu_texture_upscaling': 'nearest',
          'xemu_hrtf': 'disabled',
          'xemu_use_dsp': 'disabled',
        },
        'auto': {
          'xemu_vp_workers': '2',
          'xemu_surface_scale': '1',
          'xemu_anisotropic_filtering': '2',
          'xemu_texture_upscaling': 'auto',
          'xemu_use_dsp': 'enabled',
        },
      },
      biosRequired: true,
      biosFiles: ['mcpx_1.0.bin', 'Complex_4627.bin', 'xbox_hdd.qcow2'],
      biosSubdir: 'xemu',
      romExtensions: ['.xiso', '.iso', '.7z', '.zip'],
      maxPlayers: 4,
      needsAnalogSticks: true,
      capacityNote:
          'No soportada aún — xemu libretro arm64 (22.0 MB, opengl/vulkan) requiere Android API 29 (app minSdk 24), 8 GB RAM y BIOS/HDD propios — pendiente',
      isHeavy3d: true,
      supported: false,
    ),
    'xbox360': ArcadeConsoleProfile(
      consoleId: 'xbox360',
      coreSo: '',
      coreFile: 'libretro_xenia_edge.so',
      minRamGb: 8,
      recommendedRamGb: 8,
      requiresVulkan: true,
      minApi: 28,
      statusBadge: 'Requiere Vulkan',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'xenia_graphics_api': 'vulkan',
        'xenia_draw_resolution_scale': '1',
        'xenia_draw_resolution_scale_threshold': '0',
        'xenia_async_shader_compilation': 'enabled',
        'xenia_store_shaders': 'enabled',
        'xenia_anisotropic_filtering': '0',
        'xenia_occlusion_query': 'fake',
        'xenia_render_target_path': 'performance',
        'xenia_readback_resolve': 'enabled',
        'xenia_dedicated_xma_thread': 'disabled',
        'xenia_xma_decoder': 'new',
        'xenia_audio_enabled': 'enabled',
        'xenia_audio_channels': 'stereo',
        'xenia_widescreen': 'enabled',
        'xenia_unlock_framerate': 'disabled',
        'xenia_wait_for_frame': 'disabled',
        'xenia_protect_zero': 'enabled',
        'xenia_apply_patches': 'enabled',
        'xenia_user_language': 'Spanish',
        'xenia_user_country': 'Mexico',
        'xenia_gpu_allow_invalid_fetch_constants': 'enabled',
      },
      coreOptionsByTier: {
        'performance': {
          'xenia_draw_resolution_scale': '1',
          'xenia_anisotropic_filtering': '0',
          'xenia_occlusion_query': 'fake',
          'xenia_render_target_path': 'performance',
          'xenia_dedicated_xma_thread': 'disabled',
        },
        'auto': {
          'xenia_draw_resolution_scale': '1',
          'xenia_anisotropic_filtering': '1',
          'xenia_occlusion_query': 'fast',
          'xenia_render_target_path': 'performance',
          'xenia_dedicated_xma_thread': 'enabled',
        },
      },
      biosRequired: false,
      romExtensions: ['.iso', '.xex', '.7z', '.zip'],
      maxPlayers: 4,
      needsAnalogSticks: true,
      capacityNote:
          'Sin core libretro arm64 usable — xenia 404; xenia_edge nightly (32.6 MB) requiere API 28 (minSdk 24), 8 GB RAM y solo Vulkan (0 refs GLES) — pendiente',
      isHeavy3d: true,
      supported: false,
    ),
    'xbox_one': ArcadeConsoleProfile(
      consoleId: 'xbox_one',
      coreSo: '',
      coreFile: '',
      minRamGb: 12,
      recommendedRamGb: 12,
      requiresVulkan: true,
      minApi: 29,
      statusBadge: 'Sin core estable',
      perfTierByDeviceTier: {'low': 'performance', 'mid': 'performance', 'high': 'performance'},
      coreOptions: {},
      biosRequired: false,
      romExtensions: [],
      maxPlayers: 4,
      needsAnalogSticks: true,
      capacityNote:
          'Sin core libretro arm64 ni emulador móvil real (xenia_one/xbone/xwine1 HTTP 404, 12 GB RAM estimados) — pendiente',
      isHeavy3d: true,
      supported: false,
    ),
    'wiiu': ArcadeConsoleProfile(
      consoleId: 'wiiu',
      coreSo: '',
      coreFile: 'libretro_cemu.so',
      minRamGb: 8,
      recommendedRamGb: 8,
      requiresVulkan: true,
      minApi: 28,
      statusBadge: 'Requiere Vulkan',
      perfTierByDeviceTier: {
        'low': 'performance',
        'mid': 'performance',
        'high': 'auto',
      },
      coreOptions: {
        'cemu_cpu_mode': 'multicore_recompiler',
        'cemu_thread_quantum': '45000',
        'cemu_internal_resolution': '0.75x',
        'cemu_accurate_shader_mul': 'disabled',
        'cemu_async_shader_compile': 'enabled',
        'cemu_precompiled_shaders': 'enabled',
        'cemu_gx2drawdone_sync': 'disabled',
        'cemu_render_ahead': 'disabled',
        'cemu_bc1_16bit': 'enabled',
        'cemu_vk_accurate_barriers': 'disabled',
        'cemu_audio_thread': 'enabled',
        'cemu_audio_channels': 'stereo',
        'cemu_console_language': 'Spanish',
        'cemu_gamepad_motion': 'disabled',
        'cemu_number_of_screen_layouts': '2',
        'cemu_screen_layout1': 'Default Screen',
      },
      coreOptionsByTier: {
        'performance': {
          'cemu_internal_resolution': '0.5x',
          'cemu_thread_quantum': '45000',
          'cemu_accurate_shader_mul': 'disabled',
          'cemu_gx2drawdone_sync': 'disabled',
          'cemu_bc1_16bit': 'enabled',
          'cemu_vk_accurate_barriers': 'disabled',
        },
        'auto': {
          'cemu_internal_resolution': 'native',
          'cemu_thread_quantum': '60000',
          'cemu_accurate_shader_mul': 'auto',
          'cemu_gx2drawdone_sync': 'disabled',
          'cemu_bc1_16bit': 'disabled',
          'cemu_vk_accurate_barriers': 'disabled',
        },
      },
      biosRequired: true,
      biosFiles: ['keys.txt', 'seeprom.bin', 'otp.bin'],
      biosSubdir: 'cemu',
      romExtensions: ['.wua', '.wud', '.wux', '.zip', '.7z'],
      maxPlayers: 4,
      needsAnalogSticks: true,
      capacityNote:
          'Sin soporte aún — cemu libretro arm64 (22.9 MB) requiere API 28 (minSdk 24), 8 GB RAM, keys.txt/seeprom.bin/otp.bin y Vulkan (motor solo GLES 3.0) — pendiente',
      isHeavy3d: true,
      supported: false,
    ),
    'switch': ArcadeConsoleProfile(
      consoleId: 'switch',
      coreSo: '',
      coreFile: '',
      minRamGb: 8,
      recommendedRamGb: 8,
      requiresVulkan: true,
      minApi: 29,
      statusBadge: 'Sin core estable',
      perfTierByDeviceTier: {'low': 'performance', 'mid': 'performance', 'high': 'performance'},
      coreOptions: {},
      biosRequired: true,
      biosFiles: ['prod.keys'],
      romExtensions: ['.nsp', '.xci'],
      maxPlayers: 4,
      needsAnalogSticks: true,
      capacityNote:
          'Sin core libretro arm64 (yuzu/ryujinx/eden/skyline/sudachi/citron/suyu/torzu HTTP 404) ni repo libretro-thumbnails (404), 8 GB RAM estimados — pendiente',
      isHeavy3d: true,
      supported: false,
    ),
  };

  static ArcadeConsoleProfile byId(String consoleId) {
    final key = consoleId.toLowerCase().trim();
    return all[key] ?? all['snes']!;
  }

  /// Busca el perfil tanto en consolas retro soportadas como en consolas pesadas `unsupported`.
  static ArcadeConsoleProfile? findAny(String consoleId) {
    final key = consoleId.toLowerCase().trim();
    return all[key] ?? unsupported[key];
  }

  static String perfTierForConsole(String consoleId, ArcadeDeviceTier device) =>
      byId(consoleId).perfTierForDevice(device);
}
