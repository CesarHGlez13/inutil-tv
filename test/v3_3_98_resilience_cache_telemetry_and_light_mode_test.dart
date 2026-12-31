import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/inutix_tv_catalog_cache_client.dart';
import 'package:tubotv/services/inutix_tv_channel_health_service.dart';
import 'package:tubotv/services/inutix_tv_resolver_telemetry_service.dart';
import 'package:tubotv/services/network_config_service.dart';
import 'package:tubotv/services/provider_circuit_breaker.dart';
import 'package:tubotv/services/remote_providers_config.dart';
import 'package:tubotv/services/series_health_service.dart';
import 'package:tubotv/services/stream_validator.dart';
import 'package:tubotv/services/vod_catalog_service.dart';
import 'package:tubotv/theme/app_colors.dart';
import 'package:tubotv/theme/app_theme.dart';
import 'package:tubotv/theme/app_ui.dart';
import 'package:tubotv/widgets/catalog_empty_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    RemoteProvidersConfig.instance.resetToDefaults();
    SeriesHealthService.instance.resetForTest();
    InutixTvCatalogCacheClient.instance.resetForTest();
    InutixTvResolverTelemetryService.instance.resetForTest();
    InutixTvChannelHealthService.instance.resetForTest();
    ProviderCircuitBreaker.instance.resetForTest();
    StreamHostHealth.instance.resetForTest();
  });

  tearDown(() {
    RemoteProvidersConfig.instance.resetToDefaults();
    InutixTvCatalogCacheClient.instance.resetForTest();
    InutixTvResolverTelemetryService.instance.resetForTest();
    InutixTvChannelHealthService.instance.resetForTest();
    ProviderCircuitBreaker.instance.resetForTest();
    StreamHostHealth.instance.resetForTest();
  });

  group('Ronda A — RemoteProvidersConfig (/v1/tv/resolver-config)', () {
    test('carga 200 con ETag, persiste y renueva con 304 Not Modified', () async {
      var now = DateTime.utc(2026, 12, 29, 20, 0);
      final seenIfNoneMatch = <String?>[];
      final seenAuth = <String?>[];
      var callCount = 0;

      final cfg = RemoteProvidersConfig.instance;
      cfg.clockOverride = () => now;
      cfg.bearerTokenProviderOverride = () => 'tok-test-123';
      cfg.baseUrlsOverride = ['https://api.inutix.com', 'https://backup.inutix.com'];
      cfg.httpGetOverride = (uri, headers, timeout) async {
          callCount++;
          seenIfNoneMatch.add(headers['If-None-Match']);
          seenAuth.add(headers['Authorization']);
          expect(uri.path, '/v1/tv/resolver-config');
          expect(timeout, const Duration(milliseconds: 2200));

          if (callCount == 1) {
            return TvResolverConfigHttpResponse(
              statusCode: 200,
              etag: '"rev-abc-1"',
              body: jsonEncode({
                'schemaVersion': 1,
                'revision': '2026-12-29T20:00:00Z#1',
                'ttlSeconds': 900,
                'priority': {
                  'movies': ['pelisflix', 'poseidon'],
                  'series': ['serieskao', 'poseidon'],
                  'anime': ['jkanime', 'tioanime'],
                },
                'providers': {
                  'poseidon': {
                    'enabled': true,
                    'mirrors': ['https://poseidon-live.co'],
                    'searchTimeoutMs': 2400,
                  },
                  'pelisflix': {
                    'enabled': true,
                    'mirrors': ['https://pelisflix-live.guru'],
                  },
                  'tioanime': {
                    'enabled': false,
                    'availability': 'disabled',
                  },
                },
                'embeds': {
                  'blockedHosts': ['badhost.xyz', 'doodstream'],
                  'penalizedHosts': ['slow-cdn.net'],
                  'mirrors': {
                    'streamwish': ['fastwish.com'],
                    'vidhide': ['fastvidhide.com'],
                  },
                },
              }),
            );
          }

          return const TvResolverConfigHttpResponse(statusCode: 304);
        };

      await cfg.loadAndRefresh(force: true);
      expect(callCount, 1);
      expect(seenAuth.first, 'Bearer tok-test-123');
      expect(seenIfNoneMatch.first, isNull);
      expect(cfg.revision, '2026-12-29T20:00:00Z#1');
      expect(cfg.etag, '"rev-abc-1"');
      expect(cfg.poseidonMirrors, ['https://poseidon-live.co']);
      expect(cfg.pelisflixMirrors, ['https://pelisflix-live.guru']);
      expect(cfg.streamWishMirrors, ['fastwish.com']);
      expect(cfg.vidHideMirrors, ['fastvidhide.com']);
      expect(cfg.effectiveProvidersFor('movies').first, 'pelisflix');
      expect(cfg.isProviderEnabled('tioanime', category: 'anime'), isFalse);
      expect(cfg.isEmbedHostBlocked('https://sub.badhost.xyz/e/123'), isTrue);
      expect(cfg.isEmbedHostBlocked('doodstream'), isTrue);
      expect(cfg.searchTimeoutFor('poseidon'), const Duration(milliseconds: 2400));

      // Dentro del TTL de 15 min no vuelve a llamar a la red.
      now = now.add(const Duration(minutes: 5));
      await cfg.loadAndRefresh();
      expect(callCount, 1);

      // Al vencer el TTL (16 min) envía If-None-Match y acepta 304 Not Modified.
      now = now.add(const Duration(minutes: 11));
      await cfg.loadAndRefresh();
      expect(callCount, 2);
      expect(seenIfNoneMatch.last, '"rev-abc-1"');
      expect(cfg.poseidonMirrors, ['https://poseidon-live.co']);
    });

    test('guardrail: nunca desactiva todos los proveedores de una categoría', () {
      final cfg = RemoteProvidersConfig.instance;
      cfg.applyMap({
        'providers': {
          'poseidon': {
            'enabled': false,
            'mirrors': ['https://poseidon-test.example'],
          },
          'pelisflix': {
            'enabled': false,
            'mirrors': ['https://pelisflix-test.example'],
          },
          'serieskao': {
            'enabled': false,
            'mirrors': ['https://serieskao-test.example'],
          },
        },
      });
      final movies = cfg.effectiveProvidersFor('movies');
      expect(movies, isNotEmpty);
      expect(movies.length, 1);
      expect(movies.first, 'poseidon');
    });

    test('failover LAN -> api -> backup y circuit breaker 5 min con reset', () async {
      var now = DateTime.utc(2026, 12, 29, 20, 0);
      final triedHosts = <String>[];

      final cfg = RemoteProvidersConfig.instance;
      cfg.clockOverride = () => now;
      cfg.bearerTokenProviderOverride = () => 'tok';
      cfg.baseUrlsOverride = [
        'http://192.168.100.3:8787',
        'https://api.inutix.com',
        'https://backup.inutix.com',
      ];
      cfg.httpGetOverride = (uri, headers, timeout) async {
          triedHosts.add(uri.host);
          if (uri.host == 'backup.inutix.com') {
            return TvResolverConfigHttpResponse(
              statusCode: 200,
              etag: '"bk-1"',
              body: jsonEncode({
                'schemaVersion': 1,
                'revision': 'backup-rev-1',
                'ttlSeconds': 900,
              }),
            );
          }
          throw Exception('unreachable');
        };

      await cfg.loadAndRefresh(force: true);
      expect(triedHosts, ['192.168.100.3', 'api.inutix.com', 'backup.inutix.com']);
      expect(cfg.revision, 'backup-rev-1');

      // Ahora fallan todos 2 veces -> se abre circuit breaker por 5 min.
      cfg.httpGetOverride = (uri, headers, timeout) async =>
          const TvResolverConfigHttpResponse(statusCode: 503);
      await cfg.loadAndRefresh(force: true);
      expect(cfg.isCircuitOpen, isFalse);
      await cfg.loadAndRefresh(force: true);
      expect(cfg.isCircuitOpen, isTrue);

      // Reset por handoff de red cierra el circuito de inmediato.
      cfg.resetCircuitBreaker();
      expect(cfg.isCircuitOpen, isFalse);
    });
  });

  group('Ronda A — Telemetría agregada sin PII (/v1/tv/resolver-telemetry)', () {
    test('agrega ok/fail/p50Ms, sanitiza errorCode y hace failover api -> backup', () async {
      final postedHosts = <String>[];
      Map<String, dynamic>? lastBody;

      final svc = InutixTvResolverTelemetryService(
        baseUrls: const ['https://api.inutix.com', 'https://backup.inutix.com'],
        bearerTokenProvider: () => 'tok-tel',
        httpPost: (uri, headers, body, timeout) async {
          postedHosts.add(uri.host);
          expect(uri.path, '/v1/tv/resolver-telemetry');
          expect(headers['Authorization'], 'Bearer tok-tel');
          if (uri.host == 'api.inutix.com') return 502;
          lastBody = jsonDecode(body) as Map<String, dynamic>;
          return 202;
        },
      );

      svc.recordOutcome(profileKey: 'vod:poseidon', ok: true, latencyMs: 300);
      svc.recordOutcome(profileKey: 'vod:poseidon', ok: true, latencyMs: 500);
      svc.recordOutcome(profileKey: 'vod:poseidon', ok: true, latencyMs: 900);
      svc.recordOutcome(
        profileKey: 'embed:vidhide',
        ok: false,
        errorCode: 'http_403 https://secret.cdn/video.m3u8?token=abc',
      );

      final flushed = await svc.flush();
      expect(flushed, isTrue);
      expect(postedHosts, ['api.inutix.com', 'backup.inutix.com']);
      expect(lastBody, isNotNull);

      final events = (lastBody!['events'] as List).cast<Map<String, dynamic>>();
      final pos = events.firstWhere((e) => e['profileKey'] == 'vod:poseidon');
      expect(pos['ok'], 3);
      expect(pos['fail'], 0);
      expect(pos['p50Ms'], 500);

      final vh = events.firstWhere((e) => e['profileKey'] == 'embed:vidhide');
      expect(vh['fail'], 1);
      expect((vh['lastErrorCode'] as String).contains('token='), isFalse);
      expect((vh['lastErrorCode'] as String).contains('secret.cdn'), isFalse);
    });
  });

  group('Ronda A — Caché compartida de búsquedas (/v1/tv/catalog/*)', () {
    test('sanitizador rechaza streams .m3u8/.mp4, tokens firmados e IPs privadas', () {
      expect(
        InutixTvCatalogCacheClient.sanitizePublicCatalogUrl(
          'https://image.tmdb.org/t/p/w500/abc.jpg',
        ),
        'https://image.tmdb.org/t/p/w500/abc.jpg',
      );
      expect(
        InutixTvCatalogCacheClient.sanitizePublicCatalogUrl(
          'https://cdn.example.com/hls/master.m3u8',
        ),
        isNull,
      );
      expect(
        InutixTvCatalogCacheClient.sanitizePublicCatalogUrl(
          'https://cdn.example.com/v/video.mp4?token=xyz',
        ),
        isNull,
      );
      expect(
        InutixTvCatalogCacheClient.sanitizePublicCatalogUrl(
          'https://image.tmdb.org/t/p/w500/a.jpg?ip=1.2.3.4&sig=deadbeef',
        ),
        isNull,
      );
      expect(
        InutixTvCatalogCacheClient.sanitizePublicCatalogUrl(
          'http://image.tmdb.org/t/p/w500/a.jpg',
        ),
        isNull,
      );
      expect(
        InutixTvCatalogCacheClient.sanitizePublicCatalogUrl(
          'https://192.168.1.10/poster.jpg',
        ),
        isNull,
      );
    });

    test('ciclo completo 204 MISS -> contribute OK (sin streams) -> 200 HIT', () async {
      final store = <String, String>{};
      Map<String, dynamic>? contributed;

      final client = InutixTvCatalogCacheClient(
        baseUrls: const ['https://api.inutix.com', 'https://backup.inutix.com'],
        bearerTokenProvider: () => 'tok-cat',
        httpGet: (uri, headers, timeout) async {
          expect(uri.path, '/v1/tv/catalog/search');
          final key = '${uri.queryParameters['type']}|${uri.queryParameters['q']}';
          final cached = store[key];
          if (cached == null) {
            return const TvCatalogHttpResponse(statusCode: 204);
          }
          return TvCatalogHttpResponse(statusCode: 200, body: cached);
        },
        httpPost: (uri, headers, body, timeout) async {
          expect(uri.path, '/v1/tv/catalog/contribute');
          contributed = jsonDecode(body) as Map<String, dynamic>;
          final search = contributed!['search'] as Map<String, dynamic>;
          final key = '${search['type']}|${search['q']}';
          store[key] = jsonEncode({'items': search['items']});
          return 202;
        },
      );

      // 1. MISS
      final miss = await client.lookupSearch(query: 'interstellar', type: 'movies');
      expect(miss, isNull);

      // 2. Contribute con item que tiene sources (NUNCA deben enviarse)
      const item = VodItem(
        id: 'pos_interstellar',
        title: 'Interstellar',
        poster: 'https://image.tmdb.org/t/p/w500/interstellar.jpg',
        year: '2014',
        provider: 'poseidon',
        slug: 'interstellar',
        sources: [
          StreamSource(
            url: 'https://secret.cdn.com/stream.m3u8?token=private&ip=1.2.3.4',
            quality: '1080p',
          ),
        ],
      );
      final ok = await client.contributeSearch(
        query: 'interstellar',
        items: const [item],
        type: 'movies',
      );
      expect(ok, isTrue);
      expect(jsonEncode(contributed).contains('.m3u8'), isFalse);
      expect(jsonEncode(contributed).contains('token='), isFalse);

      // 3. HIT (validando además shape real del servidor sin campo `id` ni `tmdbId`)
      store['movies|interstellar'] = jsonEncode({
        'items': [
          {
            'mediaType': 'movie',
            'title': 'Interstellar',
            'poster': 'https://image.tmdb.org/t/p/w500/interstellar.jpg',
            'provider': 'poseidon',
            'slug': 'movies/157336/interstellar',
          },
        ],
      });
      final hit = await client.lookupSearch(query: 'interstellar', type: 'movies');
      expect(hit, isNotNull);
      expect(hit!.length, 1);
      expect(hit.first.title, 'Interstellar');
      expect(hit.first.provider, 'poseidon');
      expect(hit.first.slug, 'movies/157336/interstellar');
      expect(hit.first.sources, isEmpty);
    });
  });

  group('Ronda A — Handoff Wi-Fi <-> 4G/5G', () {
    test('cambio de transporte resetea circuit breakers para evitar bloqueos fantasma', () {
      // Abrir circuit breaker de proveedores
      final cb = ProviderCircuitBreaker.instance;
      for (var i = 0; i < 3; i++) {
        cb.recordFailure('poseidon', Exception('timeout'));
      }
      expect(cb.allowRequest('poseidon'), isFalse);

      // Simular handoff Wi-Fi -> 4G en NetworkConfigService
      NetworkConfigService.instance.simulateTransportHandoffForTest(
        NetworkTransport.wifi,
        networkId: 'wifi-1',
      );
      NetworkConfigService.instance.simulateTransportHandoffForTest(
        NetworkTransport.cellular,
        networkId: 'cell-1',
      );

      expect(cb.allowRequest('poseidon'), isTrue);
    });
  });

  group('Ronda B — Contraste Modo Claro y Estados de Error Honestos', () {
    testWidgets('appAccentFor evita acento blanco sobre fondo claro con Blanco Puro', (tester) async {
      Color? lightAccent;
      Color? lightOnAccent;
      Color? darkAccent;

      final lightTheme = AppColors.buildLightTheme(
        accent: AppAccent.white,
        surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
      );
      final darkTheme = AppColors.buildDarkTheme(
        accent: AppAccent.white,
        surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
      );

      expect(
        ThemeData.estimateBrightnessForColor(lightTheme.colorScheme.primary),
        Brightness.dark,
      );
      expect(
        ThemeData.estimateBrightnessForColor(lightTheme.colorScheme.tertiary),
        Brightness.dark,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Builder(
            builder: (context) {
              lightAccent = appAccentFor(context);
              lightOnAccent = appOnAccentFor(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(lightAccent, const Color(0xFF181B20));
      expect(lightOnAccent, Colors.white);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('dark-app'),
          theme: darkTheme,
          home: Builder(
            builder: (context) {
              darkAccent = appAccentFor(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(darkAccent, const Color(0xFFF5F7F5));
    });

    testWidgets('CatalogDegradedBanner muestra Reintentar sin filtrar scrapers', (tester) async {
      var retried = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppColors.buildLightTheme(
            accent: AppAccent.white,
            surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
          ),
          home: Scaffold(
            body: CatalogDegradedBanner(
              onRetry: () => retried = true,
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('catalog-degraded-banner')), findsOneWidget);
      expect(find.text('Reintentar'), findsOneWidget);
      expect(find.textContaining('poseidon'), findsNothing);
      expect(find.textContaining('serieskao'), findsNothing);

      await tester.tap(find.text('Reintentar'));
      await tester.pump();
      expect(retried, isTrue);
    });
  });

  group('Fase 2 — channelOverrides, channel-health y catalog/title/{key}', () {
    test('liveTv.channelOverrides promueve espejo, bloquea hosts y oculta deshabilitados', () {
      final cfg = RemoteProvidersConfig.instance;
      cfg.applyMap({
        'liveTv': {
          'channelOverrides': {
            'mx_azteca_uno': {
              'preferredSourceIndex': 1,
              'blockedHosts': ['caido.example.com'],
            },
            'mx_off': {'disabled': true},
          },
        },
      });

      const channels = [
        Channel(
          id: 'mx_azteca_uno',
          name: 'Azteca Uno',
          sources: [
            StreamSource(url: 'https://caido.example.com/live/0.m3u8', quality: 'HD'),
            StreamSource(url: 'https://vivo.example.com/live/1.m3u8', quality: 'HD'),
            StreamSource(url: 'https://backup.example.com/live/2.m3u8', quality: 'HD'),
          ],
        ),
        Channel(
          id: 'mx_off',
          name: 'Canal Apagado',
          sources: [StreamSource(url: 'https://off.example.com/a.m3u8', quality: 'HD')],
        ),
      ];

      final applied = cfg.applyChannelOverrides(channels);
      expect(applied.length, 1);
      expect(applied.first.id, 'mx_azteca_uno');
      expect(applied.first.sources.length, 2);
      expect(applied.first.sources.first.url, 'https://vivo.example.com/live/1.m3u8');
    });

    test('InutixTvChannelHealthService envía solo host limpio sin tokens y acepta 202', () async {
      final postedHosts = <String>[];
      Map<String, dynamic>? payload;

      final svc = InutixTvChannelHealthService(
        baseUrls: const ['https://api.inutix.com', 'https://backup.inutix.com'],
        bearerTokenProvider: () => 'tok-live',
        httpPost: (uri, headers, body, timeout) async {
          postedHosts.add(uri.host);
          expect(uri.path, '/v1/tv/channel-health');
          if (uri.host == 'api.inutix.com') return 503;
          payload = jsonDecode(body) as Map<String, dynamic>;
          return 202;
        },
      );

      svc.recordOutcome(
        channelId: 'mx_azteca_uno',
        channelName: 'Azteca Uno',
        sourceIndex: 0,
        sourceUrl: 'https://mdstrm.com/live-stream-playlist/123.m3u8?ot=SECRET&ote=999',
        ok: true,
        startupMs: 520,
      );
      svc.recordOutcome(
        channelId: 'mx_azteca_uno',
        channelName: 'Azteca Uno',
        sourceIndex: 0,
        sourceUrl: 'https://mdstrm.com/live-stream-playlist/123.m3u8?ot=SECRET',
        ok: false,
        errorCode: 'http_403',
      );

      final flushed = await svc.flush();
      expect(flushed, isTrue);
      expect(postedHosts, ['api.inutix.com', 'backup.inutix.com']);
      final raw = jsonEncode(payload);
      expect(raw.contains('SECRET'), isFalse);
      expect(raw.contains('.m3u8'), isFalse);
      final report = (payload!['reports'] as List).first as Map<String, dynamic>;
      expect(report['channelId'], 'mx_azteca_uno');
      expect(report['channelKey'], 'aztecauno');
      expect(report['sourceHost'], 'mdstrm.com');
      expect(report['ok'], 1);
      expect(report['fail'], 1);
      expect(report['startupMs'], 520);
    });

    test('catalog/title/{key}: MISS -> contribute embeds limpios (sin m3u8) -> HIT', () async {
      final store = <String, String>{};
      Map<String, dynamic>? contributedBody;

      final client = InutixTvCatalogCacheClient(
        baseUrls: const ['https://api.inutix.com'],
        bearerTokenProvider: () => 'tok-title',
        httpGet: (uri, headers, timeout) async {
          expect(uri.path, '/v1/tv/catalog/title/27205');
          final cached = store[uri.path];
          if (cached == null) {
            return const TvCatalogHttpResponse(statusCode: 204);
          }
          return TvCatalogHttpResponse(statusCode: 200, body: cached);
        },
        httpPost: (uri, headers, body, timeout) async {
          expect(uri.path, '/v1/tv/catalog/contribute');
          contributedBody = jsonDecode(body) as Map<String, dynamic>;
          final title = contributedBody!['title'] as Map<String, dynamic>;
          store['/v1/tv/catalog/title/${title['titleKey']}'] = jsonEncode(title);
          return 202;
        },
      );

      const movie = VodItem(
        id: 'pos_27205',
        title: 'El Origen',
        year: '2010',
        poster: 'https://image.tmdb.org/t/p/w500/xgPGDEKkBrXhPaNmwIlf8e2RCMk.jpg',
        provider: 'poseidon',
        slug: 'movies/27205/el-origen',
      );

      expect(InutixTvCatalogCacheClient.titleKeyFor(movie), '27205');

      // 1. MISS
      expect(await client.lookupTitle(item: movie), isNull);

      // 2. Colector Zone filtra streams .m3u8 y conserva embeds limpios
      final collected = <TvCatalogEmbed>[];
      await InutixTvCatalogCacheClient.runWithEmbedCollector(collected, () async {
        InutixTvCatalogCacheClient.recordVerifiedEmbedInZone(
          const TvCatalogEmbed(
            provider: 'poseidon',
            embedHost: 'streamwish',
            embedUrl: 'https://swhoi.com/e/clean123',
            lang: 'latino',
          ),
        );
        InutixTvCatalogCacheClient.recordVerifiedEmbedInZone(
          const TvCatalogEmbed(
            provider: 'poseidon',
            embedHost: 'streamwish',
            embedUrl: 'https://cdn.secret.com/master.m3u8?token=bad',
            lang: 'latino',
          ),
        );
      });
      expect(collected.length, 1);
      expect(collected.first.embedUrl, 'https://swhoi.com/e/clean123');

      // 3. Contribute + HIT (verifica también pageUrl HTTPS obligatorio en providerMappings)
      RemoteProvidersConfig.instance.applyMap({
        'providers': {
          'poseidon': {
            'enabled': true,
            'mirrors': ['https://poseidon-mirror.example'],
          },
        },
      });
      expect(
        const TvCatalogProviderMapping(provider: 'poseidon', slug: 'x').toCleanJson(),
        isNull,
      );
      final ok = await client.contributeTitle(item: movie, embeds: collected);
      expect(ok, isTrue);
      expect(jsonEncode(contributedBody).contains('.m3u8'), isFalse);
      final mappings =
          ((contributedBody!['title'] as Map)['providerMappings'] as List);
      expect(mappings.length, 1);
      expect(
        ((mappings.first as Map)['pageUrl'] as String).startsWith('https://'),
        isTrue,
      );

      final hit = await client.lookupTitle(item: movie);
      expect(hit, isNotNull);
      final embeds = hit!.embedsFor();
      expect(embeds.length, 1);
      expect(embeds.first.embedHost, 'streamwish');
      expect(embeds.first.embedUrl, 'https://swhoi.com/e/clean123');
    });
  });

  group('Fase 3 — deadTitles, channelOverrides en vivo y /v1/tv/catalog/verified', () {
    test('deadTitles de resolver-config oculta por titleKey en catálogo y búsqueda sin OTA', () {
      final cfg = RemoteProvidersConfig.instance;
      var notified = 0;
      void onChange() => notified++;
      cfg.addListener(onChange);
      addTearDown(() => cfg.removeListener(onChange));

      cfg.applyMap({
        'deadTitles': ['1384216', 'slug:serieskao:supernatural'],
      });
      expect(notified, greaterThanOrEqualTo(1));

      const deadMovie = VodItem(
        id: 'pos_1384216',
        title: 'La guerra de los últimos',
        provider: 'poseidon',
        slug: 'movies/1384216/la-guerra-de-los-ultimos',
      );
      const deadSeries = VodItem(
        id: 'sk_supernatural',
        title: 'Sobrenatural',
        isSeries: true,
        provider: 'serieskao',
        slug: 'supernatural',
      );
      const aliveMovie = VodItem(
        id: 'pos_27205',
        title: 'El Origen',
        provider: 'poseidon',
        slug: 'movies/27205/el-origen',
      );

      expect(cfg.isItemDeadOrBlocked(deadMovie), isTrue);
      expect(cfg.isItemDeadOrBlocked(deadSeries), isTrue);
      expect(cfg.isItemDeadOrBlocked(aliveMovie), isFalse);

      // Ni SeriesHealthService ni búsqueda deben revivir deadTitles remotos.
      final filtered = SeriesHealthService.instance.filterAndRankItems(
        [deadMovie, deadSeries, aliveMovie],
      );
      expect(filtered.map((e) => e.id).toList(), ['pos_27205']);
      expect(
        SeriesHealthService.instance.filterAndRankItems([deadMovie]),
        isEmpty,
      );
      expect(
        VodCatalogService.filterAndRankSearchResults([deadSeries], 'Sobrenatural'),
        isEmpty,
      );
    });

    test('GET /v1/tv/catalog/verified usa Bearer + ETag/304 (TTL 30 min) y prioriza filas', () async {
      var now = DateTime(2026, 12, 30, 5, 0);
      var calls = 0;
      String? lastIfNoneMatch;

      final client = InutixTvCatalogCacheClient(
        baseUrls: const ['https://api.inutix.com'],
        bearerTokenProvider: () => 'tok-verified',
        clock: () => now,
        httpGet: (uri, headers, timeout) async {
          calls++;
          expect(uri.path, '/v1/tv/catalog/verified');
          expect(uri.queryParameters['section'], 'movies');
          expect(headers['Authorization'], 'Bearer tok-verified');
          lastIfNoneMatch = headers['If-None-Match'];
          if (calls == 1) {
            return TvCatalogHttpResponse(
              statusCode: 200,
              etag: '"ver-movies-1"',
              cacheControl: 'private, max-age=1800',
              body: jsonEncode({
                'section': 'movies',
                'titleKeys': ['27205'],
                'items': [
                  {
                    'id': 'pos_999001',
                    'tmdbId': 999001,
                    'mediaType': 'movie',
                    'title': 'Estreno Verificado',
                    'poster': 'https://image.tmdb.org/t/p/w500/ver.jpg',
                    'provider': 'poseidon',
                    'slug': 'movies/999001/estreno-verificado',
                  },
                ],
              }),
            );
          }
          return const TvCatalogHttpResponse(
            statusCode: 304,
            etag: '"ver-movies-1"',
            cacheControl: 'private, max-age=1800',
          );
        },
      );

      // 1. Primera carga -> 200 OK con ETag
      final first = await client.lookupVerifiedSection('movies');
      expect(first, isNotNull);
      expect(calls, 1);
      expect(first!.etag, '"ver-movies-1"');
      expect(first.verifiedKeys, contains('27205'));

      // 2. Dentro de los 30 min -> caché en memoria (0 llamadas red)
      now = now.add(const Duration(minutes: 10));
      final mem = await client.lookupVerifiedSection('movies');
      expect(mem, isNotNull);
      expect(calls, 1);

      // 3. Pasados 31 min -> If-None-Match -> 304 Not Modified renueva TTL 30 min
      now = now.add(const Duration(minutes: 25));
      final renewed = await client.lookupVerifiedSection('movies');
      expect(renewed, isNotNull);
      expect(calls, 2);
      expect(lastIfNoneMatch, '"ver-movies-1"');

      // 4. Priorización en fila de películas (y oculta deadTitles)
      RemoteProvidersConfig.instance.applyMap({
        'deadTitles': ['1384216'],
      });
      const localList = [
        VodItem(
          id: 'pos_1384216',
          title: 'Película Muerta',
          provider: 'poseidon',
          slug: 'movies/1384216/muerta',
        ),
        VodItem(
          id: 'pos_111',
          title: 'Película Normal',
          provider: 'poseidon',
          slug: 'movies/111/normal',
        ),
        VodItem(
          id: 'pos_27205',
          title: 'El Origen',
          provider: 'poseidon',
          slug: 'movies/27205/el-origen',
        ),
      ];
      final ranked = client.prioritizeVerified(localList, section: 'movies');
      expect(ranked.any((e) => e.id == 'pos_1384216'), isFalse);
      expect(ranked[0].id, 'pos_27205');
      expect(ranked[1].id, 'pos_999001');
      expect(ranked[2].id, 'pos_111');
    });
  });
}
