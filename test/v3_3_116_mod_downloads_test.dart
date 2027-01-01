import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/arcade_mod_store_service.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/services/arcade_ps2_mods_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String rawIndex;

  setUpAll(() {
    rawIndex = File('assets/mods/gta_sa/store_index.json').readAsStringSync();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ArcadePs2ModsService.instance.resetForTest();
    ArcadeModStoreService.instance.resetForTest();
  });

  group('v3.3.116 · Descargas rápidas, reanudación, background y sync PS2', () {
    test('installMod persiste, copia .pnach, sincroniza installedAssetMods y coreOptionsForMods', () async {
      final store = ArcadeModStoreService.instance..loadFromJsonString(rawIndex);
      final ps2 = ArcadePs2ModsService.instance;
      final item = store.items.firstWhere((m) => m.id == 'store_widescreen_pnach');
      final tmpSys = await Directory.systemTemp.createTemp('inutix_dl_sync_');
      final tmpRom = await Directory.systemTemp.createTemp('inutix_rom_sync_');
      try {
        const pnach = 'gametitle=GTA SA\npatch=1,EE,00111111,word,00000001\n';
        final mockClient = MockClient((req) async => http.Response(pnach, 200));

        final res = await store.installMod(
          item,
          systemDir: tmpSys,
          client: mockClient,
        );
        expect(res.success, isTrue);
        expect(store.isInstalled(item.id), isTrue);
        expect(ps2.isAssetModInstalled('widescreen_16x9'), isTrue);
        expect(ps2.statusForMod('widescreen_16x9'), equals(ArcadePs2ModStatus.appliedFile));
        expect(File(res.cheatPath).existsSync(), isTrue);
        expect(
          res.cheatPath,
          endsWith(p.join('pcsx2', 'cheats', 'SLUS-20946_2C6BE434.pnach')),
        );

        final opts = ps2.coreOptionsForMods();
        expect(opts['pcsx2_widescreen_patches'], equals('enabled'));
        expect(opts['pcsx2_aspect_ratio'], equals('16:9'));

        // Regresión crítica: applyModsToRomDir NO debe borrar mods instalados
        // desde la tienda ni devolverlos a "pendiente archivo".
        await ps2.applyModsToRomDir(
          romDir: tmpRom,
          systemDir: tmpSys,
          sourceModsDir: await Directory.systemTemp.createTemp('inutix_empty_src_'),
        );
        expect(ps2.isAssetModInstalled('widescreen_16x9'), isTrue);
        expect(ps2.statusForMod('widescreen_16x9'), equals(ArcadePs2ModStatus.appliedFile));

        final sp = await SharedPreferences.getInstance();
        expect(
          sp.getStringList(ArcadeModStoreService.installedPrefsKey),
          contains(item.id),
        );
        expect(
          sp.getStringList(ArcadePs2ModsService.installedAssetsPrefsKey),
          contains('widescreen_16x9'),
        );
      } finally {
        await tmpSys.delete(recursive: true);
        await tmpRom.delete(recursive: true);
      }
    });

    test('reanudación Range: bytes= tras HEAD Accept-Ranges: bytes y 206 Partial Content', () async {
      final store = ArcadeModStoreService.instance..loadFromJsonString(rawIndex);
      final item = store.items.firstWhere((m) => m.id == 'store_sharp_postfx');
      final tmpSys = await Directory.systemTemp.createTemp('inutix_dl_resume_');
      try {
        const part1 = 'gametitle=GTA SA\n';
        const part2 = 'patch=1,EE,00222222,word,00000002\n';
        const full = '$part1$part2';

        final modDir = Directory(p.join(tmpSys.path, 'gta_sa', 'mods', item.id));
        await modDir.create(recursive: true);
        final partFile = File(p.join(modDir.path, '${item.targetFile}.part'));
        await partFile.writeAsString(part1);

        var sawHead = false;
        var rangeHeader = '';
        final mockClient = MockClient((req) async {
          if (req.method == 'HEAD') {
            sawHead = true;
            return http.Response(
              '',
              200,
              headers: {
                'accept-ranges': 'bytes',
                'content-length': '${full.length}',
              },
            );
          }
          rangeHeader = req.headers['range'] ?? '';
          expect(rangeHeader, equals('bytes=${part1.length}-'));
          return http.Response(
            part2,
            206,
            headers: {
              'content-range': 'bytes ${part1.length}-${full.length - 1}/${full.length}',
              'content-length': '${part2.length}',
            },
          );
        });

        final res = await store.installMod(
          item,
          systemDir: tmpSys,
          client: mockClient,
        );
        expect(sawHead, isTrue);
        expect(rangeHeader, equals('bytes=${part1.length}-'));
        expect(res.success, isTrue);
        expect(File(res.localPath).readAsStringSync(), equals(full));
        expect(File(res.cheatPath).readAsStringSync(), equals(full));
        expect(partFile.existsSync(), isFalse);
      } finally {
        await tmpSys.delete(recursive: true);
      }
    });

    test('startBackgroundInstall publica progreso global en ValueNotifier y no bloquea', () async {
      final store = ArcadeModStoreService.instance..loadFromJsonString(rawIndex);
      final ps2 = ArcadePs2ModsService.instance;
      await ps2.setPreset(ArcadePs2ModPreset.hyperrealistic);
      final item = store.items.firstWhere((m) => m.id == 'store_hd_remaster_pack');
      final tmpSys = await Directory.systemTemp.createTemp('inutix_dl_bg_');
      try {
        final gate = Completer<void>();
        final seenActive = <double>[];
        void listener() {
          final v = store.activeDownloadNotifier.value;
          if (v != null && v.modId == item.id) {
            seenActive.add(v.progress);
          }
        }

        store.activeDownloadNotifier.addListener(listener);
        final done = Completer<ArcadeModStoreInstallResult>();
        final mockClient = MockClient.streaming((req, _) async {
          final ctrl = StreamController<List<int>>();
          () async {
            ctrl.add(List<int>.filled(1024, 65));
            await gate.future;
            ctrl.add(List<int>.filled(1024, 66));
            await ctrl.close();
          }();
          return http.StreamedResponse(ctrl.stream, 200, contentLength: 2048);
        });

        store.startBackgroundInstall(
          item,
          systemDir: tmpSys,
          client: mockClient,
          onComplete: done.complete,
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(store.hasActiveDownloads, isTrue);
        expect(store.activeDownloadNotifier.value?.modId, equals(item.id));
        expect(seenActive, isNotEmpty);

        gate.complete();
        final res = await done.future;
        store.activeDownloadNotifier.removeListener(listener);

        expect(res.success, isTrue);
        expect(store.hasActiveDownloads, isFalse);
        expect(store.activeDownloadNotifier.value, isNull);
        expect(ps2.isAssetModInstalled('hd_textures'), isTrue);
        final opts = ps2.coreOptionsForMods(
          ps2.enabledMap,
          null,
          ArcadePs2ModPreset.hyperrealistic,
          const ArcadeDeviceTier(tier: 'high', batteryPct: 90),
        );
        expect(opts['pcsx2_texture_replacements'], equals('auto'));
      } finally {
        await tmpSys.delete(recursive: true);
      }
    });
  });
}
