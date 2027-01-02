import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Abstracción del canal nativo para pruebas determinísticas sin Android.
abstract class BackgroundDownloadBridge {
  Future<void> requestNotificationPermission();
  Future<void> updateProgress({
    required String title,
    required String subtitle,
    required int progress,
    required bool indeterminate,
  });
  Future<void> notifyCompleted({
    required String title,
    required String subtitle,
  });
  Future<void> stop();
}

class _MethodChannelBackgroundDownloadBridge implements BackgroundDownloadBridge {
  static const MethodChannel _channel = MethodChannel('inutil_tv/bg_download');

  bool get _supported => !kIsWeb && Platform.isAndroid;

  @override
  Future<void> requestNotificationPermission() async {
    if (!_supported) return;
    try {
      await _channel.invokeMethod<bool>('requestNotificationPermission');
    } catch (_) {}
  }

  @override
  Future<void> updateProgress({
    required String title,
    required String subtitle,
    required int progress,
    required bool indeterminate,
  }) async {
    if (!_supported) return;
    try {
      await _channel.invokeMethod<bool>('updateProgress', {
        'title': title,
        'subtitle': subtitle,
        'progress': progress.clamp(0, 100),
        'indeterminate': indeterminate,
      });
    } catch (_) {}
  }

  @override
  Future<void> notifyCompleted({
    required String title,
    required String subtitle,
  }) async {
    if (!_supported) return;
    try {
      await _channel.invokeMethod<bool>('notifyCompleted', {
        'title': title,
        'subtitle': subtitle,
      });
    } catch (_) {}
  }

  @override
  Future<void> stop() async {
    if (!_supported) return;
    try {
      await _channel.invokeMethod<bool>('stop');
    } catch (_) {}
  }
}

@immutable
class BackgroundDownloadTask {
  final String id;
  final String title;
  final String subtitle;
  final double progress;
  final bool indeterminate;

  const BackgroundDownloadTask({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.progress,
    this.indeterminate = false,
  });
}

/// Coordinador unificado de descargas en segundo plano para Android
/// (Películas, Series, Anime, Capítulos y ROMs de Inutix Arcade).
///
/// Mantiene activo `DownloadForegroundService` (`dataSync` + `WakeLock` +
/// `WifiLock` + notificación con barra de progreso) mientras exista al menos
/// una descarga activa, y libera todo automáticamente al vaciarse la cola.
class BackgroundDownloadService {
  BackgroundDownloadService._();
  static final BackgroundDownloadService instance =
      BackgroundDownloadService._();

  BackgroundDownloadBridge _bridge = _MethodChannelBackgroundDownloadBridge();
  final Map<String, BackgroundDownloadTask> _tasks = {};
  DateTime? _lastPushAt;
  bool _permissionAsked = false;
  bool _serviceRunning = false;

  @visibleForTesting
  void setBridgeForTest(BackgroundDownloadBridge bridge) {
    _bridge = bridge;
    _tasks.clear();
    _lastPushAt = null;
    _permissionAsked = false;
    _serviceRunning = false;
  }

  @visibleForTesting
  void resetBridgeForTest() {
    _bridge = _MethodChannelBackgroundDownloadBridge();
    _tasks.clear();
    _lastPushAt = null;
    _permissionAsked = false;
    _serviceRunning = false;
  }

  int get activeTaskCount => _tasks.length;
  bool get isForegroundActive => _serviceRunning;

  void reportProgress({
    required String taskId,
    required String title,
    String subtitle = '',
    double progress = 0,
    bool indeterminate = false,
    int queuedExtra = 0,
  }) {
    final isNew = !_tasks.containsKey(taskId);
    final clamped = progress.isFinite ? progress.clamp(0.0, 1.0) : 0.0;
    _tasks[taskId] = BackgroundDownloadTask(
      id: taskId,
      title: title.trim().isEmpty ? 'Descargando' : title.trim(),
      subtitle: subtitle.trim(),
      progress: clamped,
      indeterminate: indeterminate,
    );

    if (!_permissionAsked) {
      _permissionAsked = true;
      unawaited(_bridge.requestNotificationPermission());
    }

    final now = DateTime.now();
    final shouldPush = isNew ||
        !_serviceRunning ||
        _lastPushAt == null ||
        now.difference(_lastPushAt!).inMilliseconds >= 1000;
    if (!shouldPush) return;

    _lastPushAt = now;
    _serviceRunning = true;
    _pushCurrentNotification(queuedExtra: queuedExtra);
  }

  void reportCompleted({
    required String taskId,
    required String title,
    String subtitle = 'Lista para usar sin conexión',
    int queuedExtra = 0,
  }) {
    _tasks.remove(taskId);
    unawaited(
      _bridge.notifyCompleted(
        title: 'Descarga lista · $title',
        subtitle: subtitle,
      ),
    );
    _syncAfterRemoval(queuedExtra: queuedExtra);
  }

  void finishTask(String taskId, {int queuedExtra = 0}) {
    final removed = _tasks.remove(taskId);
    if (removed == null && !_serviceRunning) return;
    _syncAfterRemoval(queuedExtra: queuedExtra);
  }

  void _syncAfterRemoval({int queuedExtra = 0}) {
    if (_tasks.isEmpty) {
      if (_serviceRunning) {
        _serviceRunning = false;
        _lastPushAt = null;
        unawaited(_bridge.stop());
      }
      return;
    }
    _lastPushAt = DateTime.now();
    _pushCurrentNotification(queuedExtra: queuedExtra);
  }

  void _pushCurrentNotification({int queuedExtra = 0}) {
    if (_tasks.isEmpty) return;
    final list = _tasks.values.toList(growable: false);
    final primary = list.first;
    final extra = (list.length - 1) + (queuedExtra > 0 ? queuedExtra : 0);

    final avgProgress = list.fold<double>(0, (s, t) => s + t.progress) /
        list.length;
    final pct = (avgProgress * 100).round().clamp(0, 100);
    final allIndeterminate = list.every((t) => t.indeterminate);

    final notifTitle = extra > 0
        ? 'Descargando ${primary.title} (+$extra)'
        : 'Descargando ${primary.title}';
    final baseSub = primary.subtitle.isNotEmpty
        ? primary.subtitle
        : (allIndeterminate ? 'Preparando descarga…' : '$pct% completado');
    final notifSubtitle = extra > 0 && !baseSub.contains('cola')
        ? '$baseSub · ${list.length + queuedExtra} en cola'
        : baseSub;

    unawaited(
      _bridge.updateProgress(
        title: notifTitle,
        subtitle: notifSubtitle,
        progress: pct,
        indeterminate: allIndeterminate,
      ),
    );
  }
}
