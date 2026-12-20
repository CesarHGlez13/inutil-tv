import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/screens/settings_screen.dart';
import 'package:tubotv/services/app_settings_service.dart';
import 'package:tubotv/services/cloud_profile_avatar_service.dart';
import 'package:tubotv/services/firebase_firestore_service.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/theme/app_colors.dart';
import 'package:tubotv/theme/app_theme.dart';
import 'package:tubotv/widgets/appearance_live_preview.dart';
import 'package:tubotv/widgets/profile_switcher_sheet.dart';
import 'package:tubotv/widgets/vod_detail_modal.dart';
import 'package:tubotv/widgets/watch_party_sheet.dart';

Widget _lightApp(Widget home) => MaterialApp(
      theme: AppColors.buildLightTheme(
        accent: AppAccent.blue,
        surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
      ),
      home: home,
    );

Widget _darkApp(Widget home) => MaterialApp(
      theme: AppColors.buildDarkTheme(
        accent: AppAccent.white,
        surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
      ),
      home: home,
    );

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

  group('Auditoría Qwen + Antigravity — Modo Claro, 360dp Overflow y Sync', () {
    testWidgets(
      'SettingsScreen y AppearanceLivePreviewSelector sin overflow en 360dp (Claro y Oscuro, texto 1.15x)',
      (tester) async {
        await AppSettingsService.instance.load(force: true);
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(1.15),
            ),
            child: _lightApp(const SettingsScreen()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull);
        expect(find.byType(AppearanceLivePreviewSelector), findsOneWidget);
        // Recorremos TODO SettingsScreen en 360dp para verificar que ninguna tarjeta desborda.
        final list = find.byType(ListView).first;
        for (var i = 0; i < 6; i++) {
          await tester.drag(list, const Offset(0, -500));
          await tester.pump(const Duration(milliseconds: 60));
          expect(tester.takeException(), isNull);
        }

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(1.15),
            ),
            child: _darkApp(const SettingsScreen()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ProfileSwitcherSheet y WatchPartySheet respetan Modo Claro sin fondos oscuros hardcodeados ni overflow en 360dp',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          _lightApp(const Scaffold(body: ProfileSwitcherSheet())),
        );
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull);
        expect(find.text('Perfiles y Control Parental'), findsOneWidget);

        // El texto del título en Modo Claro debe ser oscuro (legible sobre fondo claro).
        final titleWidget =
            tester.widget<Text>(find.text('Perfiles y Control Parental'));
        expect(
          titleWidget.style?.color?.computeLuminance() ?? 1.0,
          lessThan(0.35),
        );

        await tester.pumpWidget(
          _lightApp(
            const Scaffold(
              body: WatchPartySheet(
                initialItem: VodItem(
                  id: 'wp_light_1',
                  title: 'Interstellar',
                  year: '2014',
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull);
        expect(find.text('Salas de Cine'), findsOneWidget);
        final wpTitle = tester.widget<Text>(find.text('Salas de Cine'));
        expect(
          wpTitle.style?.color?.computeLuminance() ?? 1.0,
          lessThan(0.35),
        );
      },
    );

    testWidgets(
      'VodDetailModal en Modo Claro (360dp) renderiza badges y fila de acciones con contraste oscuro legible',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          _lightApp(
            const VodDetailModal(
              item: VodItem(
                id: 'vod_light_1',
                title: 'Dune: Parte Dos',
                year: '2024',
                rating: '8.8',
                genre: 'Ciencia Ficción',
                overview: 'Paul Atreides se une a los Fremen en Arrakis.',
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 120));
        expect(tester.takeException(), isNull);
        expect(find.text('PELÍCULA'), findsOneWidget);
        expect(find.text('Mi Lista'), findsOneWidget);
        expect(find.text('Sala'), findsOneWidget);

        final badge = tester.widget<Text>(find.text('PELÍCULA'));
        expect(
          badge.style?.color?.computeLuminance() ?? 1.0,
          lessThan(0.35),
          reason: 'Badge PELÍCULA no debe ser blanco invisible en Modo Claro',
        );
        final salaLabel = tester.widget<Text>(find.text('Sala'));
        expect(
          salaLabel.style?.color?.computeLuminance() ?? 1.0,
          lessThan(0.35),
          reason: 'Fila de acciones no debe ser blanca invisible en Modo Claro',
        );
      },
    );

    test(
      'CloudProfileAvatarService.pushToCloudIfConfigured NO sobreescribe un avatar más reciente de Inutix Music',
      () async {
        final tmpDir =
            await Directory.systemTemp.createTemp('inutix_avatar_recency_');
        addTearDown(() => tmpDir.delete(recursive: true));
        CloudProfileAvatarService.instance.testSupportDir = tmpDir;

        var patchCount = 0;
        final musicBytes = List<int>.generate(48, (i) => (i * 11) % 256);
        final futureStamp =
            DateTime.now().toUtc().add(const Duration(hours: 2)).toIso8601String();

        // Primero guardamos un preset local viejo en TV
        InutilFirestoreService.instance.testClient = MockClient((req) async {
          if (req.method == 'PATCH') {
            patchCount++;
          }
          return http.Response('{}', 200);
        });
        await CloudProfileAvatarService.instance.setPreset(
          InutixProfileAvatarPreset.neonFoxDj,
          overrideUid: 'uid_sync_guard',
        );
        expect(patchCount, 1);

        // Ahora en Firestore existe una foto custom MÁS RECIENTE subida desde Inutix Music
        patchCount = 0;
        InutilFirestoreService.instance.testClient = MockClient((req) async {
          if (req.method == 'GET') {
            return http.Response(
              jsonEncode({
                'fields': {
                  'kind': {'stringValue': 'custom'},
                  'imageBase64': {'stringValue': base64Encode(musicBytes)},
                  'mimeType': {'stringValue': 'image/jpeg'},
                  'updatedAt': {'stringValue': futureStamp},
                },
              }),
              200,
            );
          }
          if (req.method == 'PATCH') {
            patchCount++;
          }
          return http.Response('{}', 200);
        });

        final pushed = await CloudProfileAvatarService.instance
            .pushToCloudIfConfigured(overrideUid: 'uid_sync_guard');
        expect(pushed, isFalse);
        expect(patchCount, 0, reason: 'No debe pisar el avatar más reciente de Music');
        expect(CloudProfileAvatarService.instance.kind, 'custom');
        expect(CloudProfileAvatarService.instance.customBytes, musicBytes);
      },
    );
  });
}
