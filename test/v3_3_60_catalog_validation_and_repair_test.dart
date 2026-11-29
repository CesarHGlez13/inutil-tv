import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/live_tv_sync_service.dart';
import 'package:tubotv/services/remote_providers_config.dart';
import 'package:tubotv/services/series_health_service.dart';
import 'package:tubotv/services/stream_validator.dart';
import 'package:tubotv/services/vod_catalog_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DeadStreamRegistry.instance.resetForTest();
  });

  group('Catálogos validados y espejos vivos', () {
    test('channels_master.json quedó limpio sin URLs muertas conocidas ni duplicadas',
        () {
      final list = jsonDecode(
        File('assets/channels_master.json').readAsStringSync(),
      ) as List;

      expect(list.length, greaterThan(1000));

      final urls = <String>{};
      var hasEspnDeportes = false;
      var hasHboCine = false;
      for (final raw in list) {
        final ch = raw as Map<String, dynamic>;
        final sources = (ch['sources'] as List?) ?? const [];
        expect(sources, isNotEmpty, reason: 'Canal sin fuentes: ${ch['name']}');
        for (final s in sources) {
          final u = (s as Map<String, dynamic>)['url'] as String;
          expect(urls.add(u), isTrue, reason: 'URL duplicada: $u');
          expect(u.contains('stream.mcquack.net'), isFalse);
          expect(u.contains('190.61.47.54:8000'), isFalse);
        }
        final name = (ch['name'] ?? '').toString().toLowerCase();
        final group = (ch['group'] ?? '').toString();
        if (name.contains('espn') && group == 'Deportes') hasEspnDeportes = true;
        if (name.contains('hbo') && group == 'Cine y Series') hasHboCine = true;
      }
      expect(hasEspnDeportes, isTrue);
      expect(hasHboCine, isTrue);
    });

    test('RemoteProvidersConfig.defaultVidHideMirrors excluye hosts 522 caídos', () {
      const dead522 = [
        'vidhidevip.com',
        'vidhideplus.com',
        'bingezove.com',
        'niikaplayerr.com',
      ];
      for (final host in dead522) {
        expect(
          RemoteProvidersConfig.defaultVidHideMirrors.contains(host),
          isFalse,
          reason: '$host regresaba HTTP 522 y debe quedar fuera',
        );
      }
      expect(
        RemoteProvidersConfig.defaultVidHideMirrors,
        containsAll(['callistanise.com', 'peytonepre.com', 'smoothpre.com', 'dhtpre.com']),
      );
    });
  });

  group('DeadStreamRegistry y auto-reparación en runtime', () {
    test('reordena fuentes sanas antes de caídas, ignora localhost y limpia al revivir',
        () {
      final reg = DeadStreamRegistry.instance;
      const deadUrl = 'https://cdn.example.com/dead.m3u8';
      const liveUrl = 'https://cdn.example.com/live.m3u8';
      const localUrl = 'http://127.0.0.1:45555/proxy.m3u8';

      reg.recordDead(deadUrl);
      reg.recordDead(localUrl);

      expect(reg.isDead(deadUrl), isTrue);
      expect(reg.isDead(localUrl), isFalse);

      final ordered = reg.orderHealthyFirst(
        const [
          StreamSource(url: deadUrl, quality: 'SD'),
          StreamSource(url: liveUrl, quality: 'HD'),
        ],
        dropDeadIfHealthyExists: true,
      );
      expect(ordered.map((e) => e.url).toList(), [liveUrl]);

      // Al pasar TTL de 12h deja de bloquearse automáticamente
      final future = DateTime.now().add(const Duration(hours: 13));
      expect(reg.isDead(deadUrl, now: future), isFalse);

      // Si vuelve a responder viva, se limpia de inmediato
      reg.recordDead(deadUrl);
      reg.recordAlive(deadUrl);
      expect(reg.isDead(deadUrl), isFalse);
    });

    test('LiveTvSyncService.mergeChannels no se bloquea con 4 fuentes muertas y adopta respaldo',
        () {
      final reg = DeadStreamRegistry.instance;
      const deadUrls = [
        'https://dead1.example.com/live.m3u8',
        'https://dead2.example.com/live.m3u8',
        'https://dead3.example.com/live.m3u8',
        'https://dead4.example.com/live.m3u8',
      ];
      for (final u in deadUrls) {
        reg.recordDead(u);
      }

      const base = [
        Channel(
          id: 'espn_mx',
          name: 'ESPN',
          group: 'Deportes',
          sources: [
            StreamSource(url: 'https://dead1.example.com/live.m3u8'),
            StreamSource(url: 'https://dead2.example.com/live.m3u8'),
            StreamSource(url: 'https://dead3.example.com/live.m3u8'),
            StreamSource(url: 'https://dead4.example.com/live.m3u8'),
          ],
        ),
      ];
      const remote = [
        Channel(
          id: 'tdt_espn',
          name: 'ESPN HD',
          group: 'Deportes',
          sources: [
            StreamSource(url: 'https://backup.example.com/espn.m3u8', server: 'tdt'),
          ],
        ),
      ];

      final merged = LiveTvSyncService.mergeChannels(
        base,
        remote,
        deadRegistry: reg,
      );
      expect(merged.length, 1);
      expect(merged.first.sources.map((s) => s.url).toList(), [
        'https://backup.example.com/espn.m3u8',
      ]);
    });

    test('LiveTvSyncService.repairChannel reemplaza un canal totalmente caído con respaldo vivo',
        () async {
      final reg = DeadStreamRegistry.instance;
      const brokenChannel = Channel(
        id: 'az_cinema',
        name: 'Az Cinema',
        group: 'Cine y Series',
        sources: [
          StreamSource(url: 'https://broken.example.com/az.m3u8'),
        ],
      );

      final repaired = await LiveTvSyncService.instance.repairChannel(
        brokenChannel,
        deadRegistry: reg,
        remoteBackupLoader: () async => const [
          Channel(
            id: 'sync_az_cinema',
            name: 'Az Cinema HD',
            group: 'Cine y Series',
            sources: [
              StreamSource(url: 'https://dead-cand.example.com/az.m3u8'),
              StreamSource(url: 'https://working-cand.example.com/az.m3u8', server: 'iptv-sync'),
            ],
          ),
        ],
        probe: (url, headers) async {
          if (url == 'https://working-cand.example.com/az.m3u8') {
            return const StreamProbeResult(
              status: StreamValidationStatus.valid,
              latencyMs: 120,
              bytesPerSec: 900000,
              bytesRead: 4096,
            );
          }
          return const StreamProbeResult(status: StreamValidationStatus.invalid);
        },
      );

      expect(repaired, isNotNull);
      expect(repaired!.sources.single.url, 'https://working-cand.example.com/az.m3u8');
      expect(reg.isDead('https://broken.example.com/az.m3u8'), isTrue);
      expect(reg.isDead('https://dead-cand.example.com/az.m3u8'), isTrue);
      expect(reg.isDead('https://working-cand.example.com/az.m3u8'), isFalse);
    });

    test('SeriesHealthService.filterAndRankItems también oculta películas y anime caídos',
        () async {
      final health = SeriesHealthService.instance;
      await health.recordFailure('Pelicula Rota Test 99');
      await health.recordFailure('Pelicula Rota Test 99');
      await health.recordFailure('Anime Roto Test 99');
      await health.recordFailure('Anime Roto Test 99');

      const brokenMovie = VodItem(
        id: 'm_broken',
        title: 'Pelicula Rota Test 99',
        slug: 'pelicula-rota-test-99',
        isSeries: false,
        provider: 'poseidon',
      );
      const healthyMovie = VodItem(
        id: 'm_ok',
        title: 'Pelicula Viva Test 99',
        slug: 'pelicula-viva-test-99',
        isSeries: false,
        provider: 'poseidon',
      );
      const brokenAnime = VodItem(
        id: 'jk_broken',
        title: 'Anime Roto Test 99',
        slug: 'anime-roto-test-99',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      const healthyAnime = VodItem(
        id: 'jk_ok',
        title: 'Anime Vivo Test 99',
        slug: 'anime-vivo-test-99',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );

      final filteredMovies = health.filterAndRankItems([brokenMovie, healthyMovie]);
      expect(filteredMovies.map((e) => e.id).toList(), ['m_ok']);
      final filteredAnime = health.filterAndRankItems([brokenAnime, healthyAnime]);
      expect(filteredAnime.map((e) => e.id).toList(), ['jk_ok']);
    });

    test('VodCatalogService relega URLs de episodios/anime ya marcadas como caídas',
        () async {
      final vod = VodCatalogService();
      const deadEpUrl = 'https://cdn.example.com/ep_dead.m3u8';
      const aliveEpUrl = 'https://cdn.example.com/ep_alive.m3u8';
      DeadStreamRegistry.instance.recordDead(deadEpUrl);
      vod.directProbeOverride = (url, headers) async {
        if (url == aliveEpUrl) {
          return const StreamProbeResult(
            status: StreamValidationStatus.valid,
            latencyMs: 80,
            bytesPerSec: 800000,
            bytesRead: 4096,
          );
        }
        return const StreamProbeResult(status: StreamValidationStatus.invalid);
      };

      const animeItem = VodItem(
        id: 'jk_test',
        title: 'Anime Respaldo Test',
        slug: 'anime-respaldo-test',
        isSeries: true,
        isAnime: true,
        provider: 'jkanime',
      );
      const ep = VodEpisode(
        id: 'ep1',
        episodeNumber: 1,
        title: 'Episodio 1',
        sources: [
          StreamSource(url: deadEpUrl, quality: 'HD'),
          StreamSource(url: aliveEpUrl, quality: 'HD'),
        ],
      );

      final sources = await vod.resolveAllPlaybackSources(animeItem, ep);
      vod.directProbeOverride = null;

      expect(sources.map((s) => s.url).toList(), [aliveEpUrl]);
    });

    test('VodCatalogService rechaza fuente directa inválida y marca la URL como caída',
        () async {
      final vod = VodCatalogService();
      const brokenDirectUrl = 'https://archive.org/download/missing/deleted_404.mp4';
      vod.directProbeOverride = (url, headers) async =>
          const StreamProbeResult(status: StreamValidationStatus.invalid);

      const item = VodItem(
        id: 'classic_broken',
        title: 'zz_nonexistent_title_test_404_check',
        slug: '',
        isSeries: false,
        provider: '',
        sources: [StreamSource(url: brokenDirectUrl, quality: 'HD')],
      );

      final sources = await vod.resolveAllPlaybackSources(item);
      vod.directProbeOverride = null;

      expect(
        sources.any((s) => s.url == brokenDirectUrl),
        isFalse,
        reason: 'No debe devolver una URL directa que falló la sonda en vivo',
      );
      expect(DeadStreamRegistry.instance.isDead(brokenDirectUrl), isTrue);
    });
  });
}
