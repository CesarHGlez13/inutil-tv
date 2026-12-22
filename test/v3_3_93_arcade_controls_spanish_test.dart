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

    testWidgets('muestra botones TURBO y A+B y etiquetas del editor visual en modo edición',
        (tester) async {
      final events = <List<List<int>>>[];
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
                config: const ArcadeControlConfig(
                  showTurboButton: true,
                  showMacroAB: true,
                  leftHanded: true,
                ),
                editMode: true,
                onEditConfigChanged: (_) {},
                onInputBatch: events.add,
              ),
            ),
          ),
        ),
      );

      expect(find.text('TURBO'), findsOneWidget);
      expect(find.text('A+B'), findsOneWidget);
      expect(find.text('D-Pad'), findsOneWidget);
      expect(find.text('Botones'), findsOneWidget);
      expect(find.text('Gatillos L'), findsOneWidget);
      expect(find.text('Gatillos R'), findsOneWidget);
    });

    test('ArcadeControlConfig serializa y restaura nuevos campos Pro (remaps, escalas, ocultos, Neo Geo, hwKeyMap)', () {
      const cfg = ArcadeControlConfig(
        buttonSpacing: 1.25,
        showBothDpadAndStick: true,
        arcadeLayout: 'neogeo',
        turboTargetIndex: 9,
        macroIndices: [0, 8, 9],
        fastForwardSpeed: 3.0,
        autoSaveOnExit: true,
        touchButtonRemap: {'A': 0, 'B': 8},
        elementScales: {'dpad': 1.25, 'face': 0.9},
        hiddenElements: {'l'},
        hwKeyMap: {96: 8, 97: 0},
        hwKeyLabels: {96: 'A (Mando)', 97: 'B (Mando)'},
        stickOffset: Offset(24, -16),
      );

      final restored = ArcadeControlConfig.decode(cfg.encode());
      expect(restored.buttonSpacing, closeTo(1.25, 0.001));
      expect(restored.showBothDpadAndStick, isTrue);
      expect(restored.arcadeLayout, 'neogeo');
      expect(restored.turboTargetIndex, 9);
      expect(restored.macroIndices, [0, 8, 9]);
      expect(restored.fastForwardSpeed, closeTo(3.0, 0.01));
      expect(restored.autoSaveOnExit, isTrue);
      expect(restored.touchButtonRemap, {'A': 0, 'B': 8});
      expect(restored.elementScales['dpad'], closeTo(1.25, 0.001));
      expect(restored.hiddenElements.contains('l'), isTrue);
      expect(restored.hwKeyMap, {96: 8, 97: 0});
      expect(restored.hwKeyLabels[96], 'A (Mando)');
      expect(restored.stickOffset, const Offset(24, -16));
      expect(restored.hasCustomOffsets, isTrue);
      expect(restored.resetOffsets().stickOffset, Offset.zero);
      expect(restored.resetOffsets().elementScales, isEmpty);
      expect(restored.resetOffsets().hiddenElements, isEmpty);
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
