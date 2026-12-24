import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'arcade_catalog_service.dart';
import 'arcade_daily_usage_service.dart';
import 'firebase_auth_service.dart';
import 'network_config_service.dart';

class _DirectWsHttpOverrides extends HttpOverrides {
  _DirectWsHttpOverrides();
}

/// Crea un `HttpClient` nativo de `dart:io` libre del `connectionFactory`
/// global de `NetworkConfigService` (que interfiere con el upgrade RFC 6455 /
/// `detachSocket` de `WebSocket.connect` en Android).
HttpClient _createDirectWsHttpClient({
  bool isLan = false,
  Duration timeout = const Duration(seconds: 8),
}) {
  final client = HttpOverrides.runWithHttpOverrides(
    () => HttpClient(),
    _DirectWsHttpOverrides(),
  )..connectionTimeout = timeout;
  try {
    final net = NetworkConfigService.instance;
    final extProxy = isLan ? '' : net.externalProxyHostPort;
    client.findProxy = (uri) {
      if (extProxy.isNotEmpty) return 'PROXY $extProxy';
      return 'DIRECT';
    };
    client.badCertificateCallback = (cert, host, port) {
      return isLan || net.tlsFallbackEnabled;
    };
  } catch (_) {
    client.findProxy = (_) => 'DIRECT';
  }
  return client;
}

Future<WebSocket> _connectDirectWebSocket(
  Uri uri, {
  required Map<String, dynamic> headers,
  bool isLan = false,
  Duration timeout = const Duration(seconds: 8),
}) async {
  final client = _createDirectWsHttpClient(isLan: isLan, timeout: timeout);
  try {
    final ws = await WebSocket.connect(
      uri.toString(),
      headers: headers,
      customClient: client,
    ).timeout(timeout);
    ws.pingInterval = const Duration(seconds: 6);
    return ws;
  } catch (_) {
    client.close(force: true);
    rethrow;
  }
}

/// Prefijo binario (1 byte `'R'` + 1 byte `slot` + paquete GGPO crudo) para
/// transporte sin JSON ni Base64 en LAN y Relay actualizado.
const int kArcadeBinaryRbMagic = 0x52;

Uint8List _encodeBinaryRbFrame(int slot, Uint8List packet) {
  final out = Uint8List(packet.length + 2);
  out[0] = kArcadeBinaryRbMagic;
  out[1] = slot & 0xFF;
  out.setRange(2, out.length, packet);
  return out;
}

String _humanizeOnlineWsError(Object e, {required String fallback}) {
  final s = e.toString();
  if (e is TimeoutException) {
    return 'El servidor en línea tardó demasiado en responder';
  }
  if (s.contains('401')) {
    return 'Sesión expirada: cierra y vuelve a iniciar sesión para jugar en línea';
  }
  if (s.contains('403')) {
    return 'Licencia no activa para crear/unirse a salas en línea';
  }
  if (s.contains('404')) {
    return 'Sala no encontrada o cerrada (revisa el código de 6 letras)';
  }
  if (s.contains('503')) {
    return 'Sala llena o servidor temporalmente saturado';
  }
  return fallback;
}

/// Puerto UDP estándar de descubrimiento LAN para salas Inutix Arcade.
const int kArcadeDiscoveryUdpPort = 41236;

/// Endpoint oficial WebSocket TLS 1.3 para Multijugador En Línea en `huawei-edge`.
const String kArcadeOnlineWsUrl = 'wss://api.inutix.com/v1/arcade/ws';

/// Modo de transporte de una sala multijugador Arcade.
enum ArcadeMultiplayerMode { lan, online }

/// Perfil de calidad/ancho de banda de transmisión en vivo.
enum ArcadeStreamQuality {
  low('low', 'Ahorro de datos', 'Ideal en datos móviles'),
  auto('auto', 'Automático', 'Se adapta a tu conexión'),
  high('high', 'Alta calidad', 'Ideal en Wi-Fi rápido');

  final String id;
  final String label;
  final String detail;
  const ArcadeStreamQuality(this.id, this.label, this.detail);
}

/// Estado real del transporte de red entre invitado y anfitrión.
enum ArcadeNetTransport {
  connecting('Conectando…'),
  ggpoRollback('En línea'),
  webrtcP2P('En línea'),
  relay('En línea'),
  lan('Wi-Fi');

  final String label;
  const ArcadeNetTransport(this.label);
}

/// Mensaje rápido de chat / emote dentro de la sala multijugador.
@immutable
class ArcadeChatMessage {
  final int slot;
  final String from;
  final String text;
  final DateTime timestamp;

  const ArcadeChatMessage({
    required this.slot,
    required this.from,
    required this.text,
    required this.timestamp,
  });
}

/// Sala multijugador activa descubierta en la red Wi-Fi local (o por QR/IP).
@immutable
class ArcadeLanRoom {
  final String host;
  final int port;
  final String code;
  final String gameTitle;
  final String consoleId;
  final String consoleName;
  final String hostName;
  final int playersCount;
  final int maxPlayers;
  final DateTime lastSeen;

  const ArcadeLanRoom({
    required this.host,
    required this.port,
    required this.code,
    required this.gameTitle,
    required this.consoleId,
    required this.consoleName,
    required this.hostName,
    required this.playersCount,
    this.maxPlayers = 4,
    required this.lastSeen,
  });

  String get key => '$host:$port';
  bool get isFull => playersCount >= maxPlayers;

  /// Payload compacto para generar un código QR escaneable o compartir en texto.
  String toQrPayload({bool isOnline = false}) {
    if (isOnline) {
      return Uri(
        scheme: 'inutix-arcade-online',
        host: code.toUpperCase(),
        queryParameters: {
          'console': consoleId,
          'game': gameTitle,
          'host': hostName,
        },
      ).toString();
    }
    return Uri(
      scheme: 'inutix-arcade',
      host: host,
      port: port,
      queryParameters: {
        'code': code,
        'console': consoleId,
        'game': gameTitle,
        'host': hostName,
      },
    ).toString();
  }

  static ArcadeLanRoom? tryParseQrPayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      final uri = Uri.parse(trimmed);
      if (uri.scheme == 'inutix-arcade-online' && uri.host.isNotEmpty) {
        final cid = uri.queryParameters['console'] ?? 'snes';
        final console = ArcadeCatalogService.consoleById(cid);
        return ArcadeLanRoom(
          host: 'online',
          port: 443,
          code: uri.host.toUpperCase(),
          gameTitle: uri.queryParameters['game'] ?? 'Partida Online',
          consoleId: console.id,
          consoleName: console.shortName,
          hostName: uri.queryParameters['host'] ?? 'Anfitrión',
          playersCount: 1,
          lastSeen: DateTime.now(),
        );
      }
      if (uri.scheme == 'inutix-arcade' && uri.host.isNotEmpty && uri.port > 0) {
        final cid = uri.queryParameters['console'] ?? 'snes';
        final console = ArcadeCatalogService.consoleById(cid);
        return ArcadeLanRoom(
          host: uri.host,
          port: uri.port,
          code: uri.queryParameters['code'] ?? '',
          gameTitle: uri.queryParameters['game'] ?? 'Partida Arcade',
          consoleId: console.id,
          consoleName: console.shortName,
          hostName: uri.queryParameters['host'] ?? 'Anfitrión',
          playersCount: 1,
          lastSeen: DateTime.now(),
        );
      }
    } catch (_) {}
    return null;
  }

  static ArcadeLanRoom? fromDiscoveryJson(
    Map<String, dynamic> map, {
    required String sourceHost,
  }) {
    final port = (map['port'] as num?)?.toInt() ?? 0;
    final code = (map['code'] ?? '').toString().trim();
    if (port <= 0 || code.isEmpty) return null;
    final host = (map['host'] ?? '').toString().trim();
    final resolvedHost = host.isNotEmpty ? host : sourceHost;
    if (resolvedHost.isEmpty) return null;
    final consoleId = (map['consoleId'] ?? 'snes').toString();
    return ArcadeLanRoom(
      host: resolvedHost,
      port: port,
      code: code,
      gameTitle: (map['gameTitle'] ?? 'Partida Arcade').toString(),
      consoleId: consoleId,
      consoleName: (map['consoleName'] ??
              ArcadeCatalogService.consoleById(consoleId).shortName)
          .toString(),
      hostName: (map['hostName'] ?? 'Anfitrión').toString(),
      playersCount: (map['players'] as num?)?.toInt() ?? 1,
      maxPlayers: (map['maxPlayers'] as num?)?.toInt() ?? 4,
      lastSeen: DateTime.now(),
    );
  }
}

/// Jugador o espectador conectado a la sala (`slot`: 1=J2, 2=J3, 3=J4, >=100=Espectador).
@immutable
class ArcadeConnectedPlayer {
  final int slot;
  final String name;
  final bool mirrorEnabled;
  final bool isSpectator;
  final bool webrtcActive;
  final int latencyMs;
  final DateTime connectedAt;

  const ArcadeConnectedPlayer({
    required this.slot,
    required this.name,
    this.mirrorEnabled = false,
    this.isSpectator = false,
    this.webrtcActive = false,
    this.latencyMs = 0,
    required this.connectedAt,
  });

  int get playerNumber => slot + 1;

  String get roleLabel => isSpectator ? 'ESP' : 'J$playerNumber';

  ArcadeConnectedPlayer copyWith({
    int? slot,
    String? name,
    bool? mirrorEnabled,
    bool? isSpectator,
    bool? webrtcActive,
    int? latencyMs,
  }) =>
      ArcadeConnectedPlayer(
        slot: slot ?? this.slot,
        name: name ?? this.name,
        mirrorEnabled: mirrorEnabled ?? this.mirrorEnabled,
        isSpectator: isSpectator ?? this.isSpectator,
        webrtcActive: webrtcActive ?? this.webrtcActive,
        latencyMs: latencyMs ?? this.latencyMs,
        connectedAt: connectedAt,
      );
}

class _GuestConn {
  int slot;
  final String name;
  final WebSocket socket;
  bool mirrorEnabled = false;
  bool isSpectator = false;
  bool webrtcActive = false;
  int latencyMs = 0;
  final DateTime connectedAt;

  _GuestConn({
    required this.slot,
    required this.name,
    required this.socket,
  }) : connectedAt = DateTime.now();

  ArcadeConnectedPlayer toModel() => ArcadeConnectedPlayer(
        slot: slot,
        name: name,
        mirrorEnabled: mirrorEnabled,
        isSpectator: isSpectator,
        webrtcActive: webrtcActive,
        latencyMs: latencyMs,
        connectedAt: connectedAt,
      );
}

/// Anfitrión Multijugador LAN (Jugador 1) para Inutix Arcade:
/// - Expone servidor WebSocket en la red Wi-Fi local (`0.0.0.0:<port>/ws`) para
///   hasta 3 jugadores adicionales (J2, J3, J4 -> 4 jugadores totales).
/// - Anuncia la sala por UDP broadcast (`41236`) para unión automática en 1 toque.
/// - Reenvía entradas con <8 ms de latencia directo a `simulateInput(slot, idx, val)`.
/// - Transmite espejo ligero de pantalla solo a invitados que activen «Ver pantalla».
class ArcadeMultiplayerHost extends ChangeNotifier {
  static const int maxPlayers = 4;

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  Timer? _beaconTimer;
  WebSocket? _onlineSocket;
  Timer? _onlinePingTimer;
  Timer? _onlineWatchdogTimer;
  Timer? _onlineReconnectTimer;
  DateTime _lastOnlineRxAt = DateTime.now();
  int _onlineConnGen = 0;
  bool _reconnecting = false;
  bool _manualStop = false;
  int _reconnectAttempt = 0;
  String? _onlineWsBaseUrlOverride;
  String? _onlineAuthTokenOverride;
  bool _handoffRegistered = false;

  ArcadeMultiplayerMode _mode = ArcadeMultiplayerMode.lan;
  String _hostIp = '127.0.0.1';
  int _port = 0;
  String _code = '';
  String _hostName = 'Anfitrión';
  String? _lastError;
  ArcadeGame? _game;
  ArcadeConsole? _console;

  void Function(int slot, List<List<int>> batch)? _onInput;
  void Function(int slot)? _onPlayerDisconnected;
  void Function(bool anyMirrorActive)? _onMirrorNeedChanged;
  void Function(int slot, Map<String, dynamic> signal)? _onRtcSignal;
  void Function(int slot, bool mirrorEnabled)? _onPeerMirrorChanged;
  void Function(int seq)? _onMirrorAck;
  void Function(ArcadeChatMessage msg)? _onChatMessage;
  void Function(int slot, Uint8List packet)? _onRollbackPacket;
  void Function(int slot, int udpPort)? _onRollbackReady;
  void Function(int slot)? _onResyncRequested;
  VoidCallback? _onReconnected;
  String _netplayMode = 'stream';

  final Map<int, _GuestConn> _guests = {};
  final Map<int, ArcadeConnectedPlayer> _onlinePlayers = {};
  final List<ArcadeChatMessage> _chatLog = [];
  bool _running = false;
  bool _disposed = false;
  bool _lastMirrorNeeded = false;
  ArcadeStreamQuality _streamQuality = ArcadeStreamQuality.auto;
  bool _streamAudioEnabled = true;
  Set<String> _serverFeatures = const {};
  String _udpRelayHost = '';
  int _udpRelayPort = 0;
  int _udpToken = 0;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  bool get isRunning => _running;
  bool get isReconnecting => _reconnecting;
  int get reconnectAttempt => _reconnectAttempt;
  ArcadeMultiplayerMode get mode => _mode;
  bool get isOnline => _mode == ArcadeMultiplayerMode.online;
  bool get supportsBinaryRollback =>
      !isOnline || _serverFeatures.contains('binary_rb');
  String get hostIp => _hostIp;
  int get port => _port;
  String get code => _code;
  String? get lastError => _lastError;
  ArcadeStreamQuality get streamQuality => _streamQuality;
  bool get streamAudioEnabled => _streamAudioEnabled;
  Set<String> get serverFeatures => _serverFeatures;
  String get udpRelayHost => _udpRelayHost;
  int get udpRelayPort => _udpRelayPort;
  int get udpToken => _udpToken;
  bool get hasUdpRelay =>
      _udpRelayHost.isNotEmpty && _udpRelayPort > 0 && _udpToken != 0;
  bool get supportsWebRtcSignaling =>
      !isOnline || _serverFeatures.contains('webrtc');
  List<ArcadeChatMessage> get chatLog => List.unmodifiable(_chatLog);
  String get addressLabel => isOnline ? 'En línea (api.inutix.com)' : '$_hostIp:$_port';
  int get totalPlayers {
    final activeGuests = isOnline
        ? _onlinePlayers.values.where((p) => !p.isSpectator).length
        : _guests.values.where((g) => !g.isSpectator).length;
    return 1 + activeGuests;
  }

  /// Conteo de jugadores que requiere GGPO para cubrir tanto `totalPlayers` como
  /// el índice de slot activo más alto (ej. si J3 ocupa slot=2 -> mínimo 3).
  int get requiredRollbackPlayerCount {
    var highestSlot = 1;
    if (isOnline) {
      for (final p in _onlinePlayers.values) {
        if (!p.isSpectator && p.slot >= 1 && p.slot < 4 && p.slot > highestSlot) {
          highestSlot = p.slot;
        }
      }
    } else {
      for (final g in _guests.values) {
        if (!g.isSpectator && g.slot >= 1 && g.slot < 4 && g.slot > highestSlot) {
          highestSlot = g.slot;
        }
      }
    }
    final byTotal = totalPlayers;
    final needed = (highestSlot + 1) > byTotal ? (highestSlot + 1) : byTotal;
    return needed.clamp(2, 4);
  }

  int get spectatorCount => isOnline
      ? _onlinePlayers.values.where((p) => p.isSpectator).length
      : _guests.values.where((g) => g.isSpectator).length;

  /// Verdadero solo si algún invitado necesita espejo Relay (los invitados con
  /// WebRTC P2P activo reciben video/audio por hardware sin usar Relay JPEG/WebP).
  bool get hasMirrorSubscribers => isOnline
      ? _onlinePlayers.values.any((p) => p.mirrorEnabled && !p.webrtcActive)
      : _guests.values.any((g) => g.mirrorEnabled && !g.webrtcActive);

  bool get hasAnyVideoConsumers => isOnline
      ? _onlinePlayers.values.any((p) => p.mirrorEnabled)
      : _guests.values.any((g) => g.mirrorEnabled);

  void configureStream({
    ArcadeStreamQuality? quality,
    bool? audioEnabled,
  }) {
    var changed = false;
    if (quality != null && _streamQuality != quality) {
      _streamQuality = quality;
      changed = true;
    }
    if (audioEnabled != null && _streamAudioEnabled != audioEnabled) {
      _streamAudioEnabled = audioEnabled;
      changed = true;
    }
    if (changed) _safeNotify();
  }

  void setProCallbacks({
    void Function(int slot, Map<String, dynamic> signal)? onRtcSignal,
    void Function(int slot, bool mirrorEnabled)? onPeerMirrorChanged,
    void Function(int seq)? onMirrorAck,
    void Function(ArcadeChatMessage msg)? onChatMessage,
    void Function(int slot, Uint8List packet)? onRollbackPacket,
    void Function(int slot, int udpPort)? onRollbackReady,
    void Function(int slot)? onResyncRequested,
    VoidCallback? onReconnected,
  }) {
    _onRtcSignal = onRtcSignal;
    _onPeerMirrorChanged = onPeerMirrorChanged;
    _onMirrorAck = onMirrorAck;
    _onChatMessage = onChatMessage;
    _onRollbackPacket = onRollbackPacket;
    _onRollbackReady = onRollbackReady;
    _onResyncRequested = onResyncRequested;
    _onReconnected = onReconnected;
  }

  void _ensureHandoffListener() {
    if (_handoffRegistered) return;
    _handoffRegistered = true;
    NetworkConfigService.instance.addTransportHandoffListener(_onNetworkHandoff);
  }

  void _removeHandoffListener() {
    if (!_handoffRegistered) return;
    _handoffRegistered = false;
    NetworkConfigService.instance
        .removeTransportHandoffListener(_onNetworkHandoff);
  }

  void _onNetworkHandoff(NetworkTransport prev, NetworkTransport next) {
    if (_disposed || !_running || _manualStop || !isOnline) return;
    if (next == NetworkTransport.none) {
      if (!_reconnecting) {
        _reconnecting = true;
        _safeNotify();
      }
      return;
    }
    debugPrint('[ArcadeMP] Host handoff ${prev.name} -> ${next.name}; reconectando sala $_code');
    _forceOnlineReconnect(immediate: true);
  }

  /// Verifica inmediatamente la salud del socket al volver de segundo plano.
  void probeConnectionNow() {
    if (_disposed || !_running || !isOnline || _manualStop) return;
    final sock = _onlineSocket;
    if (sock == null || sock.readyState != WebSocket.open) {
      _forceOnlineReconnect(immediate: true);
      return;
    }
    final probeSentAt = DateTime.now();
    try {
      sock.add(jsonEncode({
        't': 'ping',
        'ts': probeSentAt.millisecondsSinceEpoch,
      }));
    } catch (_) {
      _forceOnlineReconnect(immediate: true);
      return;
    }
    Future.delayed(const Duration(milliseconds: 2200), () {
      if (_disposed || !_running || !isOnline || _manualStop) return;
      if (_lastOnlineRxAt.isBefore(probeSentAt)) {
        debugPrint('[ArcadeMP] Host resume probe timeout; reconectando');
        _forceOnlineReconnect(immediate: true);
      }
    });
  }

  String get netplayMode => _netplayMode;
  bool get isRollbackMode => _netplayMode == 'rollback';
  bool get supportsGgpoRollback =>
      !isOnline || _serverFeatures.contains('ggpo_rollback');

  List<ArcadeConnectedPlayer> get connectedPlayers {
    final list = isOnline
        ? _onlinePlayers.values.toList()
        : _guests.values.map((g) => g.toModel()).toList();
    list.sort((a, b) => a.slot.compareTo(b.slot));
    return List.unmodifiable(list);
  }

  ArcadeLanRoom? get roomDescriptor {
    if (!_running || _game == null || _console == null) return null;
    return ArcadeLanRoom(
      host: isOnline ? 'online' : _hostIp,
      port: isOnline ? 443 : _port,
      code: _code,
      gameTitle: _game!.title,
      consoleId: _console!.id,
      consoleName: _console!.shortName,
      hostName: _hostName,
      playersCount: totalPlayers,
      maxPlayers: maxPlayers,
      lastSeen: DateTime.now(),
    );
  }

  static Future<Map<String, dynamic>> _buildOnlineAuthHeaders({
    String? tokenOverride,
    bool forceRefresh = false,
  }) async {
    var token = tokenOverride?.trim() ?? '';
    if (token.isEmpty) {
      try {
        await InutilAuthService.instance.ensureFreshIdToken(
          force: forceRefresh,
        );
        token = InutilAuthService.instance.currentUser?.idToken.trim() ?? '';
      } catch (_) {}
    }
    final headers = <String, dynamic>{
      'User-Agent': 'Inutix-TV/3.3',
    };
    if (token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  static Future<String> resolveLocalLanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      String? fallback;
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (name.contains('tun') ||
            name.contains('tap') ||
            name.contains('rmnet') ||
            name.contains('ccmni') ||
            name.contains('docker') ||
            name.contains('virbr')) {
          continue;
        }
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (addr.isLoopback) continue;
          if (ip.startsWith('192.168.') || ip.startsWith('10.')) {
            return ip;
          }
          fallback ??= ip;
        }
      }
      if (fallback != null) return fallback;
    } catch (_) {}
    return '127.0.0.1';
  }

  static String _generateRoomCode() {
    final rng = Random.secure();
    return (1000 + rng.nextInt(9000)).toString();
  }

  Future<bool> start({
    required ArcadeGame game,
    required ArcadeConsole console,
    required String hostName,
    required void Function(int slot, List<List<int>> batch) onInput,
    required void Function(int slot) onPlayerDisconnected,
    required void Function(bool anyMirrorActive) onMirrorNeedChanged,
    String netplayMode = 'stream',
    bool enableUdpBeacon = true,
    InternetAddress? bindAddress,
  }) async {
    if (_running) return true;
    _mode = ArcadeMultiplayerMode.lan;
    _netplayMode = netplayMode == 'rollback' ? 'rollback' : 'stream';
    _lastError = null;
    _game = game;
    _console = console;
    _hostName = hostName.trim().isEmpty ? 'Jugador 1' : hostName.trim();
    _onInput = onInput;
    _onPlayerDisconnected = onPlayerDisconnected;
    _onMirrorNeedChanged = onMirrorNeedChanged;
    _code = _generateRoomCode();

    try {
      _hostIp = bindAddress == InternetAddress.loopbackIPv4
          ? '127.0.0.1'
          : await resolveLocalLanIp();
      _httpServer = await HttpServer.bind(
        bindAddress ?? InternetAddress.anyIPv4,
        0,
        shared: true,
      );
      _port = _httpServer!.port;
      _httpServer!.listen(_handleHttpRequest);
      _running = true;

      if (enableUdpBeacon) {
        unawaited(_startUdpBeacon());
      }
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('[ArcadeMP] Host start error: $e');
      await stop();
      return false;
    }
  }

  Future<void> _startUdpBeacon() async {
    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _udpSocket!.broadcastEnabled = true;
      _sendBeaconOnce();
      _beaconTimer = Timer.periodic(
        const Duration(milliseconds: 1800),
        (_) => _sendBeaconOnce(),
      );
    } catch (e) {
      debugPrint('[ArcadeMP] UDP beacon unavailable: $e');
    }
  }

  void _sendBeaconOnce() {
    final sock = _udpSocket;
    final room = roomDescriptor;
    if (!_running || sock == null || room == null) return;
    try {
      final payload = utf8.encode(jsonEncode({
        'v': 1,
        'type': 'inutix_arcade_room',
        'host': room.host,
        'port': room.port,
        'code': room.code,
        'gameTitle': room.gameTitle,
        'consoleId': room.consoleId,
        'consoleName': room.consoleName,
        'hostName': room.hostName,
        'players': room.playersCount,
        'maxPlayers': room.maxPlayers,
      }));
      sock.send(
        payload,
        InternetAddress('255.255.255.255'),
        kArcadeDiscoveryUdpPort,
      );
      // También enviamos al broadcast /24 de la subred local (ej. 192.168.100.255)
      final parts = _hostIp.split('.');
      if (parts.length == 4 && _hostIp != '127.0.0.1') {
        final subnetBroadcast = '${parts[0]}.${parts[1]}.${parts[2]}.255';
        sock.send(
          payload,
          InternetAddress(subnetBroadcast),
          kArcadeDiscoveryUdpPort,
        );
      }
    } catch (_) {}
  }

  Future<void> _handleHttpRequest(HttpRequest req) async {
    final res = req.response;
    res.headers.set('Access-Control-Allow-Origin', '*');

    try {
      if (req.uri.path == '/info') {
        final room = roomDescriptor;
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({
          'host': room?.host ?? _hostIp,
          'port': _port,
          'code': _code,
          'gameTitle': _game?.title ?? '',
          'consoleId': _console?.id ?? 'snes',
          'consoleName': _console?.shortName ?? 'SNES',
          'hostName': _hostName,
          'players': totalPlayers,
          'maxPlayers': maxPlayers,
        }));
        await res.close();
        return;
      }

      if (req.uri.path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
        final providedCode = (req.uri.queryParameters['code'] ?? '').trim();
        if (providedCode != _code) {
          res.statusCode = HttpStatus.forbidden;
          res.write('Código de sala incorrecto');
          await res.close();
          return;
        }
        final rawName = (req.uri.queryParameters['name'] ?? '').trim();
        final reqSlot = int.tryParse(req.uri.queryParameters['slot'] ?? '');
        final isReconnect = req.uri.queryParameters['reconnect'] == '1';
        final slot = _allocateSlot(
          preferredSlot: reqSlot,
          playerName: rawName,
          isReconnect: isReconnect,
        );
        if (slot == null) {
          res.statusCode = HttpStatus.serviceUnavailable;
          res.write('Sala llena (máximo 4 jugadores)');
          await res.close();
          return;
        }
        final guestName =
            rawName.isEmpty ? 'Jugador ${slot + 1}' : rawName.substring(0, min(rawName.length, 24));
        final ws = await WebSocketTransformer.upgrade(req);
        ws.pingInterval = const Duration(seconds: 6);
        final prev = _guests[slot];
        final guest = _GuestConn(slot: slot, name: guestName, socket: ws);
        _guests[slot] = guest;
        if (prev != null) {
          unawaited(prev.socket.close().catchError((_) {}));
        }
        notifyListeners();

        ws.add(jsonEncode({
          't': 'welcome',
          'slot': slot,
          'playerNumber': slot + 1,
          'playerCount': requiredRollbackPlayerCount,
          'gameTitle': _game?.title ?? '',
          'gameId': _game?.id ?? '',
          'archiveId': _game?.archiveId ?? '',
          'fileName': _game?.fileName ?? '',
          'netplayMode': _netplayMode,
          'consoleId': _console?.id ?? 'snes',
          'consoleName': _console?.shortName ?? 'SNES',
          'hostName': _hostName,
          'features': const [
            'ggpo_rollback',
            'binary_rb',
            'reconnect',
            'webrtc',
            'latest_frame',
            'chat',
          ],
        }));

        ws.listen(
          (data) => _handleGuestMessage(guest, data),
          onDone: () => _removeGuestIfSame(guest),
          onError: (_) => _removeGuestIfSame(guest),
          cancelOnError: true,
        );
        return;
      }

      res.statusCode = HttpStatus.notFound;
      await res.close();
    } catch (e) {
      debugPrint('[ArcadeMP] HTTP error: $e');
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {}
    }
  }

  int? _allocateSlot({
    int? preferredSlot,
    String playerName = '',
    bool isReconnect = false,
  }) {
    if (preferredSlot != null &&
        preferredSlot >= 1 &&
        preferredSlot < maxPlayers) {
      final existing = _guests[preferredSlot];
      if (existing == null) return preferredSlot;
      if (isReconnect &&
          (playerName.isEmpty ||
              existing.name.toLowerCase() == playerName.toLowerCase())) {
        return preferredSlot;
      }
    }
    for (var s = 1; s < maxPlayers; s++) {
      if (!_guests.containsKey(s)) return s;
    }
    return null;
  }

  void _handleGuestMessage(_GuestConn guest, dynamic raw) {
    if (raw is List<int>) {
      if (raw.length >= 40 && raw[0] == kArcadeBinaryRbMagic && !guest.isSpectator) {
        final pkt = Uint8List.fromList(raw.sublist(2));
        _onRollbackPacket?.call(guest.slot, pkt);
        final fwd = _encodeBinaryRbFrame(guest.slot, pkt);
        for (final other in _guests.values) {
          if (other.slot != guest.slot &&
              !other.isSpectator &&
              other.socket.readyState == WebSocket.open) {
            try {
              other.socket.add(fwd);
            } catch (_) {}
          }
        }
      }
      return;
    }
    if (raw is! String) return;
    try {
      final msg = jsonDecode(raw);
      if (msg is! Map) return;
      final type = msg['t'];
      if (type == 'in') {
        if (guest.isSpectator) return;
        final b = msg['b'];
        if (b is List && b.isNotEmpty) {
          final parsed = <List<int>>[];
          for (final pair in b) {
            if (pair is List && pair.length >= 2) {
              final idx = (pair[0] as num?)?.toInt();
              final val = (pair[1] as num?)?.toInt();
              if (idx != null && val != null && idx >= 0 && idx <= 23) {
                parsed.add([idx, val]);
              }
            }
          }
          if (parsed.isNotEmpty) {
            _onInput?.call(guest.slot, parsed);
          }
        }
      } else if (type == 'mirror') {
        final next = msg['on'] == true;
        if (guest.mirrorEnabled != next) {
          guest.mirrorEnabled = next;
          if (!next) guest.webrtcActive = false;
          _syncMirrorNeed();
          _onPeerMirrorChanged?.call(guest.slot, next);
          _safeNotify();
        }
      } else if (type == 'transport') {
        final isRtc = (msg['mode'] ?? '').toString() == 'webrtc';
        final rtt = (msg['rttMs'] as num?)?.toInt() ?? guest.latencyMs;
        final changed = guest.webrtcActive != isRtc || guest.latencyMs != rtt;
        guest.webrtcActive = isRtc;
        guest.latencyMs = rtt;
        if (changed) {
          _syncMirrorNeed();
          _safeNotify();
        }
      } else if (type == 'fack') {
        final seq = (msg['seq'] as num?)?.toInt() ?? 0;
        if (seq > 0) _onMirrorAck?.call(seq);
      } else if (type == 'rtc_offer' ||
          type == 'rtc_answer' ||
          type == 'rtc_ice') {
        _onRtcSignal?.call(guest.slot, Map<String, dynamic>.from(msg));
      } else if (type == 'chat') {
        final text = (msg['text'] ?? '').toString().trim();
        if (text.isNotEmpty) {
          _broadcastLanChat(guest.slot, guest.name, text);
        }
      } else if (type == 'rb_in') {
        final d = msg['d'];
        if (d is String && d.isNotEmpty) {
          try {
            final pkt = base64Decode(d);
            _onRollbackPacket?.call(guest.slot, pkt);
            // Reenviar también a otros invitados activos (3-4J)
            final fwd = jsonEncode({'t': 'rb_in', 'slot': guest.slot, 'd': d});
            for (final other in _guests.values) {
              if (other.slot != guest.slot &&
                  !other.isSpectator &&
                  other.socket.readyState == WebSocket.open) {
                other.socket.add(fwd);
              }
            }
          } catch (_) {}
        }
      } else if (type == 'rb_ready') {
        final udpPort = (msg['udpPort'] as num?)?.toInt() ?? 0;
        _onRollbackReady?.call(guest.slot, udpPort);
      } else if (type == 'rb_resync_req') {
        _onResyncRequested?.call(guest.slot);
      } else if (type == 'ping') {
        guest.socket.add(jsonEncode({'t': 'pong', 'ts': msg['ts']}));
      }
    } catch (_) {}
  }

  void _syncMirrorNeed() {
    final needed = hasMirrorSubscribers;
    if (needed != _lastMirrorNeeded) {
      _lastMirrorNeeded = needed;
      _onMirrorNeedChanged?.call(needed);
    }
  }

  void _removeGuestIfSame(_GuestConn guest) {
    if (_guests[guest.slot] != guest) return;
    _removeGuest(guest.slot);
  }

  void _removeGuest(int slot) {
    final removed = _guests.remove(slot);
    if (removed == null) return;
    try {
      removed.socket.close();
    } catch (_) {}
    _onPlayerDisconnected?.call(slot);
    _syncMirrorNeed();
    _safeNotify();
  }

  /// Inicia una sala **En Línea (Internet)** sobre `wss://api.inutix.com/v1/arcade/ws`
  /// con código único de 6 caracteres (funciona en 4G/5G y distintos Wi-Fi).
  Future<bool> startOnline({
    required ArcadeGame game,
    required ArcadeConsole console,
    required String hostName,
    required void Function(int slot, List<List<int>> batch) onInput,
    required void Function(int slot) onPlayerDisconnected,
    required void Function(bool anyMirrorActive) onMirrorNeedChanged,
    String netplayMode = 'stream',
    String? wsBaseUrlOverride,
    String? authTokenOverride,
  }) async {
    if (await ArcadeDailyUsageService.instance.trialExpiredLocal()) {
      _lastError = 'arcade_trial_expired';
      return false;
    }
    if (_running) await stop(notify: false);
    _manualStop = false;
    _reconnecting = false;
    _reconnectAttempt = 0;
    _mode = ArcadeMultiplayerMode.online;
    _netplayMode = netplayMode == 'rollback' ? 'rollback' : 'stream';
    _lastError = null;
    _game = game;
    _console = console;
    _hostName = hostName.trim().isEmpty ? 'Jugador 1' : hostName.trim();
    _onInput = onInput;
    _onPlayerDisconnected = onPlayerDisconnected;
    _onMirrorNeedChanged = onMirrorNeedChanged;
    _onlineWsBaseUrlOverride = wsBaseUrlOverride;
    _onlineAuthTokenOverride = authTokenOverride;
    _onlinePlayers.clear();
    _ensureHandoffListener();

    final ok = await _openOnlineHostSocket(resumeCode: null, isReconnect: false);
    if (ok) ArcadeDailyUsageService.instance.noteSessionStart();
    return ok;
  }

  Future<bool> _openOnlineHostSocket({
    required String? resumeCode,
    required bool isReconnect,
  }) async {
    final game = _game;
    final console = _console;
    if (game == null || console == null || _disposed || _manualStop) {
      return false;
    }

    final gen = ++_onlineConnGen;
    _onlinePingTimer?.cancel();
    _onlinePingTimer = null;
    _onlineWatchdogTimer?.cancel();
    _onlineWatchdogTimer = null;
    final prevSock = _onlineSocket;
    _onlineSocket = null;
    if (prevSock != null) {
      unawaited(prevSock.close().catchError((_) {}));
    }

    final base = Uri.parse(_onlineWsBaseUrlOverride ?? kArcadeOnlineWsUrl);
    final qp = <String, String>{
      'role': 'host',
      'console': console.id,
      'consoleName': console.shortName,
      'game': game.title,
      'gameId': game.id,
      'archiveId': game.archiveId,
      'fileName': game.fileName,
      'netplayMode': _netplayMode,
      'name': _hostName,
    };
    if (resumeCode != null && resumeCode.isNotEmpty) {
      qp['resumeCode'] = resumeCode;
    }
    final uri = base.replace(queryParameters: qp);
    final headers =
        await _buildOnlineAuthHeaders(tokenOverride: _onlineAuthTokenOverride);

    final hostedCompleter = Completer<bool>();
    try {
      WebSocket ws;
      try {
        ws = await _connectDirectWebSocket(
          uri,
          headers: headers,
          isLan: false,
          timeout: const Duration(seconds: 7),
        );
      } catch (firstErr) {
        if (_onlineAuthTokenOverride == null &&
            firstErr.toString().contains('401')) {
          final freshHeaders = await _buildOnlineAuthHeaders(forceRefresh: true);
          ws = await _connectDirectWebSocket(
            uri,
            headers: freshHeaders,
            isLan: false,
            timeout: const Duration(seconds: 7),
          );
        } else {
          rethrow;
        }
      }

      if (_disposed || _manualStop || gen != _onlineConnGen) {
        unawaited(ws.close().catchError((_) {}));
        return false;
      }

      _onlineSocket = ws;
      _lastOnlineRxAt = DateTime.now();

      ws.listen(
        (raw) {
          if (gen != _onlineConnGen) return;
          _lastOnlineRxAt = DateTime.now();
          if (raw is List<int>) {
            if (raw.length >= 40 && raw[0] == kArcadeBinaryRbMagic) {
              final slot = raw[1];
              _onRollbackPacket?.call(slot, Uint8List.fromList(raw.sublist(2)));
            }
            return;
          }
          if (raw is! String) return;
          try {
            final msg = jsonDecode(raw);
            if (msg is! Map) return;
            final t = msg['t'];
            if (t == 'hosted') {
              _code = (msg['code'] ?? '').toString().trim().toUpperCase();
              _running = _code.isNotEmpty;
              _reconnecting = false;
              _reconnectAttempt = 0;
              _lastError = null;
              final rawFeat = msg['features'];
              if (rawFeat is List) {
                _serverFeatures =
                    rawFeat.map((e) => e.toString()).toSet();
              } else {
                _serverFeatures = const {};
              }
              _udpRelayHost = (msg['udpRelayHost'] ?? '').toString().trim();
              _udpRelayPort = (msg['udpRelayPort'] as num?)?.toInt() ?? 0;
              _udpToken = (msg['udpToken'] as num?)?.toInt() ?? 0;
              if (!hostedCompleter.isCompleted) {
                hostedCompleter.complete(_running);
              }
              _safeNotify();
            } else if (t == 'join') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              final name = (msg['name'] ?? 'Jugador ${slot + 1}').toString();
              final isSpec = msg['spectator'] == true || slot >= 100;
              _onlinePlayers[slot] = ArcadeConnectedPlayer(
                slot: slot,
                name: name,
                isSpectator: isSpec,
                connectedAt: DateTime.now(),
              );
              _safeNotify();
            } else if (t == 'in') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              final b = msg['b'];
              if (b is List && b.isNotEmpty) {
                final parsed = <List<int>>[];
                for (final pair in b) {
                  if (pair is List && pair.length >= 2) {
                    final idx = (pair[0] as num?)?.toInt();
                    final val = (pair[1] as num?)?.toInt();
                    if (idx != null && val != null && idx >= 0 && idx <= 23) {
                      parsed.add([idx, val]);
                    }
                  }
                }
                if (parsed.isNotEmpty) {
                  _onInput?.call(slot, parsed);
                }
              }
            } else if (t == 'mirror') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              final on = msg['on'] == true;
              final cur = _onlinePlayers[slot];
              if (cur != null) {
                _onlinePlayers[slot] = cur.copyWith(
                  mirrorEnabled: on,
                  webrtcActive: on ? cur.webrtcActive : false,
                );
              }
              _syncMirrorNeed();
              _onPeerMirrorChanged?.call(slot, on);
              _safeNotify();
            } else if (t == 'transport') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              final isRtc = (msg['mode'] ?? '').toString() == 'webrtc';
              final rtt = (msg['rttMs'] as num?)?.toInt();
              final cur = _onlinePlayers[slot];
              if (cur != null) {
                _onlinePlayers[slot] = cur.copyWith(
                  webrtcActive: isRtc,
                  latencyMs: rtt ?? cur.latencyMs,
                );
              }
              _syncMirrorNeed();
              _safeNotify();
            } else if (t == 'fack') {
              final seq = (msg['seq'] as num?)?.toInt() ?? 0;
              if (seq > 0) _onMirrorAck?.call(seq);
            } else if (t == 'rtc_offer' ||
                t == 'rtc_answer' ||
                t == 'rtc_ice') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              _onRtcSignal?.call(slot, Map<String, dynamic>.from(msg));
            } else if (t == 'slot_swapped') {
              final fromSlot = (msg['fromSlot'] as num?)?.toInt();
              final toSlot = (msg['toSlot'] as num?)?.toInt();
              if (fromSlot != null && toSlot != null) {
                final src = _onlinePlayers.remove(fromSlot);
                final dst = _onlinePlayers.remove(toSlot);
                if (src != null) {
                  _onlinePlayers[toSlot] = src.copyWith(
                    slot: toSlot,
                    isSpectator: toSlot >= 100,
                  );
                }
                if (dst != null) {
                  _onlinePlayers[fromSlot] = dst.copyWith(
                    slot: fromSlot,
                    isSpectator: fromSlot >= 100,
                  );
                }
                _safeNotify();
              }
            } else if (t == 'chat') {
              _recordChat(
                slot: (msg['slot'] as num?)?.toInt() ?? 0,
                from: (msg['from'] ?? 'Jugador').toString(),
                text: (msg['text'] ?? '').toString(),
              );
            } else if (t == 'rb_in') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              final d = msg['d'];
              if (d is String && d.isNotEmpty) {
                try {
                  _onRollbackPacket?.call(slot, base64Decode(d));
                } catch (_) {}
              }
            } else if (t == 'rb_ready') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              final udpPort = (msg['udpPort'] as num?)?.toInt() ?? 0;
              _onRollbackReady?.call(slot, udpPort);
            } else if (t == 'rb_resync_req') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              _onResyncRequested?.call(slot);
            } else if (t == 'leave') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              if (_onlinePlayers.remove(slot) != null) {
                _onPlayerDisconnected?.call(slot);
                _syncMirrorNeed();
                _safeNotify();
              }
            }
          } catch (_) {}
        },
        onDone: () {
          if (!hostedCompleter.isCompleted) {
            hostedCompleter.complete(false);
          }
          if (gen != _onlineConnGen || _disposed || _manualStop) return;
          if (_running && isOnline) {
            _scheduleOnlineReconnect(immediate: false);
          }
        },
        onError: (_) {
          if (!hostedCompleter.isCompleted) {
            hostedCompleter.complete(false);
          }
          if (gen != _onlineConnGen || _disposed || _manualStop) return;
          if (_running && isOnline) {
            _scheduleOnlineReconnect(immediate: false);
          }
        },
        cancelOnError: true,
      );

      final ok = await hostedCompleter.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => false,
      );
      if (!ok) {
        if (!isReconnect) {
          _lastError ??= 'El servidor en línea no respondió (verifica tu conexión)';
          await stop(notify: true);
        }
        return false;
      }

      _onlinePingTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
        if (gen != _onlineConnGen) return;
        if (_onlineSocket?.readyState == WebSocket.open) {
          try {
            _onlineSocket!.add(jsonEncode({
              't': 'ping',
              'ts': DateTime.now().millisecondsSinceEpoch,
            }));
          } catch (_) {}
        }
      });

      // Watchdog anti-socket zombi (detecta handoff Wi-Fi <-> Datos en <5.5 s)
      _onlineWatchdogTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (gen != _onlineConnGen || _disposed || _manualStop || !_running) return;
        if (DateTime.now().difference(_lastOnlineRxAt) >
            const Duration(milliseconds: 5500)) {
          debugPrint('[ArcadeMP] Host watchdog timeout (>5.5s sin RX); reconectando');
          _forceOnlineReconnect(immediate: true);
        }
      });

      if (isReconnect) {
        _onReconnected?.call();
      }
      return true;
    } catch (e) {
      debugPrint('[ArcadeMP] Online host error (reconnect=$isReconnect): $e');
      if (!isReconnect) {
        _lastError = _humanizeOnlineWsError(
          e,
          fallback: 'No se pudo conectar al servidor en línea (api.inutix.com)',
        );
        await stop(notify: true);
      }
      return false;
    }
  }

  void _forceOnlineReconnect({bool immediate = true}) {
    if (_disposed || _manualStop || !_running || !isOnline) return;
    _onlineConnGen++;
    _onlinePingTimer?.cancel();
    _onlinePingTimer = null;
    _onlineWatchdogTimer?.cancel();
    _onlineWatchdogTimer = null;
    final sock = _onlineSocket;
    _onlineSocket = null;
    if (sock != null) {
      unawaited(sock.close().catchError((_) {}));
    }
    _scheduleOnlineReconnect(immediate: immediate);
  }

  void _scheduleOnlineReconnect({required bool immediate}) {
    if (_disposed || _manualStop || !_running || !isOnline) return;
    _onlineReconnectTimer?.cancel();
    _reconnecting = true;
    _safeNotify();

    if (_reconnectAttempt >= 12) {
      _reconnecting = false;
      _lastError = 'No se pudo reconectar la sala tras varios intentos';
      unawaited(stop());
      return;
    }

    const delaysMs = [250, 600, 1200, 2000, 2800, 3200];
    final delayMs = immediate
        ? 180
        : delaysMs[_reconnectAttempt.clamp(0, delaysMs.length - 1)];
    _reconnectAttempt++;

    _onlineReconnectTimer = Timer(Duration(milliseconds: delayMs), () async {
      if (_disposed || _manualStop || !_running || !isOnline) return;
      final ok = await _openOnlineHostSocket(
        resumeCode: _code.isNotEmpty ? _code : null,
        isReconnect: true,
      );
      if (!ok && !_disposed && !_manualStop && _running && isOnline) {
        _scheduleOnlineReconnect(immediate: false);
      }
    });
  }

  Future<void> kickPlayer(int slot) async {
    if (isOnline) {
      if (_onlineSocket?.readyState == WebSocket.open) {
        try {
          _onlineSocket!.add(jsonEncode({'t': 'kick', 'slot': slot}));
        } catch (_) {}
      }
      if (_onlinePlayers.remove(slot) != null) {
        _onPlayerDisconnected?.call(slot);
        _syncMirrorNeed();
        _safeNotify();
      }
      return;
    }
    final g = _guests[slot];
    if (g == null) return;
    try {
      g.socket.add(jsonEncode({'t': 'kicked'}));
    } catch (_) {}
    _removeGuest(slot);
  }

  /// Envía paquete binario GGPO al resto de jugadores en la sala.
  /// Usa frames WebSocket binarios crudos (0 JSON / 0 Base64) si está soportado.
  void sendRollbackPacket(Uint8List packet) {
    if (!_running || packet.isEmpty) return;
    if (isOnline) {
      if (_onlineSocket?.readyState == WebSocket.open) {
        try {
          if (supportsBinaryRollback) {
            _onlineSocket!.add(_encodeBinaryRbFrame(0, packet));
          } else {
            _onlineSocket!.add(jsonEncode({'t': 'rb_in', 'd': base64Encode(packet)}));
          }
        } catch (_) {}
      }
      return;
    }
    final binFrame = _encodeBinaryRbFrame(0, packet);
    for (final g in _guests.values) {
      if (g.isSpectator) continue;
      if (g.socket.readyState == WebSocket.open) {
        try {
          g.socket.add(binFrame);
        } catch (_) {}
      }
    }
  }

  /// Envía snapshot de estado comprimido zlib para inicio sincronizado o resync GGPO.
  void sendRollbackState(
    Uint8List compressedState, {
    required int frame,
    int delay = 1,
    int? playerCount,
    int? targetSlot,
  }) {
    if (!_running || compressedState.isEmpty) return;
    final map = <String, dynamic>{
      't': 'rb_state',
      'frame': frame,
      'delay': delay,
      'playerCount': (playerCount ?? requiredRollbackPlayerCount).clamp(2, 4),
      'd': base64Encode(compressedState),
    };
    if (targetSlot != null) map['slot'] = targetSlot;
    final payload = jsonEncode(map);
    if (isOnline) {
      if (_onlineSocket?.readyState == WebSocket.open) {
        try {
          _onlineSocket!.add(payload);
        } catch (_) {}
      }
      return;
    }
    if (targetSlot != null) {
      final g = _guests[targetSlot];
      if (g != null && g.socket.readyState == WebSocket.open) {
        try {
          g.socket.add(payload);
        } catch (_) {}
      }
      return;
    }
    for (final g in _guests.values) {
      if (g.isSpectator) continue;
      if (g.socket.readyState == WebSocket.open) {
        try {
          g.socket.add(payload);
        } catch (_) {}
      }
    }
  }

  /// Notifica a los invitados cambios de configuración GGPO en vivo (p. ej. `playerCount` 2 -> 3/4).
  void sendRollbackSync({
    required int frame,
    required int delay,
    required int playerCount,
    int? targetSlot,
  }) {
    if (!_running) return;
    final map = <String, dynamic>{
      't': 'rb_sync',
      'frame': frame,
      'delay': delay,
      'playerCount': playerCount.clamp(2, 4),
      'mode': 'rollback',
    };
    if (targetSlot != null) map['slot'] = targetSlot;
    final payload = jsonEncode(map);
    if (isOnline) {
      if (_onlineSocket?.readyState == WebSocket.open) {
        try {
          _onlineSocket!.add(payload);
        } catch (_) {}
      }
      return;
    }
    if (targetSlot != null) {
      final g = _guests[targetSlot];
      if (g != null && g.socket.readyState == WebSocket.open) {
        try {
          g.socket.add(payload);
        } catch (_) {}
      }
      return;
    }
    for (final g in _guests.values) {
      if (g.isSpectator) continue;
      if (g.socket.readyState == WebSocket.open) {
        try {
          g.socket.add(payload);
        } catch (_) {}
      }
    }
  }

  /// Envía señalización WebRTC (offer/answer/ice) hacia un invitado específico.
  void sendRtcSignal(int slot, Map<String, dynamic> signal) {
    if (!_running) return;
    final msg = Map<String, dynamic>.from(signal)..['slot'] = slot;
    final payload = jsonEncode(msg);
    if (isOnline) {
      if (_onlineSocket?.readyState == WebSocket.open) {
        try {
          _onlineSocket!.add(payload);
        } catch (_) {}
      }
      return;
    }
    final g = _guests[slot];
    if (g != null && g.socket.readyState == WebSocket.open) {
      try {
        g.socket.add(payload);
      } catch (_) {}
    }
  }

  /// Reasigna el slot de un invitado (J2/J3/J4 o Espectador) en vivo.
  void swapPlayerSlot(int fromSlot, int toSlot) {
    if (!_running || fromSlot == toSlot) return;
    if (isOnline) {
      if (_onlineSocket?.readyState == WebSocket.open) {
        try {
          _onlineSocket!.add(jsonEncode({
            't': 'swap_slot',
            'fromSlot': fromSlot,
            'toSlot': toSlot,
          }));
        } catch (_) {}
      }
      return;
    }
    final src = _guests.remove(fromSlot);
    if (src == null) return;
    final dst = _guests.remove(toSlot);
    src.slot = toSlot;
    src.isSpectator = toSlot >= 100;
    _guests[toSlot] = src;
    try {
      src.socket.add(jsonEncode({
        't': 'slot_assigned',
        'slot': src.slot,
        'playerNumber': src.slot + 1,
        'spectator': src.isSpectator,
      }));
    } catch (_) {}
    if (dst != null) {
      dst.slot = fromSlot;
      dst.isSpectator = fromSlot >= 100;
      _guests[fromSlot] = dst;
      try {
        dst.socket.add(jsonEncode({
          't': 'slot_assigned',
          'slot': dst.slot,
          'playerNumber': dst.slot + 1,
          'spectator': dst.isSpectator,
        }));
      } catch (_) {}
    }
    _safeNotify();
  }

  void _recordChat({
    required int slot,
    required String from,
    required String text,
  }) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final item = ArcadeChatMessage(
      slot: slot,
      from: from.trim().isEmpty ? 'Jugador' : from.trim(),
      text: clean.length > 120 ? clean.substring(0, 120) : clean,
      timestamp: DateTime.now(),
    );
    _chatLog.add(item);
    if (_chatLog.length > 30) _chatLog.removeAt(0);
    _onChatMessage?.call(item);
    _safeNotify();
  }

  void _broadcastLanChat(int slot, String from, String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final payload = jsonEncode({
      't': 'chat',
      'slot': slot,
      'from': from,
      'text': clean,
      'ts': DateTime.now().millisecondsSinceEpoch,
    });
    for (final g in _guests.values) {
      if (g.socket.readyState == WebSocket.open) {
        try {
          g.socket.add(payload);
        } catch (_) {}
      }
    }
    _recordChat(slot: slot, from: from, text: clean);
  }

  /// Envía un mensaje rápido / emote al chat de la sala.
  void sendChat(String text) {
    final clean = text.trim();
    if (!_running || clean.isEmpty) return;
    if (isOnline) {
      if (_onlineSocket?.readyState == WebSocket.open) {
        try {
          _onlineSocket!.add(jsonEncode({'t': 'chat', 'text': clean}));
        } catch (_) {}
      }
      return;
    }
    _broadcastLanChat(0, _hostName, clean);
  }

  /// Difunde un evento de sala (`rematch`, `pause`, `resume`, `quality`).
  void sendRoomEvent(String event, {Object? value}) {
    if (!_running) return;
    final map = <String, dynamic>{'t': 'room_event', 'event': event};
    if (value != null) map['value'] = value;
    final payload = jsonEncode(map);
    if (isOnline) {
      if (_onlineSocket?.readyState == WebSocket.open) {
        try {
          _onlineSocket!.add(payload);
        } catch (_) {}
      }
      return;
    }
    for (final g in _guests.values) {
      if (g.socket.readyState == WebSocket.open) {
        try {
          g.socket.add(payload);
        } catch (_) {}
      }
    }
  }

  /// Envía un fotograma ligero (WebP/JPEG) únicamente a invitados en modo Relay
  /// (los invitados con WebRTC P2P activo reciben video+audio hardware directo).
  void broadcastMirrorFrame(
    String base64Data, {
    int seq = 0,
    String mime = 'webp',
  }) {
    if (!_running || !hasMirrorSubscribers || base64Data.isEmpty) return;
    final map = <String, dynamic>{'t': 'frame', 'd': base64Data};
    if (seq > 0) map['seq'] = seq;
    if (mime.isNotEmpty) map['m'] = mime;
    final payload = jsonEncode(map);
    if (isOnline) {
      try {
        if (_onlineSocket?.readyState == WebSocket.open) {
          _onlineSocket!.add(payload);
        }
      } catch (_) {}
      return;
    }
    for (final g in _guests.values) {
      if (!g.mirrorEnabled || g.webrtcActive) continue;
      try {
        if (g.socket.readyState == WebSocket.open) {
          g.socket.add(payload);
        }
      } catch (_) {}
    }
  }

  Future<void> stop({bool notify = true}) async {
    _manualStop = true;
    _running = false;
    _reconnecting = false;
    _reconnectAttempt = 0;
    _onlineConnGen++;
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _onlinePingTimer?.cancel();
    _onlinePingTimer = null;
    _onlineWatchdogTimer?.cancel();
    _onlineWatchdogTimer = null;
    _onlineReconnectTimer?.cancel();
    _onlineReconnectTimer = null;
    _removeHandoffListener();
    try {
      _udpSocket?.close();
    } catch (_) {}
    _udpSocket = null;
    final onlineSock = _onlineSocket;
    _onlineSocket = null;
    try {
      if (onlineSock != null && onlineSock.readyState == WebSocket.open) {
        onlineSock.add(jsonEncode({'t': 'close_room'}));
      }
      await onlineSock?.close();
    } catch (_) {}
    final onlineSlots = _onlinePlayers.keys.toList();
    _onlinePlayers.clear();
    for (final s in onlineSlots) {
      _onPlayerDisconnected?.call(s);
    }
    final slots = _guests.keys.toList();
    for (final s in slots) {
      final g = _guests[s];
      if (g != null && g.socket.readyState == WebSocket.open) {
        try {
          g.socket.add(jsonEncode({'t': 'closed'}));
        } catch (_) {}
      }
      _removeGuest(s);
    }
    try {
      await _httpServer?.close(force: true);
    } catch (_) {}
    _httpServer = null;
    _lastMirrorNeeded = false;
    _serverFeatures = const {};
    _udpRelayHost = '';
    _udpRelayPort = 0;
    _udpToken = 0;
    _chatLog.clear();
    if (notify) _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    ArcadeDailyUsageService.instance.noteSessionEnd();
    unawaited(stop(notify: false));
    super.dispose();
  }
}

/// Escáner automático de salas Inutix Arcade activas en el mismo Wi-Fi (UDP 41236).
class ArcadeLanDiscovery extends ChangeNotifier {
  RawDatagramSocket? _socket;
  Timer? _pruneTimer;
  final Map<String, ArcadeLanRoom> _rooms = {};
  bool _scanning = false;

  bool get isScanning => _scanning;
  List<ArcadeLanRoom> get rooms => List.unmodifiable(_rooms.values);

  Future<void> start() async {
    if (_scanning) return;
    _scanning = true;
    notifyListeners();
    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        kArcadeDiscoveryUdpPort,
        reuseAddress: true,
      );
      _socket!.broadcastEnabled = true;
      _socket!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = _socket?.receive();
        if (dg == null) return;
        try {
          final decoded = jsonDecode(utf8.decode(dg.data));
          if (decoded is Map<String, dynamic> &&
              decoded['type'] == 'inutix_arcade_room') {
            final room = ArcadeLanRoom.fromDiscoveryJson(
              decoded,
              sourceHost: dg.address.address,
            );
            if (room != null) {
              _rooms[room.key] = room;
              notifyListeners();
            }
          }
        } catch (_) {}
      });
      _pruneTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        final now = DateTime.now();
        final before = _rooms.length;
        _rooms.removeWhere(
          (_, r) => now.difference(r.lastSeen) > const Duration(seconds: 6),
        );
        if (_rooms.length != before) notifyListeners();
      });
    } catch (e) {
      debugPrint('[ArcadeMP] UDP discovery bind error: $e');
    }
  }

  /// Consulta directa `/info` por IP y puerto (respaldo si el router bloquea UDP).
  static Future<ArcadeLanRoom?> probeDirect(String host, int port) async {
    final client = _createDirectWsHttpClient(
      isLan: true,
      timeout: const Duration(seconds: 4),
    );
    try {
      final req = await client.getUrl(Uri.parse('http://$host:$port/info'));
      final res = await req.close().timeout(const Duration(seconds: 4));
      if (res.statusCode != 200) return null;
      final body = await utf8.decoder.bind(res).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      return ArcadeLanRoom.fromDiscoveryJson(decoded, sourceHost: host);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  void stop() {
    _scanning = false;
    _pruneTimer?.cancel();
    _pruneTimer = null;
    try {
      _socket?.close();
    } catch (_) {}
    _socket = null;
    _rooms.clear();
  }
}

/// Cliente Multijugador (Jugador 2 / 3 / 4 o Espectador) con soporte híbrido:
/// - **WebRTC P2P Directo** (hardware H.264/VP8 + Opus audio + UDP DataChannel)
/// - **Relay Fluido Cero-Bufferbloat** (WebP/JPEG con ACK 1-frame-in-flight)
/// - **Input Delay configurable (0–4f)** estilo GGPO/RetroArch + Chat rápido.
class ArcadeMultiplayerClient extends ChangeNotifier {
  WebSocket? _socket;
  Timer? _pingTimer;
  Timer? _watchdogTimer;
  Timer? _reconnectTimer;
  DateTime _lastRxAt = DateTime.now();
  int _connGen = 0;
  bool _reconnecting = false;
  bool _manualDisconnect = false;
  bool _kickedOrClosed = false;
  int _reconnectAttempt = 0;
  bool _handoffRegistered = false;

  // Parámetros persistidos para reconexión automática transparente (Wi-Fi <-> Datos / background)
  String _savedHost = '';
  int _savedPort = 0;
  String _savedCode = '';
  String _savedPlayerName = 'Jugador';
  bool _savedAutoMirror = false;
  bool _savedSpectator = false;
  String? _savedWsBaseUrlOverride;
  String? _savedAuthTokenOverride;

  /// Callback disparado cuando el cliente reconecta exitosamente tras un cambio de red o corte.
  VoidCallback? onReconnected;

  final Map<int, int> _lastSentValues = {};
  final StreamController<Map<String, dynamic>> _rtcSignalCtrl =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<Uint8List> _rbPacketCtrl =
      StreamController<Uint8List>.broadcast();
  final StreamController<({int frame, int delay, Uint8List data})> _rbStateCtrl =
      StreamController<({int frame, int delay, Uint8List data})>.broadcast();
  final StreamController<({int frame, int delay, int playerCount})> _rbSyncCtrl =
      StreamController<({int frame, int delay, int playerCount})>.broadcast();
  final List<ArcadeChatMessage> _chatLog = [];

  bool _connected = false;
  bool _disposed = false;
  bool _isLan = false;
  bool _isSpectator = false;
  int _playerSlot = 1;
  int _rollbackPlayerCount = 2;
  String _gameTitle = '';
  String _gameId = '';
  String _archiveId = '';
  String _fileName = '';
  String _netplayMode = 'stream';
  String _consoleId = 'snes';
  String _consoleName = 'SNES';
  String _hostName = '';
  int _latencyMs = 0;
  bool _mirrorEnabled = false;
  int _inputDelayFrames = 0;
  ArcadeNetTransport _transport = ArcadeNetTransport.connecting;
  Set<String> _serverFeatures = const {};
  String _udpRelayHost = '';
  int _udpRelayPort = 0;
  int _udpToken = 0;
  String? _lastRoomEvent;
  String? _disconnectReason;

  /// Hook opcional del canal UDP WebRTC DataChannel: si devuelve `true`, el
  /// lote de botones ya fue enviado P2P por UDP sin tocar el WebSocket TCP.
  bool Function(List<List<int>> batch)? onSendInputViaDataChannel;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  /// Fotograma más reciente en modo Relay Espejo (cero rebuilds globales).
  final ValueNotifier<Uint8List?> mirrorFrameNotifier =
      ValueNotifier<Uint8List?>(null);

  /// Último mensaje de chat / evento flotante para mostrar toast sin rebuilds.
  final ValueNotifier<ArcadeChatMessage?> latestChatNotifier =
      ValueNotifier<ArcadeChatMessage?>(null);

  Stream<Map<String, dynamic>> get rtcSignals => _rtcSignalCtrl.stream;
  Stream<Uint8List> get rollbackPackets => _rbPacketCtrl.stream;
  Stream<({int frame, int delay, Uint8List data})> get rollbackStates =>
      _rbStateCtrl.stream;
  Stream<({int frame, int delay, int playerCount})> get rollbackSyncEvents =>
      _rbSyncCtrl.stream;
  int get rollbackPlayerCount => _rollbackPlayerCount;

  bool get isConnected => _connected;
  bool get isReconnecting => _reconnecting;
  int get reconnectAttempt => _reconnectAttempt;
  bool get isLan => _isLan;
  bool get supportsBinaryRollback =>
      _isLan || _serverFeatures.contains('binary_rb');
  bool get isSpectator => _isSpectator || _playerSlot >= 100;
  int get playerSlot => _playerSlot;
  int get playerNumber => _playerSlot + 1;
  String get roleLabel => isSpectator ? 'Espectador' : 'J$playerNumber';
  String get gameTitle => _gameTitle;
  String get gameId => _gameId;
  String get archiveId => _archiveId;
  String get fileName => _fileName;
  String get netplayMode => _netplayMode;
  bool get supportsGgpoRollback =>
      _netplayMode == 'rollback' &&
      (_isLan || _serverFeatures.contains('ggpo_rollback')) &&
      _archiveId.isNotEmpty &&
      _fileName.isNotEmpty;
  String get consoleId => _consoleId;
  String get consoleName => _consoleName;
  String get hostName => _hostName;
  int get latencyMs => _latencyMs;
  bool get mirrorEnabled => _mirrorEnabled;
  int get inputDelayFrames => _inputDelayFrames;
  ArcadeNetTransport get transport => _transport;
  Set<String> get serverFeatures => _serverFeatures;
  String get udpRelayHost => _udpRelayHost;
  int get udpRelayPort => _udpRelayPort;
  int get udpToken => _udpToken;
  bool get hasUdpRelay =>
      _udpRelayHost.isNotEmpty && _udpRelayPort > 0 && _udpToken != 0;
  bool get supportsWebRtcSignaling =>
      _isLan || _serverFeatures.contains('webrtc');
  List<ArcadeChatMessage> get chatLog => List.unmodifiable(_chatLog);
  String? get lastRoomEvent => _lastRoomEvent;
  String? get disconnectReason => _disconnectReason;

  void setInputDelayFrames(int frames) {
    final clamped = frames.clamp(0, 4);
    if (_inputDelayFrames == clamped) return;
    _inputDelayFrames = clamped;
    _safeNotify();
  }

  /// Avisa al anfitrión que la ROM local está cargada y lista para GGPO Rollback.
  void sendRollbackReady({int udpPort = 0}) {
    if (!_connected || _socket?.readyState != WebSocket.open) return;
    try {
      _socket!.add(jsonEncode({'t': 'rb_ready', 'udpPort': udpPort}));
    } catch (_) {}
  }

  /// Solicita al anfitrión un snapshot comprimido inmediato tras volver de
  /// segundo plano o completar una reconexión automática.
  void requestRollbackResync() {
    if (!_connected || _socket?.readyState != WebSocket.open) return;
    try {
      _socket!.add(jsonEncode({'t': 'rb_resync_req'}));
    } catch (_) {}
  }

  /// Envía paquete binario GGPO al anfitrión y peers (binario puro si está soportado).
  void sendRollbackPacket(Uint8List packet) {
    if (!_connected || packet.isEmpty || _socket?.readyState != WebSocket.open) {
      return;
    }
    try {
      if (supportsBinaryRollback) {
        _socket!.add(_encodeBinaryRbFrame(_playerSlot, packet));
      } else {
        _socket!.add(jsonEncode({'t': 'rb_in', 'd': base64Encode(packet)}));
      }
    } catch (_) {}
  }

  void _ensureHandoffListener() {
    if (_handoffRegistered) return;
    _handoffRegistered = true;
    NetworkConfigService.instance.addTransportHandoffListener(_onNetworkHandoff);
  }

  void _removeHandoffListener() {
    if (!_handoffRegistered) return;
    _handoffRegistered = false;
    NetworkConfigService.instance
        .removeTransportHandoffListener(_onNetworkHandoff);
  }

  void _onNetworkHandoff(NetworkTransport prev, NetworkTransport next) {
    if (_disposed || _manualDisconnect || _kickedOrClosed || _savedCode.isEmpty) {
      return;
    }
    if (next == NetworkTransport.none) {
      if (_connected || !_reconnecting) {
        _connected = false;
        _reconnecting = true;
        _safeNotify();
      }
      return;
    }
    if (_isLan && next == NetworkTransport.cellular) {
      // Sala LAN no alcanzable en datos móviles; marcar reconectando por si vuelve a Wi-Fi
      _forceReconnect(immediate: false);
      return;
    }
    debugPrint('[ArcadeMP] Guest handoff ${prev.name} -> ${next.name}; reconectando sala $_savedCode');
    _forceReconnect(immediate: true);
  }

  /// Comprueba al instante si la conexión sigue viva tras volver de segundo plano.
  void probeConnectionNow() {
    if (_disposed || _manualDisconnect || _kickedOrClosed || _savedCode.isEmpty) {
      return;
    }
    final sock = _socket;
    if (!_connected || sock == null || sock.readyState != WebSocket.open) {
      _forceReconnect(immediate: true);
      return;
    }
    final probeSentAt = DateTime.now();
    try {
      sock.add(jsonEncode({
        't': 'ping',
        'ts': probeSentAt.millisecondsSinceEpoch,
      }));
    } catch (_) {
      _forceReconnect(immediate: true);
      return;
    }
    Future.delayed(const Duration(milliseconds: 2000), () {
      if (_disposed || _manualDisconnect || _kickedOrClosed) return;
      if (_lastRxAt.isBefore(probeSentAt)) {
        debugPrint('[ArcadeMP] Guest resume probe timeout; reconectando');
        _forceReconnect(immediate: true);
      }
    });
  }

  void _forceReconnect({required bool immediate}) {
    if (_disposed || _manualDisconnect || _kickedOrClosed || _savedCode.isEmpty) {
      return;
    }
    _connGen++;
    _pingTimer?.cancel();
    _pingTimer = null;
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    final sock = _socket;
    _socket = null;
    if (sock != null) {
      unawaited(sock.close().catchError((_) {}));
    }
    _connected = false;
    _scheduleReconnect(immediate: immediate);
  }

  void _scheduleReconnect({required bool immediate}) {
    if (_disposed || _manualDisconnect || _kickedOrClosed || _savedCode.isEmpty) {
      return;
    }
    _reconnectTimer?.cancel();
    _reconnecting = true;
    _connected = false;
    _safeNotify();

    if (_reconnectAttempt >= 12) {
      _reconnecting = false;
      _disconnectReason ??= 'Se perdió la conexión con la sala';
      _safeNotify();
      return;
    }

    const delaysMs = [250, 600, 1200, 2000, 2800, 3200];
    final delayMs = immediate
        ? 180
        : delaysMs[_reconnectAttempt.clamp(0, delaysMs.length - 1)];
    _reconnectAttempt++;

    _reconnectTimer = Timer(Duration(milliseconds: delayMs), () async {
      if (_disposed || _manualDisconnect || _kickedOrClosed) return;
      final ok = await _attemptReconnectOnce();
      if (!ok && !_disposed && !_manualDisconnect && !_kickedOrClosed) {
        _scheduleReconnect(immediate: false);
      }
    });
  }

  Future<bool> _attemptReconnectOnce() async {
    if (_isLan) {
      final uri = Uri(
        scheme: 'ws',
        host: _savedHost,
        port: _savedPort,
        path: '/ws',
        queryParameters: {
          'code': _savedCode,
          'name': _savedPlayerName,
          if (_playerSlot >= 1 && _playerSlot < 4) 'slot': '$_playerSlot',
          'reconnect': '1',
        },
      );
      return _connectSocket(
        uri: uri,
        headers: const {},
        isLan: true,
        autoMirror: _savedAutoMirror,
        isReconnect: true,
        errorFallback: 'No se pudo reconectar por Wi-Fi',
      );
    }
    final base = Uri.parse(_savedWsBaseUrlOverride ?? kArcadeOnlineWsUrl);
    final uri = base.replace(
      queryParameters: {
        'role': _savedSpectator ? 'spectator' : 'guest',
        'code': _savedCode,
        'name': _savedPlayerName,
        if (_playerSlot >= 1 && _playerSlot < 4) 'slot': '$_playerSlot',
        'reconnect': '1',
      },
    );
    final headers = await ArcadeMultiplayerHost._buildOnlineAuthHeaders(
      tokenOverride: _savedAuthTokenOverride,
    );
    return _connectSocket(
      uri: uri,
      headers: headers,
      isLan: false,
      autoMirror: _savedAutoMirror || _savedSpectator,
      allowAuthRefreshRetry: _savedAuthTokenOverride == null,
      isReconnect: true,
      errorFallback: 'Reconectando a la sala…',
    );
  }

  /// Envía señalización WebRTC (answer / ice) hacia el anfitrión.
  void sendRtcSignal(Map<String, dynamic> signal) {
    if (!_connected || _socket?.readyState != WebSocket.open) return;
    try {
      _socket!.add(jsonEncode(signal));
    } catch (_) {}
  }

  /// Notifica al anfitrión/servidor si el transporte activo es WebRTC P2P o Relay.
  void reportTransport(ArcadeNetTransport next, {int? rttMs}) {
    var changed = _transport != next;
    _transport = next;
    if (rttMs != null && rttMs >= 0 && (rttMs - _latencyMs).abs() >= 2) {
      _latencyMs = rttMs.clamp(0, 999);
      changed = true;
    }
    if (_connected && _socket?.readyState == WebSocket.open) {
      try {
        _socket!.add(jsonEncode({
          't': 'transport',
          'mode': next == ArcadeNetTransport.webrtcP2P ? 'webrtc' : 'relay',
          if (rttMs != null) 'rttMs': _latencyMs,
        }));
      } catch (_) {}
    }
    if (changed) _safeNotify();
  }

  void updateP2pLatency(int rttMs) {
    final clamped = rttMs.clamp(0, 999);
    if ((clamped - _latencyMs).abs() >= 2) {
      _latencyMs = clamped;
      _safeNotify();
    }
  }

  /// Envía un mensaje rápido / emote a la sala.
  void sendChat(String text) {
    final clean = text.trim();
    if (!_connected || clean.isEmpty || _socket?.readyState != WebSocket.open) {
      return;
    }
    try {
      _socket!.add(jsonEncode({'t': 'chat', 'text': clean}));
    } catch (_) {}
  }

  Future<bool> connect({
    required String host,
    required int port,
    required String code,
    required String playerName,
    bool autoMirror = false,
  }) async {
    final cleanName = playerName.trim().isEmpty ? 'Jugador' : playerName.trim();
    _savedHost = host.trim();
    _savedPort = port;
    _savedCode = code.trim();
    _savedPlayerName = cleanName;
    _savedAutoMirror = autoMirror;
    _savedSpectator = false;
    _savedWsBaseUrlOverride = null;
    _savedAuthTokenOverride = null;
    final uri = Uri(
      scheme: 'ws',
      host: _savedHost,
      port: port,
      path: '/ws',
      queryParameters: {
        'code': _savedCode,
        'name': cleanName,
      },
    );
    return _connectSocket(
      uri: uri,
      headers: const {},
      isLan: true,
      autoMirror: autoMirror,
      errorFallback: 'No se pudo conectar (revisa Wi-Fi y código)',
    );
  }

  /// Se une a una sala **En Línea (Internet)** solo con el código de 6 letras,
  /// activando automáticamente Pantalla Espejo en vivo.
  Future<bool> connectOnline({
    required String code,
    required String playerName,
    bool autoMirror = true,
    bool spectator = false,
    String? wsBaseUrlOverride,
    String? authTokenOverride,
  }) async {
    final cleanCode = code.trim().toUpperCase();
    if (cleanCode.length < 4) {
      _disconnectReason = 'Ingresa el código de sala válido';
      _safeNotify();
      return false;
    }
    final cleanName = playerName.trim().isEmpty ? 'Jugador' : playerName.trim();
    _savedHost = 'online';
    _savedPort = 443;
    _savedCode = cleanCode;
    _savedPlayerName = cleanName;
    _savedAutoMirror = autoMirror;
    _savedSpectator = spectator;
    _savedWsBaseUrlOverride = wsBaseUrlOverride;
    _savedAuthTokenOverride = authTokenOverride;
    final base = Uri.parse(wsBaseUrlOverride ?? kArcadeOnlineWsUrl);
    final uri = base.replace(
      queryParameters: {
        'role': spectator ? 'spectator' : 'guest',
        'code': cleanCode,
        'name': cleanName,
      },
    );
    final headers = await ArcadeMultiplayerHost._buildOnlineAuthHeaders(
      tokenOverride: authTokenOverride,
    );
    final ok = await _connectSocket(
      uri: uri,
      headers: headers,
      isLan: false,
      autoMirror: autoMirror || spectator,
      allowAuthRefreshRetry: authTokenOverride == null,
      errorFallback: 'Sala no encontrada o cerrada (revisa el código)',
    );
    if (ok) ArcadeDailyUsageService.instance.noteSessionStart();
    return ok;
  }

  Future<bool> _connectSocket({
    required Uri uri,
    required Map<String, dynamic> headers,
    required bool isLan,
    required bool autoMirror,
    bool allowAuthRefreshRetry = false,
    bool isReconnect = false,
    required String errorFallback,
  }) async {
    if (!isReconnect) {
      await disconnect(clearSavedParams: false);
      _manualDisconnect = false;
      _kickedOrClosed = false;
      _reconnectAttempt = 0;
    } else {
      _pingTimer?.cancel();
      _pingTimer = null;
      _watchdogTimer?.cancel();
      _watchdogTimer = null;
      final oldSock = _socket;
      _socket = null;
      if (oldSock != null) {
        unawaited(oldSock.close().catchError((_) {}));
      }
    }
    final gen = ++_connGen;
    _disconnectReason = null;
    _isLan = isLan;
    _transport = isLan ? ArcadeNetTransport.lan : ArcadeNetTransport.connecting;
    _ensureHandoffListener();

    final welcomeCompleter = Completer<bool>();
    try {
      WebSocket ws;
      try {
        ws = await _connectDirectWebSocket(
          uri,
          headers: headers,
          isLan: isLan,
          timeout: const Duration(seconds: 7),
        );
      } catch (firstErr) {
        if (!isLan &&
            allowAuthRefreshRetry &&
            firstErr.toString().contains('401')) {
          final freshHeaders =
              await ArcadeMultiplayerHost._buildOnlineAuthHeaders(
            forceRefresh: true,
          );
          ws = await _connectDirectWebSocket(
            uri,
            headers: freshHeaders,
            isLan: false,
            timeout: const Duration(seconds: 7),
          );
        } else {
          rethrow;
        }
      }

      if (_disposed || _manualDisconnect || gen != _connGen) {
        unawaited(ws.close().catchError((_) {}));
        return false;
      }

      _socket = ws;
      _lastRxAt = DateTime.now();

      ws.listen(
        (raw) {
          if (gen != _connGen) return;
          _lastRxAt = DateTime.now();
          if (raw is List<int>) {
            if (raw.length >= 40 &&
                raw[0] == kArcadeBinaryRbMagic &&
                !_rbPacketCtrl.isClosed) {
              _rbPacketCtrl.add(Uint8List.fromList(raw.sublist(2)));
            }
            return;
          }
          if (raw is! String) return;
          try {
            final msg = jsonDecode(raw);
            if (msg is! Map) return;
            final type = msg['t'];
            if (type == 'welcome') {
              _connected = true;
              _reconnecting = false;
              _reconnectAttempt = 0;
              _playerSlot = (msg['slot'] as num?)?.toInt() ?? 1;
              _isSpectator = msg['spectator'] == true || _playerSlot >= 100;
              final welcomeCount = (msg['playerCount'] as num?)?.toInt();
              if (welcomeCount != null && welcomeCount >= 2) {
                _rollbackPlayerCount = max(_rollbackPlayerCount, welcomeCount.clamp(2, 4));
              }
              if (!_isSpectator && _playerSlot >= 0 && _playerSlot < 4) {
                _rollbackPlayerCount = max(
                  _rollbackPlayerCount,
                  (_playerSlot + 1).clamp(2, 4),
                );
              }
              _gameTitle = (msg['gameTitle'] ?? '').toString();
              _gameId = (msg['gameId'] ?? '').toString();
              _archiveId = (msg['archiveId'] ?? '').toString();
              _fileName = (msg['fileName'] ?? '').toString();
              _netplayMode = (msg['netplayMode'] ?? 'stream').toString();
              _consoleId = (msg['consoleId'] ?? 'snes').toString();
              _consoleName = (msg['consoleName'] ?? 'SNES').toString();
              _hostName = (msg['hostName'] ?? 'Anfitrión').toString();
              final rawFeat = msg['features'];
              if (rawFeat is List) {
                _serverFeatures = rawFeat.map((e) => e.toString()).toSet();
              } else {
                _serverFeatures = const {};
              }
              _udpRelayHost = (msg['udpRelayHost'] ?? '').toString().trim();
              _udpRelayPort = (msg['udpRelayPort'] as num?)?.toInt() ?? 0;
              _udpToken = (msg['udpToken'] as num?)?.toInt() ?? 0;
              if (!isLan && !_serverFeatures.contains('webrtc')) {
                _transport = ArcadeNetTransport.relay;
              }
              if (!welcomeCompleter.isCompleted) {
                welcomeCompleter.complete(true);
              }
              _safeNotify();
            } else if (type == 'pong') {
              final sentTs = (msg['ts'] as num?)?.toInt();
              if (sentTs != null && _transport != ArcadeNetTransport.webrtcP2P) {
                final ms = (DateTime.now().millisecondsSinceEpoch - sentTs)
                    .clamp(0, 999);
                if ((ms - _latencyMs).abs() >= 2) {
                  _latencyMs = ms;
                  _safeNotify();
                }
              }
            } else if (type == 'frame') {
              final b64 = msg['d'];
              if (b64 is String && b64.isNotEmpty && !_disposed) {
                mirrorFrameNotifier.value = base64Decode(b64);
                final seq = (msg['seq'] as num?)?.toInt() ?? 0;
                if (seq > 0 && _socket?.readyState == WebSocket.open) {
                  try {
                    _socket!.add(jsonEncode({'t': 'fack', 'seq': seq}));
                  } catch (_) {}
                }
              }
            } else if (type == 'rb_in') {
              final d = msg['d'];
              if (d is String && d.isNotEmpty && !_rbPacketCtrl.isClosed) {
                try {
                  _rbPacketCtrl.add(base64Decode(d));
                } catch (_) {}
              }
            } else if (type == 'rb_state') {
              final pc = (msg['playerCount'] as num?)?.toInt();
              if (pc != null && pc >= 2) {
                _rollbackPlayerCount = max(_rollbackPlayerCount, pc.clamp(2, 4));
              }
              final d = msg['d'];
              if (d is String && d.isNotEmpty && !_rbStateCtrl.isClosed) {
                try {
                  _rbStateCtrl.add((
                    frame: (msg['frame'] as num?)?.toInt() ?? 0,
                    delay: (msg['delay'] as num?)?.toInt() ?? 1,
                    data: base64Decode(d),
                  ));
                } catch (_) {}
              }
            } else if (type == 'rb_sync') {
              final pc = ((msg['playerCount'] as num?)?.toInt() ?? _rollbackPlayerCount)
                  .clamp(2, 4);
              _rollbackPlayerCount = max(_rollbackPlayerCount, pc);
              if (!_rbSyncCtrl.isClosed) {
                _rbSyncCtrl.add((
                  frame: (msg['frame'] as num?)?.toInt() ?? 0,
                  delay: (msg['delay'] as num?)?.toInt() ?? 1,
                  playerCount: _rollbackPlayerCount,
                ));
              }
              _safeNotify();
            } else if (type == 'rtc_offer' ||
                type == 'rtc_answer' ||
                type == 'rtc_ice') {
              if (!_rtcSignalCtrl.isClosed) {
                _rtcSignalCtrl.add(Map<String, dynamic>.from(msg));
              }
            } else if (type == 'slot_assigned') {
              _playerSlot = (msg['slot'] as num?)?.toInt() ?? _playerSlot;
              _isSpectator = msg['spectator'] == true || _playerSlot >= 100;
              if (!_isSpectator && _playerSlot >= 0 && _playerSlot < 4) {
                _rollbackPlayerCount = max(
                  _rollbackPlayerCount,
                  (_playerSlot + 1).clamp(2, 4),
                );
              }
              _lastSentValues.clear();
              _safeNotify();
            } else if (type == 'chat') {
              final item = ArcadeChatMessage(
                slot: (msg['slot'] as num?)?.toInt() ?? 0,
                from: (msg['from'] ?? 'Jugador').toString(),
                text: (msg['text'] ?? '').toString(),
                timestamp: DateTime.now(),
              );
              _chatLog.add(item);
              if (_chatLog.length > 30) _chatLog.removeAt(0);
              if (!_disposed) latestChatNotifier.value = item;
              _safeNotify();
            } else if (type == 'room_event') {
              _lastRoomEvent = (msg['event'] ?? '').toString();
              _safeNotify();
            } else if (type == 'kicked') {
              _kickedOrClosed = true;
              _reconnecting = false;
              _disconnectReason = 'El anfitrión cerró tu conexión';
              unawaited(disconnect(keepReason: true));
            } else if (type == 'closed') {
              _kickedOrClosed = true;
              _reconnecting = false;
              _disconnectReason = 'El anfitrión cerró la sala';
              unawaited(disconnect(keepReason: true));
            }
          } catch (_) {}
        },
        onDone: () {
          if (!welcomeCompleter.isCompleted) {
            welcomeCompleter.complete(false);
          }
          if (gen != _connGen || _disposed || _manualDisconnect || _kickedOrClosed) {
            return;
          }
          if (_connected) {
            _connected = false;
            _pingTimer?.cancel();
            _watchdogTimer?.cancel();
            _scheduleReconnect(immediate: false);
          }
        },
        onError: (_) {
          if (!welcomeCompleter.isCompleted) {
            welcomeCompleter.complete(false);
          }
          if (gen != _connGen || _disposed || _manualDisconnect || _kickedOrClosed) {
            return;
          }
          _connected = false;
          _pingTimer?.cancel();
          _watchdogTimer?.cancel();
          _scheduleReconnect(immediate: false);
        },
        cancelOnError: true,
      );

      final ok = await welcomeCompleter.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => false,
      );
      if (!ok) {
        if (!isReconnect) {
          _disconnectReason ??= errorFallback;
          await disconnect(keepReason: true);
        }
        return false;
      }

      if (autoMirror) {
        _mirrorEnabled = false; // forzar reenvío de `mirror: true` tras reconexión
        setMirrorEnabled(true);
      }

      _pingTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        if (gen != _connGen) return;
        if (_socket?.readyState == WebSocket.open) {
          try {
            _socket!.add(jsonEncode({
              't': 'ping',
              'ts': DateTime.now().millisecondsSinceEpoch,
            }));
          } catch (_) {}
        }
      });

      // Watchdog anti-socket zombi (detecta cambio Wi-Fi <-> Datos en <5 s)
      _watchdogTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (gen != _connGen ||
            _disposed ||
            _manualDisconnect ||
            _kickedOrClosed ||
            !_connected) {
          return;
        }
        // 15 s (no 5 s): el ping del relay es 8 s y no actualiza _lastRxAt;
        // con 5 s el watchdog reconectaba en bucle y cada reconexión
        // forzaba un snapshot + SyncHold en el host.
        if (DateTime.now().difference(_lastRxAt) >
            const Duration(milliseconds: 15000)) {
          debugPrint('[ArcadeMP] Guest watchdog timeout (>15s sin RX); reconectando');
          _forceReconnect(immediate: true);
        }
      });

      if (isReconnect) {
        onReconnected?.call();
      }
      return true;
    } catch (e) {
      debugPrint('[ArcadeMP] Client connect error (reconnect=$isReconnect): $e');
      if (e.toString().contains('404')) {
        // Sala cerrada definitivamente en el servidor: detener reintentos
        _kickedOrClosed = true;
        _reconnecting = false;
        _disconnectReason = 'La sala ya fue cerrada por el anfitrión';
        await disconnect(keepReason: true);
        return false;
      }
      if (!isReconnect) {
        _disconnectReason = isLan
            ? errorFallback
            : _humanizeOnlineWsError(e, fallback: errorFallback);
        await disconnect(keepReason: true);
      }
      return false;
    }
  }

  /// Envía un lote de entradas deduplicadas al anfitrión:
  /// - Prioridad 1: UDP P2P WebRTC DataChannel (<30 ms, cero head-of-line blocking).
  /// - Prioridad 2: WebSocket directo (LAN o Relay).
  /// - Respeta el buffer opcional `inputDelayFrames` (0–4f) estilo GGPO/RetroArch.
  void sendInputBatch(List<List<int>> batch) {
    if (!_connected || isSpectator) return;
    final filtered = <List<int>>[];
    for (final pair in batch) {
      if (pair.length < 2) continue;
      final idx = pair[0];
      final val = pair[1];
      final prev = _lastSentValues[idx];
      if (prev == val) continue;
      if (idx >= 16 && prev != null && val != 0 && (prev - val).abs() < 1600) {
        continue;
      }
      _lastSentValues[idx] = val;
      filtered.add([idx, val]);
    }
    if (filtered.isEmpty) return;

    void dispatch() {
      if (!_connected || _disposed) return;
      final sentUdp = onSendInputViaDataChannel?.call(filtered) ?? false;
      if (sentUdp) return;
      final sock = _socket;
      if (sock != null && sock.readyState == WebSocket.open) {
        try {
          sock.add(jsonEncode({'t': 'in', 'b': filtered}));
        } catch (_) {}
      }
    }

    if (_inputDelayFrames > 0) {
      Timer(Duration(milliseconds: _inputDelayFrames * 16), dispatch);
    } else {
      dispatch();
    }
  }

  void setMirrorEnabled(bool enabled) {
    if (_mirrorEnabled == enabled) return;
    _mirrorEnabled = enabled;
    if (!enabled) {
      mirrorFrameNotifier.value = null;
      if (_transport == ArcadeNetTransport.webrtcP2P) {
        _transport = _isLan ? ArcadeNetTransport.lan : ArcadeNetTransport.relay;
      }
    }
    if (_socket?.readyState == WebSocket.open) {
      try {
        _socket!.add(jsonEncode({'t': 'mirror', 'on': enabled}));
      } catch (_) {}
    }
    _safeNotify();
  }

  Future<void> disconnect({
    bool keepReason = false,
    bool notify = true,
    bool clearSavedParams = true,
  }) async {
    _manualDisconnect = true;
    _reconnecting = false;
    _reconnectAttempt = 0;
    _connGen++;
    _pingTimer?.cancel();
    _pingTimer = null;
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _removeHandoffListener();
    if (clearSavedParams) {
      _savedCode = '';
      _rollbackPlayerCount = 2;
    }
    _connected = false;
    _mirrorEnabled = false;
    _isSpectator = false;
    _lastSentValues.clear();
    _chatLog.clear();
    _serverFeatures = const {};
    _udpRelayHost = '';
    _udpRelayPort = 0;
    _udpToken = 0;
    _transport = ArcadeNetTransport.connecting;
    if (!_disposed) {
      mirrorFrameNotifier.value = null;
      latestChatNotifier.value = null;
    }
    if (!keepReason) _disconnectReason = null;
    final sock = _socket;
    _socket = null;
    try {
      await sock?.close();
    } catch (_) {}
    if (notify) _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    ArcadeDailyUsageService.instance.noteSessionEnd();
    onSendInputViaDataChannel = null;
    onReconnected = null;
    unawaited(disconnect(notify: false));
    unawaited(_rtcSignalCtrl.close());
    unawaited(_rbPacketCtrl.close());
    unawaited(_rbStateCtrl.close());
    unawaited(_rbSyncCtrl.close());
    mirrorFrameNotifier.dispose();
    latestChatNotifier.dispose();
    super.dispose();
  }
}
