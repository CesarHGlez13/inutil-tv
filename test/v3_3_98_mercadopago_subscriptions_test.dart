import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/subscription_plan.dart';
import 'package:tubotv/services/firebase_auth_service.dart';
import 'package:tubotv/services/subscriptions_service.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/theme/app_colors.dart';
import 'package:tubotv/theme/app_theme.dart';
import 'package:tubotv/widgets/inutil_auth_gate.dart';
import 'package:tubotv/widgets/subscription_sheet.dart';

const String _kUnifiedPlansPayload = '''
{
  "ok": true,
  "plans": [
    {"id": "free_active_15d", "name": "Acceso Gratis (15 días · Music + TV)", "apps": ["music", "tv"], "price": 0, "currency": "MXN", "cycleDays": 15, "deviceLimit": 2, "lifetime": false},
    {"id": "inutix_weekly", "name": "Inutix Music + TV (Semanal)", "apps": ["music", "tv"], "price": 30, "currency": "MXN", "cycleDays": 7, "deviceLimit": 3, "lifetime": false},
    {"id": "inutix_monthly", "name": "Inutix Music + TV (Mensual)", "apps": ["music", "tv"], "price": 100, "currency": "MXN", "cycleDays": 30, "deviceLimit": 3, "lifetime": false},
    {"id": "inutix_annual", "name": "Inutix Music + TV (Anual)", "apps": ["music", "tv"], "price": 999, "currency": "MXN", "cycleDays": 365, "deviceLimit": 3, "lifetime": false}
  ],
  "providers": ["mercadopago"]
}
''';

Widget _wrapDark(Widget child) => MaterialApp(
      theme: AppColors.buildDarkTheme(
        accent: AppAccent.white,
        surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
        visualTheme: AppVisualTheme.inutixOriginal,
        shapeStyle: AppShapeStyle.organic,
      ),
      home: Scaffold(body: child),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TvModeService.instance.setForTest(detectedTv: false);
  });

  group('Prueba gratis 3 días (TrialStatusBanner)', () {
    testWidgets('muestra aviso cuando subscriptionStatus==trialing o planId==trial con días y fecha DD/MM', (tester) async {
      final expires = DateTime.now().add(const Duration(days: 2, hours: 10));
      final dd = expires.day.toString().padLeft(2, '0');
      final mm = expires.month.toString().padLeft(2, '0');

      final trialUser = InutilUser(
        uid: 'u_trial',
        email: 'nuevo@ejemplo.com',
        status: 'active',
        isActive: true,
        planId: 'trial',
        subscriptionStatus: 'trialing',
        accountDurationDays: 3,
        accountExpiresAt: expires,
        trialUsed: true,
      );

      expect(trialUser.isTrialing, isTrue);
      expect(trialUser.trialDaysRemaining, 3);
      expect(
        formatTrialBannerText(trialUser),
        'Prueba gratis activa · te quedan 3 días (vence el $dd/$mm)',
      );

      await tester.pumpWidget(
        _wrapDark(TrialStatusBanner(userOverride: trialUser)),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('trial-status-banner')), findsOneWidget);
      expect(
        find.text('Prueba gratis activa · te quedan 3 días (vence el $dd/$mm)'),
        findsOneWidget,
      );
      expect(find.text('Ver planes / Suscribirme'), findsOneWidget);
    });

    testWidgets('NO muestra banner invasivo en free_active_15d, cuenta activa sin trial o permanente', (tester) async {
      final future = DateTime.now().add(const Duration(days: 14));
      for (final user in [
        InutilUser(
          uid: 'u_free',
          email: 'free@ejemplo.com',
          status: 'active',
          isActive: true,
          planId: 'free_active_15d',
          subscriptionStatus: '',
          accountExpiresAt: future,
        ),
        InutilUser(
          uid: 'u_empty',
          email: 'legacy@ejemplo.com',
          status: 'active',
          isActive: true,
          planId: '',
          subscriptionStatus: '',
          accountExpiresAt: future,
        ),
        InutilUser(
          uid: 'u_paid',
          email: 'pro@ejemplo.com',
          status: 'active',
          isActive: true,
          planId: 'inutix_monthly',
          subscriptionStatus: 'active',
          accountExpiresAt: future,
        ),
        InutilUser(
          uid: 'u_perm',
          email: 'admin@ejemplo.com',
          role: 'admin',
          status: 'active',
          isActive: true,
          planId: 'trial',
          subscriptionStatus: 'trialing',
          accountExpiresAt: DateTime(2099, 12, 31),
        ),
      ]) {
        expect(user.isTrialing, isFalse);
        await tester.pumpWidget(
          _wrapDark(TrialStatusBanner(userOverride: user)),
        );
        await tester.pump();
        expect(find.byKey(const ValueKey('trial-status-banner')), findsNothing);
      }
    });
  });

  group('SubscriptionsService — Suscripción única Music + TV (/v1/subscriptions/*)', () {
    test('parsea los 4 planes MXN unificados y bloquea free_active_15d para checkout', () async {
      int getCalls = 0;
      int postCalls = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.toString() ==
                'https://api.inutix.com/v1/subscriptions/plans') {
          getCalls++;
          return http.Response(
            _kUnifiedPlansPayload,
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.method == 'POST') {
          postCalls++;
        }
        return http.Response('not found', 404);
      });

      final service = SubscriptionsService(
        httpClient: client,
        idTokenProvider: () async => 'tok_buyer_123',
      );

      final catalog = await service.fetchCatalog();
      expect(getCalls, 1);
      expect(catalog.plans.length, 4);
      expect(catalog.providers, const ['mercadopago']);
      expect(catalog.defaultProvider, 'mercadopago');

      final free = catalog.plans.firstWhere((p) => p.id == 'free_active_15d');
      expect(free.isCheckoutEligible, isFalse);

      // Guardrail: jamás enviar free_active_15d al servidor
      final blocked = await service.createCheckout(plan: free);
      expect(blocked.ok, isFalse);
      expect(postCalls, 0);
    });

    test('POST /v1/subscriptions/checkout envía Bearer token + inutix_monthly, recibe 201 init_point y abre navegador externo', () async {
      String? sentAuth;
      Map<String, dynamic>? sentBody;
      Uri? launchedUri;

      final client = MockClient((request) async {
        if (request.method == 'POST' &&
            request.url.toString() ==
                'https://api.inutix.com/v1/subscriptions/checkout') {
          sentAuth = request.headers['Authorization'];
          sentBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'ok': true,
              'init_point':
                  'https://www.mercadopago.com.mx/subscriptions/checkout?preapproval_id=pre_abc123',
              'preapprovalId': 'pre_abc123',
              'provider': 'mercadopago',
              'planId': 'inutix_monthly',
              'uid': 'uid_buyer_1',
            }),
            201,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('unexpected', 404);
      });

      final service = SubscriptionsService(
        httpClient: client,
        idTokenProvider: () async => 'jwt_trial_user_token',
        externalUrlLauncher: (uri) async {
          launchedUri = uri;
          return true;
        },
      );

      const monthlyPlan = SubscriptionPlan(
        id: 'inutix_monthly',
        name: 'Inutix Music + TV (Mensual)',
        apps: ['music', 'tv'],
        price: 100,
        currency: 'MXN',
        cycleDays: 30,
        deviceLimit: 3,
      );

      final res = await service.createCheckout(plan: monthlyPlan);
      expect(sentAuth, 'Bearer jwt_trial_user_token');
      expect(sentBody, <String, dynamic>{
        'planId': 'inutix_monthly',
        'provider': 'mercadopago',
      });
      expect(res.ok, isTrue);
      expect(res.statusCode, 201);
      expect(res.preapprovalId, 'pre_abc123');

      final opened = await service.openCheckoutUrl(res.initPoint);
      expect(opened, isTrue);
      expect(
        launchedUri.toString(),
        'https://www.mercadopago.com.mx/subscriptions/checkout?preapproval_id=pre_abc123',
      );
    });
  });

  group('SubscriptionSheet & InutilLicenseBlockedScreen — UI móvil y Smart TV', () {
    testWidgets('SubscriptionSheet muestra solo planes price > 0, destaca ahorro anual, abre init_point y reconsulta en onResume', (tester) async {
      Uri? launchedUri;
      int profileRefreshes = 0;
      int subPaidChecks = 0;
      bool subActivated = false;

      final client = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            _kUnifiedPlansPayload,
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response(
          jsonEncode({
            'ok': true,
            'init_point':
                'https://www.mercadopago.com.mx/subscriptions/checkout?preapproval_id=pre_100',
            'preapprovalId': 'pre_100',
            'provider': 'mercadopago',
            'planId': 'inutix_monthly',
            'uid': 'uid_buyer_2',
          }),
          201,
        );
      });

      final service = SubscriptionsService(
        httpClient: client,
        idTokenProvider: () async => 'jwt_buyer_2',
        uidProvider: () => 'uid_buyer_2',
        externalUrlLauncher: (uri) async {
          launchedUri = uri;
          return true;
        },
        profileRefresher: () async {
          profileRefreshes++;
        },
        subscriptionPaidChecker: (uid) async {
          subPaidChecks++;
          return subActivated;
        },
      );

      final trialUser = InutilUser(
        uid: 'uid_buyer_2',
        email: 'comprador@ejemplo.com',
        status: 'active',
        isActive: true,
        planId: 'trial',
        subscriptionStatus: 'trialing',
        accountDurationDays: 3,
        accountExpiresAt: DateTime.now().add(const Duration(days: 2)),
      );

      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        _wrapDark(
          SubscriptionSheet(service: service, userOverride: trialUser),
        ),
      );
      await tester.pumpAndSettle();

      // Solo planes con price > 0 (ignora free_active_15d)
      expect(
        find.byKey(const ValueKey('subscription-plan-inutix_monthly')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('subscription-plan-inutix_annual')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('subscription-plan-inutix_weekly')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('subscription-plan-free_active_15d')),
        findsNothing,
      );
      expect(
        find.text('Una sola suscripción incluye Inutix Music + Inutix TV'),
        findsOneWidget,
      );
      expect(find.text(r'Ahorras $201 · 2 meses gratis'), findsOneWidget);

      // Tocar Suscribirme en inutix_monthly
      await tester.tap(
        find.byKey(const ValueKey('subscription-buy-inutix_monthly')),
      );
      await tester.pumpAndSettle();

      expect(
        launchedUri.toString(),
        'https://www.mercadopago.com.mx/subscriptions/checkout?preapproval_id=pre_100',
      );
      expect(
        find.byKey(const ValueKey('subscription-check-status-btn')),
        findsOneWidget,
      );

      // Regreso a la app (onResume) -> reconsulta automáticamente
      subActivated = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(profileRefreshes, 1);
      expect(subPaidChecks, 1);
      expect(
        find.text('¡Suscripción confirmada! Tu cuenta Inutix ya está activa.'),
        findsOneWidget,
      );
    });

    testWidgets('SubscriptionSheet en Smart TV muestra código QR de Mercado Pago sin requerir navegador', (tester) async {
      TvModeService.instance.setForTest(detectedTv: true);
      bool browserCalled = false;

      final client = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            _kUnifiedPlansPayload,
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response(
          jsonEncode({
            'ok': true,
            'init_point':
                'https://www.mercadopago.com.mx/subscriptions/checkout?preapproval_id=pre_tv_qr',
            'preapprovalId': 'pre_tv_qr',
            'provider': 'mercadopago',
            'planId': 'inutix_annual',
            'uid': 'uid_tv_1',
          }),
          201,
        );
      });

      final service = SubscriptionsService(
        httpClient: client,
        idTokenProvider: () async => 'jwt_tv_1',
        externalUrlLauncher: (_) async {
          browserCalled = true;
          return false;
        },
      );

      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        _wrapDark(SubscriptionSheet(service: service)),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('subscription-buy-inutix_annual')),
      );
      await tester.pumpAndSettle();

      expect(browserCalled, isFalse);
      expect(
        find.byKey(const ValueKey('subscription-checkout-qr-card')),
        findsOneWidget,
      );
    });

    testWidgets('InutilLicenseBlockedScreen muestra directamente planes Mercado Pago en pending/expired y los oculta en suspendida', (tester) async {
      final client = MockClient((request) async {
        return http.Response(
          _kUnifiedPlansPayload,
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final service = SubscriptionsService(httpClient: client);

      tester.view.physicalSize = const Size(430, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // LICENSE_PENDING -> planes embebidos directamente
      await tester.pumpWidget(
        _wrapDark(
          InutilLicenseBlockedScreen(
            user: const InutilUser(
              uid: 'u1',
              email: 'nuevo@ejemplo.com',
              status: 'pending',
              isActive: false,
            ),
            subscriptionsService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('blocked-inline-subscriptions')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('subscription-buy-inutix_monthly')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('subscription-plan-free_active_15d')),
        findsNothing,
      );

      // LICENSE_EXPIRED -> planes embebidos directamente
      await tester.pumpWidget(
        _wrapDark(
          InutilLicenseBlockedScreen(
            user: InutilUser(
              uid: 'u2',
              email: 'vencido@ejemplo.com',
              status: 'active',
              isActive: true,
              accountExpiresAt: DateTime(2025, 1, 1),
            ),
            subscriptionsService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('blocked-inline-subscriptions')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('subscription-buy-inutix_annual')),
        findsOneWidget,
      );

      // Suspendida -> oculta opciones de pago
      await tester.pumpWidget(
        _wrapDark(
          InutilLicenseBlockedScreen(
            user: const InutilUser(
              uid: 'u3',
              email: 'suspendido@ejemplo.com',
              status: 'blocked',
              isActive: false,
            ),
            subscriptionsService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('blocked-inline-subscriptions')),
        findsNothing,
      );
    });
  });
}
