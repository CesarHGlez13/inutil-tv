import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/subscription_plan.dart';
import 'app_remote_config_service.dart';
import 'firebase_auth_service.dart';
import 'firebase_firestore_service.dart';

/// Cliente de Suscripciones Inutix (Mercado Pago Live en `api.inutix.com`).
///
/// - `GET  https://api.inutix.com/v1/subscriptions/plans` (sin auth, caché 5m)
/// - `POST https://api.inutix.com/v1/subscriptions/checkout` (Bearer token;
///   funciona incluso cuando la cuenta está `pending` o `expired`)
/// - En Android abre `init_point` forzando Google Chrome (`com.android.chrome`)
///   vía Custom Tabs nativo (`inutil_tv/device` -> `openCheckoutChromeCustomTab`)
///   con fallback a `Intent(ACTION_VIEW, uri)` si Chrome no está instalado;
///   en otras plataformas usa `LaunchMode.inAppBrowserView` con fallback a
///   `LaunchMode.externalApplication`. Al volver reconsulta `users/{uid}` y
///   `metrics/{uid}/subscription`.
class SubscriptionsService extends ChangeNotifier {
  SubscriptionsService({
    http.Client? httpClient,
    Future<SharedPreferences> Function()? prefsProvider,
    Future<String?> Function()? idTokenProvider,
    Future<bool> Function(Uri uri)? externalUrlLauncher,
    Future<bool?> Function(Uri uri)? androidChromeCustomTabLauncher,
    Future<bool> Function(Uri uri, LaunchMode mode)? urlModeLauncher,
    AndroidCheckoutBrowserMode Function()? androidBrowserModeProvider,
    Future<void> Function()? profileRefresher,
    Future<bool> Function(String uid)? subscriptionPaidChecker,
    String Function()? uidProvider,
    InutilUser? Function()? currentUserProvider,
    String Function()? apiBaseUrlProvider,
    DateTime Function()? clock,
  })  : _httpClient = httpClient,
        _prefsProvider = prefsProvider ?? SharedPreferences.getInstance,
        _idTokenProvider = idTokenProvider ?? _defaultIdTokenProvider,
        _externalUrlLauncher = externalUrlLauncher ??
            ((uri) => launchCheckoutUri(
                  uri,
                  androidChromeLauncher: androidChromeCustomTabLauncher ??
                      _defaultAndroidChromeCustomTabLauncher,
                  launcher: urlModeLauncher ?? _platformModeLauncher,
                  androidBrowserMode: androidBrowserModeProvider != null
                      ? androidBrowserModeProvider()
                      : AppRemoteConfigService
                          .instance.checkout.androidBrowserMode,
                )),
        _profileRefresher = profileRefresher ??
            (() => InutilAuthService.instance.refreshCurrentUserProfile()),
        _subscriptionPaidChecker = subscriptionPaidChecker ??
            ((uid) => InutilFirestoreService.instance.isSubscriptionPaid(uid)),
        _uidProvider =
            uidProvider ?? (() => InutilAuthService.instance.currentUser?.uid ?? ''),
        _currentUserProvider = currentUserProvider ??
            (() => InutilAuthService.instance.currentUser),
        _apiBaseUrlProvider = apiBaseUrlProvider ?? (() => defaultApiBaseUrl),
        _clock = clock ?? DateTime.now;

  static final SubscriptionsService instance = SubscriptionsService();

  static const String defaultApiBaseUrl = 'https://api.inutix.com';
  static const String plansPath = '/v1/subscriptions/plans';
  static const String checkoutPath = '/v1/subscriptions/checkout';

  static const String _cacheJsonKey = 'inutix.tv.subscriptions.catalog.v2.json';
  static const String _cacheTimestampKey =
      'inutix.tv.subscriptions.catalog.v2.fetchedAtMs';

  static const Duration cacheTtl = Duration(minutes: 5);
  static const Duration plansTimeout = Duration(seconds: 6);
  static const Duration checkoutTimeout = Duration(seconds: 12);

  final http.Client? _httpClient;
  final Future<SharedPreferences> Function() _prefsProvider;
  final Future<String?> Function() _idTokenProvider;
  final Future<bool> Function(Uri uri) _externalUrlLauncher;
  final Future<void> Function() _profileRefresher;
  final Future<bool> Function(String uid) _subscriptionPaidChecker;
  final String Function() _uidProvider;
  final InutilUser? Function() _currentUserProvider;
  final String Function() _apiBaseUrlProvider;
  final DateTime Function() _clock;

  SubscriptionCatalog _lastCatalog = const SubscriptionCatalog();
  SubscriptionCatalog get lastCatalog => _lastCatalog;
  List<SubscriptionPlan> get lastPlans => _lastCatalog.plans;

  static Future<String?> _defaultIdTokenProvider() async {
    final auth = InutilAuthService.instance;
    try {
      await auth.ensureFreshIdToken();
    } catch (_) {
      // Si el refresco falla (p.ej. red lenta), usamos el token vigente si existe.
    }
    final tok = auth.currentUser?.idToken.trim() ?? '';
    return tok.isEmpty ? null : tok;
  }

  static const MethodChannel _androidDeviceChannel =
      MethodChannel('inutil_tv/device');

  static Future<bool?> _defaultAndroidChromeCustomTabLauncher(Uri uri) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    try {
      return await _androidDeviceChannel.invokeMethod<bool>(
        'openCheckoutChromeCustomTab',
        <String, Object>{'url': uri.toString()},
      );
    } on MissingPluginException {
      return null;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _platformModeLauncher(Uri uri, LaunchMode mode) {
    return launchUrl(uri, mode: mode);
  }

  /// Abre `init_point` de Mercado Pago priorizando en Android el canal nativo
  /// `openCheckoutChromeCustomTab` que fuerza `com.android.chrome` en Custom Tabs
  /// (evitando que navegadores OEM como Mi Browser fallen con
  /// `net::ERR_UNKNOWN_URL_SCHEME` ante `mercadopago://webview2/`).
  ///
  /// - Si el canal nativo Android devuelve `true`, finaliza sin invocar `url_launcher`.
  /// - Si el canal nativo Android devuelve `false` (fallaron Chrome y `ACTION_VIEW`),
  ///   solo intenta `LaunchMode.externalApplication` (nunca `inAppBrowserView` OEM).
  /// - En otras plataformas (`null`), prioriza `LaunchMode.inAppBrowserView` y
  ///   cae a `LaunchMode.externalApplication` si devuelve `false` o lanza excepción.
  static Future<bool> launchCheckoutUri(
    Uri uri, {
    Future<bool?> Function(Uri uri)? androidChromeLauncher,
    Future<bool> Function(Uri uri, LaunchMode mode)? launcher,
    AndroidCheckoutBrowserMode? androidBrowserMode,
  }) async {
    final mode = androidBrowserMode ??
        AppRemoteConfigService.instance.checkout.androidBrowserMode;
    final run = launcher ?? _platformModeLauncher;

    // Modo remoto `external_browser`: abre directo en navegador externo sin Custom Tabs.
    if (mode == AndroidCheckoutBrowserMode.externalBrowser) {
      try {
        return await run(uri, LaunchMode.externalApplication);
      } catch (_) {
        return false;
      }
    }

    // Modo remoto `chrome_custom_tabs` (default): en Android fuerza `com.android.chrome`
    // vía MethodChannel nativo para evitar navegadores OEM rotos.
    bool? nativeResult;
    if (mode == AndroidCheckoutBrowserMode.chromeCustomTabs) {
      final nativeChrome =
          androidChromeLauncher ?? _defaultAndroidChromeCustomTabLauncher;
      try {
        nativeResult = await nativeChrome(uri);
      } catch (_) {
        nativeResult = false;
      }
      if (nativeResult == true) return true;
    }

    if (nativeResult == null) {
      try {
        final openedInCustomTab = await run(uri, LaunchMode.inAppBrowserView);
        if (openedInCustomTab) return true;
      } catch (_) {
        // Fallback al navegador externo si Custom Tabs falla o no está disponible.
      }
    }
    try {
      return await run(uri, LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  String _endpoint(String path) {
    final base = _apiBaseUrlProvider().trim().replaceAll(RegExp(r'/+$'), '');
    return '$base$path';
  }

  /// Carga el catálogo real de planes desde `GET /v1/subscriptions/plans`
  /// (con caché de 5 min en SharedPreferences). Nunca lanza excepciones.
  Future<SubscriptionCatalog> fetchCatalog({
    bool forceRefresh = false,
  }) async {
    final nowMs = _clock().millisecondsSinceEpoch;
    if (!forceRefresh) {
      final cached = await _readCache(nowMs, ignoreTtl: false);
      if (cached != null) {
        _lastCatalog = cached;
        return cached;
      }
    }

    final client = _httpClient ?? http.Client();
    final ownsClient = _httpClient == null;
    try {
      final uri = Uri.parse(_endpoint(plansPath));
      final resp = await client
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(plansTimeout);
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
        final plans = SubscriptionPlan.listFromJson(decoded);
        final providers = SubscriptionPlan.providersFromJson(decoded);
        if (plans.isNotEmpty) {
          final catalog = SubscriptionCatalog(
            plans: plans,
            providers: providers.isNotEmpty ? providers : const ['mercadopago'],
          );
          await _writeCache(catalog, nowMs);
          _lastCatalog = catalog;
          notifyListeners();
          return catalog;
        }
      }
    } catch (_) {
      // Fallback a caché stale si existe.
    } finally {
      if (ownsClient) client.close();
    }

    final stale = await _readCache(nowMs, ignoreTtl: true);
    if (stale != null) {
      _lastCatalog = stale;
      return stale;
    }
    return _lastCatalog;
  }

  /// Crea una orden de suscripción en Mercado Pago vía
  /// `POST /v1/subscriptions/checkout` (requiere Bearer token de sesión).
  ///
  /// Jamás permite enviar `free_active_15d` o planes de $0 al servidor.
  Future<SubscriptionCheckoutResult> createCheckout({
    required SubscriptionPlan plan,
    String provider = 'mercadopago',
    String? payerEmail,
  }) async {
    if (!plan.isCheckoutEligible) {
      return SubscriptionCheckoutResult(
        ok: false,
        planId: plan.id,
        provider: provider,
        errorMessage:
            'Este plan es solo informativo y no requiere pago en Mercado Pago.',
      );
    }

    final token = (await _idTokenProvider())?.trim() ?? '';
    if (token.isEmpty) {
      return SubscriptionCheckoutResult(
        ok: false,
        planId: plan.id,
        provider: provider,
        statusCode: 401,
        errorMessage:
            'Inicia sesión primero para activar o renovar tu suscripción.',
      );
    }

    final client = _httpClient ?? http.Client();
    final ownsClient = _httpClient == null;
    try {
      final uri = Uri.parse(_endpoint(checkoutPath));
      final payload = <String, dynamic>{
        'planId': plan.id,
        'provider': provider.trim().isEmpty ? 'mercadopago' : provider.trim(),
        if (payerEmail != null && payerEmail.trim().isNotEmpty)
          'payerEmail': payerEmail.trim(),
      };
      final resp = await client
          .post(
            uri,
            headers: <String, String>{
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(checkoutTimeout);

      Map<String, dynamic> decoded = const <String, dynamic>{};
      try {
        final raw = jsonDecode(utf8.decode(resp.bodyBytes));
        if (raw is Map<String, dynamic>) decoded = raw;
      } catch (_) {}

      if (resp.statusCode == 200 || resp.statusCode == 201) {
        final initPoint = (decoded['init_point'] ??
                decoded['initPoint'] ??
                '')
            .toString()
            .trim();
        final preapprovalId = (decoded['preapprovalId'] ??
                decoded['preapproval_id'] ??
                '')
            .toString()
            .trim();
        final returnedProvider =
            (decoded['provider'] ?? provider).toString().trim();
        final returnedPlan =
            (decoded['planId'] ?? plan.id).toString().trim();
        final returnedUid = (decoded['uid'] ?? '').toString().trim();
        final parsedUri = Uri.tryParse(initPoint);
        final validHttps = parsedUri != null &&
            parsedUri.scheme == 'https' &&
            parsedUri.host.isNotEmpty;
        if (decoded['ok'] == true && validHttps) {
          return SubscriptionCheckoutResult(
            ok: true,
            initPoint: initPoint,
            preapprovalId: preapprovalId,
            provider: returnedProvider,
            planId: returnedPlan,
            uid: returnedUid,
            statusCode: resp.statusCode,
          );
        }
        return SubscriptionCheckoutResult(
          ok: false,
          planId: plan.id,
          provider: provider,
          statusCode: resp.statusCode,
          errorMessage:
              'No se recibió un enlace válido de Mercado Pago. Intenta de nuevo.',
        );
      }

      final serverError = (decoded['error'] ??
              decoded['message'] ??
              decoded['detail'] ??
              '')
          .toString()
          .trim();
      final friendly = switch (resp.statusCode) {
        401 => 'Tu sesión caducó. Vuelve a iniciar sesión e inténtalo de nuevo.',
        400 => serverError.isNotEmpty
            ? serverError
            : 'No pudimos preparar el cobro para este plan. Revisa tu correo.',
        429 => 'Demasiados intentos seguidos. Espera unos segundos y reintenta.',
        _ => serverError.isNotEmpty
            ? serverError
            : 'Mercado Pago no respondió en este momento (HTTP ${resp.statusCode}).',
      };
      return SubscriptionCheckoutResult(
        ok: false,
        planId: plan.id,
        provider: provider,
        statusCode: resp.statusCode,
        errorMessage: friendly,
      );
    } catch (_) {
      return SubscriptionCheckoutResult(
        ok: false,
        planId: plan.id,
        provider: provider,
        errorMessage:
            'No hay conexión con Inutix para iniciar el pago. Revisa tu internet.',
      );
    } finally {
      if (ownsClient) client.close();
    }
  }

  /// Abre el `init_point` de Mercado Pago en Chrome Custom Tabs
  /// (`LaunchMode.inAppBrowserView`, con fallback a `LaunchMode.externalApplication`
  /// solo si devuelve `false`).
  /// Devuelve `false` si la URL no es HTTPS válida o el equipo (ej. Smart TV sin
  /// navegador) no pudo lanzarla, permitiendo mostrar el código QR como respaldo.
  Future<bool> openCheckoutUrl(String initPoint) async {
    final uri = Uri.tryParse(initPoint.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return false;
    }
    return _externalUrlLauncher(uri);
  }

  /// Al regresar del navegador externo (onResume o botón "Comprobar estado"),
  /// reconsulta `users/{uid}` (licencia principal) y `metrics/{uid}/subscription`
  /// para reflejar inmediatamente la activación automática del webhook.
  Future<({bool licenseValid, bool subscriptionPaid, InutilUser? user})>
      refreshSubscriptionStatus() async {
    try {
      await _profileRefresher();
    } catch (_) {}
    final uid = _uidProvider().trim();
    bool paid = false;
    if (uid.isNotEmpty) {
      try {
        paid = await _subscriptionPaidChecker(uid);
      } catch (_) {}
    }
    final user = _currentUserProvider();
    final valid = user != null && (user.isAdmin || user.licenseValid);
    notifyListeners();
    return (licenseValid: valid, subscriptionPaid: paid, user: user);
  }

  /// Consulta rápida de `metrics/{uid}/subscription` antes de iniciar checkout
  /// para poder comparar estado previo vs posterior al regresar del navegador.
  Future<bool> checkSubscriptionPaidNow() async {
    final uid = _uidProvider().trim();
    if (uid.isEmpty) return false;
    try {
      return await _subscriptionPaidChecker(uid);
    } catch (_) {
      return false;
    }
  }

  /// Determina si un checkout realmente fue confirmado por el webhook de
  /// Mercado Pago comparando el estado previo al abrir el navegador vs el
  /// estado refrescado al regresar.
  ///
  /// Evita falsos positivos cuando una cuenta en prueba gratis (`trialing`),
  /// en `free_active_15d`, activa o permanente regresa de Mercado Pago sin pagar.
  static bool isCheckoutConfirmed({
    required InutilUser? beforeUser,
    required InutilUser? afterUser,
    required bool beforeSubscriptionPaid,
    required bool afterSubscriptionPaid,
    required String targetPlanId,
  }) {
    final target = targetPlanId.trim().toLowerCase();
    final beforePlan = beforeUser?.planId.trim().toLowerCase() ?? '';
    final afterPlan = afterUser?.planId.trim().toLowerCase() ?? '';
    final afterSubStatus =
        afterUser?.subscriptionStatus.trim().toLowerCase() ?? '';

    // Mientras el perfil siga en prueba gratis (trialing / planId=trial),
    // jamás reportar pago confirmado.
    if (afterUser != null && afterUser.isTrialing) {
      return false;
    }

    // Si la cuenta antes NO tenía licencia válida (pending / expired),
    // basta con que ahora sea válida (no trial) o que el servidor reporte paid.
    if (beforeUser == null || !beforeUser.licenseValid) {
      if (afterUser != null && afterUser.licenseValid && !afterUser.isTrialing) {
        return true;
      }
      return !beforeSubscriptionPaid && afterSubscriptionPaid;
    }

    // Si la cuenta antes estaba en prueba gratis (trialing):
    // requiere evidencia real de transición a plan pagado.
    if (beforeUser.isTrialing) {
      final transitionedToPaidPlan = afterPlan.isNotEmpty &&
          afterPlan != 'trial' &&
          afterPlan != 'free_active_15d' &&
          (target.isEmpty || afterPlan == target || afterSubStatus == 'active');
      final extendedExpiry = _expiryExtended(
        beforeUser.accountExpiresAt,
        afterUser?.accountExpiresAt,
      );
      final becamePaid = !beforeSubscriptionPaid && afterSubscriptionPaid;
      return transitionedToPaidPlan || extendedExpiry || becamePaid;
    }

    // Cuenta ya activa (free_active_15d, plan pagado previo o permanente):
    // solo confirmar si el webhook cambió planId a un plan pagado, extendió la
    // vigencia o encendió `paid` en metrics/{uid}/subscription.
    final changedToPaidPlan = afterPlan.isNotEmpty &&
        afterPlan != beforePlan &&
        afterPlan != 'trial' &&
        afterPlan != 'free_active_15d';
    final extendedExpiry = _expiryExtended(
      beforeUser.accountExpiresAt,
      afterUser?.accountExpiresAt,
    );
    final becamePaid = !beforeSubscriptionPaid && afterSubscriptionPaid;
    return changedToPaidPlan || extendedExpiry || becamePaid;
  }

  static bool _expiryExtended(DateTime? before, DateTime? after) {
    if (after == null) return false;
    if (before == null) return true;
    return after.difference(before) > const Duration(hours: 1);
  }

  Future<SubscriptionCatalog?> _readCache(
    int nowMs, {
    required bool ignoreTtl,
  }) async {
    try {
      final prefs = await _prefsProvider();
      final fetchedAtMs = prefs.getInt(_cacheTimestampKey);
      final rawJson = prefs.getString(_cacheJsonKey);
      if (fetchedAtMs == null || rawJson == null || rawJson.trim().isEmpty) {
        return null;
      }
      if (!ignoreTtl) {
        final ageMs = nowMs - fetchedAtMs;
        if (ageMs < 0 || ageMs >= cacheTtl.inMilliseconds) return null;
      }
      final decoded = jsonDecode(rawJson);
      final plans = SubscriptionPlan.listFromJson(decoded);
      if (plans.isEmpty) return null;
      final providers = SubscriptionPlan.providersFromJson(decoded);
      return SubscriptionCatalog(
        plans: plans,
        providers: providers.isNotEmpty ? providers : const ['mercadopago'],
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCache(SubscriptionCatalog catalog, int nowMs) async {
    try {
      final prefs = await _prefsProvider();
      final payload = jsonEncode(<String, dynamic>{
        'plans': catalog.plans.map((p) => p.toJson()).toList(growable: false),
        'providers': catalog.providers,
      });
      await prefs.setString(_cacheJsonKey, payload);
      await prefs.setInt(_cacheTimestampKey, nowMs);
    } catch (_) {}
  }
}
