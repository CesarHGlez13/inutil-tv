import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/app_remote_config_service.dart';
import 'package:tubotv/services/app_settings_service.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/theme/inutix_seasonal_theme.dart';
import 'package:tubotv/theme/new_year_countdown.dart';
import 'package:tubotv/widgets/global_seasonal_overlay.dart';
import 'package:tubotv/widgets/new_year_countdown_banner.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    DeviceTimeZoneResolver.instance.resetForTesting();
    AppRemoteConfigService.instance.resetForTesting();
    await AppSettingsService.instance.load(force: true);
    await AppSettingsService.instance.setSeasonalDecorationsEnabled(true);
    TvModeService.instance.setForTest(detectedTv: false);
  });

  tearDown(() {
    DeviceTimeZoneResolver.instance.resetForTesting();
    AppRemoteConfigService.instance.resetForTesting();
  });

  group('DeviceTimeZoneResolver + default showcase CDMX', () {
    test('default showcase city is Ciudad de México (mexico_city)', () {
      expect(kDefaultNewYearShowcaseCityId, 'mexico_city');
      expect(
        kNewYearCities.any((c) => c.id == 'mexico_city'),
        isTrue,
      );
    });

    test('fallback chain: OS -> cache -> country fallback -> UTC', () async {
      // 1. OS succeeds and caches IANA ID
      final osResolver = DeviceTimeZoneResolver(
        localTimezoneFetcher: () async => 'America/Mexico_City',
      );
      final fromOs = await osResolver.initialize(countryCodeOverride: 'MX');
      expect(fromOs.ianaId, 'America/Mexico_City');
      expect(fromOs.source, DeviceTimeZoneSource.device);

      // 2. OS fails -> recovers from SharedPreferences cache
      final cacheResolver = DeviceTimeZoneResolver(
        localTimezoneFetcher: () async => throw StateError('os unavailable'),
      );
      final fromCache = await cacheResolver.initialize(
        countryCodeOverride: 'US',
      );
      expect(fromCache.ianaId, 'America/Mexico_City');
      expect(fromCache.source, DeviceTimeZoneSource.cache);

      // 3. OS fails & empty cache -> country fallback
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final countryResolver = DeviceTimeZoneResolver(
        localTimezoneFetcher: () async => '',
      );
      final fromCountry = await countryResolver.initialize(
        countryCodeOverride: 'MX',
      );
      expect(fromCountry.ianaId, 'America/Mexico_City');
      expect(fromCountry.source, DeviceTimeZoneSource.countryFallback);

      // 4. OS fails, empty cache & unknown country -> UTC
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final utcResolver = DeviceTimeZoneResolver(
        localTimezoneFetcher: () async => '',
      );
      final fromUtc = await utcResolver.initialize(countryCodeOverride: 'ZZ');
      expect(fromUtc.ianaId, 'UTC');
      expect(fromUtc.source, DeviceTimeZoneSource.utcFallback);
    });
  });

  group('Regla estacional: christmasLight / christmas / winter / newYear noon-to-noon', () {
    final cdmxZone = DeviceTimeZoneResolver.instance
        .resolveByIanaId('America/Mexico_City', countryCode: 'MX')
        .spec;

    test('separa christmasLight (1-23 dic), christmas (24-25 dic) y winter (26-30 dic y ene fuera de Reyes)', () {
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2026, 12, 1, 18),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.christmasLight,
      );
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2026, 12, 23, 18),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.christmasLight,
      );
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2026, 12, 24, 18),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.christmas,
      );
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2026, 12, 25, 18),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.christmas,
      );
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2026, 12, 26, 18),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.winter,
      );
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2026, 12, 30, 18),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.winter,
      );
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2027, 1, 2, 18),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.winter,
      );
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2027, 1, 5, 18),
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.threeKings,
      );
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: DateTime.utc(2027, 1, 5, 18),
          countryCode: 'US',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.winter,
      );
    });

    test('límites exactos noon-to-noon en America/Mexico_City (UTC-6): 30 dic, 31 dic 11:59/12:00, 1 ene 00:00-11:59 y 1 ene 12:00', () {
      // CDMX es UTC-6 en diciembre/enero.
      // 30 dic 2026 23:59 CDMX = 31 dic 05:59 UTC (Sídney UTC+11 ya es 31 dic 16:59!)
      final dec30LateCdmx = DateTime.utc(2026, 12, 31, 5, 59);
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: dec30LateCdmx,
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.winter,
      );

      // 31 dic 2026 11:59 CDMX = 31 dic 17:59 UTC (Sídney ya es 1 ene 04:59!)
      final dec31_1159Cdmx = DateTime.utc(2026, 12, 31, 17, 59);
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: dec31_1159Cdmx,
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.winter,
      );
      expect(
        isNewYearWindowForUserZone(now: dec31_1159Cdmx, userZoneSpec: cdmxZone),
        isFalse,
      );

      // 31 dic 2026 12:00 CDMX = 31 dic 18:00 UTC -> abre ventana de cuenta regresiva
      // (con fireworksLeadHours=0 por defecto, el tema permanece en winter y los
      // fuegos artificiales arrancan exactamente a medianoche del 1 ene).
      final dec31_1200Cdmx = DateTime.utc(2026, 12, 31, 18, 0);
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: dec31_1200Cdmx,
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.winter,
      );
      expect(
        isNewYearWindowForUserZone(now: dec31_1200Cdmx, userZoneSpec: cdmxZone),
        isTrue,
      );
      expect(
        isNewYearFireworksWindowForUserZone(
          now: dec31_1200Cdmx,
          userZoneSpec: cdmxZone,
        ),
        isFalse,
      );

      // 1 ene 2027 00:00 CDMX = 1 ene 06:00 UTC -> sigue newYear + finaleBoost
      final jan1_0000Cdmx = DateTime.utc(2027, 1, 1, 6, 0);
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: jan1_0000Cdmx,
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.newYear,
      );
      expect(
        isNewYearFinaleWindow(now: jan1_0000Cdmx, userZoneSpec: cdmxZone),
        isTrue,
      );

      // 1 ene 2027 11:59 CDMX = 1 ene 17:59 UTC -> último minuto de newYear
      final jan1_1159Cdmx = DateTime.utc(2027, 1, 1, 17, 59);
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: jan1_1159Cdmx,
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.newYear,
      );

      // 1 ene 2027 12:00 CDMX = 1 ene 18:00 UTC -> cierra newYear y pasa a winter
      final jan1_1200Cdmx = DateTime.utc(2027, 1, 1, 18, 0);
      expect(
        resolveActiveSeasonalTheme(
          SeasonalEffectMode.auto,
          now: jan1_1200Cdmx,
          countryCode: 'MX',
          userZoneSpec: cdmxZone,
        ),
        ActiveSeasonalTheme.winter,
      );
      expect(
        isNewYearWindowForUserZone(now: jan1_1200Cdmx, userZoneSpec: cdmxZone),
        isFalse,
      );
    });
  });

  group('Presupuestos y montajes acotados (paridad Music + cap TV)', () {
    test('presupuestos exactos: homeHeader 14/0.42, playerTop 18/0.55 en newYear, globalAmbient 18/0.36, authScreen 22/0.62', () {
      expect(kShowSeasonalQaPreviewStudio, isFalse);

      expect(
        effectiveSeasonalParticleCount(
          SeasonalSurfaceVariant.homeHeader,
          reducedMotion: false,
        ),
        14,
      );
      expect(
        effectiveSeasonalOpacityScale(
          SeasonalSurfaceVariant.homeHeader,
          reducedMotion: false,
        ),
        0.42,
      );

      expect(
        effectiveSeasonalParticleCount(
          SeasonalSurfaceVariant.playerTop,
          reducedMotion: false,
          theme: ActiveSeasonalTheme.newYear,
        ),
        18,
      );
      expect(
        effectiveSeasonalOpacityScale(
          SeasonalSurfaceVariant.playerTop,
          reducedMotion: false,
          theme: ActiveSeasonalTheme.newYear,
        ),
        0.55,
      );
      expect(
        effectiveSeasonalParticleCount(
          SeasonalSurfaceVariant.playerTop,
          reducedMotion: false,
          theme: ActiveSeasonalTheme.winter,
        ),
        8,
      );
      expect(
        effectiveSeasonalOpacityScale(
          SeasonalSurfaceVariant.playerTop,
          reducedMotion: false,
          theme: ActiveSeasonalTheme.winter,
        ),
        0.28,
      );

      expect(
        effectiveSeasonalParticleCount(
          SeasonalSurfaceVariant.globalAmbient,
          reducedMotion: false,
        ),
        18,
      );
      expect(
        effectiveSeasonalOpacityScale(
          SeasonalSurfaceVariant.globalAmbient,
          reducedMotion: false,
        ),
        0.36,
      );
      expect(
        effectiveSeasonalOpacityScale(
          SeasonalSurfaceVariant.globalAmbient,
          reducedMotion: true,
        ),
        0.24,
      );

      expect(
        effectiveSeasonalParticleCount(
          SeasonalSurfaceVariant.authScreen,
          reducedMotion: false,
        ),
        22,
      );
      expect(
        effectiveSeasonalOpacityScale(
          SeasonalSurfaceVariant.authScreen,
          reducedMotion: false,
        ),
        0.62,
      );
    });

    test('snowRenderProfileForTheme distingue christmasLight, winter y christmas', () {
      final light = snowRenderProfileForTheme(
        ActiveSeasonalTheme.christmasLight,
        requestedCount: 14,
        drawTopFrostRim: true,
      );
      final winter = snowRenderProfileForTheme(
        ActiveSeasonalTheme.winter,
        requestedCount: 14,
        drawTopFrostRim: true,
      );
      final full = snowRenderProfileForTheme(
        ActiveSeasonalTheme.christmas,
        requestedCount: 14,
        drawTopFrostRim: true,
      );

      expect(light.particleCount, 7);
      expect(light.festiveGlow, isFalse);
      expect(light.drawTopFrostRim, isFalse);

      expect(winter.particleCount, 7);
      expect(winter.winterPalette, isTrue);
      expect(winter.festiveGlow, isFalse);
      expect(winter.drawTopFrostRim, isFalse);

      expect(full.particleCount, 14);
      expect(full.festiveGlow, isTrue);
      expect(full.drawTopFrostRim, isTrue);
    });

    test('paintSeasonalParticles pinta newYear con finaleBoost y reducedMotion sin fallos', () {
      for (final finale in [false, true]) {
        for (final reduced in [false, true]) {
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder);
          paintSeasonalParticles(
            canvas: canvas,
            size: const Size(1280, 720),
            theme: ActiveSeasonalTheme.newYear,
            elapsedSeconds: 2.3,
            particleCount: 18,
            opacityScale: 0.55,
            reducedMotion: reduced,
            finaleBoost: finale,
          );
          recorder.endRecording().dispose();
        }
      }
    });
  });

  group('InutixGlobalSeasonalOverlay — PROHIBIDO pantalla completa fuera de día exacto', () {
    testWidgets('suprime pantalla completa en 30 dic (winter), 31 dic víspera (11:59 y 12:00 CDMX) y 1 ene >=12:00', (tester) async {
      for (final instant in [
        DateTime.utc(2026, 12, 30, 18, 0), // 30 dic 12:00 CDMX
        DateTime.utc(2026, 12, 31, 17, 59), // 31 dic 11:59 CDMX (Sídney ya 1 ene!)
        DateTime.utc(2026, 12, 31, 18, 0), // 31 dic 12:00 CDMX (víspera: solo header/countdown, no pantalla completa)
        DateTime.utc(2027, 1, 1, 5, 59), // 31 dic 23:59 CDMX (víspera)
        DateTime.utc(2027, 1, 1, 18, 0), // 1 ene 12:00 CDMX
        DateTime.utc(2026, 12, 15, 18, 0), // christmasLight
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: InutixGlobalSeasonalOverlay(
              nowOverride: instant,
              userTimeZoneOverride: 'America/Mexico_City',
              countryCodeOverride: 'MX',
              languageCodeOverride: 'es',
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(InutixSeasonalOverlay), findsNothing);
      }
    });

    testWidgets('renderiza globalAmbient solo en día exacto (24-25 dic, 1 ene 00:00 -> 11:59 CDMX)', (tester) async {
      for (final instant in [
        DateTime.utc(2026, 12, 24, 18, 0), // 24 dic CDMX -> christmas
        DateTime.utc(2027, 1, 1, 6, 0), // 1 ene 00:00 CDMX -> newYear
        DateTime.utc(2027, 1, 1, 17, 59), // 1 ene 11:59 CDMX -> newYear
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: InutixGlobalSeasonalOverlay(
              nowOverride: instant,
              userTimeZoneOverride: 'America/Mexico_City',
              countryCodeOverride: 'MX',
              languageCodeOverride: 'es',
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(InutixSeasonalOverlay), findsOneWidget);
      }
    });

    test('saludo ¡Feliz Año Nuevo! solo aparece el 1 ene (nunca el 31 dic)', () {
      expect(
        resolveSeasonalGreeting(
          now: DateTime(2026, 12, 31, 11, 0),
          countryCode: 'MX',
          spanish: true,
          firstName: 'Cesar',
        ),
        isNull,
      );
      expect(
        resolveSeasonalGreeting(
          now: DateTime(2026, 12, 31, 23, 59),
          countryCode: 'MX',
          spanish: true,
          firstName: 'Cesar',
        ),
        isNull,
      );
      expect(
        resolveSeasonalGreeting(
          now: DateTime(2027, 1, 1, 0, 0),
          countryCode: 'MX',
          spanish: true,
          firstName: 'Cesar',
        ),
        '¡Feliz Año Nuevo, Cesar!',
      );
      expect(
        resolveSeasonalGreeting(
          now: DateTime(2027, 1, 1, 16, 30),
          countryCode: 'MX',
          spanish: true,
          firstName: 'Cesar',
        ),
        '¡Feliz Año Nuevo, Cesar!',
      );
    });
  });

  group('NewYearCountdownBanner — límites exactos en UI', () {
    Widget buildBanner(DateTime nowUtc) => MaterialApp(
          home: Scaffold(
            body: NewYearCountdownBanner(
              nowOverride: nowUtc,
              userTimeZoneOverride: 'America/Mexico_City',
              countryCodeOverride: 'MX',
              spanishOverride: true,
            ),
          ),
        );

    testWidgets('oculto en 30 dic y 31 dic 11:59 CDMX aunque Sídney ya esté en 31 dic / 1 ene', (tester) async {
      for (final instant in [
        DateTime.utc(2026, 12, 30, 18, 0),
        DateTime.utc(2026, 12, 31, 17, 59),
      ]) {
        await tester.pumpWidget(buildBanner(instant));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('home-new-year-countdown-banner')),
          findsNothing,
        );
      }
    });

    testWidgets('visible en 31 dic 12:00 CDMX con dígitos, tu zona IANA y CDMX por defecto (sin fuegos previos con fireworksLeadHours=0)', (tester) async {
      await tester.pumpWidget(buildBanner(DateTime.utc(2026, 12, 31, 18, 0)));
      await tester.pump();

      expect(
        find.byKey(const ValueKey('home-new-year-countdown-banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home-new-year-user-zone-countdown')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('ny-digits-hours')), findsOneWidget);
      expect(
        find.text('Tu zona · America/Mexico_City'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home-new-year-active-city')),
        findsOneWidget,
      );
      expect(find.text('Ciudad de México'), findsOneWidget);
      // Con fireworksLeadHours=0 (producción actual), sin fuegos antes de medianoche.
      expect(
        find.byKey(const ValueKey('home-new-year-fireworks-layer')),
        findsNothing,
      );
    });

    testWidgets('1 ene 00:00–11:59 CDMX: SOLO «¡Feliz Año Nuevo!» + fuegos, sin dígitos ni ciudades', (tester) async {
      for (final instant in [
        DateTime.utc(2027, 1, 1, 6, 0), // 1 ene 00:00 CDMX
        DateTime.utc(2027, 1, 1, 17, 59), // 1 ene 11:59 CDMX
      ]) {
        await tester.pumpWidget(buildBanner(instant));
        await tester.pump();

        expect(
          find.byKey(const ValueKey('home-new-year-countdown-banner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('home-new-year-user-zone-passed')),
          findsOneWidget,
        );
        expect(find.text('¡Feliz Año Nuevo!'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('home-new-year-fireworks-layer')),
          findsOneWidget,
        );
        // CERO dígitos y CERO ciudades
        expect(find.byKey(const ValueKey('ny-digits-days')), findsNothing);
        expect(find.byKey(const ValueKey('ny-digits-hours')), findsNothing);
        expect(find.byKey(const ValueKey('ny-digits-minutes')), findsNothing);
        expect(find.byKey(const ValueKey('ny-digits-seconds')), findsNothing);
        expect(
          find.byKey(const ValueKey('home-new-year-active-city')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('ny-city-chip-mexico_city')),
          findsNothing,
        );
      }
    });

    testWidgets('desde 1 ene 12:00 CDMX el banner queda oculto', (tester) async {
      await tester.pumpWidget(buildBanner(DateTime.utc(2027, 1, 1, 18, 0)));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('home-new-year-countdown-banner')),
        findsNothing,
      );
    });
  });
}
