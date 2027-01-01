import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_boxart_index.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_console_profiles.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/services/arcade_ps2_mods_service.dart';

class _FakeAssetBundle extends CachingAssetBundle {
  final Map<String, Uint8List> assets;
  int loadCalls = 0;

  _FakeAssetBundle(this.assets);

  @override
  Future<ByteData> load(String key) async {
    loadCalls++;
    final bytes = assets[key];
    if (bytes == null) throw FlutterError('Missing asset: $key');
    return ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.length);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v3.3.112 · Retro TV 100% automático sin configuración', () {
    const allConsoleIds = [
      'wii',
      'gc',
      '3ds',
      'dc',
      'saturn',
      'ps2',
      'psp',
      'arcade',
      'ps1',
      'snes',
      'n64',
      'nds',
      'gba',
      'nes',
      'md',
      'gbc',
      'gb',
    ];

    test('Las 17 consolas retro + 3 Vulkan tienen perfil, core arm64, y Switch/Xbox One en unsupported', () {
      final catalogIds = ArcadeCatalogService.consoles.map((c) => c.id).toSet();
      expect(catalogIds, equals(allConsoleIds.toSet()));
      for (final banned in ['ps3', 'xbox', 'xbox360', 'xbox_one', 'wiiu', 'switch']) {
        expect(catalogIds, isNot(contains(banned)));
      }
      for (final vk in ['xbox', 'xbox360', 'wiiu']) {
        final p = ArcadeConsoleProfiles.all[vk];
        expect(p, isNotNull, reason: 'Falta perfil Vulkan nativo para $vk');
        expect(p!.supported, isTrue);
        expect(p.requiresVulkan, isTrue);
        expect(p.coreSo, isNotEmpty);
      }
      for (final pending in ['xbox_one', 'switch']) {
        final u = ArcadeConsoleProfiles.unsupported[pending];
        expect(u, isNotNull, reason: 'Falta nota honesta unsupported para $pending');
        expect(u!.supported, isFalse);
      }

      for (final c in ArcadeCatalogService.consoles) {
        final profile = ArcadeConsoleProfiles.byId(c.id);
        expect(c.isRetroOnly, isTrue, reason: '${c.id} debe ser solo retro');
        expect(c.capacityNote, isNotEmpty, reason: '${c.id} requiere capacityNote');
        expect(c.capacityNote, equals(profile.capacityNote));
        expect(
          c.recommendedPerfMode,
          equals(profile.perfTierByDeviceTier['high']),
          reason: '${c.id} recommendedPerfMode debe venir del perfil',
        );
        expect(
          profile.coreSo,
          equals(ArcadeNativeRetroService.consoleCoreFiles[c.id]),
        );
      }
    });

    test('Tiers automáticos low/mid/high y nunca quality en ps2/psp/n64/nds/ps1', () {
      const low = ArcadeDeviceTier(tier: 'low', batteryPct: 80);
      const mid = ArcadeDeviceTier(tier: 'mid', batteryPct: 80);
      const high = ArcadeDeviceTier(tier: 'high', batteryPct: 80);
      const lowBat = ArcadeDeviceTier(tier: 'high', batteryPct: 12);
      const hot = ArcadeDeviceTier(
        tier: 'high',
        batteryPct: 80,
        thermalStatus: 3,
        isThermalThrottled: true,
      );

      for (final id in ['wii', 'ps2', 'psp', 'n64', 'nds', 'ps1']) {
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, low), 'performance');
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, mid), 'performance');
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, high), 'auto');
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, lowBat), 'performance');
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, hot), 'performance');
        expect(
          ArcadeConsoleProfiles.perfTierForConsole(id, high),
          isNot('quality'),
          reason: '$id nunca debe usar quality',
        );
      }

      for (final id in ['nes', 'snes', 'gb', 'gbc', 'gba', 'md', 'arcade']) {
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, low), 'performance');
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, mid), 'performance');
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, high), 'quality');
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, lowBat), 'ultra_low');
        expect(ArcadeConsoleProfiles.perfTierForConsole(id, hot), 'ultra_low');
      }
    });

    test('BIOS requerida SOLO en ps1, ps2 y nds + assets empaquetados y verificados', () async {
      for (final id in allConsoleIds) {
        final required = ArcadeConsoleProfiles.byId(id).biosRequired;
        expect(
          required,
          equals(id == 'ps1' || id == 'ps2' || id == 'nds'),
          reason: 'biosRequired incorrecto para $id',
        );
      }

      final pubspec = File('pubspec.yaml').readAsStringSync();
      const expectedFiles = {
        'scph30001r.bin': (4194304, 'b107b5710042abe887c0f6175f6e94bb'),
        'scph1001.bin': (524288, '924e392ed05558ffdb115408c263dccf'),
        'bios7.bin': (16384, 'df692a80a5b1bc90728bc3dfc76cd948'),
        'bios9.bin': (4096, 'a392174eb3e572fed6447e956bde4b25'),
        'firmware.bin': (262144, '3c704824663ce26b6a1ed4d85238ae5b'),
      };
      for (final entry in expectedFiles.entries) {
        final f = File('assets/bios/${entry.key}');
        expect(f.existsSync(), isTrue, reason: 'Falta ${f.path}');
        expect(pubspec, contains('assets/bios/${entry.key}'));
        final bytes = await f.readAsBytes();
        expect(bytes.length, entry.value.$1, reason: 'Tamaño inesperado en ${entry.key}');
        expect(md5.convert(bytes).toString(), entry.value.$2, reason: 'MD5 inválido en ${entry.key}');
      }
      expect(File('assets/bios/README.md').existsSync(), isTrue);
    });

    test('ensureBundledBiosIfNeeded extrae PS1/NDS sin sobrescribir BIOS válidas de usuario', () async {
      final tmp = await Directory.systemTemp.createTemp('inutix_bios_auto_');
      try {
        final sysDir = Directory('${tmp.path}/sys');
        final ps1Payload = Uint8List.fromList(List<int>.filled(2048, 0x11));
        final b7Payload = Uint8List.fromList(List<int>.filled(2048, 0x22));
        final b9Payload = Uint8List.fromList(List<int>.filled(2048, 0x33));
        final fwPayload = Uint8List.fromList(List<int>.filled(2048, 0x44));
        final bundle = _FakeAssetBundle({
          'assets/bios/scph1001.bin': ps1Payload,
          'assets/bios/bios7.bin': b7Payload,
          'assets/bios/bios9.bin': b9Payload,
          'assets/bios/firmware.bin': fwPayload,
        });

        final snesGame = ArcadeCatalogService.featuredClassics
            .firstWhere((g) => g.consoleId == 'snes');
        expect(
          await ArcadeCatalogService.instance.ensureBundledBiosIfNeeded(
            snesGame,
            systemDir: sysDir,
            bundle: bundle,
          ),
          isTrue,
        );
        expect(bundle.loadCalls, 0);

        final ps1Game = ArcadeCatalogService.featuredClassics
            .firstWhere((g) => g.id == 'ps1_crash1');
        expect(
          await ArcadeCatalogService.instance.ensureBundledBiosIfNeeded(
            ps1Game,
            systemDir: sysDir,
            bundle: bundle,
          ),
          isTrue,
        );
        expect(await File('${sysDir.path}/scph1001.bin').readAsBytes(), ps1Payload);

        // No sobrescribe una BIOS PS1 válida de usuario.
        final userPs1 = Uint8List.fromList(List<int>.filled(4096, 0x7A));
        await File('${sysDir.path}/scph1001.bin').writeAsBytes(userPs1);
        final prevCalls = bundle.loadCalls;
        expect(
          await ArcadeCatalogService.instance.ensureBundledBiosIfNeeded(
            ps1Game,
            systemDir: sysDir,
            bundle: bundle,
          ),
          isTrue,
        );
        expect(bundle.loadCalls, prevCalls);
        expect(await File('${sysDir.path}/scph1001.bin').readAsBytes(), userPs1);

        // NDS extrae los 3 archivos.
        final ndsGame = ArcadeCatalogService.featuredClassics
            .firstWhere((g) => g.id == 'nds_mkds');
        expect(
          await ArcadeCatalogService.instance.ensureBundledBiosIfNeeded(
            ndsGame,
            systemDir: sysDir,
            bundle: bundle,
          ),
          isTrue,
        );
        expect(await File('${sysDir.path}/bios7.bin').readAsBytes(), b7Payload);
        expect(await File('${sysDir.path}/bios9.bin').readAsBytes(), b9Payload);
        expect(await File('${sysDir.path}/firmware.bin').readAsBytes(), fwPayload);
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('Cores arm64 existen en jniLibs y cada clave coreOptions existe en su ELF', () {
      for (final profile in ArcadeConsoleProfiles.all.values) {
        final soFile = File('android/app/src/main/jniLibs/arm64-v8a/${profile.coreSo}');
        expect(soFile.existsSync(), isTrue, reason: 'Falta ${soFile.path}');
        expect(soFile.lengthSync(), greaterThan(500000));
        final raw = latin1.decode(soFile.readAsBytesSync());
        for (final key in profile.coreOptions.keys) {
          expect(
            raw.contains('\x00$key\x00'),
            isTrue,
            reason: 'Clave "$key" no encontrada en ${profile.coreSo}',
          );
        }
      }
      expect(
        ArcadeConsoleProfiles.byId('ps2').coreOptions.length,
        27,
        reason: 'PCSX2 debe mantener las 27 claves verificadas (+pcsx2_cheats y +pcsx2_memcard_slot1_enable)',
      );
    });

    test('Manifest de mods GTA SA sigue sincronizado con claves PCSX2 verificadas', () {
      final manifest = jsonDecode(
        File('assets/mods/gta_sa/manifest.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final mods = (manifest['mods'] as List<dynamic>).cast<Map<String, dynamic>>();
      final ps2Keys = ArcadeConsoleProfiles.byId('ps2').coreOptions.keys.toSet();
      final defaultIds = ArcadePs2ModsService.defaultMods.map((m) => m.id).toSet();
      expect(mods.map((m) => m['id'].toString()).toSet(), equals(defaultIds));
      for (final mod in mods) {
        final coreOpts = mod['coreOptions'];
        if (coreOpts is Map) {
          for (final k in coreOpts.keys) {
            expect(
              ps2Keys.contains(k.toString()),
              isTrue,
              reason: 'Clave desconocida en manifest: $k',
            );
          }
        }
      }
    });

    test('Entradas emblemáticas añadidas existen sin IDs duplicados y con boxart exacto', () async {
      final classics = ArcadeCatalogService.featuredClassics;
      final ids = classics.map((g) => g.id).toList();
      expect(ids.toSet().length, equals(ids.length), reason: 'Hay IDs duplicados en featuredClassics');

      final idx = ArcadeBoxartIndex.instance;
      await idx.ensureLoaded();
      const expectedBoxarts = {
        'ps1_crash1': 'Crash Bandicoot (USA)',
        'ps1_ff7': 'Final Fantasy VII (USA) (Disc 1)',
        'ps1_revil2': 'Resident Evil 2 (Europe) (Disc 1)',
        'nds_mkds': 'Mario Kart DS (USA) (En,Fr,De,Es,It)',
        'nds_pkmn_diamond': 'Pokemon - Diamond Version (USA) (Rev 5)',
        'gba_advance_wars': 'Advance Wars (USA) (Rev 1)',
      };
      for (final e in expectedBoxarts.entries) {
        final game = classics.firstWhere((g) => g.id == e.key);
        expect(
          idx.resolveExactName(game.consoleId, fileName: e.value),
          equals(e.value),
          reason: 'Boxart exacto no encontrado en índice para ${e.key}',
        );
        expect(game.downloadUrl, startsWith('https://archive.org/download/'));
      }
    });

    test('UI sin selector manual de perf tier y con etiqueta informativa automática', () {
      final screenSrc =
          File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();
      expect(screenSrc, isNot(contains("label: 'Modo: \${_perfMode.label}'")));
      expect(screenSrc, isNot(contains('onTap: _cyclePerfMode')));
      expect(screenSrc, contains('Rendimiento automático:'));
      expect(screenSrc, contains('ArcadeConsoleProfiles.perfTierForConsole('));
      expect(screenSrc, contains('ensureBundledBiosIfNeeded('));
      expect(screenSrc, contains('if (_ps2BiosMissing || _biosMissing)'));
    });
  });
}
