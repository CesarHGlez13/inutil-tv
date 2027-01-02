import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v3.3.122 · Catálogo multi-colección Archive.org (PS2 + Wii U)', () {
    test('PS2 expone exactamente 16 partes públicas y excluye las 12 401/403', () {
      final ps2 = ArcadeCatalogService.consoleById('ps2');
      const excludedLetters = [
        'A',
        'D',
        'M',
        'N',
        'O',
        'R',
        'S',
        'T',
        'U',
        'V',
        'W',
        'Y',
      ];

      expect(ArcadeCatalogService.ps2PublicArchiveIds.length, equals(16));
      expect(ps2.archiveIds, equals(ArcadeCatalogService.ps2PublicArchiveIds));
      expect(ps2.archiveIds.toSet().length, equals(16));
      expect(ps2.archiveId, equals('ps2-redump-usa-chd-part-g_202207'));
      expect(ps2.archiveIds.first, equals(ps2.archiveId));
      expect(ps2.effectiveArchiveIds, equals(ps2.archiveIds));

      for (final letter in excludedLetters) {
        final blockedExact = 'ps2-redump-usa-chd-part-$letter';
        expect(
          ps2.archiveIds,
          isNot(contains(blockedExact)),
          reason: 'Parte bloqueada $letter no debe incluirse en PS2',
        );
        expect(
          ps2.archiveIds.any(
            (id) =>
                id.toLowerCase() == blockedExact.toLowerCase() ||
                id.toLowerCase().startsWith('${blockedExact.toLowerCase()}_'),
          ),
          isFalse,
          reason: 'Variante bloqueada de parte $letter no debe incluirse en PS2',
        );
      }
    });

    test('Wii U expone exactamente 3 colecciones eShop WUA públicas', () {
      final wiiu = ArcadeCatalogService.consoleById('wiiu');
      expect(ArcadeCatalogService.wiiuPublicArchiveIds.length, equals(3));
      expect(wiiu.archiveIds, equals(ArcadeCatalogService.wiiuPublicArchiveIds));
      expect(wiiu.archiveIds, equals([
        'eshop_wua_archive_1',
        'eshop_wua_archive_2',
        'eshop_wua_archive_3',
      ]));
      expect(wiiu.archiveId, equals('eshop_wua_archive_1'));
      expect(wiiu.archiveIds.first, equals(wiiu.archiveId));
      expect(wiiu.effectiveArchiveIds, equals(wiiu.archiveIds));
    });

    test('Xbox One mantiene archiveIds vacíos; Xbox/360/Switch usan colecciones públicas', () {
      final xboxOne = ArcadeCatalogService.consoleById('xbox_one');
      expect(xboxOne.archiveId, isEmpty);
      expect(xboxOne.archiveIds, isEmpty);
      expect(xboxOne.effectiveArchiveIds, isEmpty);

      for (final id in ['xbox', 'xbox360', 'switch']) {
        final c = ArcadeCatalogService.consoleById(id);
        expect(c.archiveId, isNotEmpty, reason: '$id archiveId debe ser no vacío');
        expect(c.archiveIds, isNotEmpty, reason: '$id archiveIds debe ser no vacío');
        expect(c.archiveIds.first, equals(c.archiveId));
        expect(c.effectiveArchiveIds, equals(c.archiveIds));
      }
    });

    test('Todas las consolas retro tienen archiveIds no vacío con su primario', () {
      for (final c in ArcadeCatalogService.consoles) {
        expect(c.archiveIds, isNotEmpty, reason: '${c.id} requiere archiveIds');
        expect(
          c.archiveIds.first,
          equals(c.archiveId),
          reason: '${c.id} archiveId debe ser el primero de archiveIds',
        );
      }
    });

    test('parseArchiveFilesJson acepta Wii U .wua hasta 6 GB y respeta override', () {
      final wiiu = ArcadeCatalogService.consoleById('wiiu');
      final fourAndHalfGb = (4.5 * 1024 * 1024 * 1024).round();
      final overSixGb = (6.5 * 1024 * 1024 * 1024).round();
      final raw = jsonEncode({
        'result': [
          {
            'name': 'Super Mario 3D World [0005000010145C00][USA][v0].wua',
            'size': '$fourAndHalfGb',
          },
          {
            'name': 'Oversized Title [0005000010145C01][USA][v0].wua',
            'size': '$overSixGb',
          },
          {
            'name': '(Demo) A World Of Keflings [DEMO][000500021017B301][USA][v0].wua',
            'size': '156807385',
          },
        ],
      });

      final games = ArcadeCatalogService.parseArchiveFilesJson(
        raw,
        wiiu,
        archiveIdOverride: 'eshop_wua_archive_2',
      );
      expect(games.length, equals(1));
      expect(games.first.title, equals('Super Mario 3D World'));
      expect(games.first.archiveId, equals('eshop_wua_archive_2'));
      expect(games.first.sizeBytes, equals(fourAndHalfGb));
      expect(
        games.first.downloadUrl,
        startsWith('https://archive.org/download/eshop_wua_archive_2/'),
      );
    });

    test('parseArchiveFilesJson acepta PS2 .chd con archiveIdOverride por parte', () {
      final ps2 = ArcadeCatalogService.consoleById('ps2');
      final raw = jsonEncode({
        'result': [
          {
            'name': 'B-Boy (USA) (En,Fr,De,Es,It).chd',
            'size': '1231536787',
          },
        ],
      });

      final games = ArcadeCatalogService.parseArchiveFilesJson(
        raw,
        ps2,
        archiveIdOverride: 'ps2-redump-usa-chd-part-B',
      );
      expect(games.length, equals(1));
      expect(games.first.archiveId, equals('ps2-redump-usa-chd-part-B'));
      expect(games.first.region, equals('Español'));
    });

    test('mergeArchiveGames deduplica por id y title+fileName y ordena por título', () {
      final col1 = [
        const ArcadeGame(
          id: 'ps2_zelda_clone',
          title: 'Zelda Clone',
          consoleId: 'ps2',
          fileName: 'Zelda Clone (Europe).chd',
          archiveId: 'part-Z',
          sizeBytes: 100000,
          region: 'Europa',
          boxartUrl: '',
        ),
        const ArcadeGame(
          id: 'ps2_alpha',
          title: 'Alpha Game',
          consoleId: 'ps2',
          fileName: 'Alpha Game (USA).chd',
          archiveId: 'part-0',
          sizeBytes: 100000,
          region: 'USA',
          boxartUrl: '',
        ),
      ];
      final col2 = [
        // Mismo id con versión Español: debe reemplazar la europea
        const ArcadeGame(
          id: 'ps2_zelda_clone',
          title: 'Zelda Clone',
          consoleId: 'ps2',
          fileName: 'Zelda Clone (Spain).chd',
          archiveId: 'part-Z2',
          sizeBytes: 110000,
          region: 'Español',
          boxartUrl: '',
        ),
        // Diferente id pero mismo title+fileName: debe deduplicarse
        const ArcadeGame(
          id: 'ps2_alpha_dup',
          title: 'Alpha Game',
          consoleId: 'ps2',
          fileName: 'Alpha Game (USA).chd',
          archiveId: 'part-0_202607',
          sizeBytes: 100000,
          region: 'USA',
          boxartUrl: '',
        ),
        const ArcadeGame(
          id: 'ps2_beta',
          title: 'Beta Game',
          consoleId: 'ps2',
          fileName: 'Beta Game (USA).chd',
          archiveId: 'part-B',
          sizeBytes: 200000,
          region: 'USA',
          boxartUrl: '',
        ),
      ];

      final merged = ArcadeCatalogService.mergeArchiveGames([col1, col2]);
      expect(merged.map((g) => g.title).toList(), equals([
        'Alpha Game',
        'Beta Game',
        'Zelda Clone',
      ]));
      expect(merged.first.archiveId, equals('part-0'));
      expect(merged.last.region, equals('Español'));
      expect(merged.last.archiveId, equals('part-Z2'));
    });

    test('Cache v4 activo y loadConsoleCatalog ya no bloquea heavyConsoleIds', () {
      final src =
          File('lib/services/arcade_catalog_service.dart').readAsStringSync();
      expect(src, contains(r'${console.id}_v4_es.json'));
      expect(src, isNot(contains('_v3_es.json')));
      expect(
        src,
        isNot(contains('ArcadeDeviceKind.heavyConsoleIds.contains')),
      );
      expect(src, contains('Future.wait('));
      expect(src, contains('if (archiveIds.isEmpty)'));
    });
  });
}
