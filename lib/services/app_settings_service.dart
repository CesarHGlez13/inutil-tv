import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/app_theme.dart';
import '../theme/inutix_seasonal_theme.dart';
import 'inutil_cloud_backup_service.dart';

/// Preferencias reales y persistentes del motor de video y apariencia de InútilTV.
/// Incluye personalización visual compartida con Inútil Music:
/// - `accent` (18 colores, por defecto Blanco Puro `#F5F7F5`)
/// - `surfaceMode` (`liquidGlass` / `transparent` / `accent`)
/// - `themeMode` (`dark` / `light` / `system`)
/// - `preferredAudioLang` (`auto` / `latino` / `sub` / `espanol`)
class AppSettingsService extends ChangeNotifier {
  AppSettingsService._();
  static final AppSettingsService instance = AppSettingsService._();

  static const _kHwAccel = 'inutiltv_hw_acceleration_v1';
  static const _kUltraBuffer = 'inutiltv_ultra_buffer_v1';
  static const _kAutoNext = 'inutiltv_auto_next_episode_v1';
  static const _kPreloadNext = 'inutiltv_preload_next_ep_v1';
  static const _kSkipIntroSec = 'inutiltv_skip_intro_sec_v1';
  static const _kAccent = 'inutiltv_appearance_accent_v3';
  static const _kSurfaceMode = 'inutiltv_appearance_surface_v3';
  static const _kThemeMode = 'inutiltv_appearance_theme_v3';
  static const _kVisualTheme = 'inutiltv_appearance_visual_theme_v1';
  static const _kShapeStyle = 'inutiltv_appearance_shape_style_v1';
  static const _kPreferredAudio = 'inutiltv_preferred_audio_lang_v1';
  static const _kAudioNormalize = 'inutiltv_audio_normalize_v1';
  static const _kSpatialAudio = 'inutiltv_spatial_audio_v1';
  static const _kSeasonalDecorations = 'inutiltv_seasonal_decorations_v1';

  bool _loaded = false;
  bool _hwAcceleration = true;
  bool _ultraBuffer = true;
  bool _autoNextEpisode = true;
  bool _preloadNextEpisode = true;
  bool _audioNormalize = false;
  bool _spatialAudio = false;
  bool _seasonalDecorationsEnabled = true;
  int _skipIntroSeconds = 85;
  String _preferredAudioLang = 'auto';

  AppAccent _accent = AppAccent.white;
  SurfaceBackgroundMode _surfaceMode = SurfaceBackgroundMode.liquidGlass;
  AppThemeMode _themeMode = AppThemeMode.dark;
  AppVisualTheme _visualTheme = AppVisualTheme.inutixOriginal;
  AppShapeStyle _shapeStyle = AppShapeStyle.organic;

  /// Notificador global para que `MainScaffold` oculte encabezado y barra
  /// flotante cuando TV en Vivo gira a horizontal en pantalla completa real.
  final ValueNotifier<bool> immersiveLandscape = ValueNotifier<bool>(false);

  bool get hwAcceleration => _hwAcceleration;
  bool get ultraBuffer => _ultraBuffer;
  bool get autoNextEpisode => _autoNextEpisode;
  bool get preloadNextEpisode => _preloadNextEpisode;
  bool get audioNormalize => _audioNormalize;
  bool get spatialAudio => _spatialAudio;
  bool get seasonalDecorationsEnabled => _seasonalDecorationsEnabled;
  SeasonalEffectMode get seasonalEffectMode => _seasonalDecorationsEnabled
      ? SeasonalEffectMode.auto
      : SeasonalEffectMode.off;
  int get skipIntroSeconds => _skipIntroSeconds;

  /// Preferencia de idioma/audio para VOD: `auto` | `latino` | `sub` | `espanol`.
  String get preferredAudioLang => _preferredAudioLang;

  AppAccent get accent => _accent;
  SurfaceBackgroundMode get surfaceMode => _surfaceMode;
  AppThemeMode get themeMode => _themeMode;
  AppVisualTheme get visualTheme => _visualTheme;
  AppShapeStyle get shapeStyle => _shapeStyle;

  /// Tamaño real del buffer para `PlayerConfiguration(bufferSize: ...)`.
  int get bufferSizeBytes => _ultraBuffer ? 64 * 1024 * 1024 : 16 * 1024 * 1024;

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    try {
      final sp = await SharedPreferences.getInstance();
      _hwAcceleration = sp.getBool(_kHwAccel) ?? true;
      _ultraBuffer = sp.getBool(_kUltraBuffer) ?? true;
      _autoNextEpisode = sp.getBool(_kAutoNext) ?? true;
      _preloadNextEpisode = sp.getBool(_kPreloadNext) ?? true;
      _audioNormalize = sp.getBool(_kAudioNormalize) ?? false;
      _spatialAudio = sp.getBool(_kSpatialAudio) ?? false;
      _seasonalDecorationsEnabled = sp.getBool(_kSeasonalDecorations) ?? true;
      _skipIntroSeconds = (sp.getInt(_kSkipIntroSec) ?? 85).clamp(30, 150);
      _accent = AppAccent.fromCode(sp.getString(_kAccent));
      _surfaceMode =
          SurfaceBackgroundMode.fromCode(sp.getString(_kSurfaceMode));
      _themeMode = AppThemeMode.fromCode(sp.getString(_kThemeMode));
      _visualTheme = AppVisualTheme.fromCode(sp.getString(_kVisualTheme));
      _shapeStyle = AppShapeStyle.fromCode(sp.getString(_kShapeStyle));
      final rawLang =
          (sp.getString(_kPreferredAudio) ?? 'auto').trim().toLowerCase();
      _preferredAudioLang =
          const {'auto', 'latino', 'sub', 'espanol'}.contains(rawLang)
              ? rawLang
              : 'auto';
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> setPreferredAudioLang(String value) async {
    final norm = value.trim().toLowerCase();
    final safe = const {'auto', 'latino', 'sub', 'espanol'}.contains(norm)
        ? norm
        : 'auto';
    if (_preferredAudioLang == safe) return;
    _preferredAudioLang = safe;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kPreferredAudio, safe);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setPreloadNextEpisode(bool value) async {
    _preloadNextEpisode = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kPreloadNext, value);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setAccent(AppAccent value) async {
    if (_accent == value) return;
    _accent = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kAccent, value.code);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setSurfaceMode(SurfaceBackgroundMode value) async {
    if (_surfaceMode == value) return;
    _surfaceMode = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kSurfaceMode, value.code);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setThemeMode(AppThemeMode value) async {
    if (_themeMode == value) return;
    _themeMode = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kThemeMode, value.code);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setVisualTheme(AppVisualTheme value) async {
    if (_visualTheme == value) return;
    _visualTheme = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kVisualTheme, value.code);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setShapeStyle(AppShapeStyle value) async {
    if (_shapeStyle == value) return;
    _shapeStyle = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kShapeStyle, value.code);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setSeasonalDecorationsEnabled(bool value) async {
    if (_seasonalDecorationsEnabled == value) return;
    _seasonalDecorationsEnabled = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kSeasonalDecorations, value);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setHwAcceleration(bool value) async {
    _hwAcceleration = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kHwAccel, value);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setUltraBuffer(bool value) async {
    _ultraBuffer = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kUltraBuffer, value);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setAutoNextEpisode(bool value) async {
    _autoNextEpisode = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kAutoNext, value);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setSkipIntroSeconds(int seconds) async {
    _skipIntroSeconds = seconds.clamp(30, 150);
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(_kSkipIntroSec, _skipIntroSeconds);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setAudioNormalize(bool value) async {
    if (_audioNormalize == value) return;
    _audioNormalize = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kAudioNormalize, value);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> setSpatialAudio(bool value) async {
    if (_spatialAudio == value) return;
    _spatialAudio = value;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kSpatialAudio, value);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }
}
