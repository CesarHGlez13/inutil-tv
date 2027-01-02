import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'arcade_native_retro_service.dart';

/// Instantánea del estado real del Modo Juego del sistema operativo y OEM
/// (Android GameManager API 31/33+, Xiaomi Game Turbo, Samsung Game Booster,
/// OnePlus HyperBoost, RedMagic Game Space, etc.).
@immutable
class ArcadeGameModeState {
  /// `'standard'`, `'performance'`, `'battery'` o `'unsupported'`.
  final String gameMode;
  final bool supported;

  /// Etiqueta del motor OEM detectado (`Game Turbo`, `Game Booster`, `Modo Juego`, etc.).
  final String oemLabel;

  /// `'none'`, `'light'`, `'moderate'`, `'severe'`, `'critical'`, `'emergency'`.
  final String thermalStatus;
  final int thermalLevel;

  final bool sustainedPerformanceSupported;
  final bool sustainedPerformanceActive;
  final int refreshRateHz;
  final int maxRefreshRateHz;

  /// `'none'`, `'menu'`, `'loading'`, `'gameplay'`.
  final String sessionState;
  final int sdkInt;

  const ArcadeGameModeState({
    this.gameMode = 'standard',
    this.supported = false,
    this.oemLabel = 'Modo Juego',
    this.thermalStatus = 'none',
    this.thermalLevel = 0,
    this.sustainedPerformanceSupported = false,
    this.sustainedPerformanceActive = false,
    this.refreshRateHz = 60,
    this.maxRefreshRateHz = 60,
    this.sessionState = 'none',
    this.sdkInt = 0,
  });

  bool get isPerformance => gameMode == 'performance';
  bool get isBattery => gameMode == 'battery';
  bool get isStandard => gameMode == 'standard';
  bool get isThermalElevated => thermalLevel >= 2;
  bool get isThermalSevere => thermalLevel >= 3;

  String get modeLabel {
    switch (gameMode) {
      case 'performance':
        return 'Rendimiento';
      case 'battery':
        return 'Ahorro';
      case 'standard':
        return 'Estándar';
      default:
        return 'Auto';
    }
  }

  String get thermalLabelEs {
    switch (thermalLevel) {
      case 0:
        return 'Óptima';
      case 1:
        return 'Tibia';
      case 2:
        return 'Moderada';
      case 3:
        return 'Alta';
      default:
        return 'Crítica';
    }
  }

  /// Etiqueta compacta para chips HUD (`Game Turbo · Rendimiento · 120 Hz`).
  String get hudSummary {
    final hz = refreshRateHz > 0 ? ' · $refreshRateHz Hz' : '';
    return '$oemLabel · $modeLabel$hz';
  }

  factory ArcadeGameModeState.fromMap(Map<dynamic, dynamic> map) {
    return ArcadeGameModeState(
      gameMode: (map['gameMode'] ?? 'standard').toString(),
      supported: map['supported'] == true,
      oemLabel: (map['oemLabel'] ?? 'Modo Juego').toString(),
      thermalStatus: (map['thermalStatus'] ?? 'none').toString(),
      thermalLevel: (map['thermalLevel'] as num?)?.toInt() ?? 0,
      sustainedPerformanceSupported:
          map['sustainedPerformanceSupported'] == true,
      sustainedPerformanceActive: map['sustainedPerformanceActive'] == true,
      refreshRateHz: (map['refreshRateHz'] as num?)?.toInt() ?? 60,
      maxRefreshRateHz: (map['maxRefreshRateHz'] as num?)?.toInt() ?? 60,
      sessionState: (map['sessionState'] ?? 'none').toString(),
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
    );
  }

  /// Ajusta el [ArcadeDeviceTier] efectivo según el Modo Juego elegido por el
  /// usuario en el panel del dispositivo (Game Turbo / Game Booster / Game Dashboard)
  /// y el estado térmico actual para evitar throttling brusco.
  ArcadeDeviceTier applyToDeviceTier(ArcadeDeviceTier base) {
    final effectiveThermal =
        thermalLevel > base.thermalStatus ? thermalLevel : base.thermalStatus;

    // Protección térmica prioritaria: si el dispositivo está en thermal severe/critical,
    // baja un escalón para evitar caídas bruscas de FPS o cierre por calor.
    if (isThermalSevere || base.isThermalThrottled) {
      final downgraded = base.tier == 'high' ? 'mid' : 'low';
      return ArcadeDeviceTier(
        tier: downgraded,
        totalRamMb: base.totalRamMb,
        cpuCores: base.cpuCores,
        glRenderer: base.glRenderer,
        batteryPct: base.batteryPct,
        thermalStatus: effectiveThermal,
        isThermalThrottled: true,
        recommendedPerfMode: 'performance',
        ps2RecommendedPerfMode: 'performance',
      );
    }

    if (isBattery) {
      return ArcadeDeviceTier(
        tier: 'low',
        totalRamMb: base.totalRamMb,
        cpuCores: base.cpuCores,
        glRenderer: base.glRenderer,
        batteryPct: base.batteryPct,
        thermalStatus: effectiveThermal,
        isThermalThrottled: true,
        recommendedPerfMode: 'performance',
        ps2RecommendedPerfMode: 'performance',
      );
    }

    if (isPerformance) {
      // Eleva el perfil en modo Rendimiento (salvo en equipos ultra modestos <3 GB RAM).
      final upgraded = base.totalRamMb > 0 && base.totalRamMb < 3072
          ? (base.tier == 'low' ? 'mid' : base.tier)
          : 'high';
      return ArcadeDeviceTier(
        tier: upgraded,
        totalRamMb: base.totalRamMb,
        cpuCores: base.cpuCores,
        glRenderer: base.glRenderer,
        batteryPct: base.batteryPct,
        thermalStatus: effectiveThermal,
        isThermalThrottled: false,
        recommendedPerfMode: upgraded == 'high' ? 'quality' : 'auto',
        ps2RecommendedPerfMode: upgraded == 'high' ? 'auto' : 'performance',
      );
    }

    return base;
  }
}

/// Puente reactivo hacia `InutixGameModePlugin` (`dev.cesar.tubotv/game_mode`).
///
/// Gestiona el ciclo de vida del Modo Juego del dispositivo solo dentro de
/// la sección Arcade (Hub, Modo Consola y Emulador), liberándolo (`MODE_NONE`)
/// al regresar a TV en Vivo / Películas / Series / Anime.
class ArcadeGameModeService extends ChangeNotifier {
  ArcadeGameModeService._() {
    _channel.setMethodCallHandler(_handleNativeCallback);
  }

  static final ArcadeGameModeService instance = ArcadeGameModeService._();
  static const MethodChannel _channel = MethodChannel('dev.cesar.tubotv/game_mode');

  ArcadeGameModeState _state = const ArcadeGameModeState();
  int _arcadeSessionDepth = 0;
  int _immersiveDepth = 0;

  ArcadeGameModeState get state => _state;
  bool get isImmersiveActive => _immersiveDepth > 0;

  Future<dynamic> _handleNativeCallback(MethodCall call) async {
    if (call.method == 'onGameModeChanged' && call.arguments is Map) {
      _updateState(ArcadeGameModeState.fromMap(call.arguments as Map));
    }
    return null;
  }

  void _updateState(ArcadeGameModeState next) {
    final changed = next.gameMode != _state.gameMode ||
        next.thermalLevel != _state.thermalLevel ||
        next.refreshRateHz != _state.refreshRateHz ||
        next.sessionState != _state.sessionState ||
        next.sustainedPerformanceActive != _state.sustainedPerformanceActive ||
        next.oemLabel != _state.oemLabel;
    _state = next;
    if (changed) notifyListeners();
  }

  Future<ArcadeGameModeState> refresh() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('getGameModeState');
      if (raw is Map) {
        _updateState(ArcadeGameModeState.fromMap(raw));
      }
    } catch (_) {
      // Tests unitarios o plataformas sin canal nativo.
    }
    return _state;
  }

  Future<ArcadeGameModeState> _setNativeState({
    required String state,
    bool isLoading = false,
    int targetFps = 60,
    bool keepScreenOn = false,
    bool immersive = false,
  }) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'setGameSessionState',
        <String, dynamic>{
          'state': state,
          'isLoading': isLoading,
          'targetFps': targetFps,
          'keepScreenOn': keepScreenOn,
          'immersive': immersive,
        },
      );
      if (raw is Map) {
        _updateState(ArcadeGameModeState.fromMap(raw));
      }
    } catch (_) {
      // Plataforma sin soporte nativo (tests / desktop).
    }
    return _state;
  }

  /// Notifica entrada al Hub Arcade o Modo Consola (`MODE_CONTENT`).
  /// Cuando [immersive] es true (Modo Consola), oculta barra de estado y
  /// navegación de forma nativa edge-to-edge.
  Future<ArcadeGameModeState> enterMenu({
    bool incrementDepth = false,
    bool immersive = false,
  }) async {
    if (incrementDepth) _arcadeSessionDepth++;
    if (immersive) _immersiveDepth++;
    return _setNativeState(
      state: 'menu',
      isLoading: false,
      keepScreenOn: false,
      immersive: _immersiveDepth > 0,
    );
  }

  /// Activa el Loading Boost de Android 13+ / Game Turbo mientras se prepara ROM/BIOS/shaders.
  Future<ArcadeGameModeState> enterLoading({int targetFps = 60}) async {
    return _setNativeState(
      state: 'loading',
      isLoading: true,
      targetFps: targetFps,
      keepScreenOn: true,
      immersive: true,
    );
  }

  /// Activa perfil completo de juego (`MODE_GAMEPLAY_INTERRUPTIBLE`, sync 60/120 Hz,
  /// sustained performance anti-throttling y pantalla completa inmersiva).
  Future<ArcadeGameModeState> enterGameplay({int targetFps = 60}) async {
    return _setNativeState(
      state: 'gameplay',
      isLoading: false,
      targetFps: targetFps,
      keepScreenOn: true,
      immersive: true,
    );
  }

  /// Libera el Modo Juego al salir completamente de Arcade hacia VOD / TV en Vivo.
  Future<ArcadeGameModeState> exitArcade({
    bool decrementDepth = false,
    bool decrementImmersive = false,
  }) async {
    if (decrementDepth && _arcadeSessionDepth > 0) {
      _arcadeSessionDepth--;
    }
    if (decrementImmersive && _immersiveDepth > 0) {
      _immersiveDepth--;
    }
    if (_arcadeSessionDepth > 0) {
      return _setNativeState(
        state: 'menu',
        isLoading: false,
        keepScreenOn: false,
        immersive: _immersiveDepth > 0,
      );
    }
    _immersiveDepth = 0;
    return _setNativeState(
      state: 'none',
      isLoading: false,
      keepScreenOn: false,
      immersive: false,
    );
  }

  ArcadeDeviceTier applyToDeviceTier(ArcadeDeviceTier base) =>
      _state.applyToDeviceTier(base);

  @visibleForTesting
  void setStateForTest(ArcadeGameModeState next) {
    _state = next;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _arcadeSessionDepth = 0;
    _immersiveDepth = 0;
    _state = const ArcadeGameModeState();
    notifyListeners();
  }
}
