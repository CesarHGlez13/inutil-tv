import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_device_kind_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v3.3.124 · Expansión de catálogo Xbox, Xbox 360 y Switch + fuentes ocultas', () {
    test('Xbox, Xbox 360 y Switch exponen archiveIds públicos no vacíos y Xbox One sigue vacío', () {
      final xbox = ArcadeCatalogService.consoleById('xbox');
      expect(ArcadeCatalogService.xboxPublicArchiveIds.length, greaterThanOrEqualTo(10));
      expect(xbox.archiveIds, equals(ArcadeCatalogService.xboxPublicArchiveIds));
      expect(xbox.archiveIds.first, equals(xbox.archiveId));
      expect(xbox.effectiveArchiveIds, equals(xbox.archiveIds));

      final xbox360 = ArcadeCatalogService.consoleById('xbox360');
      expect(ArcadeCatalogService.xbox360PublicArchiveIds.length, greaterThanOrEqualTo(5));
      expect(xbox360.archiveIds, equals(ArcadeCatalogService.xbox360PublicArchiveIds));
      expect(xbox360.archiveIds.first, equals(xbox360.archiveId));
      expect(xbox360.effectiveArchiveIds, equals(xbox360.archiveIds));

      final sw = ArcadeCatalogService.consoleById('switch');
      expect(ArcadeCatalogService.switchPublicArchiveIds, isNotEmpty);
      expect(sw.archiveIds, equals(ArcadeCatalogService.switchPublicArchiveIds));
      expect(sw.archiveIds.first, equals(sw.archiveId));
      expect(sw.effectiveArchiveIds, equals(sw.archiveIds));

      final xboxOne = ArcadeCatalogService.consoleById('xbox_one');
      expect(xboxOne.archiveId, isEmpty);
      expect(xboxOne.archiveIds, isEmpty);
    });

    test('Switch heavyClassics contiene >=15 juegos verificados con downloadUrl real', () {
      final switchVerified = ArcadeCatalogService.heavyClassics
          .where((g) => g.consoleId == 'switch' && !g.isPendingRom)
          .toList();
      expect(switchVerified.length, greaterThanOrEqualTo(15));
      for (final g in switchVerified) {
        expect(g.archiveId, isNotEmpty);
        expect(g.downloadUrl, startsWith('https://archive.org/download/'));
        expect(g.sizeBytes, greaterThan(0));
      }
    });

    test('Xbox, Xbox 360 y Switch solo son visibles en teléfono Android (nunca en TV)', () {
      const tvLow = ArcadeDeviceKind(isTv: true, totalRamGb: 2.0);
      const tvHigh = ArcadeDeviceKind(isTv: true, totalRamGb: 8.0);
      const phone = ArcadeDeviceKind(isTv: false, totalRamGb: 8.0, supportsVulkan: true, apiLevel: 34);
      for (final id in ['xbox', 'xbox360', 'switch']) {
        expect(tvLow.isConsoleVisible(id), isFalse);
        expect(tvHigh.isConsoleVisible(id), isFalse);
        expect(phone.isConsoleVisible(id), isTrue);
      }
    });

    test('parseArchiveFilesJson acepta .xiso, .god, .xex, .nsp, .xci y .nsz con topes de tamaño', () {
      final xbox = ArcadeCatalogService.consoleById('xbox');
      final xbox360 = ArcadeCatalogService.consoleById('xbox360');
      final sw = ArcadeCatalogService.consoleById('switch');

      expect(ArcadeCatalogService.maxAllowedBytesForConsole('xbox'), equals(8 * 1024 * 1024 * 1024));
      expect(ArcadeCatalogService.maxAllowedBytesForConsole('xbox360'), equals(12 * 1024 * 1024 * 1024));
      expect(ArcadeCatalogService.maxAllowedBytesForConsole('switch'), equals(24 * 1024 * 1024 * 1024));

      final xboxGames = ArcadeCatalogService.parseArchiveFilesJson(
        jsonEncode({
          'result': [
            {'name': 'Halo 2 (USA).xiso', 'size': '${7 * 1024 * 1024 * 1024}'},
            {'name': 'Too Big (USA).iso', 'size': '${9 * 1024 * 1024 * 1024}'},
          ],
        }),
        xbox,
        archiveIdOverride: 'XBOX-parte1-Arquivista',
      );
      expect(xboxGames.length, equals(1));
      expect(xboxGames.first.title, equals('Halo 2'));

      final x360Games = ArcadeCatalogService.parseArchiveFilesJson(
        jsonEncode({
          'result': [
            {'name': 'Gears of War 2 (USA).god', 'size': '${11 * 1024 * 1024 * 1024}'},
            {'name': 'Too Big (USA).iso', 'size': '${13 * 1024 * 1024 * 1024}'},
          ],
        }),
        xbox360,
        archiveIdOverride: 'CentralArquivista-XBOX360-part1',
      );
      expect(x360Games.length, equals(1));
      expect(x360Games.first.title, equals('Gears of War 2'));

      final switchGames = ArcadeCatalogService.parseArchiveFilesJson(
        jsonEncode({
          'result': [
            {'name': 'Cuphead [0100A5C00D162000][v0].nsp', 'size': '${19 * 1024 * 1024 * 1024}'},
            {'name': 'Too Big [0100000000000000][v0].xci', 'size': '${25 * 1024 * 1024 * 1024}'},
          ],
        }),
        sw,
        archiveIdOverride: 'romset-backup-switch',
      );
      expect(switchGames.length, equals(1));
      expect(switchGames.first.title, equals('Cuphead'));
    });

    test('No se exponen etiquetas visibles archive.org ni Fuente en pantallas/modales de Arcade', () {
      const files = [
        'lib/screens/arcade_screen.dart',
        'lib/screens/arcade_console_mode_screen.dart',
        'lib/widgets/arcade_detail_modal.dart',
        'lib/widgets/arcade/arcade_console_showcase.dart',
        'lib/widgets/arcade_poster_card.dart',
      ];
      final forbidden = RegExp(r'archive\.org|\bfuente\b', caseSensitive: false);
      for (final path in files) {
        final content = File(path).readAsStringSync();
        expect(
          forbidden.hasMatch(content),
          isFalse,
          reason: '$path no debe contener texto visible archive.org o Fuente',
        );
      }

      final emuSrc = File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();
      expect(emuSrc, isNot(contains(r'${item.source}')));
    });
  });
}
