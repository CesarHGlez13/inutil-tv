// Auditoría v3.3.76: regression de organización de franquicias en búsqueda.
// - Tarjetas sueltas de temporada (aunque el catálogo las marque isSeries:false)
//   deben plegarse bajo la tarjeta principal de la franquicia.
// - Invariante de emisión: una temporada vieja no puede quedar "En emisión"
//   si la franquicia tiene una hermana más reciente.
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/vod_catalog_service.dart';
import 'package:tubotv/models/models.dart';

VodItem _item(String title,
        {required bool isSeries,
        required String year,
        required bool airing,
        String provider = 'catalogo',
        int eps = 12}) =>
    VodItem(
      id: title,
      title: title,
      isSeries: isSeries,
      isAnime: true,
      year: year,
      isAiring: airing,
      provider: provider,
      episodeCount: eps,
    );

void main() {
  test('fold stray season cards and keep franchise airing (Black Clover case)',
      () {
    final out = VodCatalogService.filterAndRankSearchResults([
      // Catálogo local con T2/T3 mal clasificadas como isSeries:false (el bug).
      _item('Black Clover', isSeries: true, year: '2017', airing: false),
      _item('Black Clover: Season 2',
          isSeries: false, year: '2021', airing: true),
      _item('Black Clover: Season 3',
          isSeries: false, year: '2026', airing: true),
      _item('Black Clover Movie: Sword of the Wizard King',
          isSeries: false, year: '2023', airing: false),
    ], 'black clover');

    final titles = out.map((e) => e.title.toLowerCase()).toList();
    // ignore: avoid_print
    print('FOLD_OUT: $titles');
    expect(titles.where((t) => t.contains('season')).toList(), isEmpty,
        reason: 'las temporadas no deben ser tarjetas propias');
    expect(titles.any((t) => t.contains('movie')), isTrue,
        reason: 'la película debe permanecer separada');
    final main = out.firstWhere((e) => e.title == 'Black Clover');
    // La franquicia sigue en emisión porque su hermana más reciente (T3 2026)
    // lo está; el badge obsoleto de T2 no debe sobrevivir como tarjeta propia.
    expect(main.isAiring, isTrue);
  });

  test('stale airing cleared on strays without franchise root', () {
    final out = VodCatalogService.filterAndRankSearchResults([
      _item('Black Clover: Season 2',
          isSeries: false, year: '2021', airing: true),
      _item('Black Clover: Season 3',
          isSeries: false, year: '2026', airing: true),
    ], 'black clover');
    final s2 = out.firstWhere((e) => e.title.contains('Season 2'));
    final s3 = out.firstWhere((e) => e.title.contains('Season 3'));
    expect(s3.isAiring, isTrue, reason: 'la temporada más reciente se emite');
    expect(s2.isAiring, isFalse, reason: 'T2 2021 obsoleta ⇒ sin badge');
  });
}