import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/models.dart';
import 'coalesced_cloud_writer.dart';
import 'firebase_auth_service.dart';
import 'firebase_config.dart';
import 'firebase_firestore_service.dart';
import 'network_config_service.dart';
import 'tv_daily_usage_service.dart';
import 'tv_mode_service.dart';

/// Estado en vivo publicado por la Smart TV para que el celular actúe como
/// control remoto (estilo Spotify Connect / YouTube TV).
@immutable
class TvPlaybackState {
  final bool online;
  final String tvDeviceId;
  final String tvName;
  final String lanHost;
  final bool isPlaying;
  final String title;
  final String subtitle;
  final String poster;
  final bool isLive;
  final int positionSec;
  final int durationSec;
  final int volume;
  final int episodeIndex;
  final int episodeCount;
  final double speed;
  final DateTime? updatedAt;

  const TvPlaybackState({
    this.online = false,
    this.tvDeviceId = '',
    this.tvName = 'Mi Smart TV',
    this.lanHost = '',
    this.isPlaying = false,
    this.title = '',
    this.subtitle = '',
    this.poster = '',
    this.isLive = false,
    this.positionSec = 0,
    this.durationSec = 0,
    this.volume = 100,
    this.episodeIndex = 0,
    this.episodeCount = 0,
    this.speed = 1.0,
    this.updatedAt,
  });

  TvPlaybackState copyWith({
    bool? online,
    String? tvDeviceId,
    String? tvName,
    String? lanHost,
    bool? isPlaying,
    String? title,
    String? subtitle,
    String? poster,
    bool? isLive,
    int? positionSec,
    int? durationSec,
    int? volume,
    int? episodeIndex,
    int? episodeCount,
    double? speed,
    DateTime? updatedAt,
  }) {
    return TvPlaybackState(
      online: online ?? this.online,
      tvDeviceId: tvDeviceId ?? this.tvDeviceId,
      tvName: tvName ?? this.tvName,
      lanHost: lanHost ?? this.lanHost,
      isPlaying: isPlaying ?? this.isPlaying,
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      poster: poster ?? this.poster,
      isLive: isLive ?? this.isLive,
      positionSec: positionSec ?? this.positionSec,
      durationSec: durationSec ?? this.durationSec,
      volume: volume ?? this.volume,
      episodeIndex: episodeIndex ?? this.episodeIndex,
      episodeCount: episodeCount ?? this.episodeCount,
      speed: speed ?? this.speed,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  /// Se considera conectada si reportó presencia en línea dentro de los últimos
  /// 180 segundos (tolerancia para desfases de reloj entre celular y Smart TV Box).
  bool get isReachable {
    if (!online || updatedAt == null) return false;
    final diffSec = DateTime.now().difference(updatedAt!).inSeconds.abs();
    return diffSec <= 180;
  }

  bool get hasActiveMedia => title.isNotEmpty;

  double get progressFraction {
    if (isLive || durationSec <= 0) return 0;
    return (positionSec / durationSec).clamp(0.0, 1.0);
  }

  Map<String, dynamic> toFirestore() => {
        'online': online,
        'tvDeviceId': tvDeviceId,
        'tvName': tvName,
        'lanHost': lanHost,
        'isPlaying': isPlaying,
        'title': title,
        'subtitle': subtitle,
        'poster': poster,
        'isLive': isLive,
        'positionSec': positionSec,
        'durationSec': durationSec,
        'volume': volume,
        'episodeIndex': episodeIndex,
        'episodeCount': episodeCount,
        'speed': speed,
        'updatedAt': DateTime.now(),
      };

  factory TvPlaybackState.fromFirestore(Map<String, dynamic> data) {
    final rawUpdated = data['updatedAt'];
    final updated = rawUpdated is DateTime
        ? rawUpdated
        : (rawUpdated != null
            ? DateTime.tryParse(rawUpdated.toString())
            : null);
    return TvPlaybackState(
      online: (data['online'] as bool?) ?? false,
      tvDeviceId: (data['tvDeviceId'] ?? '').toString(),
      tvName: (data['tvName'] ?? 'Mi Smart TV').toString(),
      lanHost: (data['lanHost'] ?? '').toString(),
      isPlaying: (data['isPlaying'] as bool?) ?? false,
      title: (data['title'] ?? '').toString(),
      subtitle: (data['subtitle'] ?? '').toString(),
      poster: (data['poster'] ?? '').toString(),
      isLive: (data['isLive'] as bool?) ?? false,
      positionSec: (data['positionSec'] as num?)?.toInt() ?? 0,
      durationSec: (data['durationSec'] as num?)?.toInt() ?? 0,
      volume: (data['volume'] as num?)?.toInt() ?? 100,
      episodeIndex: (data['episodeIndex'] as num?)?.toInt() ?? 0,
      episodeCount: (data['episodeCount'] as num?)?.toInt() ?? 0,
      speed: (data['speed'] as num?)?.toDouble() ?? 1.0,
      updatedAt: updated,
    );
  }
}

/// Orden enviada desde el celular hacia la Smart TV.
@immutable
class TvRemoteCommand {
  final String commandId;
  final String action;
  final Map<String, dynamic> payload;
  final DateTime createdAt;

  const TvRemoteCommand({
    required this.commandId,
    required this.action,
    required this.payload,
    required this.createdAt,
  });

  bool get isFresh =>
      DateTime.now().difference(createdAt).inSeconds.abs() <= 45;

  Map<String, dynamic> toFirestore() => {
        'commandId': commandId,
        'action': action,
        'payloadJson': jsonEncode(payload),
        'createdAt': createdAt,
      };

  static TvRemoteCommand? fromFirestore(Map<String, dynamic> data) {
    final id = (data['commandId'] ?? '').toString();
    final action = (data['action'] ?? '').toString();
    if (id.isEmpty || action.isEmpty) return null;
    Map<String, dynamic> payload = {};
    final rawPayload = data['payloadJson']?.toString() ?? '';
    if (rawPayload.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawPayload);
        if (decoded is Map<String, dynamic>) payload = decoded;
      } catch (_) {}
    }
    final rawTs = data['createdAt'];
    final ts = rawTs is DateTime
        ? rawTs
        : (rawTs != null
            ? DateTime.tryParse(rawTs.toString()) ?? DateTime.now()
            : DateTime.now());
    return TvRemoteCommand(
      commandId: id,
      action: action,
      payload: payload,
      createdAt: ts,
    );
  }
}

/// Servicio bidireccional "InútilTV Connect" (Celular ↔ Smart TV) con doble enlace:
/// 1. Enlace Directo LAN Ultra-Rápido (HTTP en 38443 / UDP en 38444): latencia <5ms
///    y cero dependencia de Firestore cuando ambos están en la misma red WiFi.
/// 2. Enlace Cloud Firestore: respaldo automático fuera del hogar o redes corporativas.
class TvRemoteService extends ChangeNotifier with WidgetsBindingObserver {
  TvRemoteService._() {
    NetworkConfigService.instance.registerHttpClientResetter(
      'tv_remote',
      resetHttpClient,
    );
    NetworkConfigService.instance.addTransportHandoffListener(_onNetHandoff);
  }
  static final TvRemoteService instance = TvRemoteService._();

  Timer? _handoffDiscoverTimer;

  void _onNetHandoff(NetworkTransport from, NetworkTransport to) {
    _resetLanHttpClient();
    _handoffDiscoverTimer?.cancel();
    _handoffDiscoverTimer = null;
    if (to == NetworkTransport.cellular) {
      // Al pasar a datos móviles limpiamos el host LAN privado para no emitir
      // SYN-SENT inútiles hacia 192.168.x.x sobre CGNAT celular.
      _targetTvLanHost = null;
      _consecutiveLanFailures = 0;
    } else if (to == NetworkTransport.wifi || to == NetworkTransport.ethernet) {
      if (_started && !TvModeService.instance.isTv) {
        // Espera breve para que Android termine la ruta IPv4/DHCP de Wi-Fi
        // antes de emitir el broadcast UDP LAN (evita errno 101 transitorio).
        _handoffDiscoverTimer = Timer(const Duration(milliseconds: 1200), () {
          _handoffDiscoverTimer = null;
          if (_started && !NetworkConfigService.instance.isCellular) {
            unawaited(discoverTvLan());
          }
        });
      }
    }
  }

  static const _uuid = Uuid();
  static const int lanHttpPort = 38443;
  static const int lanUdpPort = 38444;
  static const String lanAccountHeader = 'x-inutil-account';
  static const String _prefTvLanHostPrefix = 'inutil_tv_lan_host_';
  static const String _legacyPrefTvLanHostKey = 'inutil_tv_lan_host';

  /// Deriva un token determinista por cuenta (SHA-256 truncado a 128 bits)
  /// para autenticar el enlace LAN (HTTP y UDP) sin exponer el UID crudo
  /// ni permitir que otra cuenta en la misma red Wi-Fi controle la TV.
  static String accountTokenForUid(String uid) {
    final digest = crypto.sha256.convert(utf8.encode('inutiltv-lan-v1:$uid'));
    return digest.toString().substring(0, 32);
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length || a.isEmpty) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static String _lanHostPrefKeyFor(String uid) => '$_prefTvLanHostPrefix$uid';

  /// Evalúa un paquete UDP `INUTIL_TV_DISCOVER|<token>` y devuelve la respuesta
  /// solo si pertenece exactamente a la misma cuenta autenticada en la TV.
  @visibleForTesting
  String? buildUdpDiscoveryReplyForMessage(String rawMessage) {
    final myToken = _accountToken;
    if (myToken == null) return null;
    final trimmed = rawMessage.trim();
    if (!trimmed.startsWith('INUTIL_TV_DISCOVER|')) return null;
    final parts = trimmed.split('|');
    if (parts.length < 2) return null;
    final reqToken = parts[1].trim();
    if (!_constantTimeEquals(reqToken, myToken)) return null;
    return 'INUTIL_TV_ONLINE|$lanHttpPort|${_tvState.tvName}|${_tvState.tvDeviceId}|$myToken';
  }

  Timer? _tvHeartbeatTimer;
  Timer? _tvCommandPollTimer;
  Timer? _mobilePollTimer;

  /// Re-sonda del relay: a lo sumo una cada [_relayReprobeInterval] para no
  /// gastar handshakes de más. Va colgada del tick de 1.5 s que ya existe
  /// (`_tvCommandPollTimer`), no de un `Timer` nuevo.
  static const Duration _relayReprobeInterval = Duration(seconds: 45);
  DateTime _lastRelayReprobe = DateTime.fromMillisecondsSinceEpoch(0);

  /// Decisión pura del intervalo, expuesta para pruebas: dentro de la ventana
  /// no se gasta otro handshake, así que dos ticks seguidos son una sola sonda.
  @visibleForTesting
  static bool reprobeDue({
    required DateTime last,
    required DateTime now,
  }) =>
      now.difference(last) >= _relayReprobeInterval;

  bool _pollingCommand = false;
  bool _pollingState = false;
  bool _discoveringLan = false;
  static const int _maxHandledCommandIds = 128;
  final Set<String> _handledCommandIds = <String>{};
  String _lastCloudCommandId = '';
  DateTime _tvReceiverStartedAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _consecutiveLanFailures = 0;
  bool _started = false;
  String? _activeUid;

  HttpServer? _lanHttpServer;
  RawDatagramSocket? _lanUdpSocket;
  HttpClient? _lanClient;
  DateTime? _lastFirestore429Time;
  String? _localTvIp;
  String? get localTvIp => _localTvIp;

  /// Cliente HTTP dedicado al enlace LAN directo (keep-alive + siempre DIRECT,
  /// jamás interceptado por proxy del sistema ni VPN).
  HttpClient get _lanHttpClient {
    final existing = _lanClient;
    if (existing != null) return existing;
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 2;
    c.findProxy = (_) => 'DIRECT';
    _lanClient = c;
    return c;
  }

  /// Cierra sockets LAN keep-alive obsoletos (handoff de red o error).
  void resetHttpClient() => _resetLanHttpClient();

  void _resetLanHttpClient() {
    final c = _lanClient;
    _lanClient = null;
    try {
      c?.close(force: true);
    } catch (_) {}
  }

  /// Determina si un comando recibido por la TV debe ejecutarse, evitando
  /// cualquier re-ejecución fantasma entre LAN y Firestore.
  @visibleForTesting
  bool tryAcceptCommand(TvRemoteCommand cmd, {required bool fromCloud}) {
    if (cmd.commandId.isEmpty || cmd.action.isEmpty) return false;
    if (_handledCommandIds.contains(cmd.commandId)) {
      if (fromCloud) _lastCloudCommandId = cmd.commandId;
      return false;
    }
    if (fromCloud) {
      if (cmd.commandId == _lastCloudCommandId) return false;
      if (!cmd.isFresh) {
        _lastCloudCommandId = cmd.commandId;
        _rememberHandledCommand(cmd.commandId);
        return false;
      }
      if (_tvReceiverStartedAt.millisecondsSinceEpoch > 0 &&
          cmd.createdAt.isBefore(
            _tvReceiverStartedAt.subtract(const Duration(seconds: 5)),
          )) {
        _lastCloudCommandId = cmd.commandId;
        _rememberHandledCommand(cmd.commandId);
        return false;
      }
      _lastCloudCommandId = cmd.commandId;
    }
    _rememberHandledCommand(cmd.commandId);
    return true;
  }

  void _rememberHandledCommand(String commandId) {
    _handledCommandIds.add(commandId);
    while (_handledCommandIds.length > _maxHandledCommandIds) {
      _handledCommandIds.remove(_handledCommandIds.first);
    }
  }

  @visibleForTesting
  void resetCommandDedupeForTest({DateTime? startedAt}) {
    _handledCommandIds.clear();
    _lastCloudCommandId = '';
    _tvReceiverStartedAt = startedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// Prefijos de interfaces celulares/túnel que NUNCA deben tratarse como LAN
  /// doméstica (las operadoras asignan rangos `10.*`/`172.*` y barrerlos causa
  /// tormentas de TCP SYN sobre el CGNAT).
  static bool isExcludedCellularOrTunnelInterface(String name) {
    final iface = name.trim().toLowerCase();
    return iface.startsWith('rmnet') ||
        iface.startsWith('v4-rmnet') ||
        iface.startsWith('r_rmnet') ||
        iface.startsWith('ccmni') ||
        iface.startsWith('pdp') ||
        iface.startsWith('wwan') ||
        iface.startsWith('tun') ||
        iface.startsWith('tap') ||
        iface.startsWith('ppp') ||
        iface.startsWith('clat') ||
        iface.startsWith('v4-clat') ||
        iface.startsWith('epdg') ||
        iface.startsWith('seth') ||
        iface.startsWith('p2p') ||
        iface.startsWith('dummy') ||
        iface.startsWith('docker') ||
        iface.startsWith('virbr') ||
        iface.startsWith('lo');
  }

  /// Elige la mejor IPv4 LAN privada (priorizando Wi-Fi / Ethernet sobre
  /// interfaces virtuales, túneles VPN o datos móviles).
  @visibleForTesting
  static String? pickBestLanIpv4(
    List<({String name, String address})> candidates,
  ) {
    String? best;
    var bestScore = -1;
    for (final c in candidates) {
      final ip = c.address.trim();
      if (ip.isEmpty ||
          ip.startsWith('127.') ||
          ip.startsWith('169.254.') ||
          ip == '10.0.2.2' ||
          ip.startsWith('10.0.2.')) {
        continue;
      }
      final iface = c.name.toLowerCase();
      if (isExcludedCellularOrTunnelInterface(iface)) {
        continue;
      }
      final parts = ip.split('.');
      if (parts.length != 4) continue;
      final a = int.tryParse(parts[0]) ?? -1;
      final b = int.tryParse(parts[1]) ?? -1;
      final isPrivate192 = a == 192 && b == 168;
      final isPrivate10 = a == 10;
      final isPrivate172 = a == 172 && b >= 16 && b <= 31;
      if (!isPrivate192 && !isPrivate10 && !isPrivate172) continue;

      var score = isPrivate192 ? 30 : (isPrivate10 ? 20 : 10);
      if (iface.startsWith('wlan') ||
          iface.startsWith('wifi') ||
          iface.startsWith('en0')) {
        score += 100;
      } else if (iface.startsWith('eth') || iface.startsWith('en')) {
        score += 90;
      }
      if (score > bestScore) {
        bestScore = score;
        best = ip;
      }
    }
    return best;
  }

  String? _targetTvLanHost;
  String? get targetTvLanHost => _targetTvLanHost;

  static const String _prefPlayOnTvKey = 'inutil_tv_play_on_tv';
  bool _playOnTv = false;

  /// Indica si la reproducción multimedia se redirige persistentemente a la TV.
  bool get playOnTv => _playOnTv && isTvOnline;

  Future<void> setPlayOnTv(bool value) async {
    final wasOnTv = _playOnTv;
    _playOnTv = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefPlayOnTvKey, value);
    } catch (_) {}

    // Si el usuario cambió el destino a "Móvil", pausamos la TV de inmediato para evitar que siga sonando
    if (wasOnTv && !value && isTvOnline) {
      unawaited(sendPause());
    }
  }

  Future<void> togglePlayOnTv() => setPlayOnTv(!_playOnTv);

  Future<void> loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _playOnTv = prefs.getBool(_prefPlayOnTvKey) ?? false;
      notifyListeners();
    } catch (_) {}
  }

  @visibleForTesting
  bool disableLanDiscoveryForTest = false;

  TvPlaybackState _tvState = const TvPlaybackState();
  TvPlaybackState get tvState => _tvState;
  bool get isTvOnline => _tvState.isReachable;

  // Callbacks registrados por la Smart TV
  void Function(TvRemoteCommand cmd)? _launchHandler;
  void Function(TvRemoteCommand cmd)? _activePlayerHandler;
  bool _activePlayerExclusiveDpad = false;
  void Function(TvRemoteCommand cmd)? _systemNavigationHandler;

  @visibleForTesting
  String? uidOverrideForTest;

  String? get _uid =>
      uidOverrideForTest ?? InutilAuthService.instance.currentUser?.uid;

  String? get _accountToken {
    final uid = _uid;
    if (uid == null || uid.isEmpty) return null;
    return accountTokenForUid(uid);
  }

  /// Sincroniza el estado en memoria con la cuenta activa. Si el usuario cambió
  /// de cuenta o cerró sesión, descarta de inmediato cualquier TV LAN en caché.
  void _syncAccountScope() {
    final currentUid = _uid;
    if (currentUid == _activeUid) return;
    _activeUid = currentUid;
    _targetTvLanHost = null;
    _tvState = const TvPlaybackState();
    _playOnTv = false;
    notifyListeners();
  }

  void _onAuthChanged() {
    final currentUid = _uid;
    if (currentUid == _activeUid) return;
    if (currentUid == null || currentUid.isEmpty) {
      stop();
    } else {
      _syncAccountScope();
      if (_started && !TvModeService.instance.isTv) {
        unawaited(discoverTvLan().then((_) => refreshTvStateNow()));
      }
    }
  }

  void registerTvLaunchHandler(void Function(TvRemoteCommand cmd)? handler) {
    _launchHandler = handler;
  }

  void registerActivePlayerHandler(
    void Function(TvRemoteCommand cmd)? handler, {
    bool exclusiveDpad = false,
  }) {
    _activePlayerHandler = handler;
    _activePlayerExclusiveDpad = handler != null && exclusiveDpad;
  }

  /// Quita el handler del reproductor **solo** si sigue siendo el de [handler].
  ///
  /// Al lanzar contenido desde el celular se hace `popUntil(isFirst)` + `push`
  /// de un `PlayerScreen` nuevo: el `dispose()` del reproductor viejo corre
  /// DESPUÉS del `initState()` del nuevo (la transición inversa termina ~300 ms
  /// tarde). Sin esta comprobación el viejo borraba el registro del nuevo y el
  /// reproductor se quedaba sin handler: `stop`, `pause`, `play`, `seek` y
  /// `volume_delta` dejaban de responder en la TV.
  void unregisterActivePlayerHandler(
    void Function(TvRemoteCommand cmd)? handler,
  ) {
    if (identical(_activePlayerHandler, handler)) {
      _activePlayerHandler = null;
      _activePlayerExclusiveDpad = false;
    }
  }

  /// Permite comprobar en tests quién tiene registrado el reproductor.
  @visibleForTesting
  bool isPlayerHandlerRegisteredFor(void Function(TvRemoteCommand cmd) h) =>
      identical(_activePlayerHandler, h);

  void registerSystemNavigationHandler(
      void Function(TvRemoteCommand cmd)? handler) {
    _systemNavigationHandler = handler;
  }

  /// Inicia automáticamente el rol correspondiente (receptor en TV, mando en móvil).
  void start() {
    if (InutilAuthService.instance.isOnlineValidationDisabled) return;
    final uid = _uid;
    if (uid == null || uid.isEmpty) return;

    _syncAccountScope();
    if (_started) return;

    _started = true;
    InutilAuthService.instance.addListener(_onAuthChanged);
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}

    if (TvModeService.instance.isTv) {
      _startTvReceiver();
    } else {
      _startMobileWatcher();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!TvModeService.instance.isTv) {
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached ||
          state == AppLifecycleState.hidden) {
        _mobilePollTimer?.cancel();
        _mobilePollTimer = null;
        _handoffDiscoverTimer?.cancel();
        _handoffDiscoverTimer = null;
      } else if (state == AppLifecycleState.resumed && _started) {
        _startMobileWatcher();
      }
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _handleTvBackgrounded();
    } else if (state == AppLifecycleState.resumed) {
      _handleTvResumed();
    }
  }

  void _handleTvBackgrounded() {
    debugPrint(
        '🌙 [TvRemoteService] Smart TV app en pausa/fondo. Notificando estado OFFLINE...');
    // Cierre de sesión: momento de mandar el acumulado del día al relay. En Android
    // TV la app se mata sin avisar, así que el reporte se apoya en este hook.
    unawaited(TvDailyUsageService.instance.flush());
    _tvHeartbeatTimer?.cancel();
    _tvCommandPollTimer?.cancel();
    try {
      _lanHttpServer?.close(force: true);
    } catch (_) {}
    _lanHttpServer = null;
    try {
      _lanUdpSocket?.close();
    } catch (_) {}
    _lanUdpSocket = null;
    _resetLanHttpClient();
    _tvState = _tvState.copyWith(
      online: false,
      isPlaying: false,
      updatedAt: DateTime.now(),
    );
    unawaited(_publishTvState(_tvState, immediate: true));
  }

  void _handleTvResumed() {
    debugPrint(
        '☀️ [TvRemoteService] Smart TV app reanudada. Notificando estado ONLINE...');
    _startTvReceiver();
  }

  void stop() {
    _started = false;
    _handoffDiscoverTimer?.cancel();
    _handoffDiscoverTimer = null;
    _tvStateCloudWriter.cancel();
    InutilAuthService.instance.removeListener(_onAuthChanged);
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _tvHeartbeatTimer?.cancel();
    _tvCommandPollTimer?.cancel();
    _mobilePollTimer?.cancel();
    _tvHeartbeatTimer = null;
    _tvCommandPollTimer = null;
    _mobilePollTimer = null;
    try {
      _lanHttpServer?.close(force: true);
    } catch (_) {}
    _lanHttpServer = null;
    try {
      _lanUdpSocket?.close();
    } catch (_) {}
    _lanUdpSocket = null;
    _resetLanHttpClient();
    final previousUid = _uid;
    if (TvModeService.instance.isTv &&
        previousUid != null &&
        previousUid.isNotEmpty) {
      unawaited(
        _publishTvState(
          TvPlaybackState(
            online: false,
            tvDeviceId: InutilAuthService.instance.deviceId,
            tvName: 'Smart TV',
            updatedAt: DateTime.now(),
          ),
        ),
      );
    }
    _activeUid = null;
    _targetTvLanHost = null;
    _tvState = const TvPlaybackState();
    _playOnTv = false;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // 1. ROL SMART TV (servidor LAN local + publica presencia y ejecuta comandos)
  // ---------------------------------------------------------------------------
  void _startTvReceiver() {
    _tvReceiverStartedAt = DateTime.now();
    _tvState = TvPlaybackState(
      online: true,
      tvDeviceId: InutilAuthService.instance.deviceId,
      tvName: 'Smart TV',
      lanHost: _localTvIp ?? '',
      updatedAt: DateTime.now(),
    );
    // Inicia servidor LAN y publica inmediatamente con el lanHost real detectado
    // para que cualquier celular en cualquier router doméstico conecte <5ms.
    unawaited(_startLanServerAndPublish());

    _tvHeartbeatTimer?.cancel();
    _tvHeartbeatTimer = Timer.periodic(const Duration(seconds: 18), (_) {
      unawaited(_publishTvHeartbeat());
    });

    _tvCommandPollTimer?.cancel();
    _tvPollTickCount = 0;
    _tvCommandPollTimer =
        Timer.periodic(const Duration(milliseconds: 700), (_) {
      _maybeReprobeRelay();
      _tvPollTickCount++;
      final now = DateTime.now();
      final lanActive = _lastLanActivityAt != null &&
          now.difference(_lastLanActivityAt!) < const Duration(seconds: 20);
      final cloudActive = _lastCloudActivityAt != null &&
          now.difference(_lastCloudActivityAt!) < const Duration(seconds: 45);
      // Si el túnel LAN está activo, sondear nube solo cada ~7s (ahorra cuota
      // y evita interferir con LAN). Si el usuario controla vía nube (fuera de
      // casa o AP Isolation), sondear cada 700ms para respuesta ágil.
      final shouldPollCloud = lanActive
          ? (_tvPollTickCount % 10 == 0)
          : (cloudActive ? true : (_tvPollTickCount % 6 == 0));
      if (shouldPollCloud) {
        unawaited(_pollIncomingCommand());
      }
    });
  }

  Future<void> _startLanServerAndPublish() async {
    await _startLanServer();
    if (_localTvIp != null && _localTvIp!.isNotEmpty) {
      _tvState = _tvState.copyWith(
        lanHost: _localTvIp!,
        updatedAt: DateTime.now(),
      );
    }
    await _publishTvState(_tvState);
  }

  Future<void> _publishTvHeartbeat() async {
    if (_localTvIp == null || _localTvIp!.isEmpty) {
      await _detectLocalTvIp();
    }
    if (_localTvIp != null &&
        _localTvIp!.isNotEmpty &&
        _tvState.lanHost != _localTvIp) {
      _tvState = _tvState.copyWith(lanHost: _localTvIp!);
    }
    await _publishTvState(_tvState.copyWith(updatedAt: DateTime.now()));
  }

  DateTime? _lastLanActivityAt;
  DateTime? _lastCloudActivityAt;
  int _tvPollTickCount = 0;

  /// Re-sonda del relay, colgada del tick de 1.5 s que ya existe.
  ///
  /// El problema que cierra: [FirebaseConfig.markRelayUnreachable] latchea
  /// Google para TODA la sesión. Si `relay.py` se reinicia en el S7 (o el S7, o
  /// el WiFi) con la app abierta, los heartbeats de estado y los comandos
  /// regresan a Firebase real y siguen pagando la cuota de `users/{uid}/...`
  /// hasta que el usuario cierre y vuelva a abrir la app. Medido el 2026-11-20
  /// justo después de reiniciar el relay: 0 peticiones de las apps al relay en
  /// 3 minutos, mientras los writes aparecían escritos DIRECTO en Google.
  ///
  /// Va aquí y no en un `Timer` nuevo porque este tick ya existe y ya corre
  /// cuando la app está en primer plano. Y sondea sólo cuando
  /// [FirebaseConfig.relayRecoveryWorthy] (host horneado + declarado caído +
  /// este equipo sí tuvo relación con el relay), a lo sumo una vez cada
  /// [_relayReprobeInterval]. `zz-relay.sh` levanta el relay en ~10 s, así que
  /// la re-sonda lo encuentra y la puerta se apaga sola.
  void _maybeReprobeRelay() {
    if (!FirebaseConfig.relayRecoveryWorthy) return;
    final now = DateTime.now();
    if (!reprobeDue(last: _lastRelayReprobe, now: now)) return;
    _lastRelayReprobe = now;
    unawaited(
      FirebaseConfig.probeRelayReachability().then((ok) {
        if (!ok) return;
        debugPrint(
          'Relay del S7 recuperado en caliente: el estado y los comandos '
          'vuelven a pasar por el telefono y dejan de pagar cuota.',
        );
      }),
    );
  }

  /// Permite a las pruebas disparar la re-sonda tal cual la ejecuta el tick.
  @visibleForTesting
  void reprobeRelayForTest() => _maybeReprobeRelay();

  /// Reinicia el estado de la re-sonda (pruebas).
  @visibleForTesting
  void resetReprobeStateForTest() {
    _lastRelayReprobe = DateTime.fromMillisecondsSinceEpoch(0);
  }

  Future<void> _detectLocalTvIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      final candidates = <({String name, String address})>[
        for (final iface in interfaces)
          for (final addr in iface.addresses)
            if (!addr.isLoopback) (name: iface.name, address: addr.address),
      ];
      // Nunca caer a `candidates.first.address`: en datos móviles escogería una
      // interfaz celular (`rmnet*`, `ccmni*`, `pdp*`, `clat*`).
      _localTvIp = pickBestLanIpv4(candidates);
      debugPrint(
          '📍 [TvRemoteService] IP LAN de Smart TV detectada: $_localTvIp');
    } catch (_) {}
  }

  @visibleForTesting
  Future<int> startLanHttpServerForTest({int port = 0}) async {
    try {
      await _lanHttpServer?.close(force: true);
    } catch (_) {}
    _lanHttpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _lanHttpServer!.listen(_handleLanHttpRequest);
    return _lanHttpServer!.port;
  }

  @visibleForTesting
  Future<void> stopLanHttpServerForTest() async {
    try {
      await _lanHttpServer?.close(force: true);
    } catch (_) {}
    _lanHttpServer = null;
  }

  Future<void> _startLanServer() async {
    if (InutilAuthService.instance.isOnlineValidationDisabled) return;
    await _detectLocalTvIp();
    try {
      _lanHttpServer?.close(force: true);
      _lanHttpServer =
          await HttpServer.bind(InternetAddress.anyIPv4, lanHttpPort);
      debugPrint(
          '🚀 [TvRemoteService] Servidor LAN TV iniciado en puerto $lanHttpPort');
      _lanHttpServer!.listen(_handleLanHttpRequest, onError: (e) {
        debugPrint('⚠️ [TvRemoteService] Error en HttpServer LAN: $e');
      });
    } catch (e) {
      debugPrint('⚠️ [TvRemoteService] No se pudo iniciar HttpServer LAN: $e');
    }

    try {
      _lanUdpSocket?.close();
      _lanUdpSocket =
          await RawDatagramSocket.bind(InternetAddress.anyIPv4, lanUdpPort);
      _lanUdpSocket!.broadcastEnabled = true;
      _lanUdpSocket!.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final dg = _lanUdpSocket?.receive();
          if (dg != null) {
            try {
              final msg = utf8.decode(dg.data, allowMalformed: true).trim();
              final replyText = buildUdpDiscoveryReplyForMessage(msg);
              if (replyText != null) {
                _lanUdpSocket?.send(
                    utf8.encode(replyText), dg.address, dg.port);
                debugPrint(
                    '📡 [TvRemoteService] Descubrimiento UDP autenticado respondido a ${dg.address.address}:${dg.port}');
              }
            } catch (_) {}
          }
        }
      });
      debugPrint(
          '📡 [TvRemoteService] Socket UDP LAN listo en puerto $lanUdpPort');
    } catch (e) {
      debugPrint('⚠️ [TvRemoteService] No se pudo iniciar UDP LAN: $e');
    }
  }

  bool _isAuthorizedLanRequest(HttpRequest req, {String? bodyAccountToken}) {
    final expected = _accountToken;
    if (expected == null) return false;
    final provided = req.headers.value(lanAccountHeader)?.trim() ??
        req.uri.queryParameters['acct']?.trim() ??
        bodyAccountToken?.trim() ??
        '';
    return _constantTimeEquals(provided, expected);
  }

  Future<void> _rejectUnauthorizedLan(HttpRequest req) async {
    req.response.statusCode = HttpStatus.forbidden;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode({
      'ok': false,
      'error': 'account_mismatch',
    }));
    await req.response.close();
  }

  Future<void> _handleLanHttpRequest(HttpRequest req) async {
    req.response.headers.add('Access-Control-Allow-Origin', '*');
    req.response.headers
        .add('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    req.response.headers
        .add('Access-Control-Allow-Headers', 'Content-Type, X-Inutil-Account');

    if (req.method == 'OPTIONS') {
      req.response.statusCode = HttpStatus.ok;
      await req.response.close();
      return;
    }

    final path = req.uri.path;
    if (req.method == 'GET' && path == '/api/tv/ping') {
      if (!_isAuthorizedLanRequest(req)) {
        await _rejectUnauthorizedLan(req);
        return;
      }
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'ok': true,
        'name': _tvState.tvName,
        'deviceId': _tvState.tvDeviceId,
        'online': true,
        'accountToken': _accountToken,
      }));
      await req.response.close();
      return;
    }

    if (req.method == 'GET' && path == '/api/tv/state') {
      if (!_isAuthorizedLanRequest(req)) {
        await _rejectUnauthorizedLan(req);
        return;
      }
      req.response.headers.contentType = ContentType.json;
      final map = _tvState.toFirestore();
      _lastLanActivityAt = DateTime.now();
      map['updatedAt'] =
          (_tvState.updatedAt ?? DateTime.now()).toIso8601String();
      req.response.write(jsonEncode({
        'ok': true,
        'accountToken': _accountToken,
        'state': map,
      }));
      await req.response.close();
      return;
    }

    if (req.method == 'POST' && path == '/api/tv/command') {
      try {
        final bodyStr = await utf8.decoder.bind(req).join();
        final Map<String, dynamic> json =
            bodyStr.isNotEmpty ? jsonDecode(bodyStr) : {};
        if (!_isAuthorizedLanRequest(
          req,
          bodyAccountToken: json['accountToken']?.toString(),
        )) {
          await _rejectUnauthorizedLan(req);
          return;
        }
        final action = json['action']?.toString() ?? '';
        final payload = (json['payload'] as Map<String, dynamic>?) ?? {};
        final cmdId = json['commandId']?.toString() ?? _uuid.v4();

        if (action.isNotEmpty) {
          _lastLanActivityAt = DateTime.now();
          final cmd = TvRemoteCommand(
            commandId: cmdId,
            action: action,
            payload: payload,
            createdAt: DateTime.now(),
          );
          if (tryAcceptCommand(cmd, fromCloud: false)) {
            debugPrint(
                '⚡ [TvRemoteService] Comando LAN recibido en TV: $action (id: $cmdId)');
            dispatchCommandLocally(cmd);
          }
        }

        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'ok': true,
          'action': action,
          'commandId': cmdId,
        }));
      } catch (e) {
        req.response.statusCode = HttpStatus.badRequest;
        req.response.write(jsonEncode({'ok': false, 'error': e.toString()}));
      }
      await req.response.close();
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    req.response.write('Not Found');
    await req.response.close();
  }

  /// Reporta el estado actual del reproductor de la TV hacia el celular.
  Future<void> reportTvPlayback({
    required bool isPlaying,
    required String title,
    String subtitle = '',
    String poster = '',
    bool isLive = false,
    int positionSec = 0,
    int durationSec = 0,
    int volume = 100,
    int episodeIndex = 0,
    int episodeCount = 0,
    double speed = 1.0,
  }) async {
    if (!TvModeService.instance.isTv) return;
    _tvState = TvPlaybackState(
      online: true,
      tvDeviceId: InutilAuthService.instance.deviceId,
      tvName: 'Smart TV',
      lanHost: _localTvIp ?? _targetTvLanHost ?? '',
      isPlaying: isPlaying,
      title: title,
      subtitle: subtitle,
      poster: poster,
      isLive: isLive,
      positionSec: positionSec,
      durationSec: durationSec,
      volume: volume,
      episodeIndex: episodeIndex,
      episodeCount: episodeCount,
      speed: speed,
      updatedAt: DateTime.now(),
    );
    await _publishTvState(_tvState);
  }

  Future<void> clearTvPlayback() async {
    if (!TvModeService.instance.isTv) return;
    _tvState = TvPlaybackState(
      online: true,
      tvDeviceId: InutilAuthService.instance.deviceId,
      tvName: 'Smart TV',
      lanHost: _localTvIp ?? _targetTvLanHost ?? '',
      updatedAt: DateTime.now(),
    );
    await _publishTvState(_tvState);
  }

  late final CoalescedCloudWriter<TvPlaybackState> _tvStateCloudWriter =
      CoalescedCloudWriter<TvPlaybackState>(
    writer: _writeTvStateToFirestoreNow,
  );

  Future<void> _publishTvState(
    TvPlaybackState state, {
    bool immediate = false,
  }) async {
    if (immediate) {
      await _tvStateCloudWriter.flushNow(state);
    } else {
      _tvStateCloudWriter.schedule(state);
    }
  }

  Future<void> _writeTvStateToFirestoreNow(TvPlaybackState state) async {
    final uid = _uid;
    if (uid == null || uid.isEmpty) return;
    if (InutilAuthService.instance.isOnlineValidationDisabled) return;
    if (_lastFirestore429Time != null &&
        DateTime.now().difference(_lastFirestore429Time!).inSeconds < 60) {
      return;
    }
    try {
      final ok = await InutilFirestoreService.instance.setDocument(
        'users/$uid/tv_remote/state',
        state.toFirestore(),
        merge: false,
      );
      if (!ok) {
        _lastFirestore429Time = DateTime.now();
      }
    } catch (e) {
      final err = e.toString();
      if (err.contains('429') || err.contains('RESOURCE_EXHAUSTED')) {
        _lastFirestore429Time = DateTime.now();
        debugPrint(
            '⏳ [TvRemoteService] Firestore 429 en publishTvState. Pausando sincronización cloud 60s.');
      }
    }
  }

  Future<void> _pollIncomingCommand() async {
    if (_pollingCommand) return;
    final uid = _uid;
    if (uid == null || uid.isEmpty) return;
    if (_lastFirestore429Time != null &&
        DateTime.now().difference(_lastFirestore429Time!).inSeconds < 45) {
      return;
    }
    _pollingCommand = true;
    try {
      final doc = await InutilFirestoreService.instance
          .getDocument('users/$uid/tv_remote/command');
      if (doc == null) return;
      final cmd = TvRemoteCommand.fromFirestore(doc);
      if (cmd == null) return;
      if (!tryAcceptCommand(cmd, fromCloud: true)) return;
      _lastCloudActivityAt = DateTime.now();
      debugPrint(
          '📺 [TvRemoteService] Comando cloud recibido en TV: ${cmd.action} (id: ${cmd.commandId})');
      dispatchCommandLocally(cmd);
    } catch (e) {
      final err = e.toString();
      if (err.contains('429') || err.contains('RESOURCE_EXHAUSTED')) {
        _lastFirestore429Time = DateTime.now();
        debugPrint(
            '⏳ [TvRemoteService] Firestore 429 detectado. Pausando sondeo cloud por 45s (LAN activo).');
      } else {
        debugPrint('⚠️ [TvRemoteService] Error al recibir comando: $e');
      }
    } finally {
      _pollingCommand = false;
    }
  }

  static const _playerActions = {
    'toggle_play',
    'play',
    'pause',
    'seek_relative',
    'seek_absolute',
    'set_speed',
    'prev_episode',
    'next_episode',
    'volume_delta',
    'stop',
  };

  static const _playerNavActions = {
    'dpad_up',
    'dpad_down',
    'dpad_left',
    'dpad_right',
    'dpad_center',
    'select',
    'back',
  };

  /// Despacha un comando recibido hacia el handler de lanzamiento, reproductor o navegación.
  @visibleForTesting
  void dispatchCommandLocally(TvRemoteCommand cmd) {
    if (cmd.action == 'play_vod' || cmd.action == 'play_channel') {
      _launchHandler?.call(cmd);
    } else if (_activePlayerHandler != null &&
        (_playerActions.contains(cmd.action) ||
            cmd.action == 'back' ||
            cmd.action == 'stop' ||
            (_activePlayerExclusiveDpad &&
                _playerNavActions.contains(cmd.action)))) {
      _activePlayerHandler?.call(cmd);
    } else {
      if (!_activePlayerExclusiveDpad) {
        _activePlayerHandler?.call(cmd);
      }
      _systemNavigationHandler?.call(cmd);
    }
  }

  // ---------------------------------------------------------------------------
  // 2. ROL CELULAR (descubrimiento LAN + detecta TV + envía controles)
  // ---------------------------------------------------------------------------
  void _startMobileWatcher() {
    unawaited(loadPreferences());
    unawaited(discoverTvLan().then((_) => refreshTvStateNow()));
    _mobilePollTimer?.cancel();
    _mobilePollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(refreshTvStateNow());
    });
  }

  void setTargetTvLanHost(String? host) {
    _targetTvLanHost = host;
    notifyListeners();
  }

  Future<void> _clearCachedLanHost(String? uid) async {
    _targetTvLanHost = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_legacyPrefTvLanHostKey);
      if (uid != null && uid.isNotEmpty) {
        await prefs.remove(_lanHostPrefKeyFor(uid));
      }
    } catch (_) {}
  }

  Future<bool> _tryPromoteLanHost(
    String host, {
    required String uid,
    required String token,
    int timeoutMs = 1200,
  }) async {
    final clean = host.trim();
    if (clean.isEmpty) return false;
    if (!await _pingLanHost(clean, accountToken: token, timeoutMs: timeoutMs)) {
      return false;
    }
    _targetTvLanHost = clean;
    _consecutiveLanFailures = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lanHostPrefKeyFor(uid), clean);
    } catch (_) {}
    notifyListeners();
    return true;
  }

  Future<void> discoverTvLan({bool allowSubnetScan = false}) async {
    if (disableLanDiscoveryForTest) return;
    // PROHIBIDO en datos móviles: nada de broadcasts UDP, nada de 10.0.2.2,
    // nada de barridos /24 ni sondeos TCP a IPs privadas sobre CGNAT celular.
    if (NetworkConfigService.instance.isCellular) return;
    if (_discoveringLan) return;
    if (InutilAuthService.instance.isOnlineValidationDisabled) return;
    _syncAccountScope();
    final uid = _uid;
    final token = _accountToken;
    if (uid == null || uid.isEmpty || token == null) return;
    _discoveringLan = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Purgar clave heredada sin scope de cuenta para impedir cruces entre cuentas
      if (prefs.containsKey(_legacyPrefTvLanHostKey)) {
        await prefs.remove(_legacyPrefTvLanHostKey);
      }
      final prefKey = _lanHostPrefKeyFor(uid);

      // 1. Host en memoria o SharedPreferences (aislado por UID)
      final cachedHost = _targetTvLanHost ?? prefs.getString(prefKey);
      if (cachedHost != null && cachedHost.isNotEmpty) {
        if (await _tryPromoteLanHost(
          cachedHost,
          uid: uid,
          token: token,
          timeoutMs: 1100,
        )) {
          return;
        } else {
          // El host en caché ya no pertenece a esta cuenta o cambió de IP DHCP
          _targetTvLanHost = null;
          await prefs.remove(prefKey);
        }
      }

      // 2. Host LAN publicado por la propia Smart TV en Firestore/Relay
      //    (funciona en CUALQUIER router doméstico y CUALQUIER IP DHCP sin depender
      //    de UDP broadcast ni IPs fijas).
      var cloudHost = _tvState.lanHost.trim();
      if (cloudHost.isEmpty) {
        try {
          final doc = await InutilFirestoreService.instance
              .getDocument('users/$uid/tv_remote/state');
          if (doc != null) {
            final next = TvPlaybackState.fromFirestore(doc);
            cloudHost = next.lanHost.trim();
          }
        } catch (_) {}
      }
      if (cloudHost.isNotEmpty && cloudHost != cachedHost) {
        if (await _tryPromoteLanHost(
          cloudHost,
          uid: uid,
          token: token,
          timeoutMs: 1300,
        )) {
          debugPrint(
              '🎯 [TvRemoteService] TV descubierta vía lanHost publicado: $cloudHost');
          return;
        }
      }

      // 3. Descubrimiento por broadcast UDP autenticado por cuenta (3 ráfagas)
      //    Solo si existe una IPv4 LAN real (Wi-Fi/Ethernet); sin ella jamás
      //    emitimos broadcast a 255.255.255.255 (evita ENETUNREACH errno 101).
      String? activeLanIp;
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLinkLocal: false,
        );
        activeLanIp = pickBestLanIpv4([
          for (final iface in interfaces)
            for (final addr in iface.addresses)
              if (!addr.isLoopback) (name: iface.name, address: addr.address),
        ]);
      } catch (_) {}

      if (activeLanIp != null && !NetworkConfigService.instance.isCellular) {
        RawDatagramSocket? socket;
        Timer? retry1;
        Timer? retry2;
        try {
          socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
          socket.broadcastEnabled = true;
          final completer = Completer<String?>();

          socket.listen(
            (event) {
              if (event == RawSocketEvent.read) {
                final dg = socket?.receive();
                if (dg != null) {
                  final resp =
                      utf8.decode(dg.data, allowMalformed: true).trim();
                  final parts = resp.split('|');
                  if (parts.length >= 5 &&
                      parts[0] == 'INUTIL_TV_ONLINE' &&
                      _constantTimeEquals(parts[4].trim(), token)) {
                    final host = dg.address.address;
                    if (!completer.isCompleted) completer.complete(host);
                  }
                }
              }
            },
            onError: (_) {
              if (!completer.isCompleted) completer.complete(null);
            },
            cancelOnError: false,
          );

          final probeMsg = utf8.encode('INUTIL_TV_DISCOVER|$token');
          final bcastTargets = <InternetAddress>{
            InternetAddress('255.255.255.255'),
          };
          final parts = activeLanIp.split('.');
          if (parts.length == 4) {
            bcastTargets.add(
              InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255'),
            );
          }

          void sendBurst() {
            if (NetworkConfigService.instance.isCellular) return;
            for (final dst in bcastTargets) {
              try {
                socket?.send(probeMsg, dst, lanUdpPort);
              } catch (_) {}
            }
          }

          sendBurst();
          retry1 = Timer(const Duration(milliseconds: 250), () {
            if (!completer.isCompleted) sendBurst();
          });
          retry2 = Timer(const Duration(milliseconds: 550), () {
            if (!completer.isCompleted) sendBurst();
          });

          final foundHost = await completer.future.timeout(
            const Duration(milliseconds: 1100),
            onTimeout: () => null,
          );
          retry1.cancel();
          retry2.cancel();
          socket.close();
          socket = null;

          if (foundHost != null &&
              await _tryPromoteLanHost(
                foundHost,
                uid: uid,
                token: token,
                timeoutMs: 1100,
              )) {
            debugPrint(
                '🎯 [TvRemoteService] TV de la misma cuenta descubierta vía UDP: $foundHost');
            return;
          }
        } catch (e) {
          debugPrint('⚠️ [TvRemoteService] Error en broadcast UDP: $e');
        } finally {
          retry1?.cancel();
          retry2?.cancel();
          try {
            socket?.close();
          } catch (_) {}
        }
      }

      // 4. Barrido de subred LAN /24 (1..254): SOLO cuando el usuario abre el
      //    panel de control remoto o pulsa "Buscar TV" (`allowSubnetScan: true`)
      //    y jamás en el sondeo automático de fondo ni en datos móviles.
      if (allowSubnetScan && !NetworkConfigService.instance.isCellular) {
        try {
          final interfaces = await NetworkInterface.list(
            type: InternetAddressType.IPv4,
            includeLinkLocal: false,
          );
          final localIp = pickBestLanIpv4([
            for (final iface in interfaces)
              for (final addr in iface.addresses)
                if (!addr.isLoopback) (name: iface.name, address: addr.address),
          ]);
          if (localIp != null) {
            final found = await _scanSubnetForTv(
              localIp: localIp,
              accountToken: token,
            );
            if (found != null) {
              _targetTvLanHost = found;
              _consecutiveLanFailures = 0;
              await prefs.setString(prefKey, found);
              debugPrint(
                  '🎯 [TvRemoteService] TV de la misma cuenta descubierta vía barrido /24: $found');
              notifyListeners();
              return;
            }
          }
        } catch (_) {}
      }
    } finally {
      _discoveringLan = false;
    }
  }

  /// Escanea la subred `/24` completa (`1..254`, omitiendo la propia IP del
  /// celular) buscando el puerto [lanHttpPort] abierto en lotes paralelos de 48
  /// y validando únicamente los hosts que responden con el token de la cuenta.
  Future<String?> _scanSubnetForTv({
    required String localIp,
    required String accountToken,
  }) async {
    final parts = localIp.split('.');
    if (parts.length != 4) return null;
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
    final selfLastOctet = int.tryParse(parts[3]) ?? -1;

    final hosts = <String>[
      for (var i = 1; i <= 254; i++)
        if (i != selfLastOctet) '$prefix.$i',
    ];

    const batchSize = 8;
    for (var start = 0; start < hosts.length; start += batchSize) {
      if (NetworkConfigService.instance.isCellular) return null;
      final end =
          (start + batchSize < hosts.length) ? start + batchSize : hosts.length;
      final batch = hosts.sublist(start, end);
      final openHosts = await Future.wait(batch.map((ip) async {
        Socket? sock;
        try {
          sock = await Socket.connect(
            ip,
            lanHttpPort,
            timeout: const Duration(milliseconds: 260),
          );
          return ip;
        } catch (_) {
          return null;
        } finally {
          sock?.destroy();
        }
      }));
      for (final ip in openHosts) {
        if (ip == null) continue;
        if (await _pingLanHost(
          ip,
          accountToken: accountToken,
          timeoutMs: 900,
        )) {
          return ip;
        }
      }
    }
    return null;
  }

  Future<bool> _pingLanHost(
    String host, {
    required String accountToken,
    int timeoutMs = 1000,
  }) async {
    if (NetworkConfigService.instance.isCellular) return false;
    final trimmed = host.trim();
    if (trimmed.isEmpty || trimmed == '10.0.2.2') return false;
    try {
      final client = _lanHttpClient
        ..connectionTimeout = Duration(milliseconds: timeoutMs);
      final req = await client
          .getUrl(Uri.parse('http://$trimmed:$lanHttpPort/api/tv/ping'))
          .timeout(Duration(milliseconds: timeoutMs));
      req.headers.set(lanAccountHeader, accountToken);
      final resp =
          await req.close().timeout(Duration(milliseconds: timeoutMs + 300));
      if (resp.statusCode == HttpStatus.ok) {
        final body = await utf8.decoder.bind(resp).join();
        final map = jsonDecode(body);
        if (map is Map && map['ok'] == true) {
          final remoteToken = (map['accountToken'] ?? '').toString().trim();
          return _constantTimeEquals(remoteToken, accountToken);
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<void> refreshTvStateNow() async {
    if (_pollingState) return;
    _syncAccountScope();
    final uid = _uid;
    final token = _accountToken;
    if (uid == null || uid.isEmpty || token == null) return;
    _pollingState = true;
    try {
      bool lanCheckedAndFailed = false;

      // 1. Intentar enlace directo por LAN de ultra-baja latencia (autenticado por cuenta).
      // En datos móviles se omite completamente LAN y discovery para 0 SYN privados.
      if (!NetworkConfigService.instance.isCellular &&
          _targetTvLanHost != null) {
        try {
          final client = _lanHttpClient
            ..connectionTimeout = const Duration(milliseconds: 1200);
          final req = await client.getUrl(
              Uri.parse('http://$_targetTvLanHost:$lanHttpPort/api/tv/state'));
          req.headers.set(lanAccountHeader, token);
          final resp =
              await req.close().timeout(const Duration(milliseconds: 1500));
          if (resp.statusCode == HttpStatus.forbidden) {
            debugPrint(
                '🔒 [TvRemoteService] TV en $_targetTvLanHost tiene otra cuenta iniciada (403). Desvinculando LAN.');
            await _clearCachedLanHost(uid);
            _tvState = const TvPlaybackState(online: false);
            _playOnTv = false;
            notifyListeners();
            return;
          }
          if (resp.statusCode == HttpStatus.ok) {
            final body = await utf8.decoder.bind(resp).join();
            final map = jsonDecode(body) as Map<String, dynamic>;
            final remoteToken = (map['accountToken'] ?? '').toString().trim();
            if (map['ok'] == true &&
                _constantTimeEquals(remoteToken, token) &&
                map['state'] is Map<String, dynamic>) {
              _consecutiveLanFailures = 0;
              final stateData = Map<String, dynamic>.from(map['state'] as Map);
              stateData['updatedAt'] = DateTime.now().toIso8601String();
              stateData['online'] = true;
              _tvState = TvPlaybackState.fromFirestore(stateData);
              notifyListeners();
              return;
            }
          }
        } catch (e) {
          debugPrint(
              '⚠️ [TvRemoteService] Falló refresco LAN con $_targetTvLanHost: $e');
          lanCheckedAndFailed = true;
          _resetLanHttpClient();

          // Si el puerto fue rechazado directamente (ECONNREFUSED / Connection refused),
          // significa que el dispositivo responde en la red pero la app InútilTV en la TV está CERRADA.
          final errStr = e.toString().toLowerCase();
          final isRefused = (e is SocketException &&
                  (e.osError?.errorCode == 111 ||
                      errStr.contains('connection refused'))) ||
              errStr.contains('connection refused');

          if (isRefused) {
            debugPrint(
                '🛑 [TvRemoteService] Smart TV activa en LAN pero app CERRADA (Connection refused). Marcando desconectada.');
            _tvState = _tvState.copyWith(
              online: false,
              isPlaying: false,
              updatedAt: DateTime.now(),
            );
            notifyListeners();
            return;
          }
          _consecutiveLanFailures++;
          if (_consecutiveLanFailures >= 2) {
            _targetTvLanHost = null;
            _consecutiveLanFailures = 0;
          }
          unawaited(discoverTvLan());
        }
      } else if (!NetworkConfigService.instance.isCellular) {
        unawaited(discoverTvLan());
      }

      // 2. Fallback a Firestore si LAN no está disponible
      if (!InutilAuthService.instance.isOnlineValidationDisabled) {
        if (_lastFirestore429Time != null &&
            DateTime.now().difference(_lastFirestore429Time!).inSeconds < 60) {
          if (lanCheckedAndFailed) {
            _tvState = _tvState.copyWith(online: false, isPlaying: false);
            notifyListeners();
          }
          return;
        }
        try {
          final doc = await InutilFirestoreService.instance
              .getDocument('users/$uid/tv_remote/state');
          if (doc != null) {
            final next = TvPlaybackState.fromFirestore(doc);
            if (next.lanHost.isNotEmpty && _targetTvLanHost != next.lanHost) {
              if (await _tryPromoteLanHost(
                next.lanHost,
                uid: uid,
                token: token,
                timeoutMs: 1200,
              )) {
                unawaited(refreshTvStateNow());
              }
            }

            // Si se intentó conectar por LAN y falló con el mismo host, no confiamos en
            // un documento Firestore desactualizado que diga online: true.
            if (lanCheckedAndFailed &&
                next.lanHost.isNotEmpty &&
                next.lanHost == _targetTvLanHost) {
              _tvState = next.copyWith(online: false, isPlaying: false);
            } else {
              _tvState = next;
            }
            notifyListeners();
          } else if (lanCheckedAndFailed) {
            _tvState = _tvState.copyWith(online: false, isPlaying: false);
            notifyListeners();
          }
        } catch (e) {
          final err = e.toString();
          if (err.contains('429') || err.contains('RESOURCE_EXHAUSTED')) {
            _lastFirestore429Time = DateTime.now();
            debugPrint(
                '⏳ [TvRemoteService] Firestore 429 en refreshTvState. Pausando 60s.');
            if (lanCheckedAndFailed) {
              _tvState = _tvState.copyWith(online: false, isPlaying: false);
              notifyListeners();
            }
          }
        }
      } else if (lanCheckedAndFailed) {
        _tvState = _tvState.copyWith(online: false, isPlaying: false);
        notifyListeners();
      }
    } catch (_) {
    } finally {
      _pollingState = false;
    }
  }

  Future<void> _sendQueue = Future<void>.value();

  Future<bool> sendCommand(
    String action, {
    Map<String, dynamic> payload = const {},
  }) {
    // Serializar comandos de navegación/teclado en orden FIFO estricto para
    // evitar que un `select` o tecla posterior adelante al movimiento anterior
    // en redes Wi-Fi con jitter.
    if (action.startsWith('dpad_') ||
        action.startsWith('keyboard_') ||
        action == 'select' ||
        action == 'back') {
      final completer = Completer<bool>();
      _sendQueue = _sendQueue.then((_) async {
        try {
          final ok = await _sendCommandNow(action, payload: payload);
          if (!completer.isCompleted) completer.complete(ok);
        } catch (_) {
          if (!completer.isCompleted) completer.complete(false);
        }
      });
      return completer.future;
    }
    return _sendCommandNow(action, payload: payload);
  }

  Future<bool> _sendCommandNow(
    String action, {
    Map<String, dynamic> payload = const {},
  }) async {
    _syncAccountScope();
    final uid = _uid;
    final token = _accountToken;
    if (uid == null || uid.isEmpty || token == null) return false;
    final cmdId = _uuid.v4();

    // 1. Prioridad: Despacho directo por LAN (keep-alive DIRECT sub-5ms, autenticado por cuenta)
    if (_targetTvLanHost == null && _tvState.lanHost.isNotEmpty) {
      unawaited(_tryPromoteLanHost(
        _tvState.lanHost,
        uid: uid,
        token: token,
        timeoutMs: 1100,
      ));
    }
    if (_targetTvLanHost != null) {
      try {
        final client = _lanHttpClient
          ..connectionTimeout = const Duration(milliseconds: 1100);
        final req = await client.postUrl(
            Uri.parse('http://$_targetTvLanHost:$lanHttpPort/api/tv/command'));
        req.headers.contentType = ContentType.json;
        req.headers.set(lanAccountHeader, token);
        req.write(jsonEncode({
          'commandId': cmdId,
          'action': action,
          'payload': payload,
          'accountToken': token,
        }));
        final resp =
            await req.close().timeout(const Duration(milliseconds: 1400));
        await resp.drain<void>();
        if (resp.statusCode == HttpStatus.forbidden) {
          debugPrint(
              '🔒 [TvRemote] Comando $action rechazado por TV en $_targetTvLanHost (otra cuenta).');
          await _clearCachedLanHost(uid);
          _tvState = const TvPlaybackState(online: false);
          _playOnTv = false;
          notifyListeners();
          return false;
        }
        if (resp.statusCode == HttpStatus.ok) {
          _consecutiveLanFailures = 0;
          debugPrint(
              '⚡ [TvRemote] Comando $action enviado por LAN a $_targetTvLanHost en <5ms');
          if (!action.startsWith('dpad_') && !action.startsWith('keyboard_')) {
            Future.delayed(const Duration(milliseconds: 250), () {
              unawaited(refreshTvStateNow());
            });
          }
          return true;
        }
      } catch (e) {
        debugPrint('⚠️ [TvRemote] Falló envío LAN a $_targetTvLanHost: $e');
        _resetLanHttpClient();
        _consecutiveLanFailures++;
        if (_consecutiveLanFailures >= 2) {
          _targetTvLanHost = null;
          _consecutiveLanFailures = 0;
        }
        unawaited(discoverTvLan());
      }
    }

    // 2. Fallback: Despacho vía Firestore Cloud
    final cmd = TvRemoteCommand(
      commandId: cmdId,
      action: action,
      payload: payload,
      createdAt: DateTime.now(),
    );
    try {
      final ok = await InutilFirestoreService.instance.setDocument(
        'users/$uid/tv_remote/command',
        cmd.toFirestore(),
        merge: false,
      );
      if (ok) {
        Future.delayed(const Duration(seconds: 2), () {
          unawaited(refreshTvStateNow());
        });
      }
      return ok;
    } catch (e) {
      debugPrint('[TvRemote] Error enviando comando $action por Firestore: $e');
      return false;
    }
  }

  Future<bool> sendVodToTv(
    VodItem item, {
    VodEpisode? episode,
    int positionSec = 0,
  }) {
    // Al enviar contenido a la TV, fijamos la preferencia para que los capítulos
    // siguientes (ej. capítulo 2, 3...) continúen reproduciéndose en la TV.
    unawaited(setPlayOnTv(true));
    return sendCommand(
      'play_vod',
      payload: {
        'item': item.toJson(),
        if (episode != null) 'episode': episode.toJson(),
        'positionSec': positionSec,
      },
    );
  }

  Future<bool> sendChannelToTv(Channel channel) {
    return sendCommand(
      'play_channel',
      payload: {'channel': channel.toJson()},
    );
  }

  /// Pausa inmediatamente la reproducción en la Smart TV.
  Future<bool> sendPause() => sendCommand('pause');

  /// Reanuda la reproducción en la Smart TV.
  Future<bool> sendPlay() => sendCommand('play');

  /// Detiene por completo la reproducción en la Smart TV y limpia el estado activo.
  Future<bool> sendStop() async {
    final ok = await sendCommand('stop');
    _tvState = _tvState.copyWith(isPlaying: false);
    notifyListeners();
    return ok;
  }

  /// Envía dirección D-Pad a la Smart TV ('up', 'down', 'left', 'right', 'center').
  Future<bool> sendDpad(String direction) => sendCommand('dpad_$direction');

  /// Envía botón Volver / Atrás a la Smart TV.
  Future<bool> sendBack() => sendCommand('back');

  /// Envía botón Inicio / Home a la Smart TV.
  Future<bool> sendHome() => sendCommand('home');

  /// Salta directamente a una pestaña de la Smart TV (0=Inicio, 1=En Vivo, 2=Cine, 3=Series, 4=Anime).
  Future<bool> sendTab(int index) =>
      sendCommand('nav_tab', payload: {'index': index});

  /// Abre la pantalla de Búsqueda en la Smart TV.
  Future<bool> sendOpenSearch() => sendCommand('open_search');

  @visibleForTesting
  void setTvStateForTest(TvPlaybackState state) {
    _tvState = state;
    notifyListeners();
  }

  /// Busca texto completo en la TV (reemplaza el query actual del buscador).
  Future<bool> sendKeyboardText(String text) =>
      sendCommand('keyboard_text', payload: {'text': text});

  /// Confirma la búsqueda actual (Enter).
  Future<bool> sendKeyboardSubmit() => sendCommand('keyboard_submit');

  /// Borra el texto del buscador de la TV.
  Future<bool> sendKeyboardClear() => sendCommand('keyboard_clear');

  /// Salta a la posición exacta en segundos.
  Future<bool> sendSeekAbsolute(int positionSec) =>
      sendCommand('seek_absolute', payload: {'positionSec': positionSec});

  /// Cambia la velocidad de reproducción (0.5 – 2.0).
  Future<bool> sendSetSpeed(double speed) =>
      sendCommand('set_speed', payload: {'speed': speed});

  /// Episodio anterior.
  Future<bool> sendPrevEpisode() => sendCommand('prev_episode');

  /// Siguiente episodio.
  Future<bool> sendNextEpisode() => sendCommand('next_episode');

  /// Volumen delta sobre la TV (delta: -5 a +5 típicamente).
  Future<bool> sendVolumeDelta(int delta) =>
      sendCommand('volume_delta', payload: {'delta': delta});
}
