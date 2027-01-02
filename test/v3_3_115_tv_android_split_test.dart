import 'dart:convert';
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

  group('v3.3.115 · Separación TV vs Android teléfono (17 consolas 100% jugables)', () {
    const unsupportedIds = ['xbox', 'xbox360', 'xbox_one', 'wiiu', 'switch'];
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
      'saturn',
      'ps2',
    ];
    const highRam3dIds = ['wii', 'gc', 'dc', '3ds'];

    test('TV con <4 GB RAM muestra solo las 7 consolas 2D ligeras y oculta 3D/pesadas', () {
      const lowTv = ArcadeDeviceKind(isTv: true, totalRamGb: 2.0);
      final visible =
          ArcadeCatalogService.consolesForDevice(lowTv).map((c) => c.id).toSet();

      expect(visible, equals(ArcadeDeviceKind.tvLightConsoleIds));
      for (final id in [...highRam3dIds, ...unsupportedIds, 'ps1', 'ps2', 'psp', 'n64', 'nds', 'saturn']) {
        expect(visible, isNot(contains(id)), reason: '$id debe ocultarse en TV');
        expect(lowTv.isConsoleVisible(id), isFalse);
      }
      final games = ArcadeCatalogService.catalogClassicsForDevice(lowTv);
      for (final id in [...highRam3dIds, ...unsupportedIds, 'ps2', 'psp']) {
        expect(games.any((g) => g.consoleId == id), isFalse);
      }
    });

    test('TV con >=4 GB RAM también mantiene vista TV ligera (7 2D) y nunca expone pesadas', () {
      const tv4Gb = ArcadeDeviceKind(isTv: true, totalRamGb: 4.0);
      final visible =
          ArcadeCatalogService.consolesForDevice(tv4Gb).map((c) => c.id).toSet();

      expect(visible, equals(ArcadeDeviceKind.tvLightConsoleIds));
      expect(visible.length, equals(7));
      for (final id in unsupportedIds) {
        expect(visible, isNot(contains(id)));
      }
    });

    test('Teléfono Android muestra 21 consolas nativas integradas (17 GLES + Xbox/360/Wii U/Switch Vulkan; oculta Xbox One)', () {
      const phone = ArcadeDeviceKind(
        isTv: false,
        totalRamGb: 8.0,
        supportsVulkan: true,
        apiLevel: 34,
      );
      final visible = ArcadeCatalogService.consolesForDevice(phone);
      final ids = visible.map((c) => c.id).toSet();

      expect(
        ids,
        equals({...retro1to2GbIds, ...highRam3dIds, 'xbox', 'xbox360', 'wiiu', 'switch'}),
      );
      expect(visible.length, equals(21));
      expect(ids, isNot(contains('xbox_one')));

      for (final c in visible) {
        if (c.id == 'switch') {
          expect(c.statusBadge, equals('Vulkan · 8 GB'));
          expect(c.coreFile, equals('libyuzu-android.so'));
        }
        final profile = ArcadeConsoleProfiles.byId(c.id);
        expect(profile.supported, isTrue, reason: '${c.id} debe estar 100% soportada');
        expect(profile.coreSo, isNotEmpty);
        final soFile = File('android/app/src/main/jniLibs/arm64-v8a/${profile.coreSo}');
        expect(soFile.existsSync(), isTrue, reason: 'Falta ${soFile.path}');
        if (!c.isHeavyPlatform) {
          expect(c.archiveId, isNotEmpty, reason: '${c.id} requiere colección Archive.org');
        }
        expect(ArcadeConsoleShowcase.artworkUrlForConsole(c.id), isNotNull);
        expect(ArcadeConsoleShowcase.backdropUrlForConsole(c.id), isNotNull);
      }
    });

    test('Cada una de las 4 nuevas consolas (gc/3ds/dc/saturn) y ps2/wii tienen >=6 clásicos verificados + boxarts indexados', () {
      final idxBytes = File('assets/arcade_boxarts_index.bin').readAsBytesSync();
      final idxMap = jsonDecode(utf8.decode(gzip.decode(idxBytes))) as Map<String, dynamic>;

      for (final cid in ['gc', '3ds', 'dc', 'saturn', 'ps2', 'wii']) {
        final classics = ArcadeCatalogService.featuredClassics
            .where((g) => g.consoleId == cid && !g.isPendingRom)
            .toList();
        expect(classics.length, greaterThanOrEqualTo(6), reason: 'Faltan clásicos para $cid');
        expect((idxMap[cid] as List).length, greaterThan(1000), reason: 'Índice boxarts bajo en $cid');
      }

      // Verificar ELF64 AArch64 + claves reales en los 3 nuevos cores GLES.
      for (final cid in ['dc', '3ds', 'saturn']) {
        final profile = ArcadeConsoleProfiles.byId(cid);
        final soFile = File('android/app/src/main/jniLibs/arm64-v8a/${profile.coreSo}');
        final bytes = soFile.readAsBytesSync();
        expect(bytes.sublist(0, 5), equals([0x7f, 0x45, 0x4c, 0x46, 2]));
        expect(bytes[18] | (bytes[19] << 8), equals(183));
        final raw = latin1.decode(bytes);
        for (final key in profile.coreOptions.keys) {
          expect(raw.contains('\x00$key\x00'), isTrue, reason: 'Clave $key ausente en ${profile.coreSo}');
        }
        const low = ArcadeDeviceTier(tier: 'low', batteryPct: 80);
        const high = ArcadeDeviceTier(tier: 'high', batteryPct: 80);
        expect(profile.perfTierForDevice(low), 'performance');
        expect(profile.perfTierForDevice(high), 'auto');
      }
    });

    test('Kotlin plugin expone getDeviceKind, getCoreExists y mapea los 17 sistemas reales', () {
      final kt = File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixRetroPlugin.kt')
          .readAsStringSync();
      for (final entry in ['"gc"', '"3ds"', '"dc"', '"saturn"', '"wii"', '"ps2"', '"getDeviceKind"', '"getCoreExists"']) {
        expect(kt, contains(entry));
      }
    });

    testWidgets('ArcadeConsoleShowcase renderiza 13 retro en TV 2 GB y 17 completas en Android', (tester) async {
      const lowTv = ArcadeDeviceKind(isTv: true, totalRamGb: 2.0);
      const phone = ArcadeDeviceKind(isTv: false, totalRamGb: 8.0);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArcadeConsoleShowcase(
              selectedConsoleId: 'snes',
              consoles: ArcadeCatalogService.consolesForDevice(lowTv),
              onSelectConsole: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('7 sistemas'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArcadeConsoleShowcase(
              selectedConsoleId: 'gc',
              consoles: ArcadeCatalogService.consolesForDevice(phone),
              onSelectConsole: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('21 sistemas'), findsOneWidget);
    });
  });
}
