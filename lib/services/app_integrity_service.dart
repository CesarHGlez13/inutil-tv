import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Nivel de confianza en la integridad del APK y del dispositivo.
///
/// Sigue la regla de oro **"degradar, no expulsar"**:
/// - [trusted]: firma oficial verificada (y atestación Play Integrity válida o
///   dispositivo sin GMS como cajas Android TV AOSP).
/// - [degraded]: no se pudo verificar la firma o Play Integrity falló por red /
///   ausencia de GMS; la app sigue operando pero exige validación en línea.
/// - [tampered]: discrepancia explícita de certificado o `packageName` en
///   Android (APK re-firmado o modificado). Reduce la gracia offline a `0` y
///   fuerza rechazo del servidor.
enum AppTrustLevel {
  trusted,
  degraded,
  tampered,
}

/// Estado de la atestación opcional con Google Play Integrity API.
enum PlayIntegrityStatus {
  untested,
  ok,
  gmsUnavailable,
  error,
  unsupportedPlatform,
}

/// Resultado inmutable de una solicitud de token Play Integrity.
@immutable
class PlayIntegritySnapshot {
  const PlayIntegritySnapshot({
    required this.status,
    this.token = '',
    this.reason = '',
    this.checkedAt,
  });

  static const PlayIntegritySnapshot empty = PlayIntegritySnapshot(
    status: PlayIntegrityStatus.untested,
  );

  final PlayIntegrityStatus status;
  final String token;
  final String reason;
  final DateTime? checkedAt;

  bool get hasToken => status == PlayIntegrityStatus.ok && token.isNotEmpty;
}

/// Snapshot completo de integridad en tiempo de ejecución leído desde Android.
@immutable
class AppIntegritySnapshot {
  const AppIntegritySnapshot({
    required this.packageName,
    required this.apkCertSha256,
    this.installerPackage = '',
    this.isDebuggable = false,
    this.hasGooglePlayServices = false,
    this.verifiedAt,
  });

  static const AppIntegritySnapshot empty = AppIntegritySnapshot(
    packageName: '',
    apkCertSha256: '',
  );

  final String packageName;
  final String apkCertSha256;
  final String installerPackage;
  final bool isDebuggable;
  final bool hasGooglePlayServices;
  final DateTime? verifiedAt;

  bool get hasCertificate => apkCertSha256.length == 64;
}

/// Servicio de verificación de firma del APK en tiempo de ejecución (Fase 1.1)
/// y atestación Play Integrity con degradación elegante (Fase 2.4 / 2.5).
///
/// Consulta el canal nativo `inutil_tv/app_integrity` ([InutixAppIntegrityPlugin])
/// para comparar el certificado SHA-256 real del APK instalado contra la huella
/// oficial compilada de `tubotv-release.keystore`.
class AppIntegrityService extends ChangeNotifier {
  AppIntegrityService({
    Future<AppIntegritySnapshot> Function()? snapshotLoader,
    Future<PlayIntegritySnapshot> Function(String nonce)? playIntegrityLoader,
    DateTime Function()? clock,
    String? expectedPackageName,
    String? expectedCertSha256,
    bool? isAndroidOverride,
  })  : _snapshotLoader = snapshotLoader ?? _readPlatformSnapshot,
        _playIntegrityLoader = playIntegrityLoader ?? _requestPlatformIntegrity,
        _clock = clock ?? DateTime.now,
        _expectedPackageName =
            (expectedPackageName ?? officialPackageName).trim(),
        _expectedCertSha256 =
            (expectedCertSha256 ?? officialCertSha256).trim().toLowerCase(),
        _isAndroidOverride = isAndroidOverride;

  static final AppIntegrityService instance = AppIntegrityService();

  static const MethodChannel _channel = MethodChannel(
    'inutil_tv/app_integrity',
  );

  /// Nombre de paquete oficial de Inutix TV.
  static const String officialPackageName = 'dev.cesar.tubotv';

  /// Huella SHA-256 (64 hex minúsculas) de `tubotv-release.keystore`
  /// (`CN=TuboTV, OU=Personal, O=Cesar, C=MX`).
  static const String officialCertSha256 = String.fromEnvironment(
    'INUTIX_EXPECTED_APK_CERT_SHA256',
    defaultValue:
        '00e7d8692c82722ff208f01100eae0fab868cf42372b53f6b69b506cf60765b0',
  );

  /// Número de proyecto Google Cloud (`inutil-music-app`) para Play Integrity.
  static const int googleCloudProjectNumber = 129744480084;

  static const Duration _playIntegrityCooldown = Duration(minutes: 15);
  static const Duration _playIntegrityTimeout = Duration(seconds: 4);

  final Future<AppIntegritySnapshot> Function() _snapshotLoader;
  final Future<PlayIntegritySnapshot> Function(String nonce)
      _playIntegrityLoader;
  final DateTime Function() _clock;
  final String _expectedPackageName;
  final String _expectedCertSha256;
  final bool? _isAndroidOverride;

  AppIntegritySnapshot _snapshot = AppIntegritySnapshot.empty;
  PlayIntegritySnapshot _playIntegrity = PlayIntegritySnapshot.empty;
  AppTrustLevel _trustLevel = AppTrustLevel.trusted;
  bool _verifiedOnce = false;
  bool _tamperedDetected = false;
  String _tamperReason = '';
  Future<AppTrustLevel>? _inFlightVerify;

  bool get _isAndroidPlatform =>
      _isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);

  AppIntegritySnapshot get snapshot => _snapshot;
  PlayIntegritySnapshot get playIntegrity => _playIntegrity;
  AppTrustLevel get trustLevel => _trustLevel;
  bool get isVerified => _verifiedOnce;
  String get tamperReason => _tamperReason;

  /// `false` SOLO cuando se confirmó explícitamente manipulación en Android
  /// (firma SHA-256 distinta o `packageName` alterado). Nunca produce falsos
  /// positivos en pruebas unitarias ni plataformas no-Android.
  bool get isSignatureTrusted => !_tamperedDetected;

  /// `true` si el APK fue re-firmado o reempaquetado.
  bool get isTampered => _tamperedDetected;

  /// Ejecuta (o reutiliza si ya corre) la verificación en runtime de la firma
  /// del APK instalado. Es seguro llamarlo en arranque sin bloquear el primer
  /// frame (< 15 ms en Android).
  Future<AppTrustLevel> verify({bool force = false}) {
    if (!force && _verifiedOnce && _snapshot.hasCertificate) {
      return Future<AppTrustLevel>.value(_trustLevel);
    }
    final existing = _inFlightVerify;
    if (existing != null && !force) return existing;

    final future = _verifyInternal();
    _inFlightVerify = future;
    future.whenComplete(() {
      if (identical(_inFlightVerify, future)) {
        _inFlightVerify = null;
      }
    });
    return future;
  }

  Future<AppTrustLevel> _verifyInternal() async {
    if (!_isAndroidPlatform) {
      _verifiedOnce = true;
      _tamperedDetected = false;
      _tamperReason = '';
      _trustLevel = AppTrustLevel.trusted;
      return _trustLevel;
    }

    try {
      var snap = await _snapshotLoader();
      if (!snap.hasCertificate && snap.packageName.isEmpty) {
        // Carrera breve de arranque del MethodChannel en Android.
        await Future<void>.delayed(const Duration(milliseconds: 250));
        snap = await _snapshotLoader();
      }
      _snapshot = snap;
      _verifiedOnce = true;

      final pkg = snap.packageName.trim();
      final cert = snap.apkCertSha256.trim().toLowerCase();

      if (pkg.isNotEmpty && pkg != _expectedPackageName) {
        _tamperedDetected = true;
        _tamperReason =
            'Paquete no oficial detectado ($pkg != $_expectedPackageName).';
        _trustLevel = AppTrustLevel.tampered;
        debugPrint('[AppIntegrity] TAMPERED: $_tamperReason');
        notifyListeners();
        return _trustLevel;
      }

      if (cert.length == 64 && cert != _expectedCertSha256) {
        _tamperedDetected = true;
        _tamperReason =
            'Firma del APK no coincide con el certificado oficial de Inutix TV.';
        _trustLevel = AppTrustLevel.tampered;
        debugPrint(
          '[AppIntegrity] TAMPERED: cert=${cert.substring(0, 12)}... '
          'expected=${_expectedCertSha256.substring(0, 12)}...',
        );
        notifyListeners();
        return _trustLevel;
      }

      if (cert.isEmpty || pkg.isEmpty) {
        // Degradar, no expulsar: en OEM raros donde PackageManager devuelve
        // cadena vacía no bloqueamos al usuario legítimo.
        _tamperedDetected = false;
        _tamperReason = '';
        _trustLevel = AppTrustLevel.degraded;
        notifyListeners();
        return _trustLevel;
      }

      _tamperedDetected = false;
      _tamperReason = '';
      _trustLevel = AppTrustLevel.trusted;
      notifyListeners();
      return _trustLevel;
    } catch (e) {
      debugPrint('[AppIntegrity] verify fallback (degraded): $e');
      _verifiedOnce = true;
      _tamperedDetected = false;
      _tamperReason = '';
      _trustLevel = AppTrustLevel.degraded;
      notifyListeners();
      return _trustLevel;
    }
  }

  /// Solicita un token criptográfico de Google Play Integrity vinculado a [nonce].
  ///
  /// En TV Boxes AOSP sin Google Play Services (GMS), devuelve
  /// [PlayIntegrityStatus.gmsUnavailable] inmediatamente sin lanzar errores ni
  /// bloquear el flujo de reproducción (**degradación elegante**).
  Future<PlayIntegritySnapshot> requestPlayIntegrityToken({
    required String nonce,
    bool force = false,
  }) async {
    if (!_isAndroidPlatform) {
      return const PlayIntegritySnapshot(
        status: PlayIntegrityStatus.unsupportedPlatform,
      );
    }

    final now = _clock();
    final prev = _playIntegrity;
    if (!force &&
        prev.checkedAt != null &&
        now.difference(prev.checkedAt!) < _playIntegrityCooldown &&
        (prev.status == PlayIntegrityStatus.ok ||
            prev.status == PlayIntegrityStatus.gmsUnavailable)) {
      return prev;
    }

    final cleanNonce = nonce.trim();
    if (cleanNonce.length < 16) {
      return const PlayIntegritySnapshot(
        status: PlayIntegrityStatus.error,
        reason: 'nonce_too_short',
      );
    }

    try {
      final result = await _playIntegrityLoader(cleanNonce)
          .timeout(_playIntegrityTimeout);
      _playIntegrity = PlayIntegritySnapshot(
        status: result.status,
        token: result.token,
        reason: result.reason,
        checkedAt: now,
      );
      return _playIntegrity;
    } catch (e) {
      debugPrint('[AppIntegrity] Play Integrity degraded: $e');
      _playIntegrity = PlayIntegritySnapshot(
        status: PlayIntegrityStatus.error,
        reason: e.toString(),
        checkedAt: now,
      );
      return _playIntegrity;
    }
  }

  /// Etiqueta compacta enviada en el payload de `license-ticket` para telemetría
  /// y decisiones de confianza del servidor.
  String get integrityStatusLabel {
    if (_tamperedDetected) return 'tampered';
    switch (_playIntegrity.status) {
      case PlayIntegrityStatus.ok:
        return 'play_integrity_ok';
      case PlayIntegrityStatus.gmsUnavailable:
        return 'gms_unavailable';
      case PlayIntegrityStatus.error:
        return 'play_integrity_error';
      case PlayIntegrityStatus.unsupportedPlatform:
        return 'non_android';
      case PlayIntegrityStatus.untested:
        return _trustLevel == AppTrustLevel.trusted ? 'sig_ok' : 'degraded';
    }
  }

  static Future<AppIntegritySnapshot> _readPlatformSnapshot() async {
    if (kIsWeb || !Platform.isAndroid) {
      return AppIntegritySnapshot.empty;
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getIntegrityInfo',
      );
      if (raw == null) return AppIntegritySnapshot.empty;
      return AppIntegritySnapshot(
        packageName: (raw['packageName'] as String?)?.trim() ?? '',
        apkCertSha256:
            ((raw['apkCertSha256'] as String?) ?? '').trim().toLowerCase(),
        installerPackage: (raw['installerPackage'] as String?)?.trim() ?? '',
        isDebuggable: raw['isDebuggable'] == true,
        hasGooglePlayServices: raw['hasGooglePlayServices'] == true,
        verifiedAt: DateTime.now(),
      );
    } catch (e) {
      debugPrint('[AppIntegrity] getIntegrityInfo error: $e');
      return AppIntegritySnapshot.empty;
    }
  }

  static Future<PlayIntegritySnapshot> _requestPlatformIntegrity(
    String nonce,
  ) async {
    if (kIsWeb || !Platform.isAndroid) {
      return const PlayIntegritySnapshot(
        status: PlayIntegrityStatus.unsupportedPlatform,
      );
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'requestPlayIntegrityToken',
        <String, Object>{
          'nonce': nonce,
          'cloudProjectNumber': googleCloudProjectNumber,
        },
      );
      if (raw == null) {
        return const PlayIntegritySnapshot(
          status: PlayIntegrityStatus.error,
          reason: 'null_response',
        );
      }
      final statusStr = (raw['status'] as String?)?.trim() ?? 'error';
      final token = (raw['token'] as String?)?.trim() ?? '';
      final reason = (raw['reason'] as String?)?.trim() ?? '';
      if (statusStr == 'ok' && token.isNotEmpty) {
        return PlayIntegritySnapshot(
          status: PlayIntegrityStatus.ok,
          token: token,
        );
      }
      if (statusStr == 'gms_unavailable') {
        return PlayIntegritySnapshot(
          status: PlayIntegrityStatus.gmsUnavailable,
          reason: reason,
        );
      }
      return PlayIntegritySnapshot(
        status: PlayIntegrityStatus.error,
        reason: reason.isNotEmpty ? reason : statusStr,
      );
    } on MissingPluginException {
      return const PlayIntegritySnapshot(
        status: PlayIntegrityStatus.gmsUnavailable,
        reason: 'plugin_missing',
      );
    } catch (e) {
      return PlayIntegritySnapshot(
        status: PlayIntegrityStatus.error,
        reason: e.toString(),
      );
    }
  }

  @visibleForTesting
  void setTrustStateForTest({
    required AppTrustLevel trustLevel,
    bool tampered = false,
    String tamperReason = '',
    AppIntegritySnapshot? snapshot,
    PlayIntegritySnapshot? playIntegrity,
  }) {
    _verifiedOnce = true;
    _trustLevel = trustLevel;
    _tamperedDetected = tampered || trustLevel == AppTrustLevel.tampered;
    _tamperReason = tamperReason;
    if (snapshot != null) _snapshot = snapshot;
    if (playIntegrity != null) _playIntegrity = playIntegrity;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _snapshot = AppIntegritySnapshot.empty;
    _playIntegrity = PlayIntegritySnapshot.empty;
    _trustLevel = AppTrustLevel.trusted;
    _verifiedOnce = false;
    _tamperedDetected = false;
    _tamperReason = '';
    _inFlightVerify = null;
  }
}
