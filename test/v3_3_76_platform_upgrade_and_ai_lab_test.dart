import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tubotv/models/models.dart';
import 'package:tubotv/screens/player_screen.dart';
import 'package:tubotv/services/ai_microdrama_service.dart';
import 'package:tubotv/services/inutix_lab_service.dart';
import 'package:tubotv/services/tmdb_enrichment_service.dart';
import 'package:tubotv/services/trailer_service.dart';
import 'package:tubotv/services/tv_taste_profile_service.dart';
import 'package:tubotv/services/youtube_direct_resolver.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('YoutubeDirectResolver — extracción y streams 1080p + AAC + VTT', () {
    test('extrae correctamente IDs de 11 caracteres en todos los formatos', () {
      expect(
        YoutubeDirectResolver.extractVideoId('yt:dQw4w9WgXcQ'),
        'dQw4w9WgXcQ',
      );
      expect(
        YoutubeDirectResolver.extractVideoId(
            'https://www.youtube.com/watch?v=abcDEF123_-&t=12s'),
        'abcDEF123_-',
      );
      expect(
        YoutubeDirectResolver.extractVideoId('https://youtu.be/9bZkp7q19f0'),
        '9bZkp7q19f0',
      );
      expect(
        YoutubeDirectResolver.extractVideoId(
            'https://www.youtube.com/embed/M7lc1UVf-VE'),
        'M7lc1UVf-VE',
      );
      expect(YoutubeDirectResolver.extractVideoId('invalid'), isNull);
    });

    test('resuelve 1080p H.264 + audio AAC externo y subtítulos ES VTT',
        () async {
      final mockClient = MockClient((req) async {
        expect(req.url.host, anyOf('music.youtube.com', 'www.youtube.com'));
        return http.Response(
          jsonEncode({
            'playabilityStatus': {'status': 'OK'},
            'streamingData': {
              'adaptiveFormats': [
                {
                  'itag': 137,
                  'mimeType': 'video/mp4; codecs="avc1.640028"',
                  'url': 'https://rr1.googlevideo.com/videoplayback?itag=137',
                },
                {
                  'itag': 136,
                  'mimeType': 'video/mp4; codecs="avc1.4d401f"',
                  'url': 'https://rr1.googlevideo.com/videoplayback?itag=136',
                },
                {
                  'itag': 140,
                  'mimeType': 'audio/mp4; codecs="mp4a.40.2"',
                  'url': 'https://rr1.googlevideo.com/videoplayback?itag=140',
                },
              ],
            },
            'captions': {
              'playerCaptionsTracklistRenderer': {
                'captionTracks': [
                  {
                    'languageCode': 'en',
                    'baseUrl': 'https://www.youtube.com/api/timedtext?v=test',
                  },
                ],
              },
            },
          }),
          200,
        );
      });

      final sources = await YoutubeDirectResolver.instance.resolveSources(
        'yt:testVid1234',
        labelPrefix: 'Tráiler',
        client: mockClient,
      );

      expect(sources, isNotEmpty);
      expect(sources.first.quality, contains('1080p'));
      expect(
        sources.first.headers[YoutubeDirectResolver.kExternalAudioHeader],
        contains('itag=140'),
      );
      expect(sources.first.subtitles, isNotEmpty);
      expect(sources.first.subtitles.first.url, contains('fmt=vtt'));
    });
  });

  group('InutixLabService — catálogo curado IA sin relleno', () {
    test('parsea assets/ai_series_curated.json con >=15 títulos 100% válidos',
        () {
      final raw = File('assets/ai_series_curated.json').readAsStringSync();
      final items = InutixLabService.parseCatalogJson(raw);

      expect(items.length, greaterThanOrEqualTo(15));
      final seenIds = <String>{};
      final idRe = RegExp(r'^yt:[A-Za-z0-9_-]{11}$');

      for (final item in items) {
        expect(seenIds.add(item.id), isTrue, reason: 'ID duplicado: ${item.id}');
        expect(RegExp(r'^lab_[a-z0-9_-]+$').hasMatch(item.id), isTrue,
            reason: 'ID mal formado: ${item.id}');
        expect(item.provider, 'inutix_lab');
        expect(item.title.trim(), isNotEmpty);
        expect(item.poster, startsWith('https://'));
        if (item.isSeries) {
          expect(item.episodes, isNotEmpty,
              reason: 'Serie sin episodios: ${item.title}');
          for (final ep in item.episodes) {
            expect(idRe.hasMatch(ep.slug), isTrue,
                reason: 'Episodio con slug inválido: ${ep.slug}');
          }
        } else {
          expect(idRe.hasMatch(item.slug), isTrue,
              reason: 'Corto con slug inválido: ${item.slug}');
        }
      }

      InutixLabService.instance.setItemsForTest(items);
      expect(InutixLabService.instance.filterByCategory('Series IA'), isNotEmpty);
      expect(InutixLabService.instance.filterByCategory('Cortos IA'), isNotEmpty);
      expect(InutixLabService.instance.filterByCategory('Sci-Fi'), isNotEmpty);
      expect(InutixLabService.instance.filterByCategory('Español'), isNotEmpty);
    });
  });

  group('TmdbEnrichmentService — Créditos, Simulcast y Hubs', () {
    test('parseRichCreditsJson extrae reparto, director, estudios y nuevo ep',
        () {
      final recentDate = DateTime.now()
          .subtract(const Duration(days: 2))
          .toIso8601String()
          .substring(0, 10);
      final credits = TmdbEnrichmentService.parseRichCreditsJson(
        {
          'created_by': [
            {'name': 'Gege Akutami'},
          ],
          'production_companies': [
            {'name': 'MAPPA'},
            {'name': 'TOHO animation'},
          ],
          'last_episode_to_air': {
            'air_date': recentDate,
            'episode_number': 12,
          },
          'credits': {
            'cast': [
              {
                'name': 'Junya Enoki',
                'character': 'Yuji Itadori',
                'profile_path': '/abc.jpg',
              },
              {
                'name': 'Yuichi Nakamura',
                'character': 'Satoru Gojo',
                'profile_path': '/def.jpg',
              },
            ],
          },
        },
        isSeries: true,
      );

      expect(credits.directorOrCreator, 'Gege Akutami');
      expect(credits.studios, contains('MAPPA'));
      expect(credits.cast.length, 2);
      expect(credits.cast.first.name, 'Junya Enoki');
      expect(credits.hasRecentEpisode, isTrue);
    });

    test('parseSimulcastResponse agrupa entradas de AniList por día', () {
      final ts = DateTime.utc(2026, 12, 16, 15, 0).millisecondsSinceEpoch ~/ 1000;
      final list = TmdbEnrichmentService.parseSimulcastResponse({
        'data': {
          'Page': {
            'airingSchedules': [
              {
                'episode': 5,
                'airingAt': ts,
                'media': {
                  'isAdult': false,
                  'popularity': 45000,
                  'title': {'english': 'Solo Leveling S2', 'romaji': 'Ore Dake'},
                  'coverImage': {'large': 'https://s4.anilist.co/cover.jpg'},
                  'studios': {
                    'nodes': [
                      {'name': 'A-1 Pictures'},
                    ],
                  },
                },
              },
            ],
          },
        },
      });

      expect(list, hasLength(1));
      expect(list.first.title, 'Solo Leveling S2');
      expect(list.first.episodeNumber, 5);
      expect(list.first.studio, 'A-1 Pictures');
      expect(list.first.weekday, inInclusiveRange(1, 7));
    });

    test('hubs editoriales incluye estudios clave y ya no el hub IA retirado', () {
      final ids = TmdbEnrichmentService.hubs.map((h) => h.id).toSet();
      expect(ids, isNot(contains('inutix_lab_ai')));
      expect(ids, contains('mappa'));
      expect(ids, contains('ghibli'));
      expect(ids, contains('marvel'));
    });
  });

  group('TvTasteProfileService — Valoración explícita 👍 / 👎', () {
    test('toggleExplicitFeedback ajusta afinidad, alterna y persiste', () async {
      SharedPreferences.setMockInitialValues({});
      final svc = TvTasteProfileService.instance;
      svc.resetForTest();

      const item = VodItem(
        id: 'test_movie_1',
        title: 'Dune: Parte Dos',
        genre: 'Ciencia Ficción · Acción',
        year: '2024',
        rating: '8.7',
        isSeries: false,
      );

      final baseScore = svc.scoreItem(item);

      final resLike = await svc.toggleExplicitFeedback(item, liked: true);
      expect(resLike, 1);
      expect(svc.isLiked(item.id), isTrue);
      expect(svc.isDisliked(item.id), isFalse);
      expect(svc.scoreItem(item), greaterThan(baseScore));

      // Cambiar a dislike
      final resDislike = await svc.toggleExplicitFeedback(item, liked: false);
      expect(resDislike, -1);
      expect(svc.isLiked(item.id), isFalse);
      expect(svc.isDisliked(item.id), isTrue);
      expect(svc.scoreItem(item), lessThan(baseScore - 5));

      // Verificar serialización
      final snapshot = jsonEncode(svc.toMap());
      svc.resetForTest();
      expect(svc.isDisliked(item.id), isFalse);
      await svc.mergeFromJsonString(snapshot);
      expect(svc.isDisliked(item.id), isTrue);

      // Pulsar de nuevo dislike lo limpia a 0
      final resReset = await svc.toggleExplicitFeedback(item, liked: false);
      expect(resReset, 0);
      expect(svc.isDisliked(item.id), isFalse);
    });
  });

  group('Regresión tráilers — subtítulos timedtext no tumban el video y TMDB fallback sin año', () {
    test('PlayerScreen.isTrailer desactiva el failover a mitad de reproducción', () {
      const trailer = PlayerScreen(
        title: 'Tráiler · X',
        isVod: true,
        isTrailer: true,
      );
      const regular = PlayerScreen(title: 'Película', isVod: true);
      expect(trailer.isTrailer, isTrue);
      expect(regular.isTrailer, isFalse);
    });

    test('PlayerScreen.isBenignPlaybackError ignora errores de timedtext/.vtt/.srt', () {
      expect(
        PlayerScreen.isBenignPlaybackError(
          'Failed to open https://www.youtube.com/api/timedtext?v=abc&lang=en&tlang=es&fmt=vtt.',
        ),
        isTrue,
      );
      expect(
        PlayerScreen.isBenignPlaybackError('Failed to open https://cdn.example/sub.srt'),
        isTrue,
      );
      expect(
        PlayerScreen.isBenignPlaybackError('Failed to open https://rr1.googlevideo.com/videoplayback'),
        isFalse,
      );
    });

    test('TrailerService reintenta TMDB sin parámetro year cuando año difiere', () async {
      TrailerService.instance.resetForTest();
      var searchCalls = 0;
      final mockClient = MockClient((req) async {
        final u = req.url.toString();
        if (u.contains('/search/movie')) {
          searchCalls++;
          if (u.contains('year=2026')) {
            return http.Response(jsonEncode({'results': []}), 200);
          }
          return http.Response(jsonEncode({'results': [{'id': 999}]}), 200);
        }
        if (u.contains('/movie/999/videos')) {
          return http.Response(
            jsonEncode({
              'results': [
                {'site': 'YouTube', 'key': 'abcDEF12345', 'type': 'Trailer', 'official': true},
              ],
            }),
            200,
          );
        }
        return http.Response('', 404);
      });

      const movie = VodItem(id: 'm_year_mismatch', title: 'Película Demo', year: '2026', isSeries: false);
      final url = await TrailerService.instance.resolveTrailerUrl(movie, client: mockClient);
      expect(searchCalls, 2);
      expect(url, 'https://www.youtube.com/watch?v=abcDEF12345');
    });
  });

  group('Microdramas IA (StardustTV) — catálogo empaquetado y reproducción HLS', () {
    test('assets/ai_microdramas.json parsea con >=30 series y eps HLS válidos', () {
      final raw = File('assets/ai_microdramas.json').readAsStringSync();
      final items = AiMicrodramaService.parseCatalogJson(raw);
      expect(items.length, greaterThanOrEqualTo(30));
      for (final it in items.take(10)) {
        expect(it.provider, anyOf('stardust', 'ai_microdramas'));
        expect(it.isSeries, isTrue);
        expect(it.episodes, isNotEmpty);
        expect(it.episodes.first.slug, startsWith('hls:https://'));
      }
    });

    test('resolvePlaybackSources devuelve m3u8 con cabeceras Referer/UA', () async {
      final item = VodItem(
        id: 'sd_test',
        title: 'Prueba IA',
        isSeries: true,
        provider: 'stardust',
        slug: 'hls:https://v.stardust-tv.com/prod/1/1/abc.m3u8',
        episodes: const [
          VodEpisode(
            id: 'sd_test_e1',
            title: 'Episodio 1',
            episodeNumber: 1,
            slug: 'hls:https://v.stardust-tv.com/prod/1/1/abc.m3u8',
            provider: 'stardust',
          ),
        ],
      );
      final sources = await AiMicrodramaService.instance.resolvePlaybackSources(item);
      expect(sources, hasLength(1));
      expect(sources.first.url, endsWith('.m3u8'));
      expect(sources.first.headers['Referer'], contains('stardusttv.net'));
      expect(sources.first.headers.containsKey('User-Agent'), isTrue);
    });
  });
}
