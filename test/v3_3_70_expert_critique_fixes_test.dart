import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tubotv/models/models.dart';
import 'package:tubotv/screens/about_screen.dart';
import 'package:tubotv/services/device_control_service.dart';
import 'package:tubotv/services/epg_service.dart';
import 'package:tubotv/services/error_telemetry_service.dart';
import 'package:tubotv/services/external_subtitle_service.dart';
import 'package:tubotv/services/profile_service.dart';
import 'package:tubotv/services/series_health_service.dart';
import 'package:tubotv/services/trailer_service.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/theme/app_colors.dart';
import 'package:tubotv/theme/app_theme.dart';
import 'package:tubotv/widgets/profile_switcher_sheet.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: AppColors.buildDarkTheme(
        accent: AppAccent.white,
        surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
      ),
      home: child,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TvModeService.instance.setForTest(detectedTv: false, manualOverride: null);
    ProfileService.instance.resetForTest();
    EpgService.instance.resetForTest();
    ExternalSubtitleService.instance.resetForTest();
    TrailerService.instance.resetForTest();
    ErrorTelemetryService.instance.configureForTest();
    DeviceControlService.inPipMode.value = false;
  });

  tearDown(() {
    ProfileService.instance.resetForTest();
    TvModeService.instance.resetForTest();
    DeviceControlService.setMediaActionHandler(null);
    DeviceControlService.inPipMode.value = false;
  });

  group('Pilar 1: Integración nativa OS (PiP, MediaSession, Watch Next, Cast)', () {
    test('DeviceControlService expone inPipMode y setMediaActionHandler sin fallar en host', () async {
      final actions = <String>[];
      DeviceControlService.setMediaActionHandler(actions.add);
      expect(DeviceControlService.inPipMode.value, isFalse);
      DeviceControlService.inPipMode.value = true;
      expect(DeviceControlService.inPipMode.value, isTrue);

      // En host Linux las llamadas nativas deben ser no-op seguras sin excepciones
      await DeviceControlService.setPipEnabled(true);
      await DeviceControlService.updateMediaSession(
        active: true,
        title: 'Dune 2',
        isPlaying: true,
      );
      final wn = await DeviceControlService.publishTvWatchNext(
        internalId: 'm_1',
        title: 'Dune 2',
        positionMs: 120000,
        durationMs: 6000000,
      );
      expect(wn, isFalse);
      final cast = await DeviceControlService.castExternalVideo(
        'https://example.com/movie.m3u8',
        title: 'Dune 2',
      );
      expect(cast, isFalse);
    });
  });

  group('Pilar 2: Subtítulos externos reales (OpenSubtitles v3) + Tráilers TMDB', () {
    test('ExternalSubtitleService parsea OpenSubtitles v3 priorizando Español Latino vía IMDB', () async {
      final parsed = ExternalSubtitleService.parseStremioSubtitlesResponse(jsonEncode({
        'subtitles': [
          {
            'id': 'en1',
            'url': 'https://subs5.strem.io/en/download/1.srt',
            'lang': 'eng',
            'subtitleFileName': 'Dune.Part.Two.2024.EN.srt',
          },
          {
            'id': 'es1',
            'url': 'https://subs5.strem.io/en/download/2.srt',
            'lang': 'spa',
            'subtitleFileName': 'Dune.Part.Two.2024.Español.Latino.srt',
          },
          {
            'id': 'bad',
            'url': 'not-a-url',
            'lang': 'spa',
          },
        ],
      }));
      expect(parsed, hasLength(2));
      expect(parsed.first.id, 'es1');
      expect(parsed.first.language, 'Español Latino');

      final client = MockClient((req) async {
        if (req.url.path.contains('/tmdb/search/movie')) {
          return http.Response(
            jsonEncode({
              'results': [
                {'id': 693134, 'title': 'Dune: Part Two'},
              ],
            }),
            200,
          );
        }
        if (req.url.path.contains('/tmdb/movie/693134/external_ids')) {
          return http.Response(jsonEncode({'imdb_id': 'tt15239678'}), 200);
        }
        if (req.url.host == 'opensubtitles-v3.strem.io') {
          expect(req.url.path, '/subtitles/movie/tt15239678.json');
          return http.Response(
            jsonEncode({
              'subtitles': [
                {
                  'id': 'os_99',
                  'url': 'https://subs5.strem.io/en/download/99.srt',
                  'lang': 'spa',
                  'subtitleFileName': 'Dune.Part.Two.Latino.srt',
                },
              ],
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      });

      final found = await ExternalSubtitleService.instance.search(
        title: 'Dune: Part Two',
        year: '2024',
        client: client,
      );
      expect(found, hasLength(1));
      expect(found.first.id, 'os_99');
    });

    test('TrailerService prioriza tráiler oficial de YouTube vía TMDB', () async {
      final key = TrailerService.pickBestYoutubeTrailerKey(jsonEncode({
        'results': [
          {'site': 'YouTube', 'type': 'Teaser', 'official': true, 'key': 'teaser123'},
          {'site': 'YouTube', 'type': 'Trailer', 'official': true, 'key': 'official999'},
        ],
      }));
      expect(key, 'official999');

      final client = MockClient((req) async {
        if (req.url.path.contains('/tmdb/search/movie')) {
          return http.Response(
            jsonEncode({
              'results': [
                {'id': 550, 'title': 'Fight Club'},
              ],
            }),
            200,
          );
        }
        if (req.url.path.contains('/tmdb/movie/550/videos')) {
          return http.Response(
            jsonEncode({
              'results': [
                {'site': 'YouTube', 'type': 'Trailer', 'official': true, 'key': 'qtRKdVHc-cE'},
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      const item = VodItem(
        id: 'm_550',
        title: 'Fight Club',
        year: '1999',
      );
      final url = await TrailerService.instance.resolveTrailerUrl(item, client: client);
      expect(url, 'https://www.youtube.com/watch?v=qtRKdVHc-cE');
    });
  });

  group('Pilar 3: EPG ligero (XMLTV + Pluto) y Último canal', () {
    test('EpgService parsea XMLTV y Pluto JSON y devuelve Ahora/Siguiente + progreso', () async {
      final now = DateTime.utc(2026, 12, 5, 20, 30);
      const xml = '''
<tv>
  <programme start="20261205200000 +0000" stop="20261205210000 +0000" channel="Pluto Cine Accion">
    <title>Misión Imposible</title>
    <desc>Acción en vivo</desc>
  </programme>
  <programme start="20261205210000 +0000" stop="20261205223000 +0000" channel="Pluto Cine Accion">
    <title>John Wick</title>
  </programme>
</tv>
''';
      final parsedXml = EpgService.parseXmlTv(xml);
      final key = EpgService.normalizeChannelKey('Pluto Cine Acción HD');
      expect(parsedXml[key], hasLength(2));
      expect(parsedXml[key]!.first.progressAt(now), closeTo(0.5, 0.01));
      expect(parsedXml[key]!.first.remainingMinutesAt(now), 30);

      final plutoJson = jsonEncode([
        {
          'name': 'Pluto TV Deportes',
          'timelines': [
            {
              'title': 'Fútbol En Vivo',
              'start': '2026-12-05T20:00:00Z',
              'stop': '2026-12-05T21:00:00Z',
            },
            {
              'title': 'Resumen Deportivo',
              'start': '2026-12-05T21:00:00Z',
              'stop': '2026-12-05T22:00:00Z',
            },
          ],
        },
      ]);
      final parsedPluto = EpgService.parsePlutoGuideJson(plutoJson);
      expect(parsedPluto['pluto tv deportes']?.first.title, 'Fútbol En Vivo');
      expect(parsedPluto['pluto tv deportes']?.last.title, 'Resumen Deportivo');

      // Guía EPG autenticada `/v1/tv/live/epg` con Bearer token + coincidencia
      // de prefijo para canales MX con sufijos (+1, 1.1 -1h, TV Cozumel)
      EpgService.instance.bearerTokenProviderOverride = () => 'tok-epg-test';
      EpgService.instance.epgUrlsOverride = const [
        'https://api.inutix.com/v1/tv/live/epg',
      ];
      final edgeClient = MockClient((req) async {
        expect(req.headers['Authorization'], 'Bearer tok-epg-test');
        if (req.url.path == '/v1/tv/live/epg') {
          return http.Response(
            jsonEncode({
              'Pluto TV Deportes': [
                {
                  't': 'Fútbol En Vivo',
                  's': now.subtract(const Duration(minutes: 30)).millisecondsSinceEpoch,
                  'e': now.add(const Duration(minutes: 30)).millisecondsSinceEpoch,
                },
                {
                  't': 'Resumen Deportivo',
                  's': now.add(const Duration(minutes: 30)).millisecondsSinceEpoch,
                  'e': now.add(const Duration(minutes: 90)).millisecondsSinceEpoch,
                },
              ],
              'Azteca Uno': [
                {
                  't': 'Hechos Noche',
                  's': now.subtract(const Duration(minutes: 20)).millisecondsSinceEpoch,
                  'e': now.add(const Duration(minutes: 40)).millisecondsSinceEpoch,
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      await EpgService.instance.syncIfStale(client: edgeClient, force: true);
      const ch = Channel(
        id: 'ch_dep',
        name: 'Pluto TV Deportes HD',
        sources: [],
      );
      final guide = EpgService.instance.guideFor(ch, now: now);
      expect(guide.current?.title, 'Fútbol En Vivo');
      expect(guide.next?.title, 'Resumen Deportivo');

      const azteca = Channel(id: 'az1', name: 'AZTECA UNO 1.1 -1h', sources: []);
      expect(EpgService.instance.guideFor(azteca, now: now).current?.title, 'Hechos Noche');
    });

    test('VodItem.fromJson y sanitizeVodTitle limpian títulos corruptos y falsos backdrops', () {
      expect(SeriesHealthService.sanitizeVodTitle('Extraño al revés'), 'Stranger Things');
      expect(SeriesHealthService.sanitizeVodTitle('الكمينAl Kameen'), 'Al Kameen');
      expect(SeriesHealthService.sanitizeVodTitle('Breaking Bad'), 'Breaking Bad');

      final cached = VodItem.fromJson({
        'id': 'sk_s_stranger',
        'title': 'Extraño al revés',
        'poster': 'https://image.tmdb.org/t/p/w500/abc123.jpg',
        'backdrop': 'https://image.tmdb.org/t/p/w780/abc123.jpg',
      });
      expect(cached.title, 'Stranger Things');
      expect(cached.backdrop, isEmpty);
      expect(cached.hasRealBackdrop, isFalse);

      final realBd = VodItem.fromJson({
        'id': 'm_1',
        'title': 'Dune',
        'poster': 'https://image.tmdb.org/t/p/w500/poster.jpg',
        'backdrop': 'https://image.tmdb.org/t/p/w1280/backdrop_wide.jpg',
      });
      expect(realBd.hasRealBackdrop, isTrue);
    });

    test('EpgService recuerda historial y devuelve Último canal', () async {
      await EpgService.instance.recordChannelWatch('ch_1');
      await EpgService.instance.recordChannelWatch('ch_2');
      expect(EpgService.instance.previousChannelId('ch_2'), 'ch_1');

      await EpgService.instance.recordChannelWatch('ch_3');
      expect(EpgService.instance.previousChannelId('ch_3'), 'ch_2');
    });
  });

  group('Pilar 4: Perfiles, Modo Niños y PIN Parental de 4 dígitos', () {
    test('Modo Niños filtra VOD/TV adultos y exige PIN para salir', () async {
      final svc = ProfileService.instance;
      await svc.load();
      expect(svc.isKidsMode, isFalse);

      expect(await svc.setPin('1234'), isTrue);
      expect(svc.hasPin, isTrue);
      expect(svc.verifyPin('0000'), isFalse);
      expect(svc.verifyPin('1234'), isTrue);

      // Entrar a Modo Niños no pide PIN
      expect(await svc.switchProfile('kids'), isTrue);
      expect(svc.isKidsMode, isTrue);

      const kidsMovie = VodItem(id: 'v1', title: 'Toy Story', genre: 'Animación · Familiar');
      const horrorMovie = VodItem(id: 'v2', title: 'El Exorcista', genre: 'Terror · +18');
      expect(svc.isVodAllowed(kidsMovie), isTrue);
      expect(svc.isVodAllowed(horrorMovie), isFalse);

      // SeriesHealthService filtra globalmente en Modo Niños (solo lo que la
      // BD marca adulto explícitamente: kidsAllowed == false).
      final filtered = SeriesHealthService.instance.filterAndRankItems([
        kidsMovie,
        horrorMovie.copyWith(kidsAllowed: false),
      ]);
      expect(filtered.map((e) => e.id), ['v1']);

      const kidsCh = Channel(id: 'c1', name: 'Cartoon Network', group: 'Infantil', sources: []);
      const adultCh = Channel(id: 'c2', name: 'Canal XXX', group: 'Adultos', nsfw: true, sources: []);
      expect(svc.isChannelAllowed(kidsCh), isTrue);
      expect(svc.isChannelAllowed(adultCh), isFalse);

      // Salir de Modo Niños exige PIN correcto
      expect(await svc.switchProfile('main', pin: '9999'), isFalse);
      expect(svc.isKidsMode, isTrue);
      expect(await svc.switchProfile('main', pin: '1234'), isTrue);
      expect(svc.isKidsMode, isFalse);
    });

    testWidgets('ProfileSwitcherSheet renderiza perfiles y control parental sin overflow', (tester) async {
      await tester.pumpWidget(
        _wrap(
          Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => ProfileSwitcherSheet.show(ctx),
                child: const Text('Abrir perfiles'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Abrir perfiles'));
      await tester.pumpAndSettle();
      expect(find.text('Perfiles y Control Parental'), findsOneWidget);
      expect(find.text('Principal'), findsOneWidget);
      expect(find.text('Niños'), findsOneWidget);
    });
  });

  group('Pilar 5: Telemetría ligera de errores y Reportar problema', () {
    test('ErrorTelemetryService sanitiza credenciales y limita envíos fatales a 3/sesión', () async {
      var posts = 0;
      String lastBody = '';
      final client = MockClient((req) async {
        posts++;
        lastBody = req.body;
        return http.Response('{"ok":true}', 200);
      });
      ErrorTelemetryService.instance.configureForTest(client: client);

      for (var i = 0; i < 6; i++) {
        ErrorTelemetryService.instance.recordError(
          category: 'mpv_playback',
          error: 'HTTP 403 Bearer superSecretJwt123 password=myPass token=xyz',
          fatal: true,
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ErrorTelemetryService.instance.recentEvents, hasLength(6));
      expect(posts, 3);
      expect(lastBody, isNot(contains('superSecretJwt123')));
      expect(lastBody, isNot(contains('myPass')));
      expect(lastBody, contains('[REDACTED]'));

      final report = ErrorTelemetryService.instance.buildDiagnosticReport(
        userNote: 'Se trabó el canal 12',
      );
      expect(report, contains('Se trabó el canal 12'));
      expect(report, contains('mpv_playback'));
    });

    testWidgets('AboutScreen muestra tarjeta Reportar un problema', (tester) async {
      await tester.pumpWidget(_wrap(const AboutScreen()));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('about-report-problem')),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const ValueKey('about-report-problem')), findsOneWidget);
    });
  });
}
