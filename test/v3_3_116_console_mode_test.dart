import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/screens/arcade_console_mode_screen.dart';
import 'package:tubotv/services/arcade_device_kind_service.dart';
import 'package:tubotv/services/arcade_mod_store_service.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/widgets/arcade/arcade_mod_download_pill.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    ArcadeDeviceKindService.instance.resetForTest();
    ArcadeModStoreService.instance.resetForTest();
  });

  Future<void> pumpConsoleMode(
    WidgetTester tester, {
    required Size size,
    required ArcadeDeviceKind kind,
    String? initialConsoleId,
    ArcadeDeviceTier tier = const ArcadeDeviceTier(tier: 'mid', batteryPct: 80),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: ArcadeConsoleModeScreen(
          initialConsoleId: initialConsoleId,
          deviceKindOverride: kind,
          deviceTierOverride: tier,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }

  group('v3.3.116 · Modo Consola (Batocera / R36S)', () {
    testWidgets('TV 2 GB oculta Wii/GC/DC/3DS (13 sistemas) y sin overflow', (tester) async {
      await pumpConsoleMode(
        tester,
        size: const Size(1280, 720),
        kind: const ArcadeDeviceKind(isTv: true, totalRamGb: 2.0),
        initialConsoleId: 'ps2',
      );

      expect(find.text('13 sistemas · TV'), findsOneWidget);
      expect(find.text('Wii'), findsNothing);
      expect(find.text('Xbox'), findsNothing);
      expect(find.text('Switch'), findsNothing);
      expect(find.text('2 GB RAM'), findsOneWidget);
      expect(find.textContaining('Tier:'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('TV 4 GB muestra Wii/GC/DC/3DS (17 sistemas) y oculta sin core', (tester) async {
      await pumpConsoleMode(
        tester,
        size: const Size(1280, 720),
        kind: const ArcadeDeviceKind(isTv: true, totalRamGb: 4.0),
        initialConsoleId: 'wii',
      );

      expect(find.text('17 sistemas · TV'), findsOneWidget);
      expect(find.text('Nintendo Wii'), findsOneWidget);
      expect(find.text('Xbox'), findsNothing);
      expect(find.text('Wii U'), findsNothing);
      expect(find.text('Switch'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Android teléfono muestra los 21 sistemas (20 nativos + Switch externo) sin overflow en 360x640', (tester) async {
      await pumpConsoleMode(
        tester,
        size: const Size(360, 640),
        kind: const ArcadeDeviceKind(
          isTv: false,
          totalRamGb: 8.0,
          supportsVulkan: true,
          apiLevel: 34,
        ),
        initialConsoleId: 'ps2',
        tier: const ArcadeDeviceTier(tier: 'high', batteryPct: 95),
      );

      expect(find.text('21 sistemas · Android'), findsOneWidget);
      expect(find.text('PlayStation 2'), findsOneWidget);
      expect(find.text('8 GB RAM'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('GTA San Andreas visible en PS2 con acceso a Mods GTA SA y navegación por flechas', (tester) async {
      await pumpConsoleMode(
        tester,
        size: const Size(800, 480),
        kind: const ArcadeDeviceKind(isTv: false, totalRamGb: 8.0),
        initialConsoleId: 'ps2',
      );

      expect(find.text('Grand Theft Auto: San Andreas'), findsWidgets);
      expect(find.byKey(const ValueKey('console-mode-gta-mods-top')), findsOneWidget);
      expect(find.byKey(const ValueKey('console-mode-bottom-bar')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('console-mode-next-btn')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('PlayStation 2'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Píldora flotante global se oculta sin descargas y aparece con descarga activa', (tester) async {
      final store = ArcadeModStoreService.instance;
      store.resetForTest();

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: ArcadeModDownloadPill()),
        ),
      );
      expect(find.byKey(const ValueKey('arcade-mod-download-pill')), findsNothing);

      store.activeDownloadsNotifier.value = const [
        ArcadeModDownloadProgress(
          modId: 'store_widescreen_pnach',
          name: 'Widescreen 16:9',
          progress: 0.45,
          speedBytesPerSec: 2 * 1024 * 1024,
          resumed: true,
        ),
      ];
      await tester.pump();
      expect(find.byKey(const ValueKey('arcade-mod-download-pill')), findsOneWidget);
      expect(find.textContaining('45%'), findsOneWidget);
      expect(find.textContaining('2.0 MB/s'), findsOneWidget);
      expect(find.textContaining('reanudado'), findsOneWidget);
    });
  });
}
