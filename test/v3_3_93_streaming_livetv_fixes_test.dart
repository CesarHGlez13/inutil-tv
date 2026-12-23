import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/screens/player_screen.dart';
import 'package:tubotv/services/cuevana_poseidon_service.dart';
import 'package:tubotv/services/hls_stream_proxy.dart';
import 'package:tubotv/services/network_config_service.dart';
import 'package:tubotv/services/pelisflix_service.dart';
import 'package:tubotv/services/playback_quality_and_timing.dart';
import 'package:tubotv/services/spatial_audio_service.dart';
import 'package:tubotv/services/stream_validator.dart';
import 'package:tubotv/services/vod_playback_warmup_service.dart';

void main() {
  group('Fix 1 · Prioridad StreamWish MPEG-TS puro + validación BMP', () {
    test('rankExtractedM3u8Urls prioriza premilkyway/hls2 y platformoverview/hls3 sobre /stream/.../master.m3u8', () {
      const hay = '''
        var links = {
          "hls4": "/stream/abc123/master.m3u8",
          "hls2": "https://premilkyway.com/hls2/01/001/master.m3u8?t=xyz",
          "hls3": "https://platformoverview.site/hls3/01/001/master.txt?t=xyz"
        };
      ''';
      final ranked = CuevanaPoseidonService.rankExtractedM3u8Urls(
        hay,
        'embedwish.com',
      );
      expect(ranked.length, 3);
      expect(ranked[0], contains('premilkyway.com/hls2'));
      expect(ranked[1], contains('platformoverview.site/hls3'));
      expect(ranked[2], 'https://embedwish.com/stream/abc123/master.m3u8');
    });

    test('StreamValidator.isPlayableMediaBytes valida BMP con MPEG-TS real y rechaza BMP hueco', () {
      // BMP con 58B de cabecera + 3 paquetes MPEG-TS (0x47 cada 188B) -> válido
      final validBmpTs = List<int>.filled(650, 0x11);
      validBmpTs[0] = 0x42; // 'B'
      validBmpTs[1] = 0x4D; // 'M'
      validBmpTs[58] = 0x47;
      validBmpTs[58 + 188] = 0x47;
      validBmpTs[58 + 376] = 0x47;
      expect(StreamValidator.isPlayableMediaBytes(validBmpTs), isTrue);

      // BMP hueco/basura (sin sync 0x47 cada 188B) -> rechazado
      final hollowBmp = List<int>.filled(650, 0xAA);
      hollowBmp[0] = 0x42;
      hollowBmp[1] = 0x4D;
      expect(StreamValidator.isPlayableMediaBytes(hollowBmp), isFalse);
    });
  });

  group('Fix 2 · Migración StreamWish a vsembed.com (fast-fail)', () {
    test('isVsEmbedRedirect detecta host vsembed.com y SPA Vite sin eval packer', () {
      expect(
        CuevanaPoseidonService.isVsEmbedRedirect(
          Uri.parse('https://vsembed.com/abc123xyz'),
          '<html><body><script src="/assets/index-BVq3m2b1.js"></script></body></html>',
        ),
        isTrue,
      );
      expect(
        CuevanaPoseidonService.isVsEmbedRedirect(
          Uri.parse('https://embedwish.com/e/1vwbw211sec5'),
          '<html><script src="/assets/index-12345.js"></script></html>',
        ),
        isTrue,
      );
      // StreamWish clásico con eval packer NO debe disparar fast-fail
      expect(
        CuevanaPoseidonService.isVsEmbedRedirect(
          Uri.parse('https://embedwish.com/e/1vwbw211sec5'),
          '<html><script>eval(function(p,a,c,k,e,d){return p}())</script></html>',
        ),
        isFalse,
      );
    });
  });

  group('Fix 3 · PelisFlix slugs duplicados y detección temprana CAPTCHA VOE', () {
    test('parseItemsFromHtml conserva slugs duplicados cuando keepDuplicateTitles=true y deduplica por defecto', () {
      const html = '''
        <ul>
          <li>
            <a href="https://pelisflix1.city/pelicula/avengers-doomsday/">
              <img src="https://img.test/poster1.jpg" alt="Avengers: Doomsday">
            </a>
            <span class="Title">Avengers: Doomsday</span>
            <span class="Year">2026</span>
          </li>
          <li>
            <a href="https://pelisflix1.city/pelicula/avengers-doomsday-3/">
              <img src="https://img.test/poster2.jpg" alt="Avengers: Doomsday">
            </a>
            <span class="Title">Avengers: Doomsday</span>
            <span class="Year">2026</span>
          </li>
        </ul>
      ''';
      final svc = PelisflixService();
      final deduped = svc.parseItemsFromHtml(html);
      expect(deduped.length, 1);
      expect(deduped.first.slug, 'avengers-doomsday');

      final withDups = svc.parseItemsFromHtml(html, keepDuplicateTitles: true);
      expect(withDups.length, 2);
      expect(
        withDups.map((e) => e.slug).toList(),
        ['avengers-doomsday', 'avengers-doomsday-3'],
      );
    });

    test('candidateFallbackSlugs genera variantes -3 y -2 para rescate de slugs vacíos', () {
      expect(
        PelisflixService.candidateFallbackSlugs('avengers-doomsday'),
        ['avengers-doomsday-3', 'avengers-doomsday-2'],
      );
      expect(
        PelisflixService.candidateFallbackSlugs('avengers-doomsday-2'),
        ['avengers-doomsday-3', 'avengers-doomsday'],
      );
    });

    test('isVoeCaptchaHtml detecta bloqueos humanos / CAPTCHA y permite HTML limpio', () {
      expect(
        PelisflixService.isVoeCaptchaHtml(
          '<html><body><h1>Confirme que es humano para iniciar el vídeo</h1></body></html>',
        ),
        isTrue,
      );
      expect(
        PelisflixService.isVoeCaptchaHtml(
          '<html><div class="cf-turnstile">Verify you are human</div></html>',
        ),
        isTrue,
      );
      expect(
        PelisflixService.isVoeCaptchaHtml(
          '<html><script type="application/json">["encodedPayload"]</script></html>',
        ),
        isFalse,
      );
    });
  });

  group('Fix 4 · Live TV mdstrm.com / Multimedios sin multiple_requests=1', () {
    test('buildMpvProps(isVod: false) nunca incluye multiple_requests=1 y sí http_persistent=0', () {
      for (final isCellular in const [false, true]) {
        for (final isTv in const [false, true]) {
          final props = PlaybackQualityAndTiming.buildMpvProps(
            isCellular: isCellular,
            isTv: isTv,
            isVod: false,
            ultraBuffer: false,
            audioNormalize: false,
          );
          final lavf = props['stream-lavf-o'] ?? '';
          expect(
            lavf.contains('multiple_requests=1'),
            isFalse,
            reason: 'Live TV (cell=$isCellular, tv=$isTv) no debe usar multiple_requests=1',
          );
          expect(lavf, contains('http_persistent=0'));
          expect(lavf, contains('reconnect=1'));
          expect(lavf, contains('reconnect_delay_max=2'));
          if (isCellular) {
            expect(lavf, contains('timeout=7000000'));
          }
        }
      }

      // VOD sigue conservando su perfil optimizado
      final vodProps = PlaybackQualityAndTiming.buildMpvProps(
        isCellular: false,
        isTv: false,
        isVod: true,
        ultraBuffer: false,
        audioNormalize: false,
      );
      expect(vodProps['stream-lavf-o'], contains('multiple_requests=1'));
    });
  });

  group('Fix 5 · Pre-resolución celular + protección anti-brinco en datos móviles', () {
    setUp(ServerRace.resetForTest);
    tearDown(() {
      ServerRace.resetForTest();
      NetworkConfigService.instance.setTransportForTest(NetworkTransport.wifi);
      VodPlaybackWarmupService.instance.cancel();
      VodPlaybackWarmupService.instance.enabled = false;
    });

    test('ServerRace.reorderTopGroup descarta servidores confirmados inválidos cuando hay válidos', () async {
      ServerRace.probeOverride = (url, headers, timeout) async {
        if (url.contains('dead')) {
          return const StreamProbeResult(
            status: StreamValidationStatus.invalid,
            latencyMs: 90,
          );
        }
        return const StreamProbeResult(
          status: StreamValidationStatus.valid,
          latencyMs: 180,
          bytesPerSec: 1200000,
        );
      };

      final items = <(String, int)>[
        ('https://dead1.example/master.m3u8', 0),
        ('https://good.example/master.m3u8', 0),
        ('https://dead2.example/master.m3u8', 0),
        ('https://otherlang.example/master.m3u8', 1),
      ];

      final filtered = await ServerRace.reorderTopGroup<(String, int)>(
        items,
        urlOf: (e) => e.$1,
        headersOf: (_) => const {},
        rankOf: (e) => e.$2,
        dropInvalidIfValidExists: true,
      );

      expect(filtered.first.$1, 'https://good.example/master.m3u8');
      expect(filtered.any((e) => e.$1.contains('dead')), isFalse);
      expect(filtered.last.$1, 'https://otherlang.example/master.m3u8');
    });

    test('PlaybackQualityAndTiming protege servidores válidos en datos móviles sin matarlos ni brincar', () {
      final cellVod = PlaybackQualityAndTiming.buildMpvProps(
        isCellular: true,
        isTv: false,
        isVod: true,
        ultraBuffer: false,
        audioNormalize: false,
      );
      expect(cellVod['network-timeout'], '15');
      expect(cellVod['stream-lavf-o'], contains('timeout=15000000'));

      expect(
        PlaybackQualityAndTiming.startupWaitSeconds(
          isCellular: true,
          isVod: true,
          hasBackup: true,
        ),
        greaterThanOrEqualTo(16),
      );
      expect(
        PlaybackQualityAndTiming.openTimeoutSeconds(
          isCellular: true,
          isVod: true,
        ),
        greaterThanOrEqualTo(14),
      );
      expect(
        PlaybackQualityAndTiming.midPlaybackRebufferWaitMs(isCellular: true),
        greaterThanOrEqualTo(18000),
      );
      expect(
        PlaybackQualityAndTiming.shouldSwitchServerOnMidPlaybackStall(
          isCellular: true,
          hasVerifiedBackup: false,
        ),
        isFalse,
      );
      expect(
        PlaybackQualityAndTiming.shouldSwitchServerOnMidPlaybackStall(
          isCellular: true,
          hasVerifiedBackup: true,
        ),
        isTrue,
      );
    });

    test('VodPlaybackWarmupService en datos móviles pre-resuelve y valida servidores sin pre-descargar video', () async {
      NetworkConfigService.instance
          .setTransportForTest(NetworkTransport.cellular);
      VodPlaybackWarmupService.instance.enabled = true;
      ServerRace.probeOverride = (url, headers, timeout) async {
        if (url.contains('broken')) {
          return const StreamProbeResult(
            status: StreamValidationStatus.invalid,
            latencyMs: 100,
          );
        }
        return const StreamProbeResult(
          status: StreamValidationStatus.valid,
          latencyMs: 150,
          bytesPerSec: 900000,
        );
      };

      const item = VodItem(
        id: 'cell_movie_1',
        title: 'Película Móvil',
        poster: '',
        sources: [
          StreamSource(
            url: 'https://broken.example/master.m3u8',
            quality: 'Latino · HD',
            server: 'bad',
          ),
          StreamSource(
            url: 'https://ok.example/master.m3u8',
            quality: 'Latino · HD',
            server: 'good',
          ),
        ],
      );

      VodPlaybackWarmupService.instance.warmUp(item: item);
      final bundle = await VodPlaybackWarmupService.instance.consumeOrAttach(
        item.id,
        waitIfInFlight: const Duration(seconds: 4),
      );

      expect(bundle, isNotNull);
      expect(bundle!.sessionId, isEmpty);
      expect(bundle.bytesCached, 0);
      expect(bundle.sources.length, 1);
      expect(bundle.sources.first.url, 'https://ok.example/master.m3u8');
    });

    test('Audio Espacial / Modo Noche jamás emiten filtros no compilados ni disparan failover', () {
      final af = SpatialAudioService.buildMpvAudioFilter(
        audioNormalize: true,
        spatialAudio: true,
        hardwareSpatialActive: false,
      );
      expect(af, isNot(contains('extrastereo')));
      expect(af, isNot(contains('dynaudnorm')));
      expect(af, contains('equalizer='));

      expect(
        PlayerScreen.isBenignPlaybackError('Audio filter initialized failed!'),
        isTrue,
      );
      expect(
        PlayerScreen.isBenignPlaybackError(
          "AVFilterGraph: No such filter: 'extrastereo'",
        ),
        isTrue,
      );
      expect(
        PlayerScreen.isBenignPlaybackError("Creating filter 'lavfi' failed."),
        isTrue,
      );
      // Errores fatales reales siguen disparando failover
      expect(
        PlayerScreen.isBenignPlaybackError(
          'Failed to open https://cdn.example/video.m3u8',
        ),
        isFalse,
      );
    });

    test('HlsStreamProxy otorga timeouts holgados en datos móviles y PlayerScreen detecta demuxer HLS muerto tras seek', () {
      expect(
        HlsStreamProxy.effectiveConnectTimeout(isCellular: true).inSeconds,
        greaterThanOrEqualTo(10),
      );
      expect(
        HlsStreamProxy.effectiveUpstreamTimeout(isCellular: true).inSeconds,
        greaterThanOrEqualTo(18),
      );
      expect(
        HlsStreamProxy.effectiveUpstreamTimeout(isCellular: true),
        greaterThan(HlsStreamProxy.effectiveUpstreamTimeout(isCellular: false)),
      );
      expect(
        PlayerScreen.isDeadHlsSeekLog(
          "hls: Error when loading first segment 'http://127.0.0.1:33609/s/s5/seg/683.ts'",
        ),
        isTrue,
      );
      expect(
        PlayerScreen.isDeadHlsSeekLog('normal video output resize'),
        isFalse,
      );
    });
  });
}
