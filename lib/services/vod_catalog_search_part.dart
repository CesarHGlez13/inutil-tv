part of 'vod_catalog_service.dart';

/// Extensión de búsqueda unificada + caché colaborativa (`/v1/tv/catalog/search`,
/// `/v1/tv/catalog/contribute`) y telemetría agregada por proveedor para
/// [VodCatalogService].
///
/// Extraída a archivo `part` para reducir el tamaño de `vod_catalog_service.dart`
/// manteniendo 100% compatibilidad de la API pública.
extension VodCatalogSearchExtension on VodCatalogService {
  /// Ejecuta una llamada de proveedor acotada por `ProviderCircuitBreaker`,
  /// timeout remoto (`RemoteProvidersConfig.searchTimeoutFor`) y reporta
  /// latencia/éxito/fallo a `InutixTvResolverTelemetryService`.
  Future<List<VodItem>> _runTimedSearchProvider(
    String providerKey,
    String telemetryKey,
    Future<List<VodItem>> Function() action, {
    required Duration budget,
    required String context,
  }) async {
    final cb = ProviderCircuitBreaker.instance;
    final tel = InutixTvResolverTelemetryService.instance;
    if (!cb.allowRequest(providerKey)) {
      tel.recordOutcome(
        profileKey: telemetryKey,
        ok: false,
        errorCode: 'circuit_open',
      );
      return const <VodItem>[];
    }
    final sw = Stopwatch()..start();
    try {
      final result = await action().timeout(budget);
      sw.stop();
      if (result.isNotEmpty) {
        cb.recordSuccess(providerKey);
      }
      tel.recordOutcome(
        profileKey: telemetryKey,
        ok: true,
        latencyMs: sw.elapsedMilliseconds,
      );
      return result;
    } catch (e) {
      sw.stop();
      cb.recordFailure(providerKey, e, context: context);
      tel.recordOutcome(
        profileKey: telemetryKey,
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        errorCode: InutixTvResolverTelemetryService.classifyError(e),
      );
      return const <VodItem>[];
    }
  }

  /// Búsqueda unificada en tiempo real sobre caché compartida Inutix →
  /// SeriesKao + PoseidonHD2 + JKAnime + TioAnime + PelisFlix + Local.
  ///
  /// 1. Consulta `GET /v1/tv/catalog/search` (timeout 1.5 s, CB 5 min).
  /// 2. En `204 MISS`, ejecuta los scrapers habilitados en `RemoteProvidersConfig`
  ///    con presupuesto acotado (`searchBudget`) y contribuye los metadatos
  ///    limpios en segundo plano (`unawaited(contributeSearch(...))`).
  Future<List<VodItem>> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return [];

    final qNorm = StreamValidator.normalizeTitle(q);
    final aliases = VodCatalogService.aliasesForQuery(q);
    final tokens =
        qNorm.split(RegExp(r'\s+')).where((t) => t.length >= 2).toList();

    final localMatches = [..._masterMovies, ..._masterSeries].where((item) {
      final hay = StreamValidator.normalizeTitle(item.title);
      return hay.contains(qNorm) ||
          (tokens.isNotEmpty && tokens.every((t) => hay.contains(t))) ||
          aliases.any((a) => hay.contains(a));
    }).toList();

    // 1. Caché colaborativa compartida (metadatos públicos limpios, 1.5 s máx.)
    final cacheSw = Stopwatch()..start();
    final cachedHit = await InutixTvCatalogCacheClient.instance.lookupSearch(
      query: q,
      type: 'all',
    );
    cacheSw.stop();
    if (cachedHit != null && cachedHit.isNotEmpty) {
      InutixTvResolverTelemetryService.instance.recordOutcome(
        profileKey: 'cache:tv_search',
        ok: true,
        latencyMs: cacheSw.elapsedMilliseconds,
      );
      return VodCatalogService.filterAndRankSearchResults(
        <VodItem>[...cachedHit, ...localMatches],
        q,
      );
    }

    // 2. MISS -> scrapers respetando config remota (orden, flags y guardrail)
    final cfg = RemoteProvidersConfig.instance;
    final movieProviders = cfg.effectiveProvidersFor('movies');
    final seriesProviders = cfg.effectiveProvidersFor('series');
    final animeProviders = cfg.effectiveProvidersFor('anime');

    final allowSeriesKao =
        seriesProviders.contains('serieskao') || animeProviders.contains('serieskao');
    final allowPoseidon =
        movieProviders.contains('poseidon') || seriesProviders.contains('poseidon');
    final allowPelisflix =
        movieProviders.contains('pelisflix') || seriesProviders.contains('pelisflix');
    final allowJkAnime = animeProviders.contains('jkanime');
    final allowTioAnime = animeProviders.contains('tioanime');

    final primaryAlias = aliases.isNotEmpty ? aliases.first : null;
    final skBudget = cfg.searchTimeoutFor('serieskao');
    final posBudget = cfg.searchTimeoutFor('poseidon');
    final jkBudget = cfg.searchTimeoutFor('jkanime');
    final tioBudget = cfg.searchTimeoutFor('tioanime');
    final pfBudget = cfg.searchTimeoutFor('pelisflix');

    final remoteResults = await Future.wait<List<VodItem>>([
      allowSeriesKao
          ? _runTimedSearchProvider(
              'serieskao',
              'vod:serieskao',
              () => _serieskao.searchSeries(q),
              budget: skBudget,
              context: 'search.serieskao.series',
            )
          : Future.value(const <VodItem>[]),
      allowSeriesKao
          ? _runTimedSearchProvider(
              'serieskao',
              'vod:serieskao',
              () => _serieskao.searchAnimes(q),
              budget: skBudget,
              context: 'search.serieskao.animes',
            )
          : Future.value(const <VodItem>[]),
      allowPoseidon
          ? _runTimedSearchProvider(
              'poseidon',
              'vod:poseidon',
              () => _poseidon.search(q),
              budget: posBudget,
              context: 'search.poseidon',
            )
          : Future.value(const <VodItem>[]),
      allowJkAnime
          ? _runTimedSearchProvider(
              'jkanime',
              'anime:jkanime',
              () => _jkanime.search(q),
              budget: jkBudget,
              context: 'search.jkanime',
            )
          : Future.value(const <VodItem>[]),
      allowTioAnime
          ? _runTimedSearchProvider(
              'tioanime',
              'anime:tioanime',
              () => _tioanime.search(q),
              budget: tioBudget,
              context: 'search.tioanime',
            )
          : Future.value(const <VodItem>[]),
      allowPelisflix
          ? _runTimedSearchProvider(
              'pelisflix',
              'vod:pelisflix',
              () => _pelisflix.search(q),
              budget: pfBudget,
              context: 'search.pelisflix',
            )
          : Future.value(const <VodItem>[]),
      if (primaryAlias != null && allowPoseidon)
        _runTimedSearchProvider(
          'poseidon',
          'vod:poseidon',
          () => _poseidon.search(primaryAlias),
          budget: posBudget,
          context: 'search.poseidon.alias',
        )
      else
        Future.value(const <VodItem>[]),
      if (primaryAlias != null && allowJkAnime)
        _runTimedSearchProvider(
          'jkanime',
          'anime:jkanime',
          () => _jkanime.search(primaryAlias),
          budget: jkBudget,
          context: 'search.jkanime.alias',
        )
      else
        Future.value(const <VodItem>[]),
    ]);

    final remoteMerged = <VodItem>[
      ...remoteResults[0], // SeriesKao (Series TV / Live Action exactas primero)
      ...remoteResults[3], // JKAnime (Autoridad al corriente para Anime)
      ...remoteResults[7], // JKAnime alias Romaji/EN
      ...remoteResults[1], // SeriesKao Animes (Overlay Latino + metadatos TMDB)
      ...remoteResults[2], // Poseidon/Cuevana (Películas + Series TMDB HD)
      ...remoteResults[6], // Poseidon alias ES/EN
      ...remoteResults[4], // TioAnime (respaldo sólido)
      ...remoteResults[5], // PelisFlix respaldo
    ];

    final ranked = VodCatalogService.filterAndRankSearchResults(
      <VodItem>[...remoteMerged, ...localMatches],
      q,
    );

    if (remoteMerged.isNotEmpty) {
      unawaited(
        InutixTvCatalogCacheClient.instance.contributeSearch(
          query: q,
          items: ranked,
          type: 'all',
        ),
      );
    }
    return ranked;
  }

  Future<List<VodItem>> searchMovies(String query) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final qNorm = StreamValidator.normalizeTitle(q);

    final localMatches = _masterMovies
        .where((m) => StreamValidator.normalizeTitle(m.title).contains(qNorm))
        .toList();

    final cachedHit = await InutixTvCatalogCacheClient.instance.lookupSearch(
      query: q,
      type: 'movies',
    );
    if (cachedHit != null && cachedHit.isNotEmpty) {
      return VodCatalogService.filterAndRankSearchResults(
        <VodItem>[...cachedHit.where((it) => !it.isSeries), ...localMatches],
        q,
      );
    }

    final cfg = RemoteProvidersConfig.instance;
    final active = cfg.effectiveProvidersFor('movies');
    final tasks = <Future<List<VodItem>>>[
      for (final p in active)
        if (p == 'poseidon')
          _runTimedSearchProvider(
            'poseidon',
            'vod:poseidon',
            () => _poseidon.search(q),
            budget: cfg.searchTimeoutFor('poseidon'),
            context: 'searchMovies.poseidon',
          )
        else if (p == 'pelisflix')
          _runTimedSearchProvider(
            'pelisflix',
            'vod:pelisflix',
            () => _pelisflix.search(q),
            budget: cfg.searchTimeoutFor('pelisflix'),
            context: 'searchMovies.pelisflix',
          ),
    ];
    final results = await Future.wait(tasks);
    final remoteMovies = [
      for (final list in results) ...list.where((it) => !it.isSeries),
    ];
    final ranked = VodCatalogService.filterAndRankSearchResults(
      <VodItem>[...remoteMovies, ...localMatches],
      q,
    );
    if (remoteMovies.isNotEmpty) {
      unawaited(
        InutixTvCatalogCacheClient.instance.contributeSearch(
          query: q,
          items: ranked,
          type: 'movies',
        ),
      );
    }
    return ranked;
  }

  Future<List<VodItem>> searchSeries(String query) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final qNorm = StreamValidator.normalizeTitle(q);

    final localMatches = _masterSeries
        .where((s) => StreamValidator.normalizeTitle(s.title).contains(qNorm))
        .toList();

    final cachedHit = await InutixTvCatalogCacheClient.instance.lookupSearch(
      query: q,
      type: 'series',
    );
    if (cachedHit != null && cachedHit.isNotEmpty) {
      return _health.filterAndRankItems(
        VodCatalogService.filterAndRankSearchResults(
          <VodItem>[
            ...cachedHit.where((it) => it.isSeries && !it.isAnime),
            ...localMatches,
          ],
          q,
        ),
        preserveOrder: true,
      );
    }

    final cfg = RemoteProvidersConfig.instance;
    final active = cfg.effectiveProvidersFor('series');
    final tasks = <Future<List<VodItem>>>[
      for (final p in active)
        if (p == 'serieskao')
          _runTimedSearchProvider(
            'serieskao',
            'vod:serieskao',
            () => _serieskao.searchSeries(q),
            budget: cfg.searchTimeoutFor('serieskao'),
            context: 'searchSeries.serieskao',
          )
        else if (p == 'poseidon')
          _runTimedSearchProvider(
            'poseidon',
            'vod:poseidon',
            () => _poseidon.search(q),
            budget: cfg.searchTimeoutFor('poseidon'),
            context: 'searchSeries.poseidon',
          )
        else if (p == 'pelisflix')
          _runTimedSearchProvider(
            'pelisflix',
            'vod:pelisflix',
            () => _pelisflix.search(q),
            budget: cfg.searchTimeoutFor('pelisflix'),
            context: 'searchSeries.pelisflix',
          ),
    ];
    final results = await Future.wait(tasks);
    final remoteSeries = <VodItem>[
      for (final list in results)
        ...list.where((it) => it.isSeries && !it.isAnime),
    ];
    final ranked = _health.filterAndRankItems(
      VodCatalogService.filterAndRankSearchResults(
        <VodItem>[...remoteSeries, ...localMatches],
        q,
      ),
      preserveOrder: true,
    );
    if (remoteSeries.isNotEmpty) {
      unawaited(
        InutixTvCatalogCacheClient.instance.contributeSearch(
          query: q,
          items: ranked,
          type: 'series',
        ),
      );
    }
    return ranked;
  }

  Future<List<VodItem>> searchAnime(String query) async {
    final q = query.trim();
    if (q.isEmpty) return [];

    final cachedHit = await InutixTvCatalogCacheClient.instance.lookupSearch(
      query: q,
      type: 'anime',
    );
    if (cachedHit != null && cachedHit.isNotEmpty) {
      return VodCatalogService.filterAndRankSearchResults(cachedHit, q);
    }

    final cfg = RemoteProvidersConfig.instance;
    final active = cfg.effectiveProvidersFor('anime');
    final tasks = <Future<List<VodItem>>>[
      for (final p in active)
        if (p == 'jkanime')
          _runTimedSearchProvider(
            'jkanime',
            'anime:jkanime',
            () => _jkanime.search(q),
            budget: cfg.searchTimeoutFor('jkanime'),
            context: 'searchAnime.jkanime',
          )
        else if (p == 'serieskao')
          _runTimedSearchProvider(
            'serieskao',
            'vod:serieskao',
            () => _serieskao.searchAnimes(q),
            budget: cfg.searchTimeoutFor('serieskao'),
            context: 'searchAnime.serieskao',
          )
        else if (p == 'tioanime')
          _runTimedSearchProvider(
            'tioanime',
            'anime:tioanime',
            () => _tioanime.search(q),
            budget: cfg.searchTimeoutFor('tioanime'),
            context: 'searchAnime.tioanime',
          ),
    ];
    final results = await Future.wait(tasks);
    final combined = <VodItem>[
      for (final list in results) ...list,
    ];
    final ranked = VodCatalogService.filterAndRankSearchResults(combined, q);
    if (combined.isNotEmpty) {
      unawaited(
        InutixTvCatalogCacheClient.instance.contributeSearch(
          query: q,
          items: ranked,
          type: 'anime',
        ),
      );
    }
    return ranked;
  }

  /// Resuelve fuentes locales (`.m3u8`/`.mp4` contra la IP del propio dispositivo)
  /// directamente desde embeds limpios devueltos por `GET /v1/tv/catalog/title/{key}`,
  /// evitando raspar HTML de proveedores.
  Future<List<StreamSource>> _resolveSourcesFromCachedEmbeds(
    List<TvCatalogEmbed> embeds, {
    required String desiredLang,
    void Function(String status)? onStatus,
  }) async {
    if (embeds.isEmpty) return const <StreamSource>[];
    final cfg = RemoteProvidersConfig.instance;
    final preferredOrder = cfg.embedPreferredOrder;

    // Filtrar hosts bloqueados remotamente y priorizar por idioma + orden preferido.
    final candidates = embeds
        .where((e) =>
            !cfg.isEmbedHostBlocked(e.embedHost) &&
            !cfg.isEmbedHostBlocked(e.embedUrl))
        .toList();
    if (candidates.isEmpty) return const <StreamSource>[];

    candidates.sort((a, b) {
      final la = AudioLanguagePriority.rankForLabel(
        a.lang,
        desiredLang: desiredLang,
      );
      final lb = AudioLanguagePriority.rankForLabel(
        b.lang,
        desiredLang: desiredLang,
      );
      if (la != lb) return la.compareTo(lb);
      final pa = StreamHostHealth.instance.hostOrderPenalty(a.embedHost);
      final pb = StreamHostHealth.instance.hostOrderPenalty(b.embedHost);
      if (pa != pb) return pa.compareTo(pb);
      final ia = preferredOrder.indexOf(a.embedHost);
      final ib = preferredOrder.indexOf(b.embedHost);
      final ea = ia >= 0 ? ia : 99;
      final eb = ib >= 0 ? ib : 99;
      return ea.compareTo(eb);
    });

    onStatus?.call('Conectando desde catálogo compartido...');
    final top = candidates.take(3).toList();
    final extractedLists = await Future.wait<List<StreamSource>>(
      top.map((e) async {
        final labelLang = switch (e.lang) {
          'latino' => 'Latino',
          'espanol' => 'Español',
          'sub' || 'subtitulado' => 'Subtitulado',
          _ => 'Latino',
        };
        final label = '${e.qualityLabel.isEmpty ? 'HD' : e.qualityLabel} · $labelLang';
        final telKey = 'embed:${e.embedHost}';
        final sw = Stopwatch()..start();
        try {
          List<StreamSource> cands = const [];
          if (e.embedHost == 'streamwish') {
            cands = await _poseidon.extractStreamWishCandidates(
              e.embedUrl,
              label: label,
            );
          } else if (e.embedHost == 'vidhide') {
            cands = await _poseidon.extractVidHideCandidates(
              e.embedUrl,
              label: label,
            );
          } else if (e.embedHost == 'vidara') {
            final s = await _poseidon.extractVidara(e.embedUrl, label: label);
            if (s != null) cands = [s];
          } else if (e.embedHost == 'voe') {
            final uri = Uri.tryParse(e.embedUrl);
            final ref = (uri != null && uri.hasScheme && uri.host.isNotEmpty)
                ? '${uri.scheme}://${uri.host}/'
                : 'https://voe.sx/';
            final s = await _pelisflix.decryptVoe(e.embedUrl, referer: ref);
            if (s != null && s.isNotEmpty) {
              cands = [
                StreamSource(
                  url: s,
                  quality: label,
                  server: 'voe',
                  headers: const {
                    'User-Agent': StreamValidator.defaultUserAgent,
                  },
                ),
              ];
            }
          } else if (e.embedHost == 'nupload') {
            final s = await _pelisflix.decryptNupload(e.embedUrl);
            if (s != null && s.isNotEmpty) {
              cands = [
                StreamSource(
                  url: s,
                  quality: label,
                  server: 'nupload',
                  headers: PelisflixService.nuploadHeadersFor(e.embedUrl),
                ),
              ];
            }
          }
          final valid = <StreamSource>[];
          for (final c in cands) {
            final probe = await StreamValidator.probeUrl(
              c.url,
              headers: c.headers,
              timeout: const Duration(seconds: 5),
              server: e.embedHost,
            );
            if (probe.isValid) {
              valid.add(c);
              break;
            }
          }
          sw.stop();
          InutixTvResolverTelemetryService.instance.recordOutcome(
            profileKey: telKey,
            ok: valid.isNotEmpty,
            latencyMs: sw.elapsedMilliseconds,
            errorCode: valid.isNotEmpty ? null : 'probe_invalid',
          );
          return valid;
        } catch (err) {
          sw.stop();
          InutixTvResolverTelemetryService.instance.recordOutcome(
            profileKey: telKey,
            ok: false,
            latencyMs: sw.elapsedMilliseconds,
            errorCode: InutixTvResolverTelemetryService.classifyError(err),
          );
          return const <StreamSource>[];
        }
      }),
    );

    final out = <StreamSource>[];
    final seen = <String>{};
    for (final list in extractedLists) {
      for (final s in list) {
        if (seen.add(s.url)) out.add(s);
      }
    }
    return AudioLanguagePriority.prioritizeSources(out, desiredLang: desiredLang);
  }
}
