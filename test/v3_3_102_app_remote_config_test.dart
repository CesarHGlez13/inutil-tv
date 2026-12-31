import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/screens/about_screen.dart';
import 'package:tubotv/services/app_remote_config_service.dart';
import 'package:tubotv/services/app_settings_service.dart';
import 'package:tubotv/services/subscriptions_service.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/theme/app_colors.dart';
import 'package:tubotv/theme/app_theme.dart';
import 'package:tubotv/theme/inutix_seasonal_theme.dart';
import 'package:tubotv/theme/new_year_countdown.dart';
import 'package:tubotv/widgets/global_seasonal_overlay.dart';
import 'package:tubotv/widgets/new_year_countdown_banner.dart';
import 'package:url_launcher/url_launcher.dart';

const String _kLiveContractJson = '''
{
  "ok": true,
  "revision": "remote-config-2026-12-31T18:32:12Z#2",
  "ttlSeconds": 900,
  "seasonal": {
    "enabled": true,
    "defaultShowcaseCity": "mexico_city",
    "countdownLeadHours": 12,
    "countdownTailHours": 12,
    "fireworksLeadHours": 0,
    "fireworksTailHours": 12,
    "globalAmbientNewYearStartHour": 0,
    "globalAmbientNewYearEndHour": 12,
    "newYearGreetingDates": ["01-01"],
    "christmasLightRange": ["12-01", "12-23"],
    "christmasRange": ["12-24", "12-25"],
    "winterRanges": [["12-26", "12-31"], ["01-01", "01-06"]],
    "disabledThemes": [],
    "customEvents": []
  },
  "checkout": {
    "androidBrowserMode": "chrome_custom_tabs"
  },
  "featureFlags": {
    "wrappedEnabled": true,
    "liveRoomsEnabled": true,
    "playerSeasonalOverlayEnabled": true
  }
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    AppRemoteConfigService.instance.resetForTesting();
    DeviceTimeZoneResolver.instance.resetForTesting();
    await AppSettingsService.instance.load(force: true);
    await AppSettingsService.instance.setSeasonalDecorationsEnabled(true);
    TvModeService.instance.setForTest(detectedTv: false);
  });

  tearDown(() {
    AppRemoteConfigService.instance.resetForTesting();
    DeviceTimeZoneResolver.instance.resetForTesting();
  });

  group('AppRemoteConfigService — GET /v1/app/config?app=tv (ETag, 304, Failover, Circuit Breaker)', () {
    test('parsea contrato exacto, persiste ETag en SharedPreferences y maneja 304 Not Modified', () async {
      DateTime fakeNow = DateTime.utc(2026, 12, 31, 18, 30);
      final receivedIfNoneMatch = <String?>[];
      int calls = 0;

      final client = MockClient((request) async {
        calls++;
        expect(
          request.url.toString(),
          'https://api.inutix.com/v1/app/config?app=tv',
        );
        receivedIfNoneMatch.add(request.headers['If-None-Match']);
        if (calls == 1) {
          return http.Response(
            _kLiveContractJson,
            200,
            headers: const {
              'content-type': 'application/json',
              'cache-control': 'public, max-age=900',
              'etag': 'W/"8ae297703ee1596313d02a43"',
            },
          );
        }
        return http.Response(
          '',
          304,
          headers: const {'etag': 'W/"8ae297703ee1596313d02a43"'},
        );
      });

      final service = AppRemoteConfigService(
        httpClient: client,
        idTokenProvider: () async => 'jwt_optional_token',
        clock: () => fakeNow,
      );

      // 1) Primer fetch -> 200 OK
      expect(await service.refresh(), isTrue);
      expect(service.revision, 'remote-config-2026-12-31T18:32:12Z#2');
      expect(service.etag, 'W/"8ae297703ee1596313d02a43"');
      expect(service.seasonal.fireworksLeadHours, 0);
      expect(service.seasonal.countdownLeadHours, 12);
      expect(
        service.checkout.androidBrowserMode,
        AndroidCheckoutBrowserMode.chromeCustomTabs,
      );
      expect(service.featureFlags.wrappedEnabled, isTrue);
      expect(service.featureFlags.liveRoomsEnabled, isTrue);
      expect(service.featureFlags.playerSeasonalOverlayEnabled, isTrue);
      expect(receivedIfNoneMatch, <String?>[null]);

      // 2) Dentro del TTL (900s) no hace petición redundante
      fakeNow = fakeNow.add(const Duration(minutes: 5));
      expect(await service.refresh(), isFalse);
      expect(calls, 1);

      // 3) Al vencer TTL -> envía If-None-Match y recibe 304 Not Modified
      fakeNow = fakeNow.add(const Duration(minutes: 12));
      expect(await service.refresh(), isTrue);
      expect(calls, 2);
      expect(receivedIfNoneMatch.last, 'W/"8ae297703ee1596313d02a43"');
      expect(service.revision, 'remote-config-2026-12-31T18:32:12Z#2');

      // 4) Nueva instancia restaura instantáneamente desde SharedPreferences
      final coldStart = AppRemoteConfigService(
        httpClient: client,
        clock: () => fakeNow,
      );
      await coldStart.loadFromCache();
      expect(coldStart.revision, 'remote-config-2026-12-31T18:32:12Z#2');
      expect(coldStart.etag, 'W/"8ae297703ee1596313d02a43"');
    });

    test('hace failover automático a backup.inutix.com y abre circuit breaker tras 2 fallos', () async {
      DateTime fakeNow = DateTime.utc(2026, 12, 31, 18, 30);
      final requestedHosts = <String>[];
      bool failAll = false;

      final client = MockClient((request) async {
        requestedHosts.add(request.url.host);
        if (failAll) return http.Response('down', 503);
        if (request.url.host == 'api.inutix.com') {
          return http.Response('gateway error', 502);
        }
        return http.Response(
          jsonEncode({
            'ok': true,
            'revision': 'backup-rev#9',
            'ttlSeconds': 900,
            'seasonal': {'fireworksLeadHours': 3},
            'checkout': {'androidBrowserMode': 'external_browser'},
            'featureFlags': {'wrappedEnabled': false},
          }),
          200,
          headers: const {'etag': 'W/"backup-etag"'},
        );
      });

      final service = AppRemoteConfigService(
        httpClient: client,
        idTokenProvider: () async => null,
        clock: () => fakeNow,
      );

      // Failover primary (502) -> backup (200)
      expect(await service.refresh(), isTrue);
      expect(requestedHosts, const ['api.inutix.com', 'backup.inutix.com']);
      expect(service.revision, 'backup-rev#9');
      expect(service.seasonal.fireworksLeadHours, 3);
      expect(
        service.checkout.androidBrowserMode,
        AndroidCheckoutBrowserMode.externalBrowser,
      );
      expect(service.featureFlags.wrappedEnabled, isFalse);

      // Vence TTL (15 min) y 2 fallos completos abren el circuit breaker (5 min)
      fakeNow = fakeNow.add(const Duration(minutes: 20));
      failAll = true;
      expect(await service.refresh(), isFalse);
      expect(service.isCircuitOpen, isFalse);
      expect(await service.refresh(), isFalse);
      expect(service.isCircuitOpen, isTrue);

      // Dentro de la ventana de 5 min del circuit breaker, NO dispara red
      final countBeforeSkip = requestedHosts.length;
      fakeNow = fakeNow.add(const Duration(minutes: 2));
      expect(await service.refresh(), isFalse);
      expect(requestedHosts.length, countBeforeSkip);

      // Network handoff reinicia el circuit breaker inmediatamente
      service.resetCircuitBreaker();
      expect(service.isCircuitOpen, isFalse);
    });
  });

  group('Control remoto en caliente: temporada, customEvents, disabledThemes, checkout y featureFlags', () {
    final cdmxZone = DeviceTimeZoneResolver.instance
        .resolveByIanaId('America/Mexico_City', countryCode: 'MX')
        .spec;

    testWidgets('fireworksLeadHours en caliente: 0 oculta fuegos en 31 dic 12:00; 12 los enciende sin OTA; seasonal.enabled=false oculta todo', (tester) async {
      final dec31NoonCdmx = DateTime.utc(2026, 12, 31, 18, 0);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NewYearCountdownBanner(
              nowOverride: dec31NoonCdmx,
              userTimeZoneOverride: 'America/Mexico_City',
              countryCodeOverride: 'MX',
              spanishOverride: true,
            ),
          ),
        ),
      );
      await tester.pump();

      // Default producción (fireworksLeadHours=0): banner visible, sin fuegos
      expect(
        find.byKey(const ValueKey('home-new-year-countdown-banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home-new-year-fireworks-layer')),
        findsNothing,
      );

      // Admin cambia fireworksLeadHours=12 y defaultShowcaseCity='tokyo' en caliente
      AppRemoteConfigService.instance.setConfigForTesting(
        const AppRemoteConfig(
          revision: 'hot#3',
          seasonal: SeasonalRemoteConfig(
            enabled: true,
            defaultShowcaseCity: 'tokyo',
            fireworksLeadHours: 12,
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('home-new-year-fireworks-layer')),
        findsOneWidget,
      );
      expect(find.text('Tokio'), findsOneWidget);

      // Admin apaga seasonal.enabled=false -> banner desaparece al instante
      AppRemoteConfigService.instance.setConfigForTesting(
        const AppRemoteConfig(
          revision: 'hot#4',
          seasonal: SeasonalRemoteConfig(enabled: false),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('home-new-year-countdown-banner')),
        findsNothing,
      );
    });

    test('disabledThemes, customEvents y globalAmbientNewYearStartHour/EndHour se respetan sin OTA', () {
      // 1) disabledThemes bloquea winter
      const cfgDisabledWinter = SeasonalRemoteConfig(
        disabledThemes: {'winter'},
      );
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2026, 12, 28, 18, 0),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
          remoteConfig: cfgDisabledWinter,
        ),
        ActiveSeasonalTheme.none,
      );

      // 2) customEvents activa tema + saludo personalizado en fecha MM-DD
      final cfgCustom = SeasonalRemoteConfig.fromJson(const <String, dynamic>{
        'customEvents': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'aniversario',
            'theme': 'patriotic',
            'start': '08-10',
            'end': '08-12',
            'countries': <String>['MX'],
            'greetingEs': '¡Feliz Aniversario Inutix',
          },
        ],
      });
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2026, 8, 11, 18, 0),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
          remoteConfig: cfgCustom,
        ),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolveSeasonalGreeting(
          now: DateTime(2026, 8, 11, 12, 0),
          countryCode: 'MX',
          spanish: true,
          firstName: 'Cesar',
          remoteConfig: cfgCustom,
        ),
        '¡Feliz Aniversario Inutix, Cesar',
      );

      // 3) globalAmbientNewYearStartHour=0, EndHour=6 restringe pantalla completa a 00:00–05:59
      const cfgShortGlobal = SeasonalRemoteConfig(
        globalAmbientNewYearStartHour: 0,
        globalAmbientNewYearEndHour: 6,
      );
      expect(
        isSeasonalCelebrationDay(
          ActiveSeasonalTheme.newYear,
          now: DateTime.utc(2027, 1, 1, 11, 59), // 05:59 CDMX
          userZoneSpec: cdmxZone,
          remoteConfig: cfgShortGlobal,
        ),
        isTrue,
      );
      expect(
        isSeasonalCelebrationDay(
          ActiveSeasonalTheme.newYear,
          now: DateTime.utc(2027, 1, 1, 12, 0), // 06:00 CDMX
          userZoneSpec: cdmxZone,
          remoteConfig: cfgShortGlobal,
        ),
        isFalse,
      );
    });

    test('checkout.androidBrowserMode cambia estrategia de apertura sin OTA', () async {
      final uri = Uri.parse(
        'https://www.mercadopago.com.mx/checkout/v1/redirect?pref_id=p1',
      );

      // 1) external_browser -> va directo a LaunchMode.externalApplication (sin Chrome Custom Tab)
      bool chromeCalled = false;
      final modesExt = <LaunchMode>[];
      expect(
        await SubscriptionsService.launchCheckoutUri(
          uri,
          androidBrowserMode: AndroidCheckoutBrowserMode.externalBrowser,
          androidChromeLauncher: (_) async {
            chromeCalled = true;
            return true;
          },
          launcher: (_, mode) async {
            modesExt.add(mode);
            return true;
          },
        ),
        isTrue,
      );
      expect(chromeCalled, isFalse);
      expect(modesExt, const [LaunchMode.externalApplication]);

      // 2) in_app_browser -> omite canal forzado de Chrome y usa LaunchMode.inAppBrowserView
      final modesInApp = <LaunchMode>[];
      expect(
        await SubscriptionsService.launchCheckoutUri(
          uri,
          androidBrowserMode: AndroidCheckoutBrowserMode.inAppBrowser,
          androidChromeLauncher: (_) async {
            chromeCalled = true;
            return true;
          },
          launcher: (_, mode) async {
            modesInApp.add(mode);
            return true;
          },
        ),
        isTrue,
      );
      expect(chromeCalled, isFalse);
      expect(modesInApp, const [LaunchMode.inAppBrowserView]);
    });

    testWidgets('featureFlags.wrappedEnabled=false oculta Wrapped en AboutScreen y globalAmbient respeta seasonal.enabled=false', (tester) async {
      AppRemoteConfigService.instance.setConfigForTesting(
        const AppRemoteConfig(
          revision: 'flags#1',
          seasonal: SeasonalRemoteConfig(enabled: false),
          featureFlags: FeatureFlagsRemoteConfig(wrappedEnabled: false),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppColors.buildDarkTheme(
            accent: AppAccent.white,
            surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
            visualTheme: AppVisualTheme.inutixOriginal,
            shapeStyle: AppShapeStyle.organic,
          ),
          home: Stack(
            children: [
              const AboutScreen(),
              Positioned.fill(
                child: InutixGlobalSeasonalOverlay(
                  nowOverride: DateTime.utc(2027, 1, 1, 7, 0),
                  userTimeZoneOverride: 'America/Mexico_City',
                  countryCodeOverride: 'MX',
                  languageCodeOverride: 'es',
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('about-wrapped')), findsNothing);
      expect(find.byType(InutixSeasonalOverlay), findsNothing);
    });
  });
}
