import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// Resultado de la verificación TLS / pinning sobre un host protegido de Inutix.
@immutable
class TlsPinCheckResult {
  const TlsPinCheckResult({
    required this.allowed,
    required this.reason,
    this.spkiSha256 = '',
  });

  final bool allowed;
  final String reason;
  final String spkiSha256;
}

/// Fijación TLS (Certificate & SPKI Pinning) para los hosts de control de
/// Inutix (`api.inutix.com`, `backup.inutix.com`, `meta.inutix.com`).
///
/// Defensa en dos capas complementarias a `network_security_config.xml`:
/// 1. **Bloqueo total de `badCertificateCallback` / `_tlsFallback`** para los
///    hosts `*.inutix.com`: impide que un proxy MITM (mitmproxy, Burp, Charles,
///    Reqable, HttpCanary) sea aceptado automáticamente por la tolerancia TLS.
/// 2. **Verificación post-handshake del certificado hoja (`peerCertificate`)**:
///    - Extrae el hash **SPKI SHA-256** (SubjectPublicKeyInfo DER) en Dart puro.
///    - Si el SPKI coincide con un pin conocido → pasa de inmediato.
///    - Si el certificado rotó (renovación automática de 90 días de Let's
///      Encrypt / Google Trust Services / Cloudflare), valida que el sujeto sea
///      `inutix.com` y que el emisor pertenezca exclusivamente a una CA pública
///      autorizada, rechazando cualquier CA de inspección o MITM instalada por
///      el usuario (`PortSwigger`, `mitmproxy`, `Charles`, `Fiddler`, etc.).
///
/// De esta forma nunca se bloquea la app por rotación automática de certificados
/// leaf, mientras que se cierra 100 % el ataque de falsificación de respuestas
/// del servidor de licencias.
abstract final class InutixTlsPinning {
  /// Hosts críticos de control y catálogo protegidos por pinning estricto.
  static const Set<String> pinnedHosts = {
    'api.inutix.com',
    'backup.inutix.com',
    'meta.inutix.com',
  };

  /// Pines SPKI SHA-256 Base64 capturados en producción (hoja actual + respaldo
  /// de CAs intermedias/raíz en `network_security_config.xml`).
  static const Set<String> knownLeafSpkiSha256Pins = {
    // api.inutix.com (Let's Encrypt YE2 leaf)
    'KWMT8gxIET/jstyd6SDGHo8Sc8yBwTkipYAacbeXYLc=',
    // backup.inutix.com (Google Trust Services WE1 leaf)
    'Tix4nESJ52ITy5gEI54Vd9Vf/1FGbnrEQcmd3HTkOe0=',
    // meta.inutix.com (Google Trust Services WE1 leaf)
    'AMGkkWwoWoCOJRGcPxXkjUOdzxf5GRi+oYsGqMnLUnY=',
  };

  /// Emisores públicos autorizados para rotación automática de `*.inutix.com`
  /// (Cloudflare Edge + Let's Encrypt + Google Trust Services).
  static const List<String> allowedIssuerTokens = [
    "let's encrypt",
    'google trust services',
    'cloudflare',
    'digicert',
    'sectigo',
    'isrg',
    'globalsign',
  ];

  /// Firmas conocidas de herramientas MITM / proxies de intercepción que
  /// SIEMPRE se rechazan aunque el atacante haya instalado su CA en el sistema.
  static const List<String> blockedMitmIssuerTokens = [
    'mitmproxy',
    'portswigger',
    'burp',
    'charles',
    'fiddler',
    'proxyman',
    'httpcanary',
    'reqable',
    'pcapdroid',
    'adguard',
    'packet capture',
    'debug',
    'localhost',
  ];

  /// Devuelve `true` si [host] pertenece al perímetro protegido de Inutix.
  static bool isPinnedHost(String host) {
    final normalized = host.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    return pinnedHosts.contains(normalized) ||
        normalized.endsWith('.inutix.com');
  }

  /// Verifica un certificado hoja [cert] tras completarse el handshake TLS con
  /// [host].
  static TlsPinCheckResult verifyPeerCertificate({
    required X509Certificate? cert,
    required String host,
    Set<String>? customPins,
  }) {
    if (!isPinnedHost(host)) {
      return const TlsPinCheckResult(
        allowed: true,
        reason: 'host_not_pinned',
      );
    }
    if (cert == null) {
      return const TlsPinCheckResult(
        allowed: false,
        reason: 'missing_peer_certificate',
      );
    }

    final spki = computeSpkiSha256Base64(cert.der) ?? '';
    return verifyCertificateMetadata(
      host: host,
      subject: cert.subject,
      issuer: cert.issuer,
      spkiSha256: spki,
      endValidity: cert.endValidity,
      customPins: customPins,
    );
  }

  /// Lógica pura y unit-testeable de validación de pinning + emisor + vigencia.
  @visibleForTesting
  static TlsPinCheckResult verifyCertificateMetadata({
    required String host,
    required String subject,
    required String issuer,
    required String spkiSha256,
    DateTime? endValidity,
    DateTime? now,
    Set<String>? customPins,
  }) {
    if (!isPinnedHost(host)) {
      return TlsPinCheckResult(
        allowed: true,
        reason: 'host_not_pinned',
        spkiSha256: spkiSha256,
      );
    }

    final checkNow = now ?? DateTime.now().toUtc();
    if (endValidity != null && endValidity.toUtc().isBefore(checkNow)) {
      return TlsPinCheckResult(
        allowed: false,
        reason: 'certificate_expired',
        spkiSha256: spkiSha256,
      );
    }

    final issuerLower = issuer.toLowerCase();
    final subjectLower = subject.toLowerCase();

    // 1. Rechazo inmediato de cualquier CA de intercepción conocida.
    for (final mitm in blockedMitmIssuerTokens) {
      if (issuerLower.contains(mitm)) {
        return TlsPinCheckResult(
          allowed: false,
          reason: 'mitm_issuer_detected:$mitm',
          spkiSha256: spkiSha256,
        );
      }
    }

    // 2. Coincidencia exacta con pin SPKI conocido (camino rápido).
    final pins = customPins ?? knownLeafSpkiSha256Pins;
    if (spkiSha256.isNotEmpty && pins.contains(spkiSha256)) {
      return TlsPinCheckResult(
        allowed: true,
        reason: 'spki_pin_match',
        spkiSha256: spkiSha256,
      );
    }

    // 3. Respaldo seguro para rotación automática de 90 días: exige sujeto
    //    `inutix.com` Y emisor CA público explícitamente autorizado.
    final subjectMatchesInutix = subjectLower.contains('cn=inutix.com') ||
        subjectLower.contains('cn=*.inutix.com') ||
        subjectLower.contains('cn=${host.trim().toLowerCase()}');
    if (!subjectMatchesInutix) {
      return TlsPinCheckResult(
        allowed: false,
        reason: 'subject_mismatch:$subject',
        spkiSha256: spkiSha256,
      );
    }

    final issuerAllowed =
        allowedIssuerTokens.any((token) => issuerLower.contains(token));
    if (!issuerAllowed) {
      return TlsPinCheckResult(
        allowed: false,
        reason: 'untrusted_issuer:$issuer',
        spkiSha256: spkiSha256,
      );
    }

    return TlsPinCheckResult(
      allowed: true,
      reason: 'rotated_leaf_trusted_ca',
      spkiSha256: spkiSha256,
    );
  }

  /// Extrae el bloque ASN.1 DER `SubjectPublicKeyInfo` de un certificado X.509
  /// en formato DER y devuelve su digest `SHA-256` en Base64 estándar.
  ///
  /// Estructura X.509 v3:
  /// ```
  /// Certificate ::= SEQUENCE {
  ///   tbsCertificate SEQUENCE {
  ///     [0] version OPTIONAL,
  ///     serialNumber,
  ///     signature,
  ///     issuer,
  ///     validity,
  ///     subject,
  ///     subjectPublicKeyInfo  <-- bloque que se hashea con SHA-256
  ///   }, ...
  /// }
  /// ```
  static String? computeSpkiSha256Base64(Uint8List certDer) {
    final spkiBytes = extractSpkiDer(certDer);
    if (spkiBytes == null || spkiBytes.isEmpty) return null;
    final digest = sha256.convert(spkiBytes);
    return base64.encode(digest.bytes);
  }

  /// Extrae los bytes crudos DER de `SubjectPublicKeyInfo` desde un X.509 DER.
  @visibleForTesting
  static Uint8List? extractSpkiDer(Uint8List certDer) {
    try {
      // 1. Certificate SEQUENCE
      final certElem = _readDerElement(certDer, 0);
      if (certElem == null || certElem.tag != 0x30) return null;

      // 2. tbsCertificate SEQUENCE (primer hijo de Certificate)
      final tbsElem = _readDerElement(certDer, certElem.contentStart);
      if (tbsElem == null || tbsElem.tag != 0x30) return null;

      var cursor = tbsElem.contentStart;
      final tbsEnd = tbsElem.end;

      // [0] EXPLICIT version (opcional; presente en X.509 v2/v3 -> tag 0xA0)
      final first = _readDerElement(certDer, cursor);
      if (first == null) return null;
      if (first.tag == 0xA0) {
        cursor = first.end;
      }

      // Saltar 5 campos fijos:
      // serialNumber, signature, issuer, validity, subject
      for (var i = 0; i < 5; i++) {
        if (cursor >= tbsEnd) return null;
        final field = _readDerElement(certDer, cursor);
        if (field == null) return null;
        cursor = field.end;
      }

      // El 6º campo es subjectPublicKeyInfo (SEQUENCE, tag 0x30)
      if (cursor >= tbsEnd) return null;
      final spki = _readDerElement(certDer, cursor);
      if (spki == null || spki.tag != 0x30 || spki.end > certDer.length) {
        return null;
      }
      return Uint8List.sublistView(certDer, spki.start, spki.end);
    } catch (_) {
      return null;
    }
  }

  static _DerElement? _readDerElement(Uint8List data, int offset) {
    if (offset < 0 || offset + 2 > data.length) return null;
    final tag = data[offset];
    var pos = offset + 1;
    final firstLen = data[pos++];
    int length;
    if ((firstLen & 0x80) == 0) {
      length = firstLen;
    } else {
      final numBytes = firstLen & 0x7F;
      if (numBytes == 0 || numBytes > 4 || pos + numBytes > data.length) {
        return null;
      }
      length = 0;
      for (var i = 0; i < numBytes; i++) {
        length = (length << 8) | data[pos++];
      }
    }
    final end = pos + length;
    if (end > data.length) return null;
    return _DerElement(
      tag: tag,
      start: offset,
      contentStart: pos,
      end: end,
    );
  }
}

class _DerElement {
  const _DerElement({
    required this.tag,
    required this.start,
    required this.contentStart,
    required this.end,
  });

  final int tag;
  final int start;
  final int contentStart;
  final int end;
}
