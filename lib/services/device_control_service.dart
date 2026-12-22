import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Puente nativo ligero hacia MainActivity (`inutil_tv/device`) para controlar
/// brillo, WakeLock, Picture-in-Picture (PiP), MediaSession + AudioFocus,
/// Android TV Watch Next, compartir Stories y transmisión externa (DLNA/Cast).
class DeviceControlService {
  DeviceControlService._();
  static const MethodChannel _channel = MethodChannel('inutil_tv/device');

  static bool _handlerRegistered = false;
  static void Function(String action)? _mediaActionHandler;

  /// Estado actual de Picture-in-Picture (solo móvil Android 8+).
  static final ValueNotifier<bool> inPipMode = ValueNotifier<bool>(false);

  static void _ensureCallHandler() {
    if (_handlerRegistered || kIsWeb) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onPipChanged') {
        inPipMode.value = call.arguments == true;
      } else if (call.method == 'onMediaAction') {
        final action = (call.arguments ?? '').toString();
        if (action.isNotEmpty) {
          _mediaActionHandler?.call(action);
        }
      }
    });
  }

  /// Registra el receptor de acciones de MediaSession / audífonos / llamadas.
  static void setMediaActionHandler(void Function(String action)? handler) {
    _ensureCallHandler();
    _mediaActionHandler = handler;
  }

  static Future<void> setKeepScreenOn(bool enabled) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel
          .invokeMethod<bool>('setKeepScreenOn', {'enabled': enabled});
    } catch (_) {}
  }

  /// Fuerza la orientación nativa de la Activity en Android ignorando el
  /// bloqueo de rotación del sistema (MIUI/HyperOS/ColorOS):
  /// - `'landscape'`: `SCREEN_ORIENTATION_SENSOR_LANDSCAPE` (horizontal real).
  /// - `'portrait'`: `SCREEN_ORIENTATION_PORTRAIT` (vertical portátil).
  /// - `'auto'`: `SCREEN_ORIENTATION_UNSPECIFIED` (restaura rotación normal).
  static Future<void> setScreenOrientation(String mode) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<bool>('setScreenOrientation', {'mode': mode});
    } catch (_) {}
  }

  static Future<double> getBrightness() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return 0.5;
    try {
      final val = await _channel.invokeMethod<num>('getBrightness');
      return (val?.toDouble() ?? 0.5).clamp(0.02, 1.0);
    } catch (_) {
      return 0.5;
    }
  }

  static Future<void> setBrightness(double value) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<bool>('setBrightness', {
        'value': value.clamp(0.02, 1.0),
      });
    } catch (_) {}
  }

  static Future<void> resetBrightness() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<bool>('resetBrightness');
    } catch (_) {}
  }

  /// Detecta desde el sistema Android si corre en Android TV / Google TV / TV Box
  /// (UiMode TELEVISION, feature Leanback o dispositivo sin pantalla táctil).
  static Future<bool> isAndroidTv() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return (await _channel.invokeMethod<bool>('isAndroidTv')) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Comparte una imagen PNG local (ej. tarjeta Story 9:16) usando la hoja
  /// nativa de compartir de Android vía `FileProvider`.
  static Future<bool> shareImageFile(String path, {String text = ''}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return (await _channel.invokeMethod<bool>('shareImageFile', {
            'path': path,
            'text': text,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Activa o desactiva el paso automático a Picture-in-Picture al ir a Home.
  static Future<void> setPipEnabled(bool enabled) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _ensureCallHandler();
    try {
      await _channel.invokeMethod<bool>('setPipEnabled', {'enabled': enabled});
    } catch (_) {}
  }

  /// Entra inmediatamente en Picture-in-Picture (16:9 por defecto) en móvil.
  static Future<bool> enterPipMode({int aspectW = 16, int aspectH = 9}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    _ensureCallHandler();
    try {
      return (await _channel.invokeMethod<bool>('enterPipMode', {
            'aspectW': aspectW,
            'aspectH': aspectH,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Actualiza la `MediaSession` nativa de Android (controles Bluetooth,
  /// pantalla bloqueada, teclas físicas TV y AudioFocus ante llamadas).
  static Future<void> updateMediaSession({
    required bool active,
    String title = 'Inutix TV',
    String subtitle = '',
    bool isPlaying = false,
    int positionMs = 0,
    int durationMs = 0,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _ensureCallHandler();
    try {
      await _channel.invokeMethod<bool>('updateMediaSession', {
        'active': active,
        'title': title,
        'subtitle': subtitle,
        'isPlaying': isPlaying,
        'positionMs': positionMs,
        'durationMs': durationMs,
      });
    } catch (_) {}
  }

  /// Publica un título en la fila oficial "Seguir viendo" (Watch Next) del
  /// launcher de Android TV / Google TV.
  static Future<bool> publishTvWatchNext({
    required String internalId,
    required String title,
    String subtitle = '',
    String posterUrl = '',
    int positionMs = 0,
    int durationMs = 0,
    bool isEpisode = false,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return (await _channel.invokeMethod<bool>('publishTvWatchNext', {
            'internalId': internalId,
            'title': title,
            'subtitle': subtitle,
            'posterUrl': posterUrl,
            'positionMs': positionMs,
            'durationMs': durationMs,
            'isEpisode': isEpisode,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Envía la URL activa a una app externa de Cast / DLNA / Chromecast
  /// instalada en el teléfono (Web Video Caster, BubbleUPnP, VLC, etc.).
  static Future<bool> castExternalVideo(String url,
      {String title = 'Inutix TV'}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return (await _channel.invokeMethod<bool>('castExternalVideo', {
            'url': url,
            'title': title,
          })) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
