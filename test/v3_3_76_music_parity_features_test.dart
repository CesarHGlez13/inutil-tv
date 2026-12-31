import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/screens/settings_screen.dart';
import 'package:tubotv/services/app_settings_service.dart';
import 'package:tubotv/services/artwork_cache_service.dart';
import 'package:tubotv/services/cloud_profile_avatar_service.dart';
import 'package:tubotv/services/firebase_firestore_service.dart';
import 'package:tubotv/services/playback_quality_and_timing.dart';
import 'package:tubotv/services/spatial_audio_service.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/theme/app_colors.dart';
import 'package:tubotv/theme/app_theme.dart';
import 'package:tubotv/widgets/appearance_live_preview.dart';
import 'package:tubotv/widgets/inutix_account_avatar.dart';
import 'package:tubotv/widgets/liquid_glass_surface.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TvModeService.instance.setForTest(detectedTv: false, manualOverride: false);
    CloudProfileAvatarService.instance.resetForTest();
    InutilFirestoreService.instance.testClient = null;
  });

  tearDown(() {
    CloudProfileAvatarService.instance.resetForTest();
    InutilFirestoreService.instance.testClient = null;
  });

  group('#3 Avatar de perfil unificado en la nube (Music ↔ TV)', () {
    test('descarga foto custom (JPEG base64) desde users/{uid}/data/backup_profile_avatar', () async {
      final tmpDir = await Directory.systemTemp.createTemp('inutix_avatar_test_');
      addTearDown(() => tmpDir.delete(recursive: true));
      CloudProfileAvatarService.instance.testSupportDir = tmpDir;

      final sampleBytes = List<int>.generate(64, (i) => (i * 7) % 256);
      final encoded = base64Encode(sampleBytes);

      InutilFirestoreService.instance.testClient = MockClient((req) async {
        expect(req.url.path, contains('users/uid_test_1/data/backup_profile_avatar'));
        return http.Response(
          jsonEncode({
            'fields': {
              'kind': {'stringValue': 'custom'},
              'imageBase64': {'stringValue': encoded},
              'mimeType': {'stringValue': 'image/jpeg'},
              'updatedAt': {'stringValue': '2026-12-14T10:00:00Z'},
            },
          }),
          200,
        );
      });

      final updated = await CloudProfileAvatarService.instance
          .pullFromCloud(overrideUid: 'uid_test_1');
      expect(updated, isTrue);
      expect(CloudProfileAvatarService.instance.kind, 'custom');
      expect(CloudProfileAvatarService.instance.customBytes, sampleBytes);
      expect(CloudProfileAvatarService.instance.hasAvatar, isTrue);
    });

    test('setPreset escribe en el mismo documento Firestore compatible con Inutix Music', () async {
      final tmpDir = await Directory.systemTemp.createTemp('inutix_avatar_preset_');
      addTearDown(() => tmpDir.delete(recursive: true));
      CloudProfileAvatarService.instance.testSupportDir = tmpDir;

      String? patchedPath;
      String? patchedBody;
      InutilFirestoreService.instance.testClient = MockClient((req) async {
        patchedPath = req.url.path;
        patchedBody = req.body;
        return http.Response('{}', 200);
      });

      final ok = await CloudProfileAvatarService.instance.setPreset(
        InutixProfileAvatarPreset.neonFoxDj,
        overrideUid: 'uid_test_2',
      );
      expect(ok, isTrue);
      expect(patchedPath, contains('users/uid_test_2/data/backup_profile_avatar'));
      expect(patchedBody, contains('neon_fox_dj'));
      expect(CloudProfileAvatarService.instance.preset, InutixProfileAvatarPreset.neonFoxDj);
    });

    testWidgets('InutixAccountAvatar renderiza preset sin errores', (tester) async {
      await tester.runAsync(() async {
        final tmp =
            await Directory.systemTemp.createTemp('inutix_avatar_widget_');
        addTearDown(() async {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });
        CloudProfileAvatarService.instance.testSupportDir = tmp;
        InutilFirestoreService.instance.testClient =
            MockClient((_) async => http.Response('{}', 200));
        await CloudProfileAvatarService.instance.setPreset(
          InutixProfileAvatarPreset.vinylAstronaut,
          overrideUid: 'uid_w',
        );
      });
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: InutixAccountAvatar(size: 52)),
          ),
        ),
      );
      expect(find.byType(InutixAccountAvatar), findsOneWidget);
      expect(find.byIcon(Icons.rocket_launch_rounded), findsOneWidget);
    });
  });

  group('#4 Vistas previas en vivo en Ajustes → Apariencia + Selector arriba', () {
    testWidgets('AppearanceLivePreviewSelector cambia estilo visual y superficie en vivo', (tester) async {
      await AppSettingsService.instance.load(force: true);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppColors.buildDarkTheme(
            accent: AppAccent.white,
            surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: AppearanceLivePreviewSelector(
                settings: AppSettingsService.instance,
              ),
            ),
          ),
        ),
      );
      expect(find.text('Interfaz y vista previa en vivo'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('appearance-preview-pureBlackNeutral')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('surface-preview-accent')),
        findsOneWidget,
      );

      await tester
          .tap(find.byKey(const ValueKey('appearance-preview-pureBlackNeutral')));
      await tester.pumpAndSettle();
      expect(
        AppSettingsService.instance.visualTheme,
        AppVisualTheme.pureBlackNeutral,
      );

      await tester.tap(find.byKey(const ValueKey('surface-preview-accent')));
      await tester.pumpAndSettle();
      expect(
        AppSettingsService.instance.surfaceMode,
        SurfaceBackgroundMode.accent,
      );
    });

    testWidgets('SettingsScreen integra vistas previas arriba y buscador de Audio Espacial', (tester) async {
      await AppSettingsService.instance.load(force: true);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppColors.buildDarkTheme(
            accent: AppAccent.white,
            surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
          ),
          home: const SettingsScreen(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(AppearanceLivePreviewSelector), findsOneWidget);
      expect(find.byType(InutixAccountAvatar), findsOneWidget);
    });
  });

  group('#5 Liquid Glass óptico calibrado en Modo Claro', () {
    test('chromeBlurSigmaFor / chromeIntensityFor / chromeOpacityFor calibran Modo Claro', () {
      expect(LiquidGlassSurface.chromeBlurSigmaFor(Brightness.light), 7.0);
      expect(LiquidGlassSurface.chromeIntensityFor(Brightness.light), 1.08);
      expect(LiquidGlassSurface.chromeOpacityFor(Brightness.light), 0.50);

      expect(LiquidGlassSurface.chromeBlurSigmaFor(Brightness.dark), 8.0);
      expect(LiquidGlassSurface.chromeIntensityFor(Brightness.dark),
          LiquidGlassSurface.chromeIntensity);
      expect(LiquidGlassSurface.chromeOpacityFor(Brightness.dark),
          LiquidGlassSurface.chromeOpacity);
    });
  });

  group('#6 Audio Espacial Android (Spatializer / Dolby Atmos)', () {
    test('SpatialAudioStatus y buildMpvAudioFilter/Channels combinan Spatializer y Modo Noche', () {
      final hw = SpatialAudioStatus.fromMap(const {
        'spatialSupported': true,
        'spatialEnabled': true,
        'spatialAvailable': true,
        'spatialActive': true,
        'headTrackerAvailable': true,
        'dolbyAtmosOutputSupported': true,
        'headphonesConnected': true,
      });
      expect(hw.active, isTrue);
      expect(hw.dolbyAtmosSupported, isTrue);
      expect(
        hw.describeForUser(userEnabled: true),
        contains('Dolby Atmos'),
      );

      // Hardware Spatializer activo -> preserva multicanal limpio (auto-safe) y solo aplica EQ de Modo Noche.
      final hwProps = PlaybackQualityAndTiming.buildMpvProps(
        isCellular: false,
        isTv: false,
        isVod: true,
        ultraBuffer: true,
        audioNormalize: true,
        spatialAudio: true,
        hardwareSpatialActive: true,
      );
      expect(hwProps['audio-channels'], 'auto-safe');
      expect(hwProps['af'], contains('equalizer=f=2400'));
      expect(hwProps['af'], isNot(contains('extrastereo')));
      expect(hwProps['af'], isNot(contains('dynaudnorm')));

      // Sin hardware Spatializer activo -> aplica EQ espacial + Modo Noche (solo filtros compilados en libmpv.so).
      final swProps = PlaybackQualityAndTiming.buildMpvProps(
        isCellular: false,
        isTv: false,
        isVod: true,
        ultraBuffer: true,
        audioNormalize: true,
        spatialAudio: true,
        hardwareSpatialActive: false,
      );
      expect(swProps['audio-channels'], 'stereo');
      expect(swProps['af'], contains('equalizer=f=8500'));
      expect(swProps['af'], contains('equalizer=f=2400'));
      expect(swProps['af'], isNot(contains('extrastereo')));
      expect(swProps['af'], isNot(contains('dynaudnorm')));
    });

    test('AppSettingsService persiste spatialAudio correctamente', () async {
      await AppSettingsService.instance.load(force: true);
      expect(AppSettingsService.instance.spatialAudio, isFalse);
      await AppSettingsService.instance.setSpatialAudio(true);
      expect(AppSettingsService.instance.spatialAudio, isTrue);
      await AppSettingsService.instance.load(force: true);
      expect(AppSettingsService.instance.spatialAudio, isTrue);
    });
  });

  group('#7 Tuning RAM en segundo plano', () {
    test('ArtworkCacheService.trimMemory libera RAM sin fallar', () {
      expect(() => ArtworkCacheService.instance.trimMemory(), returnsNormally);
      expect(
        () => ArtworkCacheService.instance.trimMemory(aggressive: true),
        returnsNormally,
      );
    });
  });
}
