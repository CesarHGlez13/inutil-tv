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

    test('featuredClassics cubre múltiples consolas con URLs válidas', () {
      expect(ArcadeCatalogService.featuredClassics.length,
          greaterThanOrEqualTo(30));
      final consolesCovered =
          ArcadeCatalogService.featuredClassics.map((g) => g.consoleId).toSet();
      expect(consolesCovered, containsAll(['snes', 'gba', 'n64', 'nes', 'md', 'gbc']));
      for (final g in ArcadeCatalogService.featuredClassics) {
        expect(g.downloadUrl, startsWith('https://archive.org/download/'));
        expect(g.boxartUrl, startsWith('https://raw.githubusercontent.com/'));
        expect(g.backdropUrl, contains('/Named_Snaps/'));
      }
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

        // 1) /play devuelve HTML de EmulatorJS con puente táctil nativo y gamepad web oculto
        final playRes = await http.get(playUri);
        expect(playRes.statusCode, 200);
        expect(playRes.body, contains('cdn.emulatorjs.org/stable/data/loader.js'));
        expect(playRes.body, contains("EJS_core = 'snes'"));
        expect(playRes.body, contains('window.inutixBatch'));
        expect(playRes.body, contains('.ejs_virtualGamepad_parent'));
        expect(playRes.body, contains('gamepadconnected'));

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
  });
}
