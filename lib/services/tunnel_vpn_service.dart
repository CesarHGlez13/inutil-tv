import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'firebase_auth_service.dart';
import 'network_config_service.dart';

/// Tunel VPN REAL a nivel de app (VpnService) sobre `wss://api.inutix.com/v1/tun`.
///
/// A diferencia del tunel por proxy de `InutilVpnTunnel`, este si es una VPN a
/// ojos del sistema (aparece "VPN activada" como Psiphon), pero limitada a la
/// propia app: el `VpnService` del lado Android declara
/// `addAllowedApplication(self)`, asi SOLO el trafico de Inutix TV baja por el
/// tunel y el resto del dispositivo sigue saliendo por la red normal.
///
/// Protocolo (sub-opcodes del relay, v3.3.65), medido end-to-end el 2026-11-30:
///   OPEN `[0x05][mtu:u16]` -> ACK `[0x00][mtu:u16]`, paquetes `[0x06][IP]`,
///   ping/pong RFC 6455 cada 25 s. MTU 1500, latencia via tunel +3.5 ms,
///   ~10 MB/s mono-stream y ~16-19 MB/s con 3 streams concurrentes.
///   El relay acepta UNA sola sesion VPN y tarda ~5 s en liberarla tras una
///   desconexión, por eso el lado Kotlin reintenta con espera gradual.
class TunnelVpnService extends ChangeNotifier {
  TunnelVpnService._() {
    // Override de compilación para baterías E2E contra un relay de prueba:
    // `--dart-define=INUTILTV_TUNNEL_ENDPOINT=host:puerto:tls` (tls = 0/1).
    // Sin el define, la app apunta a producción y nada cambia.
    if (_buildEndpointOverride.isEmpty) return;
    final parts = _buildEndpointOverride.split(':');
    if (parts.length < 2) return;
    _host = parts[0];
    _port = int.tryParse(parts[1]) ?? defaultPort;
    if (parts.length >= 3) _tls = parts[2] == '1';
  }

  static final TunnelVpnService instance = TunnelVpnService._();

  static const MethodChannel _channel =
      MethodChannel('inutil_tv/tunnel_vpn');

  /// Endpoint de produccion (Cloudflare -> nodo huawei-edge).
  static const String defaultHost = 'api.inutix.com';
  static const int defaultPort = 443;
  static const bool defaultTls = true;

  /// Override de compilación (`INUTILTV_TUNNEL_ENDPOINT`), vacío en producción.
  static const String _buildEndpointOverride =
      String.fromEnvironment('INUTILTV_TUNNEL_ENDPOINT');

  /// MTU fijado con mediciones reales; es el que usan VpnService y Psiphon.
  static const int defaultMtu = 1500;

  /// IPs del tunel: el nodo se queda `peerIp` y a la app se le asigna `localIp`.
  static const String defaultLocalIp = '10.99.0.2';
  static const String defaultPeerIp = '10.99.0.1';

  String _host = defaultHost;
  int _port = defaultPort;
  bool _tls = defaultTls;
  int _mtu = defaultMtu;

  bool _enabled = false;
  bool _consentGranted = false;
  bool _connected = false;
  bool _tlsTolerantUsed = false;
  String _transportMode = '';
  String _lastError = '';
  int _upPackets = 0;
  int _downPackets = 0;

  Future<String?> Function({bool forceRefresh})? _tokenProviderForTest;
  Future<List<String>> Function(String host)? _ipResolverForTest;

  /// Permite apuntarle a otro relay (p. ej. pruebas contra el nodo en LAN).
  @visibleForTesting
  void configureEndpointForTest({
    String? host,
    int? port,
    bool? tls,
    int? mtu,
    Future<String?> Function({bool forceRefresh})? tokenProvider,
    Future<List<String>> Function(String host)? ipResolver,
  }) {
    if (host != null) _host = host;
    if (port != null) _port = port;
    if (tls != null) _tls = tls;
    if (mtu != null) _mtu = mtu;
    if (tokenProvider != null) _tokenProviderForTest = tokenProvider;
    if (ipResolver != null) _ipResolverForTest = ipResolver;
  }

  @visibleForTesting
  void resetForTest() {
    _host = defaultHost;
    _port = defaultPort;
    _tls = defaultTls;
    _mtu = defaultMtu;
    _enabled = false;
    _consentGranted = false;
    _connected = false;
    _tlsTolerantUsed = false;
    _transportMode = '';
    _lastError = '';
    _upPackets = 0;
    _downPackets = 0;
    _tokenProviderForTest = null;
    _ipResolverForTest = null;
  }

  bool get enabled => _enabled;
  bool get connected => _connected;
  bool get tlsTolerantUsed => _tlsTolerantUsed;
  String get transportMode => _transportMode;
  bool get needsConsent => !_consentGranted;
  String get lastError => _lastError;
  int get upPackets => _upPackets;
  int get downPackets => _downPackets;

  /// `true` si el sistema ya dio consentimiento (no hay diálogo pendiente).
  Future<bool> prepare() async {
    try {
      final ok = await _channel.invokeMethod<bool>('prepare');
      _consentGranted = ok ?? false;
      return _consentGranted;
    } on PlatformException catch (e) {
      _lastError = 'prepare: ${e.message}';
      return false;
    }
  }

  /// Levanta el diálogo de consentimiento del sistema (una sola vez por app).
  /// El plugin espera el resultado real del diálogo cuando hay actividad
  /// (`startActivityForResult` en `MainActivity`, sin `FLAG_ACTIVITY_NEW_TASK`),
  /// así que `true` ya es consentimiento confirmado. `false` = se levantó desde
  /// el contexto sin actividad y no hay forma de recibir el resultado: ahí sí
  /// hace falta el sondeo.
  Future<bool> requestConsent() async {
    bool? confirmed;
    try {
      confirmed = await _channel.invokeMethod<bool>('requestConsent');
    } on PlatformException catch (e) {
      _lastError = 'consent: ${e.message}';
      return false;
    }
    if (confirmed == true) {
      _consentGranted = true;
      return true;
    }
    // El resultado del dialogo no llega por callback; se comprueba `prepare`.
    // Ventana ampliada 2026-11-30: 60 s cubren el tiempo real de leer y
    // responder el diálogo en dispositivos más lentos.
    for (var i = 0; i < 120; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (await prepare()) return true;
    }
    return false;
  }

  /// Detecta IPs de sumidero (DNS corporativo envenenado) para dominios públicos.
  @visibleForTesting
  static bool isSinkholeIp(String ip, String host) {
    final h = host.trim().toLowerCase();
    if (h == 'localhost' || h == '127.0.0.1' || h == '::1') return false;
    final clean = ip.trim().toLowerCase();
    return clean == '0.0.0.0' ||
        clean == '::' ||
        clean == '::1' ||
        clean.startsWith('127.');
  }

  @visibleForTesting
  static String extractProxyHost(String rawProxy) {
    var v = rawProxy.trim();
    if (v.isEmpty) return '';
    v = v.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    v = v.replaceAll(RegExp(r'/+$'), '');
    final at = v.lastIndexOf('@');
    if (at >= 0 && at < v.length - 1) {
      v = v.substring(at + 1);
    }
    final colon = v.lastIndexOf(':');
    if (colon > 0) {
      v = v.substring(0, colon);
    }
    return v.trim();
  }

  static bool _isIpLiteral(String host) {
    final ip = InternetAddress.tryParse(host.trim());
    return ip != null;
  }

  static bool _isJwtNearExpiry(String jwt) {
    try {
      final parts = jwt.split('.');
      if (parts.length != 3) return false;
      final normalized = base64Url.normalize(parts[1]);
      final payload = jsonDecode(utf8.decode(base64Url.decode(normalized)))
          as Map<String, dynamic>;
      final exp = (payload['exp'] as num?)?.toInt() ?? 0;
      if (exp <= 0) return false;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return exp <= now + 120;
    } catch (_) {
      return false;
    }
  }

  Future<String> _resolveToken({required bool forceRefresh}) async {
    final testProvider = _tokenProviderForTest;
    if (testProvider != null) {
      return (await testProvider(forceRefresh: forceRefresh)) ?? '';
    }
    final auth = InutilAuthService.instance;
    final current = auth.currentUser?.idToken ?? '';
    if (!forceRefresh && current.isNotEmpty && !_isJwtNearExpiry(current)) {
      return current;
    }
    try {
      await auth.ensureFreshIdToken(force: forceRefresh);
    } catch (_) {}
    return auth.currentUser?.idToken ?? current;
  }

  Future<List<String>> _resolveTargetIps(String targetHost) async {
    final clean = targetHost.trim();
    if (clean.isEmpty) return <String>[];
    if (_isIpLiteral(clean)) return <String>[clean];

    final custom = _ipResolverForTest;
    if (custom != null) {
      final list = await custom(clean);
      return list.where((ip) => !isSinkholeIp(ip, clean)).take(4).toList();
    }

    final ips = <String>[];
    // 1. DoH primero (esquiva DNS corporativo envenenado cuando está activo).
    try {
      final dohIp = await NetworkConfigService.instance.resolve(clean);
      if (dohIp != null &&
          dohIp.isNotEmpty &&
          !isSinkholeIp(dohIp, clean) &&
          !ips.contains(dohIp)) {
        ips.add(dohIp);
      }
    } catch (_) {}

    // 2. DNS del sistema como respaldo y para recolectar IPs adicionales (IPv4 primero).
    try {
      final lookup = await InternetAddress.lookup(clean)
          .timeout(const Duration(seconds: 4));
      lookup.sort(
        (a, b) => (a.type == InternetAddressType.IPv4 ? 0 : 1) -
            (b.type == InternetAddressType.IPv4 ? 0 : 1),
      );
      for (final addr in lookup) {
        final ip = addr.address;
        if (!isSinkholeIp(ip, clean) && !ips.contains(ip)) {
          ips.add(ip);
          if (ips.length >= 4) break;
        }
      }
    } catch (_) {}

    return ips;
  }

  /// Arranca el servicio (asume consentimiento ya otorgado).
  Future<bool> enable() async {
    if (!_consentGranted && !await prepare()) {
      _lastError = 'hace falta consentimiento de VPN';
      return false;
    }
    final token = await _resolveToken(forceRefresh: false);
    if (token.isEmpty) {
      _lastError = 'sin sesión de cuenta';
      return false;
    }
    final net = NetworkConfigService.instance;
    await net.refreshSystemProxy();
    final proxyHostPort = net.externalProxyHostPort;
    final tlsTolerant = net.tlsFallbackEnabled;

    // Resolver IPs ANTES de levantar el tun (el DNS dentro del tun se cuelga
    // para el socket de control y en Kotlin `InetAddress.getByName` en el hilo
    // principal lanza `NetworkOnMainThreadException`). Si hay proxy corporativo,
    // resolvemos el proxy (y él resuelve `_host` al hacer CONNECT).
    var endpointIps = <String>[];
    var proxyIps = <String>[];
    if (proxyHostPort.isNotEmpty) {
      final pHost = extractProxyHost(proxyHostPort);
      proxyIps = await _resolveTargetIps(pHost);
    } else {
      endpointIps = await _resolveTargetIps(_host);
    }

    try {
      await _channel.invokeMethod<bool>('start', <String, dynamic>{
        'host': _host,
        'port': _port,
        'tls': _tls,
        'token': token,
        'mtu': _mtu,
        'localIp': defaultLocalIp,
        'peerIp': defaultPeerIp,
        'endpointIps': endpointIps,
        'tlsTolerant': tlsTolerant,
        'proxyHostPort': proxyHostPort,
        'proxyIps': proxyIps,
      });
      _enabled = true;
      _lastError = '';
      notifyListeners();
      return true;
    } on PlatformException catch (e) {
      _lastError = 'start: ${e.message}';
      _enabled = false;
      notifyListeners();
      return false;
    }
  }

  Future<void> disable() async {
    _enabled = false;
    _connected = false;
    _tlsTolerantUsed = false;
    _transportMode = '';
    try {
      await _channel.invokeMethod<bool>('stop');
    } on PlatformException catch (e) {
      _lastError = 'stop: ${e.message}';
    }
    notifyListeners();
  }

  /// Abre la pagina de ajustes del sistema para esta app. En Android 13+ las
  /// apps instaladas fuera de Play quedan en "ajustes restringidos" y ahi el
  /// dialogo de consentimiento del VPN nunca aparece; se abre la pagina para que
  /// el usuario active "Permitir ajustes restringidos" y vuelva a intentar.
  Future<void> openAppSettings() async {
    try {
      await _channel.invokeMethod<bool>('openAppSettings');
    } on PlatformException catch (e) {
      _lastError = 'settings: ${e.message}';
    }
  }

  /// Snapshot de estado (contadores del lado Kotlin).
  Future<Map<String, dynamic>> status() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('status');
      if (raw != null) {
        _connected = raw['connected'] == true;
        _tlsTolerantUsed = raw['tlsTolerantUsed'] == true;
        _transportMode = raw['transportMode'] as String? ?? '';
        _upPackets = (raw['upPackets'] as num?)?.toInt() ?? _upPackets;
        _downPackets = (raw['downPackets'] as num?)?.toInt() ?? _downPackets;
        _lastError = raw['lastError'] as String? ?? '';
      }
      return raw ?? <String, dynamic>{};
    } on PlatformException catch (e) {
      _lastError = 'status: ${e.message}';
      return <String, dynamic>{};
    }
  }

  /// Handler del canal para eventos (`onEvent`) y refrescos pedidos por Kotlin
  /// (`requestFreshToken` tras 401 y `refreshNetworkConfig` tras cambio de red).
  static Future<void> installEventHandler() async {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onEvent':
          final args = Map<String, dynamic>.from(call.arguments as Map);
          instance._applyEvent(args);
          return null;
        case 'requestFreshToken':
          return instance._resolveToken(forceRefresh: true);
        case 'refreshNetworkConfig':
          return instance._buildRefreshedNetworkConfig();
        default:
          return null;
      }
    });
  }

  Future<Map<String, dynamic>> _buildRefreshedNetworkConfig() async {
    final net = NetworkConfigService.instance;
    await net.refreshSystemProxy();
    final proxyHostPort = net.externalProxyHostPort;
    final token = await _resolveToken(forceRefresh: false);
    final proxyIps = proxyHostPort.isNotEmpty
        ? await _resolveTargetIps(extractProxyHost(proxyHostPort))
        : <String>[];
    final endpointIps = proxyHostPort.isEmpty
        ? await _resolveTargetIps(_host)
        : <String>[];
    return <String, dynamic>{
      'proxyHostPort': proxyHostPort,
      'tlsTolerant': net.tlsFallbackEnabled,
      'token': token,
      'proxyIps': proxyIps,
      'endpointIps': endpointIps,
    };
  }

  void _applyEvent(Map<String, dynamic> args) {
    final connected = args['connected'] == true;
    final tlsTolerantUsed = args['tlsTolerantUsed'] == true;
    final transportMode = args['transportMode'] as String? ?? '';
    final lastError = args['lastError'] as String? ?? '';
    final up = (args['upPackets'] as num?)?.toInt() ?? _upPackets;
    final down = (args['downPackets'] as num?)?.toInt() ?? _downPackets;
    if (connected == _connected &&
        tlsTolerantUsed == _tlsTolerantUsed &&
        transportMode == _transportMode &&
        lastError == _lastError &&
        up == _upPackets &&
        down == _downPackets) {
      return;
    }
    _connected = connected;
    _tlsTolerantUsed = tlsTolerantUsed;
    _transportMode = transportMode;
    _lastError = lastError;
    _upPackets = up;
    _downPackets = down;
    notifyListeners();
  }
}
