import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'arcade_catalog_service.dart';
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
    return await WebSocket.connect(
      uri.toString(),
      headers: headers,
      customClient: client,
    ).timeout(timeout);
  } catch (_) {
    client.close(force: true);
    rethrow;
  }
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

/// Jugador invitado conectado a la sala del anfitrión (`slot`: 1=J2, 2=J3, 3=J4).
@immutable
class ArcadeConnectedPlayer {
  final int slot;
  final String name;
  final bool mirrorEnabled;
  final DateTime connectedAt;

  const ArcadeConnectedPlayer({
    required this.slot,
    required this.name,
    this.mirrorEnabled = false,
    required this.connectedAt,
  });

  int get playerNumber => slot + 1;
}

class _GuestConn {
  final int slot;
  final String name;
  final WebSocket socket;
  bool mirrorEnabled = false;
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

  final Map<int, _GuestConn> _guests = {};
  final Map<int, ArcadeConnectedPlayer> _onlinePlayers = {};
  bool _running = false;
  bool _disposed = false;
  bool _lastMirrorNeeded = false;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  bool get isRunning => _running;
  ArcadeMultiplayerMode get mode => _mode;
  bool get isOnline => _mode == ArcadeMultiplayerMode.online;
  String get hostIp => _hostIp;
  int get port => _port;
  String get code => _code;
  String? get lastError => _lastError;
  String get addressLabel => isOnline ? 'En línea (api.inutix.com)' : '$_hostIp:$_port';
  int get totalPlayers =>
      1 + (isOnline ? _onlinePlayers.length : _guests.length);
  bool get hasMirrorSubscribers => isOnline
      ? _onlinePlayers.values.any((p) => p.mirrorEnabled)
      : _guests.values.any((g) => g.mirrorEnabled);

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
    bool enableUdpBeacon = true,
    InternetAddress? bindAddress,
  }) async {
    if (_running) return true;
    _mode = ArcadeMultiplayerMode.lan;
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
        final slot = _allocateSlot();
        if (slot == null) {
          res.statusCode = HttpStatus.serviceUnavailable;
          res.write('Sala llena (máximo 4 jugadores)');
          await res.close();
          return;
        }
        final rawName = (req.uri.queryParameters['name'] ?? '').trim();
        final guestName =
            rawName.isEmpty ? 'Jugador ${slot + 1}' : rawName.substring(0, min(rawName.length, 24));
        final ws = await WebSocketTransformer.upgrade(req);
        final guest = _GuestConn(slot: slot, name: guestName, socket: ws);
        _guests[slot] = guest;
        notifyListeners();

        ws.add(jsonEncode({
          't': 'welcome',
          'slot': slot,
          'playerNumber': slot + 1,
          'gameTitle': _game?.title ?? '',
          'consoleId': _console?.id ?? 'snes',
          'consoleName': _console?.shortName ?? 'SNES',
          'hostName': _hostName,
        }));

        ws.listen(
          (data) => _handleGuestMessage(guest, data),
          onDone: () => _removeGuest(slot),
          onError: (_) => _removeGuest(slot),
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

  int? _allocateSlot() {
    for (var s = 1; s < maxPlayers; s++) {
      if (!_guests.containsKey(s)) return s;
    }
    return null;
  }

  void _handleGuestMessage(_GuestConn guest, dynamic raw) {
    if (raw is! String) return;
    try {
      final msg = jsonDecode(raw);
      if (msg is! Map) return;
      final type = msg['t'];
      if (type == 'in') {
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
          _syncMirrorNeed();
          notifyListeners();
        }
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
    String? wsBaseUrlOverride,
    String? authTokenOverride,
  }) async {
    if (_running) await stop(notify: false);
    _mode = ArcadeMultiplayerMode.online;
    _lastError = null;
    _game = game;
    _console = console;
    _hostName = hostName.trim().isEmpty ? 'Jugador 1' : hostName.trim();
    _onInput = onInput;
    _onPlayerDisconnected = onPlayerDisconnected;
    _onMirrorNeedChanged = onMirrorNeedChanged;
    _onlinePlayers.clear();

    final base = Uri.parse(wsBaseUrlOverride ?? kArcadeOnlineWsUrl);
    final uri = base.replace(
      queryParameters: {
        'role': 'host',
        'console': console.id,
        'consoleName': console.shortName,
        'game': game.title,
        'name': _hostName,
      },
    );
    final headers =
        await _buildOnlineAuthHeaders(tokenOverride: authTokenOverride);

    final hostedCompleter = Completer<bool>();
    try {
      try {
        _onlineSocket = await _connectDirectWebSocket(
          uri,
          headers: headers,
          isLan: false,
          timeout: const Duration(seconds: 8),
        );
      } catch (firstErr) {
        if (authTokenOverride == null && firstErr.toString().contains('401')) {
          final freshHeaders = await _buildOnlineAuthHeaders(forceRefresh: true);
          _onlineSocket = await _connectDirectWebSocket(
            uri,
            headers: freshHeaders,
            isLan: false,
            timeout: const Duration(seconds: 8),
          );
        } else {
          rethrow;
        }
      }

      _onlineSocket!.listen(
        (raw) {
          if (raw is! String) return;
          try {
            final msg = jsonDecode(raw);
            if (msg is! Map) return;
            final t = msg['t'];
            if (t == 'hosted') {
              _code = (msg['code'] ?? '').toString().trim().toUpperCase();
              _running = _code.isNotEmpty;
              if (!hostedCompleter.isCompleted) {
                hostedCompleter.complete(_running);
              }
              _safeNotify();
            } else if (t == 'join') {
              final slot = (msg['slot'] as num?)?.toInt() ?? 1;
              final name = (msg['name'] ?? 'Jugador ${slot + 1}').toString();
              _onlinePlayers[slot] = ArcadeConnectedPlayer(
                slot: slot,
                name: name,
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
                _onlinePlayers[slot] = ArcadeConnectedPlayer(
                  slot: cur.slot,
                  name: cur.name,
                  mirrorEnabled: on,
                  connectedAt: cur.connectedAt,
                );
              }
              _syncMirrorNeed();
              _safeNotify();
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
          if (_running && isOnline) {
            _lastError ??= 'Se perdió la conexión con el servidor en línea';
            unawaited(stop());
          }
        },
        onError: (_) {
          if (!hostedCompleter.isCompleted) {
            hostedCompleter.complete(false);
          }
          if (_running && isOnline) {
            _lastError ??= 'Error de red en la sala en línea';
            unawaited(stop());
          }
        },
        cancelOnError: true,
      );

      final ok = await hostedCompleter.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => false,
      );
      if (!ok) {
        _lastError ??= 'El servidor en línea no respondió (verifica tu conexión)';
        await stop(notify: true);
        return false;
      }

      _onlinePingTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        if (_onlineSocket?.readyState == WebSocket.open) {
          _onlineSocket!.add(jsonEncode({
            't': 'ping',
            'ts': DateTime.now().millisecondsSinceEpoch,
          }));
        }
      });
      return true;
    } catch (e) {
      debugPrint('[ArcadeMP] Online host error: $e');
      _lastError = _humanizeOnlineWsError(
        e,
        fallback: 'No se pudo conectar al servidor en línea (api.inutix.com)',
      );
      await stop(notify: true);
      return false;
    }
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

  /// Envía un fotograma JPEG ligero únicamente a los invitados con espejo activo.
  void broadcastMirrorFrame(String base64Jpeg) {
    if (!_running || !hasMirrorSubscribers || base64Jpeg.isEmpty) return;
    final payload = jsonEncode({'t': 'frame', 'd': base64Jpeg});
    if (isOnline) {
      try {
        if (_onlineSocket?.readyState == WebSocket.open) {
          _onlineSocket!.add(payload);
        }
      } catch (_) {}
      return;
    }
    for (final g in _guests.values) {
      if (!g.mirrorEnabled) continue;
      try {
        if (g.socket.readyState == WebSocket.open) {
          g.socket.add(payload);
        }
      } catch (_) {}
    }
  }

  Future<void> stop({bool notify = true}) async {
    _running = false;
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _onlinePingTimer?.cancel();
    _onlinePingTimer = null;
    try {
      _udpSocket?.close();
    } catch (_) {}
    _udpSocket = null;
    final onlineSock = _onlineSocket;
    _onlineSocket = null;
    try {
      await onlineSock?.close();
    } catch (_) {}
    final onlineSlots = _onlinePlayers.keys.toList();
    _onlinePlayers.clear();
    for (final s in onlineSlots) {
      _onPlayerDisconnected?.call(s);
    }
    final slots = _guests.keys.toList();
    for (final s in slots) {
      _removeGuest(s);
    }
    try {
      await _httpServer?.close(force: true);
    } catch (_) {}
    _httpServer = null;
    _lastMirrorNeeded = false;
    if (notify) _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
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

/// Cliente Multijugador (Jugador 2 / 3 / 4) que convierte cualquier celular en
/// un Mando Inalámbrico Pro con opción de pantalla espejo en vivo.
class ArcadeMultiplayerClient extends ChangeNotifier {
  WebSocket? _socket;
  Timer? _pingTimer;
  final Map<int, int> _lastSentValues = {};

  bool _connected = false;
  bool _disposed = false;
  int _playerSlot = 1;
  String _gameTitle = '';
  String _consoleId = 'snes';
  String _consoleName = 'SNES';
  String _hostName = '';
  int _latencyMs = 0;
  bool _mirrorEnabled = false;
  String? _disconnectReason;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  /// Fotograma JPEG más reciente en modo Pantalla Espejo (cero rebuilds globales).
  final ValueNotifier<Uint8List?> mirrorFrameNotifier =
      ValueNotifier<Uint8List?>(null);

  bool get isConnected => _connected;
  int get playerSlot => _playerSlot;
  int get playerNumber => _playerSlot + 1;
  String get gameTitle => _gameTitle;
  String get consoleId => _consoleId;
  String get consoleName => _consoleName;
  String get hostName => _hostName;
  int get latencyMs => _latencyMs;
  bool get mirrorEnabled => _mirrorEnabled;
  String? get disconnectReason => _disconnectReason;

  Future<bool> connect({
    required String host,
    required int port,
    required String code,
    required String playerName,
  }) async {
    final cleanName = playerName.trim().isEmpty ? 'Jugador' : playerName.trim();
    final uri = Uri(
      scheme: 'ws',
      host: host.trim(),
      port: port,
      path: '/ws',
      queryParameters: {
        'code': code.trim(),
        'name': cleanName,
      },
    );
    return _connectSocket(
      uri: uri,
      headers: const {},
      isLan: true,
      autoMirror: false,
      errorFallback: 'No se pudo conectar (revisa Wi-Fi y código)',
    );
  }

  /// Se une a una sala **En Línea (Internet)** solo con el código de 6 letras,
  /// activando automáticamente Pantalla Espejo en vivo.
  Future<bool> connectOnline({
    required String code,
    required String playerName,
    bool autoMirror = true,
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
    final base = Uri.parse(wsBaseUrlOverride ?? kArcadeOnlineWsUrl);
    final uri = base.replace(
      queryParameters: {
        'role': 'guest',
        'code': cleanCode,
        'name': cleanName,
      },
    );
    final headers = await ArcadeMultiplayerHost._buildOnlineAuthHeaders(
      tokenOverride: authTokenOverride,
    );
    return _connectSocket(
      uri: uri,
      headers: headers,
      isLan: false,
      autoMirror: autoMirror,
      allowAuthRefreshRetry: authTokenOverride == null,
      errorFallback: 'Sala no encontrada o cerrada (revisa el código)',
    );
  }

  Future<bool> _connectSocket({
    required Uri uri,
    required Map<String, dynamic> headers,
    required bool isLan,
    required bool autoMirror,
    bool allowAuthRefreshRetry = false,
    required String errorFallback,
  }) async {
    await disconnect();
    _disconnectReason = null;

    final welcomeCompleter = Completer<bool>();
    try {
      try {
        _socket = await _connectDirectWebSocket(
          uri,
          headers: headers,
          isLan: isLan,
          timeout: const Duration(seconds: 8),
        );
      } catch (firstErr) {
        if (!isLan &&
            allowAuthRefreshRetry &&
            firstErr.toString().contains('401')) {
          final freshHeaders =
              await ArcadeMultiplayerHost._buildOnlineAuthHeaders(
            forceRefresh: true,
          );
          _socket = await _connectDirectWebSocket(
            uri,
            headers: freshHeaders,
            isLan: false,
            timeout: const Duration(seconds: 8),
          );
        } else {
          rethrow;
        }
      }
      _socket!.listen(
        (raw) {
          if (raw is! String) return;
          try {
            final msg = jsonDecode(raw);
            if (msg is! Map) return;
            final type = msg['t'];
            if (type == 'welcome') {
              _connected = true;
              _playerSlot = (msg['slot'] as num?)?.toInt() ?? 1;
              _gameTitle = (msg['gameTitle'] ?? '').toString();
              _consoleId = (msg['consoleId'] ?? 'snes').toString();
              _consoleName = (msg['consoleName'] ?? 'SNES').toString();
              _hostName = (msg['hostName'] ?? 'Anfitrión').toString();
              if (!welcomeCompleter.isCompleted) {
                welcomeCompleter.complete(true);
              }
              _safeNotify();
            } else if (type == 'pong') {
              final sentTs = (msg['ts'] as num?)?.toInt();
              if (sentTs != null) {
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
              }
            } else if (type == 'kicked') {
              _disconnectReason = 'El anfitrión cerró tu conexión';
              unawaited(disconnect(keepReason: true));
            } else if (type == 'closed') {
              _disconnectReason = 'El anfitrión cerró la sala';
              unawaited(disconnect(keepReason: true));
            }
          } catch (_) {}
        },
        onDone: () {
          if (!welcomeCompleter.isCompleted) {
            welcomeCompleter.complete(false);
          }
          if (_connected) {
            _disconnectReason ??= 'Partida finalizada por el anfitrión';
            _connected = false;
            _pingTimer?.cancel();
            _safeNotify();
          }
        },
        onError: (_) {
          if (!welcomeCompleter.isCompleted) {
            welcomeCompleter.complete(false);
          }
          _disconnectReason ??= 'Se perdió la conexión con la sala';
          _connected = false;
          _pingTimer?.cancel();
          _safeNotify();
        },
        cancelOnError: true,
      );

      final ok = await welcomeCompleter.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => false,
      );
      if (!ok) {
        _disconnectReason ??= errorFallback;
        await disconnect(keepReason: true);
        return false;
      }

      if (autoMirror) {
        setMirrorEnabled(true);
      }

      _pingTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        if (_socket?.readyState == WebSocket.open) {
          _socket!.add(jsonEncode({
            't': 'ping',
            'ts': DateTime.now().millisecondsSinceEpoch,
          }));
        }
      });
      return true;
    } catch (e) {
      debugPrint('[ArcadeMP] Client connect error: $e');
      _disconnectReason = isLan
          ? errorFallback
          : _humanizeOnlineWsError(e, fallback: errorFallback);
      await disconnect(keepReason: true);
      return false;
    }
  }

  /// Envía un lote de entradas deduplicadas al anfitrión (<8 ms en Wi-Fi LAN).
  void sendInputBatch(List<List<int>> batch) {
    final sock = _socket;
    if (!_connected || sock == null || sock.readyState != WebSocket.open) {
      return;
    }
    final filtered = <List<int>>[];
    for (final pair in batch) {
      if (pair.length < 2) continue;
      final idx = pair[0];
      final val = pair[1];
      final prev = _lastSentValues[idx];
      if (prev == val) continue;
      // Evita ruido mínimo en ejes analógicos (16..23)
      if (idx >= 16 && prev != null && val != 0 && (prev - val).abs() < 1600) {
        continue;
      }
      _lastSentValues[idx] = val;
      filtered.add([idx, val]);
    }
    if (filtered.isEmpty) return;
    try {
      sock.add(jsonEncode({'t': 'in', 'b': filtered}));
    } catch (_) {}
  }

  void setMirrorEnabled(bool enabled) {
    if (_mirrorEnabled == enabled) return;
    _mirrorEnabled = enabled;
    if (!enabled) {
      mirrorFrameNotifier.value = null;
    }
    if (_socket?.readyState == WebSocket.open) {
      try {
        _socket!.add(jsonEncode({'t': 'mirror', 'on': enabled}));
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> disconnect({bool keepReason = false, bool notify = true}) async {
    _pingTimer?.cancel();
    _pingTimer = null;
    _connected = false;
    _mirrorEnabled = false;
    _lastSentValues.clear();
    if (!_disposed) {
      mirrorFrameNotifier.value = null;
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
    unawaited(disconnect(notify: false));
    mirrorFrameNotifier.dispose();
    super.dispose();
  }
}
