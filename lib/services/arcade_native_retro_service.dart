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

  /// Las 10 consolas soportadas de forma 100% nativa en C++ (OpenGL ES 3.0 +
  /// Google Oboe + Rollback): 2D, Maquinitas Arcade, Nintendo DS, PS1, N64 y PSP.
  static const Set<String> nativeConsoleIds = {
    'psp',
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
    } catch (e) {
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
            _activeConsoleId == 'psp';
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
      final lx = (raw[0] - raw[1]).clamp(-32767, 32767);
      final ly = (raw[2] - raw[3]).clamp(-32767, 32767);
      final rx = (raw[4] - raw[5]).clamp(-32767, 32767);
      final ry = (raw[6] - raw[7]).clamp(-32767, 32767);
      final prev = _slotAxes[slot];
      if (prev[0] != lx || prev[1] != ly || prev[2] != rx || prev[3] != ry) {
        prev[0] = lx;
        prev[1] = ly;
        prev[2] = rx;
        prev[3] = ry;
        unawaited(_ch.invokeMethod<bool>('setAnalog', {
          'slot': slot,
          'lx': lx,
          'ly': ly,
          'rx': rx,
          'ry': ry,
        }));
      }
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

  /// Escucha eventos de mandos físicos (`connected`, `menu_toggle`) enviados por
  /// `InutixRetroPlugin` desde `MainActivity`.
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
