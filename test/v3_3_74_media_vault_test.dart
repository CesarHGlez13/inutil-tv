import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/media_vault/inutix_media_vault_client.dart';
import 'package:tubotv/services/media_vault/media_vault_bridge.dart';

/// Cliente de prueba con GET/POST inyectables y registro de peticiones.
class _FakeVault {
  _FakeVault();

  final requests = <({String method, Uri uri, Map<String, String> headers, String? body})>[];
  ({int statusCode, String body})? Function(Uri uri, String method)? responder;

  InutixMediaVaultClient client() => InutixMediaVaultClient(
        baseUrls: const ['https://api.inutix.com'],
        bearerTokenProvider: () => 'test_token_123',
        httpGet: (uri, headers, timeout) async {
          requests.add((method: 'GET', uri: uri, headers: headers, body: null));
          final r = responder?.call(uri, 'GET');
          return r;
        },
        httpPost: (uri, headers, body, timeout) async {
          requests.add((method: 'POST', uri: uri, headers: headers, body: body));
          final r = responder?.call(uri, 'POST');
          return r;
        },
      );
}

VodItem _movie(String id, String title, {String poster = ''}) => VodItem(
      id: id,
      title: title,
      poster: poster,
    );

void main() {
  group('Inutix Media Vault — contrato de consumo (resolve / resolve-batch / cover1200)', () {
    test('parsea cover1200 y usa cover1200 ?? cover1024 ?? cover512 como portada HD principal', () async {
      final fake = _FakeVault();
      final client = fake.client();
      fake.responder = (uri, method) => (
            statusCode: 200,
            body: jsonEncode({
              'found': true,
              'canonicalKey': 'peso pluma|lady gaga',
              'title': 'LADY GAGA',
              'artist': 'Peso Pluma',
              'album': 'GÉNESIS',
              'winner': 'cover',
              'cover512': {
                'sha256': 'a' * 64,
                'mimeType': 'image/webp',
                'bytes': 19104,
                'width': 512,
                'height': 512,
                'url': '/v1/media/blob/cover/${'a' * 64}?exp=100&sig=abc',
              },
              'cover1024': {
                'sha256': 'b' * 64,
                'mimeType': 'image/webp',
                'bytes': 98400,
                'width': 1024,
                'height': 1024,
                'url': '/v1/media/blob/cover/${'b' * 64}?exp=100&sig=def',
              },
              'cover1200': {
                'sha256': 'c' * 64,
                'mimeType': 'image/webp',
                'bytes': 120000,
                'width': 1200,
                'height': 1200,
                'url': '/v1/media/blob/cover/${'c' * 64}?exp=100&sig=ghi',
              },
            }),
          );

      final entry = await client.resolveVisual(
        title: 'LADY GAGA',
        artist: 'Peso Pluma',
      );
      expect(entry, isNotNull);
      expect(entry!.found, isTrue);
      expect(entry.cover1200, isNotNull);
      // La portada HD principal debe ser cover1200 (la de mayor resolución).
      expect(entry.bestCoverUrl.toString(), contains('c' * 64));
      // Debe conservar los query params firmados (?exp=...&sig=...).
      expect(entry.bestCoverUrl!.queryParameters['exp'], '100');
      expect(entry.bestCoverUrl!.queryParameters['sig'], 'ghi');
      // El resolve debe ir a /v1/media/resolve con Authorization Bearer.
      expect(fake.requests.single.method, 'GET');
      expect(fake.requests.single.uri.path, '/v1/media/resolve');
      expect(fake.requests.single.headers['Authorization'], 'Bearer test_token_123');
    });

    test('bestCoverUrl cae a cover1024 y luego cover512 cuando cover1200 falta', () {
      final entry1024 = MediaVaultVisualEntry.fromJson(
        {
          'found': true,
          'canonicalKey': 'x|y',
          'cover1024': {
            'sha256': 'b' * 64,
            'url': '/v1/media/blob/cover/b?exp=1&sig=2',
          },
          'cover512': {
            'sha256': 'a' * 64,
            'url': '/v1/media/blob/cover/a?exp=1&sig=2',
          },
        },
        baseUri: Uri.parse('https://api.inutix.com'),
      );
      expect(entry1024!.bestCoverUrl.toString(), contains('cover/b?'));

      final entry512 = MediaVaultVisualEntry.fromJson(
        {
          'found': true,
          'canonicalKey': 'x|y',
          'cover512': {
            'sha256': 'a' * 64,
            'url': '/v1/media/blob/cover/a?exp=1&sig=2',
          },
        },
        baseUri: Uri.parse('https://api.inutix.com'),
      );
      expect(entry512!.bestCoverUrl.toString(), contains('cover/a?'));
    });

    test('resolve-batch envía hasta 25 pistas en un solo POST a /v1/media/resolve-batch', () async {
      final fake = _FakeVault();
      final client = fake.client();
      fake.responder = (uri, method) => (
            statusCode: 200,
            body: jsonEncode({'items': <Map<String, dynamic>>[]}),
          );

      final queries = [
        for (var i = 0; i < 30; i++)
          MediaVaultTrackQuery(title: 'Track $i', artist: 'Artist $i'),
      ];
      await client.resolveBatch(queries);

      expect(fake.requests.single.method, 'POST');
      expect(fake.requests.single.uri.path, '/v1/media/resolve-batch');
      final body = jsonDecode(fake.requests.single.body!) as Map<String, dynamic>;
      expect(body['mode'], 'canvas');
      // Máximo 25 pistas por llamada HTTP.
      expect((body['tracks'] as List).length, 25);
    });
  });

  group('Inutix Media Vault — contribución colaborativa (POST /v1/media/contribute)', () {
    test('kind=canvas con youtubeVideoId válido envía ~300 bytes y marca 202 como aceptado', () async {
      final fake = _FakeVault();
      final client = fake.client();
      fake.responder = (uri, method) => (
            statusCode: 202,
            body: jsonEncode({'ok': true, 'status': 'accepted'}),
          );

      final status = await client.contributeVisual(
        title: 'La nueva Focker',
        artist: 'La nueva Focker',
        kind: MediaVaultContributeKind.canvas,
        youtubeVideoId: '63UJL8AVkDU',
      );
      expect(status, 'accepted');
      final req = fake.requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/v1/media/contribute');
      expect(req.headers['Authorization'], 'Bearer test_token_123');
      expect(req.headers['Content-Type'], 'application/json');
      final body = jsonDecode(req.body!) as Map<String, dynamic>;
      expect(body['kind'], 'canvas');
      expect(body['youtubeVideoId'], '63UJL8AVkDU');
      // Payload compacto (~300 bytes).
      expect(req.body!.length, lessThan(400));
    });

    test('deduplica por kind:canonicalKey en memoria (máx. una llamada por clave)', () async {
      final fake = _FakeVault();
      final client = fake.client();
      fake.responder = (uri, method) => (
            statusCode: 202,
            body: jsonEncode({'ok': true, 'status': 'accepted'}),
          );

      final first = await client.contributeVisual(
        title: 'Dune',
        artist: 'Dune',
        kind: MediaVaultContributeKind.canvas,
        youtubeVideoId: 'abcDEF12345',
      );
      final second = await client.contributeVisual(
        title: 'Dune',
        artist: 'Dune',
        kind: MediaVaultContributeKind.canvas,
        youtubeVideoId: 'abcDEF12345',
      );
      expect(first, 'accepted');
      expect(second, isNull);
      // Solo una llamada HTTP real pese a dos triggers.
      expect(fake.requests.length, 1);
    });

    test('anti-SSRF: rechaza googlevideo.com y URLs fuera de allowlist silenciosamente', () async {
      final fake = _FakeVault();
      final client = fake.client();
      fake.responder = (uri, method) => (
            statusCode: 202,
            body: jsonEncode({'ok': true, 'status': 'accepted'}),
          );

      // canvas con googlevideo.com (efímero) y sin ytId válido -> rechazado.
      final canvas = await client.contributeVisual(
        title: 'Movie',
        artist: 'Movie',
        kind: MediaVaultContributeKind.canvas,
        sourceUrl: Uri.parse('https://redirector.googlevideo.com/videoplayback?expire=1'),
      );
      expect(canvas, isNull);

      // cover con host fuera de allowlist (image.tmdb.org) -> rechazado en cliente.
      final cover = await client.contributeVisual(
        title: 'Movie',
        artist: 'Movie',
        kind: MediaVaultContributeKind.cover,
        coverUrl: 'https://image.tmdb.org/t/p/w500/abc.jpg',
      );
      expect(cover, isNull);

      // Ninguna de las dos rechazadas llegó a hacer HTTP.
      expect(fake.requests, isEmpty);
    });

    test('anti-SSRF: acepta coverUrl de *.mzstatic.com y animated de mvod.itunes.apple.com', () async {
      final fake = _FakeVault();
      final client = fake.client();
      fake.responder = (uri, method) => (
            statusCode: 200,
            body: jsonEncode({'ok': true, 'status': 'exists'}),
          );

      final cover = await client.contributeVisual(
        title: 'Movie',
        artist: 'Movie',
        kind: MediaVaultContributeKind.cover,
        coverUrl: 'https://is1-ssl.mzstatic.com/image/thumb/abc/1200x1200bb.jpg',
      );
      expect(cover, 'exists');

      final animated = await client.contributeVisual(
        title: 'Movie',
        artist: 'Movie',
        kind: MediaVaultContributeKind.animated,
        sourceUrl: Uri.parse('https://mvod.itunes.apple.com/MV/abc/mcode.m4v'),
      );
      expect(animated, 'exists');
      expect(fake.requests.length, 2);
    });

    test('400 y 429 se ignoran en silencio sin abrir el circuit breaker', () async {
      final fake = _FakeVault();
      final client = fake.client();
      expect(client.isCircuitOpen, isFalse);

      fake.responder = (uri, method) => (statusCode: 429, body: '{"ok":false}');
      final rateLimited = await client.contributeVisual(
        title: 'Rate',
        artist: 'Rate',
        kind: MediaVaultContributeKind.canvas,
        youtubeVideoId: 'rateLIMIT11',
      );
      expect(rateLimited, isNull);
      expect(client.isCircuitOpen, isFalse);

      fake.responder = (uri, method) => (statusCode: 400, body: '{"ok":false}');
      final badRequest = await client.contributeVisual(
        title: 'Bad',
        artist: 'Bad',
        kind: MediaVaultContributeKind.canvas,
        youtubeVideoId: 'badREQU1est1',
      );
      expect(badRequest, isNull);
      expect(client.isCircuitOpen, isFalse);
    });
  });

  group('InutixMediaVaultBridge — integración Inutix TV', () {
    setUp(() {
      InutixMediaVaultBridge.instance.resetForTest();
    });

    test('resolvePrimaryCover cachea y notifica la portada HD principal (cover1200)', () async {
      final fake = _FakeVault();
      InutixMediaVaultBridge.instance.useClientForTest(fake.client());
      fake.responder = (uri, method) => (
            statusCode: 200,
            body: jsonEncode({
              'found': true,
              'canonicalKey': 'movie|movie',
              'cover1200': {
                'sha256': 'c' * 64,
                'url': '/v1/media/blob/cover/${'c' * 64}?exp=1&sig=2',
              },
            }),
          );

      var notified = 0;
      InutixMediaVaultBridge.instance.addListener(() => notified++);

      final cover = await InutixMediaVaultBridge.instance.resolvePrimaryCover(
        _movie('mv1', 'Movie'),
      );
      expect(cover, isNotNull);
      expect(cover.toString(), contains('c' * 64));
      expect(
        InutixMediaVaultBridge.instance.primaryCoverFor('mv1').toString(),
        contains('c' * 64),
      );
      expect(notified, greaterThanOrEqualTo(1));
    });

    test('fetchVaultBlob descarga con GET/Range conservando query params y SIN Authorization', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      String? seenAuth;
      String? seenRange;
      String? seenQuery;
      server.listen((req) async {
        seenAuth = req.headers.value(HttpHeaders.authorizationHeader);
        seenRange = req.headers.value(HttpHeaders.rangeHeader);
        seenQuery = req.uri.query;
        final body = Uint8List.fromList(List.filled(64, 7));
        req.response.headers.contentType = ContentType('video', 'mp4');
        req.response.add(body);
        await req.response.close();
      });
      addTearDown(server.close);

      final blobUrl = Uri.parse(
        'http://${server.address.address}:${server.port}/v1/media/blob/cover/${'d' * 64}?exp=1796566911&sig=zzz9',
      );
      final bytes = await InutixMediaVaultBridge.instance.fetchVaultBlob(
        blobUrl,
        rangeStart: 0,
        rangeEnd: 63,
      );

      expect(bytes, isNotNull);
      expect(bytes!.length, 64);
      // El blob NO debe enviar Authorization (aprovecha CF-Cache-Status: HIT).
      expect(seenAuth, isNull);
      // Debe conservar los query params firmados y respetar el Range.
      expect(seenQuery, contains('exp=1796566911'));
      expect(seenQuery, contains('sig=zzz9'));
      expect(seenRange, 'bytes=0-63');
    });
  });
}
