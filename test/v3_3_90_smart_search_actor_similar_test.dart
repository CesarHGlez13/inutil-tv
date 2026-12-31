import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/tmdb_enrichment_service.dart';
import 'package:tubotv/widgets/vod_detail_modal.dart';

void main() {
  group('TmdbEnrichmentService — Reparto completo y Buscador Inteligente', () {
    test('parseRichCreditsJson preserva tmdbId de actores y director', () {
      final credits = TmdbEnrichmentService.parseRichCreditsJson(
        {
          'credits': {
            'cast': [
              {
                'id': 6384,
                'name': 'Keanu Reeves',
                'character': 'John Wick',
                'profile_path': '/keanu.jpg',
              },
              {
                'id': 2975,
                'name': 'Laurence Fishburne',
                'character': 'Bowery King',
                'profile_path': '/fish.jpg',
              },
            ],
            'crew': [
              {
                'id': 40644,
                'name': 'Chad Stahelski',
                'job': 'Director',
              },
            ],
          },
          'genres': [
            {'id': 28, 'name': 'Acción'},
            {'id': 53, 'name': 'Suspenso'},
          ],
        },
        isSeries: false,
      );

      expect(credits.cast.length, 2);
      expect(credits.cast.first.tmdbId, 6384);
      expect(credits.cast.first.name, 'Keanu Reeves');
      expect(credits.directorOrCreator, 'Chad Stahelski');
      expect(credits.directorTmdbId, 40644);
    });

    test('parsePeopleSearchJson filtra adultos y mapea departamento en español',
        () {
      const sampleJson = '''
{
  "results": [
    {
      "id": 6384,
      "name": "Keanu Reeves",
      "adult": false,
      "known_for_department": "Acting",
      "profile_path": "/keanu.jpg",
      "popularity": 85.4,
      "known_for": [
        {"title": "John Wick"},
        {"title": "Matrix"}
      ]
    },
    {
      "id": 99999,
      "name": "Adult Actor",
      "adult": true,
      "known_for_department": "Acting",
      "popularity": 99.0
    }
  ]
}
''';
      final people = TmdbEnrichmentService.parsePeopleSearchJson(sampleJson);
      expect(people.length, 1);
      expect(people.first.id, 6384);
      expect(people.first.name, 'Keanu Reeves');
      expect(people.first.departmentLabelEs, 'Actuación');
      expect(people.first.knownForTitles, ['John Wick', 'Matrix']);
    });

    test(
        'parsePersonFilmographyResponses combina películas y series, pagina y filtra en Perfil Niños',
        () {
      const movieJson = '''
{
  "page": 1,
  "total_pages": 8,
  "total_results": 150,
  "results": [
    {
      "id": 603,
      "title": "Matrix",
      "original_title": "The Matrix",
      "poster_path": "/matrix.jpg",
      "backdrop_path": "/matrix_bg.jpg",
      "release_date": "1999-03-30",
      "vote_average": 8.2,
      "popularity": 95.0,
      "genre_ids": [28, 878],
      "original_language": "en",
      "adult": false
    },
    {
      "id": 245891,
      "title": "John Wick",
      "original_title": "John Wick",
      "poster_path": "/wick.jpg",
      "release_date": "2014-10-22",
      "vote_average": 7.4,
      "popularity": 90.0,
      "genre_ids": [28, 53],
      "original_language": "en",
      "adult": false
    },
    {
      "id": 301528,
      "title": "Toy Story 4",
      "original_title": "Toy Story 4",
      "poster_path": "/ts4.jpg",
      "release_date": "2019-06-19",
      "vote_average": 7.5,
      "popularity": 88.0,
      "genre_ids": [16, 10751, 35],
      "original_language": "en",
      "adult": false
    }
  ]
}
''';
      const tvJson = '''
{
  "page": 1,
  "total_pages": 2,
  "total_results": 24,
  "results": [
    {
      "id": 9901,
      "name": "Cyberpunk Anime",
      "original_name": "Cyberpunk JP",
      "poster_path": "/cp.jpg",
      "first_air_date": "2022-09-13",
      "vote_average": 8.5,
      "popularity": 92.0,
      "genre_ids": [16, 10765],
      "original_language": "ja",
      "adult": false
    }
  ]
}
''';

      final normalPage = TmdbEnrichmentService.parsePersonFilmographyResponses(
        movieJson: movieJson,
        tvJson: tvJson,
        page: 1,
        kidsMode: false,
      );
      expect(normalPage.items.length, 4);
      expect(normalPage.hasMore, isTrue);
      expect(normalPage.totalResults, 174);
      expect(normalPage.items.first.title, 'Matrix');
      expect(normalPage.items.first.slug, 'The Matrix');
      expect(normalPage.items.first.provider, 'tmdb_discover');
      expect(normalPage.items.first.genre, contains('Acción'));
      expect(normalPage.items[1].isAnime, isTrue);

      // En Perfil Niños bloquea John Wick (Suspenso=53) pero mantiene Toy Story 4
      final kidsPage = TmdbEnrichmentService.parsePersonFilmographyResponses(
        movieJson: movieJson,
        tvJson: tvJson,
        page: 1,
        kidsMode: true,
      );
      expect(kidsPage.items.any((v) => v.title == 'John Wick'), isFalse);
      expect(kidsPage.items.any((v) => v.title == 'Toy Story 4'), isTrue);
    });

    test(
        'parseSmartTitleAliasesJson traduce alias Español ↔ Inglés sin repetir la consulta',
        () {
      const multiJson = '''
{
  "results": [
    {
      "media_type": "movie",
      "title": "El caballero oscuro",
      "original_title": "The Dark Knight",
      "adult": false
    },
    {
      "media_type": "person",
      "name": "Christian Bale"
    }
  ]
}
''';
      final aliases = TmdbEnrichmentService.parseSmartTitleAliasesJson(
        multiJson,
        'el caballero oscuro',
      );
      expect(aliases, ['The Dark Knight']);
    });
  });

  group('VodDetailModal — Organizar Títulos Similares por Género', () {
    final sampleRecs = [
      const VodItem(
        id: '1',
        title: 'Mad Max',
        poster: '',
        genre: 'Acción · Ciencia Ficción · Lat',
        provider: 'poseidon',
      ),
      const VodItem(
        id: '2',
        title: 'Superbad',
        poster: '',
        genre: 'Comedia · Lat',
        provider: 'poseidon',
      ),
      const VodItem(
        id: '3',
        title: 'El Conjuro',
        poster: '',
        genre: 'Terror · Suspenso',
        provider: 'poseidon',
      ),
      const VodItem(
        id: '4',
        title: 'John Wick',
        poster: '',
        genre: 'Acción · Crimen',
        provider: 'poseidon',
      ),
    ];

    test('extractSimilarGenres ignora etiquetas de idioma y filtra Terror en Niños',
        () {
      final normalGenres = VodDetailModal.extractSimilarGenres(
        sampleRecs,
        kidsMode: false,
      );
      expect(normalGenres.first, 'Todos');
      expect(normalGenres[1], 'Acción'); // Más frecuente (2 títulos)
      expect(normalGenres, containsAll(['Comedia', 'Terror', 'Ciencia Ficción']));
      expect(normalGenres, isNot(contains('Lat')));

      final kidsGenres = VodDetailModal.extractSimilarGenres(
        sampleRecs,
        kidsMode: true,
      );
      expect(kidsGenres, isNot(contains('Terror')));
      expect(kidsGenres, contains('Comedia'));
    });

    test('filterSimilarByGenre organiza correctamente los títulos del género elegido',
        () {
      final actionOnly = VodDetailModal.filterSimilarByGenre(
        sampleRecs,
        'Acción',
      );
      expect(actionOnly.map((e) => e.title).toList(), ['Mad Max', 'John Wick']);

      final comedyOnly = VodDetailModal.filterSimilarByGenre(
        sampleRecs,
        'Comedia',
      );
      expect(comedyOnly.map((e) => e.title).toList(), ['Superbad']);

      final all = VodDetailModal.filterSimilarByGenre(sampleRecs, 'Todos');
      expect(all.length, sampleRecs.length);
    });
  });
}
