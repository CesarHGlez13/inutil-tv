import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/artwork_cache_service.dart';
import 'package:tubotv/services/coalesced_cloud_writer.dart';
import 'package:tubotv/services/firebase_config.dart';
import 'package:tubotv/services/firebase_firestore_service.dart';
import 'package:tubotv/services/hls_stream_proxy.dart';
import 'package:tubotv/services/media_vault/inutix_media_vault_client.dart';
import 'package:tubotv/services/media_vault/media_vault_bridge.dart';
import 'package:tubotv/services/network_config_service.dart';
import 'package:tubotv/services/playback_quality_and_timing.dart';
import 'package:tubotv/services/shared_http_pool.dart';
import 'package:tubotv/services/tv_remote_service.dart';

void main() {
  setUp(() {
    NetworkConfigService.instance.resetForTest();
    FirebaseConfig.resetRelayReachability();
  });

  tearDown(() {
    NetworkConfigService.instance.resetForTest();
    FirebaseConfig.resetRelayReachability();
  });

  group('1. Eliminación de tormentas TCP en datos móviles', () {
    test('pickBestLanIpv4 excluye todas las interfaces celulares/túnel y 10.0.2.2', () {
      final onlyCellularAndTunnel = <({String name, String address})>[
        (name: 'rmnet_data0', address: '10.128.45.2'),
        (name: 'v4-rmnet_data2', address: '172.20.14.9'),
        (name: 'r_rmnet_data1', address: '10.10.10.5'),
        (name: 'ccmni0', address: '10.42.0.12'),
        (name: 'pdp0', address: '172.16.8.4'),
        (name: 'wwan0', address: '10.88.1.2'),
        (name: 'tun0', address: '10.8.0.2'),
        (name: 'ppp0', address: '172.18.0.5'),
        (name: 'clat4', address: '192.0.0.4'),
        (name: 'v4-clat', address: '192.168.50.2'),
        (name: 'epdg0', address: '10.20.30.40'),
        (name: 'seth_lte0', address: '10.11.12.13'),
        (name: 'wlan0', address: '10.0.2.2'),
      ];
      expect(TvRemoteService.pickBestLanIpv4(onlyCellularAndTunnel), isNull);

      final withWifi = [
        ...onlyCellularAndTunnel,
        (name: 'wlan0', address: '192.168.100.30'),
      ];
      expect(TvRemoteService.pickBestLanIpv4(withWifi), '192.168.100.30');
    });

    test('FirebaseConfig.probeRelayReachability se cortocircuita en datos móviles', () async {
      FirebaseConfig.relayHostOverrideForTest = '192.168.100.27';
      NetworkConfigService.instance.setTransportForTest(NetworkTransport.cellular);

      final reachable = await FirebaseConfig.probeRelayReachability();
      expect(reachable, isFalse);
      expect(FirebaseConfig.relayReachabilityState, isFalse);
      expect(FirebaseConfig.relayRecoveryWorthy, isFalse);
    });

    test('SharedHttpPool y clientes keep-alive acotan maxConnectionsPerHost=2 y exponen resetHttpClient()', () {
      expect(SharedHttpPool.scrapers.maxConnectionsPerHost, 2);
      expect(SharedHttpPool.metadata.maxConnectionsPerHost, 2);
      expect(SharedHttpPool.validation.maxConnectionsPerHost, 2);
      expect(SharedHttpPool.scrapers.connectionTimeout.inSeconds, lessThanOrEqualTo(5));
      expect(SharedHttpPool.scrapers.idleTimeout.inSeconds, 15);

      // Todos exponen resetHttpClient() sin lanzar excepciones.
      expect(() => SharedHttpPool.resetAll(), returnsNormally);
      expect(() => InutilFirestoreService.instance.resetHttpClient(), returnsNormally);
      expect(() => ArtworkCacheService.instance.resetHttpClient(), returnsNormally);
      expect(() => InutixMediaVaultClient.resetHttpClient(), returnsNormally);
      expect(() => InutixMediaVaultBridge.instance.resetHttpClient(), returnsNormally);
      expect(() => HlsStreamProxy.instance.resetHttpClient(), returnsNormally);
      expect(() => TvRemoteService.instance.resetHttpClient(), returnsNormally);
    });
  });

  group('2. Escrituras cloud serializadas y debounced', () {
    test('debounce adaptativo: 2500ms en datos móviles, 1200ms en Wi-Fi', () {
      NetworkConfigService.instance.setTransportForTest(NetworkTransport.cellular);
      expect(
        NetworkConfigService.instance.cloudWriteDebounce,
        const Duration(milliseconds: 2500),
      );
      NetworkConfigService.instance.setTransportForTest(NetworkTransport.wifi);
      expect(
        NetworkConfigService.instance.cloudWriteDebounce,
        const Duration(milliseconds: 1200),
      );
    });

    test('CoalescedCloudWriter colapsa 10 cambios rápidos en 1 escritura y serializa en vuelo', () async {
      final written = <int>[];
      var concurrent = 0;
      var peakConcurrent = 0;
      final firstGate = Completer<void>();

      final writer = CoalescedCloudWriter<int>(
        debounceProvider: () => const Duration(milliseconds: 30),
        writer: (v) async {
          concurrent++;
          if (concurrent > peakConcurrent) peakConcurrent = concurrent;
          written.add(v);
          if (written.length == 1) {
            await firstGate.future;
          }
          concurrent--;
        },
      );

      // 10 cambios en ráfaga rápida durante ventana debounce -> colapsados al último (10).
      for (var i = 1; i <= 10; i++) {
        writer.schedule(i);
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(written, [10]);
      expect(writer.isInFlight, isTrue);

      // Llegan 5 cambios más mientras la escritura #1 sigue en vuelo -> colapsados al último (15).
      for (var i = 11; i <= 15; i++) {
        writer.schedule(i);
      }
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(written, [10]); // sigue bloqueado por 1 sola escritura en vuelo

      firstGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(written, [10, 15]);
      expect(peakConcurrent, 1);
      expect(writer.coalescedDrops, greaterThanOrEqualTo(13));
    });
  });

  group('3. Prioridad total en datos móviles y handoff Wi-Fi ↔ Datos', () {
    test('CellularDeferredTask cancela peticiones no críticas en ráfaga celular y ejecuta en 0ms en Wi-Fi', () async {
      NetworkConfigService.instance.setTransportForTest(NetworkTransport.cellular);
      expect(
        NetworkConfigService.instance.cellularBackgroundSettleDelay.inMilliseconds,
        inInclusiveRange(1200, 1500),
      );

      final fired = <int>[];
      final task = CellularDeferredTask();
      for (var i = 1; i <= 10; i++) {
        final v = i;
        task.schedule(
          () => fired.add(v),
          overrideDelay: const Duration(milliseconds: 50),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(fired, [10]);

      // En Wi-Fi es inmediato (0 ms).
      NetworkConfigService.instance.setTransportForTest(NetworkTransport.wifi);
      expect(
        NetworkConfigService.instance.cellularBackgroundSettleDelay,
        Duration.zero,
      );
      task.schedule(() => fired.add(99));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fired, [10, 99]);
    });

    test('Handoff Datos → Wi-Fi → Datos → Wi-Fi actualiza tier, reinicia pools e invalida cachés IP', () {
      var resetCount = 0;
      var ipInvalidated = 0;
      final transitions = <String>[];

      NetworkConfigService.instance.registerHttpClientResetter(
        'test_pool',
        () => resetCount++,
      );
      NetworkConfigService.instance.registerIpCacheInvalidator(
        'test_ip_cache',
        () => ipInvalidated++,
      );
      void listener(NetworkTransport from, NetworkTransport to) {
        transitions.add('${from.name}->${to.name}');
      }

      NetworkConfigService.instance.addTransportHandoffListener(listener);
      addTearDown(
        () => NetworkConfigService.instance.removeTransportHandoffListener(listener),
      );

      NetworkConfigService.instance.setTransportForTest(NetworkTransport.cellular);
      expect(NetworkConfigService.instance.networkTier, 'restricted');

      NetworkConfigService.instance.simulateTransportHandoffForTest(NetworkTransport.wifi);
      expect(NetworkConfigService.instance.networkTier, 'full');

      NetworkConfigService.instance.simulateTransportHandoffForTest(NetworkTransport.cellular);
      expect(NetworkConfigService.instance.networkTier, 'restricted');

      NetworkConfigService.instance.simulateTransportHandoffForTest(NetworkTransport.wifi);
      expect(NetworkConfigService.instance.networkTier, 'full');

      expect(transitions, [
        'cellular->wifi',
        'wifi->cellular',
        'cellular->wifi',
      ]);
      expect(resetCount, 3);
      expect(ipInvalidated, 3);
      expect(NetworkConfigService.instance.transportGeneration, 3);
    });
  });

  group('4. Calidad honesta, perfil libmpv móvil/TV Box y log [TvPlayerTiming]', () {
    test('formatDecodedVideoBadge refleja solo dimensiones y HDR reales decodificados', () {
      expect(
        PlaybackQualityAndTiming.formatDecodedVideoBadge(width: 0, height: 0),
        '',
      );
      expect(
        PlaybackQualityAndTiming.formatDecodedVideoBadge(width: 3840, height: 2160),
        '4K',
      );
      expect(
        PlaybackQualityAndTiming.formatDecodedVideoBadge(
          width: 3840,
          height: 2160,
          gamma: 'pq',
          primaries: 'bt.2020',
        ),
        '4K HDR',
      );
      expect(
        PlaybackQualityAndTiming.formatDecodedVideoBadge(width: 1920, height: 1080),
        '1080p',
      );
      expect(
        PlaybackQualityAndTiming.formatDecodedVideoBadge(width: 1280, height: 720),
        '720p',
      );
      expect(
        PlaybackQualityAndTiming.formatDecodedVideoBadge(width: 854, height: 480),
        '480p',
      );
    });

    test('buildMpvProps reduce buffer y timeouts en datos móviles para evitar bufferbloat', () {
      final cellularVod = PlaybackQualityAndTiming.buildMpvProps(
        isCellular: true,
        isTv: false,
        isVod: true,
        ultraBuffer: true,
        audioNormalize: false,
      );
      final wifiVod = PlaybackQualityAndTiming.buildMpvProps(
        isCellular: false,
        isTv: false,
        isVod: true,
        ultraBuffer: true,
        audioNormalize: false,
      );
      expect(cellularVod['demuxer-max-bytes'], '12MiB');
      expect(cellularVod['demuxer-readahead-secs'], '14');
      expect(cellularVod['network-timeout'], '15');
      expect(wifiVod['demuxer-max-bytes'], '64MiB');
      expect(wifiVod['network-timeout'], '20');
    });

    test('formatTimingLog cumple el formato exacto [TvPlayerTiming]', () {
      final line = PlaybackQualityAndTiming.formatTimingLog(
        net: 'cellular',
        tier: 'restricted',
        resolveMs: 420,
        loadMs: 780,
        totalMs: 1200,
        src: 'cdn.example.com',
      );
      expect(
        line,
        '[TvPlayerTiming] net=cellular tier=restricted resolve=420ms load=780ms total=1200ms src=cdn.example.com',
      );
    });
  });
}
