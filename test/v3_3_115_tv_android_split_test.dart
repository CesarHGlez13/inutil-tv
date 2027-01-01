import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_console_profiles.dart';
import 'package:tubotv/services/arcade_device_kind_service.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/widgets/arcade/arcade_console_showcase.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    ArcadeDeviceKindService.instance.resetForTest();
  });

  group('v3.3.115 · Separación TV vs Android teléfono', () {
    const heavyIds = ['xbox', 'xbox360', 'xbox_one', 'wiiu', 'switch'];
    const retro1to2GbIds = [
      'nes',
      'snes',
      'gb',
      'gbc',
      'md',
      'gba',
      'n64',
      'arcade',
      'ps1',
      'nds',
      'psp',
      'ps2',
    ];

    test('TV con <4 GB RAM oculta Wii y todas las consolas pesadas', () {
      const lowTv = ArcadeDeviceKind(isTv: true, totalRamGb: 2.0);
      final visible =
          ArcadeCatalogService.consolesForDevice(lowTv).map((c) => c.id).toSet();

      expect(visible, equals(retro1to2GbIds.toSet()));
      expect(visible, isNot(contains('wii')));
      for (final id in heavyIds) {
        expect(visible, isNot(contains(id)), reason: '$id debe ocultarse en TV');
        expect(lowTv.isConsoleVisible(id), isFalse);
      }
      final games = ArcadeCatalogService.catalogClassicsForDevice(lowTv);
      expect(games.any((g) => g.consoleId == 'wii'), isFalse);
      for (final id in heavyIds) {
        expect(games.any((g) => g.consoleId == id), isFalse);
      }
    });

    test('TV con >=4 GB RAM muestra Wii pero sigue ocultando pesadas', () {
      const tv4Gb = ArcadeDeviceKind(isTv: true, totalRamGb: 4.0);
      final visible =
          ArcadeCatalogService.consolesForDevice(tv4Gb).map((c) => c.id).toSet();

      expect(visible, containsAll([...retro1to2GbIds, 'wii']));
      expect(visible.length, equals(13));
      for (final id in heavyIds) {
        expect(visible, isNot(contains(id)), reason: '$id prohibida en TV');
      }
    });

    test('Teléfono Android muestra TODAS las consolas (13 retro + 5 pesadas) con badge y RAM', () {
      const phone = ArcadeDeviceKind(
        isTv: false,
        totalRamGb: 8.0,
        supportsVulkan: true,
        apiLevel: 34,
      );
      final visible = ArcadeCatalogService.consolesForDevice(phone);
      final ids = visible.map((c) => c.id).toSet();

      expect(ids, containsAll([...retro1to2GbIds, 'wii', ...heavyIds]));
      expect(visible.length, equals(18));

      for (final id in heavyIds) {
        final console = ArcadeCatalogService.consoleById(id);
        final profile = ArcadeConsoleProfiles.findAny(id);
        expect(profile, isNotNull);
        expect(profile!.supported, isFalse);
        expect(profile.requiresVulkan, isTrue);
        expect(profile.minApi, greaterThanOrEqualTo(28));
        expect(profile.minRamGb, greaterThanOrEqualTo(8));
        expect(console.isHeavyPlatform, isTrue);
        expect(
          console.statusBadge,
          anyOf('Soportada', 'Requiere Vulkan', 'Sin core estable'),
        );
        expect(console.minRamGb, equals(profile.minRamGb));
      }

      // Perfiles con core bajo demanda esperado
      expect(ArcadeConsoleProfiles.findAny('xbox')!.coreFile, 'libretro_xemu.so');
      expect(
        ArcadeConsoleProfiles.findAny('xbox360')!.coreFile,
        'libretro_xenia_edge.so',
      );
      expect(ArcadeConsoleProfiles.findAny('wiiu')!.coreFile, 'libretro_cemu.so');
      expect(ArcadeConsoleProfiles.findAny('xbox_one')!.coreFile, isEmpty);
      expect(ArcadeConsoleProfiles.findAny('switch')!.coreFile, isEmpty);
    });

    test('Cada consola pesada tiene juegos en heavyClassics con URL verificada o ROM pendiente + badge', () {
      final heavyGames = ArcadeCatalogService.heavyClassics;
      final seenIds = <String>{};
      for (final id in heavyIds) {
        expect(
          heavyGames.any((g) => g.consoleId == id),
          isTrue,
          reason: 'Falta al menos 1 juego para $id',
        );
      }

      for (final g in heavyGames) {
        expect(seenIds.add(g.id), isTrue, reason: 'ID duplicado: ${g.id}');
        expect(g.badge, isNotEmpty, reason: '${g.id} requiere badge honesto');
        if (g.isPendingRom) {
          expect(g.sourceUrl, isEmpty);
          expect(g.downloadUrl, isEmpty);
          expect(g.badge, equals('ROM pendiente'));
        } else {
          expect(g.sourceUrl, startsWith('https://archive.org/download/'));
          expect(g.downloadUrl, equals(g.sourceUrl));
          expect(g.sizeBytes, greaterThan(0));
        }
      }
    });

    test('GTA SA PS2 y Wii siguen presentes en featuredClassics', () {
      final ids = ArcadeCatalogService.featuredClassics.map((g) => g.id).toSet();
      expect(ids, contains('ps2_gta_sa'));
      expect(ids, contains('wii_sports_resort'));
      expect(ids, contains('wii_mario_kart'));
    });

    test('fetch_libretro_cores.sh gatea cores pesados tras FETCH_HEAVY_CORES=1 y NO están en jniLibs default', () {
      final script = File('tool/fetch_libretro_cores.sh').readAsStringSync();
      expect(script, contains('FETCH_HEAVY_CORES'));
      expect(script, contains('xemu'));
      expect(script, contains('xenia_edge'));
      expect(script, contains('cemu'));

      final readme = File('assets/consoles/README.md').readAsStringSync();
      expect(readme, contains('FETCH_HEAVY_CORES=1'));
      expect(readme, contains('Core no instalado'));

      for (final heavySo in [
        'libretro_xemu.so',
        'libretro_xenia_edge.so',
        'libretro_cemu.so',
      ]) {
        expect(
          File('android/app/src/main/jniLibs/arm64-v8a/$heavySo').existsSync(),
          isFalse,
          reason: '$heavySo NO debe incluirse en el APK por defecto',
        );
      }
    });

    test('Kotlin plugin expone getDeviceKind, getCoreExists y mapea Wii + cores pesados opcionales', () {
      final kt = File(
        'android/app/src/main/kotlin/dev/cesar/tubotv/InutixRetroPlugin.kt',
      ).readAsStringSync();
      expect(kt, contains('"getDeviceKind"'));
      expect(kt, contains('"getCoreExists"'));
      expect(kt, contains('FEATURE_LEANBACK'));
      expect(kt, contains('FEATURE_TOUCHSCREEN'));
      expect(kt, contains('UI_MODE_TYPE_TELEVISION'));
      expect(kt, contains('FEATURE_VULKAN_HARDWARE_VERSION'));
      expect(kt, contains('"wii" to "libretro_dolphin.so"'));
      expect(kt, contains('"xbox" to "libretro_xemu.so"'));
      expect(kt, contains('"xbox360" to "libretro_xenia_edge.so"'));
      expect(kt, contains('"wiiu" to "libretro_cemu.so"'));

      // Sin selector manual en ArcadeDeviceKindService
      final svc =
          File('lib/services/arcade_device_kind_service.dart').readAsStringSync();
      expect(svc, isNot(contains('manualOverride')));
      expect(svc, isNot(contains('setManual')));
      expect(ArcadeNativeRetroService.nativeConsoleIds, contains('wii'));
    });

    testWidgets('ArcadeConsoleShowcase renderiza retro en TV y pesadas con badge en teléfono', (tester) async {
      const lowTv = ArcadeDeviceKind(isTv: true, totalRamGb: 2.0);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArcadeConsoleShowcase(
              selectedConsoleId: 'all',
              consoles: ArcadeCatalogService.consolesForDevice(lowTv),
              onSelectConsole: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('12 sistemas'), findsOneWidget);
      expect(find.text('Wii'), findsNothing);
      expect(find.text('Xbox'), findsNothing);
      expect(find.text('Switch'), findsNothing);

      const phone = ArcadeDeviceKind(isTv: false, totalRamGb: 8.0);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArcadeConsoleShowcase(
              selectedConsoleId: 'all',
              consoles: ArcadeCatalogService.consolesForDevice(phone),
              onSelectConsole: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('18 sistemas'), findsOneWidget);
    });
  });
}
