import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_boxart_index.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';

void main() {
  group('v3.3.90 — ArcadeBoxartIndex (38,161 carátulas oficiales Libretro)', () {
    setUpAll(() {
      final file = File('assets/arcade_boxarts_index.json.gz');
      expect(file.existsSync(), isTrue,
          reason: 'Debe existir assets/arcade_boxarts_index.json.gz');
      ArcadeBoxartIndex.instance.loadFromGzipBytesForTest(
        file.readAsBytesSync(),
      );
    });

    test('Carga el índice completo de las 8 consolas (>35,000 carátulas)', () {
      final idx = ArcadeBoxartIndex.instance;
      expect(idx.isLoaded, isTrue);
      expect(idx.totalEntries, greaterThan(35000));
    });

    test(
      '100% de los clásicos curados (48/48) resuelven a un PNG exacto real del índice Libretro',
      () {
        final idx = ArcadeBoxartIndex.instance;
        final misses = <String>[];
        for (final g in ArcadeCatalogService.featuredClassics) {
          final exact = idx.resolveExactName(
            g.consoleId,
            existingBoxartUrl: g.boxartUrl,
            fileName: g.fileName,
            title: g.title,
          );
          if (exact == null) {
            misses.add('${g.consoleId}:${g.id} (${g.title})');
          }
        }
        expect(misses, isEmpty,
            reason: 'Faltaron carátulas curadas: ${misses.join(', ')}');
      },
    );

    test(
      'Resuelve ROMs dinámicas de Archive.org con regiones, acentos, The y números romanos',
      () {
        final idx = ArcadeBoxartIndex.instance;

        // GBC Oracle of Ages (en Libretro es USA, Australia)
        expect(
          idx.resolveExactName(
            'gbc',
            fileName: 'Legend of Zelda, The - Oracle of Ages (USA).gbc',
            title: 'The Legend of Zelda: Oracle of Ages',
          ),
          'Legend of Zelda, The - Oracle of Ages (USA, Australia)',
        );

        // PS1 Resident Evil 3 (en Libretro es USA, Canada)
        expect(
          idx.resolveExactName(
            'ps1',
            fileName: 'playstationdisc.chd',
            title: 'Resident Evil 3: Nemesis',
          ),
          'Resident Evil 3 - Nemesis (USA, Canada)',
        );

        // GBA Pokémon con acento y sin "Version"
        expect(
          idx.resolveExactName(
            'gba',
            title: 'Pokémon Emerald',
          ),
          isNotNull,
        );

        // N64 GoodTools (U) [!] -> No-Intro (USA)
        expect(
          idx.resolveExactName(
            'n64',
            fileName: 'Mario Kart 64 (U) [!].z64',
            title: 'Mario Kart 64',
          ),
          'Mario Kart 64 (USA)',
        );

        // Genesis Mortal Kombat 2 -> Mortal Kombat II
        expect(
          idx.resolveExactName(
            'md',
            title: 'Mortal Kombat 2',
          ),
          contains('Mortal Kombat II'),
        );

        // Maquinitas Arcade: nombres cortos FBNeo/MAME -> carátula y título oficiales
        expect(
          idx.resolveExactName(
            'arcade',
            fileName: 'fbneo_1_0_0_3_Parent/Parent games/cps1/dino.zip',
          ),
          contains('Cadillacs and Dinosaurs'),
        );
        expect(
          idx.resolveArcadeDisplayTitle(
            'fbneo_1_0_0_3_Parent/Parent games/cps1/captcomm.zip',
          ),
          'Captain Commando',
        );

        // Nintendo DS: extensión .nds limpiada y carátula exacta
        expect(
          idx.resolveExactName(
            'nds',
            fileName: 'Mario vs. Donkey Kong 2 - March of the Minis (USA).nds',
          ),
          isNotNull,
        );

        // PS1: subtítulo largo y prefijo corto
        expect(
          idx.resolveExactName(
            'ps1',
            fileName: 'playstationdisc.chd',
            title: 'Pac-Man World',
          ),
          contains('Pac-Man World'),
        );

        // Fallback de miniatura Archive.org para PS1
        final ps1Fallback = ArcadeBoxartIndex.archiveFallbackThumbUrl(
          const ArcadeGame(
            id: 'ps1_test',
            title: 'Rare PS1 Disc',
            consoleId: 'ps1',
            fileName: 'playstationdisc.chd',
            archiveId: 'psx_re3nemes',
            sizeBytes: 1000,
            boxartUrl: '',
          ),
        );
        expect(ps1Fallback, 'https://archive.org/services/img/psx_re3nemes');
      },
    );
  });
}
