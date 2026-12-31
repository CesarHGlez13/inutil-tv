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

const String _kLivePlansPayload = '''
{
  "ok": true,
  "plans": [
    {"id": "free_active_15d", "name": "Acceso Gratis (regla de 15 días)", "apps": ["music", "tv"], "price": 0, "currency": "MXN", "cycleDays": 15, "deviceLimit": 2, "lifetime": false},
    {"id": "music_pro_monthly", "name": "Inutix Music Pro (mensual)", "apps": ["music"], "price": 99, "currency": "MXN", "cycleDays": 30, "deviceLimit": 2, "lifetime": false},
    {"id": "music_pro_annual", "name": "Inutix Music Pro (anual)", "apps": ["music"], "price": 899, "currency": "MXN", "cycleDays": 365, "deviceLimit": 2, "lifetime": false},
    {"id": "tv_pro_monthly", "name": "Inutix TV Pro (mensual)", "apps": ["tv"], "price": 99, "currency": "MXN", "cycleDays": 30, "deviceLimit": 2, "lifetime": false},
    {"id": "tv_pro_annual", "name": "Inutix TV Pro (anual)", "apps": ["tv"], "price": 899, "currency": "MXN", "cycleDays": 365, "deviceLimit": 2, "lifetime": false},
    {"id": "inutix_combo_monthly", "name": "Combo Familia Inutix (mensual)", "apps": ["music", "tv"], "price": 149, "currency": "MXN", "cycleDays": 30, "deviceLimit": 3, "lifetime": false},
    {"id": "inutix_combo_annual", "name": "Combo Familia Inutix (anual)", "apps": ["music", "tv"], "price": 1299, "currency": "MXN", "cycleDays": 365, "deviceLimit": 3, "lifetime": false}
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

  group('SubscriptionsService — Mercado Pago Live (/v1/subscriptions/*)', () {
    test('parsea los 7 planes MXN, proveedores y bloquea free_active_15d para checkout', () async {
      int getCalls = 0;
      int postCalls = 0;
      final client = MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.toString() ==
                'https://api.inutix.com/v1/subscriptions/plans') {
          getCalls++;
          return http.Response(
            _kLivePlansPayload,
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
      expect(catalog.plans.length, 7);
      expect(catalog.providers, const ['mercadopago']);
      expect(catalog.defaultProvider, 'mercadopago');

      final free = catalog.plans.firstWhere((p) => p.id == 'free_active_15d');
      expect(free.isFree, isTrue);
      expect(free.isCheckoutEligible, isFalse);
      expect(free.formattedPrice(), 'Gratis');

      final comboAnnual =
          catalog.plans.firstWhere((p) => p.id == 'inutix_combo_annual');
      expect(comboAnnual.isCheckoutEligible, isTrue);
      expect(comboAnnual.formattedPrice(), r'$1,299 MXN');
      expect(comboAnnual.isCombo, isTrue);
      expect(comboAnnual.deviceLimit, 3);

      // Guardrail: jamás enviar free_active_15d al servidor
      final blocked = await service.createCheckout(plan: free);
      expect(blocked.ok, isFalse);
      expect(postCalls, 0);

      // Segunda llamada usa caché de 5 min sin golpear red
      final cached = await service.fetchCatalog();
      expect(cached.plans.length, 7);
      expect(getCalls, 1);
    });

    test('POST /v1/subscriptions/checkout envía Bearer token, recibe 201 init_point y abre navegador externo', () async {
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
              'planId': 'tv_pro_monthly',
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
        idTokenProvider: () async => 'jwt_pending_user_token',
        externalUrlLauncher: (uri) async {
          launchedUri = uri;
          return true;
        },
      );

      const tvPlan = SubscriptionPlan(
        id: 'tv_pro_monthly',
        name: 'Inutix TV Pro (mensual)',
        apps: ['tv'],
        price: 99,
        currency: 'MXN',
        cycleDays: 30,
        deviceLimit: 2,
      );

      final res = await service.createCheckout(plan: tvPlan);
      expect(sentAuth, 'Bearer jwt_pending_user_token');
      expect(sentBody, <String, dynamic>{
        'planId': 'tv_pro_monthly',
        'provider': 'mercadopago',
      });
      expect(res.ok, isTrue);
      expect(res.statusCode, 201);
      expect(res.preapprovalId, 'pre_abc123');
      expect(res.hasValidInitPoint, isTrue);

      final opened = await service.openCheckoutUrl(res.initPoint);
      expect(opened, isTrue);
      expect(
        launchedUri.toString(),
        'https://www.mercadopago.com.mx/subscriptions/checkout?preapproval_id=pre_abc123',
      );
    });
  });

  group('SubscriptionSheet & InutilLicenseBlockedScreen — UI móvil y Smart TV', () {
    testWidgets('SubscriptionSheet muestra planes TV/Combo, deja free_active_15d informativo, abre init_point y reconsulta en onResume', (tester) async {
      Uri? launchedUri;
      int profileRefreshes = 0;
      int subPaidChecks = 0;
      bool subActivated = false;

      final client = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            _kLivePlansPayload,
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }
        if (request.method == 'POST') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'init_point':
                  'https://www.mercadopago.com.mx/subscriptions/checkout?preapproval_id=pre_tv_99',
              'preapprovalId': 'pre_tv_99',
              'provider': 'mercadopago',
              'planId': 'tv_pro_monthly',
              'uid': 'uid_buyer_2',
            }),
            201,
          );
        }
        return http.Response('err', 500);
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

      const pendingUser = InutilUser(
        uid: 'uid_buyer_2',
        email: 'comprador@ejemplo.com',
        status: 'pending',
        isActive: false,
      );

      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        _wrapDark(
          SubscriptionSheet(service: service, userOverride: pendingUser),
        ),
      );
      await tester.pumpAndSettle();

      // Planes visibles para TV + Combo + free informativo (sin botón de compra)
      expect(
        find.byKey(const ValueKey('subscription-plan-inutix_combo_monthly')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('subscription-plan-tv_pro_monthly')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('subscription-buy-tv_pro_monthly')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('subscription-buy-free_active_15d')),
        findsNothing,
      );

      // Tocar Suscribirme en tv_pro_monthly -> crea checkout y lanza navegador externo
      await tester.tap(
        find.byKey(const ValueKey('subscription-buy-tv_pro_monthly')),
      );
      await tester.pumpAndSettle();

      expect(
        launchedUri.toString(),
        'https://www.mercadopago.com.mx/subscriptions/checkout?preapproval_id=pre_tv_99',
      );
      expect(
        find.byKey(const ValueKey('subscription-check-status-btn')),
        findsOneWidget,
      );

      // Simula regreso a la app tras pagar (onResume) -> reconsulta automáticamente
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
            _kLivePlansPayload,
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
            'planId': 'inutix_combo_monthly',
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
        find.byKey(const ValueKey('subscription-buy-inutix_combo_monthly')),
      );
      await tester.pumpAndSettle();

      expect(browserCalled, isFalse);
      expect(
        find.byKey(const ValueKey('subscription-checkout-qr-card')),
        findsOneWidget,
      );
    });

    testWidgets('InutilLicenseBlockedScreen muestra CTA de Mercado Pago en pending/expired y lo oculta en suspendida', (tester) async {
      tester.view.physicalSize = const Size(430, 932);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Cuenta pending -> botón "Activar con Mercado Pago"
      await tester.pumpWidget(
        _wrapDark(
          const InutilLicenseBlockedScreen(
            user: InutilUser(
              uid: 'u1',
              email: 'nuevo@ejemplo.com',
              status: 'pending',
              isActive: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('blocked-open-subscriptions-btn')),
        findsOneWidget,
      );
      expect(find.text('Activar con Mercado Pago'), findsOneWidget);

      // Cuenta expirada -> botón "Renovar con Mercado Pago"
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
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('blocked-open-subscriptions-btn')),
        findsOneWidget,
      );
      expect(find.text('Renovar con Mercado Pago'), findsOneWidget);

      // Cuenta suspendida -> sin botón de compra
      await tester.pumpWidget(
        _wrapDark(
          const InutilLicenseBlockedScreen(
            user: InutilUser(
              uid: 'u3',
              email: 'suspendido@ejemplo.com',
              status: 'blocked',
              isActive: false,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('blocked-open-subscriptions-btn')),
        findsNothing,
      );
    });
  });
}
