import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/screens/player_screen.dart';
import 'package:tubotv/services/hls_stream_proxy.dart';

/// Genera un segmento MPEG-TS válido (paquetes de 188 bytes iniciando en 0x47)
/// con una marca identificable en el payload para confirmar de qué origen vino.
Uint8List _fakeMpegTs(int markerByte, {int packets = 6}) {
  final out = Uint8List(packets * 188);
  for (var p = 0; p < packets; p++) {
    final off = p * 188;
    out[off] = 0x47; // MPEG-TS sync byte
    out[off + 1] = 0x40;
    out[off + 2] = 0x11;
    out[off + 3] = 0x10;
    out[off + 4] = markerByte;
  }
  return out;
}

/// Genera el prefijo PNG falso exacto de 70 bytes usado por TikTok CDN / StreamWish.
Uint8List _fake70BytePngHeader() {
  final hdr = Uint8List(70);
  // Magic PNG: 89 50 4E 47 0D 0A 1A 0A + IHDR
  hdr.setRange(0, 16, const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  ]);
  return hdr;
}

Uint8List _disguisedPngTs(int markerByte) {
  final png = _fake70BytePngHeader();
  final ts = _fakeMpegTs(markerByte);
  final out = Uint8List(png.length + ts.length);
  out.setRange(0, png.length, png);
  out.setRange(png.length, out.length, ts);
  return out;
}

Future<({int status, Uint8List body})> _rawGet(Uri uri) async {
  final prev = HttpOverrides.current;
  HttpOverrides.global = null;
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    final res = await req.close();
    final builder = BytesBuilder(copy: false);
    await for (final c in res) {
      builder.add(c);
    }
    return (status: res.statusCode, body: builder.takeBytes());
  } finally {
    client.close(force: true);
    HttpOverrides.global = prev;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HlsStreamProxy.validateAndStripSegment (anti-saltos 10-20s)', () {
    test('rechaza PNG hueco de 70 bytes (TikTok CDN) y respuestas basura', () {
      expect(
        HlsStreamProxy.validateAndStripSegment(_fake70BytePngHeader()),
        isNull,
      );
      expect(
        HlsStreamProxy.validateAndStripSegment(
          Uint8List.fromList(utf8.encode('{"error":"not found"}')),
        ),
        isNull,
      );
      expect(
        HlsStreamProxy.validateAndStripSegment(
          Uint8List.fromList(
            utf8.encode('<!DOCTYPE html><html><body>502 Bad Gateway${' ' * 250}</body></html>'),
          ),
        ),
        isNull,
      );
    });

    test('recorta cabecera PNG de 70 bytes cuando hay MPEG-TS real detrás', () {
      final valid = _disguisedPngTs(0xAB);
      final clean = HlsStreamProxy.validateAndStripSegment(valid);
      expect(clean, isNotNull);
      expect(clean![0], 0x47);
      expect(clean[4], 0xAB);
      expect(clean.length, 6 * 188);
    });
  });

  group('HlsStreamProxy auto-reparación de segmentos al vuelo', () {
    late HttpServer upstream;
    late String baseUrl;

    setUp(() async {
      final prev = HttpOverrides.current;
      HttpOverrides.global = null;
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${upstream.port}';
      HttpOverrides.global = prev;
    });

    tearDown(() async {
      await upstream.close(force: true);
    });

    test('rescata segmento hueco de 70 B desde variante hermana del mismo master.m3u8', () async {
      upstream.listen((req) async {
        final p = req.uri.path;
        if (p == '/abr/master.m3u8') {
          req.response
            ..statusCode = 200
            ..write(
              '#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=950000,RESOLUTION=1280x720\n'
              'v720.m3u8\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=1750000,RESOLUTION=1920x1080\n'
              'v1080.m3u8\n',
            );
        } else if (p == '/abr/v720.m3u8') {
          req.response
            ..statusCode = 200
            ..write(
              '#EXTM3U\n'
              '#EXT-X-TARGETDURATION:10\n'
              '#EXTINF:10.01,\n'
              '720_0.image\n'
              '#EXTINF:10.01,\n'
              '720_1.image\n'
              '#EXT-X-ENDLIST\n',
            );
        } else if (p == '/abr/v1080.m3u8') {
          req.response
            ..statusCode = 200
            ..write(
              '#EXTM3U\n'
              '#EXT-X-TARGETDURATION:10\n'
              '#EXTINF:10.01,\n'
              '1080_0.image\n'
              '#EXTINF:10.01,\n'
              '1080_1.image\n'
              '#EXT-X-ENDLIST\n',
            );
        } else if (p == '/abr/720_0.image') {
          req.response
            ..statusCode = 200
            ..add(_disguisedPngTs(0x70));
        } else if (p == '/abr/720_1.image') {
          // Simula el PNG hueco de 70 B exacto del seg[128] de Rick y Morty 720p
          req.response
            ..statusCode = 200
            ..add(_fake70BytePngHeader());
        } else if (p == '/abr/1080_0.image') {
          req.response
            ..statusCode = 200
            ..add(_disguisedPngTs(0xA0));
        } else if (p == '/abr/1080_1.image') {
          // Variante hermana 1080p SÍ tiene el segmento intacto (marca 0xA1)
          req.response
            ..statusCode = 200
            ..add(_disguisedPngTs(0xA1));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final prev = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        final reg = await HlsStreamProxy.instance.registerHlsSession(
          upstreamUrl: '$baseUrl/abr/master.m3u8',
        );
        final masterRes = await _rawGet(Uri.parse(reg.localUrl));
        expect(masterRes.status, 200);
        final masterLines = utf8.decode(masterRes.body).split('\n');
        // Pedimos la primera sub-playlist (v720.m3u8)
        final v720LocalUrl =
            masterLines.firstWhere((l) => l.startsWith('http://127.0.0.1'));
        final plRes = await _rawGet(Uri.parse(v720LocalUrl));
        expect(plRes.status, 200);
        final segUrls = utf8
            .decode(plRes.body)
            .split('\n')
            .where((l) => l.startsWith('http://127.0.0.1'))
            .toList();
        expect(segUrls.length, 2);

        // seg[0]: viene directo de 720p (marca 0x70)
        final s0 = await _rawGet(Uri.parse(segUrls[0]));
        expect(s0.status, 200);
        expect(s0.body[0], 0x47);
        expect(s0.body[4], 0x70);

        // seg[1]: 720p devolvió PNG hueco 70 B -> proxy lo auto-repara desde 1080p (marca 0xA1)
        final s1 = await _rawGet(Uri.parse(segUrls[1]));
        expect(s1.status, 200);
        expect(s1.body[0], 0x47);
        expect(s1.body[4], 0xA1);

        HlsStreamProxy.instance.releaseSession(reg.sessionId);
      } finally {
        HttpOverrides.global = prev;
      }
    });

    test('rescata segmento 404 y PNG hueco de servidor 1-variante desde servidor espejo alineado', () async {
      upstream.listen((req) async {
        final p = req.uri.path;
        if (p == '/primary/master.m3u8') {
          req.response
            ..statusCode = 200
            ..write(
              '#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=1130044,RESOLUTION=1280x720\n'
              'index.m3u8\n',
            );
        } else if (p == '/primary/index.m3u8') {
          req.response
            ..statusCode = 200
            ..write(
              '#EXTM3U\n'
              '#EXT-X-TARGETDURATION:10\n'
              '#EXTINF:10.01,\n'
              'p0.image\n'
              '#EXTINF:10.01,\n'
              'p1.image\n'
              '#EXT-X-ENDLIST\n',
            );
        } else if (p == '/primary/p0.image') {
          // Simula seg[32] HTTP 404 en smoothpre
          req.response
            ..statusCode = 404
            ..write('{"error":"not found"}');
        } else if (p == '/primary/p1.image') {
          // Simula seg[44] PNG hueco 70 B en smoothpre
          req.response
            ..statusCode = 200
            ..add(_fake70BytePngHeader());
        } else if (p == '/mirror/master.m3u8') {
          req.response
            ..statusCode = 200
            ..write(
              '#EXTM3U\n'
              '#EXT-X-STREAM-INF:BANDWIDTH=1747302,RESOLUTION=1920x1080\n'
              'index.m3u8\n',
            );
        } else if (p == '/mirror/index.m3u8') {
          req.response
            ..statusCode = 200
            ..write(
              '#EXTM3U\n'
              '#EXT-X-TARGETDURATION:10\n'
              '#EXTINF:10.01,\n'
              'm0.image\n'
              '#EXTINF:10.01,\n'
              'm1.image\n'
              '#EXT-X-ENDLIST\n',
            );
        } else if (p == '/mirror/m0.image') {
          req.response
            ..statusCode = 200
            ..add(_disguisedPngTs(0xE0));
        } else if (p == '/mirror/m1.image') {
          req.response
            ..statusCode = 200
            ..add(_disguisedPngTs(0xE1));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final prev = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        final reg = await HlsStreamProxy.instance.registerHlsSession(
          upstreamUrl: '$baseUrl/primary/master.m3u8',
          fallbackMirrors: [
            HlsMirrorSource(url: '$baseUrl/mirror/master.m3u8'),
          ],
        );
        final masterRes = await _rawGet(Uri.parse(reg.localUrl));
        final subUrl = utf8
            .decode(masterRes.body)
            .split('\n')
            .firstWhere((l) => l.startsWith('http://127.0.0.1'));
        final plRes = await _rawGet(Uri.parse(subUrl));
        final segUrls = utf8
            .decode(plRes.body)
            .split('\n')
            .where((l) => l.startsWith('http://127.0.0.1'))
            .toList();

        // seg[0] (404 en primary) -> rescatado desde mirror (0xE0)
        final s0 = await _rawGet(Uri.parse(segUrls[0]));
        expect(s0.status, 200);
        expect(s0.body[0], 0x47);
        expect(s0.body[4], 0xE0);

        // seg[1] (70 B hueco en primary) -> rescatado desde mirror (0xE1)
        final s1 = await _rawGet(Uri.parse(segUrls[1]));
        expect(s1.status, 200);
        expect(s1.body[0], 0x47);
        expect(s1.body[4], 0xE1);

        HlsStreamProxy.instance.releaseSession(reg.sessionId);
      } finally {
        HttpOverrides.global = prev;
      }
    });

    test(
      'Smart TV (avoidCrossResolutionSplice=true) fija variante única en master y evita empalmes de resolución distinta mid-stream',
      () async {
        upstream.listen((req) async {
          final p = req.uri.path;
          if (p == '/tv/master.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=950000,RESOLUTION=1280x720\n'
                'v720.m3u8\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=1750000,RESOLUTION=1920x1080\n'
                'v1080.m3u8\n',
              );
          } else if (p == '/tv/v720.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-TARGETDURATION:10\n'
                '#EXTINF:10.0,\n'
                '720_0.image\n'
                '#EXTINF:10.0,\n'
                '720_1.image\n'
                '#EXT-X-ENDLIST\n',
              );
          } else if (p == '/tv/v1080.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-TARGETDURATION:10\n'
                '#EXTINF:10.0,\n'
                '1080_0.image\n'
                '#EXTINF:10.0,\n'
                '1080_1.image\n'
                '#EXT-X-ENDLIST\n',
              );
          } else if (p == '/tv/1080_0.image') {
            req.response
              ..statusCode = 200
              ..add(_disguisedPngTs(0xB0));
          } else if (p == '/tv/1080_1.image') {
            // Segmento hueco mid-stream en 1080p sin espejo 1080p
            req.response
              ..statusCode = 200
              ..add(_fake70BytePngHeader());
          } else if (p == '/tv/720_0.image') {
            req.response
              ..statusCode = 200
              ..add(_disguisedPngTs(0x70));
          } else if (p == '/tv/720_1.image') {
            req.response
              ..statusCode = 200
              ..add(_disguisedPngTs(0x71));
          } else {
            req.response.statusCode = 404;
          }
          await req.response.close();
        });

        final prev = HttpOverrides.current;
        HttpOverrides.global = null;
        try {
          final reg = await HlsStreamProxy.instance.registerHlsSession(
            upstreamUrl: '$baseUrl/tv/master.m3u8',
            avoidCrossResolutionSplice: true,
          );
          final masterRes = await _rawGet(Uri.parse(reg.localUrl));
          expect(masterRes.status, 200);
          final masterText = utf8.decode(masterRes.body);
          final plUrls = masterText
              .split('\n')
              .where((l) => l.startsWith('http://127.0.0.1'))
              .toList();
          // En Smart TV el master expone UNA sola variante (1080p) para evitar ABR 720p<->1080p
          expect(plUrls.length, 1);
          expect(masterText, contains('RESOLUTION=1920x1080'));
          expect(masterText, isNot(contains('RESOLUTION=1280x720')));

          final plRes = await _rawGet(Uri.parse(plUrls.first));
          final segUrls = utf8
              .decode(plRes.body)
              .split('\n')
              .where((l) => l.startsWith('http://127.0.0.1'))
              .toList();
          expect(segUrls.length, 2);

          // seg[0] de 1080p válido (0xB0)
          final s0 = await _rawGet(Uri.parse(segUrls[0]));
          expect(s0.status, 200);
          expect(s0.body[4], 0xB0);

          // seg[1] hueco en 1080p: NO debe mezclar 720p mid-stream en TV (evita deadlock Amlogic)
          // y devuelve 404 (no 502) para que FFmpeg no entre en bucle infinito de reintentos 5xx.
          final s1 = await _rawGet(Uri.parse(segUrls[1]));
          expect(s1.status, 404);

          HlsStreamProxy.instance.releaseSession(reg.sessionId);
        } finally {
          HttpOverrides.global = prev;
        }
      },
    );

    test(
      'Smart TV fija variante hermana sana completa cuando seg#0 está hueco (cero cambio de resolución)',
      () async {
        upstream.listen((req) async {
          final p = req.uri.path;
          if (p == '/pin/master.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=950000,RESOLUTION=1280x720\n'
                'v720.m3u8\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=1750000,RESOLUTION=1920x1080\n'
                'v1080.m3u8\n',
              );
          } else if (p == '/pin/v1080.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-TARGETDURATION:10\n'
                '#EXTINF:10.0,\n'
                '1080_0.image\n'
                '#EXTINF:10.0,\n'
                '1080_1.image\n'
                '#EXT-X-ENDLIST\n',
              );
          } else if (p == '/pin/v720.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-TARGETDURATION:10\n'
                '#EXTINF:10.0,\n'
                '720_0.image\n'
                '#EXTINF:10.0,\n'
                '720_1.image\n'
                '#EXT-X-ENDLIST\n',
              );
          } else if (p == '/pin/1080_0.image') {
            // seg#0 hueco en 1080p -> debe fijar toda la sesión a 720p (0x70, 0x71)
            req.response
              ..statusCode = 200
              ..add(_fake70BytePngHeader());
          } else if (p == '/pin/1080_1.image') {
            req.response
              ..statusCode = 200
              ..add(_disguisedPngTs(0xB1));
          } else if (p == '/pin/720_0.image') {
            req.response
              ..statusCode = 200
              ..add(_disguisedPngTs(0x70));
          } else if (p == '/pin/720_1.image') {
            req.response
              ..statusCode = 200
              ..add(_disguisedPngTs(0x71));
          } else {
            req.response.statusCode = 404;
          }
          await req.response.close();
        });

        final prev = HttpOverrides.current;
        HttpOverrides.global = null;
        try {
          final reg = await HlsStreamProxy.instance.registerHlsSession(
            upstreamUrl: '$baseUrl/pin/master.m3u8',
            avoidCrossResolutionSplice: true,
          );
          final masterRes = await _rawGet(Uri.parse(reg.localUrl));
          final plUrl = utf8
              .decode(masterRes.body)
              .split('\n')
              .firstWhere((l) => l.startsWith('http://127.0.0.1'));
          final plRes = await _rawGet(Uri.parse(plUrl));
          final segUrls = utf8
              .decode(plRes.body)
              .split('\n')
              .where((l) => l.startsWith('http://127.0.0.1'))
              .toList();

          // seg[0] rescatado desde 720p (0x70) -> fija la variante a 720p
          final s0 = await _rawGet(Uri.parse(segUrls[0]));
          expect(s0.status, 200);
          expect(s0.body[4], 0x70);

          // seg[1] también sale de 720p (0x71), nunca 1080p (0xB1) -> resolución 100% estable
          final s1 = await _rawGet(Uri.parse(segUrls[1]));
          expect(s1.status, 200);
          expect(s1.body[4], 0x71);

          HlsStreamProxy.instance.releaseSession(reg.sessionId);
        } finally {
          HttpOverrides.global = prev;
        }
      },
    );

    test(
      'Smart TV rescata segmento mid-stream desde servidor espejo de MISMA resolución',
      () async {
        upstream.listen((req) async {
          final p = req.uri.path;
          if (p == '/same/master.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=1750000,RESOLUTION=1920x1080\n'
                'v1080.m3u8\n',
              );
          } else if (p == '/same/v1080.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-TARGETDURATION:10\n'
                '#EXTINF:10.0,\n'
                'p0.image\n'
                '#EXTINF:10.0,\n'
                'p1.image\n'
                '#EXT-X-ENDLIST\n',
              );
          } else if (p == '/same/p0.image') {
            req.response
              ..statusCode = 200
              ..add(_disguisedPngTs(0xC0));
          } else if (p == '/same/p1.image') {
            req.response
              ..statusCode = 200
              ..add(_fake70BytePngHeader());
          } else if (p == '/same_mirror/master.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=1800000,RESOLUTION=1920x1080\n'
                'm1080.m3u8\n',
              );
          } else if (p == '/same_mirror/m1080.m3u8') {
            req.response
              ..statusCode = 200
              ..write(
                '#EXTM3U\n'
                '#EXT-X-TARGETDURATION:10\n'
                '#EXTINF:10.0,\n'
                'm0.image\n'
                '#EXTINF:10.0,\n'
                'm1.image\n'
                '#EXT-X-ENDLIST\n',
              );
          } else if (p == '/same_mirror/m0.image') {
            req.response
              ..statusCode = 200
              ..add(_disguisedPngTs(0xD0));
          } else if (p == '/same_mirror/m1.image') {
            req.response
              ..statusCode = 200
              ..add(_disguisedPngTs(0xD1));
          } else {
            req.response.statusCode = 404;
          }
          await req.response.close();
        });

        final prev = HttpOverrides.current;
        HttpOverrides.global = null;
        try {
          final reg = await HlsStreamProxy.instance.registerHlsSession(
            upstreamUrl: '$baseUrl/same/master.m3u8',
            avoidCrossResolutionSplice: true,
            fallbackMirrors: [
              HlsMirrorSource(url: '$baseUrl/same_mirror/master.m3u8'),
            ],
          );
          final masterRes = await _rawGet(Uri.parse(reg.localUrl));
          final plUrl = utf8
              .decode(masterRes.body)
              .split('\n')
              .firstWhere((l) => l.startsWith('http://127.0.0.1'));
          final plRes = await _rawGet(Uri.parse(plUrl));
          final segUrls = utf8
              .decode(plRes.body)
              .split('\n')
              .where((l) => l.startsWith('http://127.0.0.1'))
              .toList();

          final s0 = await _rawGet(Uri.parse(segUrls[0]));
          expect(s0.status, 200);
          expect(s0.body[4], 0xC0);

          // Espejo tiene misma resolución 1920x1080 -> rescate exitoso (0xD1)
          final s1 = await _rawGet(Uri.parse(segUrls[1]));
          expect(s1.status, 200);
          expect(s1.body[4], 0xD1);

          HlsStreamProxy.instance.releaseSession(reg.sessionId);
        } finally {
          HttpOverrides.global = prev;
        }
      },
    );
  });

  group('PlayerScreen.resolveVideoControllerConfig (recuperación Amlogic TV)', () {
    setUp(() => PlayerScreen.resetTvCodecHealthForTest());

    test('usa mediacodec_embed en TV sana y conmuta a gpu/sw si se colgó', () {
      final healthyTv = PlayerScreen.resolveVideoControllerConfig(
        isTv: true,
        hwAcceleration: true,
        forceSoftwareFallback: false,
      );
      expect(healthyTv.vo, 'mediacodec_embed');
      expect(healthyTv.hwdec, 'mediacodec');
      expect(healthyTv.enableHardwareAcceleration, isTrue);

      final poisonedTv = PlayerScreen.resolveVideoControllerConfig(
        isTv: true,
        hwAcceleration: true,
        forceSoftwareFallback: false,
        tvZeroCopyPoisonedOverride: true,
      );
      expect(poisonedTv.vo, 'gpu');
      expect(poisonedTv.hwdec, 'no');
      expect(poisonedTv.enableHardwareAcceleration, isFalse);

      final mobile = PlayerScreen.resolveVideoControllerConfig(
        isTv: false,
        hwAcceleration: true,
        forceSoftwareFallback: false,
        tvZeroCopyPoisonedOverride: true,
      );
      expect(mobile.vo, 'gpu');
      expect(mobile.hwdec, 'auto-safe');
      expect(mobile.enableHardwareAcceleration, isTrue);
    });
  });
}
