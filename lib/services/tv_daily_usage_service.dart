import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_settings_service.dart';
import 'firebase_auth_service.dart';
import 'firebase_config.dart';
import 'firebase_firestore_service.dart';
import 'inutil_wrapped_service.dart';
import 'my_list_service.dart';
import 'tv_taste_profile_service.dart';
import 'watch_history.dart';

/// Último reporte enviado al relay para un `uid|YYYYMMDD` dado.
typedef TvSentDayReport = ({
  double tvMinutes,
  int tvSessions,
  int tvOpens,
  DateTime postedAt,
});

/// Reporte diario de telemetría de Inutix TV al relay
/// (`POST {BASE}/metrics/<uid>/daily`) + resumen agregado de uso y gustos
/// (`users/{uid}/data/tv_analytics`, máx. 1 escritura/día en S7 autoritativo).
///
/// Contrato del endpoint `/metrics/<uid>/daily`:
/// - El cuerpo trae únicamente las claves de esta app (`tvMinutes`, `tvSessions`,
///   `tvOpens`, `source: "tv"`, `day: "YYYYMMDD"`) como TOTAL ACUMULADO del día
///   calendario UTC (idempotente, merge por columna en `daily_usage`).
/// - Guarda `(tvMinutes, tvSessions, tvOpens, epochMillis)` por `uid|YYYYMMDD`
///   y vuelve a reportar cuando alguno de esos contadores crece tras cumplir el
///   cooldown de 15 minutos (`minGapBetweenReports`).
class TvDailyUsageService {
  TvDailyUsageService._();
  static final TvDailyUsageService instance = TvDailyUsageService._();

  /// Marcadores de último reporte enviado por `uid|YYYYMMDD`.
  static const String sentKey = 'inutiltv_daily_report_sent_v1';

  /// Cooldown mínimo entre dos re-reportes incrementales del mismo día/cuenta.
  static const Duration minGapBetweenReports = Duration(minutes: 15);

  /// Máximo de días históricos de marcadores retenidos en disco.
  static const int _markerRetentionDays = 14;

  /// Días (por uid) de los que ya se publicó `users/{uid}/data/tv_analytics`.
  static const _richSentKey = 'inutiltv_rich_analytics_sent_v1';

  /// Mapa en memoria por clave compuesta `'$uid|$day'`.
  final Map<String, TvSentDayReport> _sentReports = {};
  final Map<String, Set<String>> _richSentDays = {};
  bool _loadingSent = false;
  bool _loadingRichSent = false;
  bool _flushing = false;
  bool _flushingRich = false;

  DateTime Function() _clock = DateTime.now;

  @visibleForTesting
  set clockForTesting(DateTime Function()? clock) =>
      _clock = clock ?? DateTime.now;

  /// Último reporte que se armó (día + cuerpo exacto), para poder reenviarlo tal
  /// cual. El relay hace merge por columna, así que reenviar el mismo total deja
  /// exactamente el mismo renglón: es lo que hace idempotente al pipeline.
  String? _lastDay;
  Map<String, dynamic>? _lastBody;
  Map<String, dynamic>? _lastRichSnapshot;

  /// Reenvía el último reporte sin respetar el cooldown ni el cambio de totales,
  /// simulando un reintento tras un cierre incierto. Expuesto sólo para pruebas.
  @visibleForTesting
  Future<bool> resendLastForTest() async {
    final user = InutilAuthService.instance.currentUser;
    if (user == null || _lastBody == null || _lastDay == null) return false;
    if (!FirebaseConfig.dailyReportEndpointIsRelay) return false;
    final resp = await InutilFirestoreService.instance.postDailyMetrics(
      uid: user.uid,
      body: _lastBody!,
    );
    return resp.statusCode >= 200 && resp.statusCode < 300;
  }

  @visibleForTesting
  Map<String, dynamic>? get lastRichSnapshotForTest => _lastRichSnapshot;

  /// Refuerza la contabilidad diaria: la lleva el store, aquí sólo se delega para
  /// que el gate de sesión tenga un punto único de entrada.
  void noteAppOpen() => InutilTvWrappedService.instance.noteAppOpen();

  /// Reporta el día pendiente más antiguo cuyo acumulado aún no se envió o que
  /// creció tras superar `minGapBetweenReports` (15 min). Devuelve `true` sólo si
  /// el relay aceptó la escritura.
  Future<bool> flush() async {
    if (_flushing) return false;
    final user = InutilAuthService.instance.currentUser;
    if (user == null || user.idToken.isEmpty) return false;
    if (!InutilAuthService.instance.isAccessAllowed) return false;

    // Sin relay no hay endpoint: contra Google la ruta `metrics/<uid>/daily` no
    // existe, así que aquí no se inventa una escritura nueva.
    if (!FirebaseConfig.dailyReportEndpointIsRelay) return false;

    _flushing = true;
    try {
      final uid = user.uid;
      final now = _clock();
      final totals = await InutilTvWrappedService.instance.dailyTotalsUtc();
      await _loadSentReports(uid);
      final pending = _pendingIncrementalDays(
        uid: uid,
        totals: totals,
        sentReports: _sentReports,
        now: now,
      );
      if (pending.isEmpty) return false;

      final day = pending.first;
      final totalsDay = totals[day]!;
      if (totalsDay.isEmpty) return false;

      final body = <String, dynamic>{
        'tvMinutes': totalsDay.minutes,
        'tvSessions': totalsDay.sessions,
        'tvOpens': totalsDay.opens,
        'source': 'tv',
        'day': day,
      };
      _lastDay = day;
      _lastBody = body;

      final resp = await InutilFirestoreService.instance.postDailyMetrics(
        uid: uid,
        body: body,
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        debugPrint(
          '[TvDailyUsage] Reporte no aceptado (${resp.statusCode}): '
          '${InutilFirestoreService.briefErrorBody(resp.body)}',
        );
        return false;
      }

      _sentReports['$uid|$day'] = (
        tvMinutes: totalsDay.minutes,
        tvSessions: totalsDay.sessions,
        tvOpens: totalsDay.opens,
        postedAt: now.toUtc(),
      );
      await _persistSentReports();
      debugPrint('[TvDailyUsage] Reporte aceptado: $day $body');
      return true;
    } catch (e) {
      debugPrint('[TvDailyUsage] Reporte err: $e');
      return false;
    } finally {
      _flushing = false;
    }
  }

  static bool shouldReportDay({
    required TvDailyTotals totals,
    required TvSentDayReport? previous,
    required DateTime now,
  }) {
    if (totals.isEmpty) return false;
    if (previous == null) return true;
    final grew = totals.minutes > previous.tvMinutes ||
        totals.sessions > previous.tvSessions ||
        totals.opens > previous.tvOpens;
    if (!grew) return false;
    return now.toUtc().difference(previous.postedAt.toUtc()) >=
        minGapBetweenReports;
  }

  static List<String> _pendingIncrementalDays({
    required String uid,
    required Map<String, TvDailyTotals> totals,
    required Map<String, TvSentDayReport> sentReports,
    required DateTime now,
  }) {
    final keys = totals.keys.toList()..sort();
    return [
      for (final d in keys)
        if (shouldReportDay(
          totals: totals[d]!,
          previous: sentReports['$uid|$d'],
          now: now,
        ))
          d,
    ];
  }

  /// Construye un snapshot limpio y agregado de uso y gustos compatible con
  /// `inutil_relay` / `inutix_console`.
  Future<Map<String, dynamic>> buildRichAnalyticsSnapshot({
    DateTime? nowUtc,
  }) async {
    await Future.wait([
      TvTasteProfileService.instance.load(),
      WatchHistory().load(),
      MyListService.instance.load(),
    ]);

    final utc = nowUtc ?? _clock().toUtc();
    final todayKey = _utcDayKey(utc);
    final dailyTotals = await InutilTvWrappedService.instance.dailyTotalsUtc();
    final today = dailyTotals[todayKey] ??
        const TvDailyTotals(minutes: 0, sessions: 0, opens: 0);
    final wrapped = await InutilTvWrappedService.instance.buildSummary();
    final taste = TvTasteProfileService.instance.computeSummary();

    // Calcular proporción real combinando tiempo visto (Wrapped) + perfil de gustos
    final catSec = wrapped.categorySeconds;
    final totalCatSec = catSec.values.fold<int>(0, (a, b) => a + b);
    Map<String, double> formatRatio;
    if (totalCatSec > 0) {
      double pct(String key) => double.parse(
            ((catSec[key] ?? 0) / totalCatSec).toStringAsFixed(3),
          );
      formatRatio = {
        'movies': pct('Películas'),
        'series': pct('Series'),
        'anime': pct('Anime'),
        'liveTv': pct('TV en Vivo'),
      };
    } else {
      formatRatio = {
        'movies': taste.formatRatio['movie'] ?? 0.34,
        'series': taste.formatRatio['series'] ?? 0.33,
        'anime': taste.formatRatio['anime'] ?? 0.33,
        'liveTv': 0.0,
      };
    }

    final topGenres = [
      for (final entry in taste.topGenres(8))
        <String, dynamic>{
          'id': entry.key,
          'label': TvTasteProfileService.labelForGenre(entry.key),
          'weight': entry.value,
        },
    ];

    final topTitles = [
      for (final t in wrapped.topTitles.take(10))
        <String, dynamic>{
          'id': t.id,
          'title': t.title,
          'category': t.category,
          'plays': t.plays,
          'seconds': t.seconds,
        },
    ];

    final dailyHistory = [
      for (final e in dailyTotals.entries)
        <String, dynamic>{
          'day': e.key,
          'minutes': e.value.minutes,
          'sessions': e.value.sessions,
          'opens': e.value.opens,
        },
    ];

    final configuredAudio = AppSettingsService.instance.preferredAudioLang;
    final preferredAudio = configuredAudio != 'auto'
        ? configuredAudio
        : taste.preferredAudio;

    return <String, dynamic>{
      'schemaVersion': 1,
      'source': 'tv',
      'day': todayKey,
      'updatedAt': utc.toIso8601String(),
      'today': <String, dynamic>{
        'minutes': today.minutes,
        'sessions': today.sessions,
        'opens': today.opens,
      },
      'dailyHistory7d': dailyHistory,
      'totalMinutesYear': wrapped.totalMinutes,
      'totalSessionsYear': wrapped.totalSessions,
      'activeDaysYear': wrapped.activeDaysCount,
      'topGenres': topGenres,
      'formatRatio': formatRatio,
      'topTitles': topTitles,
      'completionRate': taste.completionRate,
      'abandonedRate': taste.abandonedRate,
      'startedSessions': taste.startedSessions,
      'completedSessions': taste.completedSessions,
      'abandonedSessions': taste.abandonedSessions,
      'preferredAudio': preferredAudio,
      'peakHour': taste.hasSignals ? taste.peakHour : wrapped.peakHour,
      'timeBuckets': taste.timeBuckets,
      'library': <String, dynamic>{
        'myListCount': MyListService.instance.items.length,
        'watchHistoryCount': WatchHistory().items.length,
      },
    };
  }

  /// Publica el resumen agregado de uso y gustos en `users/{uid}/data/tv_analytics`
  /// (máximo 1 escritura por día UTC, sólo cuando el destino es el relay S7).
  Future<bool> flushRichAnalytics({bool force = false}) async {
    if (_flushingRich) return false;
    final user = InutilAuthService.instance.currentUser;
    if (user == null || user.idToken.isEmpty) return false;
    if (!InutilAuthService.instance.isAccessAllowed) return false;
    if (!FirebaseConfig.dailyReportEndpointIsRelay) return false;

    _flushingRich = true;
    try {
      final uid = user.uid;
      final todayKey = _utcDayKey(_clock().toUtc());
      final sent = await _loadRichSentDays(uid);
      if (!force && sent.contains(todayKey)) return false;

      final snapshot = await buildRichAnalyticsSnapshot();
      final todayMap = snapshot['today'] as Map<String, dynamic>;
      final hasToday = ((todayMap['minutes'] as num?)?.toDouble() ?? 0) > 0 ||
          ((todayMap['sessions'] as num?)?.toInt() ?? 0) > 0;
      final hasTaste = (snapshot['topGenres'] as List).isNotEmpty ||
          (snapshot['topTitles'] as List).isNotEmpty;
      if (!force && !hasToday && !hasTaste) return false;

      _lastRichSnapshot = snapshot;
      final ok = await InutilFirestoreService.instance.setDocument(
        'users/$uid/data/tv_analytics',
        snapshot,
      );
      if (!ok) return false;

      sent.add(todayKey);
      _richSentDays[uid] = sent;
      await _persistRichSentDays(uid);
      return true;
    } catch (e) {
      debugPrint('[TvDailyUsage] Rich analytics err: $e');
      return false;
    } finally {
      _flushingRich = false;
    }
  }

  /// Días con contabilidad que aún no se han mandado (helper legado).
  static List<String> _pendingDays(
    Map<String, TvDailyTotals> totals,
    Set<String> sentDays,
  ) {
    final keys = totals.keys.toList()..sort();
    return keys
        .where((d) => !sentDays.contains(d) && !totals[d]!.isEmpty)
        .toList();
  }

  static String _utcDayKey(DateTime utc) {
    final t = utc.isUtc ? utc : utc.toUtc();
    return '${t.year}${t.month.toString().padLeft(2, '0')}'
        '${t.day.toString().padLeft(2, '0')}';
  }

  /// Misma ayuda, expuesta para pruebas.
  @visibleForTesting
  static List<String> pendingDaysForTest(
    Map<String, TvDailyTotals> totals,
    Set<String> sentDays,
  ) =>
      _pendingDays(totals, sentDays);

  static TvSentDayReport? _parseReportEntry(Object? raw) {
    if (raw is Map) {
      final mins = (raw['tvMinutes'] as num?)?.toDouble();
      final sess = (raw['tvSessions'] as num?)?.toInt();
      final opens = (raw['tvOpens'] as num?)?.toInt();
      final millis = (raw['epochMillis'] as num?)?.toInt();
      if (mins == null || sess == null || opens == null || millis == null) {
        return null;
      }
      return (
        tvMinutes: mins,
        tvSessions: sess,
        tvOpens: opens,
        postedAt: DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true),
      );
    }
    if (raw is String && raw.isNotEmpty) {
      final parts = raw.split('|');
      if (parts.length == 4) {
        final mins = double.tryParse(parts[0]);
        final sess = int.tryParse(parts[1]);
        final opens = int.tryParse(parts[2]);
        final millis = int.tryParse(parts[3]);
        if (mins != null && sess != null && opens != null && millis != null) {
          return (
            tvMinutes: mins,
            tvSessions: sess,
            tvOpens: opens,
            postedAt: DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true),
          );
        }
      }
    }
    return null;
  }

  Future<void> _loadSentReports(String uid) async {
    if (_loadingSent) return;
    _loadingSent = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(sentKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      decoded.forEach((k, v) {
        final key = k.toString();
        if (key.contains('|')) {
          final parsed = _parseReportEntry(v);
          if (parsed != null) {
            _sentReports.putIfAbsent(key, () => parsed);
          }
          return;
        }
        // Compatibilidad con formato legado `{ "<uid>": ["20261124"] }`:
        // interpretado como reporte sin contadores (-1) en 2000-01-01 para
        // permitir una actualización completa con el total real.
        if (key == uid && v is List) {
          for (final day in v) {
            final d = day.toString().trim();
            if (d.length == 8) {
              _sentReports.putIfAbsent(
                '$uid|$d',
                () => (
                  tvMinutes: -1,
                  tvSessions: -1,
                  tvOpens: -1,
                  postedAt: DateTime.utc(2000),
                ),
              );
            }
          }
        }
      });
    } catch (e) {
      debugPrint('[TvDailyUsage] Load sent err: $e');
    } finally {
      _loadingSent = false;
    }
  }

  Future<void> _persistSentReports() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final all = <String, dynamic>{};
      final raw = sp.getString(sentKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            final key = k.toString();
            if (key.contains('|')) all[key] = v;
          });
        }
      }

      for (final entry in _sentReports.entries) {
        final r = entry.value;
        all[entry.key] = <String, dynamic>{
          'tvMinutes': r.tvMinutes,
          'tvSessions': r.tvSessions,
          'tvOpens': r.tvOpens,
          'epochMillis': r.postedAt.toUtc().millisecondsSinceEpoch,
        };
      }

      final cutoffKey = _utcDayKey(
        _clock().toUtc().subtract(const Duration(days: _markerRetentionDays)),
      );
      all.removeWhere((k, _) {
        final sep = k.indexOf('|');
        if (sep < 0) return true;
        final day = k.substring(sep + 1);
        return day.length != 8 || day.compareTo(cutoffKey) < 0;
      });

      await sp.setString(sentKey, jsonEncode(all));
    } catch (e) {
      debugPrint('[TvDailyUsage] Persist sent err: $e');
    }
  }

  Future<Set<String>> _loadRichSentDays(String uid) async {
    if (_loadingRichSent) return _richSentDays[uid] ?? {};
    _loadingRichSent = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_richSentKey);
      if (raw == null || raw.isEmpty) return _richSentDays[uid] ?? {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return _richSentDays[uid] ?? {};
      final stored = decoded[uid];
      if (stored is! List) return _richSentDays[uid] ?? {};
      return _richSentDays[uid] = stored.map((e) => e.toString()).toSet();
    } catch (e) {
      debugPrint('[TvDailyUsage] Load rich sent err: $e');
      return _richSentDays[uid] ?? {};
    } finally {
      _loadingRichSent = false;
    }
  }

  Future<void> _persistRichSentDays(String uid) async {
    await _persistDayMap(_richSentKey, _richSentDays);
  }

  static Future<void> _persistDayMap(
    String key,
    Map<String, Set<String>> source,
  ) async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(key);
      final all = <String, dynamic>{};
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            all[k.toString()] = v;
          });
        }
      }
      for (final entry in source.entries) {
        all[entry.key] = entry.value.toList();
      }
      await sp.setString(key, jsonEncode(all));
    } catch (e) {
      debugPrint('[TvDailyUsage] Persist err: $e');
    }
  }

  /// Reinicia el estado en memoria (pruebas). El marker de enviado se deja en el
  /// disco que controla la prueba y el cliente HTTP se inyecta directamente en
  /// `InutilFirestoreService.instance.testClient`.
  @visibleForTesting
  void resetForTest() {
    _sentReports.clear();
    _richSentDays.clear();
    _flushing = false;
    _flushingRich = false;
    _loadingSent = false;
    _loadingRichSent = false;
    _lastDay = null;
    _lastBody = null;
    _lastRichSnapshot = null;
    _clock = DateTime.now;
  }
}
