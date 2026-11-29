import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/firebase_auth_service.dart';
import 'package:tubotv/services/firebase_config.dart';
import 'package:tubotv/services/firebase_firestore_service.dart';
import 'package:tubotv/services/inutil_wrapped_service.dart';
import 'package:tubotv/services/inutix_license_ticket_service.dart';
import 'package:tubotv/services/legacy_data_cleanup.dart';
import 'package:tubotv/services/tv_daily_usage_service.dart';

const String _tvPkg = 'dev.cesar.tubotv';
const String _tvCert =
    '00e7d8692c82722ff208f01100eae0fab868cf42372b53f6b69b506cf60765b0';

({pc.ECPrivateKey priv, String pubHex}) _generateEcKeyPair() {
  final rnd = pc.FortunaRandom();
  final seed = Uint8List(32);
  final rng = Random(13579);
  for (var i = 0; i < seed.length; i++) {
    seed[i] = rng.nextInt(256);
  }
  rnd.seed(pc.KeyParameter(seed));
  final gen = pc.ECKeyGenerator()
    ..init(
      pc.ParametersWithRandom(
        pc.ECKeyGeneratorParameters(pc.ECCurve_secp256r1()),
        rnd,
      ),
    );
  final pair = gen.generateKeyPair();
  final pubBytes = pair.publicKey.Q!.getEncoded(false);
  final pubHex =
      pubBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return (priv: pair.privateKey, pubHex: pubHex);
}

Uint8List _bigIntTo32(BigInt value) {
  final out = Uint8List(32);
  var v = value;
  for (var i = 31; i >= 0; i--) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v = v >> 8;
  }
  return out;
}

String _signTicketEs256(Map<String, Object?> payload, pc.ECPrivateKey priv) {
  final payloadB64 =
      base64Url.encode(utf8.encode(jsonEncode(payload))).replaceAll('=', '');
  final signer = pc.ECDSASigner(pc.SHA256Digest(), pc.HMac(pc.SHA256Digest(), 64));
  signer.init(true, pc.PrivateKeyParameter<pc.ECPrivateKey>(priv));
  final sig = signer.generateSignature(
    Uint8List.fromList(ascii.encode(payloadB64)),
  ) as pc.ECSignature;
  final raw64 = Uint8List(64)
    ..setRange(0, 32, _bigIntTo32(sig.r))
    ..setRange(32, 64, _bigIntTo32(sig.s));
  final sigB64 = base64Url.encode(raw64).replaceAll('=', '');
  return '$payloadB64.$sigB64';
}

Future<void> _seedUserSession({
  required String uid,
  required String email,
  String currentTvDeviceId = '',
  int phoneSwitchCount = 0,
  String phoneSwitchMonth = '',
}) async {
  final prefs = await SharedPreferences.getInstance();
  final expires = DateTime.now().add(const Duration(days: 30));
  await prefs.setString(
    'inutil_tv_auth_user_v3',
    jsonEncode({
      'uid': uid,
      'email': email,
      'displayName': email.split('@').first,
      'role': 'user',
      'status': 'active',
      'isActive': true,
      'accountExpiresAt': expires.toIso8601String(),
      'currentTvDeviceId': currentTvDeviceId,
      'currentSmartTvDeviceId': '',
      'phoneSwitchCount': phoneSwitchCount,
      'phoneSwitchMonth': phoneSwitchMonth,
    }),
  );
  await prefs.setString(
    'inutil_tv_auth_session_v3',
    jsonEncode({
      'uid': uid,
      'email': email,
      'idToken': 'inutix_ses_$uid',
      'refreshToken': 'inutix_ref_$uid',
    }),
  );
  await prefs.setString(
    'inutil_tv_last_validated_v3',
    DateTime.now().toIso8601String(),
  );
  await InutilAuthService.instance.initialize();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    FirebaseConfig.resetRelayReachability();
    InutilAuthService.testSkipOnlineValidation = true;
    InutilAuthService.inutixRefreshOverrideForTest = null;
    InutilAuthService.instance.ticketServiceOverrideForTest = null;
    InutilFirestoreService.instance.testClient = null;
    InutilTvLegacyDataCleanup.instance.uidForTesting = null;
    InutilTvWrappedService.instance.resetAllForTest();
    TvDailyUsageService.instance.resetForTest();
    await InutilAuthService.instance.signOut();
  });

  tearDown(() async {
    InutilAuthService.inutixRefreshOverrideForTest = null;
    InutilAuthService.instance.ticketServiceOverrideForTest = null;
    InutilFirestoreService.instance.testClient = null;
    FirebaseConfig.resetRelayReachability();
    InutilAuthService.testSkipOnlineValidation = true;
    await InutilAuthService.instance.signOut();
    InutilAuthService.testSkipOnlineValidation = false;
    InutilTvLegacyDataCleanup.instance.uidForTesting = null;
    InutilTvWrappedService.instance.resetAllForTest();
    TvDailyUsageService.instance.resetForTest();
  });

  group('Fix 1 — Aislamiento por uid en InutilTvWrappedService + onAccountSwitch + migración', () {
    test('claves locales incluyen uid y onAccountSwitch evita contaminación entre cuentas',
        () async {
      final fixedNow = DateTime.utc(2026, 11, 28, 16, 0);
      InutilTvWrappedService.instance.clockForTesting = () => fixedNow;

      InutilAuthService.inutixRefreshOverrideForTest = (rt) async => {
            'ok': true,
            'idToken': 'inutix_ses_for_$rt',
            'refreshToken': rt,
          };

      // Cuenta A inicia sesión y ve 600s en una serie
      await InutilAuthService.instance.signInWithPairedRefreshToken(
        'inutix_ref_a',
        uidHint: 'uid_alpha',
        emailHint: 'alpha@inutix.com',
      );
      InutilTvWrappedService.instance.recordWatchDelta(
        id: 'sk_a1',
        title: 'Serie Alpha',
        category: 'Series',
        deltaSeconds: 120,
      );
      InutilTvWrappedService.instance.recordWatchDelta(
        id: 'sk_a1',
        title: 'Serie Alpha',
        category: 'Series',
        deltaSeconds: 120,
      );
      await InutilTvWrappedService.instance.persistNow(year: 2026);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final sumA = await InutilTvWrappedService.instance.buildSummary(year: 2026);
      expect(sumA.totalSeconds, 240);
      expect(sumA.topTitle?.id, 'sk_a1');

      // Cambio a Cuenta B vía signOut() + login() -> debe limpiar memoria y cargar vacío
      await InutilAuthService.instance.signOut();
      await InutilAuthService.instance.signInWithPairedRefreshToken(
        'inutix_ref_b',
        uidHint: 'uid_beta',
        emailHint: 'beta@inutix.com',
      );

      final sumBEmpty = await InutilTvWrappedService.instance.buildSummary(year: 2026);
      expect(sumBEmpty.totalSeconds, 0);
      final dailyBEmpty = await InutilTvWrappedService.instance.dailyTotalsUtc();
      expect(dailyBEmpty, isEmpty);

      // Cuenta B ve otro contenido sin heredar nada de Cuenta A
      InutilTvWrappedService.instance.recordWatchDelta(
        id: 'cp_b1',
        title: 'Película Beta',
        category: 'Películas',
        deltaSeconds: 90,
      );
      await InutilTvWrappedService.instance.persistNow(year: 2026);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('inutiltv_wrapped_stats_v1_uid_alpha_2026'),
        contains('Serie Alpha'),
      );
      expect(
        prefs.getString('inutiltv_wrapped_stats_v1_uid_beta_2026'),
        contains('Película Beta'),
      );
      expect(
        prefs.getString('inutiltv_wrapped_stats_v1_uid_beta_2026'),
        isNot(contains('Serie Alpha')),
      );
      expect(prefs.containsKey('inutiltv_daily_usage_v1_uid_alpha'), isTrue);
      expect(prefs.containsKey('inutiltv_daily_usage_v1_uid_beta'), isTrue);

      // Regresar a Cuenta A recarga únicamente sus 240s de Serie Alpha
      await InutilAuthService.instance.signOut();
      await InutilAuthService.instance.signInWithPairedRefreshToken(
        'inutix_ref_a',
        uidHint: 'uid_alpha',
        emailHint: 'alpha@inutix.com',
      );
      final sumAReloaded =
          await InutilTvWrappedService.instance.buildSummary(year: 2026);
      expect(sumAReloaded.totalSeconds, 240);
      expect(sumAReloaded.topTitle?.title, 'Serie Alpha');
    });

    test('InutilTvLegacyDataCleanup adopta clave vieja solo en 1ra cuenta y borra en siguientes',
        () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'inutiltv_wrapped_stats_v1_2026': jsonEncode({
          'year': 2026,
          'totalSeconds': 3600,
          'totalSessions': 3,
          'titles': [
            {
              'id': 'm1',
              'title': 'Legacy Movie',
              'category': 'Películas',
              'plays': 1,
              'seconds': 3600,
            }
          ],
        }),
        'inutiltv_daily_usage_v1': jsonEncode({
          '20261128': {
            'seconds': 3600,
            'sessions': 2,
            'opens': 4,
            'sessionIds': ['m1', 'm2'],
          },
        }),
        'inutiltv_daily_report_sent_v1': jsonEncode({
          'uid_first': ['20261128'],
        }),
      });

      final res1 =
          await InutilTvLegacyDataCleanup.instance.runOnce(uid: 'uid_first');
      expect(res1, isNotNull);
      expect(
        res1!['adopted'],
        containsAll([
          'inutiltv_wrapped_stats_v1_uid_first_2026',
          'inutiltv_daily_usage_v1_uid_first',
        ]),
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('inutiltv_wrapped_stats_v1_2026'), isFalse);
      expect(prefs.containsKey('inutiltv_daily_usage_v1'), isFalse);
      expect(prefs.containsKey('inutiltv_daily_report_sent_v1'), isFalse);
      expect(
        prefs.getString('inutiltv_wrapped_stats_v1_uid_first_2026'),
        contains('Legacy Movie'),
      );

      // Re-ejecutar en la misma cuenta es idempotente
      expect(
        await InutilTvLegacyDataCleanup.instance.runOnce(uid: 'uid_first'),
        isNull,
      );

      // Si reaparece una clave vieja y entra una 2da cuenta, se borra sin adoptar
      await prefs.setString(
        'inutiltv_wrapped_stats_v1_2026',
        jsonEncode({'year': 2026, 'totalSeconds': 999}),
      );
      await prefs.setString(
        'inutiltv_daily_usage_v1',
        jsonEncode({'20261128': {'seconds': 999, 'sessions': 1, 'opens': 1}}),
      );

      final res2 =
          await InutilTvLegacyDataCleanup.instance.runOnce(uid: 'uid_second');
      expect(res2, isNotNull);
      expect(res2!['adopted'], isEmpty);
      expect(
        res2['deleted'],
        containsAll([
          'inutiltv_wrapped_stats_v1_2026',
          'inutiltv_daily_usage_v1',
        ]),
      );
      expect(prefs.containsKey('inutiltv_wrapped_stats_v1_uid_second_2026'), isFalse);
      expect(prefs.containsKey('inutiltv_daily_usage_v1_uid_second'), isFalse);
    });
  });

  group('Fix 2 & Fix 3 — Reporte diario incremental + dailyCounters en tv_wrapped', () {
    test('re-reporta cuando crecen tvMinutes/tvSessions/tvOpens tras cooldown de 15 min',
        () async {
      var now = DateTime.utc(2026, 11, 28, 10, 0);
      InutilTvWrappedService.instance.clockForTesting = () => now;
      TvDailyUsageService.instance.clockForTesting = () => now;

      final posts = <Map<String, dynamic>>[];
      FirebaseConfig.cloudRelayHostOverrideForTest = 'api.inutix.com';
      InutilFirestoreService.instance.testClient = MockClient((req) async {
        posts.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(jsonEncode({'ok': true}), 200);
      });

      await _seedUserSession(uid: 'uid_inc', email: 'inc@inutix.com');
      InutilTvWrappedService.instance.noteAppOpen();
      InutilTvWrappedService.instance.recordWatchDelta(
        id: 'ep1',
        title: 'Ep 1',
        category: 'Series',
        deltaSeconds: 18,
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));

      // 1er envío: 0.3 min, 1 sesión, 1 open
      expect(await TvDailyUsageService.instance.flush(), isTrue);
      expect(posts, hasLength(1));
      expect(posts.last['tvMinutes'], 0.3);
      expect(posts.last['tvSessions'], 1);
      expect(posts.last['tvOpens'], 1);

      // Crece el consumo 5 min después -> dentro del cooldown de 15 min, NO envía aún
      now = now.add(const Duration(minutes: 5));
      InutilTvWrappedService.instance.recordWatchDelta(
        id: 'ep1',
        title: 'Ep 1',
        category: 'Series',
        deltaSeconds: 120,
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(await TvDailyUsageService.instance.flush(), isFalse);
      expect(posts, hasLength(1));

      // Tras pasar 15 min exactos -> SÍ re-reporta el acumulado real (2.3 min)
      now = now.add(const Duration(minutes: 10));
      expect(await TvDailyUsageService.instance.flush(), isTrue);
      expect(posts, hasLength(2));
      expect(posts.last['tvMinutes'], 2.3);
      expect(posts.last['tvSessions'], 1);
      expect(posts.last['tvOpens'], 1);

      // Si nada creció, aunque pasen 30 min más NO re-reporta
      now = now.add(const Duration(minutes: 30));
      expect(await TvDailyUsageService.instance.flush(), isFalse);
      expect(posts, hasLength(2));

      // Verificar que persisted marker guarda (tvMinutes, tvSessions, tvOpens, epochMillis)
      final prefs = await SharedPreferences.getInstance();
      final markerRaw = jsonDecode(
        prefs.getString(TvDailyUsageService.sentKey)!,
      ) as Map<String, dynamic>;
      final entry = markerRaw['uid_inc|20261128'] as Map<String, dynamic>;
      expect(entry['tvMinutes'], 2.3);
      expect(entry['tvSessions'], 1);
      expect(entry['tvOpens'], 1);
      expect(entry['epochMillis'], isA<int>());
    });

    test('tv_wrapped_<year>.toMap() incluye dailyCounters compatible con rebuild del relay',
        () async {
      final now = DateTime.utc(2026, 11, 28, 18, 0);
      InutilTvWrappedService.instance.clockForTesting = () => now;

      final pushedDocs = <Map<String, dynamic>>[];
      FirebaseConfig.cloudRelayHostOverrideForTest = 'api.inutix.com';
      InutilFirestoreService.instance.testClient = MockClient((req) async {
        if (req.method == 'PATCH' && req.url.path.contains('tv_wrapped_2026')) {
          pushedDocs.add(jsonDecode(req.body) as Map<String, dynamic>);
        }
        return http.Response(jsonEncode({'ok': true}), 200);
      });

      await _seedUserSession(uid: 'uid_wrap', email: 'wrap@inutix.com');
      InutilTvWrappedService.instance.noteAppOpen();
      InutilTvWrappedService.instance.recordWatchDelta(
        id: 'sk_10',
        title: 'Break',
        category: 'Series',
        deltaSeconds: 120,
      );
      InutilTvWrappedService.instance.recordWatchDelta(
        id: 'sk_11',
        title: 'Call',
        category: 'Series',
        deltaSeconds: 60,
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));

      final map =
          await InutilTvWrappedService.instance.exportYearMapForTest(year: 2026);
      final counters = map['dailyCounters'] as List<dynamic>;
      expect(counters, hasLength(1));
      final day = counters.first as Map<String, dynamic>;
      expect(day['day'], '20261128');
      expect(day['seconds'], 180);
      expect(day['plays'], 2);
      expect(day['opens'], 1);

      await InutilTvWrappedService.instance.syncCurrentYearToCloud(year: 2026);
      expect(pushedDocs, hasLength(1));
      final fields = pushedDocs.single['fields'] as Map<String, dynamic>;
      expect(fields.containsKey('dailyCounters'), isTrue);
    });
  });

  group('Fix 4 — DEVICE_CONFLICT / PHONE_CONFLICT reclamo + re-solicitud ES256', () {
    test('reclama ranura con cuota disponible y re-solicita ticket ES256 para desbloquear',
        () async {
      final keys = _generateEcKeyPair();
      final futureMs =
          DateTime.now().add(const Duration(hours: 24)).millisecondsSinceEpoch;
      var firestoreHolder = 'otro_tv_anterior';
      var firestoreSwitches = 1;
      var ticketAttempts = 0;

      await _seedUserSession(
        uid: 'uid_switch',
        email: 'switch@inutix.com',
        currentTvDeviceId: 'otro_tv_anterior',
      );
      final myDeviceId = InutilAuthService.instance.deviceId;
      final now = DateTime.now();
      final month =
          '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';

      final ticketService = InutixLicenseTicketService(
        pinnedPublicKeysHex: {'k1': keys.pubHex},
        integrityLoader: () async => const InutixAppIntegrityInfo(
          packageName: _tvPkg,
          apkCertSha256: _tvCert,
        ),
        httpClient: MockClient((req) async {
          ticketAttempts++;
          if (firestoreHolder != myDeviceId) {
            return http.Response(
              jsonEncode({
                'ok': false,
                'code': 'DEVICE_CONFLICT',
                'message': 'Otro dispositivo activo.',
              }),
              403,
            );
          }
          final signed = _signTicketEs256({
            'v': 1,
            'kid': 'k1',
            'uid': 'uid_switch',
            'app': 'tv',
            'deviceId': myDeviceId,
            'packageName': _tvPkg,
            'apkCertSha256': _tvCert,
            'status': 'active',
            'role': 'user',
            'allowStreaming': true,
            'iatMs': DateTime.now().millisecondsSinceEpoch,
            'expMs': futureMs,
            'serverNowMs': DateTime.now().millisecondsSinceEpoch,
            'profileVersions': <String, String>{},
          }, keys.priv);
          return http.Response(
            jsonEncode({
              'ok': true,
              'serverNowMs': DateTime.now().millisecondsSinceEpoch,
              'ticket': signed,
            }),
            200,
          );
        }),
      );

      InutilFirestoreService.instance.testClient = MockClient((req) async {
        if (req.method == 'GET') {
          return http.Response(
            jsonEncode({
              'name':
                  'projects/inutil-music-app/databases/(default)/documents/users/uid_switch',
              'fields': {
                'uid': {'stringValue': 'uid_switch'},
                'email': {'stringValue': 'switch@inutix.com'},
                'role': {'stringValue': 'user'},
                'status': {'stringValue': 'active'},
                'isActive': {'booleanValue': true},
                'currentTvDeviceId': {'stringValue': firestoreHolder},
                'currentSmartTvDeviceId': {'stringValue': ''},
                'phoneSwitchCount': {'integerValue': '$firestoreSwitches'},
                'phoneSwitchMonth': {'stringValue': month},
              },
            }),
            200,
          );
        }
        if (req.method == 'PATCH') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          final fields = body['fields'] as Map<String, dynamic>;
          firestoreHolder =
              fields['currentTvDeviceId']['stringValue'] as String;
          firestoreSwitches = int.parse(
            fields['phoneSwitchCount']['integerValue'] as String,
          );
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        return http.Response('{}', 404);
      });

      final auth = InutilAuthService.instance;
      auth.ticketServiceOverrideForTest = ticketService;

      final firstRes = await ticketService.refreshFromServer(
        idToken: 'inutix_ses_uid_switch',
        uid: 'uid_switch',
        deviceId: myDeviceId,
        appVersion: '3.3.59',
        force: true,
      );
      expect(firstRes.status, LicenseTicketRefreshStatus.rejectedByServer);
      expect(ticketService.hasServerRejection, isTrue);

      await auth.applyTicketRefreshResultForTest(firstRes);

      expect(ticketAttempts, 2);
      expect(firestoreHolder, myDeviceId);
      expect(firestoreSwitches, 2);
      expect(ticketService.hasServerRejection, isFalse);
      expect(auth.isKickedOut, isFalse);
      expect(auth.isAccessAllowed, isTrue);
    });

    test('si cuota mensual está agotada (3/3), respeta rechazo y no roba la ranura',
        () async {
      final keys = _generateEcKeyPair();
      var firestoreHolder = 'otro_tv_propietario';
      var patchCalls = 0;

      await _seedUserSession(
        uid: 'uid_exhausted',
        email: 'exhausted@inutix.com',
        currentTvDeviceId: 'otro_tv_propietario',
      );
      final myDeviceId = InutilAuthService.instance.deviceId;
      final now = DateTime.now();
      final month =
          '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';

      final ticketService = InutixLicenseTicketService(
        pinnedPublicKeysHex: {'k1': keys.pubHex},
        integrityLoader: () async => const InutixAppIntegrityInfo(
          packageName: _tvPkg,
          apkCertSha256: _tvCert,
        ),
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'ok': false,
              'code': 'PHONE_CONFLICT',
              'message': 'Otro dispositivo tiene el control activo.',
            }),
            403,
          ),
        ),
      );

      InutilFirestoreService.instance.testClient = MockClient((req) async {
        if (req.method == 'GET') {
          return http.Response(
            jsonEncode({
              'name':
                  'projects/inutil-music-app/databases/(default)/documents/users/uid_exhausted',
              'fields': {
                'uid': {'stringValue': 'uid_exhausted'},
                'email': {'stringValue': 'exhausted@inutix.com'},
                'role': {'stringValue': 'user'},
                'status': {'stringValue': 'active'},
                'isActive': {'booleanValue': true},
                'currentTvDeviceId': {'stringValue': firestoreHolder},
                'phoneSwitchCount': {'integerValue': '3'},
                'phoneSwitchMonth': {'stringValue': month},
              },
            }),
            200,
          );
        }
        if (req.method == 'PATCH') {
          patchCalls++;
        }
        return http.Response('{}', 200);
      });

      final auth = InutilAuthService.instance;
      auth.ticketServiceOverrideForTest = ticketService;

      final res = await ticketService.refreshFromServer(
        idToken: 'inutix_ses_uid_exhausted',
        uid: 'uid_exhausted',
        deviceId: myDeviceId,
        appVersion: '3.3.59',
        force: true,
      );
      await auth.applyTicketRefreshResultForTest(res);

      expect(patchCalls, 0);
      expect(firestoreHolder, 'otro_tv_propietario');
      expect(auth.isKickedOut, isTrue);
      expect(auth.kickedOutReason, contains('3 veces este mes'));
      expect(auth.isAccessAllowed, isFalse);
    });
  });
}
