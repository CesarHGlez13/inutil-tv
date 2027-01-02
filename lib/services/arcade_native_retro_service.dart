import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'arcade_console_profiles.dart';

/// Metadatos de arranque de una sesión nativa Libretro C++ (Android NDK).
@immutable
class ArcadeNativeSessionInfo {
  final int textureId;
  final int width;
  final int height;
  final String coreFile;
  final bool rollbackReady;

  const ArcadeNativeSessionInfo({
    required this.textureId,
    required this.width,
    required this.height,
    required this.coreFile,
    required this.rollbackReady,
  });

  double get aspectRatio =>
      (width > 0 && height > 0) ? (width / height).clamp(0.5, 2.0) : (4.0 / 3.0);
}

/// Telemetría en tiempo real del núcleo nativo C++ + Motor GGPO Rollback.
@immutable
class ArcadeNativeMetrics {
  final int fps;
  final int width;
  final int height;
  final bool rollbackActive;
  final int currentFrame;
  final int confirmedFrame;
  final int frameAdvantage;
  final int pingMs;
  final int jitterMs;
  final int inputDelay;
  final int rollbackCount;
  final int maxRollbackDepth;
  final int desyncCount;
  final bool udpDirect;
  final bool needsResync;
  final bool peerStalled;
  final bool surfaceLost;

  const ArcadeNativeMetrics({
    this.fps = 60,
    this.width = 256,
    this.height = 224,
    this.rollbackActive = false,
    this.currentFrame = 0,
    this.confirmedFrame = 0,
    this.frameAdvantage = 0,
    this.pingMs = 0,
    this.jitterMs = 0,
    this.inputDelay = 1,
    this.rollbackCount = 0,
    this.maxRollbackDepth = 0,
    this.desyncCount = 0,
    this.udpDirect = false,
    this.needsResync = false,
    this.peerStalled = false,
    this.surfaceLost = false,
  });

  factory ArcadeNativeMetrics.fromMap(Map<Object?, Object?> map) {
    return ArcadeNativeMetrics(
      fps: (map['fps'] as num?)?.toInt() ?? 0,
      width: (map['width'] as num?)?.toInt() ?? 256,
      height: (map['height'] as num?)?.toInt() ?? 224,
      rollbackActive: map['rollbackActive'] == true,
      currentFrame: (map['currentFrame'] as num?)?.toInt() ?? 0,
      confirmedFrame: (map['confirmedFrame'] as num?)?.toInt() ?? 0,
      frameAdvantage: (map['frameAdvantage'] as num?)?.toInt() ?? 0,
      pingMs: (map['pingMs'] as num?)?.toInt() ?? 0,
      jitterMs: (map['jitterMs'] as num?)?.toInt() ?? 0,
      inputDelay: (map['inputDelay'] as num?)?.toInt() ?? 1,
      rollbackCount: (map['rollbackCount'] as num?)?.toInt() ?? 0,
      maxRollbackDepth: (map['maxRollbackDepth'] as num?)?.toInt() ?? 0,
      desyncCount: (map['desyncCount'] as num?)?.toInt() ?? 0,
      udpDirect: map['udpDirect'] == true,
      needsResync: map['needsResync'] == true,
      peerStalled: map['peerStalled'] == true,
      surfaceLost: map['surfaceLost'] == true,
    );
  }
}

/// Clasificación de hardware móvil devuelta por Kotlin (`ActivityManager`,
/// `BatteryManager`, `PowerManager` y `GL_RENDERER`).
@immutable
class ArcadeDeviceTier {
  final String tier; // 'high' | 'mid' | 'low'
  final int totalRamMb;
  final int cpuCores;
  final String glRenderer;
  final int batteryPct;
  final int thermalStatus;
  final bool isThermalThrottled;
  final String recommendedPerfMode; // 'quality' | 'auto' | 'performance'
  final String ps2RecommendedPerfMode; // 'auto' | 'performance'

  const ArcadeDeviceTier({
    this.tier = 'mid',
    this.totalRamMb = 0,
    this.cpuCores = 4,
    this.glRenderer = '',
    this.batteryPct = -1,
    this.thermalStatus = 0,
    this.isThermalThrottled = false,
    this.recommendedPerfMode = 'auto',
    this.ps2RecommendedPerfMode = 'performance',
  });

  bool get isBatteryLow => batteryPct > 0 && batteryPct < 20;
  bool get shouldForcePerformance => isBatteryLow || isThermalThrottled;

  /// Delega la selección inicial al perfil automático por consola:
  /// nunca asigna `quality` a `ps2`, `psp`, `n64`, `nds` ni `ps1`.
  String recommendedPerfModeForConsole(String consoleId) {
    return ArcadeConsoleProfiles.perfTierForConsole(consoleId, this);
  }

  factory ArcadeDeviceTier.fromMap(Map<Object?, Object?> map) {
    final totalRamMb = (map['totalRamMb'] as num?)?.toInt() ?? 0;
    final cpuCores = (map['cpuCores'] as num?)?.toInt() ?? 4;
    final glRenderer = (map['glRenderer'] ?? '').toString();
    final batteryPct = (map['batteryPct'] as num?)?.toInt() ?? -1;
    final thermalStatus = (map['thermalStatus'] as num?)?.toInt() ?? 0;
    final isThermalThrottled =
        map['isThermalThrottled'] == true || thermalStatus >= 3;
    final tier = (map['tier'] ?? 'mid').toString();
    final rawRecommended = (map['recommendedPerfMode'] ?? 'auto').toString();
    final forcePerf = (batteryPct > 0 && batteryPct < 20) || isThermalThrottled;
    final rawPs2Rec = (map['ps2RecommendedPerfMode'] ??
            (tier == 'high' ? 'auto' : 'performance'))
        .toString();
    return ArcadeDeviceTier(
      tier: tier,
      totalRamMb: totalRamMb,
      cpuCores: cpuCores,
      glRenderer: glRenderer,
      batteryPct: batteryPct,
      thermalStatus: thermalStatus,
      isThermalThrottled: isThermalThrottled,
      recommendedPerfMode: forcePerf ? 'performance' : rawRecommended,
      ps2RecommendedPerfMode:
          (forcePerf || tier != 'high') ? 'performance' : rawPs2Rec,
    );
  }
}

/// Gobernador dinámico de FPS para emulación pesada (PS2):
/// - Muestrea cada 2 s.
/// - Si FPS < 28 de forma sostenida (~3-4 s), baja resolución/tier
///   (`quality` -> `auto` -> `performance` -> `ultra_low`).
/// - Si FPS > 55 durante 10 s (5 muestras de 2 s), sube tier (máximo `quality`).
/// - Nunca sube por encima de `performance` si batería < 20% o hay throttling térmico.
class ArcadeFpsGovernor {
  static const List<String> orderedTiers = [
    'ultra_low',
    'performance',
    'auto',
    'quality',
  ];

  String _currentTier;
  int _lowSamples = 0;
  int _highSamples = 0;
  bool forcePerformance;
  final int lowSamplesRequired;
  final int lowFpsThreshold;

  ArcadeFpsGovernor({
    String initialTier = 'auto',
    this.forcePerformance = false,
    this.lowSamplesRequired = 2,
    this.lowFpsThreshold = 28,
  }) : _currentTier =
            orderedTiers.contains(initialTier) ? initialTier : 'auto';

  String get currentTier => _currentTier;

  void reset(String tier) {
    _currentTier = orderedTiers.contains(tier) ? tier : 'auto';
    _lowSamples = 0;
    _highSamples = 0;
  }

  /// Devuelve el nuevo tier si debe cambiar en vivo, o `null` si se mantiene.
  String? recordSample(int fps) {
    if (fps <= 0) return null;
    if (forcePerformance &&
        orderedTiers.indexOf(_currentTier) >
            orderedTiers.indexOf('performance')) {
      _currentTier = 'performance';
      _lowSamples = 0;
      _highSamples = 0;
      return _currentTier;
    }

    if (fps < lowFpsThreshold) {
      _lowSamples++;
      _highSamples = 0;
      if (_lowSamples >= lowSamplesRequired) {
        _lowSamples = 0;
        final idx = orderedTiers.indexOf(_currentTier);
        if (idx > 0) {
          _currentTier = orderedTiers[idx - 1];
          return _currentTier;
        }
      }
      return null;
    }

    if (fps > 55 && !forcePerformance) {
      _highSamples++;
      _lowSamples = 0;
      if (_highSamples >= 5) {
        _highSamples = 0;
        final idx = orderedTiers.indexOf(_currentTier);
        final maxIdx = orderedTiers.indexOf('quality');
        if (idx < maxIdx) {
          _currentTier = orderedTiers[idx + 1];
          return _currentTier;
        }
      }
      return null;
    }

    _lowSamples = 0;
    _highSamples = 0;
    return null;
  }
}

/// Puente Dart <-> C++17 Android NDK (`libinutix_retro.so`) para emulación nativa
/// Libretro a 60 FPS bloqueados + Motor GGPO Rollback Netcode (Liga 2).
class ArcadeNativeRetroService {
  static const MethodChannel _ch = MethodChannel('inutix_arcade/native_retro');
  static const EventChannel _packetCh =
      EventChannel('inutix_arcade/native_retro_packets');

  /// Flujo en tiempo real (<0.5 ms) de paquetes GGPO salientes desde C++ JNI
  /// sin espera de polling de 16 ms.
  Stream<Uint8List> get outboundRollbackPackets {
    if (!_isAndroid) return const Stream<Uint8List>.empty();
    return _packetCh
        .receiveBroadcastStream()
        .where((e) => e is Uint8List && e.isNotEmpty)
        .cast<Uint8List>();
  }

  /// Las 21 consolas soportadas de forma 100% nativa en Android arm64-v8a
  /// (OpenGL ES 3.0 + Vulkan HW Render + Motor Switch Vulkan + Google Oboe + Rollback).
  static const Set<String> nativeConsoleIds = {
    'wii',
    'gc',
    '3ds',
    'dc',
    'saturn',
    'xbox',
    'xbox360',
    'wiiu',
    'switch',
    'psp',
    'ps2',
    'arcade',
    'ps1',
    'n64',
    'snes',
    'nds',
    'gba',
    'md',
    'nes',
    'gbc',
    'gb',
  };

  /// Mapa único consola -> biblioteca compartida nativa esperada en `jniLibs`.
  static const Map<String, String> consoleCoreFiles = {
    'wii': 'libretro_dolphin.so',
    'gc': 'libretro_dolphin.so',
    '3ds': 'libretro_citra.so',
    'dc': 'libretro_flycast.so',
    'saturn': 'libretro_yabasanshiro.so',
    'xbox': 'libhakuxcore.so',
    'xbox360': 'libe.so',
    'wiiu': 'libretro_cemu.so',
    'switch': 'libyuzu-android.so',
    'snes': 'libretro_snes9x.so',
    'nes': 'libretro_fceumm.so',
    'md': 'libretro_genesis_plus_gx.so',
    'gba': 'libretro_mgba.so',
    'gbc': 'libretro_gambatte.so',
    'gb': 'libretro_gambatte.so',
    'ps1': 'libretro_pcsx_rearmed.so',
    'ps2': 'libretro_pcsx2.so',
    'arcade': 'libretro_fbneo.so',
    'nds': 'libretro_melonds.so',
    'n64': 'libretro_parallel_n64.so',
    'psp': 'libretro_ppsspp.so',
  };

  /// Tabla de referencia de perfiles de rendimiento PS2 (PCEE2 Libretro arm64-v8a).
  /// `vulkan` y `parallel-gs` (GSDeviceVK) requieren presentación Vulkan no implementada
  /// en el motor nativo actual (solo HW Render GLES); `software` es el único renderer funcional.
  static const Map<String, Map<String, String>> ps2PerfTierConfig = {
    'ultra_low': {
      'pcsx2_renderer': 'software',
      'pcsx2_cpu_recompiler': 'enabled',
      'pcsx2_rec_ee': 'enabled',
      'pcsx2_rec_iop': 'enabled',
      'pcsx2_rec_vu0': 'enabled',
      'pcsx2_rec_vu1': 'enabled',
      'pcsx2_mtvu': 'enabled',
      'pcsx2_instant_vu1': 'enabled',
      'pcsx2_frame_limiter': 'frontend',
      'pcsx2_upscale_multiplier': '1',
      'pcsx2_ee_cycle_rate': '-2',
      'pcsx2_ee_cycle_skip': '2',
      'pcsx2_frame_handover': 'previous',
      'pcsx2_skip_duplicate_frames': 'enabled',
      'pcsx2_hw_download_mode': 'disabled',
      'pcsx2_blending_accuracy': 'minimum',
      'pcsx2_texture_filtering': 'nearest',
      'pcsx2_trilinear_filtering': 'off',
      'pcsx2_anisotropic_filtering': '0',
      'pcsx2_mipmapping': 'disabled',
      'pcsx2_deinterlace_mode': '1',
      'pcsx2_audio_buffer_ms': '200',
      'pcsx2_cheats': 'enabled',
      'pcsx2_memcard_slot1_enable': 'enabled',
    },
    'performance': {
      'pcsx2_renderer': 'software',
      'pcsx2_cpu_recompiler': 'enabled',
      'pcsx2_rec_ee': 'enabled',
      'pcsx2_rec_iop': 'enabled',
      'pcsx2_rec_vu0': 'enabled',
      'pcsx2_rec_vu1': 'enabled',
      'pcsx2_mtvu': 'enabled',
      'pcsx2_instant_vu1': 'enabled',
      'pcsx2_frame_limiter': 'frontend',
      'pcsx2_upscale_multiplier': '1',
      'pcsx2_ee_cycle_rate': '-1',
      'pcsx2_ee_cycle_skip': '2',
      'pcsx2_frame_handover': 'previous',
      'pcsx2_skip_duplicate_frames': 'enabled',
      'pcsx2_hw_download_mode': 'disabled',
      'pcsx2_blending_accuracy': 'minimum',
      'pcsx2_texture_filtering': 'nearest',
      'pcsx2_trilinear_filtering': 'off',
      'pcsx2_anisotropic_filtering': '0',
      'pcsx2_mipmapping': 'disabled',
      'pcsx2_deinterlace_mode': '1',
      'pcsx2_audio_buffer_ms': '150',
      'pcsx2_cheats': 'enabled',
      'pcsx2_memcard_slot1_enable': 'enabled',
    },
    'auto': {
      'pcsx2_renderer': 'software',
      'pcsx2_cpu_recompiler': 'enabled',
      'pcsx2_rec_ee': 'enabled',
      'pcsx2_rec_iop': 'enabled',
      'pcsx2_rec_vu0': 'enabled',
      'pcsx2_rec_vu1': 'enabled',
      'pcsx2_mtvu': 'enabled',
      'pcsx2_instant_vu1': 'enabled',
      'pcsx2_frame_limiter': 'frontend',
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
      'pcsx2_cheats': 'enabled',
      'pcsx2_memcard_slot1_enable': 'enabled',
    },
    'quality': {
      'pcsx2_renderer': 'software',
      'pcsx2_cpu_recompiler': 'enabled',
      'pcsx2_rec_ee': 'enabled',
      'pcsx2_rec_iop': 'enabled',
      'pcsx2_rec_vu0': 'enabled',
      'pcsx2_rec_vu1': 'enabled',
      'pcsx2_mtvu': 'enabled',
      'pcsx2_instant_vu1': 'enabled',
      'pcsx2_frame_limiter': 'frontend',
      'pcsx2_upscale_multiplier': '1',
      'pcsx2_ee_cycle_rate': '0',
      'pcsx2_ee_cycle_skip': '0',
      'pcsx2_frame_handover': 'previous',
      'pcsx2_skip_duplicate_frames': 'enabled',
      'pcsx2_hw_download_mode': 'unsynchronized',
      'pcsx2_blending_accuracy': 'basic',
      'pcsx2_texture_filtering': 'bilinear_forced',
      'pcsx2_trilinear_filtering': 'ps2',
      'pcsx2_anisotropic_filtering': '2',
      'pcsx2_mipmapping': 'enabled',
      'pcsx2_deinterlace_mode': '0',
      'pcsx2_audio_buffer_ms': '100',
      'pcsx2_cheats': 'enabled',
      'pcsx2_memcard_slot1_enable': 'enabled',
    },
  };

  final List<int> _slotMasks = [0, 0, 0, 0];
  final List<List<int>> _slotAxes = List.generate(4, (_) => [0, 0, 0, 0]);
  final List<List<int>> _slotRawAxes = List.generate(4, (_) => [0, 0, 0, 0, 0, 0, 0, 0]);
  String _activeConsoleId = 'snes';
  bool _rollbackActive = false;

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<bool> isCoreSupported(String consoleId) async {
    if (!_isAndroid) return false;
    if (!nativeConsoleIds.contains(consoleId.toLowerCase())) return false;
    try {
      return (await _ch.invokeMethod<bool>('isCoreSupported', {
            'consoleId': consoleId.toLowerCase(),
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Verifica en runtime si el archivo `.so` de una consola existe en `nativeLibraryDir`
  /// (incluye cores pesados opcionales: `xbox`, `xbox360`, `wiiu`).
  static Future<bool> getCoreExists(String consoleId) async {
    if (!_isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('getCoreExists', {
            'consoleId': consoleId.toLowerCase().trim(),
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Obtiene `{isTv, totalRamGb, supportsVulkan, apiLevel}` desde `InutixRetroPlugin`.
  static Future<Map<Object?, Object?>?> getDeviceKindRaw() async {
    if (!_isAndroid) return null;
    try {
      return await _ch.invokeMethod<Map<Object?, Object?>>('getDeviceKind');
    } catch (_) {
      return null;
    }
  }

  String? lastStartErrorCode;
  String? lastStartErrorMessage;

  Future<ArcadeNativeSessionInfo?> startSession({
    required String consoleId,
    required String romPath,
    required String sramPath,
    String perfMode = 'auto',
  }) async {
    if (!_isAndroid) return null;
    for (var i = 0; i < 4; i++) {
      _slotMasks[i] = 0;
    }
    _rollbackActive = false;
    lastStartErrorCode = null;
    lastStartErrorMessage = null;
    try {
      _activeConsoleId = consoleId.toLowerCase();
      final res = await _ch.invokeMethod<Map<Object?, Object?>>('startSession', {
        'consoleId': consoleId.toLowerCase(),
        'romPath': romPath,
        'sramPath': sramPath,
        'perfMode': perfMode,
      });
      if (res == null) return null;
      final texId = (res['textureId'] as num?)?.toInt();
      if (texId == null || texId < 0) return null;
      return ArcadeNativeSessionInfo(
        textureId: texId,
        width: (res['width'] as num?)?.toInt() ?? 256,
        height: (res['height'] as num?)?.toInt() ?? 224,
        coreFile: (res['coreFile'] ?? '').toString(),
        rollbackReady: res['rollbackReady'] == true,
      );
    } on PlatformException catch (e) {
      lastStartErrorCode = e.code;
      lastStartErrorMessage = e.message;
      debugPrint('[NativeRetro] startSession error (${e.code}): ${e.message}');
      return null;
    } catch (e) {
      lastStartErrorCode = 'start_failed';
      lastStartErrorMessage = '$e';
      debugPrint('[NativeRetro] startSession fallback: $e');
      return null;
    }
  }

  /// Convierte un lote de entradas de `ArcadeTouchGamepad` en máscara digital de
  /// 16 bits + ejes analógicos reales (`-32767..32767` para PSP/N64/PS1) y los
  /// envía por JNI solo si cambiaron.
  void applyInputBatch(int slot, List<List<int>> batch) {
    if (!_isAndroid || slot < 0 || slot >= 4 || batch.isEmpty) return;
    var mask = _slotMasks[slot];
    var analogDirty = false;
    final raw = _slotRawAxes[slot];
    for (final pair in batch) {
      if (pair.length < 2) continue;
      final idx = pair[0];
      final val = pair[1];
      if (idx >= 0 && idx < 16) {
        if (val != 0) {
          mask |= (1 << idx);
        } else {
          mask &= ~(1 << idx);
        }
      } else if (idx >= 16 && idx <= 23) {
        final ai = idx - 16;
        if (raw[ai] != val) {
          raw[ai] = val;
          analogDirty = true;
        }
        // Solo reflejar stick izquierdo en D-Pad para consolas 2D o durante multijugador
        // GGPO rollback (que sincroniza máscara digital en PS1/N64/PSP sin desync).
        final is3dAnalogConsole = _activeConsoleId == 'n64' ||
            _activeConsoleId == 'ps1' ||
            _activeConsoleId == 'psp' ||
            _activeConsoleId == 'ps2' ||
            _activeConsoleId == 'wii' ||
            _activeConsoleId == 'gc' ||
            _activeConsoleId == 'dc' ||
            _activeConsoleId == '3ds' ||
            _activeConsoleId == 'xbox' ||
            _activeConsoleId == 'xbox360' ||
            _activeConsoleId == 'wiiu' ||
            _activeConsoleId == 'switch';
        if (!is3dAnalogConsole || _rollbackActive) {
          if (idx == 16) {
            mask = val >= 10000 ? (mask | (1 << 7)) : (mask & ~(1 << 7));
          } else if (idx == 17) {
            mask = val >= 10000 ? (mask | (1 << 6)) : (mask & ~(1 << 6));
          } else if (idx == 18) {
            mask = val >= 10000 ? (mask | (1 << 5)) : (mask & ~(1 << 5));
          } else if (idx == 19) {
            mask = val >= 10000 ? (mask | (1 << 4)) : (mask & ~(1 << 4));
          }
        }
      }
    }
    if (mask != _slotMasks[slot]) {
      _slotMasks[slot] = mask;
      unawaited(_ch.invokeMethod<bool>('setInputMask', {
        'slot': slot,
        'mask': mask,
      }));
    }
    if (analogDirty) {
      final axes = computeAnalogAxes(raw);
      final prev = _slotAxes[slot];
      if (prev[0] != axes.lx ||
          prev[1] != axes.ly ||
          prev[2] != axes.rx ||
          prev[3] != axes.ry) {
        prev[0] = axes.lx;
        prev[1] = axes.ly;
        prev[2] = axes.rx;
        prev[3] = axes.ry;
        setAnalog(
          slot: slot,
          lx: axes.lx,
          ly: axes.ly,
          rx: axes.rx,
          ry: axes.ry,
        );
      }
    }
  }

  /// Convierte el arreglo `[16:+LX, 17:-LX, 18:+LY, 19:-LY, 20:+RX, 21:-RX, 22:+RY, 23:-RY]`
  /// al contrato Libretro (`Y arriba = -32767`, `Y abajo = +32767`, `X izq = -32767`, `X der = +32767`).
  static ({int lx, int ly, int rx, int ry}) computeAnalogAxes(List<int> raw) {
    final lx = (raw[0] - raw[1]).clamp(-32767, 32767);
    final ly = (raw[2] - raw[3]).clamp(-32767, 32767);
    final rx = (raw[4] - raw[5]).clamp(-32767, 32767);
    final ry = (raw[6] - raw[7]).clamp(-32767, 32767);
    return (lx: lx, ly: ly, rx: rx, ry: ry);
  }

  /// Inyecta directamente una máscara de botones Libretro (0..15) en el puerto indicado
  /// (usado por el inyector cuadro a cuadro de trucos GTA San Andreas PS2).
  Future<void> setDirectInputMask(int slot, int mask) async {
    if (!_isAndroid || slot < 0 || slot > 3) return;
    _slotMasks[slot] = mask;
    try {
      await _ch.invokeMethod<bool>('setInputMask', {
        'slot': slot,
        'mask': mask,
      });
    } catch (_) {}
  }

  /// Envía ejes analógicos explícitos al motor C++ (`RETRO_DEVICE_ANALOG`).
  void setAnalog({
    required int slot,
    required int lx,
    required int ly,
    required int rx,
    required int ry,
  }) {
    if (!_isAndroid || slot < 0 || slot >= 4) return;
    final clx = lx.clamp(-32767, 32767);
    final cly = ly.clamp(-32767, 32767);
    final crx = rx.clamp(-32767, 32767);
    final cry = ry.clamp(-32767, 32767);
    _slotAxes[slot][0] = clx;
    _slotAxes[slot][1] = cly;
    _slotAxes[slot][2] = crx;
    _slotAxes[slot][3] = cry;
    unawaited(_ch.invokeMethod<bool>('setAnalog', {
      'slot': slot,
      'lx': clx,
      'ly': cly,
      'rx': crx,
      'ry': cry,
    }));
  }

  /// Actualiza únicamente el stick derecho (`analogRX/RY`) preservando el izquierdo (`lx/ly`).
  void setRightAnalog({
    required int slot,
    required int rx,
    required int ry,
  }) {
    if (!_isAndroid || slot < 0 || slot >= 4) return;
    final prev = _slotAxes[slot];
    setAnalog(slot: slot, lx: prev[0], ly: prev[1], rx: rx, ry: ry);
  }

  /// Consulta cuántos mandos físicos Bluetooth/USB (`SOURCE_GAMEPAD`/`SOURCE_JOYSTICK`) hay conectados.
  Future<int> getConnectedGamepadCount() async {
    if (!_isAndroid) return 0;
    try {
      return (await _ch.invokeMethod<int>('getConnectedGamepads')) ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Configura el tipo de mando Libretro en un puerto (ej. `5 = RETRO_DEVICE_ANALOG` en PS2).
  Future<void> setControllerPortDevice(int port, int device) async {
    if (!_isAndroid || port < 0 || port >= 4) return;
    try {
      await _ch.invokeMethod<bool>('setControllerPortDevice', {
        'port': port,
        'device': device,
      });
    } catch (_) {}
  }

  /// Indica si el core activo exporta `retro_cheat_set` para trucos de memoria en vivo.
  Future<bool> supportsCheats() async {
    if (!_isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('supportsCheats')) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Limpia todos los trucos de memoria cargados en el core Libretro activo.
  Future<bool> resetCheats() async {
    if (!_isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('resetCheats')) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Activa o desactiva un truco de memoria (`GameShark` / `Action Replay` / `Game Genie` / `Raw`)
  /// en el índice indicado del core Libretro activo.
  Future<bool> setCheat({
    required int index,
    required bool enabled,
    required String code,
  }) async {
    if (!_isAndroid || index < 0) return false;
    try {
      return (await _ch.invokeMethod<bool>('setCheat', {
            'index': index,
            'enabled': enabled,
            'code': code,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Envía toque directo sobre la pantalla del emulador (ideal para Nintendo DS).
  /// `normX`, `normY` en rango `0.0..1.0`.
  void setPointer(double normX, double normY, {required bool pressed}) {
    if (!_isAndroid) return;
    final px = ((normX.clamp(0.0, 1.0) * 2.0 - 1.0) * 32767).round();
    final py = ((normY.clamp(0.0, 1.0) * 2.0 - 1.0) * 32767).round();
    unawaited(_ch.invokeMethod<bool>('setPointer', {
      'x': px,
      'y': py,
      'pressed': pressed,
    }));
  }

  /// Activa o desactiva el filtro visual Retro CRT en GPU (shader OpenGL ES).
  Future<void> setCrtFilter(bool enabled) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setCrtFilter', {'enabled': enabled});
    } catch (_) {}
  }

  void releaseSlot(int slot) {
    if (!_isAndroid || slot < 0 || slot >= 4) return;
    _slotMasks[slot] = 0;
    for (var i = 0; i < 4; i++) {
      _slotAxes[slot][i] = 0;
    }
    for (var i = 0; i < 8; i++) {
      _slotRawAxes[slot][i] = 0;
    }
    unawaited(_ch.invokeMethod<bool>('setInputMask', {'slot': slot, 'mask': 0}));
    unawaited(_ch.invokeMethod<bool>('setAnalog', {
      'slot': slot,
      'lx': 0,
      'ly': 0,
      'rx': 0,
      'ry': 0,
    }));
  }

  Future<void> setPaused(bool paused) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setPaused', {'paused': paused});
    } catch (_) {}
  }

  Future<void> setMuted(bool muted) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setMuted', {'muted': muted});
    } catch (_) {}
  }

  Future<void> reset() async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('reset');
    } catch (_) {}
  }

  Future<bool> saveState(String path) async {
    if (!_isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('saveState', {'path': path})) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> loadState(String path) async {
    if (!_isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('loadState', {'path': path})) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<Uint8List?> captureCompressedState() async {
    if (!_isAndroid) return null;
    try {
      return await _ch.invokeMethod<Uint8List>('captureCompressedState');
    } catch (_) {
      return null;
    }
  }

  Future<bool> applyCompressedState(Uint8List data, int syncFrame) async {
    if (!_isAndroid) return false;
    try {
      return (await _ch.invokeMethod<bool>('applyCompressedState', {
            'data': data,
            'syncFrame': syncFrame,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<int> startRollback({
    required int localSlot,
    int playerCount = 2,
    int inputDelay = -1,
    int maxRollback = 14,
    int initialFrame = 0,
    int udpLocalPort = 0,
    String? peerHost,
    int peerPort = 0,
  }) async {
    if (!_isAndroid) return 0;
    try {
      _rollbackActive = true;
      return (await _ch.invokeMethod<int>('startRollback', {
            'localSlot': localSlot,
            'playerCount': playerCount,
            'inputDelay': inputDelay,
            'maxRollback': maxRollback,
            'initialFrame': initialFrame,
            'udpLocalPort': udpLocalPort,
            'peerHost': peerHost,
            'peerPort': peerPort,
          })) ??
          0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> stopRollback() async {
    _rollbackActive = false;
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('stopRollback');
    } catch (_) {}
  }

  /// Actualiza en vivo el conteo de jugadores (2–4) cuando entra J3/J4 a una sala activa.
  Future<void> setRollbackPlayerCount(int playerCount) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setRollbackPlayerCount', {
        'playerCount': playerCount.clamp(2, 4),
      });
    } catch (_) {}
  }

  /// Si `delayFrames < 0` activa el modo adaptativo automático para datos móviles.
  Future<void> setRollbackDelay(int delayFrames) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setRollbackDelay', {
        'delayFrames': delayFrames < 0 ? -1 : delayFrames.clamp(0, 6),
      });
    } catch (_) {}
  }

  Future<void> notifyPeerSilent(int slot) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('notifyPeerSilent', {'slot': slot});
    } catch (_) {}
  }

  Future<void> requestResync() async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('requestResync');
    } catch (_) {}
  }

  /// Configura los endpoints UDP público (STUN) y local (LAN) del rival para
  /// NAT hole-punching P2P directo sin TCP head-of-line blocking en 4G/5G.
  Future<void> setUdpPeers({
    String pubHost = '',
    int pubPort = 0,
    String localHost = '',
    int localPort = 0,
  }) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setUdpPeers', {
        'pubHost': pubHost,
        'pubPort': pubPort,
        'localHost': localHost,
        'localPort': localPort,
      });
    } catch (_) {}
  }

  /// Devuelve `"ip:puerto"` público descubierto vía STUN RFC 5389 sobre `udpFd_`.
  Future<String> getPublicUdpEndpoint() async {
    if (!_isAndroid) return '';
    try {
      return (await _ch.invokeMethod<String>('getPublicUdpEndpoint')) ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Configura el Direct UDP Relay del servidor (`huawei-edge:41237`) para
  /// evadir Cloudflare Tunnel y TCP HOL blocking con 0 cuota de Cloudflare.
  Future<void> setUdpRelay({
    required String host,
    required int port,
    required int token,
  }) async {
    if (!_isAndroid || host.isEmpty || port <= 0 || token == 0) return;
    try {
      await _ch.invokeMethod<bool>('setUdpRelay', {
        'host': host,
        'port': port,
        'token': token,
      });
    } catch (_) {}
  }

  /// Recrea el `SurfaceTexture` y lo reenlaza al hilo GL sin reiniciar el juego.
  Future<int?> rebindSurface() async {
    if (!_isAndroid) return null;
    try {
      return await _ch.invokeMethod<int>('rebindSurface');
    } catch (_) {
      return null;
    }
  }

  /// Configura el puente nativo de mandos físicos Bluetooth/USB y control TV.
  Future<void> setGamepadConfig({
    bool? swapAB,
    double? deadzone,
    bool? captureInput,
  }) async {
    if (!_isAndroid) return;
    final args = <String, dynamic>{};
    if (swapAB != null) args['swapAB'] = swapAB;
    if (deadzone != null) args['deadzone'] = deadzone;
    if (captureInput != null) args['captureInput'] = captureInput;
    if (args.isEmpty) return;
    try {
      await _ch.invokeMethod<bool>('setGamepadConfig', args);
    } catch (_) {}
  }

  /// Configura el multiplicador de velocidad rápida (`1.5×`, `2.0×`, `3.0×`).
  Future<void> setFastForwardSpeed(double multiplier) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setFastForwardSpeed', {
        'multiplier': multiplier.clamp(1.25, 3.5),
      });
    } catch (_) {}
  }

  /// Ajusta en caliente el tier de rendimiento nativo (`ultra_low`, `performance`,
  /// `auto`, `quality`) sin reiniciar la sesión.
  Future<void> setPerfTier(String tier) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setPerfTier', {'tier': tier});
    } catch (_) {}
  }

  /// Envía banderas de mods PS2 / GTA San Andreas al motor C++ (`pcsx2_*`).
  Future<void> setPs2Mods({
    required bool widescreen,
    required bool hdTextures,
    required bool drawDistance,
    required bool fastBoot,
  }) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setPs2Mods', {
        'widescreen': widescreen,
        'hdTextures': hdTextures,
        'drawDistance': drawDistance,
        'fastBoot': fastBoot,
      });
    } catch (_) {}
  }

  /// Abre el selector nativo de Android (`ACTION_OPEN_DOCUMENT`) para elegir
  /// una BIOS de PlayStation 2 (`scph*.bin`) sin añadir dependencias externas.
  /// Devuelve la ruta temporal lista para validar/copiar con
  /// `ArcadeCatalogService.ensurePs2BiosIfNeeded`, o `null` si el usuario canceló.
  Future<String?> pickPs2Bios() async {
    if (!_isAndroid) return null;
    final path = await _ch.invokeMethod<String>('pickPs2Bios');
    if (path == null || path.trim().isEmpty) return null;
    return path;
  }

  /// Consulta RAM, núcleos CPU, renderer GPU, batería y estado térmico real.
  Future<ArcadeDeviceTier> getDeviceTier() async {
    if (!_isAndroid) return const ArcadeDeviceTier();
    try {
      final res =
          await _ch.invokeMethod<Map<Object?, Object?>>('getDeviceTier');
      if (res == null) return const ArcadeDeviceTier();
      return ArcadeDeviceTier.fromMap(res);
    } catch (_) {
      return const ArcadeDeviceTier();
    }
  }

  /// Aplica un mapa personalizado de botones físicos (Android KeyEvent keyCode -> Libretro bit 0..15).
  Future<void> setHardwareKeyMap(Map<int, int> keyCodeToBit) async {
    if (!_isAndroid) return;
    try {
      final serialized = <String, int>{
        for (final e in keyCodeToBit.entries) '${e.key}': e.value,
      };
      await _ch.invokeMethod<bool>('setHardwareKeyMap', {'map': serialized});
    } catch (_) {}
  }

  /// Espera el siguiente botón pulsado en un mando físico Bluetooth/USB y devuelve
  /// `{'keyCode': int, 'label': String}` o `null` si se canceló.
  Future<Map<String, dynamic>?> captureNextHardwareKey() async {
    if (!_isAndroid) return null;
    try {
      final res = await _ch
          .invokeMethod<Map<Object?, Object?>>('captureNextHardwareKey');
      if (res == null) return null;
      return {
        'keyCode': (res['keyCode'] as num?)?.toInt() ?? 0,
        'label': (res['label'] ?? '').toString(),
      };
    } catch (_) {
      return null;
    }
  }

  Future<void> cancelHardwareKeyCapture() async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('cancelHardwareKeyCapture');
    } catch (_) {}
  }

  /// Escucha eventos de mandos físicos (`connected`, `disconnected`, `menu_toggle`)
  /// enviados por `InutixRetroPlugin` desde `MainActivity`.
  void setGamepadEventHandler(void Function(String type, int count)? handler) {
    if (!_isAndroid) return;
    if (handler == null) {
      _ch.setMethodCallHandler(null);
      return;
    }
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'onGamepadEvent') {
        final args = call.arguments;
        if (args is Map) {
          final type = (args['type'] ?? '').toString();
          final count = (args['count'] as num?)?.toInt() ?? 0;
          handler(type, count);
        }
      }
    });
  }

  Future<void> feedRollbackPacket(Uint8List packet) async {
    if (!_isAndroid || packet.isEmpty) return;
    try {
      await _ch.invokeMethod<bool>('feedRollbackPacket', {'packet': packet});
    } catch (_) {}
  }

  Future<Uint8List?> drainOutboundPacket() async {
    if (!_isAndroid) return null;
    try {
      return await _ch.invokeMethod<Uint8List>('drainOutboundPacket');
    } catch (_) {
      return null;
    }
  }

  Future<ArcadeNativeMetrics> getMetrics() async {
    if (!_isAndroid) return const ArcadeNativeMetrics();
    try {
      final res = await _ch.invokeMethod<Map<Object?, Object?>>('getMetrics');
      if (res == null) return const ArcadeNativeMetrics();
      return ArcadeNativeMetrics.fromMap(res);
    } catch (_) {
      return const ArcadeNativeMetrics();
    }
  }

  /// Consulta el estado del motor nativo Switch embebido (`corePresent`, `keysPresent`, `firmwareVersion`, etc.).
  static Future<Map<String, dynamic>> getSwitchRuntimeStatus() async {
    if (!_isAndroid) {
      return const {
        'corePresent': false,
        'keysPresent': false,
        'firmwareVersion': '',
      };
    }
    try {
      final res = await _ch
          .invokeMethod<Map<Object?, Object?>>('getSwitchRuntimeStatus');
      if (res == null) {
        return const {
          'corePresent': false,
          'keysPresent': false,
          'firmwareVersion': '',
        };
      }
      return {
        'corePresent': res['coreReady'] == true || res['corePresent'] == true,
        'keysPresent': res['keysPresent'] == true,
        'firmwareVersion': (res['firmwareVersion'] ?? '').toString(),
        'gpuName': (res['gpuModel'] ?? res['gpuName'] ?? '').toString(),
      };
    } catch (_) {
      return const {
        'corePresent': false,
        'keysPresent': false,
        'firmwareVersion': '',
      };
    }
  }

  /// Abre el selector nativo de Android para importar `prod.keys` / `title.keys`
  /// dentro del motor Switch integrado.
  static Future<Map<String, dynamic>> pickSwitchKeys() async {
    if (!_isAndroid) return const {'ok': false, 'cancelled': true};
    final res = await _ch.invokeMethod<Map<Object?, Object?>>('pickSwitchKeys');
    if (res == null) return const {'ok': false, 'cancelled': true};
    return {
      'ok': res['ok'] == true,
      'cancelled': res['cancelled'] == true,
      'keysPresent': res['keysPresent'] == true,
      'fileName': (res['fileName'] ?? '').toString(),
    };
  }

  /// Abre el selector nativo de Android para importar un ZIP de firmware de Switch.
  static Future<Map<String, dynamic>> pickSwitchFirmware() async {
    if (!_isAndroid) return const {'ok': false, 'cancelled': true};
    final res =
        await _ch.invokeMethod<Map<Object?, Object?>>('pickSwitchFirmware');
    if (res == null) return const {'ok': false, 'cancelled': true};
    return {
      'ok': res['ok'] == true,
      'cancelled': res['cancelled'] == true,
      'installedFiles':
          ((res['ncaCount'] ?? res['installedFiles']) as num?)?.toInt() ?? 0,
      'firmwareVersion':
          (res['version'] ?? res['firmwareVersion'] ?? '').toString(),
      'error': (res['error'] ?? '').toString(),
    };
  }

  static Future<String?> getInstalledExternalEmulator(String consoleId) async {
    if (!_isAndroid) return null;
    try {
      return await _ch.invokeMethod<String>('getInstalledExternalEmulator', {
        'consoleId': consoleId.toLowerCase(),
      });
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>> launchExternalEmulator({
    required String consoleId,
    String romPath = '',
  }) async {
    if (!_isAndroid) {
      return const {'launched': false, 'installed': false, 'package': ''};
    }
    try {
      final res = await _ch.invokeMethod<Map<Object?, Object?>>(
        'launchExternalEmulator',
        {
          'consoleId': consoleId.toLowerCase(),
          'romPath': romPath,
        },
      );
      if (res == null) {
        return const {'launched': false, 'installed': false, 'package': ''};
      }
      return {
        'launched': res['launched'] == true,
        'installed': res['installed'] == true,
        'package': (res['package'] ?? '').toString(),
      };
    } catch (_) {
      return const {'launched': false, 'installed': false, 'package': ''};
    }
  }

  Future<void> stopSession() async {
    if (!_isAndroid) return;
    for (var i = 0; i < 4; i++) {
      _slotMasks[i] = 0;
    }
    _rollbackActive = false;
    try {
      await _ch.invokeMethod<bool>('stopSession');
    } catch (_) {}
  }
}
