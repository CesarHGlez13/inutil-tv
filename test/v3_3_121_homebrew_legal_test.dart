import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/screens/arcade_homebrew_screen.dart';
import 'package:tubotv/services/arcade_homebrew_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ArcadeHomebrewService.instance.resetForTest();
  });

  group('v3.3.121 · Homebrew Legal (sección aparte)', () {
    test('todos los items tienen sourceUrl HTTP(S) válido y NO usan archive.org', () {
      final svc = ArcadeHomebrewService.instance;
      expect(svc.items, isNotEmpty);
      for (final item in svc.items) {
        final uri = Uri.tryParse(item.sourceUrl);
        expect(item.sourceUrl, isNotEmpty, reason: item.id);
        expect(uri, isNotNull, reason: item.id);
        expect(
          uri!.scheme == 'https' || uri.scheme == 'http',
          isTrue,
          reason: '${item.id}: ${item.sourceUrl}',
        );
        expect(
          item.sourceUrl.toLowerCase().contains('archive.org'),
          isFalse,
          reason: '${item.id} no debe usar archive.org',
        );
        expect(
          item.archiveId.toLowerCase().contains('archive.org'),
          isFalse,
          reason: '${item.id} archiveId no debe contener archive.org',
        );
        expect(item.downloadUrl, equals(item.sourceUrl));
      }
    });

    test('sizeBytes > 0 en todos y los tamaños de GitHub son exactos', () {
      final svc = ArcadeHomebrewService.instance;
      for (final item in svc.items) {
        expect(item.sizeBytes, greaterThan(0), reason: item.id);
      }

      final byId = {for (final g in svc.items) g.id: g};
      expect(byId['hb_gh_xodi']?.sizeBytes, equals(30656286));
      expect(byId['hb_gh_xbox360_badupdate']?.sizeBytes, equals(27996626));
      expect(byId['hb_gh_wiiu_hbappstore']?.sizeBytes, equals(10128199));
      expect(byId['hb_gh_switch_hbappstore']?.sizeBytes, equals(11104808));
      expect(byId['hb_gh_freedoom']?.sizeBytes, equals(24143781));
    });

    test('cubre wii, wiiu, switch, ps2, xbox y xbox360 con badge Homebrew legal', () {
      final svc = ArcadeHomebrewService.instance;
      final counts = svc.countsByConsole;

      for (final c in ['wii', 'wiiu', 'switch', 'ps2', 'xbox', 'xbox360']) {
        expect(counts[c] ?? 0, greaterThan(0), reason: 'Falta consola $c');
      }
      for (final item in svc.items) {
        expect(item.badge, equals('Homebrew legal'), reason: item.id);
        expect(svc.isLegalHomebrew(item), isTrue, reason: item.id);
      }
      final sum = counts.values.fold<int>(0, (acc, v) => acc + v);
      expect(sum, equals(svc.totalCount));
      expect(svc.totalCount, greaterThanOrEqualTo(14));
    });

    test('rutas directas de Libretro verificadas HTTP 200 (0 pendientes)', () {
      final svc = ArcadeHomebrewService.instance;
      final pending = svc.items.where(svc.needsDirectPathVerification).toList();
      expect(pending, isEmpty);
      const expected = <String, int>{
        'https://buildbot.libretro.com/stable/1.22.2/playstation/ps2/RetroArch_elf.7z':
            59050290,
        'https://buildbot.libretro.com/stable/1.22.2/nintendo/wii/RetroArch.7z':
            68443486,
        'https://buildbot.libretro.com/stable/1.22.2/nintendo/wiiu/RetroArch_rpx.7z':
            740679215,
        'https://buildbot.libretro.com/stable/1.22.2/nintendo/switch/libnx/RetroArch.7z':
            308863490,
      };
      for (final entry in expected.entries) {
        final item = svc.items.firstWhere((g) => g.sourceUrl == entry.key);
        expect(item.sizeBytes, equals(entry.value), reason: entry.key);
        expect(item.fileName, isNotEmpty, reason: entry.key);
        expect(svc.needsDirectPathVerification(item), isFalse, reason: entry.key);
      }
    });

    testWidgets('ArcadeHomebrewScreen renderiza sin overflow en 360x640', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          home: ArcadeHomebrewScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Homebrew Legal'), findsOneWidget);
      expect(find.text('100% legal · sin login'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
