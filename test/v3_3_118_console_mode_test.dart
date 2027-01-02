import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/screens/arcade_console_mode_screen.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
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

  Future<void> pumpMode(
    WidgetTester tester, {
    required Size size,
    ArcadeDeviceKind kind = const ArcadeDeviceKind(isTv: false, totalRamGb: 8.0),
    String? initialConsoleId = 'ps2',
    void Function(ArcadeGame)? onOpenGameDetails,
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
          deviceTierOverride: const ArcadeDeviceTier(tier: 'high', batteryPct: 90),
          onOpenGameDetails: onOpenGameDetails,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }

  group('v3.3.118 · Modo Consola Batocera / R36S (Vertical y Horizontal)', () {
    testWidgets('1280x720 landscape: sin AppBar, banner izquierda + carrusel derecha + hora + filtros', (tester) async {
      await pumpMode(tester, size: const Size(1280, 720));

      expect(find.byType(AppBar), findsNothing);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, equals(const Color(0xFF000000)));

      final heroRect = tester.getRect(find.byKey(const ValueKey('console-mode-hero-banner')));
      final carouselRect = tester.getRect(find.byKey(const ValueKey('console-mode-cover-carousel')));
      expect(heroRect.left, lessThan(carouselRect.left));
      expect(heroRect.width, greaterThan(350));
      expect(carouselRect.width, greaterThan(450));

      expect(find.byKey(const ValueKey('console-mode-top-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('console-mode-bottom-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('console-filter-all')), findsOneWidget);
      expect(find.text('Todos'), findsOneWidget);
      expect(find.byKey(const ValueKey('console-mode-play-btn')), findsOneWidget);

      final clockText = tester.widget<Text>(find.byKey(const ValueKey('console-mode-clock'))).data ?? '';
      expect(RegExp(r'^\d{2}:\d{2}$').hasMatch(clockText), isTrue);

      final scales = tester.widgetList<AnimatedScale>(find.byType(AnimatedScale)).map((w) => w.scale).toList();
      expect(scales, contains(greaterThan(1.0)));
      expect(tester.takeException(), isNull);
    });

    testWidgets('1920x1080 Full HD y 640x480 R36S 4:3 sin overflow y split-pane intacto', (tester) async {
      for (final size in const [Size(1920, 1080), Size(640, 480)]) {
        await pumpMode(tester, size: size);
        final heroRect = tester.getRect(find.byKey(const ValueKey('console-mode-hero-banner')));
        final carouselRect = tester.getRect(find.byKey(const ValueKey('console-mode-cover-carousel')));
        expect(heroRect.left, lessThan(carouselRect.left), reason: 'Split horizontal en $size');
        expect(find.byKey(const ValueKey('console-filter-all')), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'Sin overflow en $size');
      }
    });

    testWidgets('360x640 vertical: hero full-width arriba + coverflow horizontal abajo + sin overflow', (tester) async {
      await pumpMode(tester, size: const Size(360, 640));

      final heroRect = tester.getRect(find.byKey(const ValueKey('console-mode-hero-banner')));
      final carouselRect = tester.getRect(find.byKey(const ValueKey('console-mode-cover-carousel')));
      expect(heroRect.top, lessThan(carouselRect.top));
      expect(heroRect.width, greaterThan(300));
      expect(find.byKey(const ValueKey('console-mode-clock')), findsOneWidget);
      expect(find.byKey(const ValueKey('console-filter-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('console-mode-play-btn')), findsOneWidget);

      final list = tester.widget<ListView>(find.byKey(const ValueKey('console-games-ps2')));
      expect(list.scrollDirection, equals(Axis.horizontal));

      // Conmutador a Wheel de Sistemas Batocera / R36S sin overflow
      await tester.tap(find.byKey(const ValueKey('console-mode-systems-toggle')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('console-system-wheel-pager')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Filtro Todos + navegación D-pad/flechas + Enter abre juego activo', (tester) async {
      ArcadeGame? opened;
      await pumpMode(
        tester,
        size: const Size(1280, 720),
        onOpenGameDetails: (g) => opened = g,
      );

      await tester.tap(find.byKey(const ValueKey('console-filter-all')));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Todos los sistemas'), findsOneWidget);
      expect(find.byKey(const ValueKey('console-games-all')), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 60));
      expect(opened, isNotNull);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Todos los sistemas'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Píldora global agrega progreso, velocidad real y badge 4× en múltiples descargas', (tester) async {
      final store = ArcadeModStoreService.instance;
      store.resetForTest();
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ArcadeModDownloadPill())),
      );

      store.activeDownloadsNotifier.value = const [
        ArcadeModDownloadProgress(
          modId: 'a',
          name: 'True Definitive v1.1',
          progress: 0.5,
          receivedBytes: 500,
          totalBytes: 1000,
          speedBytesPerSec: 3 * 1024 * 1024,
          activeConnections: 4,
        ),
        ArcadeModDownloadProgress(
          modId: 'b',
          name: 'HD Remaster',
          progress: 0.1,
          receivedBytes: 100,
          totalBytes: 1000,
          speedBytesPerSec: 2 * 1024 * 1024,
          activeConnections: 4,
          resumed: true,
        ),
      ];
      await tester.pump();
      expect(find.byKey(const ValueKey('arcade-mod-download-pill')), findsOneWidget);
      expect(find.textContaining('30%'), findsOneWidget); // 600 / 2000
      expect(find.textContaining('5.0 MB/s'), findsOneWidget);
      expect(find.textContaining('4×'), findsOneWidget);
      expect(find.textContaining('+1'), findsOneWidget);
      expect(find.textContaining('reanudado'), findsOneWidget);
    });

    testWidgets('Selector de consolas y juegos nunca se queda atrás al avanzar 12 pasos', (tester) async {
      await pumpMode(tester, size: const Size(800, 400), initialConsoleId: 'all');
      final barRect = tester.getRect(find.byKey(const ValueKey('console-mode-bottom-bar')));
      final carouselRect = tester.getRect(find.byKey(const ValueKey('console-mode-cover-carousel')));

      // Avanzar 10 juegos a la derecha con flecha y verificar que el scroll avanza sin quedarse atrás.
      for (var i = 0; i < 10; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
      }
      final listView = tester.widget<ListView>(find.byKey(const ValueKey('console-games-all')));
      expect(listView.controller!.offset, greaterThan(400));

      // Avanzar 12 consolas seguidas (L1/R1 o botón siguiente) y verificar que el chip activo queda dentro de la barra.
      for (var i = 0; i < 12; i++) {
        await tester.tap(find.byKey(const ValueKey('console-mode-next-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 280));
      }
      final consoles = ArcadeCatalogService.consolesForDevice(
        const ArcadeDeviceKind(isTv: false, totalRamGb: 8.0),
      );
      final expectedConsole = consoles[11 % consoles.length];
      final activeChipFinder = find.byKey(ValueKey('console-filter-${expectedConsole.id}'));
      expect(activeChipFinder, findsOneWidget);
      final chipRect = tester.getRect(activeChipFinder);
      expect(chipRect.left, greaterThanOrEqualTo(barRect.left));
      expect(chipRect.right, lessThanOrEqualTo(barRect.right));
      expect(carouselRect.width, greaterThan(300));
      expect(tester.takeException(), isNull);
    });
  });
}
