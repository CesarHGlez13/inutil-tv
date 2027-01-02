import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_device_kind_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const expectedLightIds = {
    'nes',
    'gb',
    'gbc',
    'snes',
    'md',
    'gba',
    'arcade',
  };

  const excludedConsoleIds = {
    'ps1',
    'ps2',
    'psp',
    'n64',
    'nds',
    'saturn',
    'wii',
    'gc',
    'dc',
    '3ds',
    'xbox',
    'xbox360',
    'xbox_one',
    'wiiu',
    'switch',
  };

  const minimalArm64Hooks = [
    'libfile_redirect_hook.so',
    'libgsl_alloc_hook.so',
    'libhardware_ProcessorInfo.so',
    'libhook_impl.so',
    'libkgsl_context_hook.so',
    'libkgsl_priority_hook.so',
    'libmain_hook.so',
    'libvk_hwstub.so',
  ];

  const allEmulatorSos = [
    'libretro_fceumm.so',
    'libretro_gambatte.so',
    'libretro_snes9x.so',
    'libretro_genesis_plus_gx.so',
    'libretro_mgba.so',
    'libretro_fbneo.so',
    'libretro_parallel_n64.so',
    'libretro_pcsx_rearmed.so',
    'libretro_ppsspp.so',
    'libretro_yabasanshiro.so',
    'libretro_melonds.so',
    'libe.so',
    'libhakuxcore.so',
    'libretro_cemu.so',
    'libretro_citra.so',
    'libretro_dolphin.so',
    'libretro_flycast.so',
    'libretro_pcsx2.so',
    'libyuzu-android.so',
  ];

  group('v3.3.132 · APK unificado liviano (sin flavors ni emuladores embebidos)', () {
    test('build.gradle.kts usa APK único con jniLibs-minimal y sin productFlavors', () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      expect(gradle, isNot(contains('productFlavors')));
      expect(gradle, contains('jniLibs-minimal'));
      expect(gradle, contains('applicationId = "dev.cesar.tubotv"'));
    });

    test('jniLibs-minimal contiene solo los 8 hooks ligeros en arm64 y 0 emuladores', () {
      final arm64Dir = Directory('android/app/src/main/jniLibs-minimal/arm64-v8a');
      final armv7Dir = Directory('android/app/src/main/jniLibs-minimal/armeabi-v7a');
      expect(arm64Dir.existsSync(), isTrue);
      expect(armv7Dir.existsSync(), isTrue);

      for (final hook in minimalArm64Hooks) {
        final f = File('${arm64Dir.path}/$hook');
        expect(f.existsSync(), isTrue, reason: 'Falta hook $hook');
        expect(f.lengthSync(), greaterThan(0));
      }
      expect(arm64Dir.listSync().length, equals(minimalArm64Hooks.length));
      expect(armv7Dir.listSync(), isEmpty);

      for (final so in allEmulatorSos) {
        expect(File('${arm64Dir.path}/$so').existsSync(), isFalse);
        expect(File('${armv7Dir.path}/$so').existsSync(), isFalse);
      }
    });

    test('pubspec.yaml y assets/xendroid no empaquetan BIOS pesadas ni Turnip', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, isNot(contains('scph30001r.bin')));
      expect(pubspec, isNot(contains('Complex_4627.bin')));
      expect(File('android/app/src/main/assets/xendroid/turnip_aio.zip').existsSync(), isFalse);
      expect(File('android/app/src/main/assets/xendroid/turnip_a8xx.zip').existsSync(), isFalse);
    });

    test('En Android TV detectado en runtime solo se muestran las 7 consolas 2D', () {
      const tv = ArcadeDeviceKind(isTv: true, totalRamGb: 2.0);
      final visible = ArcadeCatalogService.consolesForDevice(tv);
      expect(visible.map((c) => c.id).toSet(), equals(expectedLightIds));
      for (final id in excludedConsoleIds) {
        expect(tv.isConsoleVisible(id), isFalse);
      }
    });
  });
}
