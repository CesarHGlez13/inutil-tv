import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'network_config_service.dart';

/// Pool HTTP keep-alive acotado y reutilizable para scrapers, metadatos,
/// validadores y sincronizadores de Inutix TV.
///
/// Garantiza:
/// - `maxConnectionsPerHost = 2` (nunca dispara ráfagas TCP/TLS en datos móviles).
/// - `connectionTimeout` corto (`4–5 s`) e `idleTimeout = 15 s`.
/// - `resetHttpClient()` registrado automáticamente en `NetworkConfigService`
///   para purgar sockets zombis de inmediato al alternar Wi-Fi ↔ Datos móviles.
class SharedHttpPool {
  SharedHttpPool._({
    required this.name,
    required this.connectionTimeout,
    this.idleTimeout = const Duration(seconds: 15),
    this.maxConnectionsPerHost = 2,
    this.tolerateBadCertificates = false,
  }) {
    NetworkConfigService.instance.registerHttpClientResetter(
      'pool_$name',
      resetHttpClient,
    );
  }

  /// Pool compartido para scrapers VOD/Anime (`Pelisflix`, `CuevanaPoseidon`,
  /// `JKAnime`, `Serieskao`, `TioAnime`, `LiveTvSync`).
  static final SharedHttpPool scrapers = SharedHttpPool._(
    name: 'scrapers',
    connectionTimeout: const Duration(seconds: 5),
    idleTimeout: const Duration(seconds: 15),
    maxConnectionsPerHost: 2,
    tolerateBadCertificates: true,
  );

  /// Pool compartido para servicios de metadatos/catálogo/auth/actualizaciones
  /// (`FirebaseAuth`, `RemoteCatalog`, `Epg`, `TitleLogo`, `Trailer`,
  /// `ExternalSubtitle`, `InutilPromoPopup`, `InutilUpdate`).
  static final SharedHttpPool metadata = SharedHttpPool._(
    name: 'metadata',
    connectionTimeout: const Duration(seconds: 5),
    idleTimeout: const Duration(seconds: 15),
    maxConnectionsPerHost: 2,
  );

  /// Pool compartido para validación de flujos (`StreamValidator`).
  static final SharedHttpPool validation = SharedHttpPool._(
    name: 'validation',
    connectionTimeout: const Duration(seconds: 5),
    idleTimeout: const Duration(seconds: 15),
    maxConnectionsPerHost: 2,
    tolerateBadCertificates: true,
  );

  final String name;
  final Duration connectionTimeout;
  final Duration idleTimeout;
  final int maxConnectionsPerHost;
  final bool tolerateBadCertificates;

  HttpClient? _ioClient;
  IOClient? _httpClient;

  /// Cliente `dart:io` keep-alive acotado.
  HttpClient get ioClient {
    final existing = _ioClient;
    if (existing != null) return existing;
    final c = HttpClient()
      ..connectionTimeout = connectionTimeout
      ..idleTimeout = idleTimeout
      ..maxConnectionsPerHost = maxConnectionsPerHost;
    if (tolerateBadCertificates) {
      c.badCertificateCallback = (_, __, ___) => true;
    }
    NetworkConfigService.instance.apply(
      c,
      tolerateBadCertificates: tolerateBadCertificates,
      connectTimeout: connectionTimeout,
    );
    _ioClient = c;
    return c;
  }

  /// Cliente `package:http` respaldado por [ioClient] keep-alive.
  http.Client get client {
    final existing = _httpClient;
    if (existing != null) return existing;
    final created = IOClient(ioClient);
    _httpClient = created;
    return created;
  }

  /// Cierra sockets keep-alive obsoletos (handoff Wi-Fi ↔ Datos móviles o cambio
  /// de configuración de red). La siguiente petición crea un pool limpio.
  void resetHttpClient() {
    final staleHttp = _httpClient;
    final staleIo = _ioClient;
    _httpClient = null;
    _ioClient = null;
    try {
      staleHttp?.close();
    } catch (_) {}
    try {
      staleIo?.close(force: true);
    } catch (_) {}
  }

  /// Reinicia todos los pools compartidos.
  static void resetAll() {
    scrapers.resetHttpClient();
    metadata.resetHttpClient();
    validation.resetHttpClient();
  }
}
