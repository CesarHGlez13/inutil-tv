import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'shared_http_pool.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../constants/app_info.dart';
import 'app_integrity_service.dart';
import 'firebase_config.dart';
import 'firebase_firestore_service.dart';
import 'inutil_wrapped_service.dart';
import 'inutix_license_ticket_service.dart';
import 'legacy_data_cleanup.dart';
import 'remote_providers_config.dart';
import 'tv_mode_service.dart';

/// Modelo de usuario unificado de la familia INÚTIL (Inútil Music + InútilTV).
///
/// Las credenciales (`idToken` / `refreshToken`) provienen exclusivamente de
/// Firebase Auth; la vigencia, rol y estado viven en Firestore `users/{uid}`
/// bajo control exclusivo del administrador.
@immutable
class InutilUser {
  const InutilUser({
    required this.uid,
    required this.email,
    this.displayName = '',
    this.idToken = '',
    this.refreshToken = '',
    this.accountExpiresAt,
    this.isActive = true,
    this.role = 'user',
    this.accountDurationDays = 30,
    this.createdAt,
    this.lastLoginAt,
    this.status = 'pending',
    this.currentPhoneDeviceId = '',
    this.currentTvDeviceId = '',
    this.currentSmartTvDeviceId = '',
    this.phoneSwitchCount = 0,
    this.phoneSwitchMonth = '',
    this.planId = '',
    this.subscriptionStatus = '',
    this.trialUsed = false,
  });

  final String uid;
  final String email;
  final String displayName;
  final String idToken;
  final String refreshToken;
  final DateTime? accountExpiresAt;
  final bool isActive;
  final String role;
  final int accountDurationDays;
  final DateTime? createdAt;
  final DateTime? lastLoginAt;

  /// Estado de licencia gestionado por el administrador:
  /// `pending` (registrado, sin vigencia) | `active` | `blocked`.
  final String status;

  /// Teléfono registrado en Inútil Music (`currentPhoneDeviceId`).
  final String currentPhoneDeviceId;

  /// Celular activo registrado en InútilTV (`currentTvDeviceId`).
  /// Se mantiene separado de `currentPhoneDeviceId` (Inútil Music) y de
  /// `currentSmartTvDeviceId` (Smart TV / TV Box) para permitir 1 celular y
  /// 1 Smart TV activos al mismo tiempo en la cuenta gratuita.
  final String currentTvDeviceId;

  /// Smart TV / Android TV / TV Box activa vinculada a esta cuenta.
  final String currentSmartTvDeviceId;

  /// Cambios de teléfono realizados en el mes en curso (Inútil Music).
  final int phoneSwitchCount;
  final String phoneSwitchMonth;

  /// Identificador de plan de suscripción activo (ej. `trial`, `inutix_monthly`,
  /// `inutix_annual`, `free_active_15d`), escrito por el webhook/servidor.
  final String planId;

  /// Estado de suscripción en `users/{uid}` (ej. `trialing`, `active`, `expired`).
  final String subscriptionStatus;

  /// Indica si la cuenta ya utilizó su prueba gratis de 3 días.
  final bool trialUsed;

  /// `true` estrictamente cuando la cuenta está en prueba gratis vigente
  /// (`subscriptionStatus == 'trialing'` o `planId == 'trial'`).
  /// Cuentas existentes en `free_active_15d` (o sin trial) devuelven `false`.
  bool get isTrialing {
    if (isAdmin || isPermanent) return false;
    final sub = subscriptionStatus.trim().toLowerCase();
    final pid = planId.trim().toLowerCase();
    if (sub != 'trialing' && pid != 'trial') return false;
    if (status != 'active' || !isActive || isExpired) return false;
    return true;
  }

  /// Días restantes de la prueba gratis (redondeo hacia arriba, mínimo 1 mientras siga vigente).
  int get trialDaysRemaining {
    if (accountExpiresAt == null) return 0;
    final diff = accountExpiresAt!.difference(DateTime.now());
    if (diff.isNegative) return 0;
    final days = (diff.inSeconds / 86400).ceil();
    return days < 1 ? 1 : days;
  }

  /// Fecha corta `DD/MM` del vencimiento de la prueba gratis.
  String get trialExpiryShortLabel {
    final dt = accountExpiresAt?.toLocal();
    if (dt == null) return '';
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    return '$dd/$mm';
  }

  /// Administrador solo por rol (Firebase Auth/Firestore). Ya no se decide
  /// por UID ni por correo hardcodeados: conocer el correo no es un secreto.
  bool get isAdmin => role == 'admin';

  /// Licencia Premium Permanente (año 2090 en adelante o rol admin).
  bool get isPermanent =>
      isAdmin || (accountExpiresAt != null && accountExpiresAt!.year >= 2090);

  /// Estado de expiración: administradores y permanentes nunca expiran.
  bool get isExpired {
    if (isAdmin || isPermanent) return false;
    if (accountExpiresAt == null) return true;
    return DateTime.now().isAfter(accountExpiresAt!);
  }

  /// Días restantes de vigencia.
  int get daysRemaining {
    if (isAdmin || isPermanent) return 9999;
    if (accountExpiresAt == null) return 0;
    final diff = accountExpiresAt!.difference(DateTime.now()).inDays;
    return diff > 0 ? diff : 0;
  }

  /// Indica si la licencia es válida para reproducir contenido.
  bool get licenseValid {
    if (isAdmin) return true;
    return isActive && status == 'active' && !isExpired;
  }

  bool get hasAnyBoundDevice =>
      currentPhoneDeviceId.isNotEmpty ||
      currentTvDeviceId.isNotEmpty ||
      currentSmartTvDeviceId.isNotEmpty;

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'email': email,
        'displayName': displayName,
        'idToken': idToken,
        'refreshToken': refreshToken,
        'accountExpiresAt': accountExpiresAt?.toIso8601String(),
        'isActive': isActive,
        'role': role,
        'accountDurationDays': accountDurationDays,
        'createdAt': createdAt?.toIso8601String(),
        'lastLoginAt': lastLoginAt?.toIso8601String(),
        'status': status,
        'currentPhoneDeviceId': currentPhoneDeviceId,
        'currentTvDeviceId': currentTvDeviceId,
        'currentSmartTvDeviceId': currentSmartTvDeviceId,
        'phoneSwitchCount': phoneSwitchCount,
        'phoneSwitchMonth': phoneSwitchMonth,
        'planId': planId,
        'subscriptionStatus': subscriptionStatus,
        'trialUsed': trialUsed,
      };

  factory InutilUser.fromJson(Map<String, dynamic> json) {
    return InutilUser(
      uid: json['uid'] as String? ?? '',
      email: json['email'] as String? ?? '',
      displayName: json['displayName'] as String? ?? '',
      idToken: json['idToken'] as String? ?? '',
      refreshToken: json['refreshToken'] as String? ?? '',
      accountExpiresAt: json['accountExpiresAt'] != null
          ? DateTime.tryParse(json['accountExpiresAt'].toString())
          : null,
      isActive: json['isActive'] as bool? ?? true,
      role: json['role'] as String? ?? 'user',
      accountDurationDays: (json['accountDurationDays'] as num?)?.toInt() ?? 30,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString())
          : null,
      lastLoginAt: json['lastLoginAt'] != null
          ? DateTime.tryParse(json['lastLoginAt'].toString())
          : null,
      status: json['status'] as String? ?? 'pending',
      currentPhoneDeviceId: json['currentPhoneDeviceId'] as String? ?? '',
      currentTvDeviceId: json['currentTvDeviceId'] as String? ?? '',
      currentSmartTvDeviceId: json['currentSmartTvDeviceId'] as String? ?? '',
      phoneSwitchCount: (json['phoneSwitchCount'] as num?)?.toInt() ?? 0,
      phoneSwitchMonth: json['phoneSwitchMonth'] as String? ?? '',
      planId: json['planId'] as String? ?? '',
      subscriptionStatus: json['subscriptionStatus'] as String? ?? '',
      trialUsed: json['trialUsed'] as bool? ?? false,
    );
  }

  InutilUser copyWith({
    String? displayName,
    String? idToken,
    String? refreshToken,
    DateTime? accountExpiresAt,
    bool clearAccountExpiresAt = false,
    bool? isActive,
    String? role,
    int? accountDurationDays,
    DateTime? createdAt,
    DateTime? lastLoginAt,
    String? status,
    String? currentPhoneDeviceId,
    String? currentTvDeviceId,
    String? currentSmartTvDeviceId,
    int? phoneSwitchCount,
    String? phoneSwitchMonth,
    String? planId,
    String? subscriptionStatus,
    bool? trialUsed,
  }) {
    return InutilUser(
      uid: uid,
      email: email,
      displayName: displayName ?? this.displayName,
      idToken: idToken ?? this.idToken,
      refreshToken: refreshToken ?? this.refreshToken,
      accountExpiresAt: clearAccountExpiresAt
          ? null
          : (accountExpiresAt ?? this.accountExpiresAt),
      isActive: isActive ?? this.isActive,
      role: role ?? this.role,
      accountDurationDays: accountDurationDays ?? this.accountDurationDays,
      createdAt: createdAt ?? this.createdAt,
      lastLoginAt: lastLoginAt ?? this.lastLoginAt,
      status: status ?? this.status,
      currentPhoneDeviceId: currentPhoneDeviceId ?? this.currentPhoneDeviceId,
      currentTvDeviceId: currentTvDeviceId ?? this.currentTvDeviceId,
      currentSmartTvDeviceId:
          currentSmartTvDeviceId ?? this.currentSmartTvDeviceId,
      phoneSwitchCount: phoneSwitchCount ?? this.phoneSwitchCount,
      phoneSwitchMonth: phoneSwitchMonth ?? this.phoneSwitchMonth,
      planId: planId ?? this.planId,
      subscriptionStatus: subscriptionStatus ?? this.subscriptionStatus,
      trialUsed: trialUsed ?? this.trialUsed,
    );
  }
}

/// Servicio integral de autenticación y administración Firebase para InútilTV.
///
/// Comparte cuentas, roles y licencias en tiempo real con Inútil Music sobre
/// el mismo proyecto Firebase (`inutil-music-app`):
///   * Autenticación REAL contra Firebase Auth (Identity Toolkit REST v1).
///   * Tokens guardados en `flutter_secure_storage` (fallback seguro a prefs).
///   * Licencias y roles gobernados por Firestore `users/{uid}` y sus reglas.
class InutilAuthService extends ChangeNotifier {
  InutilAuthService._() {
    FirebaseConfig.activeSessionTokenProvider =
        () => _currentUser?.idToken ?? '';
  }
  static final InutilAuthService instance = InutilAuthService._();

  static const _storageUserKey = 'inutil_tv_auth_user_v3';
  static const _storageDeviceIdKey = 'inutil_tv_device_id_v3';
  static const _storageSessionKey = 'inutil_tv_auth_session_v3';
  static const _storageUsersCacheKey = 'inutil_tv_users_cache_v3';
  static const _storageLastValidatedKey = 'inutil_tv_last_validated_v3';

  // Claves legadas de la autenticación local antigua (se purgan al migrar).
  static const _legacySessionKey = 'inutiltv_auth_session';
  static const _legacyLicensesKey = 'inutiltv_custom_licenses';

  /// Correos del administrador fundador (misma identidad verificada por las
  /// reglas de Firestore de la familia Inútil). No son credenciales: Firebase
  /// Auth o Google Sign-In siguen exigiendo la autenticación real.
  static const String bootstrapAdminEmail = 'cesar@inutilmusic.com';
  static const Set<String> bootstrapAdminEmails = {
    'cesar@inutilmusic.com',
    'humbertoglez96@gmail.com',
    'cesarmaster133@gmail.com',
  };

  static bool isBootstrapAdminEmail(String email) =>
      bootstrapAdminEmails.contains(email.trim().toLowerCase());

  /// Ventana de gracia sin validación en línea (Fase 1.4: reducida de 72 h a 24 h).
  static const Duration offlineGrace = Duration(hours: 24);

  /// Gracia efectiva en tiempo de ejecución: `0` si se detectó manipulación de
  /// firma del APK (obliga validación inmediata contra el servidor).
  Duration get effectiveOfflineGrace =>
      AppIntegrityService.instance.isSignatureTrusted
          ? offlineGrace
          : Duration.zero;

  /// Política de inactividad compartida con Inútil Music (`app_config/inactivity_policy`).
  static const int defaultInactivityDays = 15;
  static const int _minInactivityDays = 2;
  static const int _maxInactivityDays = 365;
  static const Duration _heartbeatThrottle = Duration(hours: 1);

  /// Decide si una cuenta gratuita debe quedar en pausa por inactividad.
  static int? inactivityPauseDays({
    required DateTime? lastActiveAt,
    required bool exempt,
    required bool enabled,
    required int thresholdDays,
    required DateTime now,
  }) {
    if (!enabled || exempt || lastActiveAt == null) return null;
    final days = now.difference(lastActiveAt).inDays;
    return days >= thresholdDays ? days : null;
  }

  /// Cambios mensuales de teléfono permitidos (compartido con Inútil Music).
  static const int maxMonthlyPhoneSwitches = 3;

  static const Duration _validateInterval = Duration(minutes: 15);
  static const Duration _secureTimeout = Duration(seconds: 3);

  @visibleForTesting
  static bool testSkipOnlineValidation = false;

  bool get isOnlineValidationDisabled => testSkipOnlineValidation;

  @visibleForTesting
  void testSeedLicenseValidation(DateTime validatedAt) {
    _lastValidatedAt = validatedAt;
  }

  static const FlutterSecureStorage _secure = FlutterSecureStorage(
    aOptions:
        AndroidOptions(resetOnError: true, migrateOnAlgorithmChange: true),
    wOptions: WindowsOptions(useBackwardCompatibility: false),
  );

  InutilUser? _currentUser;
  String? _deviceId;
  String? _deviceName;
  String? _devicePlatform;
  DateTime? _lastValidatedAt;
  Timer? _validateTimer;
  bool _validating = false;
  bool _initialized = false;
  bool _lastRefreshDefinitiveFailure = false;
  String _kickedOutReason = '';
  bool _inactivityPolicyEnabled = true;
  int _inactivityPolicyDays = defaultInactivityDays;
  bool _inactivityPaused = false;
  int _inactiveDays = 0;
  DateTime? _lastHeartbeatAt;

  InutilUser? get currentUser => _currentUser;
  bool get isInitialized => _initialized;
  bool get isAuthenticated => _currentUser != null;
  bool get isKickedOut => _kickedOutReason.isNotEmpty;
  String get kickedOutReason => _kickedOutReason;
  DateTime? get lastValidatedAt => _lastValidatedAt;
  bool get isInactivityPaused => _inactivityPaused;
  int get inactiveDays => _inactiveDays;
  int get inactivityPolicyDays => _inactivityPolicyDays;

  String get deviceId => _deviceId ?? 'unknown_device';
  String get deviceName => _deviceName ?? 'Inutix TV Client';
  String get devicePlatform => _devicePlatform ?? 'generic';

  @visibleForTesting
  InutixLicenseTicketService? ticketServiceOverrideForTest;

  InutixLicenseTicketService get _ticketService =>
      ticketServiceOverrideForTest ?? InutixLicenseTicketService.instance;

  /// Acceso al servicio de pases de licencia firmados por servidor (Nivel 2).
  InutixLicenseTicketService get licenseTicket => _ticketService;

  /// Control estricto de acceso (Gatekeeper):
  /// sesión válida + sin expulsión + sin pausa de inactividad + sin rechazo
  /// explícito del servidor + (admin O licencia vigente).
  bool get isAccessAllowed =>
      _currentUser != null &&
      _kickedOutReason.isEmpty &&
      !_inactivityPaused &&
      !_ticketService.hasServerRejection &&
      (_currentUser!.isAdmin || _currentUser!.licenseValid);

  /// `true` si además la validación remota (y el pase Nivel 2 offline) están vigentes.
  bool get canPlay => _currentUser != null && _licenseFresh();

  /// `true` solo si la cuenta y el pase criptográfico ES256 firmado por el
  /// servidor autorizan streaming en línea (ventana de 24 h en modo estricto).
  bool get canStreamOnline {
    final user = _currentUser;
    if (user == null || !_licenseFresh()) return false;
    if (testSkipOnlineValidation) return true;
    return _ticketService.isOnlineStreamingAuthorized(
      uid: user.uid,
      deviceId: deviceId,
    );
  }

  /// Explicación legible del estado de bloqueo.
  String get blockedReason {
    final user = _currentUser;
    if (user == null) return 'Inicia sesión para ver Inutix TV.';
    if (_ticketService.hasServerRejection) {
      return _ticketService.lastServerRejectionMessage;
    }
    if (_kickedOutReason.isNotEmpty) return _kickedOutReason;
    if (!user.isAdmin && user.status == 'pending') {
      return 'Tu cuenta está registrada pero pendiente de aprobación. '
          'El administrador debe activar tu vigencia.';
    }
    if (!user.isAdmin && (!user.isActive || user.status == 'blocked')) {
      return 'Tu cuenta fue suspendida por el administrador.';
    }
    if (user.isExpired) {
      return 'Tu vigencia terminó. Solicita al administrador una renovación.';
    }
    if (!_tvSessionOk(user)) {
      return _isSmartTvSlot
          ? 'Otro dispositivo (Smart TV) tomó el control de esta cuenta en Inutix TV. '
              'Tu cuenta incluye 1 celular y 1 Smart TV a la vez.'
          : 'Otro dispositivo (celular) tomó el control de esta cuenta en Inutix TV. '
              'Tu cuenta incluye 1 celular y 1 Smart TV a la vez.';
    }
    if (!_licenseFresh()) {
      if (!AppIntegrityService.instance.isSignatureTrusted) {
        return 'Versión no oficial de Inutix TV detectada. Instala el APK oficial.';
      }
      if (!testSkipOnlineValidation &&
          InutixLicenseTicketService.instance.isStrictEnforcementActive &&
          !InutixLicenseTicketService.instance.isOfflinePlaybackAuthorized(
            uid: user.uid,
            deviceId: deviceId,
          )) {
        return 'Conéctate a internet para validar tu licencia oficial en el servidor.';
      }
      return 'Necesitas conexión a internet para validar tu licencia '
          '(última validación hace más de 24 horas).';
    }
    return '';
  }

  /// Cada cuenta gratuita permite **1 celular** (`currentTvDeviceId`) y
  /// **1 Smart TV / TV Box** (`currentSmartTvDeviceId`) activos a la vez.
  bool get _isSmartTvSlot => TvModeService.instance.isTv;

  bool _tvSessionOk(InutilUser user) {
    if (user.isAdmin) return true;
    final bound =
        _isSmartTvSlot ? user.currentSmartTvDeviceId : user.currentTvDeviceId;
    return bound.isEmpty || bound == _deviceId;
  }

  bool _licenseFresh() {
    final user = _currentUser;
    if (user == null) return false;
    if (!user.licenseValid) return false;
    if (_inactivityPaused) return false;
    if (!_tvSessionOk(user)) return false;
    if (_ticketService.hasServerRejection) return false;
    if (!testSkipOnlineValidation &&
        _ticketService.isStrictEnforcementActive &&
        !_ticketService.isOfflinePlaybackAuthorized(
          uid: user.uid,
          deviceId: deviceId,
        )) {
      return false;
    }
    if (user.isAdmin) {
      return AppIntegrityService.instance.isSignatureTrusted ||
          testSkipOnlineValidation;
    }
    final validated = _lastValidatedAt;
    if (validated == null) return false;
    final grace = effectiveOfflineGrace;
    if (grace == Duration.zero) return false;
    return DateTime.now().difference(validated) <= grace;
  }

  // ---------------------------------------------------------------------------
  // 1. ARRANQUE Y PERSISTENCIA DE SESIÓN
  // ---------------------------------------------------------------------------
  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();

    // Purga de claves locales antiguas (antes de Firebase)
    await _migrateLegacy(prefs);

    // 1. Identificación única de dispositivo
    _deviceId = prefs.getString(_storageDeviceIdKey);
    if (_deviceId == null || _deviceId!.isEmpty) {
      _deviceId = const Uuid().v4();
      await prefs.setString(_storageDeviceIdKey, _deviceId!);
    }

    if (Platform.isAndroid) {
      _devicePlatform = 'android';
      _deviceName = 'Android / TV';
    } else if (Platform.isLinux) {
      _devicePlatform = 'linux';
      _deviceName = 'PC Linux';
    } else if (Platform.isWindows) {
      _devicePlatform = 'windows';
      _deviceName = 'PC Windows';
    } else {
      _devicePlatform = 'desktop';
      _deviceName = 'Desktop';
    }

    final savedValidated = prefs.getString(_storageLastValidatedKey);
    if (savedValidated != null) {
      _lastValidatedAt = DateTime.tryParse(savedValidated);
    }

    unawaited(AppIntegrityService.instance.verify());
    await _ticketService.initialize();

    // 2. Restaurar sesión desde almacenamiento seguro (o fallback prefs)
    final sessionJson = await _readSecure(prefs, _storageSessionKey);
    if (sessionJson != null) {
      try {
        final map = jsonDecode(sessionJson) as Map<String, dynamic>;
        final snap = prefs.getString(_storageUserKey);
        var user = snap != null
            ? InutilUser.fromJson(jsonDecode(snap) as Map<String, dynamic>)
            : InutilUser.fromJson({
                'uid': map['uid'] ?? '',
                'email': map['email'] ?? '',
              });
        user = user.copyWith(
          idToken: map['idToken'] as String? ?? user.idToken,
          refreshToken: map['refreshToken'] as String? ?? user.refreshToken,
        );
        if (isBootstrapAdminEmail(user.email)) {
          user = user.copyWith(
            role: 'admin',
            status: 'active',
            isActive: true,
            accountExpiresAt: user.accountExpiresAt ?? DateTime(2099, 12, 31),
          );
        }
        _currentUser = user;
      } catch (e) {
        debugPrint('[InutilAuth] Error decodificando sesión guardada: $e');
        await _clearSession(prefs);
      }
    }

    if (_currentUser != null && !testSkipOnlineValidation) {
      final fresh = await _ensureFreshIdToken(force: true);
      if (!fresh && _lastRefreshDefinitiveFailure) {
        await _clearSession(prefs);
      }
    }

    _initialized = true;
    if (_currentUser != null) {
      await _notifyWrappedAccountSwitch();
      // Registra este equipo en `devices/<deviceId>` (antes la TV solo
      // reclamaba la ranura por QR y el panel veía 0 dispositivos).
      unawaited(registerDevice());
    }
    notifyListeners();

    if (_currentUser == null) return;

    // 3. Refrescar idToken y validar licencia contra Firestore
    if (testSkipOnlineValidation) {
      await _ensureFreshIdToken();
    }
    unawaited(_validateSession(reason: 'arranque'));
    if (!testSkipOnlineValidation) _startValidationTimer();
  }

  /// Escribe `users/<uid>/devices/<deviceId>` con heartbeat `lastSeenMs`.
  /// El relay (device_presence_summary / panel_user_360) lee esta colección;
  /// sin esto, una TV que nunca emparejó por QR no aparecía en Admin.
  Future<void> registerDevice() async {
    final uid = _currentUser?.uid;
    if (uid == null || uid.isEmpty || _deviceId == null || _deviceId!.isEmpty) {
      return;
    }
    try {
      await InutilFirestoreService.instance.setDocument(
        'users/$uid/devices/$_deviceId',
        {
          'deviceId': _deviceId,
          'name': _deviceName,
          'platform': _devicePlatform,
          'appVersion': AppInfo.appVersion,
          'isOnline': true,
          'lastSeenMs': DateTime.now().millisecondsSinceEpoch,
        },
        merge: true,
      );
    } catch (e) {
      debugPrint('[InutilAuth] registerDevice: $e');
    }
  }

  void _startValidationTimer() {
    _validateTimer?.cancel();
    _validateTimer = Timer.periodic(_validateInterval, (_) {
      unawaited(_validateSession(reason: 'temporizador'));
    });
  }

  DateTime _lastNetworkRevalidateAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Revalida la licencia al volver a primer plano.
  Future<void> onAppResumed() async {
    if (_currentUser == null) return;
    unawaited(AppIntegrityService.instance.verify());
    await _ensureFreshIdToken();
    await _validateSession(reason: 'reanudada');
  }

  /// Revalida la licencia en línea ante cambios de red / proxy / túnel VPN
  /// (Fase 1.4), con enfriamiento de 10 s para evitar tormentas de red.
  Future<void> onNetworkChanged() async {
    if (_currentUser == null || testSkipOnlineValidation) return;
    final now = DateTime.now();
    if (now.difference(_lastNetworkRevalidateAt) <
        const Duration(seconds: 10)) {
      return;
    }
    _lastNetworkRevalidateAt = now;
    await _ensureFreshIdToken();
    await _validateSession(reason: 'cambio_red');
  }

  Future<void> _migrateLegacy(SharedPreferences prefs) async {
    if (prefs.containsKey(_legacySessionKey)) {
      await prefs.remove(_legacySessionKey);
    }
    if (prefs.containsKey(_legacyLicensesKey)) {
      await prefs.remove(_legacyLicensesKey);
    }
  }

  Future<String?> _readSecure(SharedPreferences prefs, String key) async {
    try {
      final v = await _secure.read(key: key).timeout(_secureTimeout);
      if (v != null && v.isNotEmpty) return v;
    } catch (e) {
      debugPrint('[InutilAuth] SecureStorage no disponible ($e); usando prefs');
    }
    return prefs.getString(key);
  }

  Future<void> _writeSecure(
    SharedPreferences prefs,
    String key,
    String value,
  ) async {
    try {
      await _secure.write(key: key, value: value).timeout(_secureTimeout);
      await prefs.remove(key);
    } catch (e) {
      debugPrint('[InutilAuth] SecureStorage falló ($e); espejando en prefs');
      await prefs.setString(key, value);
    }
  }

  Future<void> _deleteSecure(SharedPreferences prefs, String key) async {
    try {
      await _secure.delete(key: key).timeout(_secureTimeout);
    } catch (_) {}
    await prefs.remove(key);
  }

  String? _lastWrappedUid;

  /// Avisa a `InutilTvWrappedService` cuando cambia la cuenta en este equipo
  /// (ejecutando antes `InutilTvLegacyDataCleanup` una sola vez por cuenta) para
  /// cancelar timers pendientes y aislar memoria y claves locales por `uid`.
  Future<void> _notifyWrappedAccountSwitch() async {
    final uid = _currentUser?.uid.trim() ?? '';
    if (_lastWrappedUid != null && uid == _lastWrappedUid) return;
    if (_lastWrappedUid == null && uid.isEmpty) {
      _lastWrappedUid = '';
      return;
    }
    _lastWrappedUid = uid;
    if (uid.isNotEmpty) {
      await InutilTvLegacyDataCleanup.instance.runOnce(uid: uid);
    }
    await InutilTvWrappedService.instance.onAccountSwitch();
  }

  Future<void> _clearSession(SharedPreferences prefs) async {
    await _deleteSecure(prefs, _storageSessionKey);
    await prefs.remove(_storageUserKey);
    await prefs.remove(_storageLastValidatedKey);
    await _ticketService.clear();
    _currentUser = null;
    _lastValidatedAt = null;
    await _notifyWrappedAccountSwitch();
    notifyListeners();
  }

  Future<void> _saveSession() async {
    final user = _currentUser;
    if (user == null) return;
    final prefs = await SharedPreferences.getInstance();
    await _writeSecure(
      prefs,
      _storageSessionKey,
      jsonEncode({
        'uid': user.uid,
        'email': user.email,
        'idToken': user.idToken,
        'refreshToken': user.refreshToken,
        'savedAt': DateTime.now().toIso8601String(),
      }),
    );
    await prefs.setString(_storageUserKey, jsonEncode(user.toJson()));
    if (_lastValidatedAt != null) {
      await prefs.setString(
        _storageLastValidatedKey,
        _lastValidatedAt!.toIso8601String(),
      );
    }
    await _notifyWrappedAccountSwitch();
  }

  // ---------------------------------------------------------------------------
  // 2. FIREBASE AUTH REST (Identity Toolkit v1)
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> _authPost(
    String path,
    Map<String, dynamic> body,
  ) async {
    final url = Uri.parse(
        '${FirebaseConfig.authBaseUrl}/$path?${FirebaseConfig.keyParam}');
    final response = await SharedHttpPool.metadata.client
        .post(
          url,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    }
    final decoded = _tryDecode(response.body);
    final message =
        decoded['error']?['message']?.toString() ?? 'Error de autenticación';
    throw Exception(_mapAuthError(message));
  }

  static Map<String, dynamic> _tryDecode(String body) {
    try {
      return jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  /// Intercambio público de `refreshToken` por un `idToken` nuevo (útil tras 401).
  Future<bool> ensureFreshIdToken({bool force = false}) =>
      _ensureFreshIdToken(force: force);

  /// `true` cuando un token pertenece a la autenticación nativa de Inutix Relay
  /// (`inutix_ses_*` / `inutix_ref_*`) y no a Firebase Auth REST.
  static bool isInutixToken(String token) => token.trim().startsWith('inutix_');

  /// Hook opcional para pruebas unitarias de refresco de sesión Inutix.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String refreshToken)?
      inutixRefreshOverrideForTest;

  static List<String> _inutixAuthBaseCandidates() {
    final bases = <String>[];
    if (FirebaseConfig.relayUsable && FirebaseConfig.relayHost.isNotEmpty) {
      bases.add(
        'http://${FirebaseConfig.relayHost}:${FirebaseConfig.relayPort}',
      );
    }
    final cloudHost = FirebaseConfig.cloudRelayHost.trim().isNotEmpty
        ? FirebaseConfig.cloudRelayHost.trim()
        : 'api.inutix.com';
    final cloudBase = 'https://$cloudHost';
    if (!bases.contains(cloudBase)) {
      bases.add(cloudBase);
    }
    return bases;
  }

  static bool _lastInutixRefreshDefinitiveFailure = false;

  /// Intercambia un `inutix_ref_*` contra `POST /auth/refresh` de Inutix Relay
  /// (probando primero relay LAN si está disponible y luego `api.inutix.com`).
  static Future<Map<String, dynamic>?> _exchangeInutixRefreshToken(
    String refreshToken,
  ) async {
    _lastInutixRefreshDefinitiveFailure = false;
    final override = inutixRefreshOverrideForTest;
    if (override != null) {
      final res = await override(refreshToken);
      if (res == null) {
        _lastInutixRefreshDefinitiveFailure = true;
      }
      return res;
    }
    for (final base in _inutixAuthBaseCandidates()) {
      final isLan = base.startsWith('http://');
      try {
        final res = await SharedHttpPool.metadata.client
            .post(
              Uri.parse('$base/auth/refresh'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'refreshToken': refreshToken}),
            )
            .timeout(Duration(seconds: isLan ? 4 : 10));
        if (res.statusCode == 200) {
          final decoded = _tryDecode(res.body);
          final idToken = (decoded['idToken'] as String? ?? '').trim();
          if (idToken.isNotEmpty) return decoded;
        }
        // Si respondió 401/403 definitivo (token revocado/inválido), no insistir.
        if (res.statusCode == 401 || res.statusCode == 403) {
          _lastInutixRefreshDefinitiveFailure = true;
          return null;
        }
      } catch (e) {
        debugPrint('[InutilAuth] /auth/refresh fallo en $base: $e');
      }
    }
    return null;
  }

  /// Recupera el `uid` desde `GET /v1/auth/license-check` cuando la TV recibió
  /// un token Inutix sin `uidHint`.
  static Future<String> _lookupInutixUid(String idToken) async {
    for (final base in _inutixAuthBaseCandidates()) {
      final isLan = base.startsWith('http://');
      try {
        final res = await SharedHttpPool.metadata.client.get(
          Uri.parse('$base/v1/auth/license-check'),
          headers: {'Authorization': 'Bearer $idToken'},
        ).timeout(Duration(seconds: isLan ? 4 : 8));
        if (res.statusCode == 200) {
          final decoded = _tryDecode(res.body);
          final uid = (decoded['uid'] as String? ?? '').trim();
          if (uid.isNotEmpty && uid != 'admin') return uid;
        }
      } catch (_) {}
    }
    return '';
  }

  /// Intercambio de `refreshToken` por un `idToken` nuevo.
  Future<bool> _ensureFreshIdToken({bool force = false}) async {
    _lastRefreshDefinitiveFailure = false;
    final user = _currentUser;
    if (user == null || user.refreshToken.isEmpty) return false;
    if (testSkipOnlineValidation) {
      if (isInutixToken(user.idToken)) return true;
      return _idTokenValid(user.idToken);
    }

    // Sesiones nativas Inutix (`inutix_ses_*` / `inutix_ref_*`): vigencia de
    // 30 días en el servidor propio y refresco vía `/auth/refresh` (nunca
    // contra `securetoken.googleapis.com`).
    if (isInutixToken(user.idToken) || isInutixToken(user.refreshToken)) {
      if (!force && user.idToken.startsWith('inutix_ses_')) return true;
      if (!isInutixToken(user.refreshToken)) return false;
      final refreshed = await _exchangeInutixRefreshToken(user.refreshToken);
      if (refreshed == null) {
        _lastRefreshDefinitiveFailure = _lastInutixRefreshDefinitiveFailure;
        return false;
      }
      final idToken = (refreshed['idToken'] as String? ?? '').trim();
      if (idToken.isEmpty) return false;
      _lastRefreshDefinitiveFailure = false;
      _currentUser = user.copyWith(
        idToken: idToken,
        refreshToken:
            (refreshed['refreshToken'] as String?) ?? user.refreshToken,
      );
      await _saveSession();
      notifyListeners();
      return true;
    }

    if (!force && _idTokenValid(user.idToken)) return true;
    try {
      final url = Uri.parse(
        '${FirebaseConfig.secureTokenUrl}?${FirebaseConfig.keyParam}',
      );
      final response = await SharedHttpPool.metadata.client
          .post(
            url,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'grant_type': 'refresh_token',
              'refresh_token': user.refreshToken,
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) {
        if (response.statusCode == 401 || response.statusCode == 403) {
          _lastRefreshDefinitiveFailure = true;
        }
        return false;
      }
      final data = _tryDecode(response.body);
      final idToken = data['id_token'] as String? ?? '';
      if (idToken.isEmpty) return false;
      _lastRefreshDefinitiveFailure = false;
      _currentUser = user.copyWith(
        idToken: idToken,
        refreshToken: (data['refresh_token'] as String?) ?? user.refreshToken,
      );
      await _saveSession();
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('[InutilAuth] Fallo refrescando idToken: $e');
      return false;
    }
  }

  static bool _idTokenValid(String idToken) {
    if (idToken.isEmpty) return false;
    try {
      final parts = idToken.split('.');
      if (parts.length < 2) return false;
      final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      ) as Map<String, dynamic>;
      final exp = (payload['exp'] as num?)?.toInt() ?? 0;
      return exp - DateTime.now().millisecondsSinceEpoch ~/ 1000 > 60;
    } catch (_) {
      return false;
    }
  }

  /// Registro de usuario con Correo y Contraseña (Firebase Auth real).
  /// El alta queda en `status: 'pending'` hasta que el Administrador la active.
  Future<InutilUser> register({
    required String email,
    required String password,
    String? displayName,
  }) async {
    final trimmedEmail = email.trim().toLowerCase();
    if (trimmedEmail.isEmpty || password.length < 6) {
      throw Exception(
        'El correo y la contraseña (mínimo 6 caracteres) son obligatorios.',
      );
    }

    final data = await _authPost('accounts:signUp', {
      'email': trimmedEmail,
      'password': password,
      'returnSecureToken': true,
    });

    final user = InutilUser(
      uid: data['localId'] as String,
      email: trimmedEmail,
      displayName: displayName?.trim().isNotEmpty == true
          ? displayName!.trim()
          : trimmedEmail.split('@').first,
      idToken: data['idToken'] as String? ?? '',
      refreshToken: data['refreshToken'] as String? ?? '',
      accountExpiresAt: null,
      isActive: false,
      status: 'pending',
      accountDurationDays: 0,
      createdAt: DateTime.now(),
      lastLoginAt: DateTime.now(),
    );

    _currentUser = user;
    _kickedOutReason = '';
    await _saveSession();
    await _bootstrapSession(createIfMissing: true);
    if (!testSkipOnlineValidation) _startValidationTimer();
    notifyListeners();
    return _currentUser!;
  }

  /// Inicio de sesión con Correo y Contraseña (Firebase Auth real).
  Future<InutilUser> signIn({
    required String email,
    required String password,
  }) async {
    final trimmedEmail = email.trim().toLowerCase();

    final data = await _authPost('accounts:signInWithPassword', {
      'email': trimmedEmail,
      'password': password,
      'returnSecureToken': true,
    });

    final user = InutilUser(
      uid: data['localId'] as String,
      email: trimmedEmail,
      displayName: (data['displayName'] as String?)?.isNotEmpty == true
          ? data['displayName'] as String
          : trimmedEmail.split('@').first,
      idToken: data['idToken'] as String? ?? '',
      refreshToken: data['refreshToken'] as String? ?? '',
      accountExpiresAt: null,
      isActive: false,
      status: 'pending',
      accountDurationDays: 0,
      createdAt: DateTime.now(),
      lastLoginAt: DateTime.now(),
    );

    _currentUser = user;
    _kickedOutReason = '';
    await _saveSession();
    await _bootstrapSession(createIfMissing: true);
    if (!testSkipOnlineValidation) _startValidationTimer();
    notifyListeners();
    return _currentUser!;
  }

  /// Inicio de sesión o registro con cuenta de Google (Google Sign-In nativo
  /// + intercambio `accounts:signInWithIdp` contra Firebase Auth REST).
  ///
  /// Los usuarios nuevos con Google entran igualmente al flujo de control de
  /// vigencia (`status: 'pending'`) hasta que el administrador les conceda
  /// acceso, salvo los correos fundadores en [bootstrapAdminEmails].
  Future<InutilUser?> signInWithGoogle() async {
    final googleSignIn = GoogleSignIn(
      scopes: const ['email', 'profile'],
      serverClientId: FirebaseConfig.googleWebClientId,
    );

    GoogleSignInAccount? account;
    try {
      account = await googleSignIn.signIn();
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('ApiException: 10')) {
        throw Exception(
          'Configuración OAuth de Google (código 10). Verifica que estés usando el APK oficial firmado.',
        );
      }
      if (msg.contains('ApiException: 7') || msg.contains('network')) {
        throw Exception(
            'Sin conexión a internet para iniciar sesión con Google.');
      }
      if (msg.contains('MissingPluginException') ||
          msg.contains('not available')) {
        throw Exception(
          'Este equipo no tiene Google Play Services. Inicia sesión con correo y contraseña.',
        );
      }
      throw Exception('No se pudo conectar con Google: $msg');
    }

    // Usuario canceló el selector de cuenta de Google.
    if (account == null) return null;

    final googleAuth = await account.authentication;
    final googleIdToken = googleAuth.idToken;
    final googleAccessToken = googleAuth.accessToken;
    if ((googleIdToken == null || googleIdToken.isEmpty) &&
        (googleAccessToken == null || googleAccessToken.isEmpty)) {
      throw Exception(
        'Google no devolvió un token válido. Intenta de nuevo o usa correo y contraseña.',
      );
    }

    Map<String, dynamic>? data;
    // 1. Intento primario: autenticación directa contra Inutix Relay (100% independiente de Firebase Auth)
    try {
      final res = await SharedHttpPool.metadata.client
          .post(
            Uri.parse('https://api.inutix.com/auth/google'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'idToken': googleIdToken,
              'accessToken': googleAccessToken,
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        if (decoded['ok'] == true && decoded['idToken'] != null) {
          data = decoded;
        }
      }
    } catch (e) {
      debugPrint(
          'Autenticación nativa Inutix falló ($e), usando respaldo Firebase');
    }

    // 2. Respaldo secundario: intercambio contra Firebase Auth REST
    if (data == null) {
      final postBody = (googleIdToken != null && googleIdToken.isNotEmpty)
          ? 'id_token=$googleIdToken&providerId=google.com'
          : 'access_token=$googleAccessToken&providerId=google.com';

      data = await _authPost('accounts:signInWithIdp', {
        'postBody': postBody,
        'requestUri': 'http://localhost',
        'returnIdpCredential': true,
        'returnSecureToken': true,
      });
    }

    final email =
        (data['email'] as String? ?? account.email).trim().toLowerCase();
    final displayName = (data['displayName'] as String?)?.isNotEmpty == true
        ? data['displayName'] as String
        : ((account.displayName?.isNotEmpty == true)
            ? account.displayName!
            : email.split('@').first);

    final rawRole = (data['role'] as String?) ??
        (data['fields']?['role'] as String?) ??
        (isBootstrapAdminEmail(email) ? 'admin' : 'user');
    final isAdminAccount = rawRole == 'admin' || isBootstrapAdminEmail(email);
    final role = isAdminAccount ? 'admin' : rawRole;
    final rawStatus = (data['status'] as String?) ??
        (data['fields']?['status'] as String?) ??
        (isAdminAccount ? 'active' : 'pending');
    final status = isAdminAccount ? 'active' : rawStatus;
    final rawIsActive =
        (data['isActive'] as bool?) ?? (data['fields']?['isActive'] as bool?);
    // Nivel 1: nunca dejar isActive=true ni accountExpiresAt!=null cuando
    // status != 'active' y role != 'admin'.
    final isActive =
        isAdminAccount || (status == 'active' && rawIsActive != false);
    final expiresAtRaw =
        data['accountExpiresAt'] ?? data['fields']?['accountExpiresAt'];
    final parsedExpiresAt = expiresAtRaw != null
        ? (expiresAtRaw is DateTime
            ? expiresAtRaw
            : DateTime.tryParse(expiresAtRaw.toString()))
        : null;
    final expiresAt = isAdminAccount
        ? (parsedExpiresAt ?? DateTime(2099, 12, 31))
        : (status == 'active' ? parsedExpiresAt : null);

    final user = InutilUser(
      uid: (data['localId'] ?? data['uid']) as String,
      email: email,
      displayName: displayName,
      idToken: data['idToken'] as String? ?? '',
      refreshToken: data['refreshToken'] as String? ?? '',
      role: role,
      status: status,
      isActive: isActive,
      accountExpiresAt: expiresAt,
      accountDurationDays: (data['accountDurationDays'] as num?)?.toInt() ??
          (isAdminAccount ? 9999 : (status == 'active' ? 30 : 0)),
      planId: (data['planId'] as String?) ??
          (data['fields']?['planId'] as String?) ??
          '',
      subscriptionStatus: (data['subscriptionStatus'] as String?) ??
          (data['fields']?['subscriptionStatus'] as String?) ??
          '',
      trialUsed: (data['trialUsed'] as bool?) ??
          (data['fields']?['trialUsed'] as bool?) ??
          false,
      createdAt: DateTime.now(),
      lastLoginAt: DateTime.now(),
    );

    _currentUser = user;
    _kickedOutReason = '';
    await _saveSession();
    await _bootstrapSession(createIfMissing: true);
    if (!testSkipOnlineValidation) _startValidationTimer();
    notifyListeners();
    return _currentUser!;
  }

  /// Cambio de contraseña de la cuenta en sesión (`accounts:update`).
  Future<void> changePassword(String newPassword) async {
    final user = _currentUser;
    if (user == null || user.idToken.isEmpty) {
      throw Exception('Inicia sesión antes de cambiar la contraseña.');
    }
    if (newPassword.length < 6) {
      throw Exception('La nueva contraseña debe tener al menos 6 caracteres.');
    }
    await _ensureFreshIdToken();
    final data = await _authPost('accounts:update', {
      'idToken': _currentUser!.idToken,
      'password': newPassword,
      'returnSecureToken': true,
    });
    _currentUser = _currentUser!.copyWith(
      idToken: data['idToken'] as String? ?? _currentUser!.idToken,
      refreshToken:
          data['refreshToken'] as String? ?? _currentUser!.refreshToken,
    );
    await _saveSession();
    notifyListeners();
  }

  /// Cierre de sesión seguro: libera `currentTvDeviceId` en Firestore.
  Future<void> signOut() async {
    final user = _currentUser;
    final prefs = await SharedPreferences.getInstance();
    if (user != null &&
        !testSkipOnlineValidation &&
        user.idToken.isNotEmpty &&
        !user.isAdmin) {
      try {
        await InutilFirestoreService.instance.setDocument(
          'users/${user.uid}',
          {'currentTvDeviceId': ''},
          merge: true,
        );
      } catch (_) {}
    }
    _validateTimer?.cancel();
    _validateTimer = null;
    _kickedOutReason = '';
    _inactivityPaused = false;
    _inactiveDays = 0;
    if (!testSkipOnlineValidation) {
      try {
        await GoogleSignIn().signOut();
      } catch (_) {}
    }
    await _clearSession(prefs);
    unawaited(RemoteProvidersConfig.instance.clearCachedConfigOnAuthDenied());
  }

  /// Recuperación de contraseña por correo.
  Future<void> sendPasswordReset(String email) async {
    final trimmedEmail = email.trim();
    if (trimmedEmail.isEmpty) return;
    try {
      await _authPost('accounts:sendOobCode', {
        'requestType': 'PASSWORD_RESET',
        'email': trimmedEmail,
      });
    } catch (_) {
      // Respuesta neutra por seguridad: no revela si el correo existe.
    }
  }

  @override
  // ignore: must_call_super
  void dispose() {
    // Singleton persistente durante la vida de la app.
  }

  // ---------------------------------------------------------------------------
  // 3. LICENCIA EN FIRESTORE: arranque de sesión, validez y control de equipo
  // ---------------------------------------------------------------------------
  Future<void> _bootstrapSession({required bool createIfMissing}) async {
    final user = _currentUser;
    if (user == null || user.uid.isEmpty || user.idToken.isEmpty) return;
    try {
      final remote = await _fetchVerifiedUserProfile(user.uid);
      if (remote == null || remote.isEmpty) {
        if (!createIfMissing) return;
        final isAdminSeed = isBootstrapAdminEmail(user.email);
        final seeded = <String, dynamic>{
          'uid': user.uid,
          'email': user.email,
          'displayName': user.displayName,
          'role': isAdminSeed ? 'admin' : 'user',
          'status': isAdminSeed ? 'active' : 'pending',
          'isActive': isAdminSeed,
          'accountExpiresAt': isAdminSeed ? DateTime(2099, 12, 31) : null,
          'accountDurationDays': isAdminSeed ? 9999 : 0,
          'currentPhoneDeviceId': '',
          'currentTvDeviceId': _isSmartTvSlot ? '' : deviceId,
          'currentSmartTvDeviceId': _isSmartTvSlot ? deviceId : '',
          'phoneSwitchCount': 0,
          'phoneSwitchMonth': '',
          'createdAt': DateTime.now(),
          'lastLoginAt': DateTime.now(),
          'lastValidatedAt': DateTime.now(),
          'schemaVersion': 3,
        };
        final ok = await InutilFirestoreService.instance.setDocument(
          'users/${user.uid}',
          seeded,
          merge: false,
        );
        if (ok) {
          _lastValidatedAt = DateTime.now();
          _currentUser = user.copyWith(
            role: isAdminSeed ? 'admin' : 'user',
            status: isAdminSeed ? 'active' : 'pending',
            isActive: isAdminSeed,
            accountExpiresAt: isAdminSeed ? DateTime(2099, 12, 31) : null,
            clearAccountExpiresAt: !isAdminSeed,
            currentTvDeviceId: _isSmartTvSlot ? '' : deviceId,
            currentSmartTvDeviceId: _isSmartTvSlot ? deviceId : '',
          );
          await _saveSession();
          await _syncServerLicenseTicket(force: true);
        }
        return;
      }

      await _applyRemoteDoc(remote);

      // Si alguno de los correos fundadores ya tenía documento sin rol admin,
      // lo eleva (las reglas de Firestore solo permiten esto para dichos correos).
      final me = _currentUser;
      if (me != null && isBootstrapAdminEmail(me.email) && !me.isAdmin) {
        final upgraded = await InutilFirestoreService.instance.setDocument(
          'users/${me.uid}',
          {
            'role': 'admin',
            'status': 'active',
            'isActive': true,
            'accountExpiresAt': DateTime(2099, 12, 31),
          },
          merge: true,
        );
        if (upgraded) {
          _currentUser = me.copyWith(
            role: 'admin',
            status: 'active',
            isActive: true,
            accountExpiresAt: DateTime(2099, 12, 31),
          );
          await _saveSession();
        }
      }

      await _claimTvDevice();
      if (_currentUser?.licenseValid == true) {
        await _enforceInactivityPolicy(remote);
      }
      await _syncServerLicenseTicket(force: true);
    } catch (e) {
      debugPrint('[InutilAuth] Bootstrap de sesión sin respuesta remota: $e');
    }
  }

  DateTime _lastEpochSyncAttempt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _epochSyncInFlight = false;

  /// Invocado por [InutilFirestoreService] cuando una respuesta del relay
  /// devuelve `X-Inutix-License-Epoch` mayor al del pase actual: fuerza
  /// revalidación inmediata sin romper modo offline si falla la red.
  void onServerLicenseEpochObserved(int serverEpoch) {
    if (serverEpoch <= 0) return;
    if (testSkipOnlineValidation && ticketServiceOverrideForTest == null) {
      return;
    }
    final user = _currentUser;
    if (user == null || user.uid.isEmpty || user.idToken.isEmpty) return;
    unawaited(_ticketService.observeServerEpoch(serverEpoch));
    final localEpoch = _ticketService.currentLicenseEpoch;
    if (localEpoch < 0 || serverEpoch <= localEpoch) return;
    final now = DateTime.now();
    if (_epochSyncInFlight ||
        now.difference(_lastEpochSyncAttempt) < const Duration(seconds: 15)) {
      return;
    }
    _epochSyncInFlight = true;
    _lastEpochSyncAttempt = now;
    unawaited(
      _syncServerLicenseTicket(force: true).whenComplete(() {
        _epochSyncInFlight = false;
      }),
    );
  }

  /// Solicita/renueva el pase criptográfico de licencia (Nivel 2) desde
  /// `api.inutix.com` y aplica inmediatamente cualquier rechazo explícito (`403`).
  Future<void> _syncServerLicenseTicket({bool force = false}) async {
    final user = _currentUser;
    if (user == null || user.uid.isEmpty || user.idToken.isEmpty) return;
    if (testSkipOnlineValidation && ticketServiceOverrideForTest == null) {
      return;
    }
    final res = await _ticketService.refreshFromServer(
      idToken: user.idToken,
      uid: user.uid,
      deviceId: deviceId,
      appVersion: AppInfo.appVersion,
      force: force,
    );
    await _applyTicketRefreshResult(res);
  }

  Future<void> _applyTicketRefreshResult(LicenseTicketRefreshResult res) async {
    final user = _currentUser;
    if (user == null) return;
    if (res.status == LicenseTicketRefreshStatus.rejectedByServer) {
      switch (res.rejectionCode) {
        case 'LICENSE_PENDING':
          _currentUser = user.copyWith(
            status: 'pending',
            isActive: false,
            clearAccountExpiresAt: true,
          );
          _kickedOutReason = '';
          await _saveSession();
          notifyListeners();
          return;
        case 'LICENSE_EXPIRED':
          // Conservar isActive=true y la fecha real si ya venció (evita mostrar
          // "CUENTA SUSPENDIDA" con "31/12/1969 18:00" cuando solo caducó).
          final expiredAt = (user.accountExpiresAt != null &&
                  user.accountExpiresAt!.isBefore(DateTime.now()))
              ? user.accountExpiresAt
              : DateTime.now().subtract(const Duration(seconds: 1));
          _currentUser = user.copyWith(
            status: 'active',
            isActive: true,
            accountExpiresAt: expiredAt,
          );
          _kickedOutReason = '';
          await _saveSession();
          notifyListeners();
          return;
        case 'LICENSE_BLOCKED':
          _currentUser = user.copyWith(
            status: 'blocked',
            isActive: false,
            clearAccountExpiresAt: true,
          );
          _kickedOutReason = res.rejectionMessage;
          await _saveSession();
          notifyListeners();
          return;
        case 'INACTIVITY_PAUSED':
          _inactivityPaused = true;
          notifyListeners();
          return;
        case 'DEVICE_CONFLICT':
        case 'PHONE_CONFLICT':
          final canRecoverOnline =
              !testSkipOnlineValidation || ticketServiceOverrideForTest != null;
          if (canRecoverOnline && user.licenseValid) {
            await _claimTvDevice(checkMonthlyQuota: true);
            final claimedUser = _currentUser ?? user;
            if (_tvSessionOk(claimedUser)) {
              final retry = await _ticketService.refreshFromServer(
                idToken: claimedUser.idToken,
                uid: claimedUser.uid,
                deviceId: deviceId,
                appVersion: AppInfo.appVersion,
                force: true,
              );
              if (retry.status == LicenseTicketRefreshStatus.ok) {
                _kickedOutReason = '';
                notifyListeners();
                return;
              }
              if (retry.status == LicenseTicketRefreshStatus.rejectedByServer) {
                _kickedOutReason = retry.rejectionMessage.isNotEmpty
                    ? retry.rejectionMessage
                    : res.rejectionMessage;
                notifyListeners();
                return;
              }
              // Reclamo exitoso pero red caída / endpoint no disponible en el
              // reintento: limpiar rechazo obsoleto para no trabar la UI.
              await _ticketService.clear();
              _kickedOutReason = '';
              notifyListeners();
              return;
            }
            if (_kickedOutReason.isNotEmpty) {
              return;
            }
          }
          _kickedOutReason = res.rejectionMessage.isNotEmpty
              ? res.rejectionMessage
              : 'Tu licencia no está autorizada por el servidor.';
          notifyListeners();
          return;
        case 'INVALID_APP_SIGNATURE':
        default:
          _kickedOutReason = res.rejectionMessage.isNotEmpty
              ? res.rejectionMessage
              : 'Tu licencia no está autorizada por el servidor.';
          notifyListeners();
          return;
      }
    }
    if (res.status == LicenseTicketRefreshStatus.ok) {
      if (_kickedOutReason.isNotEmpty && _tvSessionOk(user)) {
        _kickedOutReason = '';
      }
      notifyListeners();
    }
  }

  @visibleForTesting
  Future<void> applyRemoteDocForTest(Map<String, dynamic> remote) =>
      _applyRemoteDoc(remote);

  @visibleForTesting
  Future<void> applyTicketRefreshResultForTest(
    LicenseTicketRefreshResult res,
  ) =>
      _applyTicketRefreshResult(res);

  Future<void> _applyRemoteDoc(Map<String, dynamic> remote) async {
    final user = _currentUser;
    if (user == null) return;
    final rawExpiry = remote['accountExpiresAt'];
    final expiresAt = rawExpiry is DateTime
        ? rawExpiry
        : (rawExpiry != null
            ? DateTime.tryParse(rawExpiry.toString())
            : user.accountExpiresAt);
    final role = remote['role'] as String? ?? user.role;
    final status = remote['status'] as String? ??
        ((remote['isActive'] as bool?) == false ? 'blocked' : user.status);
    final remoteActive = (remote['isActive'] as bool?) ?? user.isActive;
    // Nivel 1: si status != 'active' y role != 'admin', nunca dejar isActive=true
    // ni arrastrar un accountExpiresAt anterior.
    final effectiveIsActive =
        role == 'admin' || (status == 'active' && remoteActive);
    final clearExpiry = (role != 'admin' && status != 'active') ||
        (remote.containsKey('accountExpiresAt') &&
            remote['accountExpiresAt'] == null);

    _currentUser = user.copyWith(
      accountExpiresAt: clearExpiry ? null : expiresAt,
      clearAccountExpiresAt: clearExpiry,
      isActive: effectiveIsActive,
      role: role,
      status: status,
      displayName: (remote['displayName'] as String?)?.isNotEmpty == true
          ? remote['displayName'] as String
          : user.displayName,
      currentPhoneDeviceId: remote['currentPhoneDeviceId'] as String? ??
          user.currentPhoneDeviceId,
      currentTvDeviceId:
          remote['currentTvDeviceId'] as String? ?? user.currentTvDeviceId,
      currentSmartTvDeviceId: remote['currentSmartTvDeviceId'] as String? ??
          user.currentSmartTvDeviceId,
      accountDurationDays: (remote['accountDurationDays'] as num?)?.toInt() ??
          user.accountDurationDays,
      phoneSwitchCount: (remote['phoneSwitchCount'] as num?)?.toInt() ??
          user.phoneSwitchCount,
      phoneSwitchMonth:
          remote['phoneSwitchMonth'] as String? ?? user.phoneSwitchMonth,
      planId: (remote['planId'] as String?) ??
          (remote['subscriptionPlanId'] as String?) ??
          user.planId,
      subscriptionStatus:
          (remote['subscriptionStatus'] as String?) ?? user.subscriptionStatus,
      trialUsed: (remote['trialUsed'] as bool?) ?? user.trialUsed,
    );
    _lastValidatedAt = DateTime.now();

    // Si la licencia pasó a válida y el equipo coincide, limpiamos expulsión previa.
    if (_currentUser!.isAdmin ||
        (_currentUser!.licenseValid && _tvSessionOk(_currentUser!))) {
      _kickedOutReason = '';
    }

    await _saveSession();
    notifyListeners();
  }

  /// Reclama la ranura correspondiente (celular -> `currentTvDeviceId`,
  /// Smart TV -> `currentSmartTvDeviceId`) sin tocar `currentPhoneDeviceId`
  /// de Inútil Music ni la otra ranura (permite 1 celular + 1 Smart TV).
  Future<void> _claimTvDevice({bool checkMonthlyQuota = false}) async {
    final user = _currentUser;
    if (user == null || !user.licenseValid) return;

    final isTvSlot = _isSmartTvSlot;
    final fieldName = isTvSlot ? 'currentSmartTvDeviceId' : 'currentTvDeviceId';
    final alreadyMine = isTvSlot
        ? user.currentSmartTvDeviceId == deviceId
        : user.currentTvDeviceId == deviceId;
    if (!checkMonthlyQuota && alreadyMine) return;

    var updates = <String, dynamic>{
      fieldName: deviceId,
      'lastLoginAt': DateTime.now(),
      'lastValidatedAt': DateTime.now(),
    };
    var nextSwitchCount = user.phoneSwitchCount;
    var nextSwitchMonth = user.phoneSwitchMonth;

    if (checkMonthlyQuota) {
      final doc =
          await InutilFirestoreService.instance.getUserProfile(user.uid);
      if (doc == null) return;
      final holder = (doc[fieldName] as String? ?? '').trim();
      if (holder == deviceId) {
        _currentUser = isTvSlot
            ? user.copyWith(currentSmartTvDeviceId: deviceId)
            : user.copyWith(currentTvDeviceId: deviceId);
        _kickedOutReason = '';
        await _saveSession();
        notifyListeners();
        return;
      }
      if (!user.isAdmin && holder.isNotEmpty) {
        final month = _monthKey(DateTime.now());
        var switches = doc['phoneSwitchMonth'] == month
            ? ((doc['phoneSwitchCount'] as num?)?.toInt() ?? 0)
            : 0;
        if (switches >= maxMonthlyPhoneSwitches) {
          _kickedOutReason =
              'Esta cuenta ya cambió de dispositivo $switches veces este mes. '
              'Espera al próximo mes o pide al administrador que libere el dispositivo.';
          notifyListeners();
          return;
        }
        switches += 1;
        nextSwitchCount = switches;
        nextSwitchMonth = month;
        updates = <String, dynamic>{
          fieldName: deviceId,
          'phoneSwitchCount': switches,
          'phoneSwitchMonth': month,
          'lastLoginAt': DateTime.now(),
          'lastValidatedAt': DateTime.now(),
        };
      }
    }

    final ok = await InutilFirestoreService.instance.setDocument(
      'users/${user.uid}',
      updates,
      merge: true,
    );
    if (ok) {
      _currentUser = isTvSlot
          ? user.copyWith(
              currentSmartTvDeviceId: deviceId,
              phoneSwitchCount: nextSwitchCount,
              phoneSwitchMonth: nextSwitchMonth,
            )
          : user.copyWith(
              currentTvDeviceId: deviceId,
              phoneSwitchCount: nextSwitchCount,
              phoneSwitchMonth: nextSwitchMonth,
            );
      _kickedOutReason = '';
      await _saveSession();
      unawaited(registerDevice());
      notifyListeners();
    }
  }

  static String _monthKey(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}';

  /// Inicia sesión automáticamente en la Smart TV usando un `refreshToken`
  /// recibido mediante el flujo de vinculación QR cifrado desde el celular.
  ///
  /// Soporta tanto sesiones nativas de Inutix Relay (`inutix_ref_*` vía
  /// `POST /auth/refresh`) como sesiones de Firebase Auth (`securetoken`).
  /// Devuelve `null` si todo salió bien, o un mensaje legible si falló.
  Future<String?> signInWithPairedRefreshToken(
    String refreshToken, {
    String uidHint = '',
    String emailHint = '',
    String displayNameHint = '',
  }) async {
    final token = refreshToken.trim();
    if (token.isEmpty) return 'La sesión enviada desde el celular está vacía.';
    try {
      var idToken = '';
      var uid = uidHint.trim();
      var newRefresh = token;
      var email = emailHint.trim();
      var displayName = displayNameHint.trim();

      if (isInutixToken(token)) {
        // Sesión nativa Inutix (`inutix_ref_*`): canjear en Inutix Relay
        // (`/auth/refresh`), nunca en `securetoken.googleapis.com`.
        final data = await _exchangeInutixRefreshToken(token);
        if (data == null) {
          return 'El celular debe tener sesión activa vigente para vincular la TV.';
        }
        idToken = (data['idToken'] as String? ?? '').trim();
        newRefresh =
            (data['refreshToken'] as String?)?.trim().isNotEmpty == true
                ? (data['refreshToken'] as String).trim()
                : token;
        final respUid = (data['uid'] as String? ?? '').trim();
        if (uid.isEmpty && respUid.isNotEmpty) uid = respUid;
        if (uid.isEmpty && idToken.isNotEmpty) {
          uid = await _lookupInutixUid(idToken);
        }
        if (idToken.isEmpty || uid.isEmpty) {
          return 'No se pudo validar la sesión recibida.';
        }
      } else {
        final tokenUrl = Uri.parse(
          '${FirebaseConfig.secureTokenUrl}?${FirebaseConfig.keyParam}',
        );
        final tokenRes = await SharedHttpPool.metadata.client
            .post(
              tokenUrl,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'grant_type': 'refresh_token',
                'refresh_token': token,
              }),
            )
            .timeout(const Duration(seconds: 12));
        if (tokenRes.statusCode != 200) {
          return 'El celular debe tener sesión activa vigente para vincular la TV.';
        }
        final data = _tryDecode(tokenRes.body);
        idToken = data['id_token'] as String? ?? '';
        uid = (data['user_id'] as String? ?? '').trim();
        newRefresh = (data['refresh_token'] as String?) ?? token;
        if (idToken.isEmpty || uid.isEmpty) {
          return 'No se pudo validar la sesión recibida.';
        }

        // Recuperar correo y nombre reales desde Firebase Identity Toolkit.
        try {
          final lookupUrl = Uri.parse(
            '${FirebaseConfig.authBaseUrl}/accounts:lookup?${FirebaseConfig.keyParam}',
          );
          final lookupRes = await SharedHttpPool.metadata.client
              .post(
                lookupUrl,
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({'idToken': idToken}),
              )
              .timeout(const Duration(seconds: 8));
          if (lookupRes.statusCode == 200) {
            final lData = _tryDecode(lookupRes.body);
            final users = lData['users'] as List?;
            if (users != null && users.isNotEmpty && users.first is Map) {
              final u = users.first as Map;
              final e = (u['email'] ?? '').toString().trim();
              final d = (u['displayName'] ?? '').toString().trim();
              if (e.isNotEmpty) email = e;
              if (d.isNotEmpty) displayName = d;
            }
          }
        } catch (_) {}
      }

      final isAdmin = isBootstrapAdminEmail(email);
      final baseUser = InutilUser(
        uid: uid,
        email: email,
        displayName: displayName.isNotEmpty
            ? displayName
            : (email.contains('@') ? email.split('@').first : 'Usuario'),
        idToken: idToken,
        refreshToken: newRefresh,
        role: isAdmin ? 'admin' : 'user',
        status: isAdmin ? 'active' : 'pending',
        isActive: isAdmin,
        accountExpiresAt: isAdmin ? DateTime(2099, 12, 31) : null,
      );
      _currentUser = baseUser;
      _kickedOutReason = '';
      _inactivityPaused = false;
      await _saveSession();
      if (!testSkipOnlineValidation) {
        await _bootstrapSession(createIfMissing: true);
        _startValidationTimer();
      }
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('[InutilAuth] Error vinculando TV por QR: $e');
      return 'Sin conexión para completar la vinculación. Intenta de nuevo.';
    }
  }

  static const String _accountDeletedReason =
      'Tu cuenta fue eliminada. Contacta al administrador.';

  /// Consulta `users/{uid}` en el tier activo y, si recibe un 404 mientras un
  /// relay está configurado, hace una doble verificación directa contra Google
  /// Firestore antes de concluir que la cuenta no existe.
  Future<Map<String, dynamic>?> _fetchVerifiedUserProfile(String uid) async {
    final remote = await InutilFirestoreService.instance.getUserProfile(uid);
    if (remote != null && remote.isNotEmpty) return remote;
    final usingRelay = FirebaseConfig.relayUsable ||
        FirebaseConfig.cloudRelayUsable ||
        FirebaseConfig.backupRelayUsable;
    if (!usingRelay || FirebaseConfig.useEmulator) {
      return remote;
    }
    return await InutilFirestoreService.instance.getUserProfileDirect(uid);
  }

  /// Reconcilia `_kickedOutReason` con el perfil recién leído para que una
  /// cuenta autorizada nunca se quede atascada en «Sesión bloqueada».
  Future<void> _reconcileRemoteProfile(
    Map<String, dynamic> remote, {
    bool allowClaimEmptySlot = false,
  }) async {
    await _applyRemoteDoc(remote);
    final updated = _currentUser;
    if (updated == null) return;

    if (allowClaimEmptySlot && updated.licenseValid && !_tvSessionOk(updated)) {
      final emptySlot = _isSmartTvSlot
          ? updated.currentSmartTvDeviceId.isEmpty
          : updated.currentTvDeviceId.isEmpty;
      if (emptySlot) {
        await _claimTvDevice();
      }
    }

    final current = _currentUser!;
    if (!current.isAdmin && !_tvSessionOk(current)) {
      _kickedOutReason =
          'Otro dispositivo inició sesión con esta cuenta en Inutix TV. '
          'Esta sesión quedó bloqueada.';
      notifyListeners();
      return;
    }
    if (!current.licenseValid) {
      if (_kickedOutReason == _accountDeletedReason ||
          _kickedOutReason.contains('Otro dispositivo')) {
        _kickedOutReason = '';
      }
      notifyListeners();
      return;
    }
    final clearedKick = _kickedOutReason.isNotEmpty;
    if (clearedKick) {
      _kickedOutReason = '';
    }
    await _enforceInactivityPolicy(remote);
    if (clearedKick) {
      notifyListeners();
    }
  }

  /// Revalida la licencia y el dispositivo contra Firestore.
  Future<void> _validateSession({required String reason}) async {
    final user = _currentUser;
    if (user == null || user.uid.isEmpty) return;
    if (testSkipOnlineValidation) return;
    if (_validating) return;
    _validating = true;
    try {
      await _ensureFreshIdToken();
      final remote = await _fetchVerifiedUserProfile(user.uid);
      if (remote == null) {
        if (_kickedOutReason.isEmpty) {
          _kickedOutReason = _accountDeletedReason;
        }
        notifyListeners();
        return;
      }
      await _reconcileRemoteProfile(remote);
      // Si el perfil remoto confirmó que otro equipo tomó la ranura, no iniciar
      // reclamo automático desde una revalidación en segundo plano.
      if (_currentUser != null &&
          !_tvSessionOk(_currentUser!) &&
          !_currentUser!.isAdmin) {
        return;
      }
      await _syncServerLicenseTicket(force: reason == 'reanudada');
    } catch (e) {
      if (e is FirestoreOperationException &&
          (e.statusCode == 401 || e.statusCode == 403)) {
        await _clearSession(await SharedPreferences.getInstance());
        return;
      }
      debugPrint('[InutilAuth] Validación ($reason) sin conexión: $e');
    } finally {
      _validating = false;
    }
  }

  /// Fuerza la lectura del perfil actual desde Firestore (botón "Comprobar Estado").
  Future<void> refreshCurrentUserProfile() async {
    if (_currentUser == null) return;
    if (testSkipOnlineValidation) return;
    try {
      await _ensureFreshIdToken();
      final remoteDoc = await _fetchVerifiedUserProfile(_currentUser!.uid);
      if (remoteDoc != null && remoteDoc.isNotEmpty) {
        await _reconcileRemoteProfile(remoteDoc, allowClaimEmptySlot: true);
        await _syncServerLicenseTicket(force: true);
      } else if (remoteDoc == null) {
        if (_kickedOutReason.isEmpty) {
          _kickedOutReason = _accountDeletedReason;
          notifyListeners();
        }
      }
    } catch (e) {
      debugPrint('[InutilAuth] Error refrescando perfil: $e');
      if (_currentUser != null && isBootstrapAdminEmail(_currentUser!.email)) {
        _currentUser = _currentUser!.copyWith(
          role: 'admin',
          status: 'active',
          isActive: true,
          accountExpiresAt:
              _currentUser!.accountExpiresAt ?? DateTime(2099, 12, 31),
        );
        _kickedOutReason = '';
        await _saveSession();
        notifyListeners();
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 3b. USO REAL Y PAUSA AUTOMÁTICA POR INACTIVIDAD (compartida con Inútil Music)
  // ---------------------------------------------------------------------------

  static DateTime? _parseRemoteDate(Object? raw) {
    if (raw is DateTime) return raw;
    if (raw == null) return null;
    return DateTime.tryParse(raw.toString());
  }

  Future<void> _loadInactivityPolicy() async {
    try {
      final doc = await InutilFirestoreService.instance
          .getDocument('app_config/inactivity_policy');
      if (doc == null) return;
      final enabled = doc['enabled'];
      if (enabled is bool) _inactivityPolicyEnabled = enabled;
      final days = (doc['days'] as num?)?.toInt() ??
          int.tryParse(doc['days']?.toString() ?? '');
      if (days != null) {
        _inactivityPolicyDays =
            days.clamp(_minInactivityDays, _maxInactivityDays);
      }
    } catch (e) {
      debugPrint('[InutilAuth] Política de inactividad no disponible: $e');
    }
  }

  Future<void> _enforceInactivityPolicy(Map<String, dynamic> remote) async {
    final user = _currentUser;
    if (user == null) return;
    await _loadInactivityPolicy();
    final lastActiveAt = _parseRemoteDate(remote['lastActiveAt']);
    final exempt =
        user.isAdmin || user.isPermanent || remote['inactivityExempt'] == true;
    final days = inactivityPauseDays(
      lastActiveAt: lastActiveAt,
      exempt: exempt,
      enabled: _inactivityPolicyEnabled,
      thresholdDays: _inactivityPolicyDays,
      now: DateTime.now(),
    );
    if (days != null) {
      final changed = !_inactivityPaused || _inactiveDays != days;
      _inactivityPaused = true;
      _inactiveDays = days;
      if (changed) notifyListeners();
      return;
    }
    final wasPaused = _inactivityPaused;
    _inactivityPaused = false;
    _inactiveDays = 0;
    await _writeActivityHeartbeat(force: lastActiveAt == null || wasPaused);
    if (wasPaused) notifyListeners();
  }

  Future<void> _writeActivityHeartbeat({bool force = false}) async {
    final user = _currentUser;
    if (user == null || user.uid.isEmpty || _inactivityPaused) return;
    final now = DateTime.now();
    final last = _lastHeartbeatAt;
    if (!force && last != null && now.difference(last) < _heartbeatThrottle) {
      return;
    }
    final ok = await InutilFirestoreService.instance.setDocument(
      'users/${user.uid}',
      {
        'lastActiveAt': now,
        'lastActivePlatform': devicePlatform,
        'lastActiveTvVersion': AppInfo.appVersion,
      },
    );
    if (ok) _lastHeartbeatAt = now;
  }

  /// El usuario en pausa solicita reactivación (visible en el portal web admin).
  Future<bool> requestReactivation() async {
    final user = _currentUser;
    if (user == null || user.uid.isEmpty) return false;
    try {
      await _ensureFreshIdToken();
      return await InutilFirestoreService.instance.setDocument(
        'users/${user.uid}',
        {'reactivationRequestedAt': DateTime.now()},
      );
    } catch (e) {
      debugPrint('[InutilAuth] No se pudo solicitar reactivación: $e');
      return false;
    }
  }

  @visibleForTesting
  void testSetInactivityPaused({required bool paused, int days = 0}) {
    _inactivityPaused = paused;
    _inactiveDays = days;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // 4. MÓDULO DE ADMINISTRACIÓN (EXCLUSIVO PARA ADMINS)
  // ---------------------------------------------------------------------------

  /// Obtiene todos los usuarios registrados en la familia Inútil (Firestore).
  Future<List<InutilUser>> getAllUsers() async {
    final usersMap = <String, InutilUser>{};
    final prefs = await SharedPreferences.getInstance();
    try {
      if (!testSkipOnlineValidation) {
        await _ensureFreshIdToken();
      }
      final remoteUsers = testSkipOnlineValidation
          ? const <Map<String, dynamic>>[]
          : await InutilFirestoreService.instance.getAllUsers();
      if (remoteUsers.isEmpty) {
        final cache = prefs.getString(_storageUsersCacheKey);
        if (cache != null) {
          for (final entry in (jsonDecode(cache) as List? ?? [])) {
            if (entry is Map<String, dynamic>) {
              final u = InutilUser.fromJson(entry);
              usersMap[u.uid] = u;
            }
          }
        }
        return _sortedUsers(usersMap.values.toList());
      }

      final encoded = <Map<String, dynamic>>[];
      for (final doc in remoteUsers) {
        final uid = doc['uid'] as String? ?? '';
        if (uid.isEmpty) continue;
        final rawExp = doc['accountExpiresAt'];
        final rawLogin = doc['lastLoginAt'];
        final rawCreated = doc['createdAt'];
        final u = InutilUser(
          uid: uid,
          email: doc['email'] as String? ?? '',
          displayName: doc['displayName'] as String? ?? '',
          role: doc['role'] as String? ?? 'user',
          isActive: doc['isActive'] as bool? ?? true,
          status: doc['status'] as String? ??
              ((doc['isActive'] as bool?) == false ? 'blocked' : 'active'),
          accountExpiresAt: rawExp is DateTime
              ? rawExp
              : (rawExp != null ? DateTime.tryParse(rawExp.toString()) : null),
          accountDurationDays:
              (doc['accountDurationDays'] as num?)?.toInt() ?? 30,
          createdAt: rawCreated is DateTime
              ? rawCreated
              : (rawCreated != null
                  ? DateTime.tryParse(rawCreated.toString())
                  : null),
          lastLoginAt: rawLogin is DateTime
              ? rawLogin
              : (rawLogin != null
                  ? DateTime.tryParse(rawLogin.toString())
                  : null),
          currentPhoneDeviceId: doc['currentPhoneDeviceId'] as String? ?? '',
          currentTvDeviceId: doc['currentTvDeviceId'] as String? ?? '',
          phoneSwitchCount: (doc['phoneSwitchCount'] as num?)?.toInt() ?? 0,
          phoneSwitchMonth: doc['phoneSwitchMonth'] as String? ?? '',
        );
        usersMap[uid] = u;
        encoded.add(u.toJson());
      }
      await prefs.setString(_storageUsersCacheKey, jsonEncode(encoded));
    } catch (e) {
      debugPrint('[InutilAuth] Error obteniendo usuarios de Firestore: $e');
    }
    return _sortedUsers(usersMap.values.toList());
  }

  List<InutilUser> _sortedUsers(List<InutilUser> list) {
    list.sort((a, b) {
      if (a.isAdmin && !b.isAdmin) return -1;
      if (!a.isAdmin && b.isAdmin) return 1;
      if (a.status == 'pending' && b.status != 'pending') return -1;
      if (a.status != 'pending' && b.status == 'pending') return 1;
      if (a.isActive && !b.isActive) return -1;
      if (!a.isActive && b.isActive) return 1;
      return a.email.compareTo(b.email);
    });
    return list;
  }

  /// Administrador: crea un nuevo usuario en Firebase Auth + Firestore **sin
  /// cerrar ni sobrescribir la sesión actual del administrador**.
  Future<InutilUser> adminCreateUser({
    required String email,
    required String password,
    String? displayName,
    int initialDays = 30,
    bool isPermanent = false,
  }) async {
    final admin = _currentUser;
    if (admin == null || !admin.isAdmin) {
      throw Exception('Solo un administrador puede crear usuarios.');
    }
    final trimmedEmail = email.trim().toLowerCase();
    if (trimmedEmail.isEmpty || password.length < 6) {
      throw Exception(
        'El correo y la contraseña (mínimo 6 caracteres) son obligatorios.',
      );
    }

    await _ensureFreshIdToken();

    // 1. Crea la cuenta en Firebase Auth sin tocar `_currentUser`.
    final data = await _authPost('accounts:signUp', {
      'email': trimmedEmail,
      'password': password,
      'returnSecureToken': true,
    });
    final newUid = data['localId'] as String;
    final cleanName = displayName?.trim().isNotEmpty == true
        ? displayName!.trim()
        : trimmedEmail.split('@').first;
    final expiresAt = isPermanent
        ? DateTime(2099, 12, 31)
        : DateTime.now().add(Duration(days: initialDays));
    final durationDays = isPermanent ? 9999 : initialDays;

    // 2. Escribe el documento completo en Firestore usando el token del ADMIN.
    final ok = await InutilFirestoreService.instance.setDocument(
      'users/$newUid',
      {
        'uid': newUid,
        'email': trimmedEmail,
        'displayName': cleanName,
        'role': 'user',
        'status': 'active',
        'isActive': true,
        'accountExpiresAt': expiresAt,
        'accountDurationDays': durationDays,
        'currentPhoneDeviceId': '',
        'currentTvDeviceId': '',
        'phoneSwitchCount': 0,
        'phoneSwitchMonth': '',
        'createdAt': DateTime.now(),
        'lastLoginAt': DateTime.now(),
        'lastValidatedAt': DateTime.now(),
        'schemaVersion': 3,
      },
      merge: false,
    );
    if (!ok) {
      throw Exception(
        'La cuenta se creó en Auth, pero falló al guardar su licencia en Firestore.',
      );
    }

    notifyListeners();
    return InutilUser(
      uid: newUid,
      email: trimmedEmail,
      displayName: cleanName,
      role: 'user',
      status: 'active',
      isActive: true,
      accountExpiresAt: expiresAt,
      accountDurationDays: durationDays,
      createdAt: DateTime.now(),
      lastLoginAt: DateTime.now(),
    );
  }

  /// Administrador: conceder vigencia en días o Licencia Premium Permanente.
  Future<void> adminGrantVigencia({
    required String uid,
    required int additionalDays,
    bool isPermanent = false,
  }) async {
    await _ensureFreshIdToken();
    DateTime newExpiresAt;
    int days = additionalDays;
    if (isPermanent) {
      newExpiresAt = DateTime(2099, 12, 31);
      days = 9999;
    } else {
      DateTime? currentExpiry;
      try {
        final doc = await InutilFirestoreService.instance.getUserProfile(uid);
        final raw = doc?['accountExpiresAt'];
        currentExpiry = raw is DateTime
            ? raw
            : (raw != null ? DateTime.tryParse(raw.toString()) : null);
      } catch (_) {}
      if (currentExpiry != null &&
          currentExpiry.isAfter(DateTime.now()) &&
          currentExpiry.year < 2090) {
        newExpiresAt = currentExpiry.add(Duration(days: additionalDays));
      } else {
        newExpiresAt = DateTime.now().add(Duration(days: additionalDays));
      }
    }

    final ok = await InutilFirestoreService.instance.adminUpdateUser(uid, {
      'accountExpiresAt': newExpiresAt,
      'isActive': true,
      'status': 'active',
      'accountDurationDays': days,
      'lastActiveAt': DateTime.now(),
    });
    if (!ok) {
      throw Exception(
        'No se pudo guardar la vigencia en la nube. Revisa tu conexión o permisos.',
      );
    }

    if (_currentUser?.uid == uid) {
      _currentUser = _currentUser!.copyWith(
        accountExpiresAt: newExpiresAt,
        isActive: true,
        status: 'active',
      );
      await _saveSession();
    }
    notifyListeners();
  }

  /// Administrador: establecer fecha exacta de vencimiento.
  Future<void> adminSetExactExpiration({
    required String uid,
    required DateTime newExpiry,
  }) async {
    await _ensureFreshIdToken();
    final ok = await InutilFirestoreService.instance.adminUpdateUser(uid, {
      'accountExpiresAt': newExpiry,
      'isActive': true,
      'status': 'active',
    });
    if (!ok) {
      throw Exception('No se pudo guardar la fecha en la nube.');
    }

    if (_currentUser?.uid == uid) {
      _currentUser = _currentUser!.copyWith(
        accountExpiresAt: newExpiry,
        isActive: true,
        status: 'active',
      );
      await _saveSession();
    }
    notifyListeners();
  }

  /// Administrador: activar o suspender cuenta.
  Future<void> adminToggleUserActive({
    required String uid,
    required bool isActive,
  }) async {
    await _ensureFreshIdToken();
    final ok = await InutilFirestoreService.instance.adminUpdateUser(uid, {
      'isActive': isActive,
      'status': isActive ? 'active' : 'blocked',
      if (isActive) 'lastActiveAt': DateTime.now(),
    });
    if (!ok) {
      throw Exception('No se pudo actualizar la cuenta en la nube.');
    }

    if (_currentUser?.uid == uid) {
      _currentUser = _currentUser!.copyWith(
        isActive: isActive,
        status: isActive ? 'active' : 'blocked',
      );
      await _saveSession();
    }
    notifyListeners();
  }

  /// Administrador: asignar o revocar rol de Administrador.
  Future<void> adminToggleUserRole({
    required String uid,
    required String role,
  }) async {
    await _ensureFreshIdToken();
    final ok = await InutilFirestoreService.instance.adminUpdateUser(uid, {
      'role': role,
    });
    if (!ok) {
      throw Exception('No se pudo actualizar el rol en la nube.');
    }

    if (_currentUser?.uid == uid) {
      _currentUser = _currentUser!.copyWith(role: role);
      await _saveSession();
    }
    notifyListeners();
  }

  /// Administrador: liberar dispositivos vinculados (Inútil Music e InútilTV).
  Future<void> adminRevokeDevice(String uid) async {
    await _ensureFreshIdToken();
    final ok = await InutilFirestoreService.instance.adminUpdateUser(uid, {
      'currentPhoneDeviceId': '',
      'currentTvDeviceId': '',
      'phoneSwitchCount': 0,
      'phoneSwitchMonth': '',
    });
    if (!ok) {
      throw Exception('No se pudo liberar el dispositivo en la nube.');
    }

    if (_currentUser?.uid == uid) {
      _currentUser = _currentUser!.copyWith(
        currentPhoneDeviceId: '',
        currentTvDeviceId: '',
      );
      await _saveSession();
    }
    notifyListeners();
  }

  /// Administrador: eliminar usuario de Firestore.
  Future<void> adminDeleteUser(String uid) async {
    await _ensureFreshIdToken();
    if (_currentUser?.uid == uid) {
      await signOut();
      return;
    }
    final ok =
        await InutilFirestoreService.instance.deleteDocument('users/$uid');
    if (!ok) {
      throw Exception('No se pudo eliminar la cuenta en la nube.');
    }
    notifyListeners();
  }

  String _mapAuthError(String error) {
    if (error.contains('EMAIL_EXISTS')) {
      return 'Este correo ya está registrado.';
    }
    if (error.contains('EMAIL_NOT_FOUND')) {
      return 'No existe ninguna cuenta con este correo.';
    }
    if (error.contains('INVALID_PASSWORD') ||
        error.contains('INVALID_LOGIN_CREDENTIALS')) {
      return 'Correo o contraseña incorrectos.';
    }
    if (error.contains('INVALID_EMAIL')) {
      return 'El formato del correo electrónico no es válido.';
    }
    if (error.contains('WEAK_PASSWORD')) {
      return 'La contraseña debe tener al menos 6 caracteres.';
    }
    if (error.contains('USER_DISABLED')) {
      return 'Esta cuenta ha sido desactivada por el administrador.';
    }
    if (error.contains('TOO_MANY_ATTEMPTS_TRY_LATER')) {
      return 'Demasiados intentos fallidos. Inténtalo más tarde.';
    }
    if (error.contains('CONFIGURATION_NOT_FOUND') ||
        error.contains('OPERATION_NOT_ALLOWED')) {
      return 'Firebase Auth (Correo/Contraseña) aún no está activado en la consola del proyecto.';
    }
    if (error.contains('NETWORK_ERROR') || error.contains('SocketException')) {
      return 'Sin conexión con el servidor de cuentas. Revisa tu internet.';
    }
    return 'Error de autenticación: $error';
  }
}
