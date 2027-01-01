import 'package:flutter/foundation.dart';

import 'arcade_native_retro_service.dart';
import 'tv_mode_service.dart';

/// Capacidades reales del hardware Android usadas para decidir qué consolas
/// mostrar en Inutix Arcade (regla estricta TV vs teléfono, sin selector manual).
@immutable
class ArcadeDeviceKind {
  final bool isTv;
  final double totalRamGb;
  final bool supportsVulkan;
  final int apiLevel;

  const ArcadeDeviceKind({
    required this.isTv,
    required this.totalRamGb,
    this.supportsVulkan = false,
    this.apiLevel = 0,
  });

  /// Consolas retro arcade que corren en TV Box de 1–2 GB RAM.
  static const Set<String> tvRetroConsoleIds = {
    'nes',
    'snes',
    'gb',
    'gbc',
    'md',
    'gba',
    'n64',
    'arcade',
    'ps1',
    'nds',
    'psp',
    'saturn',
    'ps2',
  };

  /// Consolas 3D modernas con core GLES real que requieren ≥4 GB RAM en TV
  /// (en teléfono Android siempre se muestran junto con todo el catálogo real).
  static const Set<String> tvHighRamConsoleIds = {
    'wii',
    'gc',
    'dc',
    '3ds',
  };

  /// Plataformas sin soporte en este motor GLES (no se exponen en la UI).
  static const Set<String> heavyConsoleIds = {
    'xbox',
    'xbox360',
    'xbox_one',
    'wiiu',
    'switch',
  };

  /// Wii / GameCube / Dreamcast / 3DS requieren al menos 4 GB de RAM en TV;
  /// en teléfono Android siempre se muestran.
  bool get canShowWii => !isTv || totalRamGb >= 4.0;

  /// Determina si una consola debe mostrarse en este dispositivo.
  /// - En TV (<4 GB RAM): SOLO las 13 retro arcade que corren en 1–2 GB.
  /// - En TV (≥4 GB RAM): añade Wii, GameCube, Dreamcast y 3DS.
  /// - En teléfono Android: muestra todas las 17 consolas reales con core y catálogo.
  bool isConsoleVisible(String consoleId) {
    final id = consoleId.toLowerCase().trim();
    if (heavyConsoleIds.contains(id)) return false;
    if (!isTv) return true;
    if (tvHighRamConsoleIds.contains(id)) return totalRamGb >= 4.0;
    return tvRetroConsoleIds.contains(id);
  }

  factory ArcadeDeviceKind.fromMap(Map<Object?, Object?> map) {
    final isTv = map['isTv'] == true;
    final rawRam = map['totalRamGb'];
    final totalRamGb = rawRam is num
        ? rawRam.toDouble()
        : (double.tryParse('${rawRam ?? ''}') ?? 0.0);
    final supportsVulkan = map['supportsVulkan'] == true;
    final apiLevel = (map['apiLevel'] as num?)?.toInt() ?? 0;
    return ArcadeDeviceKind(
      isTv: isTv,
      totalRamGb: totalRamGb < 0 ? 0.0 : totalRamGb,
      supportsVulkan: supportsVulkan,
      apiLevel: apiLevel,
    );
  }
}

/// Servicio con caché de detección real TV vs teléfono Android (sin selector manual).
class ArcadeDeviceKindService extends ChangeNotifier {
  ArcadeDeviceKindService._();
  static final ArcadeDeviceKindService instance = ArcadeDeviceKindService._();

  ArcadeDeviceKind? _cached;
  Future<ArcadeDeviceKind>? _inFlight;

  /// Estado actual (si aún no resolvió el canal nativo, usa únicamente
  /// la detección hardware de [TvModeService.detectedHardwareTv] con RAM 0 GB
  /// para nunca filtrar Wii ni consolas pesadas en TV por error).
  ArcadeDeviceKind get current =>
      _cached ??
      ArcadeDeviceKind(
        isTv: TvModeService.instance.detectedHardwareTv,
        totalRamGb: 0.0,
        supportsVulkan: false,
      );

  bool get isInitialized => _cached != null;

  Future<ArcadeDeviceKind> getDeviceKind({bool forceRefresh = false}) {
    if (!forceRefresh && _cached != null) {
      return Future<ArcadeDeviceKind>.value(_cached!);
    }
    if (!forceRefresh && _inFlight != null) {
      return _inFlight!;
    }
    final future = _fetch();
    _inFlight = future;
    return future;
  }

  Future<ArcadeDeviceKind> _fetch() async {
    try {
      final raw = await ArcadeNativeRetroService.getDeviceKindRaw();
      if (raw != null) {
        _cached = ArcadeDeviceKind.fromMap(raw);
      } else {
        _cached = ArcadeDeviceKind(
          isTv: TvModeService.instance.detectedHardwareTv,
          totalRamGb: 0.0,
          supportsVulkan: false,
        );
      }
    } catch (_) {
      _cached = ArcadeDeviceKind(
        isTv: TvModeService.instance.detectedHardwareTv,
        totalRamGb: 0.0,
        supportsVulkan: false,
      );
    } finally {
      _inFlight = null;
      notifyListeners();
    }
    return _cached!;
  }

  @visibleForTesting
  void setForTest(ArcadeDeviceKind kind) {
    _cached = kind;
    _inFlight = null;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _cached = null;
    _inFlight = null;
    notifyListeners();
  }
}
