import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/firebase_auth_service.dart';
import 'package:tubotv/services/firebase_config.dart';
import 'package:tubotv/services/firebase_firestore_service.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/services/tv_qr_pairing_service.dart';
import 'package:tubotv/widgets/inutil_auth_gate.dart';

class _InMemoryPairingStore {
  final Map<String, Map<String, dynamic>> docsByKey = {};
  final List<({String method, Uri uri, String? authHeader})> requests = [];

  static String _key(String host, String path) => '$host$path';

  void putDoc(String host, String relPath, Map<String, dynamic> fields) {
    docsByKey[_key(
      host,
      '/v1/projects/${FirebaseConfig.projectId}/databases/(default)/documents/$relPath',
    )] = Map<String, dynamic>.from(fields);
  }

  MockClient createClient({
    Set<String> failingHostsOnPatch = const {},
    Set<String> failingHostsOnGet = const {},
  }) {
    return MockClient((req) async {
      final host = req.url.host;
      final path = req.url.path;
      requests.add((
        method: req.method,
        uri: req.url,
        authHeader: req.headers['Authorization'],
      ));
      final k = _key(host, path);

      if (req.method == 'PATCH') {
        if (failingHostsOnPatch.contains(host)) {
          return http.Response('{"error":{"code":403}}', 403);
        }
        final decoded = jsonDecode(req.body) as Map<String, dynamic>;
        final newFields =
            (decoded['fields'] as Map<String, dynamic>?) ?? <String, dynamic>{};
        final mask = req.url.queryParametersAll['updateMask.fieldPaths'];
        final merged = <String, dynamic>{
          if (docsByKey.containsKey(k)) ...docsByKey[k]!,
        };
        if (mask != null && mask.isNotEmpty) {
          for (final field in mask) {
            if (newFields.containsKey(field)) {
              merged[field] = newFields[field];
            }
          }
        } else {
          merged
            ..clear()
            ..addAll(newFields);
        }
        docsByKey[k] = merged;
        return http.Response(
          jsonEncode({'name': path, 'fields': merged}),
          200,
        );
      }

      if (req.method == 'GET') {
        if (failingHostsOnGet.contains(host)) {
          return http.Response('{"error":{"code":500}}', 500);
        }
        final doc = docsByKey[k];
        if (doc == null) {
          return http.Response('{"error":{"code":404}}', 404);
        }
        return http.Response(
          jsonEncode({'name': path, 'fields': doc}),
          200,
        );
      }

      if (req.method == 'DELETE') {
        docsByKey.remove(k);
        return http.Response('{}', 200);
      }

      return http.Response('method not allowed', 405);
    });
  }
}

Future<void> _seedAuthUser({
  required String uid,
  required String email,
  required String idToken,
  required String refreshToken,
  String role = 'user',
  String status = 'active',
  bool isActive = true,
  DateTime? expiresAt,
}) async {
  final prefs = await SharedPreferences.getInstance();
  final effectiveExpiry =
      expiresAt ?? DateTime.now().add(const Duration(days: 30));
  await prefs.setString(
    'inutil_tv_auth_user_v3',
    jsonEncode({
      'uid': uid,
      'email': email,
      'displayName': 'Cesar Polilla',
      'role': role,
      'status': status,
      'isActive': isActive,
      'accountExpiresAt': effectiveExpiry.toIso8601String(),
    }),
  );
  await prefs.setString(
    'inutil_tv_auth_session_v3',
    jsonEncode({
      'uid': uid,
      'email': email,
      'idToken': idToken,
      'refreshToken': refreshToken,
    }),
  );
  await prefs.setString(
    'inutil_tv_last_validated_v3',
    DateTime.now().toIso8601String(),
  );
  await InutilAuthService.instance.initialize();
}

String _validFakeJwt() {
  final header = base64Url.encode(utf8.encode('{"alg":"RS256"}'));
  final exp = DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
      1000;
  final payload = base64Url.encode(utf8.encode('{"exp":$exp,"sub":"fb_uid_1"}'));
  return '$header.$payload.sig';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    FirebaseConfig.resetRelayReachability();
    FirebaseConfig.cloudRelayHostOverrideForTest = '';
    InutilFirestoreService.instance.testClient = null;
    InutilAuthService.inutixRefreshOverrideForTest = null;
    InutilAuthService.testSkipOnlineValidation = true;
    await InutilAuthService.instance.signOut();
    TvModeService.instance.resetForTest();
  });

  tearDown(() async {
    InutilFirestoreService.instance.testClient = null;
    InutilAuthService.inutixRefreshOverrideForTest = null;
    FirebaseConfig.resetRelayReachability();
    TvModeService.instance.resetForTest();
    InutilAuthService.testSkipOnlineValidation = true;
    await InutilAuthService.instance.signOut();
    InutilAuthService.testSkipOnlineValidation = false;
  });

  group('v3.3.134 — Fix split-brain QR pairing entre TV sin sesión y móvil inutix_*',
      () {
    test('sin FB_CLOUD_RELAY_HOST, TV crea y sondea api.inutix.com y móvil inutix_* aprueba allí sin tocar Google',
        () async {
      final store = _InMemoryPairingStore();
      InutilFirestoreService.instance.testClient = store.createClient();
      // Mantiene intacta la semántica de dailyReportEndpointIsRelay sin relay.
      expect(FirebaseConfig.dailyReportEndpointIsRelay, isFalse);

      // 1. TV sin sesión crea QR (sin Authorization header)
      final session = await TvQrPairingService.instance.createTvSession();
      expect(session, isNotNull);
      expect(
        session!.activeBaseUrls,
        containsAll([
          'https://api.inutix.com/v1/projects/${FirebaseConfig.projectId}/databases/(default)/documents',
          'https://firestore.googleapis.com/v1/projects/${FirebaseConfig.projectId}/databases/(default)/documents',
        ]),
      );
      final tvCreateReqs = store.requests.where((r) => r.method == 'PATCH');
      for (final r in tvCreateReqs) {
        expect(r.authHeader, isNull);
      }

      // 2. Celular con sesión nativa Inutix aprueba el QR solo contra api.inutix.com
      store.requests.clear();
      await _seedAuthUser(
        uid: 'g_10345796177367386875',
        email: 'cpolilla611@gmail.com',
        idToken: 'inutix_ses_phone_123',
        refreshToken: 'inutix_ref_phone_abc',
      );
      final approveErr =
          await TvQrPairingService.instance.approveFromMobile(session.qrUri);
      expect(approveErr, isNull);
      expect(
        store.requests.map((r) => r.uri.host).toSet(),
        {'api.inutix.com'},
      );
      expect(
        store.requests.every((r) => r.authHeader == 'Bearer inutix_ses_phone_123'),
        isTrue,
      );

      // 3. De vuelta en la TV sin sesión: sondea api.inutix.com, descifra y autentica
      await InutilAuthService.instance.signOut();
      store.requests.clear();
      InutilAuthService.inutixRefreshOverrideForTest = (rt) async {
        expect(rt, 'inutix_ref_phone_abc');
        return {
          'ok': true,
          'idToken': 'inutix_ses_tv_new',
          'refreshToken': 'inutix_ref_tv_new',
        };
      };

      final pollRes =
          await TvQrPairingService.instance.pollAndCompleteTvSession(session);
      expect(pollRes, 'OK');
      expect(InutilAuthService.instance.currentUser, isNotNull);
      expect(
        InutilAuthService.instance.currentUser!.uid,
        'g_10345796177367386875',
      );
      expect(
        InutilAuthService.instance.currentUser!.idToken,
        'inutix_ses_tv_new',
      );
      expect(
        store.requests
            .where((r) => r.method == 'GET')
            .every((r) => r.authHeader == null),
        isTrue,
      );
    });

    test('createTvSession sobrevive si Google Firestore responde 403 pero api.inutix.com responde 200',
        () async {
      final store = _InMemoryPairingStore();
      InutilFirestoreService.instance.testClient = store.createClient(
        failingHostsOnPatch: {'firestore.googleapis.com'},
      );

      final session = await TvQrPairingService.instance.createTvSession();
      expect(session, isNotNull);
      expect(
        session!.activeBaseUrls,
        [
          'https://api.inutix.com/v1/projects/${FirebaseConfig.projectId}/databases/(default)/documents',
        ],
      );
    });

    test('approveFromMobileWithCode empareja por código manual en api.inutix.com',
        () async {
      final store = _InMemoryPairingStore();
      InutilFirestoreService.instance.testClient = store.createClient();

      final session = await TvQrPairingService.instance.createTvSession();
      expect(session, isNotNull);

      await _seedAuthUser(
        uid: 'g_10345796177367386875',
        email: 'cpolilla611@gmail.com',
        idToken: 'inutix_ses_phone_code',
        refreshToken: 'inutix_ref_phone_code',
      );
      final approveErr = await TvQrPairingService.instance
          .approveFromMobileWithCode(session!.displayCode);
      expect(approveErr, isNull);

      await InutilAuthService.instance.signOut();
      InutilAuthService.inutixRefreshOverrideForTest = (rt) async => {
            'ok': true,
            'idToken': 'inutix_ses_tv_code',
            'refreshToken': rt,
          };

      final pollRes =
          await TvQrPairingService.instance.pollAndCompleteTvSession(session);
      expect(pollRes, 'OK');
      expect(
        InutilAuthService.instance.currentUser?.idToken,
        'inutix_ses_tv_code',
      );
    });

    test('pollAndCompleteTvSession completa si api.inutix.com sigue pending y Google Firestore tiene approved (móvil legacy)',
        () async {
      final store = _InMemoryPairingStore();
      InutilFirestoreService.instance.testClient = store.createClient();

      final session = await TvQrPairingService.instance.createTvSession();
      expect(session, isNotNull);

      final encrypted = TvQrPairingService.encryptPayload(
        {
          'refreshToken': 'inutix_ref_legacy_fallback',
          'uid': 'uid_legacy_fb',
          'email': 'legacy@example.com',
          'displayName': 'Legacy',
        },
        session!.secretKey,
      );
      store.putDoc(
        'firestore.googleapis.com',
        'tv_pairing/${session.code}',
        {
          'status': {'stringValue': 'approved'},
          'mode': {'stringValue': 'qr'},
          'payload': {'stringValue': encrypted},
        },
      );

      InutilAuthService.inutixRefreshOverrideForTest = (rt) async => {
            'ok': true,
            'idToken': 'inutix_ses_legacy_ok',
            'refreshToken': rt,
          };

      final res =
          await TvQrPairingService.instance.pollAndCompleteTvSession(session);
      expect(res, 'OK');
      expect(InutilAuthService.instance.currentUser?.uid, 'uid_legacy_fb');
    });

    test('móvil con JWT Firebase encuentra y aprueba código existente solo en firestore.googleapis.com',
        () async {
      final store = _InMemoryPairingStore();
      InutilFirestoreService.instance.testClient = store.createClient();

      const oldCode = 'ABCD2345';
      final key = TvQrPairingService.generateSecretKey();
      final uri = TvQrPairingService.buildQrUri(oldCode, key);
      store.putDoc('firestore.googleapis.com', 'tv_pairing/$oldCode', {
        'status': {'stringValue': 'pending'},
      });

      final jwt = _validFakeJwt();
      await _seedAuthUser(
        uid: 'fb_uid_1',
        email: 'fbuser@example.com',
        idToken: jwt,
        refreshToken: 'fb_refresh_1',
      );

      final err = await TvQrPairingService.instance.approveFromMobile(uri);
      expect(err, isNull);
      const googleKey =
          'firestore.googleapis.com/v1/projects/${FirebaseConfig.projectId}/databases/(default)/documents/tv_pairing/$oldCode';
      expect(store.docsByKey[googleKey]?['status'], {'stringValue': 'approved'});
    });

    testWidgets(
        'InutilAuthGate pasa de QR login a APP_INTERIOR automáticamente al aprobarse el código',
        (tester) async {
      TvModeService.instance.setForTest(detectedTv: true);
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final store = _InMemoryPairingStore();
      InutilFirestoreService.instance.testClient = store.createClient();

      await tester.pumpWidget(
        const MaterialApp(
          home: InutilAuthGate(
            child: Scaffold(body: Text('APP_INTERIOR')),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(InutilAuthScreen), findsOneWidget);
      expect(find.text('APP_INTERIOR'), findsNothing);

      // Obtener el código creado en api.inutix.com por la TV
      final createdEntry = store.docsByKey.entries.firstWhere(
        (e) => e.key.startsWith('api.inutix.com') && e.key.contains('/tv_pairing/'),
      );
      final code = createdEntry.key.split('/').last;
      final encrypted = TvQrPairingService.encryptPayload(
        {
          'refreshToken': 'inutix_ref_widget_ok',
          'uid': 'uid_widget_admin',
          'email': 'cesar@inutilmusic.com',
          'displayName': 'Cesar',
        },
        TvQrPairingService.deriveManualCodeKey(code),
      );
      store.putDoc('api.inutix.com', 'tv_pairing/$code', {
        'status': {'stringValue': 'approved'},
        'mode': {'stringValue': 'code'},
        'payload': {'stringValue': encrypted},
      });
      InutilAuthService.inutixRefreshOverrideForTest = (rt) async => {
            'ok': true,
            'idToken': 'inutix_ses_widget_ok',
            'refreshToken': rt,
          };

      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('APP_INTERIOR'), findsOneWidget);
      expect(find.byType(InutilAuthScreen), findsNothing);
    });
  });
}
