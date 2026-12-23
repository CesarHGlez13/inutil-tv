import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/widgets/arcade_controls_studio_sheet.dart';
import 'package:tubotv/widgets/arcade_touch_gamepad.dart';

void main() {
  group('Inutix Arcade · Prioridad Español en Catálogo y ROMs', () {
    test('detecta correctamente ROMs en Español (Spain, Multi-Es, T+Spa, T-Spa)', () {
      expect(
        ArcadeCatalogService.extractRegion('Pokemon - Edicion Esmeralda (Spain).zip'),
        'Español',
      );
      expect(
        ArcadeCatalogService.extractRegion(
          'Legend of Zelda, The - The Minish Cap (Europe) (En,Fr,De,Es,It).zip',
        ),
        'Español',
      );
      expect(
        ArcadeCatalogService.extractRegion(
          'Mario & Luigi - Bowser\'s Inside Story (USA) (En,Fr,Es).nds',
        ),
        'Español',
      );
      expect(
        ArcadeCatalogService.extractRegion(
          'Super Mario World (U) [T+Spa1.0vDefinitive_Logarithmika Magus].zip',
        ),
        'Español',
      );
      expect(
        ArcadeCatalogService.extractRegion(
          'Kingdom Hearts Birth By Sleep Final Mix (J) (T-Spa Svenchu 1.0).chd',
        ),
        'Español',
      );
      expect(
        ArcadeCatalogService.extractRegion('Super Mario 64 (USA).z64'),
        'USA',
      );
    });

    test('parseArchiveFilesJson prioriza Español y Multi-Es sobre USA/Europe y ordena Español primero', () {
      final gba = ArcadeCatalogService.consoleById('gba');
      final raw = jsonEncode({
        'result': [
          {'name': 'Zelda Minish Cap (USA).zip', 'size': '8900000'},
          {
            'name': 'Zelda Minish Cap (Europe) (En,Fr,De,Es,It).zip',
            'size': '9100000',
          },
          {'name': 'Golden Sun (USA).zip', 'size': '5100000'},
          {'name': 'Golden Sun (Spain).zip', 'size': '5200000'},
          {'name': 'Alpha Racer (USA).zip', 'size': '2000000'},
        ],
      });

      final games = ArcadeCatalogService.parseArchiveFilesJson(raw, gba);
      expect(games.length, 3);
      // Los juegos en Español deben ordenarse antes que los de USA
      expect(games[0].isSpanish, isTrue);
      expect(games[1].isSpanish, isTrue);
      expect(games[2].region, 'USA');

      final golden = games.firstWhere((g) => g.title == 'Golden Sun');
      expect(golden.fileName, 'Golden Sun (Spain).zip');
      expect(golden.isSpanish, isTrue);

      final zelda = games.firstWhere((g) => g.title == 'Zelda Minish Cap');
      expect(zelda.fileName, 'Zelda Minish Cap (Europe) (En,Fr,De,Es,It).zip');
      expect(zelda.isSpanish, isTrue);
    });

    test('featuredClassics incluye clásicos clave en Español con carátulas válidas', () {
      final classics = ArcadeCatalogService.featuredClassics;
      final spanish = classics.where((g) => g.isSpanish).toList();
      expect(spanish.length, greaterThanOrEqualTo(14));

      final smw = classics.firstWhere((g) => g.id == 'snes_smw');
      expect(smw.isSpanish, isTrue);
      expect(smw.archiveId, 'romhackingespanasnes-spa');
      expect(smw.boxartUrl, contains('Super%20Mario%20World%20(USA).png'));

      final emerald = classics.firstWhere((g) => g.id == 'gba_emerald');
      expect(emerald.isSpanish, isTrue);
      expect(emerald.title, contains('Esmeralda'));
      expect(emerald.fileName, 'Pokemon - Edicion Esmeralda (Spain).zip');
    });

    test('inferGenre clasifica con precisión +180 franquicias y consoleSupportsMultiplayer distingue sobremesa vs portátiles', () {
      expect(ArcadeCatalogService.inferGenre('Tekken 3 (USA)'), 'Peleas');
      expect(ArcadeCatalogService.inferGenre('Samurai Shodown II'), 'Peleas');
      expect(ArcadeCatalogService.inferGenre('Cadillacs and Dinosaurs'), 'Peleas');
      expect(ArcadeCatalogService.inferGenre('Midnight Club 3'), 'Carreras');
      expect(ArcadeCatalogService.inferGenre('Winning Eleven 2002'), 'Deportes');
      expect(ArcadeCatalogService.inferGenre('Kingdom Hearts Birth by Sleep'), 'Aventura / RPG');
      expect(ArcadeCatalogService.inferGenre('Advance Wars'), 'Puzzle / Estrategia');
      expect(ArcadeCatalogService.inferGenre('God of War: Chains of Olympus'), 'Acción');
      expect(ArcadeCatalogService.inferGenre('Sunset Riders'), 'Acción');

      expect(ArcadeCatalogService.consoleSupportsMultiplayer('ps1'), isTrue);
      expect(ArcadeCatalogService.consoleSupportsMultiplayer('arcade'), isTrue);
      expect(ArcadeCatalogService.consoleSupportsMultiplayer('n64'), isTrue);
      expect(ArcadeCatalogService.consoleSupportsMultiplayer('snes'), isTrue);
      expect(ArcadeCatalogService.consoleSupportsMultiplayer('psp'), isFalse);
      expect(ArcadeCatalogService.consoleSupportsMultiplayer('gba'), isFalse);
      expect(ArcadeCatalogService.consoleSupportsMultiplayer('nds'), isFalse);

      expect(ArcadeCatalogService.inferSagaId('The King of Fighters 98'), 'kof');
      expect(ArcadeCatalogService.inferSagaId('Metal Slug X'), 'mslug');
      expect(ArcadeCatalogService.inferSagaId('Crash Team Racing'), 'crash');
      expect(ArcadeCatalogService.inferSagaId('Dragon Ball Z: Tenkaichi Tag Team'), 'dbz');
      expect(ArcadeCatalogService.consoleCoreName('ps1'), contains('2× HD'));
      expect(ArcadeCatalogService.consoleCoreName('psp'), contains('2× HD'));
    });
  });

  group('Inutix Arcade · ArcadeControlConfig y Mando Táctil Pro', () {
    test('encode/decode preserva todos los ajustes y acota rangos válidos', () {
      const cfg = ArcadeControlConfig(
        padScale: 1.24,
        faceScale: 0.88,
        opacity: 0.55,
        deadzone: 0.22,
        hapticLevel: 2,
        leftHanded: true,
        showTurboButton: true,
        showMacroAB: true,
        swapAB: true,
        aspectMode: 'wide',
        dpadOffset: Offset(18, -12),
        faceOffset: Offset(-20, 14),
        leftShoulderOffset: Offset(6, 4),
        rightShoulderOffset: Offset(-6, -4),
        systemBarOffset: Offset(0, -10),
      );
      final restored = ArcadeControlConfig.decode(cfg.encode());
      expect(restored.padScale, closeTo(1.24, 0.001));
      expect(restored.faceScale, closeTo(0.88, 0.001));
      expect(restored.opacity, closeTo(0.55, 0.001));
      expect(restored.deadzone, closeTo(0.22, 0.001));
      expect(restored.hapticLevel, 2);
      expect(restored.leftHanded, isTrue);
      expect(restored.showTurboButton, isTrue);
      expect(restored.showMacroAB, isTrue);
      expect(restored.swapAB, isTrue);
      expect(restored.aspectMode, 'wide');
      expect(restored.dpadOffset, const Offset(18, -12));
      expect(restored.faceOffset, const Offset(-20, 14));
      expect(restored.hasCustomOffsets, isTrue);
      expect(restored.resetOffsets().hasCustomOffsets, isFalse);
    });

    testWidgets('editor libre permite seleccionar y mover botones individuales (sin cuadros de grupo) y muestra TURBO/COMBO',
        (tester) async {
      final events = <List<List<int>>>[];
      String? selectedId;
      ArcadeControlConfig latestCfg = const ArcadeControlConfig(
        showTurboButton: true,
        showMacroAB: true,
        leftHanded: false,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 840,
              height: 410,
              child: ArcadeTouchGamepad(
                consoleId: 'snes',
                accent: const Color(0xFFE50914),
                landscape: true,
                useAnalogStick: false,
                controlScale: 1.0,
                opacity: 0.8,
                hapticsEnabled: false,
                config: latestCfg,
                editMode: true,
                selectedEditElement: 'face_A',
                onSelectEditElement: (id) => selectedId = id,
                onEditConfigChanged: (cfg) => latestCfg = cfg,
                onInputBatch: events.add,
              ),
            ),
          ),
        ),
      );

      expect(find.text('TURBO'), findsOneWidget);
      expect(find.text('A+B'), findsOneWidget);
      // Etiqueta flotante del botón individual seleccionado
      expect(find.text('A · 100%'), findsOneWidget);
      // Tocar botón B individual lo selecciona como 'face_B'
      await tester.tap(find.text('B'));
      await tester.pump();
      expect(selectedId, 'face_B');
      // Tocar L individual lo selecciona como 'L'
      await tester.tap(find.text('L'), warnIfMissed: false);
      await tester.pump();
      expect(selectedId, 'L');

      // Arrastrar botón individual B con snapToGrid activo actualiza buttonPositions['face_B']
      await tester.drag(find.text('B'), const Offset(-120, -90), warnIfMissed: false);
      await tester.pump();
      expect(latestCfg.buttonPositions.containsKey('face_B'), isTrue);
      expect(latestCfg.buttonPositions['face_B']!.dx, lessThan(0.85));
      expect(latestCfg.buttonPositions['face_B']!.dy, lessThan(0.75));
    });

    test('ArcadeControlConfig serializa posiciones individuales por orientación, resetElement y snapToGrid', () {
      const cfg = ArcadeControlConfig(
        buttonSpacing: 1.35,
        showBothDpadAndStick: true,
        arcadeLayout: 'neogeo',
        turboTargetIndex: 9,
        macroIndices: [0, 8, 9],
        fastForwardSpeed: 3.0,
        autoSaveOnExit: true,
        snapToGrid: false,
        touchButtonRemap: {'A': 0, 'B': 8},
        buttonPositions: {'face_A': Offset(0.82, 0.65), 'L1': Offset(0.12, 0.22)},
        portraitButtonPositions: {'face_A': Offset(0.78, 0.54)},
        elementScales: {'face_A': 1.50, 'dpad': 1.25},
        hiddenElements: {'L2'},
        hwKeyMap: {96: 8, 97: 0},
        hwKeyLabels: {96: 'A (Mando)', 97: 'B (Mando)'},
        stickOffset: Offset(24, -16),
      );

      final restored = ArcadeControlConfig.decode(cfg.encode());
      expect(restored.buttonSpacing, closeTo(1.35, 0.001));
      expect(restored.snapToGrid, isFalse);
      expect(restored.buttonPositions['face_A']?.dx, closeTo(0.82, 0.001));
      expect(restored.buttonPositions['L1']?.dy, closeTo(0.22, 0.001));
      expect(restored.portraitButtonPositions['face_A']?.dx, closeTo(0.78, 0.001));
      expect(restored.elementScales['face_A'], closeTo(1.50, 0.001));
      expect(restored.hiddenElements.contains('L2'), isTrue);

      // resetElement solo reinicia face_A en horizontal sin borrar L1 ni portrait
      final afterSingle = restored.resetElement('face_A', landscape: true);
      expect(afterSingle.buttonPositions.containsKey('face_A'), isFalse);
      expect(afterSingle.buttonPositions.containsKey('L1'), isTrue);
      expect(afterSingle.portraitButtonPositions.containsKey('face_A'), isTrue);
      expect(afterSingle.elementScales.containsKey('face_A'), isFalse);
      expect(afterSingle.elementScales.containsKey('dpad'), isTrue);

      // resetOffsets limpia todo
      expect(restored.resetOffsets().buttonPositions, isEmpty);
      expect(restored.resetOffsets().portraitButtonPositions, isEmpty);
      expect(restored.resetOffsets().elementScales, isEmpty);
      expect(restored.resetOffsets().hiddenElements, isEmpty);
    });

    testWidgets('tamaño máximo (135%) + separación máxima (135%) mantiene TODOS los botones dentro de pantalla sin recortes ni overflow', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 360,
              child: ArcadeTouchGamepad(
                consoleId: 'arcade',
                accent: const Color(0xFFE50914),
                landscape: true,
                useAnalogStick: false,
                controlScale: 1.35,
                opacity: 0.85,
                hapticsEnabled: false,
                config: const ArcadeControlConfig(
                  padScale: 1.35,
                  faceScale: 1.35,
                  buttonSpacing: 1.35,
                  arcadeLayout: 'capcom6',
                ),
                onInputBatch: (_) {},
              ),
            ),
          ),
        ),
      );
      for (final lbl in const ['LP', 'MP', 'HP', 'LK', 'MK', 'HK', 'FICHA', 'START']) {
        final box = tester.getRect(find.text(lbl));
        expect(box.left, greaterThanOrEqualTo(0), reason: '$lbl cortado por la izquierda');
        expect(box.right, lessThanOrEqualTo(800), reason: '$lbl cortado por la derecha');
        expect(box.top, greaterThanOrEqualTo(0), reason: '$lbl cortado por arriba');
        expect(box.bottom, lessThanOrEqualTo(360), reason: '$lbl cortado por abajo');
      }
    });

    testWidgets('Maquinitas muestra A/B/C/D + FICHA en Neo Geo y LP/MP/HP + FICHA en Capcom 6', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 840,
              height: 410,
              child: ArcadeTouchGamepad(
                consoleId: 'arcade',
                accent: const Color(0xFFE50914),
                landscape: true,
                useAnalogStick: false,
                controlScale: 1.0,
                opacity: 0.85,
                hapticsEnabled: false,
                config: const ArcadeControlConfig(arcadeLayout: 'neogeo'),
                onInputBatch: (_) {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('FICHA'), findsOneWidget);
      expect(find.text('A'), findsOneWidget);
      expect(find.text('B'), findsOneWidget);
      expect(find.text('C'), findsOneWidget);
      expect(find.text('D'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 840,
              height: 410,
              child: ArcadeTouchGamepad(
                consoleId: 'arcade',
                accent: const Color(0xFFE50914),
                landscape: true,
                useAnalogStick: false,
                controlScale: 1.0,
                opacity: 0.85,
                hapticsEnabled: false,
                config: const ArcadeControlConfig(arcadeLayout: 'capcom6'),
                onInputBatch: (_) {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('FICHA'), findsOneWidget);
      expect(find.text('LP'), findsOneWidget);
      expect(find.text('MP'), findsOneWidget);
      expect(find.text('HP'), findsOneWidget);
      expect(find.text('LK'), findsOneWidget);
      expect(find.text('MK'), findsOneWidget);
      expect(find.text('HK'), findsOneWidget);
    });

    testWidgets('ArcadeControlsStudioSheet renderiza las 3 pestañas y 5 ranuras sin desbordar', (tester) async {
      await tester.binding.setSurfaceSize(const Size(840, 420));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArcadeControlsStudioSheet(
              consoleId: 'arcade',
              consoleShortName: 'Maquinitas',
              gameTitle: 'Metal Slug',
              saveBasePath: '/tmp/inutix_test_mslug',
              landscape: true,
              isNativeActive: true,
              initialConfig: const ArcadeControlConfig(arcadeLayout: 'neogeo'),
              initialScope: ArcadeControlProfileScope.console,
              useAnalogStick: false,
              crtFilter: false,
              activeSaveSlot: 1,
              nativeRetro: ArcadeNativeRetroService(),
              onConfigChanged: (_) {},
              onScopeChanged: (_) {},
              onUseAnalogChanged: (_) {},
              onCrtChanged: (_) {},
              onSaveSlotSelected: (_) {},
              onSaveToSlot: (_) async {},
              onLoadFromSlot: (_) async {},
              onOpenVisualEditor: () {},
              onResetAll: () {},
            ),
          ),
        ),
      );

      expect(find.text('Centro de Controles Pro'), findsOneWidget);
      expect(find.text('Diseño'), findsOneWidget);
      expect(find.text('Botones / Remap'), findsOneWidget);
      expect(find.text('Video y Guardado'), findsOneWidget);

      await tester.tap(find.text('Botones / Remap'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Remapear'), findsWidgets);

      await tester.tap(find.text('Video y Guardado'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Ranura 1'), findsWidgets);
      expect(find.textContaining('Ranura 5'), findsWidgets);
    });
  });
}
