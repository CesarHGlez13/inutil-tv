import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/screens/player_screen.dart';
import 'package:tubotv/services/jkanime_service.dart';
import 'package:tubotv/services/my_list_service.dart';
import 'package:tubotv/services/vod_catalog_service.dart';
import 'package:tubotv/services/watch_history.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Catálogo, Idiomas, Temporadas y Deduplicación (Auditoría v3.3.76)', () {
    test('Jujutsu Kaisen 0 y Jujutsu Kaisen 0 Movie se unifican en 1 sola tarjeta Latino/Sub', () {
      const posMovie = VodItem(
        id: 'cp_m_810693',
        title: 'Jujutsu Kaisen 0',
        poster: 'https://img.example/jjk0.jpg',
        genre: 'Película · Latino / Sub',
        isSeries: false,
        isAnime: false,
        provider: 'poseidon',
      );
      const jkMovie = VodItem(
        id: 'jk_jujutsu-kaisen-0-movie',
        title: 'Jujutsu Kaisen 0 Movie',
        poster: 'https://img.example/jjk0_jk.jpg',
        genre: 'Pelicula · Sub Español',
        isSeries: false,
        isAnime: true,
        provider: 'jkanime',
      );

      expect(
        VodCatalogService.canonicalShowKey(posMovie),
        VodCatalogService.canonicalShowKey(jkMovie),
      );
      final out = VodCatalogService.filterAndRankSearchResults(
        [jkMovie, posMovie],
        'jujutsu kaisen',
      );
      expect(out.length, 1);
      expect(out.first.provider, 'poseidon');
      expect(out.first.audioTag, 'Lat · Sub');
    });

    test('Idioma en título (Latino/Sub) no impide agrupar temporadas hermanas', () {
      const t1 = VodItem(
        id: 'jk_jjk',
        title: 'Jujutsu Kaisen (TV)',
        slug: 'jujutsu-kaisen-tv',
        genre: 'Serie · Sub Español',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      const t2Lat = VodItem(
        id: 'sk_jjk_2',
        title: 'Jujutsu Kaisen 2nd Season (Latino)',
        slug: 'jujutsu-kaisen-2',
        genre: 'Anime · Latino / Sub',
        isSeries: true,
        isAnime: true,
        provider: 'serieskao',
      );
      expect(
        VodCatalogService.canonicalShowKey(t1),
        VodCatalogService.canonicalShowKey(t2Lat),
      );
      final grouped = VodCatalogService.groupByShowStateless([t1, t2Lat]);
      expect(grouped.length, 1);
      // JKAnime ganó base pero conservó Latino / Sub de la hermana
      expect(grouped.first.genre.toLowerCase(), contains('latino'));
      expect(grouped.first.audioTag, 'Lat · Sub');
    });

    test('groupedWithSiblingItem asigna temporada no colisionada a arcos con seasonRefs propios (T1, T2, T3)', () {
      const jkT1 = VodItem(
        id: 'jk_jjk_t1',
        title: 'Jujutsu Kaisen (TV)',
        slug: 'jujutsu-kaisen-tv',
        genre: 'Serie · Sub Español',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      const jkT2 = VodItem(
        id: 'jk_jjk_t2',
        title: 'Jujutsu Kaisen 2nd Season',
        slug: 'jujutsu-kaisen-2nd-season',
        genre: 'Serie · Sub Español',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      // T3 llega con su propio seasonRef=1 tras fusionarse con TioAnime
      const jkT3 = VodItem(
        id: 'jk_jjk_t3',
        title: 'Jujutsu Kaisen: Shimetsu Kaiyuu - Zenpen',
        slug: 'jujutsu-kaisen-shimetsu-kaiyuu-zenpen',
        genre: 'Serie · Sub Español',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
        seasonRefs: [
          VodSeasonRef(
            seasonNumber: 1,
            title: 'Jujutsu Kaisen: Shimetsu Kaiyuu - Zenpen',
            slug: 'jujutsu-kaisen-shimetsu-kaiyuu-zenpen',
            provider: 'jkanime',
          ),
        ],
      );
      const skSeries = VodItem(
        id: 'sk_a_jjk',
        title: 'Jujutsu Kaisen',
        slug: 'jujutsu-kaisen',
        year: '2020',
        genre: 'Anime · Latino / Sub',
        isSeries: true,
        isAnime: true,
        provider: 'serieskao',
      );

      final res = VodCatalogService.filterAndRankSearchResults(
        [jkT1, jkT2, jkT3, skSeries],
        'jujutsu kaisen',
      );
      expect(res.length, 1);
      final show = res.first;
      expect(show.seasons, [1, 2, 3]);
      expect(show.seasonRefs.map((r) => r.seasonNumber).toList(), [1, 2, 3]);
      expect(show.audioTag, 'Lat · Sub');
    });

    test('Arcos de TioAnime se pliegan bajo la serie principal y no flotan como duplicados', () {
      const jk = VodItem(
        id: 'jk_kny',
        title: 'Kimetsu no Yaiba',
        slug: 'kimetsu-no-yaiba',
        genre: 'Serie · Sub Español',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      const tioArc = VodItem(
        id: 'tio_kny_yuukaku',
        title: 'Kimetsu no Yaiba: Yuukaku-hen',
        slug: 'kimetsu-no-yaiba-yuukakuhen',
        genre: 'Anime · Sub Español',
        isSeries: true,
        isAnime: true,
        provider: 'tioanime',
      );
      final res = VodCatalogService.filterAndRankSearchResults(
        [jk, tioArc],
        'kimetsu no yaiba',
      );
      expect(res.length, 1);
      expect(res.first.id, 'jk_kny');
    });

    test('Búsqueda sin coincidencias devuelve lista vacía en lugar de catálogo irrelevante', () {
      const item = VodItem(
        id: 'm1',
        title: 'Inception',
        isSeries: false,
        provider: 'poseidon',
      );
      final res = VodCatalogService.filterAndRankSearchResults(
        [item],
        'zzzzxyznomatch',
      );
      expect(res, isEmpty);
    });

    test('mergeAnimeEpisodes preserva secondarySlug/secondaryProvider de JKAnime para T2/T3 Sub', () {
      const jkEps = [
        VodEpisode(
          id: 'jk_t2_1',
          title: 'Jujutsu Kaisen 2nd Season - 1',
          seasonNumber: 2,
          episodeNumber: 1,
          slug: 'jujutsu-kaisen-2nd-season/1',
          provider: 'jkanime',
        ),
      ];
      const skEps = [
        VodEpisode(
          id: 'sk_t2_1',
          title: 'Inventario Oculto',
          seasonNumber: 2,
          episodeNumber: 1,
          slug: 'jujutsu-kaisen/2/1',
          provider: 'serieskao',
        ),
      ];
      final merged = VodCatalogService.mergeAnimeEpisodes(jkEps, skEps);
      expect(merged.length, 1);
      expect(merged.first.provider, 'serieskao');
      expect(merged.first.slug, 'jujutsu-kaisen/2/1');
      expect(merged.first.secondaryProvider, 'jkanime');
      expect(merged.first.secondarySlug, 'jujutsu-kaisen-2nd-season/1');
    });

    test('findSimilarItems prioriza género/formato real y excluye duplicados canónicos', () {
      const target = VodItem(
        id: 'jk_jjk',
        title: 'Jujutsu Kaisen',
        genre: 'Acción, Sobrenatural · Latino / Sub',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      const dupProvider = VodItem(
        id: 'sk_a_jjk',
        title: 'Jujutsu Kaisen',
        genre: 'Acción · Latino / Sub',
        isSeries: true,
        isAnime: true,
        provider: 'serieskao',
      );
      const actionAnime = VodItem(
        id: 'jk_csm',
        title: 'Chainsaw Man',
        genre: 'Acción, Sobrenatural · Sub Español',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      const romanceMovie = VodItem(
        id: 'cp_m_rom',
        title: 'Pride and Prejudice',
        genre: 'Romance, Drama',
        isSeries: false,
        isAnime: false,
        provider: 'poseidon',
      );

      final sim = VodCatalogService.findSimilarItems(
        target,
        [romanceMovie, dupProvider, actionAnime],
        limit: 5,
      );
      expect(sim.any((e) => e.id == 'sk_a_jjk'), isFalse);
      expect(sim.first.id, 'jk_csm');
    });

    test('Chips de Anime no exponen nombre interno de scraper TioAnime', () {
      final labels = JkAnimeService.genres.map((g) => g['label']).toList();
      expect(labels, isNot(contains('TioAnime')));
      expect(labels, contains('Audio Latino'));
    });
  });

  group('Identidad canónica, Perfiles y Reproductor (Auditoría v3.3.76)', () {
    test('MyListService comparte identidad canónica entre proveedores y aísla perfiles', () async {
      SharedPreferences.setMockInitialValues({});
      final myList = MyListService.instance;
      await myList.switchProfile('main');
      await myList.clear();

      const jkItem = VodItem(
        id: 'jk_jujutsu-kaisen-tv',
        title: 'Jujutsu Kaisen (TV)',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      const skItem = VodItem(
        id: 'sk_a_jujutsu-kaisen',
        title: 'Jujutsu Kaisen',
        isSeries: true,
        isAnime: true,
        provider: 'serieskao',
      );

      final added = await myList.toggle(jkItem);
      expect(added, isTrue);
      expect(myList.containsItem(skItem), isTrue);

      // Cambiar a perfil Niños limpia inmediatamente la lista del adulto
      await myList.switchProfile('kids_1');
      expect(myList.items, isEmpty);
      expect(myList.containsItem(jkItem), isFalse);

      // Volver a main restaura la lista
      await myList.switchProfile('main');
      expect(myList.containsItem(skItem), isTrue);
      await myList.clear();
    });

    test('WatchHistory unifica progreso entre proveedores, retira series marcadas vistas y aísla perfiles', () async {
      SharedPreferences.setMockInitialValues({});
      final history = WatchHistory();
      await history.switchProfile('main');
      await history.clear();

      const jkItem = VodItem(
        id: 'jk_jujutsu-kaisen-tv',
        title: 'Jujutsu Kaisen (TV)',
        overview: 'Hechiceros y maldiciones',
        rating: '8.7',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      const skItem = VodItem(
        id: 'sk_a_jujutsu-kaisen',
        title: 'Jujutsu Kaisen',
        isSeries: true,
        isAnime: true,
        provider: 'serieskao',
      );

      await history.record(
        jkItem,
        seasonNumber: 2,
        episodeNumber: 4,
        positionSec: 600,
        durationSec: 1400,
      );
      final foundFromSk = history.progressForItem(skItem);
      expect(foundFromSk, isNotNull);
      expect(foundFromSk!.seasonNumber, 2);
      expect(foundFromSk.episodeNumber, 4);
      expect(foundFromSk.toVodItem().overview, 'Hechiceros y maldiciones');
      expect(history.continueWatchingItems.length, 1);

      // Marcar como vista retira la serie de Seguir viendo
      await history.markFinished(skItem, seasonNumber: 2, episodeNumber: 4);
      expect(history.continueWatchingItems, isEmpty);

      // Cambiar de perfil limpia de inmediato
      await history.record(jkItem, positionSec: 300, durationSec: 1400);
      await history.switchProfile('kids_1');
      expect(history.items, isEmpty);
      await history.switchProfile('main');
      await history.clear();
    });

    test('PlayerScreen.resolveVideoControllerConfig respeta forceSoftwareFallback también en móvil', () {
      final cfg = PlayerScreen.resolveVideoControllerConfig(
        isTv: false,
        hwAcceleration: true,
        forceSoftwareFallback: true,
      );
      expect(cfg.vo, 'gpu');
      expect(cfg.hwdec, 'no');
      expect(cfg.enableHardwareAcceleration, isFalse);
    });
  });
}
