import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/app_integrity_service.dart';
import 'package:tubotv/services/firebase_auth_service.dart';
import 'package:tubotv/services/hls_stream_proxy.dart';
import 'package:tubotv/services/inutix_license_ticket_service.dart';
import 'package:tubotv/services/inutix_tls_pinning.dart';
import 'package:tubotv/services/license_guard.dart';
import 'package:tubotv/services/signed_stream_url_service.dart';

class _TestEs256KeyPair {
  _TestEs256KeyPair._(this.privateKey, this.publicKeyHex);

  final pc.ECPrivateKey privateKey;
  final String publicKeyHex;

  static _TestEs256KeyPair generate() {
    final curve = pc.ECCurve_secp256r1();
    final secureRandom = pc.FortunaRandom()
      ..seed(
        pc.KeyParameter(
          Uint8List.fromList(List<int>.generate(32, (i) => (i * 37 + 11) & 0xff)),
        ),
      );
    final gen = pc.ECKeyGenerator()
      ..init(
        pc.ParametersWithRandom(
          pc.ECKeyGeneratorParameters(curve),
          secureRandom,
        ),
      );
    final pair = gen.generateKeyPair();
    final priv = pair.privateKey;
    final pub = pair.publicKey;
    final encoded = pub.Q!.getEncoded(false);
    final hex = encoded
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toLowerCase();
    return _TestEs256KeyPair._(priv, hex);
  }

  String signPayload(Map<String, Object?> payload) {
    final payloadB64 =
        base64Url.encode(utf8.encode(jsonEncode(payload))).replaceAll('=', '');
    final signer = pc.ECDSASigner(pc.SHA256Digest(), pc.HMac(pc.SHA256Digest(), 64));
    signer.init(true, pc.PrivateKeyParameter<pc.ECPrivateKey>(privateKey));
    final sig = signer.generateSignature(
      Uint8List.fromList(ascii.encode(payloadB64)),
    ) as pc.ECSignature;
    final raw64 = Uint8List(64);
    _writeBigInt32(sig.r, raw64, 0);
    _writeBigInt32(sig.s, raw64, 32);
    final sigB64 = base64Url.encode(raw64).replaceAll('=', '');
    return '$payloadB64.$sigB64';
  }

  static void _writeBigInt32(BigInt value, Uint8List out, int offset) {
    var v = value;
    for (var i = 31; i >= 0; i--) {
      out[offset + i] = (v & BigInt.from(0xff)).toInt();
      v >>= 8;
    }
  }
}

/// Construye un certificado X.509 DER mínimo sintético con un bloque
/// `SubjectPublicKeyInfo` conocido para probar el parser ASN.1 DER puro.
Uint8List _buildSyntheticX509Der(Uint8List spkiPayloadBytes) {
  Uint8List tlv(int tag, List<int> content) {
    final len = content.length;
    final header = <int>[tag];
    if (len < 128) {
      header.add(len);
    } else if (len < 256) {
      header.addAll([0x81, len]);
    } else {
      header.addAll([0x82, (len >> 8) & 0xff, len & 0xff]);
    }
    return Uint8List.fromList([...header, ...content]);
  }

  final version = tlv(0xA0, tlv(0x02, [0x02])); // v3
  final serial = tlv(0x02, [0x01]);
  final sigAlg = tlv(0x30, [0x06, 0x03, 0x55, 0x04, 0x03]);
  final issuer = tlv(0x30, [0x06, 0x03, 0x55, 0x04, 0x03]);
  final validity = tlv(0x30, [0x05, 0x00]);
  final subject = tlv(0x30, [0x06, 0x03, 0x55, 0x04, 0x03]);
  final spki = tlv(0x30, spkiPayloadBytes);

  final tbs = tlv(0x30, [
    ...version,
    ...serial,
    ...sigAlg,
    ...issuer,
    ...validity,
    ...subject,
    ...spki,
  ]);
  final sigVal = tlv(0x03, [0x00, 0xAA, 0xBB]);
  return tlv(0x30, [...tbs, ...sigAlg, ...sigVal]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppIntegrityService.instance.resetForTest();
    InutilAuthService.testSkipOnlineValidation = false;
    await InutixLicenseTicketService.instance.resetForTest();
  });

  tearDown(() async {
    AppIntegrityService.instance.resetForTest();
    InutilAuthService.testSkipOnlineValidation = false;
    await InutixLicenseTicketService.instance.resetForTest();
  });

  group('Fase 1.1 + 2.4 + 2.5 — AppIntegrityService (Firma + Play Integrity + Degradación)', () {
    test('certificado oficial y paquete oficial -> trusted', () async {
      final svc = AppIntegrityService(
        isAndroidOverride: true,
        snapshotLoader: () async => const AppIntegritySnapshot(
          packageName: AppIntegrityService.officialPackageName,
          apkCertSha256: AppIntegrityService.officialCertSha256,
          hasGooglePlayServices: true,
        ),
      );
      final level = await svc.verify();
      expect(level, AppTrustLevel.trusted);
      expect(svc.isSignatureTrusted, isTrue);
      expect(svc.isTampered, isFalse);
    });

    test('APK re-firmado con certificado distinto -> tampered', () async {
      final svc = AppIntegrityService(
        isAndroidOverride: true,
        snapshotLoader: () async => const AppIntegritySnapshot(
          packageName: AppIntegrityService.officialPackageName,
          apkCertSha256:
              'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff',
        ),
      );
      final level = await svc.verify();
      expect(level, AppTrustLevel.tampered);
      expect(svc.isSignatureTrusted, isFalse);
      expect(svc.isTampered, isTrue);
      expect(svc.tamperReason, isNotEmpty);
    });

    test('paquete reempaquetado -> tampered', () async {
      final svc = AppIntegrityService(
        isAndroidOverride: true,
        snapshotLoader: () async => const AppIntegritySnapshot(
          packageName: 'com.pirate.modtv',
          apkCertSha256: AppIntegrityService.officialCertSha256,
        ),
      );
      final level = await svc.verify();
      expect(level, AppTrustLevel.tampered);
      expect(svc.isTampered, isTrue);
    });

    test('OEM sin certificado visible degrada sin expulsar (degraded)', () async {
      final svc = AppIntegrityService(
        isAndroidOverride: true,
        snapshotLoader: () async => AppIntegritySnapshot.empty,
      );
      final level = await svc.verify();
      expect(level, AppTrustLevel.degraded);
      expect(svc.isSignatureTrusted, isTrue);
      expect(svc.isTampered, isFalse);
    });

    test('TV Box sin GMS degrada Play Integrity a gmsUnavailable sin error', () async {
      final svc = AppIntegrityService(
        isAndroidOverride: true,
        playIntegrityLoader: (nonce) async => const PlayIntegritySnapshot(
          status: PlayIntegrityStatus.gmsUnavailable,
          reason: 'google_play_services_missing',
        ),
      );
      final res = await svc.requestPlayIntegrityToken(
        nonce: SignedStreamUrlService.generateNonce(),
      );
      expect(res.status, PlayIntegrityStatus.gmsUnavailable);
      expect(res.hasToken, isFalse);
      expect(svc.integrityStatusLabel, 'gms_unavailable');
    });
  });

  group('Fase 1.2 — InutixTlsPinning (SPKI + Anti-MITM + Rotación)', () {
    test('identifica correctamente hosts protegidos vs terceros', () {
      expect(InutixTlsPinning.isPinnedHost('api.inutix.com'), isTrue);
      expect(InutixTlsPinning.isPinnedHost('backup.inutix.com'), isTrue);
      expect(InutixTlsPinning.isPinnedHost('meta.inutix.com'), isTrue);
      expect(InutixTlsPinning.isPinnedHost('cdn.inutix.com'), isTrue);
      expect(InutixTlsPinning.isPinnedHost('example.com'), isFalse);
      expect(InutixTlsPinning.isPinnedHost('127.0.0.1'), isFalse);
    });

    test('acepta pin SPKI conocido y hoja rotada de CA pública autorizada', () {
      final pinned = InutixTlsPinning.verifyCertificateMetadata(
        host: 'api.inutix.com',
        subject: 'CN=inutix.com',
        issuer: "C=US, O=Let's Encrypt, CN=YE2",
        spkiSha256: 'KWMT8gxIET/jstyd6SDGHo8Sc8yBwTkipYAacbeXYLc=',
      );
      expect(pinned.allowed, isTrue);
      expect(pinned.reason, 'spki_pin_match');

      final rotated = InutixTlsPinning.verifyCertificateMetadata(
        host: 'backup.inutix.com',
        subject: 'CN=inutix.com',
        issuer: 'C=US, O=Google Trust Services, CN=WE1',
        spkiSha256: 'rotatedNewLeafSpkiHashAfter90Days=',
      );
      expect(rotated.allowed, isTrue);
      expect(rotated.reason, 'rotated_leaf_trusted_ca');
    });

    test('rechaza CAs MITM conocidas (Burp, Charles, mitmproxy, Reqable, HttpCanary)', () {
      for (final mitmIssuer in [
        'CN=PortSwigger CA, OU=PortSwigger CA, O=PortSwigger',
        'CN=mitmproxy, O=mitmproxy',
        'CN=Charles Proxy CA',
        'CN=Reqable Proxy CA',
        'CN=HttpCanary Root CA',
      ]) {
        final res = InutixTlsPinning.verifyCertificateMetadata(
          host: 'api.inutix.com',
          subject: 'CN=inutix.com',
          issuer: mitmIssuer,
          spkiSha256: 'fakeMitmSpki=',
        );
        expect(res.allowed, isFalse, reason: 'Debe rechazar $mitmIssuer');
        expect(res.reason, startsWith('mitm_issuer_detected'));
      }
    });

    test('rechaza certificado con sujeto distinto o vencido', () {
      final wrongSubject = InutixTlsPinning.verifyCertificateMetadata(
        host: 'api.inutix.com',
        subject: 'CN=evil-clone.org',
        issuer: "O=Let's Encrypt",
        spkiSha256: 'unknown=',
      );
      expect(wrongSubject.allowed, isFalse);

      final expired = InutixTlsPinning.verifyCertificateMetadata(
        host: 'api.inutix.com',
        subject: 'CN=inutix.com',
        issuer: "O=Let's Encrypt",
        spkiSha256: 'KWMT8gxIET/jstyd6SDGHo8Sc8yBwTkipYAacbeXYLc=',
        endValidity: DateTime.utc(2020, 1, 1),
        now: DateTime.utc(2026, 12, 7),
      );
      expect(expired.allowed, isFalse);
      expect(expired.reason, 'certificate_expired');
    });

    test('extrae SPKI SHA-256 exacto desde ASN.1 DER X.509', () {
      final rawSpkiBody = Uint8List.fromList([0x06, 0x02, 0x2A, 0x03, 0x03, 0x02, 0x00, 0x42]);
      final fullSpkiElement = Uint8List.fromList([0x30, rawSpkiBody.length, ...rawSpkiBody]);
      final certDer = _buildSyntheticX509Der(rawSpkiBody);
      final expected = base64.encode(sha256.convert(fullSpkiElement).bytes);

      expect(InutixTlsPinning.computeSpkiSha256Base64(certDer), expected);
    });
  });

  group('Fase 1.3 + 1.4 — LicenseGuard disperso + Gracia offline 24h / 0 en APK manipulado', () {
    test('offlineGrace es 24 horas y cae a 0 cuando el APK está manipulado', () {
      expect(InutilAuthService.offlineGrace, const Duration(hours: 24));
      expect(
        InutilAuthService.instance.effectiveOfflineGrace,
        const Duration(hours: 24),
      );

      AppIntegrityService.instance.setTrustStateForTest(
        trustLevel: AppTrustLevel.tampered,
        tampered: true,
        tamperReason: 'test tampered',
      );
      expect(
        InutilAuthService.instance.effectiveOfflineGrace,
        Duration.zero,
      );
    });

    test('LicenseGuard bloquea las 7 capacidades sin sesión iniciada', () {
      for (final feature in ProtectedFeature.values) {
        final verdict = LicenseGuard.check(feature);
        expect(verdict.allowed, isFalse, reason: 'Feature $feature debe bloquearse');
        expect(verdict.code, 'UNAUTHENTICATED');
      }
    });
  });

  group('Fase 2.1 + 2.2 — Tickets ES256 con nonce y epoch monotónico', () {
    test('rechaza ticket cuyo nonce devuelto no coincide con el enviado', () async {
      final kp = _TestEs256KeyPair.generate();
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      final client = MockClient((req) async {
        final ticket = kp.signPayload({
          'v': 1,
          'kid': 'k1',
          'uid': 'user_1',
          'role': 'user',
          'status': 'active',
          'licenseEpoch': 2,
          'nonce': 'WRONG_REPLAYED_NONCE_123456',
          'deviceId': 'dev_1',
          'platform': 'android',
          'apkCertSha256': AppIntegrityService.officialCertSha256,
          'iatMs': nowMs,
          'expMs': nowMs + 3600000,
          'offlineExpMs': nowMs + 86400000,
          'allowStreaming': true,
          'allowDownloads': true,
        });
        return http.Response(
          jsonEncode({'ok': true, 'serverNowMs': nowMs, 'ticket': ticket}),
          200,
        );
      });

      final svc = InutixLicenseTicketService(
        httpClient: client,
        pinnedPublicKeysHex: {'k1': kp.publicKeyHex},
        integrityLoader: () async => const InutixAppIntegrityInfo(
          packageName: AppIntegrityService.officialPackageName,
          apkCertSha256: AppIntegrityService.officialCertSha256,
        ),
      );
      final res = await svc.refreshFromServer(
        idToken: 'tok_abc',
        uid: 'user_1',
        deviceId: 'dev_1',
        appVersion: '3.3.73',
        force: true,
      );
      expect(res.status, LicenseTicketRefreshStatus.rejectedByServer);
      expect(res.rejectionCode, 'TICKET_NONCE_MISMATCH');
    });

    test('acepta ticket con nonce exacto e invalida al subir licenseEpoch', () async {
      final kp = _TestEs256KeyPair.generate();
      final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      var serverEpoch = 3;
      final client = MockClient((req) async {
        final reqJson = jsonDecode(req.body) as Map<String, dynamic>;
        final echoedNonce = (reqJson['nonce'] as String?) ?? '';
        expect(echoedNonce.length, greaterThanOrEqualTo(16));
        final ticket = kp.signPayload({
          'v': 1,
          'kid': 'k1',
          'uid': 'user_2',
          'role': 'user',
          'status': 'active',
          'licenseEpoch': serverEpoch,
          'nonce': echoedNonce,
          'deviceId': 'dev_2',
          'platform': 'android',
          'apkCertSha256': AppIntegrityService.officialCertSha256,
          'iatMs': nowMs,
          'expMs': nowMs + 3600000,
          'offlineExpMs': nowMs + 86400000,
          'allowStreaming': true,
          'allowDownloads': true,
        });
        return http.Response(
          jsonEncode({
            'ok': true,
            'serverNowMs': nowMs,
            'licenseEpoch': serverEpoch,
            'ticket': ticket,
          }),
          200,
          headers: {'x-inutix-license-epoch': '$serverEpoch'},
        );
      });

      final svc = InutixLicenseTicketService(
        httpClient: client,
        pinnedPublicKeysHex: {'k1': kp.publicKeyHex},
        integrityLoader: () async => const InutixAppIntegrityInfo(
          packageName: AppIntegrityService.officialPackageName,
          apkCertSha256: AppIntegrityService.officialCertSha256,
        ),
      );

      final okRes = await svc.refreshFromServer(
        idToken: 'tok_abc',
        uid: 'user_2',
        deviceId: 'dev_2',
        appVersion: '3.3.73',
        force: true,
      );
      expect(okRes.status, LicenseTicketRefreshStatus.ok);
      expect(svc.isOnlineStreamingAuthorized(uid: 'user_2', deviceId: 'dev_2'), isTrue);

      // Subir epoch en servidor revoca al instante el ticket en caché.
      await svc.observeServerEpoch(5);
      expect(svc.verifiedPayload, isNull);
      expect(svc.isOnlineStreamingAuthorized(uid: 'user_2', deviceId: 'dev_2'), isFalse);

      // Intentar reinyectar un ticket viejo de epoch 3 -> STALE_LICENSE_EPOCH.
      serverEpoch = 3;
      final staleRes = await svc.refreshFromServer(
        idToken: 'tok_abc',
        uid: 'user_2',
        deviceId: 'dev_2',
        appVersion: '3.3.73',
        force: true,
      );
      expect(staleRes.status, LicenseTicketRefreshStatus.rejectedByServer);
      expect(staleRes.rejectionCode, 'STALE_LICENSE_EPOCH');
    });
  });

  group('Fase 2.3 — SignedStreamUrlService y HlsStreamProxy (?exp=&sig=)', () {
    test('firma, verifica y rechaza URLs caducadas o alteradas', () {
      var now = DateTime.utc(2026, 12, 7, 12, 0, 0);
      final signer = SignedStreamUrlService(
        secretBytes: List<int>.generate(32, (i) => i + 1),
        clock: () => now,
      );
      final signed = signer.signUrl(
        'http://127.0.0.1:9999/s/s1/master.m3u8',
        ttl: const Duration(minutes: 5),
        scope: 's1',
      );
      final uri = Uri.parse(signed);
      expect(uri.queryParameters['exp'], isNotEmpty);
      expect(uri.queryParameters['sig'], isNotEmpty);
      expect(signer.verifyUri(uri, scope: 's1'), isTrue);
      // Scope distinto -> rechazado
      expect(signer.verifyUri(uri, scope: 's2'), isFalse);
      // Firma alterada -> rechazado
      final tampered = uri.replace(
        queryParameters: {
          ...uri.queryParameters,
          'sig': 'tampered_sig',
        },
      );
      expect(signer.verifyUri(tampered, scope: 's1'), isFalse);
      // Expirado (+10 min) -> rechazado
      now = now.add(const Duration(minutes: 10));
      expect(signer.verifyUri(uri, scope: 's1'), isFalse);
    });

    test('HlsStreamProxy emite URL firmada y responde 403 si se quita ?exp&sig', () async {
      final reg = await HlsStreamProxy.instance.registerHlsSession(
        upstreamUrl: 'https://example.invalid/live.m3u8',
      );
      final signedUri = Uri.parse(reg.localUrl);
      expect(signedUri.queryParameters['exp'], isNotEmpty);
      expect(signedUri.queryParameters['sig'], isNotEmpty);

      // Petición SIN firma al mismo endpoint -> 403 Forbidden (desactiva
      // temporalmente el HttpOverrides hermético de flutter_test para golpear
      // el socket real en 127.0.0.1).
      final unsignedUri = signedUri.replace(queryParameters: const {});
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      final client = HttpClient();
      try {
        final req = await client.getUrl(unsignedUri);
        final resp = await req.close();
        expect(resp.statusCode, HttpStatus.forbidden);
        await resp.drain<void>();
      } finally {
        client.close(force: true);
        HttpOverrides.global = previousOverrides;
      }
    });
  });

  group('Limpieza de producción', () {
    test('inutil_auth_gate.dart no conserva la bandera demo kModSkipLoginGate', () {
      final src = File('lib/widgets/inutil_auth_gate.dart').readAsStringSync();
      expect(src.contains('kModSkipLoginGate'), isFalse);
    });
  });
}
