import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/arcade_console_profiles.dart';
import 'package:tubotv/services/arcade_device_kind_service.dart';
import 'package:tubotv/services/arcade_mod_store_service.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/services/arcade_ps2_mods_service.dart';
import 'package:tubotv/widgets/arcade_touch_gamepad.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ArcadePs2ModsService.instance.resetForTest();
    ArcadeModStoreService.instance.resetForTest();
    ArcadeDeviceKindService.instance.resetForTest();
  });

  group('v3.3.120 · Vulkan HW Renderer (Xbox/360/Wii U) + Switch puente externo', () {
    test('Presentador Vulkan C++ y símbolos libretro Vulkan existen en el motor nativo', () {
      expect(File('android/app/src/main/cpp/inutix_vk_renderer.h').existsSync(), isTrue);
      expect(File('android/app/src/main/cpp/inutix_vk_renderer.cpp').existsSync(), isTrue);
      final cmake = File('android/app/src/main/cpp/CMakeLists.txt').readAsStringSync();
      expect(cmake, contains('inutix_vk_renderer.cpp'));

      final libretroH = File('android/app/src/main/cpp/libretro.h').readAsStringSync();
      expect(libretroH, contains('RETRO_DEVICE_INDEX_ANALOG_BUTTON'));
      expect(libretroH, contains('RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE'));
      expect(libretroH, contains('RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE'));
      final vkH = File('android/app/src/main/cpp/inutix_vk_renderer.h').readAsStringSync();
      expect(vkH, contains('retro_hw_render_interface_vulkan'));

      final engineCpp = File('android/app/src/main/cpp/inutix_retro_engine.cpp').readAsStringSync();
      expect(engineCpp, contains('VkRenderer'));
      expect(engineCpp, contains('RETRO_HW_CONTEXT_VULKAN'));
      expect(engineCpp, contains('RETRO_DEVICE_INDEX_ANALOG_BUTTON'));
    });

    test('Cores Vulkan arm64 + BIOS/HDD de Xbox Clásico empaquetados y registrados en Kotlin y pubspec', () {
      for (final core in ['libretro_xemu.so', 'libretro_xenia_edge.so', 'libretro_cemu.so']) {
        final f = File('android/app/src/main/jniLibs/arm64-v8a/$core');
        expect(f.existsSync(), isTrue, reason: 'Falta $core');
        expect(f.lengthSync(), greaterThan(10 * 1024 * 1024));
      }
      for (final asset in [
        'assets/bios/xemu/mcpx_1.0.bin',
        'assets/bios/xemu/Complex_4627.bin',
        'assets/bios/xemu/xbox_hdd.qcow2.zip',
      ]) {
        final f = File(asset);
        expect(f.existsSync(), isTrue, reason: 'Falta $asset');
        expect(f.lengthSync(), greaterThanOrEqualTo(512));
      }
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('assets/bios/xemu/mcpx_1.0.bin'));
      expect(pubspec, contains('assets/bios/xemu/Complex_4627.bin'));
      expect(pubspec, contains('assets/bios/xemu/xbox_hdd.qcow2.zip'));

      final kt = File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixRetroPlugin.kt').readAsStringSync();
      expect(kt, contains('"xbox" to "libretro_xemu.so"'));
      expect(kt, contains('"xbox360" to "libretro_xenia_edge.so"'));
      expect(kt, contains('"wiiu" to "libretro_cemu.so"'));
      expect(kt, contains('"launchExternalEmulator"'));
      expect(kt, contains('"getInstalledExternalEmulator"'));
    });

    test('ArcadeNativeRetroService expone las 20 consolas nativas incluyendo Xbox/360/Wii U', () {
      for (final id in ['xbox', 'xbox360', 'wiiu', 'gc', '3ds', 'dc', 'saturn']) {
        expect(ArcadeNativeRetroService.nativeConsoleIds, contains(id));
        expect(ArcadeNativeRetroService.consoleCoreFiles[id], isNotNull);
        expect(ArcadeConsoleProfiles.byId(id).supported, isTrue);
      }
    });
  });

  group('v3.3.120 · PS2 Guardado (Save States 256 MB + Memory Card) y Controles/Trucos GTA SA', () {
    test('C++ y Kotlin elevan cap de save state a 256 MB, timeout 3000 ms, SRAM 16 MB y habilitan Memory Card + Cheats', () {
      final engineCpp = File('android/app/src/main/cpp/inutix_retro_engine.cpp').readAsStringSync();
      expect(engineCpp, contains('256u * 1024u * 1024u'));
      expect(engineCpp, contains('milliseconds(3000)'));
      expect(engineCpp, contains('16u * 1024u * 1024u'));
      expect(engineCpp, contains('"pcsx2_memcard_slot1_enable"'));
      expect(engineCpp, contains('"pcsx2_cheats"'));

      final kt = File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixRetroPlugin.kt').readAsStringSync();
      expect(kt, contains('File(saveDir, "pcsx2/memcards").mkdirs()'));
      expect(kt, contains('File(ps2Sys, "memcards").mkdirs()'));
    });

    test('ArcadePs2ModsService emite siempre pcsx2_cheats=enabled y pcsx2_memcard_slot1_enable=enabled + 12 trucos GTA SA válidos', () {
      final opts = ArcadePs2ModsService.instance.coreOptionsForMods();
      expect(opts['pcsx2_cheats'], equals('enabled'));
      expect(opts['pcsx2_memcard_slot1_enable'], equals('enabled'));

      expect(ArcadePs2ModsService.gtaSaPs2Cheats.length, equals(12));
      for (final cheat in ArcadePs2ModsService.gtaSaPs2Cheats) {
        expect(cheat.sequence, isNotEmpty);
        for (final idx in cheat.sequence) {
          expect(idx, inInclusiveRange(0, 13), reason: 'Índice fuera de rango en ${cheat.id}');
        }
      }
    });

    test('ArcadeModStoreService resuelve la edición ROM modificada activa y replica .pnach multi-CRC', () async {
      final tmp = await Directory.systemTemp.createTemp('inutix_v33120_mods_');
      try {
        final sysDir = Directory('${tmp.path}/retro_system');
        final romDir = Directory('${tmp.path}/roms');
        final srcModsDir = Directory('${tmp.path}/src_mods');
        await sysDir.create(recursive: true);
        await romDir.create(recursive: true);
        await srcModsDir.create(recursive: true);

        // 1) Probar que aplicar un .pnach escribe las 4 variantes de CRC USA en pcsx2/cheats/.
        final pnachSrc = File('${srcModsDir.path}/patches/SLUS-20946_2C6BE434.pnach');
        await pnachSrc.parent.create(recursive: true);
        await pnachSrc.writeAsString('gametitle=GTA SA\npatch=1,EE,00123456,word,00000000\n');
        final applyRes = await ArcadePs2ModsService.instance.applyModsToRomDir(
          romDir: romDir,
          systemDir: sysDir,
          sourceModsDir: srcModsDir,
        );
        expect(applyRes.coreOptions['pcsx2_cheats'], equals('enabled'));
        for (final name in ArcadePs2ModsService.gtaSaUsaPnachNames) {
          final f = File('${sysDir.path}/pcsx2/cheats/$name');
          expect(f.existsSync(), isTrue, reason: 'Falta variante CRC $name');
        }

        // 2) Probar resolución de edición ROM modificada activa (.iso).
        const isoMod = ArcadeModStoreItem(
          id: 'store_supercars_gtav_pack',
          name: 'GTA V Legacy (ISO PS2)',
          description: 'ISO PS2 modificada',
          category: 'Vehículos',
          sizeLabel: '3.6 GB',
          sizeBytes: 3818848256,
          source: 'Archive.org',
          sourceUrl: 'https://archive.org/download/gta-v_202303/GTA%20V.iso',
          kind: 'archive',
          targetFile: 'GTA_V_Legacy_PS2.iso',
          status: 'disponible',
        );
        expect(isoMod.isFullRomEdition, isTrue);
        expect(isoMod.isDirectlyBootableRomEdition, isTrue);

        final store = ArcadeModStoreService.instance;
        store.resetForTest(
          items: const [isoMod],
          installedIds: const {'store_supercars_gtav_pack'},
          activeModdedRomId: 'store_supercars_gtav_pack',
        );
        final isoFile = File(
          '${sysDir.path}/gta_sa/mods/store_supercars_gtav_pack/GTA_V_Legacy_PS2.iso',
        );
        await isoFile.parent.create(recursive: true);
        await isoFile.writeAsBytes(List<int>.filled(2 * 1024 * 1024, 0x42));

        final resolved = await store.resolveActiveModdedRomPath(systemDir: sysDir);
        expect(resolved, equals(isoFile.path));

        await store.setActiveModdedRom(null);
        expect(await store.resolveActiveModdedRomPath(systemDir: sysDir), isNull);
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    testWidgets('PS2 permite alternar entre Stick y Cruceta digital (sin forzar || isPs2)', (tester) async {
      final gamepadSrc = File('lib/widgets/arcade_touch_gamepad.dart').readAsStringSync();
      expect(gamepadSrc, isNot(contains('widget.useAnalogStick || isPs2')));

      // Verificar que ArcadeTouchGamepad renderiza limpiamente PS2 en modo Cruceta (useAnalogStick: false)
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 400,
              child: ArcadeTouchGamepad(
                consoleId: 'ps2',
                accent: const Color(0xFF3B82F6),
                landscape: true,
                useAnalogStick: false,
                controlScale: 1.0,
                opacity: 0.75,
                hapticsEnabled: false,
                onInputBatch: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
