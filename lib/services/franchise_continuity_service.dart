import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'profile_service.dart';
import 'stream_validator.dart';
import 'vod_catalog_service.dart';

/// Rol narrativo de una película, especial o serie dentro de una misma saga.
enum ContinuityRole {
  mainSeries,
  prequel,
  canonMovie,
  sequel,
  recap,
  movie,
}

/// Elemento relacionado dentro de la continuidad de una franquicia (película
/// canon entre temporadas, precuela, secuela, recopilatoria o serie principal).
@immutable
class FranchiseRelatedEntry {
  final VodItem item;
  final ContinuityRole role;

  /// Temporada tras la cual conviene ver esta película (`0` = antes de T1,
  /// `1` = después de T1, `4` = después de T4, `null` = independiente/paralela).
  final int? afterSeason;

  /// Etiqueta corta sobre la tarjeta (ej. `Canon · Después de T1`).
  final String badgeText;

  /// Encabezado de la tarjeta puente al final de una temporada.
  final String bridgeTitle;

  /// Subtítulo contextual explicando dónde encaja en la historia.
  final String bridgeSubtitle;

  /// Orden cronológico dentro de la saga (menor = antes en la historia).
  final int sortOrder;

  /// Indica si debe mostrarse como tarjeta puente al final de [afterSeason].
  final bool isCanonBridge;

  /// Si es `true`, esta película va justo al terminar la última temporada
  /// disponible de la serie (p. ej. *Castillo Infinito* tras T4 o T5 según
  /// cómo se agrupe el arco del Tren Infinito).
  final bool afterLastSeason;

  const FranchiseRelatedEntry({
    required this.item,
    required this.role,
    required this.badgeText,
    required this.sortOrder,
    this.afterSeason,
    this.bridgeTitle = '',
    this.bridgeSubtitle = '',
    this.isCanonBridge = false,
    this.afterLastSeason = false,
  });

  /// Etiqueta contextual ajustada a la última temporada real de la ficha.
  String effectiveBadgeText({int? maxSeason}) {
    if (afterLastSeason && maxSeason != null && maxSeason > 0) {
      return badgeText.replaceFirst(RegExp(r'T\d+'), 'T$maxSeason');
    }
    return badgeText;
  }

  /// Subtítulo del puente ajustado a la última temporada real de la ficha.
  String effectiveBridgeSubtitle({int? maxSeason}) {
    if (afterLastSeason && maxSeason != null && maxSeason > 0) {
      return bridgeSubtitle.replaceFirst(
        RegExp(r'Temporada\s+\d+'),
        'Temporada $maxSeason',
      );
    }
    return bridgeSubtitle;
  }
}

class _CuratedMovieRule {
  final List<String> titleMarkers;

  /// Si es `true`, el marcador por sí solo identifica la franquicia aunque el
  /// título de la película no repita el nombre de la serie (p. ej. "El Camino"
  /// para Breaking Bad o "Seven Kings Must Die" para The Last Kingdom).
  /// Si es `false` (por defecto), el candidato DEBE contener además la raíz de
  /// la franquicia, evitando falsos positivos (p. ej. "The Last of Us" en Naruto).
  final bool standalone;
  final ContinuityRole role;
  final int? afterSeason;
  final String badgeText;
  final String bridgeTitle;
  final String bridgeSubtitle;
  final int sortOrder;
  final bool isCanonBridge;
  final bool afterLastSeason;

  const _CuratedMovieRule({
    required this.titleMarkers,
    required this.role,
    required this.badgeText,
    required this.sortOrder,
    this.standalone = false,
    this.afterSeason,
    this.bridgeTitle = '',
    this.bridgeSubtitle = '',
    this.isCanonBridge = false,
    this.afterLastSeason = false,
  });

  bool matches(String normTitle) => titleMarkers.any(
        (m) => FranchiseContinuityService._hasPhrase(normTitle, m),
      );
}

class _CuratedFranchise {
  final String id;
  final List<String> rootAliases;
  final List<String> extraSearchQueries;
  final bool isAnime;
  final List<_CuratedMovieRule> movies;

  const _CuratedFranchise({
    required this.id,
    required this.rootAliases,
    required this.isAnime,
    required this.movies,
    this.extraSearchQueries = const [],
  });
}

class _CachedSaga {
  final List<FranchiseRelatedEntry> entries;
  final DateTime expiresAt;
  const _CachedSaga(this.entries, this.expiresAt);
}

/// Motor híbrido de **Continuidad de Franquicias y Sagas** para Inutix TV:
///
/// 1. **Grafo curado canon (0 ms):** conoce el orden exacto entre temporadas y
///    películas de las sagas más vistas (*Kimetsu no Yaiba*, *Jujutsu Kaisen*,
///    *Chainsaw Man*, *My Hero Academia*, *Haikyu!!*, *Spy x Family*,
///    *Attack on Titan*, *Breaking Bad / El Camino*, etc.).
/// 2. **Descubrimiento universal automático:** para cualquier otra serie o
///    película del catálogo detecta títulos de la misma franquicia (locales en
///    0 ms + búsqueda acotada en segundo plano con caché de 30 min), deduplica
///    versiones bilingües y las ordena cronológicamente.
/// 3. **Enlace bidireccional:** en una serie muestra sus películas/especiales
///    con badge de continuidad y tarjeta puente al final de la temporada; en
///    una película muestra la **Serie principal** y el resto de la saga.
class FranchiseContinuityService {
  FranchiseContinuityService._();
  static final FranchiseContinuityService instance =
      FranchiseContinuityService._();

  static const Duration _cacheTtl = Duration(minutes: 30);
  static const int _maxCacheEntries = 60;
  final Map<String, _CachedSaga> _cache = {};
  final Map<String, Future<List<FranchiseRelatedEntry>>> _inFlight = {};
  int _cacheEpoch = 0;

  static const List<_CuratedFranchise> _curatedFranchises = [
    _CuratedFranchise(
      id: 'kimetsu_no_yaiba',
      rootAliases: ['kimetsu no yaiba', 'demon slayer'],
      extraSearchQueries: ['kimetsu no yaiba', 'demon slayer'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['mugen train', 'tren infinito', 'mugen ressha'],
          role: ContinuityRole.canonMovie,
          afterSeason: 1,
          badgeText: 'Canon · Después de T1',
          bridgeTitle: 'Continúa la historia · Película canon',
          bridgeSubtitle: 'Ver después de Temporada 1 y antes de Temporada 2',
          sortOrder: 110,
          isCanonBridge: true,
        ),
        _CuratedMovieRule(
          titleMarkers: [
            'swordsmith village',
            'aldea de los herreros',
            'katanakaji',
          ],
          role: ContinuityRole.recap,
          afterSeason: 2,
          badgeText: 'Especial · T2 → T3',
          bridgeTitle: 'Especial puente entre T2 y T3',
          bridgeSubtitle: 'Cierre de T2 y adelanto del arco de los Herreros',
          sortOrder: 210,
          isCanonBridge: false,
        ),
        _CuratedMovieRule(
          titleMarkers: [
            'hashira training',
            'entrenamiento con los hashira',
            'rumbo al entrenamiento',
            'hashira geiko',
          ],
          role: ContinuityRole.recap,
          afterSeason: 3,
          badgeText: 'Especial · T3 → T4',
          bridgeTitle: 'Especial puente entre T3 y T4',
          bridgeSubtitle: 'Cierre de T3 y arranque del entrenamiento Hashira',
          sortOrder: 310,
          isCanonBridge: false,
        ),
        _CuratedMovieRule(
          titleMarkers: [
            'castillo infinito',
            'fortaleza infinita',
            'infinity castle',
            'mugenjou',
            'mugen jou',
            'akaza sairai',
          ],
          role: ContinuityRole.canonMovie,
          afterSeason: 4,
          afterLastSeason: true,
          badgeText: 'Canon · Después de T4',
          bridgeTitle: 'Continúa la historia · Arco final',
          bridgeSubtitle: 'Secuela directa del final de la Temporada 4',
          sortOrder: 410,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'jujutsu_kaisen',
      rootAliases: ['jujutsu kaisen'],
      extraSearchQueries: ['jujutsu kaisen'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['jujutsu kaisen 0'],
          role: ContinuityRole.prequel,
          afterSeason: 0,
          badgeText: 'Precuela · Antes de T1',
          bridgeTitle: 'Precuela canon · Historia de Yuta Okkotsu',
          bridgeSubtitle: 'Ideal antes de T1 o justo antes de comenzar la T2',
          sortOrder: 10,
          isCanonBridge: false,
        ),
        _CuratedMovieRule(
          titleMarkers: [
            'kaigyoku',
            'gyokusetsu',
            'hidden inventory',
            'premature death',
            'tesoro escondido',
            'tesoro perdido',
          ],
          role: ContinuityRole.recap,
          afterSeason: 2,
          badgeText: 'Recopilatoria · Arco T2',
          bridgeTitle: 'Película recopilatoria del pasado de Gojo',
          bridgeSubtitle: 'Resume el arco inicial de la Temporada 2',
          sortOrder: 205,
          isCanonBridge: false,
        ),
        _CuratedMovieRule(
          titleMarkers: ['ejecucion', 'execution'],
          role: ContinuityRole.canonMovie,
          afterSeason: 2,
          badgeText: 'Especial · T2 → T3',
          bridgeTitle: 'Puente canon entre Temporada 2 y Temporada 3',
          bridgeSubtitle: 'Conecta el Incidente de Shibuya con el Viaje a la Extinción',
          sortOrder: 220,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'chainsaw_man',
      rootAliases: ['chainsaw man'],
      extraSearchQueries: ['chainsaw man'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['reze'],
          role: ContinuityRole.canonMovie,
          afterSeason: 1,
          badgeText: 'Canon · Después de T1',
          bridgeTitle: 'Continúa la historia · Arco de Reze',
          bridgeSubtitle: 'Secuela directa canon tras el final de la Temporada 1',
          sortOrder: 110,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'spy_x_family',
      rootAliases: ['spy x family'],
      extraSearchQueries: ['spy x family'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['code white', 'codigo blanco'],
          role: ContinuityRole.movie,
          afterSeason: 2,
          badgeText: 'Película · Tras T2',
          bridgeTitle: 'Película de la saga · Código Blanco',
          bridgeSubtitle: 'Historia original recomendada tras ver la Temporada 2',
          sortOrder: 210,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'haikyuu',
      rootAliases: ['haikyu', 'haikyuu'],
      extraSearchQueries: ['haikyu'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['basurero', 'dumpster battle', 'gomisuteba'],
          role: ContinuityRole.canonMovie,
          afterSeason: 4,
          badgeText: 'Canon · Después de T4',
          bridgeTitle: 'Continúa la historia · La Batalla del Basurero',
          bridgeSubtitle: 'Secuela directa canon tras la Temporada 4',
          sortOrder: 410,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'attack_on_titan',
      rootAliases: ['attack on titan', 'shingeki no kyojin'],
      extraSearchQueries: ['attack on titan', 'shingeki no kyojin'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['last attack', 'ultimo ataque'],
          role: ContinuityRole.canonMovie,
          afterSeason: 4,
          badgeText: 'Final · Cierre T4',
          bridgeTitle: 'Cierre cinematográfico de la saga',
          bridgeSubtitle: 'Versión película del desenlace de la Temporada Final',
          sortOrder: 420,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'my_hero_academia',
      rootAliases: ['my hero academia', 'boku no hero academia'],
      extraSearchQueries: ['my hero academia', 'boku no hero'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['two heroes', 'dos heroes', 'futari no hero'],
          role: ContinuityRole.movie,
          afterSeason: 2,
          badgeText: 'Película · Entre T2 y T3',
          bridgeTitle: 'Película · Dos Héroes',
          bridgeSubtitle: 'Ocurre entre la Temporada 2 y la Temporada 3',
          sortOrder: 210,
          isCanonBridge: true,
        ),
        _CuratedMovieRule(
          titleMarkers: ['heroes rising', 'despertar de los heroes'],
          role: ContinuityRole.movie,
          afterSeason: 4,
          badgeText: 'Película · Después de T4',
          bridgeTitle: 'Película · El despertar de los héroes',
          bridgeSubtitle: 'Recomendada tras la Temporada 4',
          sortOrder: 410,
          isCanonBridge: true,
        ),
        _CuratedMovieRule(
          titleMarkers: ['world heroes mission', 'mision mundial'],
          role: ContinuityRole.movie,
          afterSeason: 5,
          badgeText: 'Película · Después de T5',
          bridgeTitle: 'Película · Misión Mundial de Héroes',
          bridgeSubtitle: 'Recomendada tras la Temporada 5',
          sortOrder: 510,
          isCanonBridge: true,
        ),
        _CuratedMovieRule(
          titleMarkers: ['you re next', 'youre next', 'ahora es tu turno'],
          role: ContinuityRole.movie,
          afterSeason: 6,
          badgeText: 'Película · Entre T6 y T7',
          bridgeTitle: 'Película · Ahora es tu turno',
          bridgeSubtitle: 'Ubicada entre la Temporada 6 y la Temporada 7',
          sortOrder: 610,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'black_clover',
      rootAliases: ['black clover'],
      extraSearchQueries: ['black clover'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: [
            'espada del rey mago',
            'sword of the wizard king',
            'mahou tei no ken',
          ],
          role: ContinuityRole.movie,
          afterSeason: 1,
          badgeText: 'Película · Tras Ep. 157',
          bridgeTitle: 'Película · La espada del Rey Mago',
          bridgeSubtitle: 'Historia canon paralela recomendada tras la serie',
          sortOrder: 150,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'solo_leveling',
      rootAliases: ['solo leveling', 'ore dake level up na ken'],
      extraSearchQueries: ['solo leveling'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['reawakening', 'segundo despertar'],
          role: ContinuityRole.recap,
          afterSeason: 1,
          badgeText: 'Recopilatoria · T1 → T2',
          bridgeTitle: 'Especial puente · Segundo Despertar',
          bridgeSubtitle: 'Resumen de T1 con adelanto de la Temporada 2',
          sortOrder: 110,
          isCanonBridge: false,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'blue_lock',
      rootAliases: ['blue lock'],
      extraSearchQueries: ['blue lock'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['episode nagi', 'episodio nagi', 'nagi'],
          role: ContinuityRole.prequel,
          afterSeason: 1,
          badgeText: 'Spin-off · Ver tras T1',
          bridgeTitle: 'Película canon · Episodio Nagi',
          bridgeSubtitle: 'La historia de la T1 desde la perspectiva de Nagi',
          sortOrder: 110,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'overlord',
      rootAliases: ['overlord'],
      extraSearchQueries: ['overlord'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['sacred kingdom', 'reino sagrado', 'sei oukoku'],
          role: ContinuityRole.canonMovie,
          afterSeason: 4,
          badgeText: 'Canon · Arco T4',
          bridgeTitle: 'Película canon · El Reino Sagrado',
          bridgeSubtitle: 'Arco intermedio canon de la Temporada 4',
          sortOrder: 410,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'dragon_ball',
      rootAliases: ['dragon ball super', 'dragon ball z', 'dragon ball'],
      extraSearchQueries: ['dragon ball super', 'dragon ball'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['batalla de los dioses', 'battle of gods'],
          role: ContinuityRole.movie,
          badgeText: 'Película · Era Super (2013)',
          sortOrder: 110,
        ),
        _CuratedMovieRule(
          titleMarkers: ['resurreccion de freezer', 'resurrection f'],
          role: ContinuityRole.movie,
          badgeText: 'Película · Era Super (2015)',
          sortOrder: 120,
        ),
        _CuratedMovieRule(
          titleMarkers: ['broly'],
          role: ContinuityRole.canonMovie,
          afterSeason: 1,
          badgeText: 'Canon · Después de Super',
          bridgeTitle: 'Continúa la historia · Dragon Ball Super: Broly',
          bridgeSubtitle: 'Secuela directa canon tras el Torneo del Poder',
          sortOrder: 210,
          isCanonBridge: true,
        ),
        _CuratedMovieRule(
          titleMarkers: ['super hero'],
          role: ContinuityRole.canonMovie,
          afterSeason: 1,
          badgeText: 'Canon · Después de Broly',
          bridgeTitle: 'Continúa la historia · Super Hero',
          bridgeSubtitle: 'Secuela directa canon posterior a Broly',
          sortOrder: 220,
          isCanonBridge: false,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'naruto',
      rootAliases: ['naruto shippuden', 'naruto shippuuden', 'naruto'],
      extraSearchQueries: ['naruto'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['the last'],
          role: ContinuityRole.canonMovie,
          afterSeason: 1,
          badgeText: 'Canon · Epílogo Shippuden',
          bridgeTitle: 'Película canon · The Last',
          bridgeSubtitle: 'Puente canon entre el final de Shippuden y Boruto',
          sortOrder: 310,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'one_piece',
      rootAliases: ['one piece'],
      extraSearchQueries: ['one piece film', 'one piece'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['strong world'],
          role: ContinuityRole.movie,
          badgeText: 'Película · 2009',
          sortOrder: 110,
        ),
        _CuratedMovieRule(
          titleMarkers: ['film z'],
          role: ContinuityRole.movie,
          badgeText: 'Película · 2012',
          sortOrder: 120,
        ),
        _CuratedMovieRule(
          titleMarkers: ['film gold'],
          role: ContinuityRole.movie,
          badgeText: 'Película · 2016',
          sortOrder: 130,
        ),
        _CuratedMovieRule(
          titleMarkers: ['stampede'],
          role: ContinuityRole.movie,
          badgeText: 'Película · 2019',
          sortOrder: 140,
        ),
        _CuratedMovieRule(
          titleMarkers: ['film red'],
          role: ContinuityRole.movie,
          badgeText: 'Película · Saga Wano',
          sortOrder: 150,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'sword_art_online',
      rootAliases: ['sword art online'],
      extraSearchQueries: ['sword art online'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['progressive'],
          role: ContinuityRole.prequel,
          afterSeason: 0,
          badgeText: 'Precuela · Arco Aincrad',
          sortOrder: 20,
        ),
        _CuratedMovieRule(
          titleMarkers: ['ordinal scale'],
          role: ContinuityRole.canonMovie,
          afterSeason: 2,
          badgeText: 'Canon · Entre T2 y T3',
          bridgeTitle: 'Continúa la historia · Ordinal Scale',
          bridgeSubtitle: 'Película canon obligatoria entre Temporada 2 y Alicization (T3)',
          sortOrder: 210,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'made_in_abyss',
      rootAliases: ['made in abyss'],
      extraSearchQueries: ['made in abyss'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['dawn of the deep soul', 'amanecer del alma'],
          role: ContinuityRole.canonMovie,
          afterSeason: 1,
          badgeText: 'Canon · Entre T1 y T2',
          bridgeTitle: 'Continúa la historia · Dawn of the Deep Soul',
          bridgeSubtitle: 'Secuela canon directa entre Temporada 1 y Temporada 2',
          sortOrder: 110,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'konosuba',
      rootAliases: ['konosuba', 'kono subarashii sekai ni shukufuku wo'],
      extraSearchQueries: ['konosuba'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['legend of crimson', 'leyenda carmesi', 'kurenai densetsu'],
          role: ContinuityRole.canonMovie,
          afterSeason: 2,
          badgeText: 'Canon · Entre T2 y T3',
          bridgeTitle: 'Continúa la historia · Legend of Crimson',
          bridgeSubtitle: 'Película canon entre Temporada 2 y Temporada 3',
          sortOrder: 210,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'violet_evergarden',
      rootAliases: ['violet evergarden'],
      extraSearchQueries: ['violet evergarden'],
      isAnime: true,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['eternidad', 'eternity', 'gaiden'],
          role: ContinuityRole.movie,
          afterSeason: 1,
          badgeText: 'Especial · Después de T1',
          sortOrder: 110,
        ),
        _CuratedMovieRule(
          titleMarkers: ['la pelicula', 'the movie'],
          role: ContinuityRole.sequel,
          afterSeason: 1,
          badgeText: 'Canon · Final tras T1',
          bridgeTitle: 'Continúa la historia · Final de la saga',
          bridgeSubtitle: 'Desenlace canon tras el final de la Temporada 1',
          sortOrder: 120,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'breaking_bad',
      rootAliases: ['breaking bad'],
      extraSearchQueries: ['el camino breaking bad', 'breaking bad'],
      isAnime: false,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['el camino', 'camino una pelicula de breaking bad'],
          standalone: true,
          role: ContinuityRole.sequel,
          afterSeason: 5,
          badgeText: 'Secuela · Después de T5',
          bridgeTitle: 'Continúa la historia · El Camino',
          bridgeSubtitle: 'Epílogo oficial de Jesse Pinkman tras el final de la T5',
          sortOrder: 510,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'the_last_kingdom',
      rootAliases: ['the last kingdom', 'el ultimo reino'],
      extraSearchQueries: ['seven kings must die', 'siete reyes deben morir'],
      isAnime: false,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['seven kings must die', 'siete reyes deben morir'],
          standalone: true,
          role: ContinuityRole.sequel,
          afterSeason: 5,
          badgeText: 'Final · Después de T5',
          bridgeTitle: 'Cierre oficial · Siete reyes deben morir',
          bridgeSubtitle: 'Película final que cierra la historia tras la Temporada 5',
          sortOrder: 510,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'luther',
      rootAliases: ['luther'],
      extraSearchQueries: ['luther cae la noche', 'luther fallen sun'],
      isAnime: false,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['fallen sun', 'cae la noche'],
          role: ContinuityRole.sequel,
          afterSeason: 5,
          badgeText: 'Secuela · Después de T5',
          bridgeTitle: 'Continúa la historia · Luther: Cae la noche',
          bridgeSubtitle: 'Película secuela directa tras la Temporada 5',
          sortOrder: 510,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'teen_wolf',
      rootAliases: ['teen wolf', 'lobo adolescente'],
      extraSearchQueries: ['teen wolf'],
      isAnime: false,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['the movie', 'la pelicula'],
          role: ContinuityRole.sequel,
          afterSeason: 6,
          badgeText: 'Secuela · Después de T6',
          bridgeTitle: 'Continúa la historia · Teen Wolf: La película',
          bridgeSubtitle: 'Secuela oficial años después de la Temporada 6',
          sortOrder: 610,
          isCanonBridge: true,
        ),
      ],
    ),
    _CuratedFranchise(
      id: 'peaky_blinders',
      rootAliases: ['peaky blinders'],
      extraSearchQueries: ['peaky blinders'],
      isAnime: false,
      movies: [
        _CuratedMovieRule(
          titleMarkers: ['immortal man', 'hombre inmortal', 'la pelicula', 'the movie'],
          role: ContinuityRole.sequel,
          afterSeason: 6,
          badgeText: 'Secuela · Después de T6',
          bridgeTitle: 'Continúa la historia · Película de Peaky Blinders',
          bridgeSubtitle: 'Continúa los eventos tras el cierre de la Temporada 6',
          sortOrder: 610,
          isCanonBridge: true,
        ),
      ],
    ),
  ];

  /// Obtiene resultados instantáneos (0 ms) desde el caché en memoria y el
  /// catálogo ya cargado, sin tocar red.
  List<FranchiseRelatedEntry> resolveImmediate(
    VodItem target, {
    Iterable<VodItem> extraPool = const [],
  }) {
    final key = _cacheKey(target);
    final cached = _cache[key];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return _filterKids(cached.entries);
    }
    final pool = <VodItem>[
      ...VodCatalogService().cachedAllVod,
      ...extraPool,
    ];
    return _filterKids(resolveFromPool(target, pool));
  }

  /// Resuelve la continuidad completa de la saga (locales + búsqueda acotada
  /// en red con caché de 30 min para descubrir películas que aún no estaban en
  /// memoria). Jamás lanza excepciones ni bloquea la UI.
  Future<List<FranchiseRelatedEntry>> resolveSagaEntries(
    VodItem target, {
    Iterable<VodItem> extraPool = const [],
  }) async {
    if (target.provider == 'inutix_lab' ||
        target.provider == 'stardust' ||
        target.provider == 'huangguo') {
      return const [];
    }
    final key = _cacheKey(target);
    final cached = _cache[key];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return _filterKids(cached.entries);
    }
    final existingFuture = _inFlight[key];
    if (existingFuture != null) {
      return _filterKids(await existingFuture);
    }

    final epoch = _cacheEpoch;
    final future = () async {
      try {
        final localPool = <VodItem>[
          ...VodCatalogService().cachedAllVod,
          ...extraPool,
        ];
        final queries = _buildSearchQueries(target);
        final remotePool = <VodItem>[];
        final catalog = VodCatalogService();
        for (final q in queries.take(2)) {
          try {
            final hits = await catalog
                .search(q)
                .timeout(const Duration(seconds: 6), onTimeout: () => const []);
            remotePool.addAll(hits);
          } catch (_) {}
        }
        final combined = <VodItem>[...remotePool, ...localPool];
        final entries = resolveFromPool(target, combined);
        if (epoch == _cacheEpoch) {
          if (_cache.length >= _maxCacheEntries) {
            _cache.remove(_cache.keys.first);
          }
          _cache[key] = _CachedSaga(
            entries,
            DateTime.now().add(_cacheTtl),
          );
        }
        return entries;
      } catch (e) {
        debugPrint('[FranchiseContinuity] resolve error (${target.title}): $e');
        return resolveFromPool(target, [
          ...VodCatalogService().cachedAllVod,
          ...extraPool,
        ]);
      } finally {
        _inFlight.remove(key);
      }
    }();

    _inFlight[key] = future;
    return _filterKids(await future);
  }

  /// Lógica pura y determinista que construye las entradas de continuidad de
  /// una saga a partir de un pool de [VodItem] (100 % testeable sin red).
  @visibleForTesting
  static List<FranchiseRelatedEntry> resolveFromPool(
    VodItem target,
    Iterable<VodItem> pool,
  ) {
    final targetKey = VodCatalogService.canonicalShowKey(target);
    final targetNorm = _cleanFranchiseBase(target.title);
    if (targetNorm.length < 3) return const [];

    final curated = _matchCuratedFranchise(target);
    final rootVariants = _franchiseRootVariants(target, curated);
    final targetIsLiveAction = _isExplicitLiveAction(target);

    // 1. Filtrar candidatos que realmente pertenecen a la misma franquicia
    //    (misma raíz o regla curada explícita), excluyendo el propio ítem y
    //    evitando mezclar Live Action con Anime.
    final rawMatches = <VodItem>[];
    for (final c in pool) {
      if (c.id == target.id) continue;
      final cKey = VodCatalogService.canonicalShowKey(c);
      if (cKey == targetKey) continue;
      if (_isExplicitLiveAction(c) != targetIsLiveAction) continue;
      if (curated != null && curated.isAnime && c.isSeries && !c.isAnime) {
        // Evita cruzar la serie anime con una adaptación live-action no marcada.
        final yTarget = int.tryParse(target.year.trim());
        final yCand = int.tryParse(c.year.trim());
        if (yTarget != null && yCand != null && (yTarget - yCand).abs() >= 3) {
          continue;
        }
      }
      if (!_belongsToFranchise(
        candidate: c,
        target: target,
        rootVariants: rootVariants,
        curated: curated,
      )) {
        continue;
      }
      // Si el target es una SERIE: queremos sus PELÍCULAS/especiales (no otras
      // temporadas sueltas de la misma serie).
      if (target.isSeries && c.isSeries) continue;
      rawMatches.add(c);
    }

    if (rawMatches.isEmpty) return const [];

    // 2. Deduplicar candidatos bilingües o repetidos entre proveedores usando
    //    el agrupador oficial de VodCatalogService (preserva Lat · Sub y HD).
    final deduped = VodCatalogService.groupByShowStateless(rawMatches)
        .where((c) => VodCatalogService.canonicalShowKey(c) != targetKey)
        .toList();
    if (deduped.isEmpty) return const [];

    // 3. Construir entradas con rol, badge de continuidad y orden cronológico.
    final targetYear = int.tryParse(target.year.trim());
    final entries = <FranchiseRelatedEntry>[];
    final seenCanonKeys = <String>{};

    for (final item in deduped) {
      final cKey = VodCatalogService.canonicalShowKey(item);
      if (!seenCanonKeys.add(cKey)) continue;

      if (!target.isSeries && item.isSeries) {
        // Enlace inverso: desde una película de la saga hacia su serie principal.
        final sCount = item.seasons.length;
        final badge = sCount > 1
            ? 'Serie principal · $sCount Temp.'
            : 'Serie principal';
        entries.add(
          FranchiseRelatedEntry(
            item: item,
            role: ContinuityRole.mainSeries,
            badgeText: badge,
            bridgeTitle: 'Serie principal de la saga',
            bridgeSubtitle: sCount > 1
                ? 'Explora las $sCount temporadas completas'
                : 'Explora todos los capítulos de la serie',
            sortOrder: -100,
            isCanonBridge: false,
          ),
        );
        continue;
      }

      final itemNorm = StreamValidator.normalizeTitle(item.title);
      final matchedRule = _matchMovieRule(curated, itemNorm);
      if (matchedRule != null) {
        entries.add(
          FranchiseRelatedEntry(
            item: item,
            role: matchedRule.role,
            afterSeason: matchedRule.afterSeason,
            badgeText: matchedRule.badgeText,
            bridgeTitle: matchedRule.bridgeTitle,
            bridgeSubtitle: matchedRule.bridgeSubtitle,
            sortOrder: matchedRule.sortOrder,
            isCanonBridge: matchedRule.isCanonBridge,
            afterLastSeason: matchedRule.afterLastSeason,
          ),
        );
        continue;
      }

      // Descubrimiento automático (sin regla curada específica):
      // clasifica por año respecto a la serie y ordena cronológicamente.
      final itemYear = int.tryParse(item.year.trim());
      if (target.isSeries &&
          targetYear != null &&
          itemYear != null &&
          itemYear < targetYear) {
        entries.add(
          FranchiseRelatedEntry(
            item: item,
            role: ContinuityRole.prequel,
            afterSeason: 0,
            badgeText: 'Precuela · $itemYear',
            sortOrder: 50 + (itemYear - 1950).clamp(0, 200),
          ),
        );
      } else {
        final badge = itemYear != null
            ? 'Película · $itemYear'
            : 'Película de la saga';
        final order = itemYear != null
            ? 700 + (itemYear - 1950).clamp(0, 250)
            : 960;
        entries.add(
          FranchiseRelatedEntry(
            item: item,
            role: ContinuityRole.movie,
            badgeText: badge,
            sortOrder: order,
          ),
        );
      }
    }

    entries.sort((a, b) {
      final o = a.sortOrder.compareTo(b.sortOrder);
      if (o != 0) return o;
      final ya = int.tryParse(a.item.year.trim()) ?? 9999;
      final yb = int.tryParse(b.item.year.trim()) ?? 9999;
      if (ya != yb) return ya.compareTo(yb);
      return a.item.title.compareTo(b.item.title);
    });
    return entries;
  }

  /// Devuelve las películas puente canon recomendadas al terminar [seasonNumber].
  static List<FranchiseRelatedEntry> bridgeEntriesForSeason(
    List<FranchiseRelatedEntry> entries,
    int seasonNumber, {
    int? maxSeason,
  }) {
    return entries.where((e) {
      if (!e.isCanonBridge) return false;
      if (e.afterLastSeason && maxSeason != null && maxSeason > 0) {
        return seasonNumber == maxSeason;
      }
      return e.afterSeason == seasonNumber;
    }).toList(growable: false);
  }

  /// Limpia la caché en memoria (p. ej. al pulsar "Recargar catálogo").
  void clearCache() {
    _cacheEpoch++;
    _cache.clear();
    _inFlight.clear();
  }

  List<FranchiseRelatedEntry> _filterKids(List<FranchiseRelatedEntry> list) {
    if (!ProfileService.instance.isKidsMode) return list;
    return list
        .where((e) => !ProfileService.isExplicitAdult(e.item))
        .toList(growable: false);
  }

  static String _cacheKey(VodItem item) =>
      '${VodCatalogService.canonicalShowKey(item)}|${item.isSeries ? "s" : "m"}';

  static bool _isExplicitLiveAction(VodItem it) {
    if (it.isAnime) return false;
    final slug = it.slug.toLowerCase();
    final title = it.title.toLowerCase();
    return RegExp(r'(?:^|[-_/])live(?:$|[-_/]|action)').hasMatch(slug) ||
        title.contains('live action') ||
        title.contains('live-action');
  }

  static _CuratedFranchise? _matchCuratedFranchise(VodItem item) {
    final norm = StreamValidator.normalizeTitle(item.title);
    if (norm.isEmpty) return null;
    for (final f in _curatedFranchises) {
      if (f.rootAliases.any((a) => _hasPhrase(norm, a))) {
        return f;
      }
      if (!item.isSeries &&
          f.movies.any((m) => m.standalone && m.matches(norm))) {
        return f;
      }
    }
    return null;
  }

  static _CuratedMovieRule? _matchMovieRule(
    _CuratedFranchise? franchise,
    String normTitle,
  ) {
    if (franchise == null) return null;
    for (final rule in franchise.movies) {
      if (rule.matches(normTitle)) return rule;
    }
    return null;
  }

  static bool _belongsToFranchise({
    required VodItem candidate,
    required VodItem target,
    required List<String> rootVariants,
    required _CuratedFranchise? curated,
  }) {
    final candNorm = StreamValidator.normalizeTitle(candidate.title);
    if (candNorm.isEmpty) return false;

    // 1. Si hay franquicia curada, aceptar raíz curada o regla standalone
    //    (ej. "El Camino" pertenece a "Breaking Bad" sin repetir el título).
    //    Para evitar falsos positivos como "Woochi: The Demon Slayer" (película
    //    coreana live-action sin relación con Kimetsu), exigir que la raíz
    //    aparezca al inicio del título o que el título incluya un marcador
    //    inequívoco de la saga (p. ej. "kimetsu" o alguna regla curada).
    if (curated != null) {
      final hasCuratedMovieMarker =
          !candidate.isSeries && curated.movies.any((m) => m.matches(candNorm));
      for (final alias in curated.rootAliases) {
        if (!_hasPhrase(candNorm, alias)) continue;
        final startsWithAlias = candNorm.startsWith(alias);
        final hasUnambiguousJapaneseRoot =
            curated.rootAliases.first.length >= 6 &&
                _hasPhrase(candNorm, curated.rootAliases.first);
        if (startsWithAlias ||
            hasUnambiguousJapaneseRoot ||
            hasCuratedMovieMarker) {
          return true;
        }
      }
      if (!candidate.isSeries &&
          curated.movies.any((m) => m.standalone && m.matches(candNorm))) {
        return true;
      }
      // Si el ítem pertenece a una franquicia curada, NO caer a coincidencia
      // genérica con raíces secundarias sueltas (evita "Woochi: The Demon Slayer").
      return false;
    }

    // 2. Descubrimiento universal: el candidato debe contener la frase raíz
    //    completa de la franquicia (mínimo 4 caracteres) con límites de palabra.
    for (final root in rootVariants) {
      if (root.length < 4) continue;
      if (_hasPhrase(candNorm, root)) {
        // Evitar falsos positivos de una sola palabra corta genérica
        // (p. ej. "Dark" coincidiendo con "Dark Matter" en series live-action).
        final isSingleShortWord = !root.contains(' ') && root.length < 7;
        if (isSingleShortWord) {
          final isExactOrColon = candNorm == root ||
              candNorm.startsWith('$root ') &&
                  (candNorm.contains('pelicula') ||
                      candNorm.contains('movie') ||
                      candNorm.contains('film') ||
                      candNorm.contains('0') ||
                      candidate.title.contains(':'));
          if (!isExactOrColon) continue;
        }
        return true;
      }
    }
    return false;
  }

  static bool _hasPhrase(String text, String phrase) {
    if (phrase.isEmpty || !text.contains(phrase)) return false;
    final escaped = RegExp.escape(phrase);
    return RegExp('(?:^|\\s)$escaped(?:\\s|\$)').hasMatch(text);
  }

  static List<String> _franchiseRootVariants(
    VodItem target,
    _CuratedFranchise? curated,
  ) {
    final out = <String>{};
    if (curated != null) {
      out.addAll(curated.rootAliases);
    }
    final base = _cleanFranchiseBase(target.title);
    if (base.length >= 4) {
      out.add(base);
      out.addAll(VodCatalogService.aliasesForQuery(base));
    }
    // Si tiene subtítulo tras ':' o '-', la cabeza suele ser el nombre de la saga
    // (p. ej. "Jujutsu Kaisen: Hidden Inventory" -> "jujutsu kaisen").
    final headRaw = target.title.split(RegExp(r'[:–—]| - ')).first.trim();
    final head = _cleanFranchiseBase(headRaw);
    if (head.length >= 4) {
      out.add(head);
      out.addAll(VodCatalogService.aliasesForQuery(head));
    }
    return out.toList(growable: false);
  }

  static List<String> _buildSearchQueries(VodItem target) {
    final curated = _matchCuratedFranchise(target);
    final queries = <String>[];
    if (curated != null) {
      for (final q in curated.extraSearchQueries) {
        if (!queries.contains(q)) queries.add(q);
      }
    }
    final headRaw = target.title.split(RegExp(r'[:–—]| - ')).first.trim();
    final cleanHead = _cleanFranchiseBase(headRaw);
    if (cleanHead.length >= 3 && !queries.contains(cleanHead)) {
      queries.add(cleanHead);
    }
    for (final alias in VodCatalogService.aliasesForQuery(cleanHead)) {
      if (alias.length >= 3 && !queries.contains(alias)) {
        queries.add(alias);
      }
    }
    return queries;
  }

  static String _cleanFranchiseBase(String rawTitle) {
    var s = StreamValidator.normalizeTitle(rawTitle);
    if (s.isEmpty) return '';
    s = s
        .replaceAll(
          RegExp(
            r'\b(?:the\s+movie|la\s+pelicula|pelicula|movie|film|ova|special|tv|season\s+\d+|temporada\s+\d+|\d+(?:st|nd|rd|th)\s+season|final\s+season|part\s+\d+|parte\s+\d+)\b',
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return s;
  }
}
