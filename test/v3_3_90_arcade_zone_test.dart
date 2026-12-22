import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_local_server.dart';

void main() {
  group('Inutix Arcade — ArcadeCatalogService', () {
    test('cleanDisplayTitle formatea títulos No-Intro y mueve "The" al inicio',
        () {
      expect(
        ArcadeCatalogService.cleanDisplayTitle(
            'Legend of Zelda, The - A Link to the Past (USA).zip'),
        'The Legend of Zelda - A Link to the Past',
      );
      expect(
        ArcadeCatalogService.cleanDisplayTitle('Mario Kart 64 (U) [!].z64'),
        'Mario Kart 64',
      );
    });

    test('buildLibretroBoxartUrl normaliza GoodTools y sanitiza caracteres', () {
      final url = ArcadeCatalogService.buildLibretroBoxartUrl(
        'Nintendo_-_Nintendo_64',
        'Legend of Zelda, The - Ocarina of Time (U) (V1.2) [!].z64',
      );
      expect(
        url,
        contains(
            'Nintendo_-_Nintendo_64/master/Named_Boxarts/Legend%20of%20Zelda%2C%20The%20-%20Ocarina%20of%20Time%20(USA).png'),
      );
    });

    test('parseArchiveFilesJson filtra betas/pirates y prioriza USA sobre Japón',
        () {
      final snes = ArcadeCatalogService.consoleById('snes');
      const sampleJson = '''
{
  "result": [
    {"name": "Super Mario World (Japan).zip", "size": "350000"},
    {"name": "Super Mario World (USA).zip", "size": "345000"},
    {"name": "Super Mario World (USA) (Beta).zip", "size": "300000"},
    {"name": "101 Dalmatas (USA) (Pirate).zip", "size": "475000"},
    {"name": "readme.txt", "size": "10000"}
  ]
}
''';
      final games = ArcadeCatalogService.parseArchiveFilesJson(sampleJson, snes);
      expect(games.length, 1);
      expect(games.first.title, 'Super Mario World');
      expect(games.first.fileName, 'Super Mario World (USA).zip');
      expect(games.first.region, 'USA');
      expect(games.first.genre, 'Plataformas');
    });

    test('featuredClassics cubre múltiples consolas (incl. PS1) con URLs válidas',
        () {
      expect(ArcadeCatalogService.featuredClassics.length,
          greaterThanOrEqualTo(44));
      final consolesCovered =
          ArcadeCatalogService.featuredClassics.map((g) => g.consoleId).toSet();
      expect(
        consolesCovered,
        containsAll(['snes', 'ps1', 'gba', 'n64', 'nes', 'md', 'gbc']),
      );
      for (final g in ArcadeCatalogService.featuredClassics) {
        expect(g.downloadUrl, startsWith('https://archive.org/download/'));
        expect(g.boxartUrl, startsWith('https://raw.githubusercontent.com/'));
        expect(g.backdropUrl, contains('/Named_Snaps/'));
      }
    });

    test(
        'parseArchivePsxSearchJson parsea psxgames abiertos, filtra demos/redump/psx_crash y genera nombres locales únicos',
        () {
      final ps1 = ArcadeCatalogService.consoleById('ps1');
      const sampleJson = '''
{
  "response": {
    "docs": [
      {"identifier": "psx_crash", "title": "Crash Bandicoot", "item_size": 300000000},
      {"identifier": "psx_crash2", "title": "Crash Bandicoot 2 (USA)", "item_size": 190000000},
      {"identifier": "psx_ctr", "title": "Crash Team Racing", "item_size": 620000000},
      {"identifier": "psx_redump_usa", "title": "Redump Pack", "item_size": 999999999},
      {"identifier": "psx_demo1", "title": "Interactive CD Sampler Vol 3", "item_size": 400000000}
    ]
  }
}
''';
      final games = ArcadeCatalogService.parseArchivePsxSearchJson(sampleJson, ps1);
      expect(games.length, 2);
      expect(games.map((g) => g.archiveId).toList(), ['psx_crash2', 'psx_ctr']);
      expect(
        games.first.downloadUrl,
        'https://archive.org/download/psx_crash2/playstationdisc.chd',
      );
      // Evita colisión de disco local entre dos juegos de PS1 con playstationdisc.chd
      expect(
        ArcadeCatalogService.localRomFileName(games[0]),
        'psx_crash2_playstationdisc.chd',
      );
      expect(
        ArcadeCatalogService.localRomFileName(games[1]),
        'psx_ctr_playstationdisc.chd',
      );
      expect(
        ArcadeCatalogService.localRomFileName(games[0]),
        isNot(ArcadeCatalogService.localRomFileName(games[1])),
      );
    });

    test('findSimilarGames prioriza misma saga y consola sin duplicar el juego',
        () {
      final mario = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.title.contains('Super Mario World'));
      final similar = ArcadeCatalogService.instance.findSimilarGames(mario);
      expect(similar, isNotEmpty);
      expect(similar.any((g) => g.id == mario.id), isFalse);
      expect(
        similar.take(4).any((g) => g.title.toLowerCase().contains('mario')),
        isTrue,
      );
    });
  });

  group('Inutix Arcade — ArcadeLocalServer (ROM + Save States)', () {
    test('sirve /play HTML, /rom con Range y persiste POST/GET /save en disco',
        () async {
      final tmpDir = await Directory.systemTemp.createTemp('inutix_arcade_test_');
      try {
        final romFile = File('${tmpDir.path}/Super Mario World (USA).zip');
        final romBytes = Uint8List.fromList(List<int>.generate(128, (i) => i));
        await romFile.writeAsBytes(romBytes);
        final saveFile = File('${tmpDir.path}/smw.state');

        final server = ArcadeLocalServer();
        final game = ArcadeCatalogService.featuredClassics.first;
        final console = ArcadeCatalogService.consoleById(game.consoleId);

        final playUri = await server.start(
          game: game,
          console: console,
          romFile: romFile,
          saveFile: saveFile,
          accentHexCss: '#38bdf8',
        );

        // 1) /play devuelve HTML 100% offline (cero dependencias de cdn.emulatorjs.org)
        final playRes = await http.get(playUri);
        expect(playRes.statusCode, 200);
        expect(playRes.body, contains('/ejs/loader.js'));
        expect(playRes.body, contains("window.EJS_pathtodata = 'http://127.0.0.1:"));
        expect(playRes.body, isNot(contains('cdn.emulatorjs.org')));
        expect(playRes.body, contains('EJS_disableDatabases = true'));
        expect(playRes.body, contains("EJS_core = 'snes'"));
        expect(playRes.body, contains('window.inutixBatch'));
        expect(playRes.body, contains('.ejs_virtualGamepad_parent'));
        expect(playRes.body, contains('gamepadconnected'));

        // 1b) /ejs/ sirve assets locales reales (GET + HEAD), rechaza traversal y devuelve 404 limpio
        server.assetLoaderOverride = (assetKey) async {
          final f = File(assetKey);
          return await f.exists() ? await f.readAsBytes() : null;
        };
        final loaderRes = await http.get(playUri.replace(path: '/ejs/loader.js'));
        expect(loaderRes.statusCode, 200);
        expect(loaderRes.headers['content-type'], contains('javascript'));
        expect(loaderRes.bodyBytes.length, greaterThan(1000));

        final headRes = await http.head(
            playUri.replace(path: '/ejs/cores/snes9x-legacy-wasm.data'));
        expect(headRes.statusCode, 200);
        expect(headRes.bodyBytes, isEmpty);

        // Respaldo inteligente WebGL2 -> legacy si EmulatorJS pide snes9x-wasm.data
        final fallbackRes = await http.head(
            playUri.replace(path: '/ejs/cores/snes9x-wasm.data'));
        expect(fallbackRes.statusCode, 200);

        final missingRes = await http.get(
            playUri.replace(path: '/ejs/cores/nonexistent.data'));
        expect(missingRes.statusCode, 404);

        final traversalRes = await http.get(
            playUri.replace(path: '/ejs/..%2Fpubspec.yaml'));
        expect(traversalRes.statusCode, anyOf(403, 404));

        // 2) /rom devuelve los bytes exactos y soporta Range
        final romUri = playUri.replace(
          path: '/rom/${Uri.encodeComponent(game.fileName)}',
        );
        final romRes = await http.get(romUri, headers: {'Range': 'bytes=0-15'});
        expect(romRes.statusCode, 206);
        expect(romRes.bodyBytes, romBytes.sublist(0, 16));

        // 3) POST /save persiste y GET /save recupera el estado binario
        final saveUri = playUri.replace(path: '/save');
        final payload = Uint8List.fromList([9, 8, 7, 6, 5, 4]);
        final postRes = await http.post(saveUri, body: payload);
        expect(postRes.statusCode, 200);
        expect(await saveFile.exists(), isTrue);

        final getSaveRes = await http.get(saveUri);
        expect(getSaveRes.statusCode, 200);
        expect(getSaveRes.bodyBytes, payload);

        await server.stop();
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test(
        'todas las 8 consolas (incl. PS1) tienen núcleo WASM, reporte JSON y base EmulatorJS empaquetados offline',
        () {
      const coreFileByEjsCore = {
        'snes': 'snes9x',
        'psx': 'pcsx_rearmed',
        'gba': 'mgba',
        'n64': 'mupen64plus_next',
        'nes': 'fceumm',
        'segaMD': 'genesis_plus_gx',
        'gb': 'gambatte',
      };

      for (final baseFile in [
        'assets/emulatorjs/loader.js',
        'assets/emulatorjs/emulator.min.js',
        'assets/emulatorjs/emulator.min.css',
        'assets/emulatorjs/version.json',
        'assets/emulatorjs/localization/es-ES.json',
        'assets/emulatorjs/compression/extractzip.js',
        'assets/emulatorjs/compression/extract7z.js',
      ]) {
        expect(File(baseFile).existsSync(), isTrue, reason: 'Falta $baseFile');
        expect(File(baseFile).lengthSync(), greaterThan(0),
            reason: 'Vacío: $baseFile');
      }

      const nativeCoreByConsole = {
        'psp': 'libretro_ppsspp.so',
        'arcade': 'libretro_fbalpha2012.so',
        'ps1': 'libretro_pcsx_rearmed.so',
        'n64': 'libretro_mupen64plus_next_gles3.so',
        'snes': 'libretro_snes9x.so',
        'nds': 'libretro_melonds.so',
        'gba': 'libretro_mgba.so',
        'md': 'libretro_genesis_plus_gx.so',
        'nes': 'libretro_fceumm.so',
        'gbc': 'libretro_gambatte.so',
        'gb': 'libretro_gambatte.so',
      };

      for (final console in ArcadeCatalogService.consoles) {
        final nativeSo = nativeCoreByConsole[console.id];
        expect(nativeSo, isNotNull,
            reason: 'Falta mapeo nativo C++ para ${console.id}');
        final arm64File =
            File('android/app/src/main/jniLibs/arm64-v8a/$nativeSo');
        expect(arm64File.existsSync(), isTrue,
            reason: 'Falta núcleo nativo ARM64 ${arm64File.path}');
        final coreName = coreFileByEjsCore[console.ejsCore];
        if (coreName != null) {
          final legacyWasm =
              File('assets/emulatorjs/cores/$coreName-legacy-wasm.data');
          final report = File('assets/emulatorjs/cores/reports/$coreName.json');
          expect(legacyWasm.existsSync(), isTrue,
              reason: 'Falta núcleo legacy ${legacyWasm.path} para ${console.id}');
          expect(legacyWasm.lengthSync(), greaterThan(100000));
          expect(report.existsSync(), isTrue,
              reason: 'Falta reporte ${report.path} para ${console.id}');
        }
      }

      // N64 y PS1 (defaultWebGL2: true) incluyen también variante WebGL2 dedicada
      for (final webgl2Core in ['mupen64plus_next', 'pcsx_rearmed']) {
        final f = File('assets/emulatorjs/cores/$webgl2Core-wasm.data');
        expect(f.existsSync(), isTrue, reason: 'Falta ${f.path}');
        expect(f.lengthSync(), greaterThan(100000));
      }
    });

    test('isAllowedForKids filtra juegos +17/adultos y conserva clásicos familiares',
        () {
      const mario = ArcadeGame(
        id: 'smw',
        title: 'Super Mario World',
        consoleId: 'snes',
        fileName: 'Super Mario World (USA).zip',
        archiveId: 'No-Intro_Super_Nintendo_SNES',
        sizeBytes: 345000,
        boxartUrl: '',
      );
      const mk = ArcadeGame(
        id: 'mk2',
        title: 'Mortal Kombat II',
        consoleId: 'snes',
        fileName: 'Mortal Kombat II (USA).zip',
        archiveId: 'No-Intro_Super_Nintendo_SNES',
        sizeBytes: 1500000,
        boxartUrl: '',
      );
      const doom = ArcadeGame(
        id: 'doom',
        title: 'Doom',
        consoleId: 'snes',
        fileName: 'Doom (USA).zip',
        archiveId: 'No-Intro_Super_Nintendo_SNES',
        sizeBytes: 1200000,
        boxartUrl: '',
      );

      expect(ArcadeCatalogService.isAllowedForKids(mario), isTrue);
      expect(ArcadeCatalogService.isAllowedForKids(mk), isFalse);
      expect(ArcadeCatalogService.isAllowedForKids(doom), isFalse);
    });
  });
}
