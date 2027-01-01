import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/arcade_boxart_index.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/services/arcade_ps2_mods_service.dart';
import 'package:tubotv/widgets/arcade_touch_gamepad.dart';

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
      expect(cfg['ultra_low']?['pcsx2_ee_cycle_skip'], '2');
      expect(cfg['ultra_low']?['pcsx2_hw_download_mode'], 'disabled');
      expect(cfg['ultra_low']?['pcsx2_audio_buffer_ms'], '200');
      expect(cfg['performance']?['pcsx2_upscale_multiplier'], '1');
      expect(cfg['performance']?['pcsx2_cpu_recompiler'], 'enabled');
      expect(cfg['performance']?['pcsx2_mtvu'], 'enabled');
      expect(cfg['performance']?['pcsx2_ee_cycle_skip'], '2');
      expect(cfg['performance']?['pcsx2_hw_download_mode'], 'disabled');
      expect(cfg['performance']?['pcsx2_mipmapping'], 'disabled');
      expect(cfg['performance']?['pcsx2_texture_filtering'], 'nearest');
      expect(cfg['performance']?['pcsx2_deinterlace_mode'], '1');
      expect(cfg['performance']?['pcsx2_audio_buffer_ms'], '150');
      expect(cfg['auto']?['pcsx2_upscale_multiplier'], '1');
      expect(cfg['auto']?['pcsx2_ee_cycle_rate'], '-1');
      expect(cfg['auto']?['pcsx2_ee_cycle_skip'], '1');
      expect(cfg['auto']?['pcsx2_frame_handover'], 'previous');
      expect(cfg['auto']?['pcsx2_texture_filtering'], 'bilinear_ps2');
      expect(cfg['auto']?['pcsx2_blending_accuracy'], 'basic');
      expect(cfg['auto']?['pcsx2_trilinear_filtering'], 'off');
      expect(cfg['auto']?['pcsx2_anisotropic_filtering'], '0');
      expect(cfg['quality']?['pcsx2_upscale_multiplier'], '1');
      expect(cfg['quality']?['pcsx2_ee_cycle_rate'], '0');
      expect(cfg['quality']?['pcsx2_ee_cycle_skip'], '0');
      expect(cfg['quality']?['pcsx2_frame_handover'], 'previous');
      expect(cfg['quality']?['pcsx2_skip_duplicate_frames'], 'enabled');
      expect(cfg['quality']?['pcsx2_hw_download_mode'], 'unsynchronized');
      expect(cfg['quality']?['pcsx2_blending_accuracy'], 'basic');
      expect(cfg['quality']?['pcsx2_texture_filtering'], 'bilinear_forced');
      expect(cfg['quality']?['pcsx2_trilinear_filtering'], 'ps2');
      expect(cfg['quality']?['pcsx2_anisotropic_filtering'], '2');
      expect(cfg['quality']?['pcsx2_deinterlace_mode'], '0');
      final autoBuf = int.parse(cfg['auto']!['pcsx2_audio_buffer_ms']!);
      final qualityBuf = int.parse(cfg['quality']!['pcsx2_audio_buffer_ms']!);
      expect(qualityBuf, greaterThanOrEqualTo(autoBuf));
      expect(qualityBuf, 100);

      // Por defecto PS2 en gama media/baja usa 'performance'; en alta 'auto' (nunca 'quality').
      final midTier = ArcadeDeviceTier.fromMap(const {
        'tier': 'mid',
        'totalRamMb': 6144,
        'cpuCores': 8,
        'batteryPct': 80,
        'recommendedPerfMode': 'auto',
      });
      expect(midTier.recommendedPerfModeForConsole('ps2'), 'performance');
      final lowTier = ArcadeDeviceTier.fromMap(const {
        'tier': 'low',
        'totalRamMb': 3072,
        'cpuCores': 4,
        'batteryPct': 80,
        'recommendedPerfMode': 'performance',
      });
      expect(lowTier.recommendedPerfModeForConsole('ps2'), 'performance');
      final highTier = ArcadeDeviceTier.fromMap(const {
        'tier': 'high',
        'totalRamMb': 12288,
        'cpuCores': 8,
        'batteryPct': 80,
        'recommendedPerfMode': 'quality',
      });
      expect(highTier.recommendedPerfModeForConsole('ps2'), 'auto');

      // Gobernador rápido PS2 (baja en 1 sola muestra < 32 FPS).
      final fastPs2Gov = ArcadeFpsGovernor(
        initialTier: 'auto',
        lowSamplesRequired: 1,
        lowFpsThreshold: 32,
      );
      expect(fastPs2Gov.recordSample(29), 'performance');
      expect(fastPs2Gov.recordSample(25), 'ultra_low');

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
      expect(manifestJson['schemaVersion'], 4);
      expect(manifestJson['defaultPreset'], 'balanced');
      expect(manifestJson['modPackUrl'], '');
      final manifestPresets = manifestJson['presets'] as Map<String, dynamic>;
      expect(
        manifestPresets.keys,
        containsAll(['base', 'balanced', 'hyperrealistic']),
      );
      final downloads = manifestJson['downloads'] as List;
      expect(downloads, isNotEmpty);
      final downloadIds = <String>{};
      for (final rawDl in downloads) {
        final dl = rawDl as Map<String, dynamic>;
        final dlId = (dl['id'] ?? '').toString();
        expect(dlId, isNotEmpty);
        expect(downloadIds.add(dlId), isTrue, reason: 'downloadId duplicado: $dlId');
        expect((dl['url'] ?? '').toString(), startsWith('https://'));
        expect(dl['verifiedStatus'], 200);
      }

      final manifestMods = manifestJson['mods'] as List;
      expect(manifestMods.length, inInclusiveRange(26, 30));
      final seenIds = <String>{};
      for (final raw in manifestMods) {
        final m = raw as Map<String, dynamic>;
        final id = (m['id'] ?? '').toString();
        expect(id, isNotEmpty);
        expect(seenIds.add(id), isTrue, reason: 'ID duplicado en manifest: $id');
        expect((m['title'] ?? '').toString(), isNotEmpty);
        expect((m['description'] ?? '').toString(), isNotEmpty);
        expect(m['defaultEnabled'], isA<bool>());
        expect(['core', 'file', 'hybrid'], contains(m['modType']));
        expect(m['relativePaths'], isA<List>());
        expect(m['presets'], isA<List>());
        expect(m['iniSettings'], isA<Map>());
        expect(m['coreOptions'], isA<Map>());
        if (m['modType'] == 'file') {
          expect(m['defaultEnabled'], isFalse);
          expect((m['sourceUrl'] ?? '').toString(), startsWith('https://'),
              reason: 'Mod file sin URL verificada: $id');
          final dlId = (m['downloadId'] ?? '').toString();
          expect(dlId, isNotEmpty, reason: 'Mod file sin downloadId: $id');
          expect(downloadIds, contains(dlId),
              reason: 'downloadId inexistente en $id: $dlId');
        }
        final coreOpts = m['coreOptions'] as Map;
        for (final key in coreOpts.keys) {
          expect(
            ArcadePs2ModsService.validCoreOptionKeys,
            contains(key.toString()),
            reason: 'Clave coreOptions inválida en $id: $key',
          );
        }
        if (coreOpts.containsKey('pcsx2_audio_buffer_ms')) {
          expect(
            int.parse(coreOpts['pcsx2_audio_buffer_ms'].toString()),
            greaterThanOrEqualTo(100),
          );
        }
      }
      expect(
        ArcadePs2ModsService.defaultMods.length,
        manifestMods.length,
      );
      expect(
        ArcadePs2ModsService.defaultMods.map((m) => m.id).toList(),
        manifestMods.map((m) => (m as Map)['id'].toString()).toList(),
      );
      for (var i = 0; i < manifestMods.length; i++) {
        final raw = manifestMods[i] as Map<String, dynamic>;
        final def = ArcadePs2ModsService.defaultMods[i];
        expect(def.modType, raw['modType'], reason: 'modType desincronizado: ${def.id}');
        expect(def.defaultEnabled, raw['defaultEnabled'],
            reason: 'defaultEnabled desincronizado: ${def.id}');
        expect(def.downloadId, (raw['downloadId'] ?? '').toString(),
            reason: 'downloadId desincronizado: ${def.id}');
        expect(
          def.presets,
          (raw['presets'] as List).map((e) => e.toString()).toList(),
          reason: 'presets desincronizados: ${def.id}',
        );
      }

      // Verificar estados honestos: core aplicado vs híbrido pendiente vs archivo instalado.
      mods.resetForTest();
      expect(mods.statusForMod('no_loading_screens'), ArcadePs2ModStatus.appliedCore);
      expect(
        mods.statusForMod('widescreen_16x9'),
        ArcadePs2ModStatus.coreActiveFilePending,
      );
      expect(mods.statusForMod('realistic_handling'), ArcadePs2ModStatus.disabled);
      await mods.setModEnabled('realistic_handling', true);
      expect(
        mods.statusForMod('realistic_handling'),
        ArcadePs2ModStatus.pendingFile,
      );
    });

    test('Separación estricta BASE vs MOD y presets por dispositivo', () async {
      SharedPreferences.setMockInitialValues({});
      final mods = ArcadePs2ModsService.instance;
      mods.resetForTest();

      const lowTier = ArcadeDeviceTier(tier: 'low', totalRamMb: 3072, cpuCores: 4);
      const midTier = ArcadeDeviceTier(tier: 'mid', totalRamMb: 6144, cpuCores: 8);
      const highTier = ArcadeDeviceTier(tier: 'high', totalRamMb: 12288, cpuCores: 8);
      const lowBatteryHigh = ArcadeDeviceTier(
        tier: 'high',
        totalRamMb: 12288,
        cpuCores: 8,
        batteryPct: 12,
      );
      expect(
        ArcadePs2ModsService.recommendedPresetForTier(lowTier),
        ArcadePs2ModPreset.base,
      );
      expect(
        ArcadePs2ModsService.recommendedPresetForTier(midTier),
        ArcadePs2ModPreset.balanced,
      );
      expect(
        ArcadePs2ModsService.recommendedPresetForTier(highTier),
        ArcadePs2ModPreset.hyperrealistic,
      );
      expect(
        ArcadePs2ModsService.recommendedPresetForTier(lowBatteryHigh),
        ArcadePs2ModPreset.base,
      );
      expect(
        ArcadePs2ModsService.recommendedPresetForPerfTier('performance'),
        ArcadePs2ModPreset.base,
      );
      expect(
        ArcadePs2ModsService.recommendedPresetForPerfTier('auto'),
        ArcadePs2ModPreset.balanced,
      );
      expect(
        ArcadePs2ModsService.recommendedPresetForPerfTier('quality'),
        ArcadePs2ModPreset.hyperrealistic,
      );

      // BASE sin archivos: solo mods core activos, nunca file/hybrid.
      await mods.setPreset(ArcadePs2ModPreset.base);
      final sp = await SharedPreferences.getInstance();
      expect(sp.getString(ArcadePs2ModsService.presetPrefsKey), 'base');
      for (final m in mods.mods) {
        if (!m.isCoreOnly) {
          expect(mods.isEnabled(m.id), isFalse,
              reason: 'Preset base no debe activar ${m.id} (${m.modType})');
        }
      }
      final baseOpts = mods.coreOptionsForMods();
      expect(baseOpts['pcsx2_renderer'], 'software');
      expect(baseOpts['pcsx2_widescreen_patches'], 'enabled');
      expect(baseOpts['pcsx2_aspect_ratio'], '16:9');
      expect(baseOpts['pcsx2_audio_buffer_ms'], '100');
      expect(baseOpts['pcsx2_ee_cycle_rate'], '-1');
      expect(baseOpts.containsKey('pcsx2_texture_replacements'), isFalse);
      for (final k in baseOpts.keys) {
        expect(ArcadePs2ModsService.validCoreOptionKeys, contains(k));
      }

      // HYBRID sin archivo: estado coreActiveFilePending y NO aporta coreOptions hasta existir archivo.
      await mods.setModEnabled('hd_textures', true);
      expect(
        mods.statusForMod('hd_textures'),
        ArcadePs2ModStatus.coreActiveFilePending,
      );
      final withoutFileOpts = mods.coreOptionsForMods();
      expect(withoutFileOpts.containsKey('pcsx2_texture_replacements'), isFalse);

      final withFileOpts = mods.coreOptionsForMods(
        mods.enabledMap,
        {'hd_textures'},
      );
      expect(withFileOpts['pcsx2_texture_replacements'], 'auto');
      for (final k in withFileOpts.keys) {
        expect(ArcadePs2ModsService.validCoreOptionKeys, contains(k));
      }

      // HYPERREALISTA activa HD, peds, armas, vehículos, UI y en gama baja advierte/recorta.
      mods.setDeviceTier(highTier);
      await mods.setPreset(ArcadePs2ModPreset.hyperrealistic);
      expect(mods.isEnabled('hd_textures'), isTrue);
      expect(mods.isEnabled('hd_ped_models'), isTrue);
      expect(mods.isEnabled('hd_weapons'), isTrue);
      expect(mods.isEnabled('hd_vehicles'), isTrue);
      expect(mods.isEnabled('hd_ui_radar'), isTrue);
      expect(mods.isEnabled('sky_gfx_weather'), isTrue);
      expect(mods.isEnabled('realistic_handling'), isTrue);
      expect(mods.isEnabled('draw_distance'), isTrue);
      expect(mods.isHyperOnLowTier, isFalse);
      expect(mods.effectiveDrawDistance, '1.75');

      mods.setDeviceTier(lowTier);
      expect(mods.isHyperOnLowTier, isTrue);
      expect(mods.effectiveDrawDistance, '1.0');
      final clampedOpts = mods.coreOptionsForMods();
      expect(clampedOpts['pcsx2_upscale_multiplier'], '1');
      expect(clampedOpts['pcsx2_ee_cycle_rate'], '-1');
      expect(clampedOpts['pcsx2_ee_cycle_skip'], '2');
      expect(clampedOpts['pcsx2_hw_download_mode'], 'disabled');
      expect(clampedOpts['pcsx2_anisotropic_filtering'], '0');
      for (final k in clampedOpts.keys) {
        expect(ArcadePs2ModsService.validCoreOptionKeys, contains(k));
      }
      expect(mods.baseMods.every((m) => m.isCoreOnly), isTrue);
      expect(mods.fileAndHybridMods.every((m) => !m.isCoreOnly), isTrue);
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
      final bootSlice = screenDart.substring(bootIdx, bootIdx + 4800);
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
      final bootSlice = screenDart.substring(bootIdx, bootIdx + 4800);
      final bundledIdx = bootSlice.indexOf('ensureBundledPs2BiosIfNeeded(');
      final pickerIdx = bootSlice.indexOf('_promptPs2BiosPicker()');
      final startIdx = bootSlice.indexOf('_nativeRetro.startSession(');
      expect(bundledIdx, greaterThan(0));
      expect(pickerIdx, greaterThan(bundledIdx));
      expect(startIdx, greaterThan(pickerIdx));
    });

    test('Cadena analógica PS2 completa (Gamepad → Dart → Kotlin → C++ RETRO_DEVICE_ANALOG) y signos Y', () {
      final gamepadDart =
          File('lib/widgets/arcade_touch_gamepad.dart').readAsStringSync();
      final nativeDart =
          File('lib/services/arcade_native_retro_service.dart').readAsStringSync();
      final screenDart =
          File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();

      // Dart gamepad soporta PS2 con ambos sticks (izq. movimiento 16..19, der. cámara 20..23).
      expect(gamepadDart, contains("widget.consoleId == 'ps2'"));
      expect(gamepadDart, contains("id: 'stick_r'"));
      expect(gamepadDart, contains('widget.isRightStick ? 20 : 16'));

      // Signos Libretro: arriba (19 / 23) = -32767, abajo (18 / 22) = +32767.
      final upLeft = ArcadeNativeRetroService.computeAnalogAxes(
        const [0, 0, 0, 32767, 0, 0, 0, 0],
      );
      expect(upLeft.lx, 0);
      expect(upLeft.ly, -32767);
      final downRightCam = ArcadeNativeRetroService.computeAnalogAxes(
        const [0, 0, 0, 0, 32767, 0, 32767, 0],
      );
      expect(downRightCam.rx, 32767);
      expect(downRightCam.ry, 32767);
      final leftMove = ArcadeNativeRetroService.computeAnalogAxes(
        const [0, 32767, 0, 0, 0, 32767, 0, 0],
      );
      expect(leftMove.lx, -32767);
      expect(leftMove.rx, -32767);

      // Servicio Dart expone setAnalog y setControllerPortDevice.
      expect(nativeDart, contains("'setAnalog'"));
      expect(nativeDart, contains('setControllerPortDevice('));

      // Pantalla emulador no pisa _useAnalogStick en PS2 y configura RETRO_DEVICE_ANALOG (5).
      expect(
        screenDart,
        contains("widget.game.consoleId != 'n64' && widget.game.consoleId != 'ps2'"),
      );
      expect(screenDart, contains('setControllerPortDevice(0, 5)'));

      // Kotlin y C++ propagan nativeSetAnalog + setControllerPortDevice + RETRO_DEVICE_ANALOG.
      expect(pluginKt, contains('nativeSetAnalog('));
      expect(pluginKt, contains('nativeSetControllerPortDevice('));
      expect(pluginKt, contains('"setControllerPortDevice"'));
      expect(engineCpp, contains('RETRO_DEVICE_ANALOG'));
      expect(engineCpp, contains('RETRO_DEVICE_ID_ANALOG_X'));
      expect(engineCpp, contains('RETRO_DEVICE_ID_ANALOG_Y'));
      expect(engineCpp, contains('gEngine.analogLX[port]'));
      expect(engineCpp, contains('gEngine.analogLY[port]'));
      expect(engineCpp, contains('gEngine.analogRX[port]'));
      expect(engineCpp, contains('gEngine.analogRY[port]'));
      expect(engineCpp, contains('nativeSetControllerPortDevice'));
      expect(engineCpp, contains('computeHwFboSize'));
    });

    testWidgets('Gamepad PS2 muestra AMBOS sticks analógicos (L y R) y envía ejes con signo correcto', (tester) async {
      final batches = <List<List<int>>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 840,
              height: 410,
              child: ArcadeTouchGamepad(
                consoleId: 'ps2',
                accent: const Color(0xFF3B82F6),
                landscape: true,
                useAnalogStick: true,
                controlScale: 1.0,
                opacity: 0.85,
                hapticsEnabled: false,
                onInputBatch: batches.add,
              ),
            ),
          ),
        ),
      );

      final leftFinder = find.text('L');
      final rightFinder = find.text('R');
      expect(leftFinder, findsOneWidget);
      expect(rightFinder, findsOneWidget);

      // Arrastrar stick izquierdo hacia ARRIBA debe enviar eje 19 (-LY) positivo -> ly negativo.
      await tester.drag(leftFinder, const Offset(0, -60));
      await tester.pump();
      expect(
        batches.any((b) => b.any((p) => p[0] == 19 && p[1] > 0)),
        isTrue,
        reason: 'Stick izquierdo arriba debe emitir índice 19 > 0 (LY negativo)',
      );

      batches.clear();
      // Arrastrar stick derecho hacia la DERECHA debe enviar eje 20 (+RX) positivo.
      await tester.drag(rightFinder, const Offset(50, 0));
      await tester.pump();
      expect(
        batches.any((b) => b.any((p) => p[0] == 20 && p[1] > 0)),
        isTrue,
        reason: 'Stick derecho derecha debe emitir índice 20 > 0 (RX positivo)',
      );
    });

    test('Overlay y sheet de mods muestran logo Inutix (assets/logo.png + INUTIX)', () {
      final screenDart =
          File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();
      expect(
        File('assets/logo.png').existsSync(),
        isTrue,
      );
      expect(
        RegExp(r"Image\.asset\(\s*'assets/logo\.png'").allMatches(screenDart).length,
        greaterThanOrEqualTo(3), // Mods sheet + loading canvas + boot PS2 overlay
      );
      expect(screenDart, contains("'INUTIX'"));
      expect(screenDart, contains('_showPs2BootOverlay'));
      expect(screenDart, contains("'INICIANDO PS2…'"));
    });

    test('Cambio de tier PS2 en vivo refresca EGLSurface, recrea FBO HW y evita viewport obsoleto', () {
      // drawTexture debe re-consultar eglQuerySurface en cada frame (no solo si surfaceW_==0).
      expect(
        glCpp,
        contains('if (eglQuerySurface(display_, surface_, EGL_WIDTH, &qW) &&'),
      );
      expect(
        glCpp,
        isNot(contains('if (surfaceW_ == 0 || surfaceH_ == 0) {\n        EGLint qW = 0')),
      );

      // nativeSetPerfTier debe programar recreación de superficie EGL y FBO HW en el hilo GL.
      expect(engineCpp, contains('pendingSurfaceResize'));
      expect(engineCpp, contains('pendingHwFboResize'));
      expect(engineCpp, contains('gEngine.pendingSurfaceResize.store(true'));
      expect(engineCpp, contains('gEngine.pendingHwFboResize.store(true'));
      expect(engineCpp, contains('gEngine.pendingSurfaceResize.exchange(false'));
      expect(engineCpp, contains('gEngine.pendingHwFboResize.exchange(false'));

      // computeHwFboSize acota al tamaño real de superficie/pantalla y usa videoWidth/Height.
      final glHdr =
          File('android/app/src/main/cpp/inutix_gl_renderer.h').readAsStringSync();
      expect(glHdr, contains('unsigned surfaceWidth() const'));
      expect(glHdr, contains('unsigned surfaceHeight() const'));
      expect(engineCpp, contains('maxW = std::min(maxW, surfW);'));
      expect(engineCpp, contains('maxH = std::min(maxH, surfH);'));
      expect(pluginKt, contains('minOf(1280, screenW) to minOf(960, screenH)'));
    });

    testWidgets('Cámara táctil R arrastra sobre área libre, respeta deadzone/minimapa y se desactiva con mando físico', (tester) async {
      // Helpers de cámara táctil (deadzone, sensibilidad y signos Libretro).
      expect(
        ArcadeTouchGamepad.computeTouchCameraAxes(const Offset(4, 3), deadzone: 0.16),
        (rx: 0, ry: 0),
      );
      final rightUp = ArcadeTouchGamepad.computeTouchCameraAxes(
        const Offset(48, -32),
        sensitivity: 1.25,
        deadzone: 0.16,
      );
      expect(rightUp.rx, greaterThan(0));
      expect(rightUp.ry, lessThan(0));
      expect(
        ArcadeTouchGamepad.isInMinimapExclusionZone(
          const Offset(80, 320),
          840,
          410,
          landscape: true,
          leftHanded: false,
        ),
        isTrue,
      );
      expect(
        ArcadeTouchGamepad.isInMinimapExclusionZone(
          const Offset(420, 180),
          840,
          410,
          landscape: true,
          leftHanded: false,
        ),
        isFalse,
      );

      final batches = <List<List<int>>>[];
      Widget buildPad(bool camEnabled) => MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 840,
                height: 410,
                child: ArcadeTouchGamepad(
                  consoleId: 'ps2',
                  accent: const Color(0xFF3B82F6),
                  landscape: true,
                  useAnalogStick: true,
                  controlScale: 1.0,
                  opacity: 0.85,
                  hapticsEnabled: false,
                  touchCameraEnabled: camEnabled,
                  onInputBatch: batches.add,
                ),
              ),
            ),
          );

      // Con touchCameraEnabled=true: arrastrar en el centro del video (fuera de botones/minimapa).
      await tester.pumpWidget(buildPad(true));
      await tester.dragFrom(const Offset(420, 180), const Offset(55, -20));
      await tester.pump();
      expect(
        batches.any((b) => b.any((p) => p[0] == 20 && p[1] > 0)),
        isTrue,
        reason: 'Arrastre derecho en área libre debe emitir +RX (20 > 0)',
      );
      expect(
        batches.any((b) => b.any((p) => p[0] == 23 && p[1] > 0)),
        isTrue,
        reason: 'Arrastre arriba en área libre debe emitir -RY (23 > 0)',
      );
      // Al soltar debe resetear ejes R a 0.
      expect(
        batches.last.every((p) => p[1] == 0),
        isTrue,
      );

      // Al conectar mando físico (touchCameraEnabled=false): arrastre libre NO emite RX/RY.
      batches.clear();
      await tester.pumpWidget(buildPad(false));
      await tester.dragFrom(const Offset(420, 180), const Offset(55, 0));
      await tester.pump();
      expect(batches, isEmpty);

      // Verificar soporte nativo de detección conexión/desconexión de mando físico.
      final nativeDart =
          File('lib/services/arcade_native_retro_service.dart').readAsStringSync();
      final screenDart =
          File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();
      expect(pluginKt, contains('InputManager.InputDeviceListener'));
      expect(pluginKt, contains('"getConnectedGamepads"'));
      expect(pluginKt, contains('emitGamepadEvent("disconnected"'));
      expect(nativeDart, contains('getConnectedGamepadCount'));
      expect(nativeDart, contains('setRightAnalog('));
      expect(screenDart, contains('_hasPhysicalGamepad'));
      expect(screenDart, contains("type == 'disconnected'"));
      expect(screenDart, contains('touchCameraEnabled:'));
    });
  });
}
