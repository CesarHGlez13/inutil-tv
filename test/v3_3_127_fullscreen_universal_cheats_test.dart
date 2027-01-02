import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_cheats_service.dart';
import 'package:tubotv/widgets/arcade/arcade_console_showcase.dart';
import 'package:tubotv/widgets/arcade_touch_gamepad.dart';

void main() {
  group('v3.3.127 · Pantalla completa, trucos universales y fixes QA Xiaomi', () {
    test('ArcadeControlConfig usa pantalla completa (stretch) por defecto y migra configs legacy', () {
      const fresh = ArcadeControlConfig();
      expect(fresh.aspectMode, equals('stretch'));

      // Legacy config sin aspectModeV2 y con 'original' migra a 'stretch'
      final migrated = ArcadeControlConfig.decode('{"aspectMode":"original"}');
      expect(migrated.aspectMode, equals('stretch'));

      // Config explícita v2 respeta la elección del usuario
      final explicitOriginal = ArcadeControlConfig.decode(
        '{"aspectMode":"original","aspectModeV2":true}',
      );
      expect(explicitOriginal.aspectMode, equals('original'));

      final explicitWide = ArcadeControlConfig.decode(
        '{"aspectMode":"wide","aspectModeV2":true}',
      );
      expect(explicitWide.aspectMode, equals('wide'));
    });

    test('Android styles v28 y MainActivity configuran display cutout shortEdges', () {
      final lightV28 = File('android/app/src/main/res/values-v28/styles.xml').readAsStringSync();
      final darkV28 = File('android/app/src/main/res/values-night-v28/styles.xml').readAsStringSync();
      final mainAct = File('android/app/src/main/kotlin/dev/cesar/tubotv/MainActivity.kt').readAsStringSync();
      expect(lightV28, contains('windowLayoutInDisplayCutoutMode'));
      expect(lightV28, contains('shortEdges'));
      expect(darkV28, contains('shortEdges'));
      expect(mainAct, contains('LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES'));
    });

    test('C++ y Kotlin exponen retro_cheat_reset / retro_cheat_set vía JNI', () {
      final cpp = File('android/app/src/main/cpp/inutix_retro_engine.cpp').readAsStringSync();
      final kt = File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixRetroPlugin.kt').readAsStringSync();
      expect(cpp, contains('retro_cheat_reset'));
      expect(cpp, contains('retro_cheat_set'));
      expect(cpp, contains('nativeCheatSet'));
      expect(cpp, contains('nativeCheatReset'));
      expect(cpp, contains('nativeSupportsCheats'));
      expect(kt, contains('"setCheat"'));
      expect(kt, contains('"resetCheats"'));
      expect(kt, contains('"supportsCheats"'));
    });

    test('GTA San Andreas PS2 cuenta con el catálogo completo (>= 50 trucos en múltiples categorías)', () {
      expect(ArcadeCheatsService.gtaSaPs2AllCheats.length, greaterThanOrEqualTo(50));
      final categories = ArcadeCheatsService.gtaSaPs2AllCheats.map((c) => c.category).toSet();
      expect(categories, containsAll(['Jugador', 'Armas', 'Policía', 'Vehículos', 'Clima', 'Mundo', 'Estadísticas']));
      for (final c in ArcadeCheatsService.gtaSaPs2AllCheats) {
        expect(c.sequence, isNotEmpty, reason: 'Secuencia vacía en ${c.id}');
        expect(c.comboDisplay, isNotEmpty);
        for (final idx in c.sequence) {
          expect(idx, inInclusiveRange(0, 15));
        }
      }
    });

    test('Trucos universales cubren clásicos en múltiples consolas y soportan códigos personalizados', () async {
      SharedPreferences.setMockInitialValues({});

      ArcadeGame dummy(String id, String title, String cid) => ArcadeGame(
            id: id,
            title: title,
            consoleId: cid,
            archiveId: '',
            fileName: '',
            sizeBytes: 0,
            genre: 'Acción',
            year: '1999',
            region: 'USA',
            description: '',
            boxartUrl: '',
          );

      expect(ArcadeCheatsService.curatedCheatsForGame(dummy('ps2_gta_sa', 'Grand Theft Auto: San Andreas', 'ps2')).length, greaterThanOrEqualTo(50));
      expect(ArcadeCheatsService.curatedCheatsForGame(dummy('n64_mk64', 'Mario Kart 64', 'n64')), isNotEmpty);
      expect(ArcadeCheatsService.curatedCheatsForGame(dummy('snes_smw', 'Super Mario World', 'snes')), isNotEmpty);
      expect(ArcadeCheatsService.curatedCheatsForGame(dummy('nes_contra', 'Contra', 'nes')), isNotEmpty);
      expect(ArcadeCheatsService.curatedCheatsForGame(dummy('ps1_ctr', 'Crash Team Racing', 'ps1')), isNotEmpty);
      expect(ArcadeCheatsService.curatedCheatsForGame(dummy('psp_gtalcs', 'GTA: Liberty City Stories', 'psp')), isNotEmpty);
      expect(ArcadeCheatsService.curatedCheatsForGame(dummy('gba_em', 'Pokemon Emerald', 'gba')), isNotEmpty);
      expect(ArcadeCheatsService.curatedCheatsForGame(dummy('md_s2', 'Sonic The Hedgehog 2', 'md')), isNotEmpty);

      // Persistencia de trucos personalizados en cualquier juego
      const custom = ArcadeCheatEntry(
        id: 'custom_1',
        title: 'Mi truco',
        subtitle: 'Prueba',
        category: 'Mis códigos',
        kind: ArcadeCheatKind.memoryCode,
        code: '7E0DBE63',
        isCustom: true,
      );
      await ArcadeCheatsService.saveCustomCheats('any_game_99', [custom]);
      await ArcadeCheatsService.saveEnabledMemoryCheatIds('any_game_99', {'custom_1'});
      final loaded = await ArcadeCheatsService.loadCustomCheats('any_game_99');
      final enabled = await ArcadeCheatsService.loadEnabledMemoryCheatIds('any_game_99');
      expect(loaded.length, equals(1));
      expect(loaded.first.code, equals('7E0DBE63'));
      expect(enabled, contains('custom_1'));
    });

    test('Todos los 8 clásicos destacados de Wii U usan formato .wua directo listo para Cemu', () {
      final wiiuGames = ArcadeCatalogService.heavyClassics
          .where((g) => g.consoleId == 'wiiu')
          .toList();
      expect(wiiuGames.length, equals(8));
      for (final g in wiiuGames) {
        expect(
          g.fileName.toLowerCase().endsWith('.wua'),
          isTrue,
          reason: '${g.id} aún no apunta a .wua (${g.fileName})',
        );
      }
    });

    test('PS2 showcase artwork usa variante HTTP 200 verificada (v1.03)', () {
      final ps2Box = ArcadeConsoleShowcase.artworkUrlForConsole('ps2') ?? '';
      final ps2Snap = ArcadeConsoleShowcase.backdropUrlForConsole('ps2') ?? '';
      expect(ps2Box, contains('v1.03'));
      expect(ps2Snap, contains('v1.03'));
    });
  });
}
