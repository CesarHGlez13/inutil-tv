import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device_control_service.dart';

/// Detección y estado del modo Smart TV / Android TV / TV Box vs Móvil.
///
/// Soporta dos ediciones independientes desde el mismo código:
/// - **Edición Solo TV** (`--dart-define=INUTIX_TV_ONLY=true`): [isTv] y
///   [detectedHardwareTv] son siempre `true` (jamás monta UI móvil).
/// - **Edición Móvil** (por defecto): corre la experiencia móvil completa en
///   celulares y, si se instala en una Smart TV / TV Box real, bloquea
///   automáticamente el modo TV puro para evitar trabones.
class TvModeService extends ChangeNotifier {
  TvModeService._();
  static final TvModeService instance = TvModeService._();

  static const bool tvOnlyApp =
      bool.fromEnvironment('INUTIX_TV_ONLY', defaultValue: false);
  static const _kOverrideKey = 'inutiltv_smart_tv_mode_v1';

  bool _initialized = false;
  bool _detectedTv = tvOnlyApp;
  bool? _manualOverride;

  /// Verdadero cuando se debe presentar la interfaz de Smart TV.
  /// En edición Solo TV o hardware TV real queda bloqueado siempre en `true`.
  bool get isTv =>
      (tvOnlyApp || _detectedTv) ? true : (_manualOverride ?? false);

  /// Verdadero si el hardware/SO fue detectado como Smart TV o es build Solo TV.
  bool get detectedHardwareTv => tvOnlyApp || _detectedTv;

  /// Override manual del usuario en móvil (`null` = auto, `true` = TV, `false` = móvil).
  bool? get manualOverride =>
      (tvOnlyApp || _detectedTv) ? null : _manualOverride;

  /// Atajo de lectura en árboles de widgets.
  static bool of(BuildContext context) => instance.isTv;

  Future<void> initialize({bool force = false}) async {
    if (_initialized && !force) return;
    if (tvOnlyApp) {
      _detectedTv = true;
      _manualOverride = null;
      _initialized = true;
      await _applyTvOrientation();
      notifyListeners();
      return;
    }
    try {
      final sp = await SharedPreferences.getInstance();
      if (sp.containsKey(_kOverrideKey)) {
        _manualOverride = sp.getBool(_kOverrideKey);
      } else {
        _manualOverride = null;
      }
    } catch (_) {}

    try {
      _detectedTv = await DeviceControlService.isAndroidTv();
    } catch (_) {
      _detectedTv = false;
    }

    _initialized = true;
    if (isTv) {
      await _applyTvOrientation();
    }
    notifyListeners();
  }

  Future<void> setManualOverride(bool? value) async {
    // En edición Solo TV o hardware TV real jamás permitir bajar a modo celular.
    if ((tvOnlyApp || _detectedTv) && value == false) {
      value = null;
    }
    if (_manualOverride == value) return;
    _manualOverride = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      if (value == null) {
        await sp.remove(_kOverrideKey);
      } else {
        await sp.setBool(_kOverrideKey, value);
      }
    } catch (_) {}
    if (isTv) {
      await _applyTvOrientation();
    } else {
      try {
        await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      } catch (_) {}
    }
  }

  Future<void> _applyTvOrientation() async {
    try {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } catch (_) {}
  }

  @visibleForTesting
  void setForTest({bool? detectedTv, bool? manualOverride}) {
    if (detectedTv != null) _detectedTv = detectedTv;
    _manualOverride = _detectedTv ? null : manualOverride;
    _initialized = true;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _initialized = false;
    _detectedTv = tvOnlyApp;
    _manualOverride = null;
    notifyListeners();
  }
}
