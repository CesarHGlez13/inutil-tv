import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/arcade_console_profiles.dart';
import 'package:tubotv/services/arcade_mod_store_service.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/services/arcade_ps2_mods_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ArcadePs2ModsService.instance.resetForTest();
    ArcadeModStoreService.instance.resetForTest();
  });

  group('v3.3.113 · Tienda de mods GTA SA y plataforma Wii', () {
    test('store_index.json es JSON válido, cubre 7 categorías y no inventa URLs pendientes', () {
      final raw = File('assets/mods/gta_sa/store_index.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final store = ArcadeModStoreService.instance..loadFromJsonString(raw);

      expect(store.items.length, greaterThanOrEqualTo(30));
      expect(
        store.categories,
        containsAll(['Gráficos', 'Personajes', 'Armas', 'Vehículos', 'Gameplay', 'Clima', 'UI']),
      );
      expect(decoded['serial'], equals('SLUS-20946'));
      expect(decoded['crc'], equals('2C6BE434'));

      final seenIds = <String>{};
      for (final item in store.items) {
        expect(seenIds.add(item.id), isTrue, reason: 'ID duplicado: ${item.id}');
        if (item.isPending) {
          expect(item.sourceUrl, isEmpty, reason: '${item.id} pendiente no debe inventar URL');
          expect(item.status, equals('pendiente'));
        } else {
          expect(item.sourceUrl, startsWith('https://'));
          expect(item.verifiedStatus, equals(200));
        }
        for (final k in item.coreOptions.keys) {
          expect(ArcadePs2ModsService.validCoreOptionKeys, contains(k));
        }
      }
    });

    test('búsqueda local instantánea sin red + filtro por categoría', () {
      final raw = File('assets/mods/gta_sa/store_index.json').readAsStringSync();
      final store = ArcadeModStoreService.instance..loadFromJsonString(raw);

      final gtaVGraphics = store.search(query: 'GTA V gráficos');
      expect(gtaVGraphics, isNotEmpty);
      expect(
        gtaVGraphics.any((m) => m.id == 'store_sharp_postfx' || m.id == 'store_hd_remaster_pack'),
        isTrue,
      );
      expect(
        gtaVGraphics.any((m) => m.id == 'store_gta5_graphics_preset' && m.isPending),
        isTrue,
      );

      final itachi = store.search(query: 'personaje Itachi con poderes');
      expect(itachi, isNotEmpty);
      expect(itachi.first.id, equals('store_itachi_uchiha'));
      expect(itachi.first.isPending, isTrue);
      expect(store.statusLabelFor(itachi.first), equals('Pendiente'));

      final vehicles = store.search(category: 'Vehículos');
      expect(vehicles, isNotEmpty);
      expect(vehicles.every((m) => m.category == 'Vehículos'), isTrue);
      expect(vehicles.any((m) => m.id == 'store_handling_cfg'), isTrue);

      final uiOnly = store.search(query: 'radar', category: 'UI');
      expect(uiOnly, isNotEmpty);
      expect(uiOnly.every((m) => m.category == 'UI'), isTrue);
    });

    test('installMod descarga, verifica tamaño > 0, copia .pnach a pcsx2/cheats y marca installed', () async {
      final raw = File('assets/mods/gta_sa/store_index.json').readAsStringSync();
      final store = ArcadeModStoreService.instance..loadFromJsonString(raw);
      final target = store.items.firstWhere((m) => m.id == 'store_widescreen_pnach');
      final tmpSys = await Directory.systemTemp.createTemp('inutix_mod_store_');
      try {
        const fakePnach = 'gametitle=Grand Theft Auto - San Andreas\npatch=1,EE,00123456,word,00000001\n';
        final mockClient = MockClient((req) async {
          expect(req.url.toString(), equals(target.sourceUrl));
          return http.Response(fakePnach, 200);
        });

        final res = await store.installMod(
          target,
          systemDir: tmpSys,
          client: mockClient,
        );
        expect(res.success, isTrue);
        expect(res.bytesWritten, equals(fakePnach.length));
        expect(File(res.localPath).existsSync(), isTrue);
        expect(
          res.cheatPath,
          endsWith('pcsx2/cheats/SLUS-20946_2C6BE434.pnach'),
        );
        expect(File(res.cheatPath).readAsStringSync(), equals(fakePnach));
        expect(store.isInstalled(target.id), isTrue);
        expect(store.statusLabelFor(target), equals('Instalado ✓'));
        expect(
          ArcadePs2ModsService.instance.isAssetModInstalled('widescreen_16x9'),
          isTrue,
        );

        final sp = await SharedPreferences.getInstance();
        expect(
          sp.getStringList(ArcadeModStoreService.installedPrefsKey),
          contains(target.id),
        );
        expect(
          sp.getStringList(ArcadePs2ModsService.installedAssetsPrefsKey),
          contains('widescreen_16x9'),
        );
      } finally {
        await tmpSys.delete(recursive: true);
      }
    });

    test('installMod rechaza respuestas vacías (0 B) o mods pendientes', () async {
      final raw = File('assets/mods/gta_sa/store_index.json').readAsStringSync();
      final store = ArcadeModStoreService.instance..loadFromJsonString(raw);
      final tmpSys = await Directory.systemTemp.createTemp('inutix_mod_empty_');
      try {
        final pendingItem = store.items.firstWhere((m) => m.id == 'store_itachi_uchiha');
        final pendRes = await store.installMod(pendingItem, systemDir: tmpSys);
        expect(pendRes.success, isFalse);
        expect(store.isInstalled(pendingItem.id), isFalse);

        final pnach = store.items.firstWhere((m) => m.id == 'store_sharp_postfx');
        final emptyClient = MockClient((_) async => http.Response('', 200));
        final emptyRes = await store.installMod(
          pnach,
          systemDir: tmpSys,
          client: emptyClient,
        );
        expect(emptyRes.success, isFalse);
        expect(store.isInstalled(pnach.id), isFalse);
        expect(store.stateFor(pnach), equals(ArcadeModStoreInstallState.error));
      } finally {
        await tmpSys.delete(recursive: true);
      }
    });

    test('preset hyperrealista aplica coreOptions de mods híbridos/archivo SOLO si están instalados', () async {
      final ps2 = ArcadePs2ModsService.instance;
      await ps2.setPreset(ArcadePs2ModPreset.hyperrealistic);

      // Sin mods de archivo instalados: NO debe activar texture_replacements ni ee_cycle_rate=0 de high_fps_patch.
      final withoutInstalled = ps2.coreOptionsForMods(
        ps2.enabledMap,
        const <String>{},
        ArcadePs2ModPreset.hyperrealistic,
        const ArcadeDeviceTier(tier: 'high', batteryPct: 90),
      );
      expect(withoutInstalled['pcsx2_texture_replacements'], isNull);
      expect(withoutInstalled['pcsx2_ee_cycle_rate'], isNull);
      // Sí incluye mods core-only activos del preset hyperrealista.
      expect(withoutInstalled['pcsx2_texture_filtering'], equals('bilinear_forced'));

      // Con hd_textures instalado: ahora SÍ aporta sus coreOptions.
      final withHdInstalled = ps2.coreOptionsForMods(
        ps2.enabledMap,
        const {'hd_textures'},
        ArcadePs2ModPreset.hyperrealistic,
        const ArcadeDeviceTier(tier: 'high', batteryPct: 90),
      );
      expect(withHdInstalled['pcsx2_texture_replacements'], equals('auto'));
      expect(withHdInstalled['pcsx2_ee_cycle_rate'], isNull);
    });

    test('Wii (Dolphin) configurado correctamente y plataformas sin core en unsupported', () {
      final wii = ArcadeConsoleProfiles.byId('wii');
      expect(wii.supported, isTrue);
      expect(wii.coreSo, equals('libretro_dolphin.so'));
      expect(wii.biosRequired, isFalse);
      expect(wii.isHeavy3d, isTrue);
      expect(ArcadeNativeRetroService.consoleCoreFiles['wii'], equals('libretro_dolphin.so'));
      expect(File('android/app/src/main/jniLibs/arm64-v8a/libretro_dolphin.so').existsSync(), isTrue);

      for (final id in ['xbox', 'xbox360', 'xbox_one', 'wiiu', 'switch']) {
        final profile = ArcadeConsoleProfiles.unsupported[id];
        expect(profile, isNotNull);
        expect(profile!.supported, isFalse);
        expect(profile.capacityNote, contains('pendiente'));
      }
    });
  });
}
