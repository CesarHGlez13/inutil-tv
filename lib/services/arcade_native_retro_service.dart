import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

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
      (width > 0 && height > 0) ? (width / height).clamp(1.0, 2.0) : (4.0 / 3.0);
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
  final int rollbackCount;
  final int maxRollbackDepth;
  final int desyncCount;
  final bool udpDirect;
  final bool needsResync;

  const ArcadeNativeMetrics({
    this.fps = 60,
    this.width = 256,
    this.height = 224,
    this.rollbackActive = false,
    this.currentFrame = 0,
    this.confirmedFrame = 0,
    this.frameAdvantage = 0,
    this.pingMs = 0,
    this.rollbackCount = 0,
    this.maxRollbackDepth = 0,
    this.desyncCount = 0,
    this.udpDirect = false,
    this.needsResync = false,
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
      rollbackCount: (map['rollbackCount'] as num?)?.toInt() ?? 0,
      maxRollbackDepth: (map['maxRollbackDepth'] as num?)?.toInt() ?? 0,
      desyncCount: (map['desyncCount'] as num?)?.toInt() ?? 0,
      udpDirect: map['udpDirect'] == true,
      needsResync: map['needsResync'] == true,
    );
  }
}

/// Puente Dart <-> C++17 Android NDK (`libinutix_retro.so`) para emulación nativa
/// Libretro a 60 FPS bloqueados + Motor GGPO Rollback Netcode (Liga 2).
class ArcadeNativeRetroService {
  static const MethodChannel _ch = MethodChannel('inutix_arcade/native_retro');

  /// Consolas soportadas de forma 100% nativa en C++ (software framebuffer
  /// determinista = 60 FPS en MediaTek + rollback real <0.3 ms por estado).
  static const Set<String> nativeConsoleIds = {
    'snes',
    'nes',
    'md',
    'gba',
    'gbc',
    'gb',
    'ps1',
  };

  final List<int> _slotMasks = [0, 0, 0, 0];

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

  Future<ArcadeNativeSessionInfo?> startSession({
    required String consoleId,
    required String romPath,
    required String sramPath,
  }) async {
    if (!_isAndroid) return null;
    for (var i = 0; i < 4; i++) {
      _slotMasks[i] = 0;
    }
    try {
      final res = await _ch.invokeMethod<Map<Object?, Object?>>('startSession', {
        'consoleId': consoleId.toLowerCase(),
        'romPath': romPath,
        'sramPath': sramPath,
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
    } catch (e) {
      debugPrint('[NativeRetro] startSession fallback: $e');
      return null;
    }
  }

  /// Convierte un lote de entradas de `ArcadeTouchGamepad` en una máscara de
  /// 16 bits exacta de Libretro (`RETRO_DEVICE_ID_JOYPAD_*`) y la envía por JNI
  /// solo si cambió (cero overhead JSON).
  void applyInputBatch(int slot, List<List<int>> batch) {
    if (!_isAndroid || slot < 0 || slot >= 4 || batch.isEmpty) return;
    var mask = _slotMasks[slot];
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
      } else if (idx == 16) {
        // Analog derecha -> Joypad RIGHT (7)
        if (val >= 10000) {
          mask |= (1 << 7);
        } else {
          mask &= ~(1 << 7);
        }
      } else if (idx == 17) {
        // Analog izquierda -> Joypad LEFT (6)
        if (val >= 10000) {
          mask |= (1 << 6);
        } else {
          mask &= ~(1 << 6);
        }
      } else if (idx == 18) {
        // Analog abajo -> Joypad DOWN (5)
        if (val >= 10000) {
          mask |= (1 << 5);
        } else {
          mask &= ~(1 << 5);
        }
      } else if (idx == 19) {
        // Analog arriba -> Joypad UP (4)
        if (val >= 10000) {
          mask |= (1 << 4);
        } else {
          mask &= ~(1 << 4);
        }
      }
    }
    if (mask == _slotMasks[slot]) return;
    _slotMasks[slot] = mask;
    unawaited(_ch.invokeMethod<bool>('setInputMask', {
      'slot': slot,
      'mask': mask,
    }));
  }

  void releaseSlot(int slot) {
    if (!_isAndroid || slot < 0 || slot >= 4) return;
    _slotMasks[slot] = 0;
    unawaited(_ch.invokeMethod<bool>('setInputMask', {'slot': slot, 'mask': 0}));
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
    int inputDelay = 1,
    int maxRollback = 8,
    int initialFrame = 0,
    int udpLocalPort = 0,
    String? peerHost,
    int peerPort = 0,
  }) async {
    if (!_isAndroid) return 0;
    try {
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
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('stopRollback');
    } catch (_) {}
  }

  Future<void> setRollbackDelay(int delayFrames) async {
    if (!_isAndroid) return;
    try {
      await _ch.invokeMethod<bool>('setRollbackDelay', {
        'delayFrames': delayFrames.clamp(0, 6),
      });
    } catch (_) {}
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

  Future<void> stopSession() async {
    if (!_isAndroid) return;
    for (var i = 0; i < 4; i++) {
      _slotMasks[i] = 0;
    }
    try {
      await _ch.invokeMethod<bool>('stopSession');
    } catch (_) {}
  }
}
