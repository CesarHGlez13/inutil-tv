import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/constants/app_info.dart';
import 'package:tubotv/services/inutil_update_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const repoBase =
      'https://github.com/CesarHGlez13/inutil-tv/releases/download/v3.3.131';

  InutilTvReleaseInfo makeFlavorRelease({
    Map<String, String>? downloads,
    Map<String, String>? checksums,
  }) {
    return InutilTvReleaseInfo(
      currentVersion: '3.3.130',
      latestVersion: '3.3.131',
      minSupportedVersion: '3.2.0',
      mandatory: false,
      apkDownloadUrl: '$repoBase/app-arm64-v8a-phone-release.apk',
      releaseNotes: const ['TV Light OTA + fix Arcade 7400 + QR'],
      publishedAt: DateTime.utc(2027, 1, 2, 19, 0, 0),
      androidDownloads: downloads ??
          const {
            'arm64_v8a': '$repoBase/app-arm64-v8a-phone-release.apk',
            'arm64_v8a_phone': '$repoBase/app-arm64-v8a-phone-release.apk',
            'arm64_v8a_tv': '$repoBase/app-arm64-v8a-tv-release.apk',
            'armeabi_v7a': '$repoBase/app-armeabi-v7a-tv-release.apk',
            'armeabi_v7a_tv': '$repoBase/app-armeabi-v7a-tv-release.apk',
          },
      checksums: checksums ??
          const {
            'app-arm64-v8a-phone-release.apk': 'aaa111',
            'app-arm64-v8a-tv-release.apk': 'bbb222',
            'app-armeabi-v7a-tv-release.apk': 'ccc333',
          },
    );
  }

  group('v3.3.131 · Migración OTA TV Light por flavor', () {
    test('pubspec.yaml y AppInfo.appVersion están sincronizados en 3.3.131+7401',
        () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('version: 3.3.131+7401'));
      expect(AppInfo.appVersion, '3.3.131');
    });

    test('TV Light armv7 elige clave armeabi_v7a_tv aunque exista armeabi_v7a',
        () {
      final release = makeFlavorRelease(
        downloads: const {
          'armeabi_v7a': '$repoBase/app-armeabi-v7a-release.apk',
          'armeabi_v7a_tv': '$repoBase/app-armeabi-v7a-tv-release.apk',
          'arm64_v8a': '$repoBase/app-arm64-v8a-phone-release.apk',
          'arm64_v8a_phone': '$repoBase/app-arm64-v8a-phone-release.apk',
        },
      );

      final url = release.apkUrlForSupportedAbis(
        const ['armeabi-v7a', 'armeabi'],
        isTvLight: true,
      );
      expect(url, '$repoBase/app-armeabi-v7a-tv-release.apk');
      expect(release.apkUrlForAbi('armeabi-v7a', isTvLight: true),
          '$repoBase/app-armeabi-v7a-tv-release.apk');
      expect(release.expectedSha256ForUrl(url), 'ccc333');
    });

    test('TV Light arm64 elige clave arm64_v8a_tv sin caer al APK phone', () {
      final release = makeFlavorRelease();

      final url = release.apkUrlForSupportedAbis(
        const ['arm64-v8a', 'armeabi-v7a'],
        isTvLight: true,
      );
      expect(url, '$repoBase/app-arm64-v8a-tv-release.apk');
      expect(release.apkUrlForAbi('arm64-v8a', isTvLight: true),
          '$repoBase/app-arm64-v8a-tv-release.apk');
      expect(release.expectedSha256ForUrl(url), 'bbb222');
    });

    test('Phone arm64 ignora claves *_tv y mantiene el APK phone', () {
      final release = makeFlavorRelease();

      final url = release.apkUrlForSupportedAbis(
        const ['arm64-v8a', 'armeabi-v7a'],
        isTvLight: false,
      );
      expect(url, '$repoBase/app-arm64-v8a-phone-release.apk');
      expect(release.apkUrlForSupportedAbis(const ['arm64-v8a', 'armeabi-v7a']),
          '$repoBase/app-arm64-v8a-phone-release.apk');
      expect(release.expectedSha256ForUrl(url), 'aaa111');
    });

    test('TV Light cae a clave ABI normal cuando no existe clave *_tv', () {
      final legacyRelease = makeFlavorRelease(
        downloads: const {
          'arm64_v8a': '$repoBase/app-arm64-v8a-release.apk',
          'armeabi_v7a': '$repoBase/app-armeabi-v7a-release.apk',
          'universal': '$repoBase/app-release.apk',
        },
      );

      expect(
        legacyRelease.apkUrlForSupportedAbis(
          const ['armeabi-v7a', 'armeabi'],
          isTvLight: true,
        ),
        '$repoBase/app-armeabi-v7a-release.apk',
      );
      expect(
        legacyRelease.apkUrlForSupportedAbis(
          const ['arm64-v8a', 'armeabi-v7a'],
          isTvLight: true,
        ),
        '$repoBase/app-arm64-v8a-release.apk',
      );
      expect(
        legacyRelease.apkUrlForSupportedAbis(
          const ['x86_64'],
          isTvLight: true,
        ),
        '$repoBase/app-release.apk',
      );
    });

    test(
        'TV Light arm64 sin arm64_v8a_tv conserva ABI arm64_v8a y no baja a armeabi_v7a_tv',
        () {
      final release = makeFlavorRelease(
        downloads: const {
          'arm64_v8a': '$repoBase/app-arm64-v8a-phone-release.apk',
          'armeabi_v7a_tv': '$repoBase/app-armeabi-v7a-tv-release.apk',
        },
      );

      expect(
        release.apkUrlForSupportedAbis(
          const ['arm64-v8a', 'armeabi-v7a'],
          isTvLight: true,
        ),
        '$repoBase/app-arm64-v8a-phone-release.apk',
      );
    });

    test('fromJson conserva claves flavor y ABI al decodificar release.json',
        () {
      final parsed = InutilTvReleaseInfo.fromJson(
        const {
          'schemaVersion': 1,
          'latestVersion': '3.3.131',
          'minSupportedVersion': '3.2.0',
          'mandatory': false,
          'publishedAt': '2027-01-02T19:00:00+00:00',
          'apkDownloadUrl': '$repoBase/app-arm64-v8a-phone-release.apk',
          'androidDownloads': {
            'arm64_v8a': '$repoBase/app-arm64-v8a-phone-release.apk',
            'arm64_v8a_phone': '$repoBase/app-arm64-v8a-phone-release.apk',
            'arm64_v8a_tv': '$repoBase/app-arm64-v8a-tv-release.apk',
            'armeabi_v7a': '$repoBase/app-armeabi-v7a-tv-release.apk',
            'armeabi_v7a_tv': '$repoBase/app-armeabi-v7a-tv-release.apk',
          },
          'checksums': {
            'app-armeabi-v7a-tv-release.apk': 'ccc333',
          },
        },
        currentVersionOverride: '3.3.130',
      );

      expect(parsed.androidDownloads['armeabi_v7a_tv'],
          '$repoBase/app-armeabi-v7a-tv-release.apk');
      expect(parsed.androidDownloads['arm64_v8a_tv'],
          '$repoBase/app-arm64-v8a-tv-release.apk');
      expect(parsed.androidDownloads['arm64_v8a_phone'],
          '$repoBase/app-arm64-v8a-phone-release.apk');
      expect(parsed.apkUrlForSupportedAbis(const ['armeabi-v7a'], isTvLight: true),
          '$repoBase/app-armeabi-v7a-tv-release.apk');
      expect(parsed.apkUrlForSupportedAbis(const ['arm64-v8a'], isTvLight: false),
          '$repoBase/app-arm64-v8a-phone-release.apk');
    });

    test('publish_release.sh --dry-run genera claves flavor y alias ABI seguros',
        () {
      final tmp = Directory.systemTemp.createTempSync('inutix_ota_dry_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      // Escenario 1: solo APKs por flavor (flujo v3.3.131+)
      File('${tmp.path}/app-arm64-v8a-phone-release.apk')
          .writeAsBytesSync(const [1, 2, 3]);
      File('${tmp.path}/app-armeabi-v7a-tv-release.apk')
          .writeAsBytesSync(const [4, 5, 6]);
      File('${tmp.path}/app-arm64-v8a-tv-release.apk')
          .writeAsBytesSync(const [7, 8, 9]);

      final resFlavor = Process.runSync(
        'bash',
        ['tool/publish_release.sh', '3.3.131', '--dry-run'],
        environment: {...Platform.environment, 'APK_DIR': tmp.path},
      );
      expect(resFlavor.exitCode, 0, reason: '${resFlavor.stderr}');
      final jsonStart1 = resFlavor.stdout.toString().indexOf('{');
      final jsonEnd1 = resFlavor.stdout.toString().lastIndexOf('}') + 1;
      final manifest1 = jsonDecode(
        resFlavor.stdout.toString().substring(jsonStart1, jsonEnd1),
      ) as Map<String, dynamic>;
      final dl1 = manifest1['androidDownloads'] as Map<String, dynamic>;

      expect(dl1['arm64_v8a_phone'], endsWith('/app-arm64-v8a-phone-release.apk'));
      expect(dl1['arm64_v8a'], endsWith('/app-arm64-v8a-phone-release.apk'));
      expect(dl1['arm64_v8a_tv'], endsWith('/app-arm64-v8a-tv-release.apk'));
      expect(dl1['armeabi_v7a_tv'], endsWith('/app-armeabi-v7a-tv-release.apk'));
      expect(dl1['armeabi_v7a'], endsWith('/app-armeabi-v7a-tv-release.apk'));
      expect(manifest1['apkDownloadUrl'],
          endsWith('/app-arm64-v8a-phone-release.apk'));

      // Escenario 2: solo APKs legacy sin flavor
      final tmpLegacy = Directory.systemTemp.createTempSync('inutix_ota_legacy_');
      addTearDown(() => tmpLegacy.deleteSync(recursive: true));
      File('${tmpLegacy.path}/app-arm64-v8a-release.apk')
          .writeAsBytesSync(const [1, 2]);
      File('${tmpLegacy.path}/app-armeabi-v7a-release.apk')
          .writeAsBytesSync(const [3, 4]);

      final resLegacy = Process.runSync(
        'bash',
        ['tool/publish_release.sh', '3.3.130', '--dry-run'],
        environment: {...Platform.environment, 'APK_DIR': tmpLegacy.path},
      );
      expect(resLegacy.exitCode, 0, reason: '${resLegacy.stderr}');
      final jsonStart2 = resLegacy.stdout.toString().indexOf('{');
      final jsonEnd2 = resLegacy.stdout.toString().lastIndexOf('}') + 1;
      final manifest2 = jsonDecode(
        resLegacy.stdout.toString().substring(jsonStart2, jsonEnd2),
      ) as Map<String, dynamic>;
      final dl2 = manifest2['androidDownloads'] as Map<String, dynamic>;

      expect(dl2['arm64_v8a'], endsWith('/app-arm64-v8a-release.apk'));
      expect(dl2['armeabi_v7a'], endsWith('/app-armeabi-v7a-release.apk'));
      expect(dl2.containsKey('arm64_v8a_tv'), isFalse);
      expect(dl2.containsKey('armeabi_v7a_tv'), isFalse);
    });
  });
}
