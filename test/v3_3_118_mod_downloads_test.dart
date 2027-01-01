import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/arcade_mod_store_service.dart';
import 'package:tubotv/services/arcade_ps2_mods_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String rawIndex;
  late String rawManifest;

  setUpAll(() {
    rawIndex = File('assets/mods/gta_sa/store_index.json').readAsStringSync();
    rawManifest = File('assets/mods/gta_sa/manifest.json').readAsStringSync();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ArcadePs2ModsService.instance.resetForTest();
    ArcadeModStoreService.instance.resetForTest();
  });

  group('v3.3.118 · Descargas 4× Range, caché, reanudación y fix Pendiente', () {
    test('store_index.json tiene 0 pendientes, quita Itachi y enlaza GTA V Legacy PS2 real', () {
      final store = ArcadeModStoreService.instance..loadFromJsonString(rawIndex);
      expect(store.items.length, equals(34));
      expect(store.items.where((m) => m.isPending), isEmpty);
      expect(store.items.any((m) => m.id == 'store_itachi_uchiha'), isFalse);

      final supercars = store.items.firstWhere((m) => m.id == 'store_supercars_gtav_pack');
      expect(supercars.isDownloadable, isTrue);
      expect(supercars.verifiedStatus, equals(200));
      expect(supercars.sourceUrl, equals('https://archive.org/download/gta-v_202303/GTA%20V.iso'));
      expect(supercars.sizeBytes, equals(3818848256));

      expect(rawManifest.contains('Pendiente de archivo:'), isFalse);
      for (final m in ArcadePs2ModsService.defaultMods) {
        expect(m.description.startsWith('Pendiente de archivo:'), isFalse, reason: m.id);
      }
    });

    test('descarga paralela 4 conexiones Range ensambla byte-exacto y limpia temporales', () async {
      const total = 4096;
      final payload = Uint8List.fromList(List<int>.generate(total, (i) => i % 251));
      const item = ArcadeModStoreItem(
        id: 'test_parallel_mod',
        name: 'Parallel Test',
        description: '4× Range',
        category: 'Gráficos',
        sizeLabel: '4 KB',
        sizeBytes: total,
        source: 'Test',
        sourceUrl: 'https://example.com/parallel_pack.bin',
        kind: 'archive',
        targetFile: 'parallel_pack.bin',
        status: 'disponible',
        verifiedStatus: 200,
      );
      final store = ArcadeModStoreService.instance..resetForTest(items: [item]);
      final tmpSys = await Directory.systemTemp.createTemp('inutix_p4_');
      try {
        var headCalls = 0;
        final ranges = <String>[];
        final mockClient = MockClient((req) async {
          if (req.method == 'HEAD') {
            headCalls++;
            return http.Response(
              '',
              200,
              headers: {
                'accept-ranges': 'bytes',
                'content-length': '$total',
                'etag': '"v1"',
              },
            );
          }
          final range = req.headers['range'] ?? '';
          ranges.add(range);
          final m = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range);
          expect(m, isNotNull, reason: 'Range inválido: $range');
          final start = int.parse(m!.group(1)!);
          final end = int.parse(m.group(2)!);
          return http.Response.bytes(
            payload.sublist(start, end + 1),
            206,
            headers: {
              'content-range': 'bytes $start-$end/$total',
              'content-length': '${end - start + 1}',
            },
          );
        });

        final res = await store.installMod(
          item,
          systemDir: tmpSys,
          client: mockClient,
          parallelConnections: 4,
          minParallelBytes: 1024,
        );
        expect(res.success, isTrue);
        expect(res.connectionsUsed, equals(4));
        expect(res.resumed, isFalse);
        expect(res.fromCache, isFalse);
        expect(headCalls, equals(1));
        expect(ranges.length, equals(4));
        expect(File(res.localPath).readAsBytesSync(), equals(payload));
        expect(File('${res.localPath}.parts.json').existsSync(), isFalse);
        for (var i = 0; i < 4; i++) {
          expect(File('${res.localPath}.part.$i').existsSync(), isFalse);
        }
      } finally {
        await tmpSys.delete(recursive: true);
      }
    });

    test('reanudación paralela salta segmentos completos y continúa parciales', () async {
      const total = 4096;
      final payload = Uint8List.fromList(List<int>.generate(total, (i) => (i * 7) % 253));
      const item = ArcadeModStoreItem(
        id: 'test_parallel_resume',
        name: 'Parallel Resume',
        description: 'Resume 4×',
        category: 'Gráficos',
        sizeLabel: '4 KB',
        sizeBytes: total,
        source: 'Test',
        sourceUrl: 'https://example.com/resume_pack.bin',
        kind: 'archive',
        targetFile: 'resume_pack.bin',
        status: 'disponible',
        verifiedStatus: 200,
      );
      final store = ArcadeModStoreService.instance..resetForTest(items: [item]);
      final tmpSys = await Directory.systemTemp.createTemp('inutix_p4_res_');
      try {
        final modDir = Directory(p.join(tmpSys.path, 'gta_sa', 'mods', item.id));
        await modDir.create(recursive: true);
        final dest = File(p.join(modDir.path, item.targetFile));
        await File('${dest.path}.parts.json').writeAsString(
          jsonEncode({
            'total': total,
            'etag': '"e1"',
            'segments': [
              {'start': 0, 'end': 1023},
              {'start': 1024, 'end': 2047},
              {'start': 2048, 'end': 3071},
              {'start': 3072, 'end': 4095},
            ],
          }),
        );
        // Segmento 0 completo, segmento 1 a la mitad (512 B).
        await File('${dest.path}.part.0').writeAsBytes(payload.sublist(0, 1024));
        await File('${dest.path}.part.1').writeAsBytes(payload.sublist(1024, 1536));

        final ranges = <String>[];
        final mockClient = MockClient((req) async {
          if (req.method == 'HEAD') {
            return http.Response(
              '',
              200,
              headers: {
                'accept-ranges': 'bytes',
                'content-length': '$total',
                'etag': '"e1"',
              },
            );
          }
          final range = req.headers['range'] ?? '';
          ranges.add(range);
          final m = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range)!;
          final start = int.parse(m.group(1)!);
          final end = int.parse(m.group(2)!);
          return http.Response.bytes(
            payload.sublist(start, end + 1),
            206,
            headers: {'content-range': 'bytes $start-$end/$total'},
          );
        });

        final res = await store.installMod(
          item,
          systemDir: tmpSys,
          client: mockClient,
          parallelConnections: 4,
          minParallelBytes: 1024,
        );
        expect(res.success, isTrue);
        expect(res.resumed, isTrue);
        expect(ranges, containsAll(['bytes=1536-2047', 'bytes=2048-3071', 'bytes=3072-4095']));
        expect(ranges.length, equals(3)); // NO re-descargó segmento 0
        expect(File(res.localPath).readAsBytesSync(), equals(payload));
      } finally {
        await tmpSys.delete(recursive: true);
      }
    });

    test('fallback a stream único cuando servidor devuelve HTTP 200 ignorando Range', () async {
      const total = 2048;
      final payload = Uint8List.fromList(List<int>.filled(total, 42));
      const item = ArcadeModStoreItem(
        id: 'test_fallback_single',
        name: 'Fallback Test',
        description: 'No Range',
        category: 'Gráficos',
        sizeLabel: '2 KB',
        sizeBytes: total,
        source: 'Test',
        sourceUrl: 'https://example.com/no_range.bin',
        kind: 'archive',
        targetFile: 'no_range.bin',
        status: 'disponible',
        verifiedStatus: 200,
      );
      final store = ArcadeModStoreService.instance..resetForTest(items: [item]);
      final tmpSys = await Directory.systemTemp.createTemp('inutix_p4_fb_');
      try {
        final mockClient = MockClient((req) async {
          if (req.method == 'HEAD') {
            return http.Response(
              '',
              200,
              headers: {'accept-ranges': 'bytes', 'content-length': '$total'},
            );
          }
          return http.Response.bytes(payload, 200);
        });
        final res = await store.installMod(
          item,
          systemDir: tmpSys,
          client: mockClient,
          parallelConnections: 4,
          minParallelBytes: 1024,
        );
        expect(res.success, isTrue);
        expect(res.connectionsUsed, equals(1));
        expect(File(res.localPath).readAsBytesSync(), equals(payload));
      } finally {
        await tmpSys.delete(recursive: true);
      }
    });

    test('marca hermanos con mismo sourceUrl como Instalado sin reabrir + caché local 0 requests', () async {
      final store = ArcadeModStoreService.instance..loadFromJsonString(rawIndex);
      final ps2 = ArcadePs2ModsService.instance;
      final graphics = store.items.firstWhere((m) => m.id == 'store_gta5_graphics_preset');
      final cj = store.items.firstWhere((m) => m.id == 'store_cj_hd_overhaul');
      final weapons = store.items.firstWhere((m) => m.id == 'store_gta5_weapons_pack');
      final tmpSys = await Directory.systemTemp.createTemp('inutix_sib_cache_');
      try {
        var netCalls = 0;
        final mockClient = MockClient((req) async {
          netCalls++;
          return http.Response('FAKE_PACK_DATA', 200);
        });
        final res = await store.installMod(
          graphics,
          systemDir: tmpSys,
          client: mockClient,
          parallelConnections: 1,
        );
        expect(res.success, isTrue);
        expect(netCalls, equals(1));
        // Sin reabrir: las 3 entradas que comparten el archivo pasan a Instalado ✓
        expect(store.statusLabelFor(graphics), equals('Instalado ✓'));
        expect(store.statusLabelFor(cj), equals('Instalado ✓'));
        expect(store.statusLabelFor(weapons), equals('Instalado ✓'));
        expect(ps2.statusForMod('reshade_color'), equals(ArcadePs2ModStatus.appliedFile));
        expect(ps2.statusForMod('hd_ped_models'), equals(ArcadePs2ModStatus.appliedFile));
        expect(ps2.statusForMod('hd_weapons'), equals(ArcadePs2ModStatus.appliedFile));

        // Reinstalar desde caché local tras limpiar prefs en memoria: 0 requests de red.
        final fileLen = File(res.localPath).lengthSync();
        final cachedItem = ArcadeModStoreItem(
          id: 'cached_sibling',
          name: 'Cached Sibling',
          description: 'Reuse',
          category: 'Gráficos',
          sizeLabel: '$fileLen B',
          sizeBytes: fileLen,
          source: 'Test',
          sourceUrl: 'https://example.com/cached.bin',
          kind: 'archive',
          targetFile: graphics.targetFile,
          status: 'disponible',
          verifiedStatus: 200,
        );
        final res2 = await store.installMod(
          cachedItem,
          systemDir: tmpSys,
          client: MockClient((_) async => throw StateError('No debe usar red en caché hit')),
        );
        expect(res2.success, isTrue);
        expect(res2.fromCache, isTrue);
        expect(res2.connectionsUsed, equals(0));
      } finally {
        await tmpSys.delete(recursive: true);
      }
    });
  });
}
