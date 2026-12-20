import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/jkanime_service.dart';
import 'package:tubotv/services/playback_quality_and_timing.dart';
import 'package:tubotv/services/series_health_service.dart';
import 'package:tubotv/services/vod_catalog_service.dart';
import 'package:tubotv/services/vod_resolution_cache_service.dart';
import 'package:tubotv/widgets/poster_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v3.3.76 — Edge/Disk VOD Resolution Cache & TV Box 2 GB Guardrails', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      VodResolutionCacheService.instance.resetForTest();
    });

    test('guarda en RAM + Disco y sobrevive a un reinicio en frío', () async {
      const movie = VodItem(
        id: 'm_chicas',
        title: 'Las chicas no lloran',
        year: '2026',
      );
      const sources = [
        StreamSource(
          url: 'https://cdn.example.com/hls/chicas/master.m3u8',
          quality: '1080p',
          server: 'poseidon',
          headers: {'Referer': 'https://cdn.example.com/'},
        ),
      ];

      await VodResolutionCacheService.instance.save(movie, sources);

      // Simular reinicio en frío limpiando solo RAM (mismo SharedPreferences).
      VodResolutionCacheService.instance.resetForTest();
      VodResolutionCacheService.instance.probeOverride = (_) async => true;

      final restored = await VodResolutionCacheService.instance.lookup(movie);
      expect(restored, isNotNull);
      expect(restored!.first.url, sources.first.url);
      expect(restored.first.server, 'poseidon');
    });

    test('invalida caché local al cambiar de red (Wi-Fi <-> Datos)', () async {
      const movie = VodItem(id: 'm_1', title: 'Clayface', year: '2026');
      const sources = [
        StreamSource(url: 'https://cdn.example.com/clayface.m3u8'),
      ];
      await VodResolutionCacheService.instance.save(movie, sources);
      await VodResolutionCacheService.instance.invalidateLocal();

      final hit = await VodResolutionCacheService.instance.lookup(movie);
      expect(hit, isNull);
    });

    test('regla anti-SSRF bloquea HTTP, loopback y redes privadas RFC1918', () {
      expect(
        VodResolutionCacheService.isShareablePublicStreamUrl(
          'https://cdn.example.com/stream.m3u8',
        ),
        isTrue,
      );
      expect(
        VodResolutionCacheService.isShareablePublicStreamUrl(
          'http://cdn.example.com/stream.m3u8',
        ),
        isFalse,
      );
      expect(
        VodResolutionCacheService.isShareablePublicStreamUrl(
          'https://127.0.0.1/stream.m3u8',
        ),
        isFalse,
      );
      expect(
        VodResolutionCacheService.isShareablePublicStreamUrl(
          'https://192.168.100.27/stream.m3u8',
        ),
        isFalse,
      );
      expect(
        VodResolutionCacheService.isShareablePublicStreamUrl(
          'https://10.0.0.1/stream.m3u8',
        ),
        isFalse,
      );
      expect(
        VodResolutionCacheService.isShareablePublicStreamUrl(
          'https://172.16.4.2/stream.m3u8',
        ),
        isFalse,
      );
    });

    test('perfil TV Box 2 GB calibra colchón anti-underrun y seek en RAM', () {
      final props = PlaybackQualityAndTiming.buildMpvProps(
        isCellular: false,
        isTv: true,
        isVod: true,
        ultraBuffer: true,
        audioNormalize: true,
      );
      expect(props['demuxer-max-bytes'], '36MiB');
      expect(props['demuxer-max-back-bytes'], '12MiB');
      expect(props['audio-buffer'], '1.0');
      expect(props['cache-pause-wait'], '2.0');
      expect(props['demuxer-seekable-cache'], 'yes');
      expect(props['vd-lavc-threads'], '2');
      expect(props['hr-seek'], 'no');
    });

    test('catálogo de anime prioriza En Emisión y distingue Part 2 de Part 1', () {
      expect(JkAnimeService.genres.first['path'], 'estado:emision');
      expect(JkAnimeService.genres.first['label'], 'En Emisión');
      final s2p1 = VodCatalogService.extractSeasonNumber(
        'Yozakura-san Chi no Daisakusen 2nd Season',
      );
      final s2p2 = VodCatalogService.extractSeasonNumber(
        'Yozakura-san Chi no Daisakusen 2nd Season Part 2',
      );
      expect(s2p2, greaterThan(s2p1));
    });

    test(
      'búsqueda Black Clover unifica serie+anime, fusiona T2 En Emisión, dedupea película y elimina ruido',
      () {
        const skSeries = VodItem(
          id: 'sk_bc',
          title: 'Black Clover',
          poster: 'https://img.example.com/bc_sk.jpg',
          year: '2017',
          isSeries: true,
          isAnime: true,
          slug: 'black-clover',
          provider: 'serieskao',
        );
        const posSeries = VodItem(
          id: 'pos_bc',
          title: 'Black Clover',
          poster: 'https://img.example.com/bc_pos.jpg',
          year: '2017',
          isSeries: true,
          isAnime: false,
          slug: 'black-clover',
          provider: 'poseidon',
        );
        const jkS1 = VodItem(
          id: 'jk_black-clover-tv',
          title: 'Black Clover (TV)',
          poster: 'https://img.example.com/bc_jk1.jpg',
          isSeries: true,
          isAnime: true,
          slug: 'black-clover-tv',
          provider: 'jkanime',
        );
        const jkS2 = VodItem(
          id: 'jk_black-clover-2nd-season',
          title: 'Black Clover 2nd Season',
          poster: 'https://img.example.com/bc_jk2.jpg',
          isSeries: true,
          isAnime: true,
          slug: 'black-clover-2nd-season',
          provider: 'jkanime',
          isAiring: true,
        );
        const jkMovie = VodItem(
          id: 'jk_black-clover-mahou-tei-no-ken',
          title: 'Black Clover: Mahou Tei no Ken',
          poster: 'https://img.example.com/bc_mov_jk.jpg',
          isSeries: false,
          isAnime: true,
          slug: 'black-clover-mahou-tei-no-ken',
          provider: 'jkanime',
        );
        const posMovie = VodItem(
          id: 'pos_bc_mov',
          title: 'Black Clover: Mahou Tei no Ken',
          poster: 'https://img.example.com/bc_mov_pos.jpg',
          isSeries: false,
          isAnime: false,
          slug: 'black-clover-mahou-tei-no-ken',
          provider: 'poseidon',
        );
        const tioMovieMisclassified = VodItem(
          id: 'tio_black-clover-mahou-tei-no-ken',
          title: 'Black Clover: Mahou Tei no Ken',
          poster: 'https://img.example.com/bc_mov_tio.jpg',
          isSeries: true,
          isAnime: true,
          slug: 'black-clover-mahou-tei-no-ken',
          provider: 'tioanime',
        );
        const garbage1 = VodItem(
          id: 'pos_ba',
          title: 'Black Adam',
          poster: 'https://img.example.com/ba.jpg',
          isSeries: false,
          provider: 'poseidon',
        );
        const garbage2 = VodItem(
          id: 'pos_tn',
          title: 'El teléfono negro',
          poster: 'https://img.example.com/tn.jpg',
          isSeries: false,
          provider: 'poseidon',
        );

        final results = VodCatalogService.filterAndRankSearchResults(
          [
            posMovie,
            garbage1,
            skSeries,
            posSeries,
            jkMovie,
            tioMovieMisclassified,
            jkS1,
            jkS2,
            garbage2,
          ],
          'black clover',
        );

        expect(results.length, 2);
        expect(results.first.title, 'Black Clover');
        expect(results.first.isSeries, isTrue);
        expect(results.first.isAnime, isTrue);
        expect(results.first.isAiring, isTrue);
        expect(results.first.seasonCount, greaterThanOrEqualTo(2));
        expect(
          results.first.seasonRefs.any(
            (r) =>
                r.provider == 'jkanime' &&
                r.slug == 'black-clover-2nd-season',
          ),
          isTrue,
        );
        expect(results[1].title, 'Black Clover: Mahou Tei no Ken');
        expect(results[1].isSeries, isFalse);

        // SeriesHealthService.filterAndRankItems(preserveOrder: true) no desordena relevancia.
        SeriesHealthService.instance.resetForTest();
        final preserved = SeriesHealthService.instance.filterAndRankItems(
          results,
          preserveOrder: true,
        );
        expect(preserved.first.title, 'Black Clover');
      },
    );

    test('JkAnimeService clasifica Pelicula vs Serie y estado En emision', () {
      expect(JkAnimeService.isMovieType('Pelicula'), isTrue);
      expect(JkAnimeService.isMovieType('Película'), isTrue);
      expect(JkAnimeService.isMovieType('Serie'), isFalse);
      expect(JkAnimeService.isAiringStatus('currently'), isTrue);
      expect(JkAnimeService.isAiringStatus('', 'En emision'), isTrue);
      expect(JkAnimeService.isAiringStatus('finished', 'Concluido'), isFalse);
    });

    testWidgets('PosterCard muestra badge EMISIÓN solo cuando isAiring es true',
        (tester) async {
      const airingItem = VodItem(
        id: 'jk_bc2',
        title: 'Black Clover',
        poster: '',
        isSeries: true,
        isAnime: true,
        isAiring: true,
        seasonCount: 2,
      );
      const finishedItem = VodItem(
        id: 'jk_fmab',
        title: 'Fullmetal Alchemist',
        poster: '',
        isSeries: true,
        isAnime: true,
        isAiring: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: Row(
              children: [
                SizedBox(
                  width: 130,
                  height: 230,
                  child: PosterCard(
                    item: airingItem,
                    width: 130,
                    height: 185,
                    onTap: () {},
                  ),
                ),
                SizedBox(
                  width: 130,
                  height: 230,
                  child: PosterCard(
                    item: finishedItem,
                    width: 130,
                    height: 185,
                    onTap: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('EMISIÓN'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('VodEpisode.sanitizeEpisodeTitle limpia duplicados/prefijos sin cortar Maomao', () {
      expect(
        VodEpisode.sanitizeEpisodeTitle('Episodio 23Episodio 23', 23),
        'Episodio 23',
      );
      expect(
        VodEpisode.sanitizeEpisodeTitle('Black Clover 2nd Season - 11', 11),
        'Episodio 11',
      );
      expect(
        VodEpisode.sanitizeEpisodeTitle('One Piece 1', 1),
        'Episodio 1',
      );
      expect(VodEpisode.sanitizeEpisodeTitle('Maomao', 1), 'Maomao');
      expect(VodEpisode.sanitizeEpisodeTitle('Asta y Yuno', 1), 'Asta y Yuno');
      expect(
        VodEpisode.sanitizeEpisodeTitle('El corazón del demonio', 8),
        'El corazón del demonio',
      );
    });

    test('mergeAnimeEpisodes conserva 11/11 al corriente y superpone Latino en 1..8', () {
      final jkEps = [
        for (var i = 1; i <= 11; i++)
          VodEpisode(
            id: 'jk_bc2_$i',
            title: 'Black Clover 2nd Season - $i',
            episodeNumber: i,
            seasonNumber: 2,
            slug: 'black-clover-2nd-season/$i',
            provider: 'jkanime',
          ),
      ];
      final skEps = [
        for (var i = 1; i <= 8; i++)
          VodEpisode(
            id: 'sk_bc2_$i',
            title: i == 1
                ? 'Comienza la guerra'
                : (i == 8 ? 'El corazón del demonio' : 'Cap $i'),
            episodeNumber: i,
            seasonNumber: 2,
            slug: 'black-clover/2/$i',
            provider: 'serieskao',
          ),
      ];

      final merged = VodCatalogService.mergeAnimeEpisodes(jkEps, skEps);
      expect(merged.length, 11);
      expect(merged.first.provider, 'serieskao');
      expect(merged.first.title, 'Comienza la guerra');
      expect(merged[7].provider, 'serieskao');
      expect(merged[7].title, 'El corazón del demonio');
      expect(merged[8].provider, 'jkanime');
      expect(merged[8].title, 'Episodio 9');
      expect(merged.last.provider, 'jkanime');
      expect(merged.last.episodeNumber, 11);
      expect(merged.last.title, 'Episodio 11');
    });

    test('One Piece Live Action (2023) y One Piece Anime (1999) jamás colisionan', () {
      const liveAction = VodItem(
        id: 'sk_s_one-piece-live',
        title: 'One Piece',
        poster: 'https://img.example.com/op_live.jpg',
        year: '2023',
        isSeries: true,
        isAnime: false,
        slug: 'one-piece-live',
        provider: 'serieskao',
      );
      const anime = VodItem(
        id: 'jk_one-piece',
        title: 'One Piece',
        poster: 'https://img.example.com/op_anime.jpg',
        year: '1999',
        isSeries: true,
        isAnime: true,
        isAiring: true,
        slug: 'one-piece',
        provider: 'jkanime',
      );

      final grouped = VodCatalogService.groupByShowStateless([liveAction, anime]);
      expect(grouped.length, 2);
      expect(grouped.any((it) => it.isAnime && it.isAiring), isTrue);
      expect(grouped.any((it) => !it.isAnime && it.slug == 'one-piece-live'), isTrue);
    });

    test('isSameFranchiseSeason acepta secuelas y rechaza spin-offs (Boruto/Vigilante)', () {
      expect(
        JkAnimeService.isSameFranchiseSeason(
          'Black Clover (TV)',
          'Black Clover 2nd Season',
        ),
        isTrue,
      );
      expect(
        JkAnimeService.isSameFranchiseSeason(
          'Jujutsu Kaisen (TV)',
          'Jujutsu Kaisen: Shimetsu Kaiyuu - Zenpen',
        ),
        isTrue,
      );
      expect(
        JkAnimeService.isSameFranchiseSeason(
          'Kimetsu no Yaiba',
          'Kimetsu no Yaiba: Yuukaku-hen',
        ),
        isTrue,
      );
      expect(
        JkAnimeService.isSameFranchiseSeason(
          'Naruto',
          'Boruto: Naruto Next Generations',
        ),
        isFalse,
      );
      expect(
        JkAnimeService.isSameFranchiseSeason(
          'Boku no Hero Academia',
          'Vigilante: Boku no Hero Academia Illegals',
        ),
        isFalse,
      );
    });

    test('alias bilingües unifican Interstellar/Deadpool y pliegan arcos de JJK', () {
      expect(VodCatalogService.aliasesForQuery('interstellar'), contains('interestelar'));
      expect(VodCatalogService.aliasesForQuery('demon slayer'), contains('kimetsu no yaiba'));

      const dwPos = VodItem(
        id: 'pos_dw',
        title: 'Deadpool & Wolverine',
        poster: 'https://img.example.com/dw1.jpg',
        isSeries: false,
        provider: 'poseidon',
      );
      const dwPf = VodItem(
        id: 'pf_dw',
        title: 'Deadpool y Lobezno - Deadpool 3',
        poster: 'https://img.example.com/dw2.jpg',
        isSeries: false,
        provider: 'pelisflix',
      );
      final dwMerged = VodCatalogService.filterAndRankSearchResults(
        [dwPos, dwPf],
        'deadpool',
      );
      expect(dwMerged.length, 1);
      expect(dwMerged.first.provider, 'poseidon');

      const jjkRoot = VodItem(
        id: 'jk_jjk',
        title: 'Jujutsu Kaisen',
        poster: 'https://img.example.com/jjk1.jpg',
        isSeries: true,
        isAnime: true,
        slug: 'jujutsu-kaisen-tv',
        provider: 'jkanime',
      );
      const jjkArc = VodItem(
        id: 'jk_jjk_s3',
        title: 'Jujutsu Kaisen: Shimetsu Kaiyuu - Zenpen',
        poster: 'https://img.example.com/jjk3.jpg',
        isSeries: true,
        isAnime: true,
        slug: 'jujutsu-kaisen-shimetsu-kaiyuu-zenpen',
        provider: 'jkanime',
      );
      final jjkResults = VodCatalogService.filterAndRankSearchResults(
        [jjkRoot, jjkArc],
        'jujutsu kaisen',
      );
      expect(jjkResults.length, 1);
      expect(jjkResults.first.seasonCount, greaterThanOrEqualTo(2));
    });
  });
}
