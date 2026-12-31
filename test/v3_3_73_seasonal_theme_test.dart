import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/screens/settings_screen.dart';
import 'package:tubotv/services/app_settings_service.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/theme/app_colors.dart';
import 'package:tubotv/theme/app_theme.dart';
import 'package:tubotv/theme/inutix_seasonal_theme.dart';

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: AppColors.buildDarkTheme(
      accent: AppAccent.white,
      surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
      visualTheme: AppVisualTheme.inutixOriginal,
      shapeStyle: AppShapeStyle.organic,
    ),
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettingsService.instance.load(force: true);
    await AppSettingsService.instance.setSeasonalDecorationsEnabled(true);
    TvModeService.instance.setForTest(detectedTv: false);
  });

  group('Motor estacional vectorial Inutix TV (19 temas + calendario regional)', () {
    test('modo producción activo (kShowSeasonalQaPreviewStudio == false) y exactamente 19 temas activos', () {
      expect(kShowSeasonalQaPreviewStudio, isFalse);
      final activeThemes = ActiveSeasonalTheme.values
          .where((t) => t != ActiveSeasonalTheme.none)
          .toList();
      expect(activeThemes.length, 19);
    });

    test('calendario regional sin GPS: Global, México/LATAM y Estados Unidos', () {
      // Global: Navidad, Año Nuevo, San Valentín / Namorados BR / Amor y Amistad CO, Pascua
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 12, 25), countryCode: 'MX'),
        ActiveSeasonalTheme.christmas,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 1, 1), countryCode: 'MX'),
        ActiveSeasonalTheme.newYear,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 2, 14), countryCode: 'MX'),
        ActiveSeasonalTheme.valentine,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 6, 12), countryCode: 'BR'),
        ActiveSeasonalTheme.valentine,
      );
      // 3er sábado de septiembre 2026 = 19 sep (Amor y Amistad CO)
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 9, 19), countryCode: 'CO'),
        ActiveSeasonalTheme.valentine,
      );
      // Pascua 2026 = 5 de abril
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 4, 5), countryCode: 'US'),
        ActiveSeasonalTheme.easter,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 4, 5), countryCode: 'MX'),
        ActiveSeasonalTheme.easter,
      );

      // México & LATAM: Día de Reyes (5-6 ene), Carnaval móvil (17 feb 2026), Primavera Norte/Sur,
      // Día de las Madres por país, Fiestas Patrias, Día de Muertos, Día de las Velitas CO (7-8 dic)
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 1, 6), countryCode: 'MX'),
        ActiveSeasonalTheme.threeKings,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 2, 17), countryCode: 'BR'),
        ActiveSeasonalTheme.carnival,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 3, 21), countryCode: 'MX'),
        ActiveSeasonalTheme.spring,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 9, 21), countryCode: 'AR'),
        ActiveSeasonalTheme.spring,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 5, 10), countryCode: 'MX'),
        ActiveSeasonalTheme.mothersDay,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 2, 24), countryCode: 'MX'),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 9, 15), countryCode: 'MX'),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 9, 16), countryCode: 'MX'),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 9, 7), countryCode: 'BR'),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 7, 9), countryCode: 'AR'),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 8, 25), countryCode: 'UY'),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 7, 28), countryCode: 'PE'),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 7, 20), countryCode: 'CO'),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 11, 2), countryCode: 'MX'),
        ActiveSeasonalTheme.halloweenDiaMuertos,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 12, 7), countryCode: 'CO'),
        ActiveSeasonalTheme.velitas,
      );

      // Estados Unidos: 4 de Julio, San Patricio, Memorial Day, Veterans Day, Juneteenth,
      // Halloween (en_US) vs Día de Muertos (es_US), Thanksgiving y 5 de Mayo (paleta MX)
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 7, 4), countryCode: 'US', languageCode: 'en'),
        ActiveSeasonalTheme.usIndependence,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 3, 17), countryCode: 'US', languageCode: 'en'),
        ActiveSeasonalTheme.stPatricks,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 5, 25), countryCode: 'US'),
        ActiveSeasonalTheme.usMemorial,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 11, 11), countryCode: 'US'),
        ActiveSeasonalTheme.usMemorial,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 6, 19), countryCode: 'US'),
        ActiveSeasonalTheme.juneteenth,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 10, 31), countryCode: 'US', languageCode: 'en'),
        ActiveSeasonalTheme.halloweenMist,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 11, 2), countryCode: 'US', languageCode: 'es'),
        ActiveSeasonalTheme.halloweenDiaMuertos,
      );
      expect(usThanksgivingDay(2026), 26);
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 11, 26), countryCode: 'US', languageCode: 'en'),
        ActiveSeasonalTheme.autumn,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 5, 5), countryCode: 'US'),
        ActiveSeasonalTheme.patriotic,
      );
      expect(
        resolvePatrioticPaletteCountryCode(countryCode: 'US', now: DateTime(2026, 5, 5)),
        'MX',
      );

      // Fecha normal y modo apagado
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.auto, now: DateTime(2026, 7, 15), countryCode: 'MX'),
        ActiveSeasonalTheme.none,
      );
      expect(
        resolveActiveSeasonalTheme(SeasonalEffectMode.off, now: DateTime(2026, 12, 25), countryCode: 'MX'),
        ActiveSeasonalTheme.none,
      );
    });

    test('resolveSeasonalGreeting responde solo en fechas festivas icónicas', () {
      expect(
        resolveSeasonalGreeting(now: DateTime(2026, 9, 15), countryCode: 'MX', spanish: true, firstName: 'César'),
        '¡Viva México, César!',
      );
      expect(
        resolveSeasonalGreeting(now: DateTime(2026, 12, 25), countryCode: 'MX', spanish: true, firstName: 'César'),
        '¡Feliz Navidad, César!',
      );
      expect(
        resolveSeasonalGreeting(now: DateTime(2026, 11, 2), countryCode: 'MX', spanish: true, firstName: 'César'),
        'Día de Muertos · César',
      );
      expect(
        resolveSeasonalGreeting(now: DateTime(2026, 12, 7), countryCode: 'CO', spanish: true, firstName: 'César'),
        '¡Feliz Día de las Velitas, César!',
      );
      expect(
        resolveSeasonalGreeting(now: DateTime(2026, 7, 4), countryCode: 'US', spanish: false, firstName: 'César'),
        'Happy 4th of July, César',
      );
      expect(
        resolveSeasonalGreeting(now: DateTime(2026, 7, 15), countryCode: 'MX', spanish: true, firstName: 'César'),
        isNull,
      );
    });

    test('AppSettingsService persiste Decoraciones de temporada en SharedPreferences (activado por defecto)', () async {
      final settings = AppSettingsService.instance;
      expect(settings.seasonalDecorationsEnabled, isTrue);
      expect(settings.seasonalEffectMode, SeasonalEffectMode.auto);

      await settings.setSeasonalDecorationsEnabled(false);
      expect(settings.seasonalDecorationsEnabled, isFalse);
      expect(settings.seasonalEffectMode, SeasonalEffectMode.off);

      await settings.load(force: true);
      expect(settings.seasonalDecorationsEnabled, isFalse);
      expect(settings.seasonalEffectMode, SeasonalEffectMode.off);

      await settings.setSeasonalDecorationsEnabled(true);
      await settings.load(force: true);
      expect(settings.seasonalDecorationsEnabled, isTrue);
    });

    test('paintSeasonalParticles renderiza física multifase y siluetas de los 19 temas sin excepciones', () {
      final activeThemes = ActiveSeasonalTheme.values
          .where((t) => t != ActiveSeasonalTheme.none)
          .toList();
      expect(activeThemes.length, 19);
      for (final theme in activeThemes) {
        for (final compact in [false, true]) {
          final size = compact ? const Size(360, 56) : const Size(390, 175);
          for (final cc in ['MX', 'US', 'BR', 'AR', 'PE', 'CO', 'UY']) {
            for (final t in [0.0, 0.4, 1.3, 2.8, 5.2]) {
              final recorder = ui.PictureRecorder();
              final canvas = Canvas(recorder);
              paintSeasonalParticles(
                canvas: canvas,
                size: size,
                theme: theme,
                elapsedSeconds: t,
                particleCount: compact ? 14 : 26,
                countryCode: cc,
                compactStrip: compact,
              );
              final picture = recorder.endRecording();
              picture.dispose();
            }
          }
        }
      }
    });

    testWidgets('InutixSeasonalOverlay pinta los 19 temas en todas las variantes con IgnorePointer', (tester) async {
      final activeThemes = ActiveSeasonalTheme.values
          .where((t) => t != ActiveSeasonalTheme.none)
          .toList();
      for (final theme in activeThemes) {
        for (final variant in SeasonalSurfaceVariant.values) {
          await tester.pumpWidget(
            MaterialApp(
              home: SizedBox(
                width: 390,
                height: 175,
                child: InutixSeasonalOverlay(
                  theme: theme,
                  variant: variant,
                  countryCode: 'MX',
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            find.descendant(
              of: find.byType(InutixSeasonalOverlay),
              matching: find.byType(IgnorePointer),
            ),
            findsOneWidget,
          );
        }
      }
    });

    testWidgets('SettingsScreen muestra solo el interruptor limpio Decoraciones de temporada en Apariencia', (tester) async {
      tester.view.physicalSize = const Size(800, 1900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrapApp(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.text('Decoraciones de temporada'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-seasonal-decorations-toggle')),
        findsOneWidget,
      );
      // Modo producción: jamás expone simulador QA de países ni selector manual
      expect(find.text('Simulador regional'), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('settings-seasonal-decorations-toggle')),
      );
      await tester.pump();
      expect(AppSettingsService.instance.seasonalDecorationsEnabled, isFalse);
    });

    testWidgets(
      'InutixSeasonalOverlay sigue pintando nieve aunque Android reporte disableAnimations (animator_duration_scale = 0)',
      (tester) async {
        await tester.pumpWidget(
          const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: SizedBox(
                width: 390,
                height: 175,
                child: InutixSeasonalOverlay(
                  theme: ActiveSeasonalTheme.christmas,
                  variant: SeasonalSurfaceVariant.homeHeader,
                  countryCode: 'MX',
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          find.descendant(
            of: find.byType(InutixSeasonalOverlay),
            matching: find.byType(CustomPaint),
          ),
          findsOneWidget,
        );
      },
    );

    test('reproductor de video acota InutixSeasonalOverlay a playerTop (tercio superior) y TV en vivo mantiene 0 overhead', () {
      final playerSrc = File('lib/screens/player_screen.dart').readAsStringSync();
      final tvPlayerSrc = File('lib/screens/tv_screen_fullscreen_players.dart').readAsStringSync();
      expect(playerSrc.contains('SeasonalSurfaceVariant.playerTop'), isTrue);
      expect(playerSrc.contains('SeasonalSurfaceVariant.globalAmbient'), isFalse);
      expect(playerSrc.contains('SeasonalSurfaceVariant.authScreen'), isFalse);
      expect(playerSrc.contains('/ 3'), isTrue);
      expect(tvPlayerSrc.contains('InutixSeasonalOverlay'), isFalse);
    });
  });
}
