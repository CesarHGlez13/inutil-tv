import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// Servicio de URLs de stream firmadas y caducables (`?exp=<epoch>&sig=<hmac>`)
/// siguiendo el mismo patrón criptográfico del Inutix Media Vault (Fase 2.3).
///
/// Se aplica sobre sesiones locales del [HlsStreamProxy] (`127.0.0.1`) y sobre
/// pases de stream vinculados a sesión/dispositivo, garantizando que:
/// - Ninguna URL extraída de logs o memoria sobrevive más allá de su ventana
///   [ttl] (por defecto 30 minutos para sesiones locales).
/// - Ningún tercero en el mismo equipo puede adivinar ni reutilizar una URL
///   sin la firma HMAC-SHA256 válida.
/// - La verificación de firma usa comparación en tiempo constante.
class SignedStreamUrlService {
  SignedStreamUrlService({
    List<int>? secretBytes,
    DateTime Function()? clock,
  })  : _secret = List<int>.unmodifiable(
          secretBytes ?? _generateEphemeralSecret(),
        ),
        _clock = clock ?? DateTime.now;

  static final SignedStreamUrlService instance = SignedStreamUrlService();

  /// TTL por defecto de una URL local firmada del proxy (30 min; suficiente
  /// para episodios/películas con renovación automática al re-registrar).
  static const Duration defaultLocalTtl = Duration(minutes: 30);

  /// TTL corto para pases de stream efímeros (10 min).
  static const Duration shortStreamTtl = Duration(minutes: 10);

  final List<int> _secret;
  final DateTime Function() _clock;

  static List<int> _generateEphemeralSecret() {
    final rng = Random.secure();
    return List<int>.generate(32, (_) => rng.nextInt(256));
  }

  /// Firma [rawUrl] agregando query params `exp` (segundos Unix UTC) y `sig`
  /// (HMAC-SHA256 base64url sin padding sobre `path|exp|scope`).
  String signUrl(
    String rawUrl, {
    Duration ttl = defaultLocalTtl,
    String scope = '',
  }) {
    final uri = Uri.parse(rawUrl);
    final exp =
        _clock().toUtc().add(ttl).millisecondsSinceEpoch ~/ 1000;
    final sig = _computeSignature(
      path: uri.path,
      exp: exp,
      scope: scope,
    );
    final qp = Map<String, String>.from(uri.queryParameters);
    qp['exp'] = exp.toString();
    qp['sig'] = sig;
    return uri.replace(queryParameters: qp).toString();
  }

  /// Verifica que [uri] posea `exp` vigente y `sig` criptográficamente válida.
  bool verifyUri(
    Uri uri, {
    String scope = '',
    Duration clockSkew = const Duration(seconds: 15),
  }) {
    final expRaw = uri.queryParameters['exp']?.trim() ?? '';
    final sig = uri.queryParameters['sig']?.trim() ?? '';
    if (expRaw.isEmpty || sig.isEmpty) return false;
    final exp = int.tryParse(expRaw);
    if (exp == null || exp <= 0) return false;

    final nowSec =
        (_clock().toUtc().millisecondsSinceEpoch ~/ 1000) -
            clockSkew.inSeconds;
    if (exp < nowSec) return false;

    final expected = _computeSignature(
      path: uri.path,
      exp: exp,
      scope: scope,
    );
    return _constantTimeEquals(sig, expected);
  }

  /// Verifica un par `(exp, sig)` para un [path] y [scope] arbitrarios.
  bool verifyPath({
    required String path,
    required String? expParam,
    required String? sigParam,
    String scope = '',
  }) {
    if (expParam == null || sigParam == null) return false;
    final exp = int.tryParse(expParam.trim());
    if (exp == null || exp <= 0) return false;
    final nowSec = _clock().toUtc().millisecondsSinceEpoch ~/ 1000;
    if (exp < nowSec) return false;
    final expected = _computeSignature(
      path: path,
      exp: exp,
      scope: scope,
    );
    return _constantTimeEquals(sigParam.trim(), expected);
  }

  /// Genera un nonce criptográfico Base64URL de [byteLength] bytes (mín. 16 B)
  /// para vincular tickets ES256 y solicitudes de Play Integrity.
  static String generateNonce({int byteLength = 24}) {
    final len = byteLength < 16 ? 16 : byteLength;
    final rng = Random.secure();
    final bytes = List<int>.generate(len, (_) => rng.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  String _computeSignature({
    required String path,
    required int exp,
    required String scope,
  }) {
    final canonical = '$path|$exp|$scope';
    final hmac = Hmac(sha256, _secret);
    final digest = hmac.convert(utf8.encode(canonical));
    return base64Url.encode(digest.bytes).replaceAll('=', '');
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Comprueba si una URL remota ya contiene un pase firmado caducable válido
  /// (`exp` > ahora y `sig` presente, como los blobs de Media Vault o streams
  /// firmados del Edge).
  @visibleForTesting
  static bool hasUnexpiredSignedParams(
    String rawUrl, {
    DateTime? now,
  }) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return false;
    final expRaw = uri.queryParameters['exp']?.trim() ?? '';
    final sig = uri.queryParameters['sig']?.trim() ?? '';
    if (expRaw.isEmpty || sig.isEmpty) return false;
    final exp = int.tryParse(expRaw);
    if (exp == null || exp <= 0) return false;
    final nowSec = (now ?? DateTime.now().toUtc()).millisecondsSinceEpoch ~/ 1000;
    return exp >= nowSec;
  }
}
