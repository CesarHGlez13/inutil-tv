import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../constants/app_info.dart';
import 'firebase_auth_service.dart';
import 'firebase_config.dart';
import 'network_config_service.dart';
import 'tv_mode_service.dart';

typedef TvTelemetryHttpPost = Future<int> Function(
  Uri uri,
  Map<String, String> headers,
  String jsonBody,
  Duration timeout,
);

class _TvProfileWindowStats {
  int ok = 0;
  int fail = 0;
  String? lastErrorCode;
  final List<int> latenciesMs = <int>[];

  static const int _maxSamples = 64;

  void record({required bool success, int? latencyMs, String? errorCode}) {
    if (success) {
      ok += 1;
      if (latencyMs != null && latencyMs >= 0) {
        if (latenciesMs.length >= _maxSamples) {
          latenciesMs.removeAt(0);
        }
        latenciesMs.add(latencyMs);
      }
    } else {
      fail += 1;
      final clean = _sanitizeErrorCode(errorCode);
      if (clean != null) {
        lastErrorCode = clean;
      }
    }
  }

  int get p50Ms {
    if (latenciesMs.isEmpty) return 0;
    final sorted = List<int>.from(latenciesMs)..sort();
    return sorted[sorted.length ~/ 2];
  }

  Map<String, Object?> toJson(String profileKey) => <String, Object?>{
        'profileKey': profileKey,
        'ok': ok,
        'fail': fail,
        if (lastErrorCode != null) 'lastErrorCode': lastErrorCode,
        'p50Ms': p50Ms,
      };

  static String? _sanitizeErrorCode(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    // Eliminar cualquier URL, token o espacio excesivo antes de recortar a 48 chars.
    final safe = trimmed
        .replaceAll(RegExp(r'https?://\S+'), 'url')
        .replaceAll(RegExp(r'[^A-Za-z0-9_.:/\- ]'), '_')
        .trim();
    if (safe.isEmpty) return null;
    return safe.length > 48 ? safe.substring(0, 48) : safe;
  }
}

/// Telemetría agregada y libre de PII para Inutix TV:
/// `POST /v1/tv/resolver-telemetry` (`api.inutix.com` → `backup.inutix.com`).
///
/// Nunca recopila títulos, URLs, historial ni datos personales del usuario:
/// únicamente contadores agregados (`ok`/`fail`), último código de error
/// normalizado y mediana `p50Ms` por `profileKey` (`poseidon`, `pelisflix`,
/// `serieskao`, `jkanime`, `tioanime`, `vidhide`, `streamwish`, `voe`, etc.).
class InutixTvResolverTelemetryService {
  InutixTvResolverTelemetryService({
    List<String>? baseUrls,
    String Function()? bearerTokenProvider,
    TvTelemetryHttpPost? httpPost,
    DateTime Function()? clock,
    this.flushInterval = const Duration(minutes: 5),
    this.minFlushGap = const Duration(seconds: 60),
    this.delayedFlushGrace = const Duration(seconds: 30),
    this.flushEventThreshold = 10,
    this.requestTimeout = const Duration(milliseconds: 2200),
  })  : _explicitBaseUrls = baseUrls,
        _bearerTokenProvider = bearerTokenProvider ?? _defaultTokenProvider,
        _httpPost = httpPost ?? _defaultHttpPost,
        _clock = clock ?? DateTime.now {
    NetworkConfigService.instance.registerHttpClientResetter(
      'tv_resolver_telemetry',
      resetSharedHttpClient,
    );
  }

  static final InutixTvResolverTelemetryService instance =
      InutixTvResolverTelemetryService();

  static const int _maxPayloadBytes = 15 * 1024; // Cap del servidor: 16 KB.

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

  final List<String>? _explicitBaseUrls;
  final String Function() _bearerTokenProvider;
  final TvTelemetryHttpPost _httpPost;
  final DateTime Function() _clock;
  final Duration flushInterval;
  final Duration minFlushGap;
  final Duration delayedFlushGrace;
  final int flushEventThreshold;
  final Duration requestTimeout;

  final Map<String, _TvProfileWindowStats> _pending = {};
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

  /// Normaliza una excepción de red o HTTP a un `errorCode` compacto y seguro.
  static String classifyError(Object error) {
    final s = error.toString().toLowerCase();
    if (error is TimeoutException || s.contains('timeout')) return 'timeout';
    if (s.contains('403')) return 'http_403';
    if (s.contains('404')) return 'http_404';
    if (s.contains('429')) return 'http_429';
    if (s.contains('500') || s.contains('502') || s.contains('503')) {
      return 'http_5xx';
    }
    if (s.contains('handshake') || s.contains('certificate')) {
      return 'tls_error';
    }
    if (s.contains('failed host lookup') || s.contains('socketexception')) {
      return 'dns_error';
    }
    return 'fetch_error';
  }

  /// Registra un resultado agregado para [profileKey]. Dispara envío asíncrono
  /// cuando se alcanza el umbral de eventos o la ventana configurada.
  void recordOutcome({
    required String profileKey,
    required bool ok,
    int? latencyMs,
    String? errorCode,
  }) {
    final key = profileKey.trim().toLowerCase();
    if (key.isEmpty) return;
    final now = _clock();
    _windowStartedAt ??= now;
    _pending
        .putIfAbsent(key, _TvProfileWindowStats.new)
        .record(success: ok, latencyMs: latencyMs, errorCode: errorCode);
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

  /// Envía la ventana acumulada a `POST /v1/tv/resolver-telemetry`.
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
    final events = <Map<String, Object?>>[
      for (final entry in _pending.entries) entry.value.toJson(entry.key),
    ];

    // Snapshot & clear inmediato para que nuevos eventos se acumulen en la
    // siguiente ventana sin perderse mientras corre el POST.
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
        'events': events,
      };
      var encoded = jsonEncode(payload);
      if (utf8.encode(encoded).length > _maxPayloadBytes) {
        payload['events'] = events.take(24).toList(growable: false);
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
        final uri = Uri.tryParse('$cleanBase/v1/tv/resolver-telemetry');
        if (uri == null) continue;
        try {
          final status = await _httpPost(uri, headers, encoded, requestTimeout);
          if (status == 202 || status == 200) {
            if (!_isFlutterTest) {
              debugPrint(
                '[InutixTvResolverTelemetry] flushed ${events.length} profiles (status=$status)',
              );
            }
            return true;
          }
          if (status == 401 || status == 403 || status == 429) {
            return false;
          }
        } catch (_) {
          // Failover al siguiente nodo (LAN -> api -> backup).
        }
      }
      return false;
    } finally {
      _flushing = false;
    }
  }

  @visibleForTesting
  int get pendingEventCount => _pendingEventCount;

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
