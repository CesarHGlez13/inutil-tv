import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/screens/player_screen.dart';
import 'package:tubotv/services/adult_content_filter.dart';
import 'package:tubotv/services/hls_stream_proxy.dart';
import 'package:tubotv/services/profile_service.dart';
import 'package:tubotv/services/scrub_thumbnail_engine.dart';
import 'package:tubotv/services/serieskao_service.dart';
import 'package:tubotv/services/tmdb_enrichment_service.dart';
import 'package:tubotv/services/vod_catalog_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v3.3.84 Bloque A — Reproductor y ScrubThumbnailEngine', () {
    test('ScrubThumbnailEngine respeta límite LRU de 40 cubetas y lookups', () async {
      final engine = ScrubThumbnailEngine(enabled: false);
      for (var i = 0; i < 50; i++) {
        engine.putCached(i * 10000.0, Uint8List.fromList([i, i + 1]));
      }
      expect(engine.cachedCount, 40);
      // Las primeras 10 cubetas (0..9) fueron expulsadas por LRU
      expect(engine.lookupCached(0), isNull);
      expect(engine.lookupCached(95000), isNull);
      // Cubeta 10 (100s) y 49 (490s) siguen vivas
      expect(engine.lookupCached(100000), isNotNull);
      expect(engine.lookupCached(495000), isNotNull);
      // Lookup con distancia devuelve vecino cercano
      final near = engine.lookupCached(505000, maxBucketDistance: 2);
      expect(near, isNotNull);
      engine.cancelPending();
      await engine.dispose();
      expect(engine.cachedCount, 0);
    });

    test(
      'PlayerScreen.isBenignPlaybackError rechaza errores reales de video y acepta solo subtítulos',
      () {
        expect(
          PlayerScreen.isBenignPlaybackError(
            'Failed to open https://cdn.example.com/subtitles/es.vtt',
          ),
          isTrue,
        );
        expect(
          PlayerScreen.isBenignPlaybackError('Could not load timedtext track'),
          isTrue,
        );
        // Errores fatales de video JAMÁS deben tragarse como benignos
        expect(
          PlayerScreen.isBenignPlaybackError(
            'Failed to open https://cdn.example.com/master.m3u8',
          ),
          isFalse,
        );
        expect(
          PlayerScreen.isBenignPlaybackError(
            'Failed to open http://127.0.0.1:45123/s/1/master.m3u8',
          ),
          isFalse,
        );
        expect(
          PlayerScreen.isBenignPlaybackError('Unsupported video codec HEVC'),
          isFalse,
        );
      },
    );
  });

  group('v3.3.84 Bloque B — Perfil Niños, TMDB ratings y AdultContentFilter', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AdultContentFilter.instance.resetForTest();
      ProfileService.instance.resetForTest();
    });

    test('TmdbEnrichmentService clasifica correctamente certificaciones oficiales', () {
      expect(TmdbEnrichmentService.isAdultCertification('TV-MA'), isTrue);
      expect(TmdbEnrichmentService.isAdultCertification('NC-17'), isTrue);
      expect(TmdbEnrichmentService.isAdultCertification('R'), isTrue);
      expect(TmdbEnrichmentService.isAdultCertification('18+'), isTrue);
      expect(TmdbEnrichmentService.isAdultCertification('C'), isTrue);
      expect(TmdbEnrichmentService.isAdultCertification('D'), isTrue);
      expect(TmdbEnrichmentService.isAdultCertification('PG'), isFalse);
      expect(TmdbEnrichmentService.isAdultCertification('PG-13'), isFalse);
      expect(TmdbEnrichmentService.isAdultCertification('TV-PG'), isFalse);
      expect(TmdbEnrichmentService.isAdultCertification('TV-14'), isFalse);
      expect(TmdbEnrichmentService.isAdultCertification('B-15'), isFalse);

      final certTv = TmdbEnrichmentService.extractOfficialCertification(
        {
          'content_ratings': {
            'results': [
              {'iso_3166_1': 'DE', 'rating': '16'},
              {'iso_3166_1': 'US', 'rating': 'TV-MA'},
            ],
          },
        },
        isSeries: true,
      );
      expect(certTv, 'TV-MA');

      final certMovie = TmdbEnrichmentService.extractOfficialCertification(
        {
          'release_dates': {
            'results': [
              {
                'iso_3166_1': 'US',
                'release_dates': [
                  {'certification': 'R'},
                ],
              },
            ],
          },
        },
        isSeries: false,
      );
      expect(certMovie, 'R');
    });

    test(
      'AdultContentFilter indexa slugs + títulos normalizados, persiste veredictos TMDB y notifica listeners',
      () async {
        var notifications = 0;
        void listener() => notifications++;
        AdultContentFilter.instance.addListener(listener);
        addTearDown(() => AdultContentFilter.instance.removeListener(listener));

        await AdultContentFilter.instance.load();
        AdultContentFilter.instance
            .seedSlugs(['overflow'], titles: ['Overflow']);

        // Semilla bloqueada incluso desde SeriesKao con prefijo sk_a_
        const skCopy = VodItem(
          id: 'sk_a_overflow',
          title: 'Overflow',
          slug: 'sk_a_overflow',
          provider: 'serieskao',
          isSeries: true,
          isAnime: true,
        );
        expect(AdultContentFilter.instance.isAdultSlug(skCopy), isTrue);
        expect(ProfileService.isExplicitAdult(skCopy), isTrue);

        // Veredicto TMDB registrado dinámicamente bloquea la ficha aunque el título no tenga keywords
        const breakingBad = VodItem(
          id: 'pos_bb',
          title: 'Breaking Bad',
          year: '2008',
          slug: 'series/breaking-bad',
          provider: 'poseidon',
          isSeries: true,
        );
        expect(AdultContentFilter.instance.tmdbKidsAllowed(breakingBad), isNull);
        AdultContentFilter.instance
            .recordTmdbVerdict(breakingBad, kidsAllowed: false);
        expect(AdultContentFilter.instance.tmdbKidsAllowed(breakingBad), isFalse);
        expect(ProfileService.isExplicitAdult(breakingBad), isTrue);
        expect(notifications, greaterThan(0));
      },
    );

    test(
      'ProfileService no permite que kidsAllowed=true salte un slug/género explícitamente adulto',
      () {
        const fakeCleanHentai = VodItem(
          id: 'jk_overflow',
          title: 'Overflow',
          slug: 'overflow',
          provider: 'jkanime',
          isSeries: true,
          isAnime: true,
          kidsAllowed: true,
        );
        expect(ProfileService.isExplicitAdult(fakeCleanHentai), isTrue);
        expect(ProfileService.isVodAllowedForKids(fakeCleanHentai), isFalse);
      },
    );
  });

  group('v3.3.84 Bloque C — Temporadas y Capítulos siempre organizados', () {
    test('VodEpisode.parseStrictInt rechaza decimales 12.5 y acepta enteros en String', () {
      expect(VodEpisode.parseStrictInt(12), 12);
      expect(VodEpisode.parseStrictInt('2'), 2);
      expect(VodEpisode.parseStrictInt(' 07 '), 7);
      expect(VodEpisode.parseStrictInt(12.0), 12);
      expect(VodEpisode.parseStrictInt('12.5'), isNull);
      expect(VodEpisode.parseStrictInt(12.5), isNull);
      expect(VodEpisode.parseStrictInt('OVA'), isNull);
      expect(VodEpisode.parseStrictInt(null), isNull);
    });

    test('VodEpisode.normalizeList deduplica conservando metadata rica y ordena', () {
      final raw = [
        const VodEpisode(
          id: 'ep2_plain',
          title: 'Episodio 2',
          episodeNumber: 2,
          seasonNumber: 2,
          slug: 's/2/2',
        ),
        const VodEpisode(
          id: 'ep1_t2',
          title: 'Episodio 1',
          episodeNumber: 1,
          seasonNumber: 2,
          slug: 's/2/1',
        ),
        const VodEpisode(
          id: 'ep2_rich',
          title: 'El despertar',
          episodeNumber: 2,
          seasonNumber: 2,
          thumbnail: 'https://img.example.com/thumb.jpg',
          duration: '45 min',
          slug: 's/2/2',
          secondarySlug: 'jk/2',
          secondaryProvider: 'jkanime',
        ),
        const VodEpisode(
          id: 'ep3_t1',
          title: 'Tercero',
          episodeNumber: 3,
          seasonNumber: 1,
          slug: 's/1/3',
        ),
        const VodEpisode(
          id: 'ep1_t1',
          title: 'Piloto',
          episodeNumber: 1,
          seasonNumber: 1,
          slug: 's/1/1',
        ),
        // Especial T0 debe omitirse cuando existen temporadas >= 1
        const VodEpisode(
          id: 'ep0_t0',
          title: 'Especial',
          episodeNumber: 1,
          seasonNumber: 0,
          slug: 's/0/1',
        ),
      ];
      final norm = VodEpisode.normalizeList(raw);
      expect(norm.map((e) => '${e.seasonNumber}x${e.episodeNumber}').toList(), [
        '1x1',
        '1x3',
        '2x1',
        '2x2',
      ]);
      final ep2 = norm.last;
      expect(ep2.title, 'El despertar');
      expect(ep2.thumbnail, 'https://img.example.com/thumb.jpg');
      expect(ep2.secondarySlug, 'jk/2');
    });

    test(
      'groupedWithSiblingItem y groupByShowStateless compactan centinelas (sin T22/T99) en orden cronológico',
      () {
        const items = [
          VodItem(
            id: 'jk_aot_final',
            title: 'Shingeki no Kyojin: The Final Season',
            year: '2020',
            isSeries: true,
            isAnime: true,
            slug: 'shingeki-no-kyojin-final',
            provider: 'jkanime',
          ),
          VodItem(
            id: 'jk_aot_s3',
            title: 'Shingeki no Kyojin 3rd Season',
            year: '2018',
            isSeries: true,
            isAnime: true,
            slug: 'shingeki-no-kyojin-3',
            provider: 'jkanime',
          ),
          VodItem(
            id: 'jk_aot_s2p2',
            title: 'Shingeki no Kyojin 2nd Season Part 2',
            year: '2017',
            isSeries: true,
            isAnime: true,
            slug: 'shingeki-no-kyojin-2-p2',
            provider: 'jkanime',
          ),
          VodItem(
            id: 'jk_aot_s1',
            title: 'Shingeki no Kyojin',
            year: '2013',
            isSeries: true,
            isAnime: true,
            slug: 'shingeki-no-kyojin',
            provider: 'jkanime',
            kidsAllowed: false,
          ),
          VodItem(
            id: 'jk_aot_s2',
            title: 'Shingeki no Kyojin 2nd Season',
            year: '2017',
            isSeries: true,
            isAnime: true,
            slug: 'shingeki-no-kyojin-2',
            provider: 'jkanime',
          ),
        ];

        final grouped = VodCatalogService.groupByShowStateless(items);
        expect(grouped.length, 1);
        final aot = grouped.first;
        // Sin T22 ni T99: temporadas limpias 1..5
        expect(aot.seasons, [1, 2, 3, 4, 5]);
        expect(
          aot.seasonRefs.map((r) => r.slug).toList(),
          [
            'shingeki-no-kyojin',
            'shingeki-no-kyojin-2',
            'shingeki-no-kyojin-2-p2',
            'shingeki-no-kyojin-3',
            'shingeki-no-kyojin-final',
          ],
        );
        // Preserva kidsAllowed=false tras agrupar
        expect(aot.kidsAllowed, isFalse);
      },
    );

    test('SeriesKaoService.parseEpisodesFromHtml tolera atributos invertidos', () {
      const html = '''
        <a data-episode="2" data-season="1" class="ep"><span class="episode-item__title">Segundo</span></a>
        <a data-season="1" data-episode="1" class="ep"><span class="episode-item__title">Primero</span></a>
        <a data-episode="0" data-season="1" class="ep"><span class="episode-item__title">Invalido</span></a>
      ''';
      final eps = SeriesKaoService.parseEpisodesFromHtml(html, slug: 'demo');
      expect(eps.length, 2);
      expect(eps.map((e) => '${e.seasonNumber}x${e.episodeNumber}').toList(), [
        '1x1',
        '1x2',
      ]);
      expect(eps[0].title, 'Primero');
      expect(eps[1].title, 'Segundo');
    });

    test(
      'mergeAnimeEpisodes evita duplicar cours cuando JKAnime separa T2+T3 y SeriesKao junta T2 de 24 eps',
      () {
        final jkEps = [
          for (var i = 1; i <= 12; i++)
            VodEpisode(
              id: 'jk_1_$i',
              title: 'Episodio $i',
              episodeNumber: i,
              seasonNumber: 1,
              slug: 'show/$i',
              provider: 'jkanime',
            ),
          for (var i = 1; i <= 12; i++)
            VodEpisode(
              id: 'jk_2_$i',
              title: 'Episodio $i',
              episodeNumber: i,
              seasonNumber: 2,
              slug: 'show-2/$i',
              provider: 'jkanime',
            ),
          for (var i = 1; i <= 12; i++)
            VodEpisode(
              id: 'jk_3_$i',
              title: 'Episodio $i',
              episodeNumber: i,
              seasonNumber: 3,
              slug: 'show-3/$i',
              provider: 'jkanime',
            ),
        ];
        final skEps = [
          for (var i = 1; i <= 12; i++)
            VodEpisode(
              id: 'sk_1_$i',
              title: 'Lat T1 Ep $i',
              episodeNumber: i,
              seasonNumber: 1,
              slug: 'show/1/$i',
              provider: 'serieskao',
            ),
          // SeriesKao agrupó T2 + T3 en una sola T2 de 24 capítulos
          for (var i = 1; i <= 24; i++)
            VodEpisode(
              id: 'sk_2_$i',
              title: 'Lat T2 Ep $i',
              episodeNumber: i,
              seasonNumber: 2,
              slug: 'show/2/$i',
              provider: 'serieskao',
            ),
        ];

        final merged = VodCatalogService.mergeAnimeEpisodes(jkEps, skEps);
        final t2 = merged.where((e) => e.seasonNumber == 2).toList();
        final t3 = merged.where((e) => e.seasonNumber == 3).toList();
        // T2 conserva exactamente 12 (no 24!) y T3 conserva los 12 de JKAnime
        expect(t2.length, 12);
        expect(t3.length, 12);
        expect(t2.first.secondarySlug, 'show-2/1');
        expect(t2.first.secondaryProvider, 'jkanime');
      },
    );

    test('VodItem.mergedWith une seasonRefs sin perder referencias previas', () {
      const base = VodItem(
        id: 'jk_demo',
        title: 'Demo',
        isSeries: true,
        isAnime: true,
        seasonRefs: [
          VodSeasonRef(seasonNumber: 1, title: 'T1', slug: 'demo', provider: 'jkanime'),
          VodSeasonRef(seasonNumber: 2, title: 'T2', slug: 'demo-2', provider: 'jkanime'),
        ],
      );
      const other = VodItem(
        id: 'jk_demo',
        title: 'Demo',
        isSeries: true,
        isAnime: true,
        seasonRefs: [
          VodSeasonRef(seasonNumber: 2, title: 'T2', slug: 'demo-2', provider: 'jkanime'),
          VodSeasonRef(seasonNumber: 3, title: 'T3', slug: 'demo-3', provider: 'jkanime'),
        ],
      );
      final merged = base.mergedWith(other);
      expect(merged.seasonRefs.map((r) => r.slug).toList(), [
        'demo',
        'demo-2',
        'demo-3',
      ]);
    });
  });

  group('v3.3.85 — Proxy MP4 sin truncado prematuro y seeks Range 206', () {
    test(
      'HlsStreamProxy._serveMp4 entrega archivo completo sin cortar al tamaño del prefijo precargado',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = prevOverrides);
        // Archivo sintético de 128 KB con cabecera ftyp MP4 válida
        const totalSize = 128 * 1024;
        final payload = Uint8List(totalSize);
        // ISO BMFF ftyp box: size=16, 'ftyp', 'isom'
        payload.setRange(0, 12, [
          0x00, 0x00, 0x00, 0x10,
          0x66, 0x74, 0x79, 0x70,
          0x69, 0x73, 0x6F, 0x6D,
        ]);
        for (var i = 16; i < totalSize; i++) {
          payload[i] = i & 0xFF;
        }

        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));
        upstream.listen((req) async {
          final rh = req.headers.value(HttpHeaders.rangeHeader);
          if (rh != null && rh.startsWith('bytes=')) {
            final parts = rh.substring(6).split('-');
            final start = int.parse(parts[0]);
            final end = parts.length > 1 && parts[1].isNotEmpty
                ? int.parse(parts[1])
                : totalSize - 1;
            final slice = Uint8List.sublistView(payload, start, end + 1);
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers
                .set(HttpHeaders.contentLengthHeader, slice.length);
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/$totalSize',
            );
            req.response.add(slice);
          } else {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers
                .set(HttpHeaders.contentLengthHeader, payload.length);
            req.response.add(payload);
          }
          await req.response.close();
        });

        final reg = await HlsStreamProxy.instance.registerMp4Session(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/movie.mp4',
          tag: 'test_mp4',
        );
        addTearDown(() => HlsStreamProxy.instance.releaseSession(reg.sessionId));

        // Precargar solo los primeros 32 KB (simulando prefijo de 3 MiB en peli de 2 GB)
        final stats = await HlsStreamProxy.instance.preloadMp4Session(
          reg.sessionId,
          maxBytes: 32 * 1024,
        );
        expect(stats.bytesCached, 32 * 1024);

        final client = HttpClient();
        addTearDown(() => client.close(force: true));

        // 1) Petición abierta `bytes=0-`: DEBE devolver TODOS los 128 KB (NO truncar a 32 KB!)
        final reqFull = await client.getUrl(Uri.parse(reg.localUrl));
        reqFull.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
        final resFull = await reqFull.close();
        expect(resFull.statusCode, HttpStatus.partialContent);
        expect(resFull.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
        final fullBytes =
            await resFull.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(fullBytes.length, totalSize);
        expect(fullBytes.last, payload.last);

        // 2) Seek hacia adelante fuera del prefijo (`bytes=90000-100000`): 206 exacto
        final reqSeek = await client.getUrl(Uri.parse(reg.localUrl));
        reqSeek.headers.set(HttpHeaders.rangeHeader, 'bytes=90000-100000');
        final resSeek = await reqSeek.close();
        expect(resSeek.statusCode, HttpStatus.partialContent);
        final seekBytes =
            await resSeek.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(seekBytes.length, 10001);
        expect(seekBytes.first, payload[90000]);
      },
    );
  });
}
