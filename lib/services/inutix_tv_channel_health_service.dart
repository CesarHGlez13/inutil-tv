import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../constants/app_info.dart';
import 'firebase_auth_service.dart';
import 'firebase_config.dart';
import 'network_config_service.dart';
import 'tv_mode_service.dart';

typedef TvChannelHealthHttpPost = Future<int> Function(
  Uri uri,
  Map<String, String> headers,
  String jsonBody,
  Duration timeout,
);

class _ChannelHealthEntry {
  _ChannelHealthEntry({
    required this.channelId,
    required this.channelKey,
    required this.sourceIndex,
    required this.sourceHost,
  });

  final String channelId;
  final String channelKey;
  final int sourceIndex;
  String sourceHost;
  int ok = 0;
  int fail = 0;
  String? lastErrorCode;
  final List<int> startupsMs = <int>[];

  static const int _maxSamples = 32;

  void record({
    required bool success,
    int? startupMs,
    String? errorCode,
    String? host,
  }) {
    if (host != null && host.isNotEmpty) {
      sourceHost = host;
    }
    if (success) {
      ok += 1;
      if (startupMs != null && startupMs > 0) {
        if (startupsMs.length >= _maxSamples) startupsMs.removeAt(0);
        startupsMs.add(startupMs);
      }
    } else {
      fail += 1;
      final clean = _sanitizeError(errorCode);
      if (clean != null) lastErrorCode = clean;
    }
  }

  int get medianStartupMs {
    if (startupsMs.isEmpty) return 0;
    final sorted = List<int>.from(startupsMs)..sort();
    return sorted[sorted.length ~/ 2];
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'channelId': channelId,
        'channelKey': channelKey,
        'sourceIndex': sourceIndex,
        'sourceHost': sourceHost,
        'ok': ok,
        'fail': fail,
        if (lastErrorCode != null) 'lastErrorCode': lastErrorCode,
        'startupMs': medianStartupMs,
      };

  static String? _sanitizeError(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final safe = trimmed
        .replaceAll(RegExp(r'https?://\S+'), 'url')
        .replaceAll(RegExp(r'[^A-Za-z0-9_.:/\- ]'), '_')
        .trim();
    if (safe.isEmpty) return null;
    return safe.length > 48 ? safe.substring(0, 48) : safe;
  }
}

/// Reportador anónimo de salud de canales de TV en Vivo para
/// `POST /v1/tv/channel-health` (`LAN → api.inutix.com → backup.inutix.com`).
///
/// Reglas de privacidad e higiene:
/// - Cero PII, cero URLs completas ni tokens de sesión/one-time (`ot/ote/jwt`):
///   únicamente `channelId`, `channelKey`, `sourceIndex`, `sourceHost` (solo host),
///   contadores `ok`/`fail`, `lastErrorCode` normalizado y `startupMs`.
/// - Cap estricto `< 15 KB` (límite servidor 16 KB), respuesta `202 Accepted`.
/// - Reinicia sockets HTTP zombis al cambiar Wi-Fi ↔ 4G/5G.
class InutixTvChannelHealthService {
  InutixTvChannelHealthService({
    List<String>? baseUrls,
    String Function()? bearerTokenProvider,
    TvChannelHealthHttpPost? httpPost,
    DateTime Function()? clock,
    this.flushInterval = const Duration(minutes: 5),
    this.minFlushGap = const Duration(seconds: 60),
    this.delayedFlushGrace = const Duration(seconds: 15),
    this.flushEventThreshold = 6,
    this.requestTimeout = const Duration(milliseconds: 2200),
  })  : _explicitBaseUrls = baseUrls,
        _bearerTokenProvider = bearerTokenProvider ?? _defaultTokenProvider,
        _httpPost = httpPost ?? _defaultHttpPost,
        _clock = clock ?? DateTime.now {
    NetworkConfigService.instance.registerHttpClientResetter(
      'tv_channel_health',
      resetSharedHttpClient,
    );
  }

  static final InutixTvChannelHealthService instance =
      InutixTvChannelHealthService();

  static const int _maxPayloadBytes = 15 * 1024; // Cap servidor: 16 KB.

  static HttpClient? _sharedHttpClient;

  static HttpClient _client() {
    final existing = _sharedHttpClient;
    if (existing != null) return existing;
    final c = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 2000)
      ..idleTimeout = const Duration(seconds: 20)
      ..maxConnectionsPerHost = 2;
    NetworkConfigService.instance.apply(
      c,
      connectTimeout: const Duration(milliseconds: 2000),
    );
    _sharedHttpClient = c;
    return c;
  }

  static void resetSharedHttpClient() {
    final existing = _sharedHttpClient;
    _sharedHttpClient = null;
    try {
      existing?.close(force: true);
    } catch (_) {}
  }

  static String _defaultTokenProvider() {
    return InutilAuthService.instance.currentUser?.idToken.trim() ?? '';
  }

  static bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST');

  /// Extrae únicamente el hostname limpio en minúsculas (jamás path/query/token).
  static String extractCleanHost(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return 'unknown';
    final uri = Uri.tryParse(trimmed);
    final host = uri?.host.trim().toLowerCase() ?? '';
    if (host.isEmpty || host == '127.0.0.1' || host == 'localhost') {
      return 'local';
    }
    return host.length > 96 ? host.substring(0, 96) : host;
  }

  /// Normaliza el nombre de un canal a una clave alfanumérica compacta.
  static String normalizeChannelKey(String nameOrId) {
    return nameOrId
        .toLowerCase()
        .replaceAll(RegExp(r'[áàäâ]'), 'a')
        .replaceAll(RegExp(r'[éèëê]'), 'e')
        .replaceAll(RegExp(r'[íìïî]'), 'i')
        .replaceAll(RegExp(r'[óòöô]'), 'o')
        .replaceAll(RegExp(r'[úùüû]'), 'u')
        .replaceAll('ñ', 'n')
        .replaceAll(RegExp(r'[^a-z0-9]+'), '');
  }

  static String classifyFailureReason(String rawReason) {
    final s = rawReason.toLowerCase();
    if (s.contains('timeout') || s.contains('tiempo de espera')) {
      return 'timeout';
    }
    if (s.contains('403') || s.contains('forbidden')) return 'http_403';
    if (s.contains('404') || s.contains('not found')) return 'http_404';
    if (s.contains('429')) return 'http_429';
    if (s.contains('500') || s.contains('502') || s.contains('503')) {
      return 'http_5xx';
    }
    if (s.contains('ssl') || s.contains('tls') || s.contains('certificate')) {
      return 'tls_error';
    }
    if (s.contains('dns') || s.contains('host')) return 'dns_error';
    if (s.contains('stall') || s.contains('buffer')) return 'stall_midplay';
    return 'stream_failed';
  }

  final List<String>? _explicitBaseUrls;
  final String Function() _bearerTokenProvider;
  final TvChannelHealthHttpPost _httpPost;
  final DateTime Function() _clock;
  final Duration flushInterval;
  final Duration minFlushGap;
  final Duration delayedFlushGrace;
  final int flushEventThreshold;
  final Duration requestTimeout;

  final Map<String, _ChannelHealthEntry> _pending = {};
  int _pendingEventCount = 0;
  DateTime? _windowStartedAt;
  DateTime? _lastFlushAt;
  bool _flushing = false;
  Timer? _flushTimer;

  List<String> _effectiveBaseUrls() {
    final explicit = _explicitBaseUrls;
    if (explicit != null) return explicit;
    final urls = <String>[];
    if (FirebaseConfig.relayUsable && FirebaseConfig.relayHost.isNotEmpty) {
      urls.add('http://${FirebaseConfig.relayHost}:${FirebaseConfig.relayPort}');
    }
    for (final u in FirebaseConfig.mediaVaultBaseUrls) {
      if (!urls.contains(u)) urls.add(u);
    }
    if (urls.isEmpty && _bearerTokenProvider().trim().isNotEmpty) {
      urls.add('https://api.inutix.com');
      urls.add('https://backup.inutix.com');
    }
    return urls;
  }

  /// Registra el resultado de sintonizar o fallar una fuente de canal en vivo.
  void recordOutcome({
    required String channelId,
    required String channelName,
    required int sourceIndex,
    required String sourceUrl,
    required bool ok,
    int? startupMs,
    String? errorCode,
  }) {
    final cleanId = channelId.trim();
    if (cleanId.isEmpty || sourceIndex < 0) return;
    final host = extractCleanHost(sourceUrl);
    final key = '$cleanId#$sourceIndex';
    final channelKey = normalizeChannelKey(
      channelName.trim().isNotEmpty ? channelName : cleanId,
    );

    final now = _clock();
    _windowStartedAt ??= now;
    _pending
        .putIfAbsent(
          key,
          () => _ChannelHealthEntry(
            channelId: cleanId,
            channelKey: channelKey.isEmpty ? cleanId : channelKey,
            sourceIndex: sourceIndex,
            sourceHost: host,
          ),
        )
        .record(
          success: ok,
          startupMs: startupMs,
          errorCode: errorCode,
          host: host,
        );
    _pendingEventCount += 1;

    final elapsedSinceWindow = now.difference(_windowStartedAt!);
    final canFlushNow =
        _lastFlushAt == null || now.difference(_lastFlushAt!) >= minFlushGap;
    if (canFlushNow &&
        (_pendingEventCount >= flushEventThreshold ||
            elapsedSinceWindow >= flushInterval)) {
      _flushTimer?.cancel();
      _flushTimer = null;
      unawaited(flush());
    } else if (!_isFlutterTest && _flushTimer == null) {
      final remainingGap = _lastFlushAt == null
          ? Duration.zero
          : minFlushGap - now.difference(_lastFlushAt!);
      final delay = remainingGap > delayedFlushGrace
          ? remainingGap
          : delayedFlushGrace;
      _flushTimer = Timer(delay, () {
        _flushTimer = null;
        unawaited(flush());
      });
    }
  }

  /// Envía la ventana acumulada a `POST /v1/tv/channel-health`.
  /// Devuelve `true` si el servidor aceptó (`200`/`202`). Nunca lanza excepción.
  Future<bool> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_flushing || _pending.isEmpty) return false;
    final token = _bearerTokenProvider().trim();
    if (token.isEmpty) return false;
    final hosts = _effectiveBaseUrls();
    if (hosts.isEmpty) return false;

    _flushing = true;
    final now = _clock();
    final windowStart = _windowStartedAt ?? now;
    final windowSeconds = now.difference(windowStart).inSeconds.clamp(1, 86400);
    final reports = <Map<String, Object?>>[
      for (final entry in _pending.values) entry.toJson(),
    ];

    _pending.clear();
    _pendingEventCount = 0;
    _windowStartedAt = null;
    _lastFlushAt = now;

    try {
      final net = NetworkConfigService.instance;
      final networkType = net.vpnRealEnabled
          ? 'vpn'
          : (net.isCellular
              ? 'cellular'
              : (net.transportLabel == 'wifi' || net.transportLabel == 'eth'
                  ? 'wifi'
                  : 'unknown'));

      final payload = <String, Object?>{
        'appVersion': AppInfo.appVersion,
        'platform':
            TvModeService.instance.isTv ? 'android_tv' : 'android_mobile',
        'networkType': networkType,
        'windowSeconds': windowSeconds,
        'reports': reports,
      };
      var encoded = jsonEncode(payload);
      if (utf8.encode(encoded).length > _maxPayloadBytes) {
        payload['reports'] = reports.take(24).toList(growable: false);
        encoded = jsonEncode(payload);
      }

      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      };

      for (final base in hosts) {
        final cleanBase =
            base.endsWith('/') ? base.substring(0, base.length - 1) : base;
        final uri = Uri.tryParse('$cleanBase/v1/tv/channel-health');
        if (uri == null) continue;
        try {
          final status = await _httpPost(uri, headers, encoded, requestTimeout);
          if (status == 202 || status == 200) {
            if (!_isFlutterTest) {
              debugPrint(
                '[InutixTvChannelHealth] flushed ${reports.length} reports (status=$status)',
              );
            }
            return true;
          }
          if (status == 401 || status == 403 || status == 429) {
            return false;
          }
        } catch (_) {
          // Failover al siguiente nodo.
        }
      }
      return false;
    } finally {
      _flushing = false;
    }
  }

  @visibleForTesting
  int get pendingCount => _pendingEventCount;

  @visibleForTesting
  void resetForTest() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pending.clear();
    _pendingEventCount = 0;
    _windowStartedAt = null;
    _lastFlushAt = null;
    _flushing = false;
    resetSharedHttpClient();
  }

  static Future<int> _defaultHttpPost(
    Uri uri,
    Map<String, String> headers,
    String jsonBody,
    Duration timeout,
  ) async {
    final req = await _client().postUrl(uri).timeout(timeout);
    headers.forEach((k, v) => req.headers.set(k, v));
    final bodyBytes = utf8.encode(jsonBody);
    req.headers.contentLength = bodyBytes.length;
    req.add(bodyBytes);
    final resp = await req.close().timeout(timeout);
    await resp.drain<void>().timeout(timeout);
    return resp.statusCode;
  }
}
