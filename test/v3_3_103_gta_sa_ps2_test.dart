import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/arcade_boxart_index.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/services/arcade_ps2_mods_service.dart';

Uint8List _buildStoredZip(String entryName, List<int> content) {
  final nameBytes = utf8.encode(entryName);
  final out = BytesBuilder();
  final header = ByteData(30);
  header.setUint32(0, 0x04034b50, Endian.little);
  header.setUint16(4, 20, Endian.little);
  header.setUint16(6, 0, Endian.little);
  header.setUint16(8, 0, Endian.little); // STORED
  header.setUint32(18, content.length, Endian.little);
  header.setUint32(22, content.length, Endian.little);
  header.setUint16(26, nameBytes.length, Endian.little);
  header.setUint16(28, 0, Endian.little);
  out.add(header.buffer.asUint8List());
  out.add(nameBytes);
  out.add(content);
  return out.takeBytes();
}

class _FakeAssetBundle extends CachingAssetBundle {
  final Map<String, Uint8List> assets;
  final bool shouldThrow;
  int loadCalls = 0;

  _FakeAssetBundle(this.assets, {this.shouldThrow = false});

  @override
  Future<ByteData> load(String key) async {
    loadCalls++;
    if (shouldThrow) {
      throw FlutterError('Asset load failed: $key');
    }
    final bytes = assets[key];
    if (bytes == null) {
      throw FlutterError('Missing asset: $key');
    }
    return ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.length);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PS2 (PCSX2-Libretro) + GTA San Andreas + Mods', () {
    final engineCpp =
        File('android/app/src/main/cpp/inutix_retro_engine.cpp').readAsStringSync();
    final glCpp =
        File('android/app/src/main/cpp/inutix_gl_renderer.cpp').readAsStringSync();
    final pluginKt =
        File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixRetroPlugin.kt')
            .readAsStringSync();
    final manifestJson = jsonDecode(
      File('assets/mods/gta_sa/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;

    test('Consola ps2 y mapeo de core libretro_pcsx2.so en Dart y Kotlin', () {
      expect(ArcadeNativeRetroService.nativeConsoleIds, contains('ps2'));
      expect(
        ArcadeNativeRetroService.consoleCoreFiles['ps2'],
        'libretro_pcsx2.so',
      );
      expect(pluginKt, contains('"ps2" to "libretro_pcsx2.so"'));
      expect(pluginKt, contains('"ps2" -> when (perfMode)'));
      expect(pluginKt, contains('getDeviceTier'));
      expect(pluginKt, contains('setPerfTier'));
      expect(pluginKt, contains('setPs2Mods'));
      expect(pluginKt, contains('pcsx2'));
      expect(pluginKt, contains('ps2_bios_missing'));

      final ps2 = ArcadeCatalogService.consoleById('ps2');
      expect(ps2.id, 'ps2');
      expect(ps2.fullName, 'PlayStation 2');
      expect(ps2.extensions, contains('.chd'));
      expect(ArcadeCatalogService.consoleCoreName('ps2'), contains('PCSX2'));
    });

    test(
      'ArcadeBoxartIndex carga repos ps2/psp y resuelve GTA SA y GTA LCS exactos',
      () async {
        final idx = ArcadeBoxartIndex.instance;
        await idx.ensureLoaded();
        expect(idx.isLoaded, isTrue);

        final ps2Exact = idx.resolveExactName(
          'ps2',
          fileName: 'Grand Theft Auto - San Andreas (USA, Canada) (v3.00)',
        );
        expect(ps2Exact, isNotNull);
        expect(ps2Exact, isNotEmpty);
        expect(ps2Exact, 'Grand Theft Auto - San Andreas (USA, Canada) (v3.00)');

        final pspExact = idx.resolveExactName(
          'psp',
          fileName:
              'Grand Theft Auto - Liberty City Stories (USA) (En,Fr,De,Es,It) (v3.00)',
        );
        expect(pspExact, isNotNull);
        expect(pspExact, isNotEmpty);
        expect(
          pspExact,
          'Grand Theft Auto - Liberty City Stories (USA) (En,Fr,De,Es,It) (v3.00)',
        );

        final gta = ArcadeCatalogService.featuredClassics
            .firstWhere((g) => g.id == 'ps2_gta_sa');
        expect(
          gta.boxartUrl,
          ArcadeCatalogService.buildLibretroBoxartUrl(
            'Sony_-_PlayStation_2',
            'Grand Theft Auto - San Andreas (USA, Canada) (v3.00)',
          ),
        );
        final catalogSrc =
            File('lib/services/arcade_catalog_service.dart').readAsStringSync();
        final gtaStart = catalogSrc.indexOf("id: 'ps2_gta_sa'");
        expect(gtaStart, greaterThanOrEqualTo(0));
        final gtaEnd = catalogSrc.indexOf('\n      ),', gtaStart);
        expect(gtaEnd, greaterThan(gtaStart));
        expect(
          catalogSrc.substring(gtaStart, gtaEnd),
          contains(
            "boxartOverrideName: 'Grand Theft Auto - San Andreas (USA, Canada) (v3.00)'",
          ),
        );
      },
    );

    test('GTA San Andreas figura como regalo de Año Nuevo destacado en formato CHD', () {
      final gta = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.id == 'ps2_gta_sa');
      expect(gta.consoleId, 'ps2');
      expect(gta.title, 'Grand Theft Auto: San Andreas');
      expect(gta.year, '2004');
      expect(gta.genre, 'Acción / Mundo Abierto');
      expect(gta.rating, closeTo(4.8, 0.001));
      expect(gta.isFeatured, isTrue);
      expect(gta.isNewYearGift, isTrue);
      expect(gta.badge, 'REGALO AÑO NUEVO');
      expect(gta.fileName.toLowerCase(), endsWith('.chd'));
      expect(gta.downloadUrl, startsWith('https://archive.org/download/'));

      final roundtrip = ArcadeGame.fromJson(gta.toJson());
      expect(roundtrip.isNewYearGift, isTrue);
      expect(roundtrip.badge, 'REGALO AÑO NUEVO');
      expect(roundtrip.rating, closeTo(4.8, 0.001));
    });

    test('Tiers de rendimiento PS2 y gobernador dinámico de FPS funcionan correctamente', () {
      const cfg = ArcadeNativeRetroService.ps2PerfTierConfig;
      expect(cfg['ultra_low']?['pcsx2_renderer'], 'software');
      expect(cfg['performance']?['pcsx2_renderer'], 'software');
      expect(cfg['auto']?['pcsx2_renderer'], 'software');
      expect(cfg['quality']?['pcsx2_renderer'], 'software');
      expect(cfg['ultra_low']?['pcsx2_upscale_multiplier'], '1');
      expect(cfg['ultra_low']?['pcsx2_ee_cycle_rate'], '-2');
      expect(cfg['ultra_low']?['pcsx2_hw_download_mode'], 'disabled');
      expect(cfg['performance']?['pcsx2_upscale_multiplier'], '1');
      expect(cfg['performance']?['pcsx2_cpu_recompiler'], 'enabled');
      expect(cfg['performance']?['pcsx2_mtvu'], 'enabled');
      expect(cfg['performance']?['pcsx2_texture_filtering'], 'nearest');
      expect(cfg['performance']?['pcsx2_deinterlace_mode'], '1');
      expect(cfg['auto']?['pcsx2_upscale_multiplier'], '1');
      expect(cfg['auto']?['pcsx2_texture_filtering'], 'bilinear_ps2');
      expect(cfg['auto']?['pcsx2_blending_accuracy'], 'basic');
      expect(cfg['quality']?['pcsx2_upscale_multiplier'], '2');
      expect(cfg['quality']?['pcsx2_hw_download_mode'], 'accurate');
      expect(cfg['quality']?['pcsx2_texture_filtering'], 'bilinear_forced');
      expect(cfg['quality']?['pcsx2_deinterlace_mode'], '0');

      final gov = ArcadeFpsGovernor(initialTier: 'quality');
      expect(gov.recordSample(24), isNull); // 1a muestra baja
      expect(gov.recordSample(25), 'auto'); // 2a muestra -> baja
      expect(gov.recordSample(22), isNull);
      expect(gov.recordSample(20), 'performance');
      expect(gov.recordSample(19), isNull);
      expect(gov.recordSample(18), 'ultra_low');

      for (var i = 0; i < 4; i++) {
        expect(gov.recordSample(60), isNull);
      }
      expect(gov.recordSample(60), 'performance');

      // Batería baja o throttling térmico fuerza performance.
      final lowBat = ArcadeDeviceTier.fromMap(const {
        'tier': 'high',
        'totalRamMb': 12288,
        'cpuCores': 8,
        'batteryPct': 15,
        'thermalStatus': 0,
        'recommendedPerfMode': 'quality',
      });
      expect(lowBat.shouldForcePerformance, isTrue);
      expect(lowBat.recommendedPerfMode, 'performance');
    });

    test('ArcadePs2ModsService persiste toggles, expone flag widescreen y copia archivos reales', () async {
      SharedPreferences.setMockInitialValues({});
      final mods = ArcadePs2ModsService.instance;
      mods.resetForTest();

      expect(mods.widescreenEnabled, isTrue);
      expect(mods.noLoadingScreensEnabled, isTrue);
      expect(mods.spanishEnabled, isTrue);
      expect(mods.hdTexturesEnabled, isFalse);

      await mods.setModEnabled('hd_textures', true);
      await mods.setModEnabled('realistic_handling', true);
      await mods.setModEnabled('draw_distance', true);
      await mods.setModEnabled('widescreen_16x9', false);

      final sp = await SharedPreferences.getInstance();
      final saved = jsonDecode(sp.getString(ArcadePs2ModsService.prefsKey)!)
          as Map<String, dynamic>;
      expect(saved['hd_textures'], isTrue);
      expect(saved['realistic_handling'], isTrue);
      expect(saved['widescreen_16x9'], isFalse);

      final opts = mods.coreOptionsForMods();
      expect(opts['pcsx2_renderer'], 'software');
      expect(opts['pcsx2_widescreen_patches'], 'disabled');
      expect(opts['pcsx2_aspect_ratio'], '4:3');

      final tmp = await Directory.systemTemp.createTemp('inutix_ps2_mods_');
      try {
        final srcDir = Directory('${tmp.path}/src');
        final romDir = Directory('${tmp.path}/rom');
        final sysDir = Directory('${tmp.path}/sys');
        await srcDir.create(recursive: true);
        await romDir.create(recursive: true);
        await sysDir.create(recursive: true);

        final handlingSrc = File('${srcDir.path}/realistic_handling/data/handling.cfg');
        await handlingSrc.parent.create(recursive: true);
        await handlingSrc.writeAsString('; handling mod test\n');

        final result = await mods.applyModsToRomDir(
          romDir: romDir,
          systemDir: sysDir,
          sourceModsDir: srcDir,
        );
        final handlingDst = File('${romDir.path}/gta_sa_mods/data/handling.cfg');
        expect(handlingDst.existsSync(), isTrue);
        expect(File(result.iniPath).readAsStringSync(), contains('draw_distance=1.75'));
        expect(result.appliedFiles, contains(handlingDst.path));

        // ZIP extraction + bloqueo Zip-Slip
        final zipDir = Directory('${tmp.path}/zip');
        final safeZip = _buildStoredZip('data/test.cfg', utf8.encode('ok=1'));
        final extracted = ArcadePs2ModsService.extractZipBytes(safeZip, zipDir);
        expect(extracted.length, 1);
        expect(File(extracted.first).readAsStringSync(), 'ok=1');

        final evilZip = _buildStoredZip('../escape.txt', utf8.encode('bad'));
        expect(ArcadePs2ModsService.extractZipBytes(evilZip, zipDir), isEmpty);
      } finally {
        await tmp.delete(recursive: true);
      }

      expect(manifestJson['serial'], 'SLUS-20946');
      expect((manifestJson['mods'] as List).length, 7);
    });

    test('Motor C++ declara claves pcsx2_*, setpriority, HW_RENDER y rendererName', () {
      expect(engineCpp, contains('pcsx2_cpu_recompiler'));
      expect(engineCpp, contains('pcsx2_rec_ee'));
      expect(engineCpp, contains('pcsx2_rec_iop'));
      expect(engineCpp, contains('pcsx2_rec_vu0'));
      expect(engineCpp, contains('pcsx2_rec_vu1'));
      expect(engineCpp, contains('pcsx2_mtvu'));
      expect(engineCpp, contains('pcsx2_instant_vu1'));
      expect(engineCpp, contains('pcsx2_upscale_multiplier'));
      expect(engineCpp, contains('pcsx2_ee_cycle_rate'));
      expect(engineCpp, contains('pcsx2_ee_cycle_skip'));
      expect(engineCpp, contains('pcsx2_frame_limiter'));
      expect(engineCpp, contains('pcsx2_frame_handover'));
      expect(engineCpp, contains('pcsx2_skip_duplicate_frames'));
      expect(engineCpp, contains('pcsx2_hw_download_mode'));
      expect(engineCpp, contains('pcsx2_blending_accuracy'));
      expect(engineCpp, contains('pcsx2_texture_filtering'));
      expect(engineCpp, contains('pcsx2_trilinear_filtering'));
      expect(engineCpp, contains('pcsx2_anisotropic_filtering'));
      expect(engineCpp, contains('pcsx2_mipmapping'));
      expect(engineCpp, contains('pcsx2_deinterlace_mode'));
      expect(engineCpp, contains('pcsx2_audio_buffer_ms'));
      expect(engineCpp, contains('pcsx2_widescreen_patches'));
      expect(engineCpp, contains('pcsx2_texture_replacements'));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_cpu_core"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_fastboot"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_system_language"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_enable_widescreen_patches"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_speedhacks_presets"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_ee_sync_mode"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_frameskip"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_vsync"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_deinterlace"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_spu_reverb"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_spu_interpolation"]')));
      expect(engineCpp, isNot(contains('gEngine.coreVars["pcsx2_texture_scaling"]')));
      expect(engineCpp, contains('setpriority(PRIO_PROCESS, 0, -10)'));
      expect(engineCpp, contains('RETRO_ENVIRONMENT_SET_HW_RENDER'));
      expect(engineCpp, contains('nativeSetPerfTier'));
      expect(engineCpp, contains('nativeSetPs2Mods'));
      expect(engineCpp, contains('nativeGetGlRenderer'));
      expect(engineCpp, contains('coreVarsDirty.exchange'));
      expect(engineCpp, contains('gEngine.coreVars["pcsx2_renderer"] = "software"'));
      expect(
        RegExp(r'\bapplyPs2CoreOptions\(').allMatches(engineCpp).length,
        greaterThanOrEqualTo(4), // 1 definición + 3 invocaciones reales
      );
      expect(glCpp, contains('rendererName_'));
    });

    test('ensurePs2BiosIfNeeded valida ausencia y copia scph*.bin/GameIndex.yaml', () async {
      final gta = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.id == 'ps2_gta_sa');
      final tmp = await Directory.systemTemp.createTemp('inutix_ps2_bios_');
      try {
        final romDir = Directory('${tmp.path}/rom');
        final sysDir = Directory('${tmp.path}/sys');
        await romDir.create(recursive: true);
        await sysDir.create(recursive: true);

        expect(
          await ArcadeCatalogService.instance.ensurePs2BiosIfNeeded(
            gta,
            romDir: romDir,
            systemDir: sysDir,
          ),
          isFalse,
        );

        final srcBios = File('${romDir.path}/SCPH-70012.bin');
        await srcBios.writeAsBytes(List<int>.filled(2048, 0x5A));
        final srcIndex = File('${romDir.path}/GameIndex.yaml');
        await srcIndex.writeAsString('SLUS-20946:\n  name: GTA SA\n');

        expect(
          await ArcadeCatalogService.instance.ensurePs2BiosIfNeeded(
            gta,
            romDir: romDir,
            systemDir: sysDir,
          ),
          isTrue,
        );
        expect(
          File('${sysDir.path}/pcsx2/bios/SCPH-70012.bin').existsSync(),
          isTrue,
        );
        expect(
          File('${sysDir.path}/pcsx2/resources/GameIndex.yaml').existsSync(),
          isTrue,
        );
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('ensurePs2BiosIfNeeded con filePath valida y copia scph*.bin', () async {
      final gta = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.id == 'ps2_gta_sa');
      final tmp = await Directory.systemTemp.createTemp('inutix_ps2_bios_pick_');
      try {
        final romDir = Directory('${tmp.path}/rom');
        final sysDir = Directory('${tmp.path}/sys');
        final pickedDir = Directory('${tmp.path}/picked');
        await romDir.create(recursive: true);
        await sysDir.create(recursive: true);
        await pickedDir.create(recursive: true);

        // Archivo con nombre inválido: debe rechazarse sin copiarse.
        final wrongName = File('${pickedDir.path}/random.bin');
        await wrongName.writeAsBytes(List<int>.filled(4096, 0x11));
        expect(
          await ArcadeCatalogService.instance.ensurePs2BiosIfNeeded(
            gta,
            romDir: romDir,
            systemDir: sysDir,
            filePath: wrongName.path,
          ),
          isFalse,
        );
        expect(
          File('${sysDir.path}/pcsx2/bios/random.bin').existsSync(),
          isFalse,
        );

        // Archivo scph*.bin demasiado pequeño (<= 1 KB): debe rechazarse.
        final tinyBios = File('${pickedDir.path}/scph10000.bin');
        await tinyBios.writeAsBytes(List<int>.filled(512, 0x22));
        expect(
          await ArcadeCatalogService.instance.ensurePs2BiosIfNeeded(
            gta,
            romDir: romDir,
            systemDir: sysDir,
            filePath: tinyBios.path,
          ),
          isFalse,
        );
        expect(
          File('${sysDir.path}/pcsx2/bios/scph10000.bin').existsSync(),
          isFalse,
        );

        // Archivo scph*.bin válido (> 1 KB): debe validarse y copiarse a pcsx2/bios/.
        final validBios = File('${pickedDir.path}/scph-39001.bin');
        final payload = List<int>.filled(4096, 0x5A);
        await validBios.writeAsBytes(payload);
        expect(
          await ArcadeCatalogService.instance.ensurePs2BiosIfNeeded(
            gta,
            romDir: romDir,
            systemDir: sysDir,
            filePath: validBios.path,
          ),
          isTrue,
        );
        final copied = File('${sysDir.path}/pcsx2/bios/scph-39001.bin');
        expect(copied.existsSync(), isTrue);
        expect(copied.lengthSync(), payload.length);
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('arcade_emulator_screen envía setPs2Mods antes de startSession', () {
      final screenDart =
          File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();
      final bootIdx = screenDart.indexOf('Future<void> _bootEmulator()');
      final bootSlice = screenDart.substring(bootIdx, bootIdx + 3500);
      final modsIdx = bootSlice.indexOf('_nativeRetro.setPs2Mods(');
      final startIdx = bootSlice.indexOf('_nativeRetro.startSession(');
      expect(modsIdx, greaterThan(0));
      expect(startIdx, greaterThan(modsIdx));
    });

    test('BIOS PS2 incluida en pubspec.yaml y ensureBundledPs2BiosIfNeeded', () async {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('assets/bios/scph30001r.bin'));

      final biosAsset = File('assets/bios/scph30001r.bin');
      expect(biosAsset.existsSync(), isTrue);
      final biosBytes = await biosAsset.readAsBytes();
      expect(biosBytes.length, 4194304);
      expect(biosBytes.sublist(0, 4), [0x00, 0x78, 0x1a, 0x40]);
      expect(
        md5.convert(biosBytes).toString(),
        'b107b5710042abe887c0f6175f6e94bb',
      );

      final gta = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.id == 'ps2_gta_sa');
      final tmp = await Directory.systemTemp.createTemp('inutix_ps2_bundled_');
      try {
        final sysDir = Directory('${tmp.path}/sys');
        await sysDir.create(recursive: true);

        // Si el asset falla, devuelve false para habilitar fallback manual.
        final failingBundle = _FakeAssetBundle({}, shouldThrow: true);
        expect(
          await ArcadeCatalogService.instance.ensureBundledPs2BiosIfNeeded(
            gta,
            systemDir: sysDir,
            bundle: failingBundle,
          ),
          isFalse,
        );
        expect(failingBundle.loadCalls, 1);

        // Si existe una scph30001r.bin inválida (<=1 KB), la reemplaza.
        final targetBios =
            File('${sysDir.path}/pcsx2/bios/scph30001r.bin');
        await targetBios.parent.create(recursive: true);
        await targetBios.writeAsBytes(List<int>.filled(512, 0x00));
        final fakePayload = Uint8List.fromList(List<int>.filled(2048, 0x3C));
        final okBundle = _FakeAssetBundle({
          ArcadeCatalogService.bundledPs2BiosAsset: fakePayload,
        });
        expect(
          await ArcadeCatalogService.instance.ensureBundledPs2BiosIfNeeded(
            gta,
            systemDir: sysDir,
            bundle: okBundle,
          ),
          isTrue,
        );
        expect(okBundle.loadCalls, 1);
        expect(targetBios.existsSync(), isTrue);
        expect(targetBios.lengthSync(), 2048);
        expect(await targetBios.readAsBytes(), fakePayload);

        // No sobrescribe una BIOS válida instalada previamente por el usuario.
        final userSysDir = Directory('${tmp.path}/sys_user');
        final userBios = File('${userSysDir.path}/pcsx2/bios/SCPH-70012.bin');
        await userBios.parent.create(recursive: true);
        final userPayload = List<int>.filled(4096, 0x7E);
        await userBios.writeAsBytes(userPayload);
        final untouchedBundle = _FakeAssetBundle({
          ArcadeCatalogService.bundledPs2BiosAsset: fakePayload,
        });
        expect(
          await ArcadeCatalogService.instance.ensureBundledPs2BiosIfNeeded(
            gta,
            systemDir: userSysDir,
            bundle: untouchedBundle,
          ),
          isTrue,
        );
        expect(untouchedBundle.loadCalls, 0);
        expect(await userBios.readAsBytes(), userPayload);
        expect(
          File('${userSysDir.path}/pcsx2/bios/scph30001r.bin').existsSync(),
          isFalse,
        );
      } finally {
        await tmp.delete(recursive: true);
      }

      final screenDart =
          File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();
      final bootIdx = screenDart.indexOf('Future<void> _bootEmulator()');
      final bootSlice = screenDart.substring(bootIdx, bootIdx + 3500);
      final bundledIdx = bootSlice.indexOf('ensureBundledPs2BiosIfNeeded(');
      final pickerIdx = bootSlice.indexOf('_promptPs2BiosPicker()');
      final startIdx = bootSlice.indexOf('_nativeRetro.startSession(');
      expect(bundledIdx, greaterThan(0));
      expect(pickerIdx, greaterThan(bundledIdx));
      expect(startIdx, greaterThan(pickerIdx));
    });
  });
}
