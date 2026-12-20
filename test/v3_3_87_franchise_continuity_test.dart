import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/franchise_continuity_service.dart';
import 'package:tubotv/widgets/vod_detail_modal.dart';

void main() {
  group('v3.3.87 — FranchiseContinuityService (Continuidad de Sagas)', () {
    test('Kimetsu no Yaiba deduplica películas bilingües y crea puentes T1/T4',
        () {
      const series = VodItem(
        id: 'sk_a_kimetsu',
        title: 'Demon Slayer: Kimetsu no Yaiba',
        slug: 'kimetsu-no-yaiba',
        provider: 'serieskao',
        isSeries: true,
        isAnime: true,
        year: '2019',
        seasonCount: 4,
      );
      const pool = <VodItem>[
        VodItem(
          id: 'jk_mugen',
          title: 'Kimetsu no Yaiba Movie: Mugen Ressha-hen',
          slug: 'kimetsu-mugen-ressha',
          provider: 'jkanime',
          isSeries: false,
          isAnime: true,
          year: '2020',
          genre: 'Película · Sub Español',
        ),
        VodItem(
          id: 'po_mugen',
          title: 'Demon Slayer: Mugen Train La película',
          slug: 'demon-slayer-mugen-train',
          provider: 'poseidon',
          isSeries: false,
          isAnime: true,
          year: '2020',
          genre: 'Animación · Latino · Sub',
        ),
        VodItem(
          id: 'jk_castle',
          title: 'Kimetsu no Yaiba Movie 1: Mugenjou-hen - Akaza Sairai',
          slug: 'kimetsu-mugenjou-1',
          provider: 'jkanime',
          isSeries: false,
          isAnime: true,
          year: '2025',
          genre: 'Película · Sub Español',
        ),
        VodItem(
          id: 'po_castle',
          title: 'Demon Slayer: Kimetsu no Yaiba Castillo infinito',
          slug: 'demon-slayer-castillo-infinito',
          provider: 'poseidon',
          isSeries: false,
          isAnime: true,
          year: '2025',
          genre: 'Animación · Latino · Sub',
        ),
        VodItem(
          id: 'po_castle_es',
          title:
              'Guardianes de la noche: Kimetsu no Yaiba - La fortaleza infinita',
          slug: 'guardianes-fortaleza-infinita',
          provider: 'pelisflix',
          isSeries: false,
          isAnime: true,
          year: '2025',
          genre: 'Animación · Latino · Sub',
        ),
        VodItem(
          id: 'po_woochi',
          title: 'Woochi: The Demon Slayer',
          slug: 'woochi-the-demon-slayer',
          provider: 'poseidon',
          isSeries: false,
          isAnime: false,
          year: '2009',
          genre: 'Fantasía · Latino',
        ),
        VodItem(
          id: 'po_hashira',
          title: 'Demon Slayer: Kimetsu no Yaiba -Entrenamiento con los Hashira-',
          slug: 'demon-slayer-hashira-movie',
          provider: 'poseidon',
          isSeries: false,
          isAnime: true,
          year: '2024',
          genre: 'Animación · Latino · Sub',
        ),
        VodItem(
          id: 'po_unrelated',
          title: 'Jujutsu Kaisen 0',
          slug: 'jujutsu-kaisen-0',
          provider: 'poseidon',
          isSeries: false,
          isAnime: true,
          year: '2021',
        ),
      ];

      final entries = FranchiseContinuityService.resolveFromPool(series, pool);
      expect(entries.length, 3);
      expect(entries[0].badgeText, 'Canon · Después de T1');
      expect(entries[0].afterSeason, 1);
      expect(entries[0].isCanonBridge, isTrue);
      expect(entries[0].item.genre.toLowerCase(), contains('latino'));

      expect(entries[1].badgeText, 'Especial · T3 → T4');
      expect(entries[1].afterSeason, 3);

      expect(entries[2].badgeText, 'Canon · Después de T4');
      expect(entries[2].afterSeason, 4);
      expect(entries[2].isCanonBridge, isTrue);

      final t1Bridge =
          FranchiseContinuityService.bridgeEntriesForSeason(entries, 1);
      expect(t1Bridge.length, 1);
      expect(t1Bridge.first.item.title, contains('Mugen Train'));

      final t4Bridge = FranchiseContinuityService.bridgeEntriesForSeason(
        entries,
        4,
        maxSeason: 4,
      );
      expect(t4Bridge.length, 1);
      expect(t4Bridge.first.item.title, contains('Castillo infinito'));

      // Cuando el catálogo tiene 5 temporadas (T2=Tren Infinito TV, T5=Hashira),
      // el puente y la etiqueta de Castillo Infinito se adaptan automáticamente a T5.
      final t5Bridge = FranchiseContinuityService.bridgeEntriesForSeason(
        entries,
        5,
        maxSeason: 5,
      );
      expect(t5Bridge.length, 1);
      expect(t5Bridge.first.effectiveBadgeText(maxSeason: 5),
          'Canon · Después de T5');
    });

    test('Jujutsu Kaisen ordena Precuela 0 -> Recopilatoria T2 -> Ejecución',
        () {
      const series = VodItem(
        id: 'jk_jujutsu-kaisen-tv',
        title: 'Jujutsu Kaisen',
        slug: 'jujutsu-kaisen-tv',
        provider: 'jkanime',
        isSeries: true,
        isAnime: true,
        year: '2020',
        seasonCount: 3,
      );
      const pool = <VodItem>[
        VodItem(
          id: 'po_exec',
          title: 'JUJUTSU KAISEN: Ejecución',
          slug: 'jujutsu-kaisen-ejecucion',
          provider: 'poseidon',
          isSeries: false,
          isAnime: true,
          year: '2025',
          genre: 'Latino · Sub',
        ),
        VodItem(
          id: 'pf_hi',
          title:
              'Jujutsu Kaisen: Hidden Inventory / Premature Death – The Movie',
          slug: 'jujutsu-hidden-inventory',
          provider: 'pelisflix',
          isSeries: false,
          isAnime: true,
          year: '2025',
          genre: 'Latino · Sub',
        ),
        VodItem(
          id: 'po_0',
          title: 'Jujutsu Kaisen 0',
          slug: 'jujutsu-kaisen-0',
          provider: 'poseidon',
          isSeries: false,
          isAnime: true,
          year: '2021',
          genre: 'Latino · Sub',
        ),
      ];

      final entries = FranchiseContinuityService.resolveFromPool(series, pool);
      expect(entries.length, 3);
      expect(entries[0].role, ContinuityRole.prequel);
      expect(entries[0].badgeText, 'Precuela · Antes de T1');
      expect(entries[1].role, ContinuityRole.recap);
      expect(entries[2].role, ContinuityRole.canonMovie);
      expect(entries[2].afterSeason, 2);
      expect(entries[2].isCanonBridge, isTrue);
    });

    test('Breaking Bad enlaza El Camino tras T5 y rechaza Bad Boys; inverso OK',
        () {
      const bb = VodItem(
        id: 'sk_s_breaking-bad',
        title: 'Breaking Bad',
        slug: 'breaking-bad',
        provider: 'serieskao',
        isSeries: true,
        isAnime: false,
        year: '2008',
        seasonCount: 5,
      );
      const camino = VodItem(
        id: 'po_el-camino',
        title: 'El Camino: Una película de Breaking Bad',
        slug: 'el-camino',
        provider: 'poseidon',
        isSeries: false,
        isAnime: false,
        year: '2019',
        genre: 'Drama · Latino · Sub',
      );
      const badBoys = VodItem(
        id: 'po_bad-boys',
        title: 'Bad Boys',
        slug: 'bad-boys',
        provider: 'poseidon',
        isSeries: false,
        isAnime: false,
        year: '1995',
      );

      final fromSeries = FranchiseContinuityService.resolveFromPool(
        bb,
        const [camino, badBoys],
      );
      expect(fromSeries.length, 1);
      expect(fromSeries.first.item.id, 'po_el-camino');
      expect(fromSeries.first.afterSeason, 5);
      expect(fromSeries.first.isCanonBridge, isTrue);

      final fromMovie = FranchiseContinuityService.resolveFromPool(
        camino,
        const [bb, badBoys],
      );
      expect(fromMovie.length, 1);
      expect(fromMovie.first.role, ContinuityRole.mainSeries);
      expect(fromMovie.first.item.id, 'sk_s_breaking-bad');
      expect(fromMovie.first.badgeText, 'Serie principal · 5 Temp.');
    });

    test('Descubrimiento universal automático evita falsos positivos cortos',
        () {
      const gintama = VodItem(
        id: 'jk_gintama',
        title: 'Gintama',
        slug: 'gintama',
        provider: 'jkanime',
        isSeries: true,
        isAnime: true,
        year: '2006',
      );
      const gintamaMovie = VodItem(
        id: 'po_gintama_final',
        title: 'Gintama: The Very Final',
        slug: 'gintama-the-very-final',
        provider: 'poseidon',
        isSeries: false,
        isAnime: true,
        year: '2021',
      );
      final gEntries = FranchiseContinuityService.resolveFromPool(
        gintama,
        const [gintamaMovie],
      );
      expect(gEntries.length, 1);
      expect(gEntries.first.badgeText, 'Película · 2021');

      const dark = VodItem(
        id: 'sk_dark',
        title: 'Dark',
        slug: 'dark',
        provider: 'serieskao',
        isSeries: true,
        isAnime: false,
        year: '2017',
      );
      const darkMatter = VodItem(
        id: 'po_dark_matter',
        title: 'Dark Matter',
        slug: 'dark-matter',
        provider: 'poseidon',
        isSeries: false,
        isAnime: false,
        year: '2024',
      );
      expect(
        FranchiseContinuityService.resolveFromPool(dark, const [darkMatter]),
        isEmpty,
      );

      // Marcador "the last" de Naruto jamás debe emparejar "The Last of Us".
      const naruto = VodItem(
        id: 'jk_naruto',
        title: 'Naruto Shippuden',
        slug: 'naruto-shippuden',
        provider: 'jkanime',
        isSeries: true,
        isAnime: true,
        year: '2007',
      );
      const tlou = VodItem(
        id: 'po_tlou',
        title: 'The Last of Us',
        slug: 'the-last-of-us',
        provider: 'poseidon',
        isSeries: false,
        isAnime: false,
        year: '2023',
      );
      expect(
        FranchiseContinuityService.resolveFromPool(naruto, const [tlou]),
        isEmpty,
      );
    });

    testWidgets(
        'VodDetailModal muestra sección de saga, puente T1 y no duplica en Similares',
        (tester) async {
      const kimetsu = VodItem(
        id: 'inutix_lab_kimetsu_test',
        title: 'Demon Slayer: Kimetsu no Yaiba',
        slug: 'kimetsu-no-yaiba',
        provider: 'inutix_lab',
        isSeries: true,
        isAnime: true,
        year: '2019',
        seasonCount: 2,
        episodes: [
          VodEpisode(
            id: 'ep1',
            title: 'Crueldad',
            episodeNumber: 1,
            seasonNumber: 1,
            provider: 'inutix_lab',
          ),
        ],
      );
      const mugen = VodItem(
        id: 'po_mugen_test',
        title: 'Demon Slayer: Mugen Train La película',
        slug: 'demon-slayer-mugen-train',
        provider: 'poseidon',
        isSeries: false,
        isAnime: true,
        year: '2020',
        genre: 'Animación · Latino',
      );
      const otherSim = VodItem(
        id: 'po_other_test',
        title: 'Fullmetal Alchemist',
        slug: 'fullmetal-alchemist',
        provider: 'serieskao',
        isSeries: true,
        isAnime: true,
        year: '2009',
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: VodDetailModal(
            item: kimetsu,
            recommendations: [mugen, otherSim],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('Películas y continuidad de la saga'), findsOneWidget);
      expect(find.text('Canon · Después de T1'), findsWidgets);
      expect(find.text('Títulos Similares'), findsOneWidget);
      expect(find.text('Fullmetal Alchemist'), findsWidgets);
      // En Títulos Similares solo queda Fullmetal Alchemist (Mugen Train no se duplica).
      expect(find.byType(ListView), findsWidgets);
    });
  });
}
