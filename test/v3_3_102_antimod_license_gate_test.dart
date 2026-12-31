import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/cuevana_poseidon_service.dart';
import 'package:tubotv/services/epg_service.dart';
import 'package:tubotv/services/jkanime_service.dart';
import 'package:tubotv/services/live_tv_sync_service.dart';
import 'package:tubotv/services/pelisflix_service.dart';
import 'package:tubotv/services/remote_catalog_service.dart';
import 'package:tubotv/services/remote_providers_config.dart';
import 'package:tubotv/services/serieskao_service.dart';
import 'package:tubotv/services/tioanime_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    RemoteProvidersConfig.instance.resetToDefaults();
    RemoteCatalogService.instance.resetForTest();
    EpgService.instance.resetForTest();
  });

  tearDown(() {
    RemoteProvidersConfig.instance.resetToDefaults();
    RemoteCatalogService.instance.resetForTest();
    EpgService.instance.resetForTest();
  });

  group('Anti-Mod (Fase 1 + 3) — Cero semillas ni dominios hardcodeados en APK', () {
    test('assets/channels_master.json y assets/vod_master.json eliminados de disco y pubspec.yaml', () {
      expect(File('assets/channels_master.json').existsSync(), isFalse);
      expect(File('assets/vod_master.json').existsSync(), isFalse);

      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec.contains('channels_master.json'), isFalse);
      expect(pubspec.contains('vod_master.json'), isFalse);
    });

    test('RemoteProvidersConfig arranca con 0 espejos VOD/Anime/Embeds/IPTV hasta recibir licencia', () {
      final cfg = RemoteProvidersConfig.instance;
      expect(cfg.hasAnyProviderMirrors, isFalse);
      expect(cfg.poseidonMirrors, isEmpty);
      expect(cfg.pelisflixMirrors, isEmpty);
      expect(cfg.seriesKaoBaseUrl, isEmpty);
      expect(cfg.jkAnimeBaseUrl, isEmpty);
      expect(cfg.tioAnimeBaseUrl, isEmpty);
      expect(cfg.vidHideMirrors, isEmpty);
      expect(cfg.streamWishMirrors, isEmpty);
      expect(cfg.liveBackupFeeds, isEmpty);
      expect(cfg.effectiveProvidersFor('movies'), isEmpty);
      expect(cfg.effectiveProvidersFor('series'), isEmpty);
      expect(cfg.effectiveProvidersFor('anime'), isEmpty);
      expect(cfg.liveAuthCatalogUrl, 'https://api.inutix.com/v1/tv/live/catalog');
      expect(cfg.liveAuthEpgUrl, 'https://api.inutix.com/v1/tv/live/epg');
    });

    test('Sin licencia/espejos todos los scrapers y LiveTvSyncService devuelven vacío sin lanzar excepción', () async {
      expect(PelisflixService.baseUrl, isEmpty);
      expect(await PelisflixService().fetchMovies(), isEmpty);
      expect(await PelisflixService().fetchSeries(), isEmpty);
      expect(await PelisflixService().search('batman'), isEmpty);
      expect(await CuevanaPoseidonService().fetchMovies(), isEmpty);
      expect(await CuevanaPoseidonService().fetchSeries(), isEmpty);
      expect(await SeriesKaoService().fetchPopularSeries(), isEmpty);
      expect(await JkAnimeService().fetchDirectory(), isEmpty);
      expect(await TioAnimeService().fetchDirectory(), isEmpty);
      expect(await TioAnimeService().search('naruto'), isEmpty);
      expect(await LiveTvSyncService.instance.syncAndMerge(const []), isEmpty);
    });
  });

  group('Anti-Mod — Live TV (/v1/tv/live/catalog) y EPG (/v1/tv/live/epg) bajo Bearer Auth', () {
    test('Live catalog exige Bearer, soporta ETag/304, failover a backup y purga caché en 401/403', () async {
      final tmpDir = await Directory.systemTemp.createTemp('antimod_live_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });

      final svc = RemoteCatalogService.instance;
      svc.cacheDirForTest = tmpDir.path;
      svc.minValidChannelCount = 1;
      svc.liveCatalogUrlsOverride = const [
        'https://api.inutix.com/v1/tv/live/catalog',
        'https://backup.inutix.com/v1/tv/live/catalog',
      ];

      // 1. Sin token: 0 peticiones HTTP, devuelve lista vacía.
      var httpCalls = 0;
      svc.bearerTokenProviderOverride = () => '';
      final noAuthRes = await svc.refreshLiveChannels(
        force: true,
        client: MockClient((_) async {
          httpCalls++;
          return http.Response('[]', 200);
        }),
      );
      expect(noAuthRes, isEmpty);
      expect(httpCalls, 0);

      // 2. Con token válido: primario 500 -> failover a backup.inutix.com 200 + ETag.
      svc.bearerTokenProviderOverride = () => 'jwt-active-123';
      final visitedHosts = <String>[];
      String? seenAuth;
      String? seenIfNoneMatch;

      final payload = jsonEncode([
        {
          'id': 'mx_azteca',
          'name': 'Azteca Uno',
          'logo': '',
          'group': 'México',
          'country': 'MX',
          'sources': [
            {'url': 'https://cdn.example/azteca.m3u8', 'quality': 'HD'},
          ],
        },
      ]);

      final failoverClient = MockClient((req) async {
        visitedHosts.add(req.url.host);
        seenAuth = req.headers['Authorization'];
        seenIfNoneMatch = req.headers['If-None-Match'];
        if (req.url.host == 'api.inutix.com') {
          return http.Response('upstream error', 502);
        }
        return http.Response(
          payload,
          200,
          headers: {'etag': '"live-v1"'},
        );
      });

      final fetched = await svc.refreshLiveChannels(
        force: true,
        client: failoverClient,
      );
      expect(visitedHosts, ['api.inutix.com', 'backup.inutix.com']);
      expect(seenAuth, 'Bearer jwt-active-123');
      expect(fetched, hasLength(1));
      expect(fetched!.first.name, 'Azteca Uno');
      expect(await svc.loadCachedLiveChannels(), hasLength(1));

      // 3. Revalidación con If-None-Match -> 304 Not Modified conserva caché.
      final notModifiedClient = MockClient((req) async {
        seenIfNoneMatch = req.headers['If-None-Match'];
        return http.Response('', 304, headers: {'etag': '"live-v1"'});
      });
      final res304 = await svc.refreshLiveChannels(
        force: true,
        client: notModifiedClient,
      );
      expect(res304, isNull);
      expect(seenIfNoneMatch, '"live-v1"');
      expect(await svc.loadCachedLiveChannels(), hasLength(1));

      // 4. Licencia vencida/bloqueada (403): purga caché en disco y devuelve [].
      final deniedHosts = <String>[];
      final deniedClient = MockClient((req) async {
        deniedHosts.add(req.url.host);
        return http.Response('{"error":"license_expired"}', 403);
      });
      final res403 = await svc.refreshLiveChannels(
        force: true,
        client: deniedClient,
      );
      expect(res403, isEmpty);
      expect(deniedHosts, ['api.inutix.com']); // sin failover inútil en 403
      expect(await svc.loadCachedLiveChannels(), isEmpty);
      expect(
        File('${tmpDir.path}/inutix_remote_live_channels_v1.json').existsSync(),
        isFalse,
      );
    });

    test('EPG exige Bearer, soporta ETag/304, failover a backup y purga caché en 401', () async {
      final tmpDir = await Directory.systemTemp.createTemp('antimod_epg_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });

      final now = DateTime.utc(2026, 12, 31, 18, 0);
      final epg = EpgService.instance;
      epg.cacheDirForTest = tmpDir.path;
      epg.epgUrlsOverride = const [
        'https://api.inutix.com/v1/tv/live/epg',
        'https://backup.inutix.com/v1/tv/live/epg',
      ];
      epg.bearerTokenProviderOverride = () => 'jwt-epg-ok';

      final hosts = <String>[];
      final client200 = MockClient((req) async {
        hosts.add(req.url.host);
        expect(req.headers['Authorization'], 'Bearer jwt-epg-ok');
        if (req.url.host == 'api.inutix.com') {
          return http.Response('timeout', 503);
        }
        return http.Response(
          jsonEncode({
            'Azteca Uno': [
              {
                't': 'Noticiero Estelar',
                's': now.subtract(const Duration(minutes: 15)).millisecondsSinceEpoch,
                'e': now.add(const Duration(minutes: 45)).millisecondsSinceEpoch,
              },
            ],
          }),
          200,
          headers: {'etag': '"epg-v1"'},
        );
      });

      await epg.syncIfStale(client: client200, force: true);
      expect(hosts, ['api.inutix.com', 'backup.inutix.com']);
      const azteca = Channel(id: 'az', name: 'Azteca Uno HD', sources: []);
      expect(epg.guideFor(azteca, now: now).current?.title, 'Noticiero Estelar');
      expect(File('${tmpDir.path}/inutix_remote_epg_v1.json').existsSync(), isTrue);

      // 304 Not Modified conserva la guía
      String? seenEtag;
      await epg.syncIfStale(
        force: true,
        client: MockClient((req) async {
          seenEtag = req.headers['If-None-Match'];
          return http.Response('', 304);
        }),
      );
      expect(seenEtag, '"epg-v1"');
      expect(epg.guideFor(azteca, now: now).current?.title, 'Noticiero Estelar');

      // 401 Unauthorized purga memoria y disco
      await epg.syncIfStale(
        force: true,
        client: MockClient((_) async => http.Response('{"error":"unauthorized"}', 401)),
      );
      expect(epg.guideFor(azteca, now: now).hasInfo, isFalse);
      expect(File('${tmpDir.path}/inutix_remote_epg_v1.json').existsSync(), isFalse);
    });
  });

  group('Anti-Mod — /v1/tv/resolver-config en 401/403 purga todo en cascada', () {
    test('403 en resolver-config borra espejos, SharedPreferences y dispara purgers registrados', () async {
      final tmpDir = await Directory.systemTemp.createTemp('antimod_cascade_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });

      final cfg = RemoteProvidersConfig.instance;
      cfg.bearerTokenProviderOverride = () => 'jwt-valid';
      cfg.baseUrlsOverride = ['https://api.inutix.com'];

      var purgerCalled = false;
      cfg.registerAuthRevokedPurger('test_antimod_purger', () async {
        purgerCalled = true;
      });

      // 1. Cargar config autorizada con espejos + liveTv.authCatalogUrl/authEpgUrl/backupFeeds
      cfg.httpGetOverride = (uri, headers, timeout) async {
        expect(headers['Authorization'], 'Bearer jwt-valid');
        return TvResolverConfigHttpResponse(
          statusCode: 200,
          etag: '"rev-antimod-1"',
          body: jsonEncode({
            'schemaVersion': 1,
            'revision': 'r1',
            'ttlSeconds': 900,
            'providers': {
              'poseidon': {
                'enabled': true,
                'mirrors': ['https://poseidon.example'],
              },
              'jkanime': {
                'enabled': true,
                'mirrors': ['https://jkanime.example'],
              },
            },
            'liveTv': {
              'authCatalogUrl': 'https://api.inutix.com/v1/tv/live/catalog',
              'authEpgUrl': 'https://api.inutix.com/v1/tv/live/epg',
              'backupFeeds': [
                {
                  'url': 'https://feeds.example/mx.m3u',
                  'group': 'México',
                  'country': 'MX',
                  'kind': 'm3u',
                },
              ],
            },
          }),
        );
      };

      await cfg.loadAndRefresh(force: true);
      expect(cfg.hasAnyProviderMirrors, isTrue);
      expect(cfg.poseidonMirrors, ['https://poseidon.example']);
      expect(cfg.jkAnimeBaseUrl, 'https://jkanime.example');
      expect(cfg.liveBackupFeeds, hasLength(1));
      expect(cfg.liveBackupFeeds.first.url, 'https://feeds.example/mx.m3u');

      // 2. Servidor revoca licencia (403) -> purga memoria, disco y dispara purgers
      cfg.httpGetOverride = (uri, headers, timeout) async =>
          const TvResolverConfigHttpResponse(statusCode: 403, body: '{"error":"forbidden"}');
      await cfg.loadAndRefresh(force: true);

      expect(purgerCalled, isTrue);
      expect(cfg.hasAnyProviderMirrors, isFalse);
      expect(cfg.poseidonMirrors, isEmpty);
      expect(cfg.jkAnimeBaseUrl, isEmpty);
      expect(cfg.liveBackupFeeds, isEmpty);
      expect(cfg.effectiveProvidersFor('movies'), isEmpty);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('inutix_remote_providers_cfg_v1'), isNull);
      expect(prefs.getString('inutix_remote_providers_etag_v1'), isNull);
    });
  });
}
