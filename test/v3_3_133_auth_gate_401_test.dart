import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/services/firebase_auth_service.dart';

Future<void> _seedInutixSession({
  required String uid,
  required String email,
  String idToken = 'inutix_ses_old',
  String refreshToken = 'inutix_ref_old',
}) async {
  final prefs = await SharedPreferences.getInstance();
  final user = <String, dynamic>{
    'uid': uid,
    'email': email,
    'displayName': email.split('@').first,
    'role': 'user',
    'status': 'active',
    'isActive': true,
    'accountExpiresAt': DateTime.now().add(const Duration(days: 30)).toIso8601String(),
  };
  await prefs.setString('inutil_tv_auth_user_v3', jsonEncode(user));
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
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    InutilAuthService.testSkipOnlineValidation = true;
    InutilAuthService.inutixRefreshOverrideForTest = null;
    await InutilAuthService.instance.signOut();
    InutilAuthService.testSkipOnlineValidation = false;
  });

  tearDown(() async {
    InutilAuthService.inutixRefreshOverrideForTest = null;
    InutilAuthService.testSkipOnlineValidation = true;
    await InutilAuthService.instance.signOut();
    InutilAuthService.testSkipOnlineValidation = false;
  });

  group('v3.3.133 — Gate de autenticación ante refresco 401', () {
    test('initialize() purga la sesión si /auth/refresh responde fallo definitivo (null)',
        () async {
      await _seedInutixSession(
        uid: 'uid_expired_401',
        email: 'expirado401@example.com',
      );
      InutilAuthService.inutixRefreshOverrideForTest = (_) async => null;

      await InutilAuthService.instance.initialize();

      expect(InutilAuthService.instance.isInitialized, isTrue);
      expect(InutilAuthService.instance.currentUser, isNull);
    });

    test('initialize() conserva y actualiza la sesión si /auth/refresh devuelve nuevos tokens',
        () async {
      await _seedInutixSession(
        uid: 'uid_valid_refresh',
        email: 'valido@example.com',
      );
      InutilAuthService.inutixRefreshOverrideForTest = (_) async => {
            'idToken': 'inutix_ses_new',
            'refreshToken': 'inutix_ref_new',
          };

      await InutilAuthService.instance.initialize();

      expect(InutilAuthService.instance.isInitialized, isTrue);
      expect(InutilAuthService.instance.currentUser, isNotNull);
      expect(InutilAuthService.instance.currentUser!.idToken, 'inutix_ses_new');
      expect(
        InutilAuthService.instance.currentUser!.refreshToken,
        'inutix_ref_new',
      );
    });
  });
}
