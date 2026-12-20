/// Modelos de datos de Xuper TV: canales IPTV México, Películas y Series VOD.
library models;

/// Una pista de subtítulos asociada a un stream (WebVTT de VOE/Pluto o HLS renditions).
class SubtitleSource {
  final String url;
  final String label;
  final String language;

  const SubtitleSource({
    required this.url,
    this.label = '',
    this.language = 'es',
  });

  Map<String, dynamic> toJson() =>
      {'url': url, 'label': label, 'language': language};

  factory SubtitleSource.fromJson(Map<String, dynamic> j) => SubtitleSource(
        url: j['url'] as String? ?? '',
        label: j['label'] as String? ?? '',
        language: j['language'] as String? ?? 'es',
      );
}

/// Una fuente de reproducción individual (un feed de un canal o un item de lista).
class StreamSource {
  final String url;
  final String quality;

  /// Cabeceras HTTP necesarias para el stream (User-Agent / Referer).
  final Map<String, String> headers;

  /// Pistas de subtítulos disponibles para esta fuente.
  final List<SubtitleSource> subtitles;

  /// Proveedor/origen del enlace (voe, nupload, pluto, jkanime...) para mostrarlo en el reproductor.
  final String server;

  const StreamSource({
    required this.url,
    this.quality = '',
    this.headers = const {},
    this.subtitles = const [],
    this.server = '',
  });

  Map<String, dynamic> toJson() => {
        'url': url,
        'quality': quality,
        'headers': headers,
        'server': server,
        'subtitles': subtitles.map((s) => s.toJson()).toList(),
      };

  factory StreamSource.fromJson(Map<String, dynamic> j) => StreamSource(
        url: j['url'] as String? ?? '',
        quality: j['quality'] as String? ?? '',
        headers: (j['headers'] as Map?)?.cast<String, String>() ?? const {},
        server: j['server'] as String? ?? '',
        subtitles: (j['subtitles'] as List?)
                ?.map((s) => SubtitleSource.fromJson(s as Map<String, dynamic>))
                .toList() ??
            const [],
      );
}

/// Canal de TV (México, Deportes, Cine, Abierta o Internacional).
class Channel {
  final String id;
  final String name;
  final String logo;
  final String group; // categoría (p. ej. '🇲🇽 México Abierta', '⚽ Deportes')
  final String country;
  final bool nsfw;
  final List<StreamSource> sources;

  const Channel({
    required this.id,
    required this.name,
    this.logo = '',
    this.group = '',
    this.country = '',
    this.nsfw = false,
    this.sources = const [],
  });

  String get primaryUrl => sources.isEmpty ? '' : sources.first.url;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'logo': logo,
        'group': group,
        'country': country,
        'nsfw': nsfw,
        'sources': sources.map((s) => s.toJson()).toList(),
      };

  factory Channel.fromJson(Map<String, dynamic> j) => Channel(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        logo: j['logo'] as String? ?? '',
        group: j['group'] as String? ?? 'General',
        country: j['country'] as String? ?? '',
        nsfw: j['nsfw'] as bool? ?? false,
        sources: (j['sources'] as List?)
                ?.map((s) => StreamSource.fromJson(s as Map<String, dynamic>))
                .toList() ??
            const [],
      );
}

/// Episodio individual de una Serie o Anime
class VodEpisode {
  final String id;
  final String title;
  final int episodeNumber;
  final int seasonNumber;
  final String overview;
  final String duration;
  final String thumbnail;
  final List<StreamSource> sources;

  /// Slug interno del proveedor (p. ej. `dexter-1x1` en PelisFlix o `dragon-ball-z/7` en JKAnime).
  final String slug;

  /// Proveedor de la fuente: 'pelisflix' | 'pluto' | 'jkanime' | 'xuper'.
  final String provider;

  /// Slug/proveedor secundario preservado al superponer doblaje (p. ej.
  /// `jujutsu-kaisen-2nd-season/1` de JKAnime cuando el episodio primario es
  /// `serieskao`), permitiendo cambiar entre Español Latino y Original (Sub)
  /// sin perder la temporada exacta.
  final String secondarySlug;
  final String secondaryProvider;

  const VodEpisode({
    required this.id,
    required this.title,
    required this.episodeNumber,
    this.seasonNumber = 1,
    this.overview = '',
    this.duration = '',
    this.thumbnail = '',
    this.sources = const [],
    this.slug = '',
    this.provider = '',
    this.secondarySlug = '',
    this.secondaryProvider = '',
  });

  String get primaryUrl => sources.isEmpty ? '' : sources.first.url;

  /// Limpia títulos sucios/redundantes de scrapers:
  /// - Duplicados de SeriesKao (`"Episodio 23Episodio 23"` -> `"Episodio 23"`).
  /// - Prefijos repetitivos de JKAnime (`"Black Clover 2nd Season - 11"` o
  ///   `"One Piece 1"` -> `"Episodio 11"` / `"Episodio 1"`).
  /// Conserva intactos títulos descriptivos reales (`"Asta y Yuno"`,
  /// `"Comienza la guerra"`, `"Ryomen Sukuna"`).
  static String sanitizeEpisodeTitle(String raw, int episodeNumber) {
    var t = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.isEmpty) return 'Episodio $episodeNumber';

    // 1. Mitad exactamente duplicada de scraper ("Episodio 23Episodio 23",
    //    "Capitulo 5Capitulo 5") — exigir >= 7 chars por mitad o prefijo de
    //    episodio para no recortar nombres propios como "Maomao".
    if (t.length >= 14 && t.length.isEven) {
      final half = t.length ~/ 2;
      if (t.substring(0, half).toLowerCase() ==
          t.substring(half).toLowerCase()) {
        t = t.substring(0, half).trim();
      }
    }
    // También duplicado separado por espacio ("Episodio 23 Episodio 23")
    final dupEp = RegExp(
      r'^(?:episodio|cap[ií]tulo|ep\.?)\s*(\d+)\s+(?:episodio|cap[ií]tulo|ep\.?)\s*\1$',
      caseSensitive: false,
    ).firstMatch(t);
    if (dupEp != null) {
      return 'Episodio ${dupEp.group(1)}';
    }

    // 2. Patrón genérico de JKAnime: "<Nombre del anime> - <N>" o "<Nombre> <N>"
    final jkDash = RegExp(
      r'^.+\s*[-–—]\s*0*' + '$episodeNumber' + r'\s*$',
    );
    if (jkDash.hasMatch(t)) {
      return 'Episodio $episodeNumber';
    }
    final jkBareNum = RegExp(
      r'^(?!episodio\b|cap[ií]tulo\b|parte\b).+\s+0*' +
          '$episodeNumber' +
          r'\s*$',
      caseSensitive: false,
    );
    // Solo si termina en el número exacto del episodio tras el título del show
    // (ej. "One Piece 1", "Black Clover (TV) 12"), no títulos como "Parte 2".
    if (jkBareNum.hasMatch(t) &&
        !RegExp(
                r'\b(parte|act|acto|fase|round|nivel)\s+' +
                    '$episodeNumber' +
                    r'$',
                caseSensitive: false)
            .hasMatch(t)) {
      return 'Episodio $episodeNumber';
    }

    return t.isEmpty ? 'Episodio $episodeNumber' : t;
  }

  /// Parsea estrictamente un entero desde int/num/String rechazando decimales
  /// como `"12.5"` (especiales/recaps) para que jamás colapsen al episodio 1.
  static int? parseStrictInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is double) {
      if (!value.isFinite || value != value.truncateToDouble()) return null;
      return value.toInt();
    }
    final s = value.toString().trim();
    if (s.isEmpty) return null;
    if (!RegExp(r'^-?\d+$').hasMatch(s)) return null;
    return int.tryParse(s);
  }

  static bool _isGenericTitle(String title) {
    final t = title.trim().toLowerCase();
    if (t.isEmpty) return true;
    return RegExp(r'^(?:episodio|cap[ií]tulo|ep\.?)\s*\d+$').hasMatch(t);
  }

  /// Normaliza, deduplica (conservando la metadata más rica por `T#E`) y ordena
  /// estrictamente ascendente por `(seasonNumber, episodeNumber)`.
  static List<VodEpisode> normalizeList(Iterable<VodEpisode> raw) {
    final items = raw.toList();
    if (items.isEmpty) return const [];
    final hasPositiveSeason = items.any((e) => e.seasonNumber > 0);
    final hasPositiveEp = items.any((e) => e.episodeNumber > 0);

    final byKey = <String, VodEpisode>{};
    for (final ep in items) {
      if (hasPositiveSeason && ep.seasonNumber <= 0) continue;
      if (hasPositiveEp && ep.episodeNumber <= 0) continue;
      final key = '${ep.seasonNumber}#${ep.episodeNumber}';
      final prev = byKey[key];
      if (prev == null) {
        byKey[key] = ep;
      } else {
        final prevTitle = prev.displayTitle;
        final curTitle = ep.displayTitle;
        final bestTitle = !_isGenericTitle(prevTitle)
            ? prev.title
            : (!_isGenericTitle(curTitle) ? ep.title : prev.title);
        byKey[key] = VodEpisode(
          id: prev.id.isNotEmpty ? prev.id : ep.id,
          title: bestTitle,
          episodeNumber: prev.episodeNumber,
          seasonNumber: prev.seasonNumber,
          overview: prev.overview.isNotEmpty ? prev.overview : ep.overview,
          duration: prev.duration.isNotEmpty ? prev.duration : ep.duration,
          thumbnail: prev.thumbnail.isNotEmpty ? prev.thumbnail : ep.thumbnail,
          sources: prev.sources.isNotEmpty ? prev.sources : ep.sources,
          slug: prev.slug.isNotEmpty ? prev.slug : ep.slug,
          provider: prev.provider.isNotEmpty ? prev.provider : ep.provider,
          secondarySlug: prev.secondarySlug.isNotEmpty
              ? prev.secondarySlug
              : ep.secondarySlug,
          secondaryProvider: prev.secondaryProvider.isNotEmpty
              ? prev.secondaryProvider
              : ep.secondaryProvider,
        );
      }
    }

    final out = byKey.values.toList()
      ..sort((a, b) {
        final s = a.seasonNumber.compareTo(b.seasonNumber);
        return s != 0 ? s : a.episodeNumber.compareTo(b.episodeNumber);
      });
    return out;
  }

  /// Título listo para pintar en UI (saneado incluso para datos en caché).
  String get displayTitle => sanitizeEpisodeTitle(title, episodeNumber);

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'episodeNumber': episodeNumber,
        'seasonNumber': seasonNumber,
        'overview': overview,
        'duration': duration,
        'thumbnail': thumbnail,
        'slug': slug,
        'provider': provider,
        if (secondarySlug.isNotEmpty) 'secondarySlug': secondarySlug,
        if (secondaryProvider.isNotEmpty)
          'secondaryProvider': secondaryProvider,
        'sources': sources.map((s) => s.toJson()).toList(),
      };

  factory VodEpisode.fromJson(Map<String, dynamic> j) => VodEpisode(
        id: j['id'] as String? ?? '',
        title: j['title'] as String? ?? '',
        episodeNumber: j['episodeNumber'] as int? ?? 1,
        seasonNumber: j['seasonNumber'] as int? ?? 1,
        overview: j['overview'] as String? ?? '',
        duration: j['duration'] as String? ?? '',
        thumbnail: j['thumbnail'] as String? ?? '',
        slug: j['slug'] as String? ?? '',
        provider: j['provider'] as String? ?? '',
        secondarySlug: j['secondarySlug'] as String? ?? '',
        secondaryProvider: j['secondaryProvider'] as String? ?? '',
        sources: (j['sources'] as List?)
                ?.map((s) => StreamSource.fromJson(s as Map<String, dynamic>))
                .toList() ??
            const [],
      );
}

/// Referencia a una temporada agrupada bajo un mismo título (p. ej. JKAnime
/// separa cada temporada en su propio slug: `kaijuu-8-gou` y
/// `kaijuu-8-gou-2nd-season`). Permite unificar todas las temporadas en una
/// sola tarjeta y resolver episodios por temporada al abrir la ficha.
class VodSeasonRef {
  final int seasonNumber;
  final String title;
  final String slug;
  final String provider;

  const VodSeasonRef({
    required this.seasonNumber,
    required this.title,
    required this.slug,
    this.provider = '',
  });

  Map<String, dynamic> toJson() => {
        'seasonNumber': seasonNumber,
        'title': title,
        'slug': slug,
        'provider': provider,
      };

  factory VodSeasonRef.fromJson(Map<String, dynamic> j) => VodSeasonRef(
        seasonNumber: (j['seasonNumber'] as num?)?.toInt() ?? 1,
        title: j['title'] as String? ?? '',
        slug: j['slug'] as String? ?? '',
        provider: j['provider'] as String? ?? '',
      );
}

/// Contenido VOD (Película, Serie o Anime estilo Xuper / Netflix).
class VodItem {
  final String id;
  final String title;
  final String poster;
  final String backdrop;
  final String overview;
  final String year;
  final String genre;
  final String rating;
  final String duration;
  final bool isSeries;
  final bool isAnime;
  final List<StreamSource> sources;
  final List<VodEpisode> episodes;

  /// Slug interno del proveedor (p. ej. `el-gran-hotel-budapest` en PelisFlix).
  final String slug;

  /// Proveedor primario del catálogo: 'pelisflix' | 'pluto' | 'jkanime' | 'xuper'.
  final String provider;

  /// Calidad real informada por el proveedor (720p / 1080p) para el badge del grid.
  final String quality;

  /// Totales conocidos por el proveedor (0 = desconocido).
  final int seasonCount;
  final int episodeCount;

  /// Ruta/parámetro de género del proveedor para búsquedas y filtros server-side.
  final String genrePath;

  /// Referencias de temporadas agrupadas (cuando un proveedor lista cada
  /// temporada como una entrada independiente con su propio slug).
  final List<VodSeasonRef> seasonRefs;

  /// Stills reales de «momentos destacados» (TMDB `w300`) que alimentan el
  /// canvas en vivo estilo Spotify de [LiveCanvasPreview] (v3.3.18). Los elige
  /// de forma determinista `VodCatalogService.pickHighlightStills` a partir de
  /// los stills ya resueltos por el relleno cruzado de v3.3.17; vacío => el
  /// canvas cae en el arte generado (`DynamicPosterCanvas`).
  final List<String> highlightStills;

  /// URL del logo oficial en PNG transparente (v3.3.28 estilo Crunchyroll).
  /// Resuelto vía [TitleLogoService] sobre TMDB o Fanart.tv.
  final String titleLogo;

  /// `true` cuando el anime/serie está actualmente en emisión (ej. temporada
  /// semanal activa en JKAnime / proveedor oficial).
  final bool isAiring;

  /// Calificación de contenido de la base de datos (TMDB `adult` + géneros del
  /// proveedor) resuelta en la ficha. `null` = aún desconocida; `true` = apta
  /// para el Perfil Niños; `false` = para adultos. El filtro fail-closed de
  /// [ProfileService] la prioriza sobre las etiquetas de catálogo cuando está
  /// disponible, para que el catálogo infantil no quede vacío.
  final bool? kidsAllowed;

  const VodItem({
    required this.id,
    required this.title,
    this.poster = '',
    this.backdrop = '',
    this.overview = '',
    this.year = '',
    this.genre = '',
    this.rating = '8.0',
    this.duration = '',
    this.isSeries = false,
    this.isAnime = false,
    this.sources = const [],
    this.episodes = const [],
    this.slug = '',
    this.provider = '',
    this.quality = '',
    this.seasonCount = 0,
    this.episodeCount = 0,
    this.genrePath = '',
    this.seasonRefs = const [],
    this.highlightStills = const [],
    this.titleLogo = '',
    this.isAiring = false,
    this.kidsAllowed,
  });

  /// Clave de orden cronológico para números de temporada que pueden traer
  /// centinelas codificados por `extractSeasonNumber`:
  /// - `s >= 1000` => `(base, part)` (ej. `1022` = T2 Parte 2 -> `(2, 2)`,
  ///   ordenando entre T2 `(2, 0)` y T3 `(3, 0)`).
  /// - `s == 99 || s == 999` => `(999, 0)` ("Final Season", siempre al final).
  /// - Resto (`1..98`) => `(s, 0)`.
  static (int, int) seasonChronoOrder(int s) {
    if (s >= 1000) {
      final rem = s - 1000;
      return (rem ~/ 10, rem % 10);
    }
    if (s == 99 || s == 999) return (999, 0);
    return (s, 0);
  }

  static int compareSeasonChrono(int a, int b) {
    final ca = seasonChronoOrder(a);
    final cb = seasonChronoOrder(b);
    final p = ca.$1.compareTo(cb.$1);
    return p != 0 ? p : ca.$2.compareTo(cb.$2);
  }

  static String _normSeasonSlug(String slug) => slug
      .trim()
      .toLowerCase()
      .replaceFirst(RegExp(r'^(?:jk_|sk_s_|sk_a_|tio_)'), '');

  static bool _isSentinelSeason(int s) => s >= 99;

  List<int> get seasons {
    final s = <int>{
      for (final e in episodes)
        if (e.seasonNumber > 0 && !_isSentinelSeason(e.seasonNumber))
          e.seasonNumber,
      for (final r in seasonRefs)
        if (r.seasonNumber > 0 && !_isSentinelSeason(r.seasonNumber))
          r.seasonNumber,
    };
    if (s.isEmpty) {
      // Si solo había centinelas, mapearlos a 1..N en lugar de mostrar T99.
      final rawCount = <int>{
        for (final e in episodes)
          if (e.seasonNumber > 0) e.seasonNumber,
        for (final r in seasonRefs)
          if (r.seasonNumber > 0) r.seasonNumber,
      }.length;
      final fallbackCount =
          rawCount > 0 ? rawCount : (seasonCount < 1 ? 1 : seasonCount);
      return [for (var i = 1; i <= fallbackCount; i++) i];
    }
    final list = s.toList()..sort();
    // No fabricar temporadas fantasma a partir de un `seasonCount` inflado si ya
    // tenemos episodios o referencias de temporada reales cargadas.
    if (episodes.isEmpty &&
        seasonRefs.isEmpty &&
        list.length == 1 &&
        seasonCount > 1) {
      return [for (var i = 1; i <= seasonCount; i++) i];
    }
    return list;
  }

  /// Etiqueta corta de una temporada agrupada si el proveedor la nombró distinto.
  String? seasonLabelFor(int season) {
    for (final r in seasonRefs) {
      if (r.seasonNumber == season && r.title.isNotEmpty) return r.title;
    }
    return null;
  }

  List<VodEpisode> episodesForSeason(int season) =>
      VodEpisode.normalizeList(episodes.where((e) => e.seasonNumber == season));

  /// Agrupa entradas hermanas del MISMO show (una por temporada en el
  /// proveedor) bajo [this]: conserva la identidad de la base y UNE los
  /// episodios de las hermanas (dedupe por temporada#episodio). Base
  /// inmutable; devuelve una copia. (No confundir con [mergedWith], que
  /// reemplaza listas en lugar de unirlas.)
  VodItem groupedWithSeasonSiblings(List<VodEpisode> siblingEpisodes) {
    if (siblingEpisodes.isEmpty) return this;
    final merged = VodEpisode.normalizeList([...episodes, ...siblingEpisodes]);
    final seasonsSet = <int>{
      for (final e in merged) e.seasonNumber,
      for (final r in seasonRefs) r.seasonNumber,
      if (seasonCount > 0 && merged.isEmpty && seasonRefs.isEmpty)
        ...List.generate(seasonCount, (i) => i + 1),
    }..remove(0);
    return VodItem(
      id: id,
      title: title,
      poster: poster,
      backdrop: backdrop,
      overview: overview,
      year: year,
      genre: genre,
      rating: rating,
      duration: duration,
      isSeries: isSeries,
      isAnime: isAnime,
      sources: sources,
      episodes: merged,
      slug: slug,
      provider: provider,
      quality: quality,
      seasonCount: seasonsSet.length > 1 ? seasonsSet.length : seasonCount,
      episodeCount: merged.length > episodeCount ? merged.length : episodeCount,
      genrePath: genrePath,
      seasonRefs: seasonRefs,
      highlightStills: highlightStills.isNotEmpty
          ? highlightStills
          : selectHighlightStills(merged),
      titleLogo: titleLogo,
      isAiring: isAiring,
      kidsAllowed: kidsAllowed,
    );
  }

  /// Agrupa una entrada hermana completa ([sibling], p. ej. "Kaijuu 8-gou 2nd Season")
  /// bajo [this] preservando tanto los episodios ya cargados como las referencias
  /// de slug por temporada ([seasonRefs]) para carga diferida en el modal.
  VodItem groupedWithSiblingItem(
    VodItem sibling, {
    required int baseSeasonNumber,
    required int siblingSeasonNumber,
  }) {
    final refsByNormSlug = <String, VodSeasonRef>{};
    if (seasonRefs.isNotEmpty) {
      for (final r in seasonRefs) {
        final k = _normSeasonSlug(r.slug);
        if (k.isNotEmpty) refsByNormSlug[k] = r;
      }
    } else if (slug.isNotEmpty) {
      final k = _normSeasonSlug(slug);
      if (k.isNotEmpty) {
        refsByNormSlug[k] = VodSeasonRef(
          seasonNumber: baseSeasonNumber < 1 ? 1 : baseSeasonNumber,
          title: title,
          slug: slug,
          provider: provider,
        );
      }
    }

    final sameProvider = provider.isEmpty ||
        sibling.provider.isEmpty ||
        sibling.provider == provider;
    // Si una entrada hermana viene de JKAnime con temporadas adicionales/en
    // emisión (ej. Black Clover 2nd Season), conservamos sus seasonRefs aunque
    // la tarjeta base provenga de SeriesKao para poder suplementarlas al abrir.
    final keepSiblingRefs = sameProvider ||
        (sibling.provider == 'jkanime' &&
            (sibling.isAiring ||
                compareSeasonChrono(siblingSeasonNumber, baseSeasonNumber) >
                    0));

    var resolvedSiblingSeason =
        siblingSeasonNumber < 1 ? 1 : siblingSeasonNumber;

    if (keepSiblingRefs) {
      if (sibling.seasonRefs.isNotEmpty) {
        for (final r in sibling.seasonRefs) {
          final k = _normSeasonSlug(r.slug);
          if (k.isNotEmpty &&
              (sameProvider
                  ? (r.provider.isEmpty || r.provider == provider)
                  : r.provider == 'jkanime') &&
              !refsByNormSlug.containsKey(k)) {
            final usedSeasons =
                refsByNormSlug.values.map((e) => e.seasonNumber).toSet();
            var assignedSeason = r.seasonNumber;
            if (assignedSeason <= 1 && siblingSeasonNumber > 1) {
              assignedSeason = siblingSeasonNumber;
            }
            if (assignedSeason < 1) assignedSeason = 1;
            while (usedSeasons.contains(assignedSeason)) {
              assignedSeason++;
            }
            refsByNormSlug[k] = VodSeasonRef(
              seasonNumber: assignedSeason,
              title: r.title,
              slug: r.slug,
              provider: r.provider,
            );
          }
        }
      } else if (sibling.slug.isNotEmpty) {
        final k = _normSeasonSlug(sibling.slug);
        if (k.isNotEmpty && !refsByNormSlug.containsKey(k)) {
          var assignedSeason = resolvedSiblingSeason;
          final usedSeasons =
              refsByNormSlug.values.map((r) => r.seasonNumber).toSet();
          while (usedSeasons.contains(assignedSeason)) {
            assignedSeason++;
          }
          resolvedSiblingSeason = assignedSeason;
          refsByNormSlug[k] = VodSeasonRef(
            seasonNumber: assignedSeason,
            title: sibling.title,
            slug: sibling.slug,
            provider: sibling.provider,
          );
        }
      }
    }

    var mergedRefs = refsByNormSlug.values.toList()
      ..sort((a, b) => compareSeasonChrono(a.seasonNumber, b.seasonNumber));

    // Re-etiquetar episodios de la hermana con su número de temporada si venían en T1
    final siblingEps = sibling.episodes.map((e) {
      if (e.seasonNumber == 1 && resolvedSiblingSeason > 1) {
        return VodEpisode(
          id: e.id,
          title: e.title,
          episodeNumber: e.episodeNumber,
          seasonNumber: resolvedSiblingSeason,
          overview: e.overview,
          duration: e.duration,
          thumbnail: e.thumbnail,
          sources: e.sources,
          slug: e.slug,
          provider: e.provider,
          secondarySlug: e.secondarySlug,
          secondaryProvider: e.secondaryProvider,
        );
      }
      return e;
    }).toList();

    var withEps = groupedWithSeasonSiblings(siblingEps);

    // Compactar centinelas (p. ej. 99 "Final Season" o 1022 "2nd Season Part 2")
    // a números consecutivos limpios 1..N respetando el orden cronológico,
    // evitando que la UI muestre jamás "Temporada 22" o "Temporada 99".
    final hasSentinel = mergedRefs.any((r) => _isSentinelSeason(r.seasonNumber)) ||
        withEps.episodes.any((e) => _isSentinelSeason(e.seasonNumber));
    if (hasSentinel) {
      final distinctSeasons = <int>{
        for (final r in mergedRefs)
          if (r.seasonNumber > 0) r.seasonNumber,
        for (final e in withEps.episodes)
          if (e.seasonNumber > 0) e.seasonNumber,
      }.toList()
        ..sort(compareSeasonChrono);
      final remap = <int, int>{
        for (var i = 0; i < distinctSeasons.length; i++)
          distinctSeasons[i]: i + 1,
      };
      mergedRefs = [
        for (final r in mergedRefs)
          VodSeasonRef(
            seasonNumber: remap[r.seasonNumber] ?? r.seasonNumber,
            title: r.title,
            slug: r.slug,
            provider: r.provider,
          ),
      ]..sort((a, b) => a.seasonNumber.compareTo(b.seasonNumber));
      final remappedEps = VodEpisode.normalizeList([
        for (final e in withEps.episodes)
          VodEpisode(
            id: e.id,
            title: e.title,
            episodeNumber: e.episodeNumber,
            seasonNumber: remap[e.seasonNumber] ?? e.seasonNumber,
            overview: e.overview,
            duration: e.duration,
            thumbnail: e.thumbnail,
            sources: e.sources,
            slug: e.slug,
            provider: e.provider,
            secondarySlug: e.secondarySlug,
            secondaryProvider: e.secondaryProvider,
          ),
      ]);
      withEps = withEps.copyWith(episodes: remappedEps);
    }

    final totalSeasons = {
      ...withEps.seasons,
      for (final r in mergedRefs) r.seasonNumber,
    }..remove(0);

    final cleanBaseTitle = withEps.title.endsWith('(TV)') &&
            sibling.title.isNotEmpty &&
            !sibling.title.endsWith('(TV)') &&
            sibling.title.length <= withEps.title.length
        ? sibling.title
        : withEps.title;

    // Preservar disponibilidad real de idiomas al fusionar proveedores:
    // si la base es JKAnime ("Sub Español") pero una hermana trae "Latino",
    // reflejar "Latino / Sub" en vez de ocultarlo.
    String mergedGenre =
        withEps.genre.isNotEmpty ? withEps.genre : sibling.genre;
    final baseG = withEps.genre.toLowerCase();
    final sibG = sibling.genre.toLowerCase();
    if (!baseG.contains('latino') && sibG.contains('latino')) {
      final prefix = withEps.genre.split('·').first.trim();
      final cleanPrefix = prefix.isNotEmpty
          ? prefix
          : (withEps.isAnime
              ? 'Anime'
              : (withEps.isSeries ? 'Serie' : 'Película'));
      mergedGenre = '$cleanPrefix · Latino / Sub';
    }

    // Combinar kidsAllowed de forma conservadora: si cualquiera está marcado
    // como adulto (false), prevalece false.
    final bool? mergedKidsAllowed =
        (withEps.kidsAllowed == false || sibling.kidsAllowed == false)
            ? false
            : (withEps.kidsAllowed ?? sibling.kidsAllowed);

    return VodItem(
      id: withEps.id,
      title: cleanBaseTitle,
      poster: withEps.poster.isNotEmpty ? withEps.poster : sibling.poster,
      backdrop:
          withEps.backdrop.isNotEmpty ? withEps.backdrop : sibling.backdrop,
      overview:
          withEps.overview.isNotEmpty ? withEps.overview : sibling.overview,
      year: withEps.year.isNotEmpty ? withEps.year : sibling.year,
      genre: mergedGenre,
      rating: withEps.rating.isNotEmpty ? withEps.rating : sibling.rating,
      duration:
          withEps.duration.isNotEmpty ? withEps.duration : sibling.duration,
      isSeries: withEps.isSeries || sibling.isSeries,
      isAnime: withEps.isAnime || sibling.isAnime,
      sources: withEps.sources.isNotEmpty ? withEps.sources : sibling.sources,
      episodes: withEps.episodes,
      slug: withEps.slug,
      provider: withEps.provider,
      quality: withEps.quality.isNotEmpty ? withEps.quality : sibling.quality,
      seasonCount: totalSeasons.length > withEps.seasonCount
          ? totalSeasons.length
          : withEps.seasonCount,
      episodeCount: withEps.episodeCount,
      genrePath:
          withEps.genrePath.isNotEmpty ? withEps.genrePath : sibling.genrePath,
      seasonRefs: mergedRefs,
      highlightStills: withEps.highlightStills,
      titleLogo:
          withEps.titleLogo.isNotEmpty ? withEps.titleLogo : sibling.titleLogo,
      isAiring: withEps.isAiring || sibling.isAiring,
      kidsAllowed: mergedKidsAllowed,
    );
  }

  /// Une referencias de temporada de dos objetos sin descartar ninguna por
  /// longitud de lista, deduplicando por slug normalizado.
  static List<VodSeasonRef> _unionSeasonRefs(
    List<VodSeasonRef> a,
    List<VodSeasonRef> b,
  ) {
    if (a.isEmpty) return b;
    if (b.isEmpty) return a;
    final bySlug = <String, VodSeasonRef>{};
    for (final r in a) {
      final k = _normSeasonSlug(r.slug);
      if (k.isNotEmpty) bySlug[k] = r;
    }
    for (final r in b) {
      final k = _normSeasonSlug(r.slug);
      if (k.isEmpty) continue;
      if (!bySlug.containsKey(k)) {
        final used = bySlug.values.map((e) => e.seasonNumber).toSet();
        var sNum = r.seasonNumber < 1 ? 1 : r.seasonNumber;
        while (used.contains(sNum)) {
          sNum++;
        }
        bySlug[k] = VodSeasonRef(
          seasonNumber: sNum,
          title: r.title,
          slug: r.slug,
          provider: r.provider,
        );
      }
    }
    return bySlug.values.toList()
      ..sort((x, y) => compareSeasonChrono(x.seasonNumber, y.seasonNumber));
  }

  /// Copia con los campos no vacíos de [other] (para fusionar detalle diferido).
  VodItem mergedWith(VodItem other) {
    final mergedEps = other.episodes.isNotEmpty
        ? VodEpisode.normalizeList(other.episodes)
        : VodEpisode.normalizeList(episodes);
    final mergedRefs = _unionSeasonRefs(seasonRefs, other.seasonRefs);
    return VodItem(
      id: id,
      title: other.title.isNotEmpty ? other.title : title,
      poster: other.poster.isNotEmpty ? other.poster : poster,
      backdrop: other.backdrop.isNotEmpty ? other.backdrop : backdrop,
      overview: other.overview.isNotEmpty ? other.overview : overview,
      year: other.year.isNotEmpty ? other.year : year,
      genre: other.genre.isNotEmpty ? other.genre : genre,
      rating: other.rating.isNotEmpty ? other.rating : rating,
      duration: other.duration.isNotEmpty ? other.duration : duration,
      isSeries: other.isSeries || isSeries,
      isAnime: other.isAnime || isAnime,
      sources: other.sources.isNotEmpty ? other.sources : sources,
      episodes: mergedEps,
      slug: other.slug.isNotEmpty ? other.slug : slug,
      provider: other.provider.isNotEmpty ? other.provider : provider,
      quality: other.quality.isNotEmpty ? other.quality : quality,
      seasonCount:
          other.seasonCount > seasonCount ? other.seasonCount : seasonCount,
      episodeCount:
          other.episodeCount > episodeCount ? other.episodeCount : episodeCount,
      genrePath: other.genrePath.isNotEmpty ? other.genrePath : genrePath,
      seasonRefs: mergedRefs,
      highlightStills: other.highlightStills.isNotEmpty
          ? other.highlightStills
          : (highlightStills.isNotEmpty
              ? highlightStills
              : selectHighlightStills(mergedEps)),
      titleLogo: other.titleLogo.isNotEmpty ? other.titleLogo : titleLogo,
      isAiring: other.isAiring || isAiring,
      kidsAllowed: (other.kidsAllowed == false || kidsAllowed == false)
          ? false
          : (other.kidsAllowed ?? kidsAllowed),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'poster': poster,
        'backdrop': backdrop,
        'overview': overview,
        'year': year,
        'genre': genre,
        'rating': rating,
        'duration': duration,
        'isSeries': isSeries,
        'isAnime': isAnime,
        'slug': slug,
        'provider': provider,
        'quality': quality,
        'seasonCount': seasonCount,
        'episodeCount': episodeCount,
        'genrePath': genrePath,
        'sources': sources.map((s) => s.toJson()).toList(),
        'episodes': episodes.map((e) => e.toJson()).toList(),
        if (seasonRefs.isNotEmpty)
          'seasonRefs': seasonRefs.map((r) => r.toJson()).toList(),
        if (highlightStills.isNotEmpty) 'highlightStills': highlightStills,
        if (titleLogo.isNotEmpty) 'titleLogo': titleLogo,
        if (isAiring) 'isAiring': true,
        if (kidsAllowed != null) 'kidsAllowed': kidsAllowed,
      };

  static const Map<String, String> _knownBadTitles = {
    'extraño al revés': 'Stranger Things',
    'extrano al reves': 'Stranger Things',
    'cosas más extrañas': 'Stranger Things',
    'cosas mas extranas': 'Stranger Things',
    'rompiendo mal': 'Breaking Bad',
    'el último de nosotros': 'The Last of Us',
    'el ultimo de nosotros': 'The Last of Us',
    'los muertos vivientes': 'The Walking Dead',
    'chicos malos': 'Bad Boys',
  };

  /// Normaliza títulos mal traducidos por scrapers y elimina prefijos en
  /// escrituras no-latinas pegados al título (ej. `"الكمينAl Kameen"` -> `"Al Kameen"`).
  static String sanitizeTitle(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return s;
    final fixed = _knownBadTitles[s.toLowerCase()];
    if (fixed != null) return fixed;
    final strippedPrefix = s
        .replaceFirst(
          RegExp(
            r'^[\u0600-\u06FF\u0590-\u05FF\u0400-\u04FF\u4E00-\u9FFF\s·\-:]+(?=[A-Za-zÁÉÍÓÚáéíóúñÑ])',
          ),
          '',
        )
        .trim();
    if (strippedPrefix.length >= 3) s = strippedPrefix;
    return s;
  }

  /// Etiqueta corta y honesta de audio disponible inferida de la metadata real
  /// del título (`Latino / Sub`, `Latino`, `Sub`, o vacío si no aplica).
  String get audioTag {
    final g = genre.toLowerCase();
    final hasLat = g.contains('latino');
    final hasSub = g.contains('sub');
    if (hasLat && hasSub) return 'Lat · Sub';
    if (hasLat) return 'Latino';
    if (hasSub) return 'Sub';
    if (provider == 'jkanime' || provider == 'tioanime') return 'Sub';
    return '';
  }

  /// Devuelve `true` solo si [backdrop] es una imagen horizontal distinta al
  /// póster vertical (detectando incluso URLs TMDB que solo cambian `/w500/` a `/w780/`).
  bool get hasRealBackdrop {
    if (backdrop.trim().isEmpty) return false;
    if (poster.trim().isEmpty) return true;
    final bFile = backdrop.split('?').first.split('/').last.toLowerCase();
    final pFile = poster.split('?').first.split('/').last.toLowerCase();
    return bFile.isNotEmpty && bFile != pFile;
  }

  factory VodItem.fromJson(Map<String, dynamic> j) {
    final poster = j['poster'] as String? ?? '';
    var backdrop = j['backdrop'] as String? ?? '';
    if (poster.isNotEmpty && backdrop.isNotEmpty) {
      final bFile = backdrop.split('?').first.split('/').last.toLowerCase();
      final pFile = poster.split('?').first.split('/').last.toLowerCase();
      if (bFile == pFile) backdrop = '';
    }
    return VodItem(
      id: j['id'] as String? ?? '',
      title: sanitizeTitle(j['title'] as String? ?? ''),
      poster: poster,
      backdrop: backdrop,
      overview: j['overview'] as String? ?? '',
      year: j['year'] as String? ?? '',
      genre: j['genre'] as String? ?? '',
      rating: j['rating'] as String? ?? '8.0',
      duration: j['duration'] as String? ?? '',
      isSeries: j['isSeries'] as bool? ?? false,
      isAnime: j['isAnime'] as bool? ?? false,
      slug: j['slug'] as String? ?? '',
      provider: j['provider'] as String? ?? '',
      quality: j['quality'] as String? ?? '',
      seasonCount: (j['seasonCount'] as num?)?.toInt() ?? 0,
      episodeCount: (j['episodeCount'] as num?)?.toInt() ?? 0,
      genrePath: j['genrePath'] as String? ?? '',
      sources: (j['sources'] as List?)
              ?.map((s) => StreamSource.fromJson(s as Map<String, dynamic>))
              .toList() ??
          const [],
      episodes: VodEpisode.normalizeList(
        (j['episodes'] as List?)
                ?.map((e) => VodEpisode.fromJson(e as Map<String, dynamic>)) ??
            const <VodEpisode>[],
      ),
      seasonRefs: (j['seasonRefs'] as List?)
              ?.map((r) => VodSeasonRef.fromJson(r as Map<String, dynamic>))
              .toList() ??
          const [],
      highlightStills: (j['highlightStills'] as List?)
              ?.map((e) => '$e')
              .where((e) => e.isNotEmpty)
              .toList() ??
          const [],
      titleLogo: j['titleLogo'] as String? ?? '',
      isAiring: j['isAiring'] as bool? ?? false,
      kidsAllowed: j['kidsAllowed'] as bool?,
    );
  }

  VodItem copyWith({
    String? id,
    String? title,
    String? poster,
    String? backdrop,
    String? overview,
    String? year,
    String? genre,
    String? rating,
    String? duration,
    bool? isSeries,
    bool? isAnime,
    List<StreamSource>? sources,
    List<VodEpisode>? episodes,
    String? slug,
    String? provider,
    String? quality,
    int? seasonCount,
    int? episodeCount,
    String? genrePath,
    List<VodSeasonRef>? seasonRefs,
    List<String>? highlightStills,
    String? titleLogo,
    bool? isAiring,
    bool? kidsAllowed,
  }) =>
      VodItem(
        id: id ?? this.id,
        title: title ?? this.title,
        poster: poster ?? this.poster,
        backdrop: backdrop ?? this.backdrop,
        overview: overview ?? this.overview,
        year: year ?? this.year,
        genre: genre ?? this.genre,
        rating: rating ?? this.rating,
        duration: duration ?? this.duration,
        isSeries: isSeries ?? this.isSeries,
        isAnime: isAnime ?? this.isAnime,
        sources: sources ?? this.sources,
        episodes: episodes ?? this.episodes,
        slug: slug ?? this.slug,
        provider: provider ?? this.provider,
        quality: quality ?? this.quality,
        seasonCount: seasonCount ?? this.seasonCount,
        episodeCount: episodeCount ?? this.episodeCount,
        genrePath: genrePath ?? this.genrePath,
        seasonRefs: seasonRefs ?? this.seasonRefs,
        highlightStills: highlightStills ?? this.highlightStills,
        titleLogo: titleLogo ?? this.titleLogo,
        isAiring: isAiring ?? this.isAiring,
        kidsAllowed: kidsAllowed ?? this.kidsAllowed,
      );

  /// Stills deterministas de «momentos destacados» para el canvas en vivo
  /// (v3.3.18). Puro y sin red: ordena los capítulos por temporada/episodio,
  /// quita URLs repetidas y, si hay más de [max], reparte los picks a lo largo
  /// de la obra (primero, ~⅓, ~⅔, último) en vez de tomar sólo el arranque,
  /// igual que el canvas de Spotify no muestra siempre los mismos clips.
  static List<String> selectHighlightStills(
    List<VodEpisode> episodes, {
    int max = 4,
  }) {
    if (episodes.isEmpty || max < 1) return const [];
    final ordered = [...episodes]..sort((a, b) {
        final s = a.seasonNumber.compareTo(b.seasonNumber);
        return s != 0 ? s : a.episodeNumber.compareTo(b.episodeNumber);
      });

    final urls = <String>[];
    final seen = <String>{};
    for (final e in ordered) {
      final u = e.thumbnail.trim();
      if (u.isEmpty) continue;
      if (seen.add(u)) urls.add(u);
    }
    if (urls.isEmpty) return const [];
    if (urls.length <= max) return urls;
    if (max == 1) return [urls.first];

    final n = urls.length;
    final picks = <String>[];
    for (var k = 0; k < max; k++) {
      final url = urls[(k * (n - 1) / (max - 1)).round()];
      if (!picks.contains(url)) picks.add(url);
    }
    return picks;
  }
}
