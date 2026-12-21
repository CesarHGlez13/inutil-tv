import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../constants/app_info.dart';
import 'provider_circuit_breaker.dart';
import 'remote_providers_config.dart';
import 'shared_http_pool.dart';
import 'tv_mode_service.dart';

/// Evento ligero de diagnóstico/error (sin PII ni tokens).
@immutable
class TelemetryEvent {
  final DateTime timestamp;
  final String category;
  final String message;
  final String stackSnippet;
  final String context;
  final int count;

  const TelemetryEvent({
    required this.timestamp,
    required this.category,
    required this.message,
    this.stackSnippet = '',
    this.context = '',
    this.count = 1,
  });

  TelemetryEvent increment(DateTime latest) => TelemetryEvent(
        timestamp: latest,
        category: category,
        message: message,
        stackSnippet: stackSnippet,
        context: context,
        count: count + 1,
      );

  Map<String, dynamic> toJson() => {
        'ts': timestamp.toUtc().toIso8601String(),
        'cat': category,
        'msg': message,
        if (context.isNotEmpty) 'ctx': context,
        if (count > 1) 'count': count,
        if (stackSnippet.isNotEmpty) 'stack': stackSnippet,
      };
}

/// Telemetría ultraligera de errores y fallos de reproducción/VPN para Inutix TV.
///
/// - Cero SDKs nativos pesados (0 KB extra en TV Box de 2 GB RAM).
/// - Captura `FlutterError.onError` + `PlatformDispatcher.instance.onError` +
///   errores no fatales de `libmpv` / proxy HLS / scrapers / catálogo / VPN en
///   un búfer circular local de 60 eventos con deduplicación inteligente (10 s)
///   y contadores por subsistema.
/// - Envía un máximo de 3 reportes fatales por sesión a
///   `meta.inutix.com/telemetry/error` de forma silenciosa (timeout 3 s).
/// - Genera un resumen limpio para el botón **"Reportar problema"** en Acerca de.
class ErrorTelemetryService {
  ErrorTelemetryService._();
  static final ErrorTelemetryService instance = ErrorTelemetryService._();

  static const int _maxRingSize = 60;
  static const int _maxRemoteReportsPerSession = 3;
  static const Duration _dedupWindow = Duration(seconds: 10);

  final List<TelemetryEvent> _events = [];
  final Map<String, int> _categoryCounts = {};
  int _remoteReportsSent = 0;
  bool _handlersInstalled = false;
  http.Client? _testClient;

  List<TelemetryEvent> get recentEvents => List.unmodifiable(_events);
  Map<String, int> get categoryCounts => Map.unmodifiable(_categoryCounts);
  int get totalRecordedErrors =>
      _categoryCounts.values.fold(0, (sum, n) => sum + n);
  int get remoteReportsSent => _remoteReportsSent;

  /// Instala los hooks globales de Flutter/Dart una sola vez al arrancar.
  void installGlobalHandlers() {
    if (_handlersInstalled) return;
    _handlersInstalled = true;

    final prevFlutter = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      recordError(
        category: 'flutter_error',
        error: details.exception,
        stackTrace: details.stack,
        fatal: true,
      );
      prevFlutter?.call(details);
    };

    final prevPlatform = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      recordError(
        category: 'platform_error',
        error: error,
        stackTrace: stack,
        fatal: true,
      );
      return prevPlatform?.call(error, stack) ?? false;
    };
  }

  /// Registra un error sanitizado (sin tokens ni URLs privadas).
  void recordError({
    required String category,
    required Object error,
    StackTrace? stackTrace,
    String context = '',
    bool fatal = false,
  }) {
    final now = DateTime.now();
    final msg = _sanitize(error.toString(), maxLen: 260);
    final cleanCtx = _sanitize(context, maxLen: 120);
    final stack = stackTrace == null
        ? ''
        : _sanitize(
            stackTrace.toString().split('\n').take(6).join('\n'),
            maxLen: 480,
          );

    _categoryCounts[category] = (_categoryCounts[category] ?? 0) + 1;

    // Deduplicación en ventana de 10 s para evitar saturar el búfer en bucles de red.
    if (!fatal && _events.isNotEmpty) {
      for (var i = _events.length - 1; i >= 0; i--) {
        final prev = _events[i];
        if (now.difference(prev.timestamp) > _dedupWindow) break;
        if (prev.category == category &&
            prev.message == msg &&
            prev.context == cleanCtx) {
          _events[i] = prev.increment(now);
          return;
        }
      }
    }

    final ev = TelemetryEvent(
      timestamp: now,
      category: category,
      message: msg,
      stackSnippet: stack,
      context: cleanCtx,
    );
    _events.add(ev);
    if (_events.length > _maxRingSize) {
      _events.removeAt(0);
    }

    if (kDebugMode) {
      final suffix = cleanCtx.isEmpty ? '' : ' ($cleanCtx)';
      debugPrint('[Telemetry][$category]$suffix $msg');
    }

    if (fatal && _remoteReportsSent < _maxRemoteReportsPerSession) {
      _remoteReportsSent++;
      unawaited(_postReport(ev));
    }
  }

  /// Atajo ergonómico para instrumentar bloques `catch` no fatales sin
  /// tragarse fallos de red/scrapers/reproductor en silencio.
  void recordNonFatal(
    String category,
    Object error, {
    StackTrace? stackTrace,
    String context = '',
  }) {
    recordError(
      category: category,
      error: error,
      stackTrace: stackTrace,
      context: context,
      fatal: false,
    );
  }

  /// Construye un reporte legible y sanitizado para "Reportar un problema".
  String buildDiagnosticReport({String userNote = ''}) {
    final mode = TvModeService.instance.isTv ? 'Smart TV / TV Box' : 'Móvil';
    final buf = StringBuffer()
      ..writeln('Inutix TV v${AppInfo.appVersion} ($mode)')
      ..writeln('Fecha UTC: ${DateTime.now().toUtc().toIso8601String()}');
    if (userNote.trim().isNotEmpty) {
      buf.writeln('Nota: ${userNote.trim()}');
    }
    final degraded = ProviderCircuitBreaker.instance.degradedSummary();
    if (degraded.isNotEmpty) {
      buf.writeln('Proveedores degradados: $degraded');
    }
    if (_categoryCounts.isNotEmpty) {
      final summary = _categoryCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      buf.writeln(
        'Resumen por subsistema: ${summary.take(8).map((e) => '${e.key}=${e.value}').join(', ')}',
      );
    }
    buf.writeln('Últimos eventos (${_events.length}):');
    if (_events.isEmpty) {
      buf.writeln('• Sin errores registrados en esta sesión.');
    } else {
      for (final e in _events.reversed.take(12)) {
        final repeat = e.count > 1 ? ' (x${e.count})' : '';
        final ctx = e.context.isNotEmpty ? ' [${e.context}]' : '';
        buf.writeln('• [${e.category}]$ctx ${e.message}$repeat');
      }
    }
    return buf.toString().trim();
  }

  Future<bool> sendManualReport({String userNote = ''}) async {
    final ev = TelemetryEvent(
      timestamp: DateTime.now(),
      category: 'user_report',
      message: _sanitize(
        userNote.trim().isEmpty ? 'Reporte manual del usuario' : userNote,
        maxLen: 260,
      ),
      stackSnippet: buildDiagnosticReport(userNote: userNote),
    );
    return _postReport(ev);
  }

  Future<bool> _postReport(TelemetryEvent ev) async {
    final client = _testClient ?? SharedHttpPool.metadata.client;
    try {
      final uri = Uri.parse(
        '${RemoteProvidersConfig.instance.metaBaseUrl}/telemetry/error',
      );
      final payload = jsonEncode({
        'app': AppInfo.appName,
        'version': AppInfo.appVersion,
        'isTv': TvModeService.instance.isTv,
        'event': ev.toJson(),
      });
      final res = await client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: payload,
          )
          .timeout(const Duration(seconds: 3));
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  static String _sanitize(String raw, {required int maxLen}) {
    var s = raw
        .replaceAll(RegExp(r'Bearer\s+[A-Za-z0-9._-]+', caseSensitive: false),
            'Bearer [REDACTED]')
        .replaceAllMapped(
          RegExp(r'(token|key|password|secret)=[^&\s]+', caseSensitive: false),
          (m) => '${m.group(1)}=[REDACTED]',
        )
        .replaceAll(RegExp(r'[\r\n]+'), ' | ')
        .trim();
    if (s.length > maxLen) s = '${s.substring(0, maxLen)}…';
    return s;
  }

  @visibleForTesting
  void configureForTest({http.Client? client}) {
    _events.clear();
    _categoryCounts.clear();
    _remoteReportsSent = 0;
    _testClient = client;
  }
}
