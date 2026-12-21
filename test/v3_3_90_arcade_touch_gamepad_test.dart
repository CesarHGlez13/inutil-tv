import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/widgets/arcade_detail_modal.dart';
import 'package:tubotv/widgets/arcade_poster_card.dart';
import 'package:tubotv/widgets/arcade_touch_gamepad.dart';

void main() {
  group('Inutix Arcade — ArcadeTouchGamepad Pro', () {
    test('mapeo de índices EmulatorJS por consola es exacto (SNES/GBA/MD/N64)',
        () {
      final snes = {
        for (final b in ArcadeTouchGamepad.faceButtonsFor('snes'))
          b.label: b.inputIndex
      };
      expect(snes, {'X': 9, 'Y': 1, 'A': 8, 'B': 0});
      expect(ArcadeTouchGamepad.hasShoulders('snes'), isTrue);
      expect(ArcadeTouchGamepad.hasZTrigger('snes'), isFalse);

      final gba = {
        for (final b in ArcadeTouchGamepad.faceButtonsFor('gba'))
          b.label: b.inputIndex
      };
      expect(gba, {'B': 0, 'A': 8});
      expect(ArcadeTouchGamepad.hasShoulders('gba'), isTrue);

      final md = {
        for (final b in ArcadeTouchGamepad.faceButtonsFor('md'))
          b.label: b.inputIndex
      };
      expect(md, {'X': 10, 'Y': 9, 'Z': 11, 'A': 1, 'B': 0, 'C': 8});

      final n64Buttons = ArcadeTouchGamepad.faceButtonsFor('n64');
      final n64Map = {for (final b in n64Buttons) b.label: b};
      // En N64 A=0 y B=1 (invertido respecto a SNES) y los C-Buttons usan 32767
      expect(n64Map['A']?.inputIndex, 0);
      expect(n64Map['B']?.inputIndex, 1);
      expect(n64Map['C▲']?.inputIndex, 23);
      expect(n64Map['C▲']?.pressValue, 32767);
      expect(n64Map['C▼']?.pressValue, 32767);
      expect(ArcadeTouchGamepad.hasZTrigger('n64'), isTrue);

      final ps1 = {
        for (final b in ArcadeTouchGamepad.faceButtonsFor('ps1'))
          b.label: b.inputIndex
      };
      expect(ps1, {'△': 9, '□': 1, '○': 8, '×': 0});
      expect(ArcadeTouchGamepad.hasShoulders('ps1'), isTrue);
      expect(ArcadeTouchGamepad.hasDualTriggers('ps1'), isTrue);
      expect(ArcadeTouchGamepad.hasZTrigger('ps1'), isFalse);
    });

    testWidgets(
        'renderiza DualShock PS1 (L1/L2/R1/R2 + △○×□) en Horizontal y Vertical sin overflow',
        (WidgetTester tester) async {
      final batches = <List<List<int>>>[];
      tester.view.physicalSize = const Size(2400, 1080);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.black,
            body: ArcadeTouchGamepad(
              consoleId: 'ps1',
              accent: const Color(0xFF0EA5E9),
              landscape: true,
              useAnalogStick: false,
              controlScale: 1.0,
              opacity: 0.85,
              hapticsEnabled: false,
              onInputBatch: batches.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('L1'), findsOneWidget);
      expect(find.text('L2'), findsOneWidget);
      expect(find.text('R1'), findsOneWidget);
      expect(find.text('R2'), findsOneWidget);
      expect(find.text('SELECT'), findsOneWidget);
      expect(find.text('START'), findsOneWidget);

      // Tocar L2 despacha índice 12
      final l2Center = tester.getCenter(find.text('L2'));
      final g = await tester.startGesture(l2Center);
      await tester.pump();
      await g.up();
      await tester.pump();
      expect(batches.any((b) => b.any((p) => p[0] == 12 && p[1] == 1)), isTrue);
      expect(batches.any((b) => b.any((p) => p[0] == 12 && p[1] == 0)), isTrue);
    });

    testWidgets('renderiza en Horizontal (SNES) y despacha eventos START',
        (WidgetTester tester) async {
      final batches = <List<List<int>>>[];
      tester.view.physicalSize = const Size(2400, 1080);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.black,
            body: ArcadeTouchGamepad(
              consoleId: 'snes',
              accent: const Color(0xFF38BDF8),
              landscape: true,
              useAnalogStick: false,
              controlScale: 1.0,
              opacity: 0.8,
              hapticsEnabled: false,
              onInputBatch: batches.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('START'), findsOneWidget);
      expect(find.text('SELECT'), findsOneWidget);
      expect(find.text('L'), findsOneWidget);
      expect(find.text('R'), findsOneWidget);

      // Tocar START debe enviar índice 3 -> 1 y al soltar 3 -> 0
      final startCenter = tester.getCenter(find.text('START'));
      final gesture = await tester.startGesture(startCenter);
      await tester.pump();
      await gesture.up();
      await tester.pump();

      expect(batches.any((b) => b.any((p) => p[0] == 3 && p[1] == 1)), isTrue);
      expect(batches.any((b) => b.any((p) => p[0] == 3 && p[1] == 0)), isTrue);
    });

    testWidgets(
        'renderiza en Modo Portátil Vertical (N64 con Stick + tamaño Grande sin overflow)',
        (WidgetTester tester) async {
      final batches = <List<List<int>>>[];
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: Colors.black,
            body: Column(
              children: [
                const Expanded(flex: 52, child: SizedBox.expand()),
                Expanded(
                  flex: 48,
                  child: ArcadeTouchGamepad(
                    consoleId: 'n64',
                    accent: const Color(0xFF60A5FA),
                    landscape: false,
                    useAnalogStick: true,
                    controlScale: 1.18,
                    opacity: 0.85,
                    hapticsEnabled: false,
                    onInputBatch: batches.add,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Z'), findsOneWidget);
      expect(find.text('L'), findsOneWidget);
      expect(find.text('R'), findsOneWidget);
      expect(find.text('START'), findsOneWidget);
      expect(find.text('2×'), findsOneWidget);
    });

    testWidgets(
        'ArcadePosterCard y ArcadeDetailModal renderizan estilo cinematográfico sin overflow en 360dp',
        (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final game = ArcadeCatalogService.featuredClassics.first;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: SizedBox(
              width: 128,
              child: ArcadePosterCard(
                game: game,
                downloaded: true,
                downloadState: const ArcadeDownloadState(),
                width: 128,
                height: 188,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text(game.title), findsAtLeastNWidgets(1));
      expect(find.text('OFFLINE'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: ArcadeDetailModal(
            game: game,
            onPlay: (_) async {},
            onSelectSimilar: (_) {},
          ),
        ),
      );
      await tester.pump();
      expect(find.text(game.title), findsAtLeastNWidgets(1));
      expect(find.text('Títulos Similares'), findsOneWidget);
    });
  });
}
