import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Estado real del pipeline de Audio Espacial Android (`AudioManager.spatializer`
/// API 32+ y soporte Dolby Atmos `E-AC3-JOC` / `AC-4` / `TrueHD` en salida).
@immutable
class SpatialAudioStatus {
  const SpatialAudioStatus({
    this.supported = false,
    this.enabled = false,
    this.available = false,
    this.active = false,
    this.headTrackerAvailable = false,
    this.dolbyAtmosSupported = false,
    this.headphonesConnected = false,
  });

  final bool supported;
  final bool enabled;
  final bool available;
  final bool active;
  final bool headTrackerAvailable;
  final bool dolbyAtmosSupported;
  final bool headphonesConnected;

  factory SpatialAudioStatus.fromMap(Map<dynamic, dynamic> map) {
    return SpatialAudioStatus(
      supported: map['spatialSupported'] == true,
      enabled: map['spatialEnabled'] == true,
      available: map['spatialAvailable'] == true,
      active: map['spatialActive'] == true,
      headTrackerAvailable: map['headTrackerAvailable'] == true,
      dolbyAtmosSupported: map['dolbyAtmosOutputSupported'] == true,
      headphonesConnected: map['headphonesConnected'] == true,
    );
  }

  /// Descripción clara y honesta para mostrar en Ajustes y en el reproductor.
  String describeForUser({required bool userEnabled}) {
    if (!userEnabled) {
      if (dolbyAtmosSupported) {
        return 'Compatible con Dolby Atmos / Spatializer en tu salida actual';
      }
      if (supported) {
        return 'Android Spatializer disponible para películas y series en audífonos';
      }
      return 'Escena envolvente calibrada para audífonos en películas y series';
    }
    if (active && dolbyAtmosSupported) {
      return headTrackerAvailable
          ? 'Activo · Dolby Atmos + Spatializer con seguimiento de cabeza'
          : 'Activo · Dolby Atmos + Android Spatializer';
    }
    if (active) {
      return headTrackerAvailable
          ? 'Activo · Android Spatializer con seguimiento de cabeza'
          : 'Activo · Android Spatializer en audífonos';
    }
    if (supported && !enabled) {
      return 'Envolvente por software (activa Audio Espacial en Android para hardware)';
    }
    return headphonesConnected
        ? 'Activo · Escena espacial optimizada para audífonos'
        : 'Activo · Listo para audífonos y salidas multicanal';
  }
}

/// Servicio de Audio Espacial Android (paridad con `AudioOutputPlugin.kt` de
/// Inutix Music v2.6.8) para películas y series en Inutix TV.
class SpatialAudioService extends ChangeNotifier {
  SpatialAudioService._();
  static final SpatialAudioService instance = SpatialAudioService._();

  static const MethodChannel _channel = MethodChannel('inutil_tv/device');

  SpatialAudioStatus _status = const SpatialAudioStatus();
  SpatialAudioStatus get status => _status;

  /// Consulta el estado real del `Spatializer` nativo de Android (API 32+).
  Future<SpatialAudioStatus> refresh() async {
    if (kIsWeb ||
        !Platform.isAndroid ||
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return _status;
    }
    try {
      final raw = await _channel
          .invokeMethod<dynamic>('getSpatialAudioStatus')
          .timeout(const Duration(seconds: 2));
      if (raw is Map) {
        _status = SpatialAudioStatus.fromMap(raw);
        notifyListeners();
      }
    } catch (_) {}
    return _status;
  }

  /// Abre los ajustes de sonido del sistema Android para activar Spatializer.
  Future<bool> openSystemSoundSettings() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final ok = await _channel
          .invokeMethod<bool>('openSoundSettings')
          .timeout(const Duration(seconds: 2));
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  /// Construye la cadena `af` de `libmpv` combinando de forma segura
  /// **Audio Espacial** y **Modo Noche** usando únicamente filtros compilados
  /// en el `libmpv.so` de Android (`ff_af_equalizer`, nunca `extrastereo` ni
  /// `dynaudnorm` que no vienen compilados en `media_kit` y causan
  /// `Audio filter initialized failed!`):
  /// - Cuando Android `Spatializer` está activo en hardware, preserva la salida
  ///   multicanal limpia (`audio-channels=auto-safe`) para que el DSP nativo
  ///   espacialice sin doble procesamiento.
  /// - Cuando no hay Spatializer de hardware activo pero el usuario encendió
  ///   Audio Espacial, aplica un perfil de presencia espacial con `equalizer`.
  /// - Cuando Modo Noche está activo, atenúa subgraves explosivos y realza
  ///   diálogos con `equalizer`.
  static String buildMpvAudioFilter({
    required bool audioNormalize,
    required bool spatialAudio,
    required bool hardwareSpatialActive,
  }) {
    final stages = <String>[];
    if (spatialAudio && !hardwareSpatialActive) {
      stages.add('equalizer=f=90:t=q:w=1.2:g=2');
      stages.add('equalizer=f=8500:t=q:w=1.5:g=2.5');
    }
    if (audioNormalize) {
      stages.add('equalizer=f=60:t=q:w=1.0:g=-4');
      stages.add('equalizer=f=2400:t=q:w=1.2:g=3');
    }
    if (stages.isEmpty) return '';
    return 'lavfi=[${stages.join(',')}]';
  }

  /// Propiedad `audio-channels` recomendada para `libmpv`.
  static String buildMpvAudioChannels({
    required bool spatialAudio,
    required bool hardwareSpatialActive,
  }) {
    if (spatialAudio && hardwareSpatialActive) {
      return 'auto-safe';
    }
    return 'stereo';
  }

  @visibleForTesting
  void setStatusForTest(SpatialAudioStatus value) {
    _status = value;
    notifyListeners();
  }
}
