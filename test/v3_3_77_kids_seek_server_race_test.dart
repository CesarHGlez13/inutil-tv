import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/adult_content_filter.dart';
import 'package:tubotv/services/profile_service.dart';
import 'package:tubotv/services/stream_validator.dart';
import 'package:tubotv/services/jkanime_service.dart';
import 'package:tubotv/services/serieskao_service.dart';
import 'package:tubotv/services/tmdb_enrichment_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Perfil Niños — filtra SOLO contenido para adultos', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      ProfileService.instance.resetForTest();
      await ProfileService.instance.load(force: true);
      await ProfileService.instance.switchProfile('kids');
    });

    test('hentai/ecchi explícito se bloquea; shounen de acción se conserva',
        () {
      // Lo que el usuario NO quiere en Modo Niños: contenido sexual explícito.
      const explicit = [
        VodItem(
          id: 'a1',
          title: 'Overflow',
          genre: 'Serie · Sub Español',
          isAnime: true,
        ),
        VodItem(
          id: 'a3',
          title: 'Redo of Healer',
          genre: 'Serie · Sub Español',
          isAnime: true,
        ),
        VodItem(
          id: 'a5',
          title: 'High School DxD',
          genre: 'Serie · Sub Español',
          isAnime: true,
        ),
        VodItem(
          id: 'a6',
          title: 'Parodia',
          genre: 'Hentai · +18',
          isAnime: true,
        ),
      ];
      for (final it in explicit) {
        expect(ProfileService.isExplicitAdult(it), isTrue, reason: it.title);
      }
      // Shounen de acción / mainstream: NO es contenido para adultos.
      const mainstream = [
        VodItem(
          id: 'k0',
          title: 'Chainsaw Man',
          genre: 'Serie · Sub Español',
          isAnime: true,
        ),
        VodItem(
          id: 'k1',
          title: 'Jujutsu Kaisen',
          genre: 'Serie · Sub Español',
          isAnime: true,
        ),
        VodItem(
          id: 'k2',
          title: 'Pokémon Horizontes',
          genre: 'Serie · Sub Español',
          isAnime: true,
        ),
        VodItem(
          id: 'k3',
          title: 'Doraemon',
          genre: 'Serie · Latino',
          isAnime: true,
        ),
        VodItem(
          id: 'k4',
          title: 'Mi Vecino Totoro',
          genre: 'Película · Sub Español',
          isAnime: true,
        ),
      ];
      for (final it in mainstream) {
        expect(ProfileService.isExplicitAdult(it), isFalse, reason: it.title);
      }
    });

    test('cine/series: el drama y la comedia NO se bloquean por sí solos', () {
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(id: 'c1', title: 'Ted', genre: 'Comedia'),
        ),
        isFalse,
      );
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(id: 'c2', title: 'Oppenheimer', genre: 'Drama'),
        ),
        isFalse,
      );
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(
            id: 'c3',
            title: 'Hotel Transylvania 2',
            genre: 'Animación',
            overview: 'Drácula y su familia de vampiros y monstruos.',
          ),
        ),
        isFalse,
      );
      // Contenido explícito con etiqueta +18 sí se bloquea.
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(id: 'c5', title: 'Fifty Shades', genre: 'Drama · +18'),
        ),
        isTrue,
      );
    });

    test('terror/crimen/suspenso se bloquean por género; acción/familia se conservan',
        () {
      // Género Terror en la etiqueta del catálogo → bloqueado.
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(
              id: 'h1',
              title: 'Fantasmas de Marte',
              genre: 'Acción · Terror · Ciencia ficción'),
        ),
        isTrue,
      );
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(id: 'h2', title: 'Crímenes', genre: 'Crimen · Drama'),
        ),
        isTrue,
      );
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(id: 'h3', title: 'El Encierro', genre: 'Suspenso'),
        ),
        isTrue,
      );
      // La mención de «crimen» en la SINPOSIS no debe bloquear un drama normal.
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(
              id: 'h4',
              title: 'Un Drama',
              genre: 'Drama',
              overview: 'Una historia de crimen y redención.'),
        ),
        isFalse,
      );
      // Acción y familia NO se bloquean.
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(id: 'h5', title: 'Avengers', genre: 'Acción · Aventura'),
        ),
        isFalse,
      );
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(id: 'h6', title: 'Coco', genre: 'Animación · Familia'),
        ),
        isFalse,
      );
    });

    test('la BD de JKAnime (hentai/ecchi) se aplica al filtro', () {
      AdultContentFilter.instance.resetForTest();
      // Simula la BD persistida: slugs de géneros adulto de JKAnime.
      AdultContentFilter.instance.seedSlugs(['overflow', 'skirt-no-naka']);
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(
            id: 'jk_overflow',
            title: 'Overflow',
            slug: 'overflow',
            provider: 'jkanime',
            isAnime: true,
          ),
        ),
        isTrue,
        reason: 'slugs de hentai/ecchi deben bloquearse',
      );
      // Shounen mainstream no está en la BD y NO se bloquea.
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(
            id: 'jk_one-piece',
            title: 'One Piece',
            slug: 'one-piece',
            provider: 'jkanime',
            isAnime: true,
          ),
        ),
        isFalse,
      );
      AdultContentFilter.instance.resetForTest();
    });

    test('la BD de slugs NO se cachea: un slug añadido tras la 1ª evaluación se respeta',
        () {
      AdultContentFilter.instance.resetForTest();
      const item = VodItem(
        id: 'jk_late-bloomer',
        title: 'Late Bloomer',
        slug: 'late-bloomer',
        provider: 'jkanime',
        isAnime: true,
      );
      // 1ª evaluación con la BD aún vacía (cargando en background al arrancar).
      expect(ProfileService.isExplicitAdult(item), isFalse);
      // La BD termina de poblarse después.
      AdultContentFilter.instance.seedSlugs(['late-bloomer']);
      // La MISMA instancia debe bloquearse ahora: la regex se memoiza, pero el
      // lookup de la BD de slugs NO (se refleja en cuanto la BD está lista).
      expect(ProfileService.isExplicitAdult(item), isTrue);
      AdultContentFilter.instance.resetForTest();
    });

    test('calificación de la base de datos (kidsAllowed) decide', () {
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(
            id: 'db_ok',
            title: 'Doraemon',
            genre: 'Serie · Sub Español',
            kidsAllowed: true,
          ),
        ),
        isFalse,
      );
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(
            id: 'db_adult',
            title: 'Pokémon',
            genre: 'Animación',
            kidsAllowed: false,
          ),
        ),
        isTrue,
      );
    });

    test('TV en vivo usa allowlist infantil y chips de género filtrados', () {
      final svc = ProfileService.instance;
      expect(
        svc.isChannelAllowed(
          const Channel(
              id: '1', name: 'Disney Junior', group: 'Infantil', sources: []),
        ),
        isTrue,
      );
      expect(
        svc.isChannelAllowed(
          const Channel(id: '2', name: 'Canal 5', group: 'México', sources: []),
        ),
        isFalse,
      );
      expect(svc.isGenreChipAllowed('Animación'), isTrue);
      expect(svc.isGenreChipAllowed('Familia'), isTrue);
      expect(svc.isGenreChipAllowed('Harem'), isFalse);
      expect(svc.isGenreChipAllowed('Hentai'), isFalse);
    });

    test('perfil adulto no filtra nada', () async {
      await ProfileService.instance.switchProfile('main');
      expect(
        ProfileService.isExplicitAdult(
          const VodItem(id: 'z', title: 'Chainsaw Man', isAnime: true),
        ),
        isFalse,
      );
      expect(ProfileService.instance.isGenreChipAllowed('Seinen'), isTrue);
    });
  });

  group('Géneros reales de los proveedores (base de datos del filtro)', () {
    test('JKAnime parsea los géneros de la ficha (Generos: /genero/...)', () {
      const html =
          'Generos:</span> <a href="https://jkanime.net/genero/accion/">Accion</a>, '
          '<a href="https://jkanime.net/genero/aventura/">Aventura</a>, '
          '<a href="https://jkanime.net/genero/comedia/">Comedia</a> </li>';
      final g = JkAnimeService.parseDetailGenres(html);
      expect(g, contains('Accion'));
      expect(g, contains('Aventura'));
      expect(g, contains('Comedia'));
    });

    test('SeriesKao parsea JSON-LD "genre" y chips detail-hero__genre', () {
      const ld = '{"genre":["Drama","Crimen"],"director":[]}';
      expect(SeriesKaoService.parseDetailGenres(ld), ['Drama', 'Crimen']);
      const chips = '<span class="detail-hero__genre">Familia</span>'
          '<span class="detail-hero__genre">Animación</span>';
      expect(
          SeriesKaoService.parseDetailGenres(chips), ['Familia', 'Animación']);
    });

    test('TMDB parseRichCreditsJson expone genreNames e isAdult', () {
      final c = TmdbEnrichmentService.parseRichCreditsJson(
        {
          'adult': false,
          'genres': [
            {'id': 16, 'name': 'Animación'},
            {'id': 10751, 'name': 'Familia'},
          ],
        },
        isSeries: true,
      );
      expect(c.genreNames, ['Animación', 'Familia']);
      expect(c.isAdult, isFalse);
      final adult = TmdbEnrichmentService.parseRichCreditsJson(
        {'adult': true},
        isSeries: false,
      );
      expect(adult.isAdult, isTrue);
      expect(adult.contentRating, '18+');
    });
  });

  group('ServerRace — arranque en el servidor más rápido', () {
    setUp(ServerRace.resetForTest);
    tearDown(ServerRace.resetForTest);

    test('ordena válidos por velocidad y manda caídos/lentos al final',
        () async {
      ServerRace.probeOverride = (url, headers, timeout) async {
        if (url.contains('lento')) {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return const StreamProbeResult(
            status: StreamValidationStatus.valid,
            latencyMs: 900,
            bytesPerSec: 90 * 1024,
            bytesRead: 49152,
          );
        }
        if (url.contains('caido')) {
          return const StreamProbeResult(
              status: StreamValidationStatus.invalid);
        }
        return const StreamProbeResult(
          status: StreamValidationStatus.valid,
          latencyMs: 120,
          bytesPerSec: 2400 * 1024,
          bytesRead: 49152,
        );
      };
      final order = await ServerRace.rankIndices(
        [
          (url: 'https://lento.example/a.m3u8', headers: const {}, server: ''),
          (url: 'https://caido.example/b.m3u8', headers: const {}, server: ''),
          (url: 'https://rapido.example/c.m3u8', headers: const {}, server: ''),
        ],
        grace: const Duration(milliseconds: 200),
      );
      expect(order.first, 2);
      expect(order.last, 1);
    });

    test('reorderTopGroup nunca mezcla idiomas (Latino no cede ante Sub)',
        () async {
      ServerRace.probeOverride = (url, headers, timeout) async {
        final fast = url.contains('sub-rapido') || url.contains('lat-rapido');
        return StreamProbeResult(
          status: StreamValidationStatus.valid,
          latencyMs: fast ? 80 : 700,
          bytesPerSec: (fast ? 3000 : 150) * 1024,
          bytesRead: 49152,
        );
      };
      final items = [
        ('https://lat-lento.example/1.m3u8', 0),
        ('https://lat-rapido.example/2.m3u8', 0),
        ('https://sub-rapido.example/3.m3u8', 1),
      ];
      final out = await ServerRace.reorderTopGroup<(String, int)>(
        items,
        urlOf: (e) => e.$1,
        headersOf: (_) => const {},
        rankOf: (e) => e.$2,
      );
      expect(out.first.$1, contains('lat-rapido'));
      expect(out[1].$1, contains('lat-lento'));
      expect(out.last.$1, contains('sub-rapido'));
    });

    test('reutiliza mediciones cacheadas sin volver a sondear', () async {
      var calls = 0;
      ServerRace.probeOverride = (url, headers, timeout) async {
        calls++;
        return const StreamProbeResult(
          status: StreamValidationStatus.valid,
          latencyMs: 100,
          bytesPerSec: 1024 * 1024,
          bytesRead: 49152,
        );
      };
      final cands = [
        (
          url: 'https://a.example/x.m3u8',
          headers: const <String, String>{},
          server: ''
        ),
        (
          url: 'https://b.example/y.m3u8',
          headers: const <String, String>{},
          server: ''
        ),
      ];
      await ServerRace.rankIndices(cands);
      final first = calls;
      await ServerRace.rankIndices(cands);
      expect(calls, first, reason: 'la 2ª carrera debe salir de caché (0 ms)');
    });

    test('no mide enlaces locales ni YouTube firmados', () {
      expect(
          ServerRace.isRaceable('http://127.0.0.1:8080/s/abc.m3u8'), isFalse);
      expect(
        ServerRace.isRaceable(
            'https://rr1---sn.googlevideo.com/videoplayback?x'),
        isFalse,
      );
      expect(ServerRace.isRaceable('https://cdn.example/master.m3u8'), isTrue);
    });
  });
}
