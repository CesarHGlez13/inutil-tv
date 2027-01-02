import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/screens/arcade_emulator_manager_screen.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_device_kind_service.dart';
import 'package:tubotv/services/arcade_emulator_manager_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    ArcadeEmulatorManagerService.instance.resetForTest();
  });

  group('v3.3.135 · Manifiesto servidor y emuladores bajo demanda (APK unificado)', () {
    test('tool/emulators_manifest.json incluye los 19 emuladores descargables + 2 Turnip', () {
      final raw = File('tool/emulators_manifest.json').readAsStringSync();
      final full = ArcadeEmulatorManagerService.parseFullManifestJson(raw);
      expect(full.entries.length, equals(19));
      expect(full.sharedAssets.keys, containsAll(['turnip_aio', 'turnip_a8xx']));

      final byId = {for (final e in full.entries) e.id: e};
      expect(byId['gb']!.consoleIds, containsAll(['gb', 'gbc']));
      expect(byId['wii']!.consoleIds, containsAll(['wii', 'gc']));
      // Todos los 19 emuladores (incluidos Xbox/X360/Switch) son descargables bajo demanda.
      for (final e in full.entries) {
        expect(e.bundledOnly, isFalse, reason: '${e.id} debe ser descargable');
        expect(e.bundledInTvLight, isFalse);
        for (final abiEntry in e.abis.entries) {
          expect(abiEntry.value.url, startsWith('https://api.inutix.com/'));
          expect(abiEntry.value.sizeBytes, greaterThan(100 * 1024));
          expect(abiEntry.value.effectiveInstalledBytes, greaterThanOrEqualTo(abiEntry.value.sizeBytes));
          expect(abiEntry.value.sha256.length, equals(64));
        }
      }
      expect(byId['xbox']!.requiresTurnip, isTrue);
      expect(byId['xbox360']!.requiresTurnip, isTrue);
      expect(byId['switch']!.requiresTurnip, isTrue);
      expect(byId['ps1']!.abis.keys, containsAll(['armeabi-v7a', 'arm64-v8a']));
      expect(byId['ps2']!.abis.keys, equals(['arm64-v8a']));
    });

    test('parseManifestJson soporta formato Firestore REST fields y entradas planas por ABI', () {
      final firestoreDoc = jsonEncode({
        'fields': {
          'schemaVersion': {'integerValue': '2'},
          'emulators': {
            'arrayValue': {
              'values': [
                {
                  'mapValue': {
                    'fields': {
                      'id': {'stringValue': 'ps1'},
                      'name': {'stringValue': 'PlayStation 1'},
                      'coreFile': {'stringValue': 'libretro_pcsx_rearmed.so'},
                      'type': {'stringValue': '3d'},
                      'light': {'booleanValue': false},
                      'abi': {'stringValue': 'armeabi-v7a'},
                      'sizeBytes': {'integerValue': '761772'},
                      'url': {
                        'stringValue':
                            'https://api.inutix.com/v1/arcade/emulators/files/cores/ps1-armeabi-v7a.zip'
                      },
                      'sha256': {'stringValue': '5db40b44ed5f'},
                    },
                  },
                },
                {
                  'mapValue': {
                    'fields': {
                      'id': {'stringValue': 'ps1'},
                      'name': {'stringValue': 'PlayStation 1'},
                      'coreFile': {'stringValue': 'libretro_pcsx_rearmed.so'},
                      'type': {'stringValue': '3d'},
                      'light': {'booleanValue': false},
                      'abi': {'stringValue': 'arm64-v8a'},
                      'sizeBytes': {'integerValue': '754352'},
                      'url': {
                        'stringValue':
                            'https://api.inutix.com/v1/arcade/emulators/files/cores/ps1-arm64-v8a.zip'
                      },
                      'sha256': {'stringValue': '1d1dd6f57481'},
                    },
                  },
                },
              ],
            },
          },
        },
      });

      final parsed = ArcadeEmulatorManagerService.parseManifestJson(firestoreDoc);
      expect(parsed.length, equals(1));
      expect(parsed.first.abis.keys, containsAll(['armeabi-v7a', 'arm64-v8a']));
      expect(parsed.first.abis['armeabi-v7a']!.sizeBytes, equals(761772));
      expect(parsed.first.abis['arm64-v8a']!.sizeBytes, equals(754352));
    });

    test('validateDownloadUrl exige HTTPS y solo permite HTTP en LAN/loopback', () {
      expect(
        ArcadeEmulatorManagerService.validateDownloadUrl(
          'https://api.inutix.com/v1/arcade/emulators/files/cores/nes-armeabi-v7a.zip',
        ),
        isNotNull,
      );
      expect(
        ArcadeEmulatorManagerService.validateDownloadUrl(
          'http://192.168.100.3:8080/cores/a.zip',
        ),
        isNotNull,
      );
      expect(
        ArcadeEmulatorManagerService.validateDownloadUrl(
          'http://evil.example.com/a.zip',
        ),
        isNull,
      );
      expect(ArcadeEmulatorManagerService.validateDownloadUrl(''), isNull);
    });

    test('En TV oculta todos los 3D/pesados por defecto (muestra solo los 6 emuladores 2D)', () {
      final mgr = ArcadeEmulatorManagerService.instance;
      mgr.setStateForTest(
        supportedAbis: const ['armeabi-v7a', 'armeabi'],
        primaryAbi: 'armeabi-v7a',
      );
      final armv7Tv = mgr
          .visibleEntriesForDevice(tvLightMode: true)
          .map((e) => e.id)
          .toSet();
      expect(armv7Tv, equals({'nes', 'gb', 'snes', 'md', 'gba', 'arcade'}));
      expect(mgr.hasArm64OnlyEntriesHidden(), isTrue);

      mgr.setStateForTest(
        supportedAbis: const ['arm64-v8a', 'armeabi-v7a'],
        primaryAbi: 'arm64-v8a',
      );
      final arm64Tv = mgr
          .visibleEntriesForDevice(tvLightMode: true, showHeavyInTvLight: false)
          .map((e) => e.id)
          .toSet();
      expect(arm64Tv, equals({'nes', 'gb', 'snes', 'md', 'gba', 'arcade'}));
      expect(mgr.hiddenHeavyCountForDevice(tvLightMode: true), equals(13));

      final arm64Phone = mgr
          .visibleEntriesForDevice(tvLightMode: false)
          .map((e) => e.id)
          .toSet();
      expect(arm64Phone.length, equals(19));
    });

    test('Arcade muestra 7 consolas 2D en TV y las compatibles por ABI en teléfono', () {
      const tv = ArcadeDeviceKind(isTv: true, totalRamGb: 2.0);
      const phone = ArcadeDeviceKind(isTv: false, totalRamGb: 8.0);

      final tvConsoles = ArcadeCatalogService.consolesForDevice(tv)
          .map((c) => c.id)
          .toSet();
      expect(tvConsoles, equals(ArcadeDeviceKind.tvLightConsoleIds));

      final mgr = ArcadeEmulatorManagerService.instance;
      final phone32 = ArcadeCatalogService.consolesForDevice(
        phone,
        abiSupportedConsoleIds: mgr.supportedConsoleIdsForAbis(const ['armeabi-v7a']),
      ).map((c) => c.id).toSet();
      expect(phone32, containsAll(['nes', 'snes', 'ps1', 'n64', 'psp']));
      expect(phone32, isNot(contains('ps2')));
      expect(phone32, isNot(contains('switch')));
    });

    test('Loaders nativos (Libretro + Xbox + X360 + Switch) resuelven desde filesDir/inutix_cores', () {
      final locator = File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixCoreLocator.kt')
          .readAsStringSync();
      final plugin = File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixRetroPlugin.kt')
          .readAsStringSync();
      final yuzu = File('android/app/src/main/kotlin/org/yuzu/yuzu_emu/NativeLibrary.kt')
          .readAsStringSync();
      final x360 = File('android/app/src/main/java/xendroid/compose/Emulator.java')
          .readAsStringSync();
      final xbox = File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixXboxNative.kt')
          .readAsStringSync();

      expect(locator, contains('inutix_cores'));
      expect(locator, contains('Os.chmod(file.absolutePath, 365)'));
      expect(locator, contains('isZipFile'));
      expect(plugin, contains('installDownloadedCore'));
      expect(plugin, contains('installExtraAsset'));
      expect(yuzu, contains('System.load(resolved.absolutePath)'));
      expect(x360, contains('System.load(absolutePath)'));
      expect(xbox, contains('System.load(resolved.absolutePath)'));
    });
  });

  group('v3.3.135 · Widget Gestor de Emuladores', () {
    testWidgets('muestra los 6 emuladores 2D en TV y permite revelar 3D/pesados', (tester) async {
      final mgr = ArcadeEmulatorManagerService.instance;
      mgr.setStateForTest(
        entries: ArcadeEmulatorManagerService.parseManifestJson(
          File('tool/emulators_manifest.json').readAsStringSync(),
        ),
        source: EmulatorManifestSource.server,
        primaryAbi: 'arm64-v8a',
        supportedAbis: const ['arm64-v8a', 'armeabi-v7a'],
        freeBytes: 1200 * 1024 * 1024,
        bundledCoreFiles: const {},
        downloadedCores: const {
          'libretro_fceumm.so': DownloadedCoreRecord(
            fileName: 'libretro_fceumm.so',
            abi: 'arm64-v8a',
            path: '/data/user/0/dev.cesar.tubotv/files/inutix_cores/arm64-v8a/libretro_fceumm.so',
            sizeBytes: 2894928,
          ),
        },
      );

      await tester.binding.setSurfaceSize(const Size(1280, 2600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const MaterialApp(
          home: ArcadeEmulatorManagerScreen(
            tvLightOverride: true,
            abisOverride: ['arm64-v8a', 'armeabi-v7a'],
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Gestor de Emuladores'), findsOneWidget);
      expect(find.byKey(const ValueKey('emulator-delete-nes')), findsOneWidget);
      expect(find.byKey(const ValueKey('emulator-card-ps2')), findsNothing);

      final toggle = find.byKey(const ValueKey('emulator-toggle-heavy-btn'));
      expect(toggle, findsOneWidget);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pump();

      expect(find.text('Todos (19)'), findsOneWidget);
      expect(find.byKey(const ValueKey('emulator-download-ps2')), findsOneWidget);
    });
  });
}
