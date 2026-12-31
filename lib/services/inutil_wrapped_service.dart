import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_auth_service.dart';
import 'firebase_firestore_service.dart';
import 'tv_taste_profile_service.dart';
import 'watch_history.dart';

@immutable
class TvWrappedTitleStat {
  const TvWrappedTitleStat({
    required this.id,
    required this.title,
    required this.category,
    this.posterUrl,
    required this.plays,
    required this.seconds,
  });

  final String id;
  final String title;
  final String category; // 'Películas' | 'Series' | 'Anime' | 'TV en Vivo'
  final String? posterUrl;
  final int plays;
  final int seconds;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'category': category,
        if (posterUrl != null && posterUrl!.isNotEmpty) 'posterUrl': posterUrl,
        'plays': plays,
        'seconds': seconds,
      };

  factory TvWrappedTitleStat.fromJson(Map<String, dynamic> j) =>
      TvWrappedTitleStat(
        id: (j['id'] ?? '').toString(),
        title: (j['title'] ?? 'Título').toString(),
        category: (j['category'] ?? 'Series').toString(),
        posterUrl: j['posterUrl']?.toString(),
        plays: (j['plays'] as num?)?.toInt() ?? 0,
        seconds: (j['seconds'] as num?)?.toInt() ?? 0,
      );
}

@immutable
class InutilTvWrappedSummary {
  const InutilTvWrappedSummary({
    required this.year,
    required this.totalSeconds,
    required this.totalSessions,
    required this.topTitles,
    required this.categorySeconds,
    required this.activeDaysCount,
    required this.peakHour,
    this.fromHistoryFallback = false,
  });

  final int year;
  final int totalSeconds;
  final int totalSessions;
  final List<TvWrappedTitleStat> topTitles;
  final Map<String, int> categorySeconds;
  final int activeDaysCount;
  final int peakHour;
  final bool fromHistoryFallback;

  int get totalMinutes => (totalSeconds / 60).round();
  double get totalHours => totalSeconds / 3600.0;
  int get equivalentMovies => (totalMinutes / 110).ceil().clamp(1, 9999);
  TvWrappedTitleStat? get topTitle =>
      topTitles.isNotEmpty ? topTitles.first : null;

  String get topCategory {
    if (categorySeconds.isEmpty) return 'Series';
    final sorted = categorySeconds.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted.first.key;
  }

  bool get hasViewingData => totalSessions > 0 || topTitles.isNotEmpty;

  ({String emoji, String title, String subtitle}) get viewingScheduleVibe {
    if (peakHour >= 22 || peakHour < 5) {
      return (
        emoji: '🌙',
        title: 'Maratón Nocturno',
        subtitle: 'Tus mejores funciones empiezan cuando la ciudad duerme.',
      );
    }
    if (peakHour >= 5 && peakHour < 12) {
      return (
        emoji: '☀️',
        title: 'Cine Matutino',
        subtitle:
            'Arrancas el día con un buen capítulo o las noticias en vivo.',
      );
    }
    if (peakHour >= 12 && peakHour < 18) {
      return (
        emoji: '⚡',
        title: 'Función de Tarde',
        subtitle:
            'Las tardes son tu momento favorito para desconectar frente a la pantalla.',
      );
    }
    return (
      emoji: '🍿',
      title: 'Prime Time',
      subtitle: 'Siempre listo para el horario estelar con palomitas en mano.',
    );
  }

  ({String emoji, String title, String description}) get viewerArchetype {
    if (topCategory == 'Anime') {
      return (
        emoji: '⚡',
        title: 'Leyenda del Anime',
        description:
            'Nunca te saltas un arco épico y siempre tienes un episodio más listo.',
      );
    }
    if (topCategory == 'TV en Vivo') {
      return (
        emoji: '📺',
        title: 'Rey del Zapping en Vivo',
        description:
            'Deportes, noticias y canales en vivo 24/7: nunca te pierdes el momento exacto.',
      );
    }
    if (topCategory == 'Películas') {
      return (
        emoji: '🎬',
        title: 'Cinéfilo de Corazón',
        description:
            'Disfrutas el séptimo arte en pantalla completa, de estrenos a clásicos eternos.',
      );
    }
    return (
      emoji: '🍿',
      title: 'Maestro del Maratón',
      description:
          '"Solo un capítulo más" es tu frase favorita — y con precarga instantánea, ni parpadeas.',
    );
  }
}

/// Totales acumulados de un día calendario UTC, en el formato que acepta el
/// relay (`tvMinutes` double, `tvSessions`/`tvOpens` int). No es un delta.
@immutable
class TvDailyTotals {
  const TvDailyTotals({
    required this.minutes,
    required this.sessions,
    required this.opens,
  });

  final double minutes;
  final int sessions;
  final int opens;

  bool get isEmpty => minutes == 0 && sessions == 0 && opens == 0;
}

/// Motor de estadísticas anuales («Tu Año en InútilTV») portado desde Inútil Music,
/// aislado por `uid` en `SharedPreferences` y respaldado en Firestore
/// (`users/{uid}/data/tv_wrapped_<year>`) incluyendo `dailyCounters`.
class InutilTvWrappedService {
  InutilTvWrappedService._();
  static final InutilTvWrappedService instance = InutilTvWrappedService._();

  static const prefsPrefix = 'inutiltv_wrapped_stats_v1_';
  static const dailyKeyPrefix = 'inutiltv_daily_usage_v1';
  static const _maxStoredTitles = 100;
  static const _maxStoredDays = 400;
  static const _dailyRetentionDays = 7;

  final Map<int, _TvYearBucket> _buckets = {};
  Timer? _persistTimer;
  Timer? _cloudTimer;
  String? _lastCountedSessionKey;

  /// Contadores acumulados por día calendario UTC (`YYYYMMDD`), la fuente de la
  /// telemetría diaria que sube al relay (`tvMinutes`/`tvSessions`/`tvOpens`).
  final Map<String, _TvDayUsage> _dailyUsage = {};
  bool _dailyHydrated = false;
  String? _dailyHydratedKey;

  String? _uidOverride;
  DateTime Function() _clock = DateTime.now;

  @visibleForTesting
  set uidForTesting(String? uid) => _uidOverride = uid;

  @visibleForTesting
  set clockForTesting(DateTime Function()? clock) =>
      _clock = clock ?? DateTime.now;

  String _uidForScope() =>
      (_uidOverride ?? InutilAuthService.instance.currentUser?.uid ?? '')
          .trim();

  /// Clave del cubo anual aislada por `uid`: `inutiltv_wrapped_stats_v1_<uid>_<año>`.
  @visibleForTesting
  String prefsKeyForYear(int year, {String? uid}) {
    final cleanUid = (uid ?? _uidForScope()).trim();
    if (cleanUid.isEmpty) return '$prefsPrefix$year';
    return '$prefsPrefix${cleanUid}_$year';
  }

  /// Clave de contabilidad diaria aislada por `uid`: `inutiltv_daily_usage_v1_<uid>`.
  @visibleForTesting
  String dailyKeyForScope({String? uid}) {
    final cleanUid = (uid ?? _uidForScope()).trim();
    if (cleanUid.isEmpty) return dailyKeyPrefix;
    return '${dailyKeyPrefix}_$cleanUid';
  }

  bool get _canSyncCloud =>
      InutilAuthService.instance.currentUser?.idToken.isNotEmpty == true &&
      InutilAuthService.instance.isAccessAllowed;

  /// Cambió la cuenta en este dispositivo (login, cambio de cuenta, logout).
  /// Cancela timers pendientes, limpia los contadores en memoria de la cuenta
  /// anterior y recarga el año + contabilidad diaria de la cuenta activa.
  Future<void> onAccountSwitch() async {
    _persistTimer?.cancel();
    _cloudTimer?.cancel();
    _persistTimer = null;
    _cloudTimer = null;
    _buckets.clear();
    _dailyUsage.clear();
    _dailyHydrated = false;
    _dailyHydratedKey = null;
    _lastCountedSessionKey = null;

    if (_uidForScope().isEmpty) return;
    await _loadBucket(_clock().year);
    await _hydrateDaily();
  }

  /// Registra segundos reales de visualización desde `PlayerScreen` o `TvScreen`.
  void recordWatchDelta({
    required String id,
    required String title,
    required String category,
    String? posterUrl,
    required int deltaSeconds,
  }) {
    final cleanId = id.trim();
    if (cleanId.isEmpty || deltaSeconds <= 0 || deltaSeconds > 120) return;

    final now = _clock();
    final bucket =
        _buckets.putIfAbsent(now.year, () => _TvYearBucket(now.year));
    bucket.totalSeconds += deltaSeconds;
    bucket.hourBuckets[now.hour] =
        (bucket.hourBuckets[now.hour] ?? 0) + deltaSeconds;
    bucket.categorySeconds[category] =
        (bucket.categorySeconds[category] ?? 0) + deltaSeconds;
    final dayKey =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    bucket.activeDays.add(dayKey);

    var addPlay = 0;
    final sessionKey = '${dayKey}_$cleanId';
    if (_lastCountedSessionKey != sessionKey) {
      _lastCountedSessionKey = sessionKey;
      addPlay = 1;
      bucket.totalSessions += 1;
    }

    final utcNow = now.toUtc();
    final utcBucket = utcNow.year == now.year
        ? bucket
        : _buckets.putIfAbsent(utcNow.year, () => _TvYearBucket(utcNow.year));
    final utcDayKey = _utcDayKey(utcNow);
    final utcCounter = utcBucket.dayFor(utcDayKey);
    utcCounter.seconds += deltaSeconds;
    final alreadySeenInDaily =
        _dailyUsage[utcDayKey]?.sessionIds.contains(cleanId) ?? false;
    if (!alreadySeenInDaily && utcCounter.sessionIds.add(cleanId)) {
      utcCounter.plays += 1;
    }

    final prev = bucket.titles[cleanId];
    bucket.titles[cleanId] = TvWrappedTitleStat(
      id: cleanId,
      title: title.trim().isNotEmpty ? title.trim() : 'Título',
      category: category,
      posterUrl: (posterUrl?.isNotEmpty == true) ? posterUrl : prev?.posterUrl,
      plays: (prev?.plays ?? 0) + addPlay,
      seconds: (prev?.seconds ?? 0) + deltaSeconds,
    );

    // Contabilidad diaria (día calendario UTC, no local como `activeDays`): es la
    // fuente del reporte al relay. Se persiste enseguida porque en Android TV la
    // app la matan sin avisar y el cierre nunca llega a ocurrir.
    unawaited(_noteDay(utcNow, deltaSeconds: deltaSeconds, sessionId: cleanId));

    _schedulePersist();
  }

  /// Suma una apertura de app al día calendario UTC en curso. La llama el gate de
  /// sesión en el arranque en primer plano / `resumed`, que es el hook que ya
  /// existía; no se le agregaron timers ni polls a este servicio.
  void noteAppOpen() {
    final utcNow = _clock().toUtc();
    final utcBucket =
        _buckets.putIfAbsent(utcNow.year, () => _TvYearBucket(utcNow.year));
    utcBucket.dayFor(_utcDayKey(utcNow)).opens += 1;
    _schedulePersist();
    unawaited(_noteDay(utcNow, opens: 1));
  }

  /// Totales acumulados por día calendario UTC (`YYYYMMDD`), ordenados del más
  /// viejo al más nuevo, listos para el reporte diario. Minutos, no segundos.
  Future<Map<String, TvDailyTotals>> dailyTotalsUtc() async {
    await _hydrateDaily();
    final keys = _dailyUsage.keys.toList()..sort();
    return {for (final k in keys) k: _dailyUsage[k]!.asTotals()};
  }

  /// Acumula en el día UTC indicado y deja la contabilidad lista para el cierre.
  Future<void> _noteDay(
    DateTime utcNow, {
    int deltaSeconds = 0,
    String? sessionId,
    int opens = 0,
  }) async {
    final dayKey = _utcDayKey(utcNow);
    final scopedKey = dailyKeyForScope();
    if (_dailyHydratedKey != null && _dailyHydratedKey != scopedKey) {
      _dailyUsage.clear();
      _dailyHydrated = false;
    }
    final day = _dailyUsage.putIfAbsent(dayKey, () => _TvDayUsage());
    day.seconds += deltaSeconds;
    if (sessionId != null && day.sessionIds.add(sessionId)) {
      day.sessions += 1;
    }
    day.opens += opens;
    await _persistDaily(scopedKey: scopedKey);
  }

  /// Carga del disco la contabilidad diaria que quedó pendiente tras un cierre sin
  /// reporte. Lo ya visto en esta sesión manda sobre lo del disco: el proceso actual
  /// es la fuente de sus propios contadores.
  Future<void> _hydrateDaily() async {
    final scopedKey = dailyKeyForScope();
    if (_dailyHydrated && _dailyHydratedKey == scopedKey) return;
    if (_dailyHydratedKey != null && _dailyHydratedKey != scopedKey) {
      _dailyUsage.clear();
    }
    _dailyHydrated = true;
    _dailyHydratedKey = scopedKey;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(scopedKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (value is! Map) continue;
        final dayKey = entry.key.toString();
        final fromDisk = _TvDayUsage.fromMap(value.cast<String, dynamic>());
        final current = _dailyUsage[dayKey];
        if (current == null) {
          _dailyUsage[dayKey] = fromDisk;
          continue;
        }
        if (fromDisk.seconds > current.seconds) {
          current.seconds = fromDisk.seconds;
        }
        if (fromDisk.sessions > current.sessions) {
          current.sessions = fromDisk.sessions;
        }
        if (fromDisk.opens > current.opens) current.opens = fromDisk.opens;
        current.sessionIds.addAll(fromDisk.sessionIds);
      }
    } catch (e) {
      debugPrint('[TvWrapped] Daily hydrate err: $e');
    }
  }

  Future<void> _persistDaily({String? scopedKey}) async {
    try {
      final sp = await SharedPreferences.getInstance();
      _pruneDaily();
      final out = <String, dynamic>{};
      for (final entry in _dailyUsage.entries) {
        out[entry.key] = entry.value.toMap();
      }
      await sp.setString(scopedKey ?? dailyKeyForScope(), jsonEncode(out));
    } catch (e) {
      debugPrint('[TvWrapped] Daily persist err: $e');
    }
  }

  /// Deja sólo los últimos `_dailyRetentionDays` días en la clave diaria activa.
  void _pruneDaily() {
    final cutoff = _clock().toUtc().subtract(
          const Duration(days: _dailyRetentionDays - 1),
        );
    final cutoffKey = _utcDayKey(cutoff);
    _dailyUsage.removeWhere((day, _) => day.compareTo(cutoffKey) < 0);
  }

  static String _utcDayKey(DateTime utc) {
    final t = utc.isUtc ? utc : utc.toUtc();
    return '${t.year}${t.month.toString().padLeft(2, '0')}'
        '${t.day.toString().padLeft(2, '0')}';
  }

  /// Reinicia la contabilidad diaria en memoria (pruebas): deja solo lo que quedó
  /// en el disco, que es exactamente lo que vería la app tras un reinicio.
  @visibleForTesting
  void resetDailyCountersForTest() {
    _dailyUsage.clear();
    _dailyHydrated = false;
    _dailyHydratedKey = null;
    _lastCountedSessionKey = null;
  }

  /// Limpia todo el estado en memoria (pruebas).
  @visibleForTesting
  void resetAllForTest() {
    _persistTimer?.cancel();
    _cloudTimer?.cancel();
    _persistTimer = null;
    _cloudTimer = null;
    _buckets.clear();
    _dailyUsage.clear();
    _dailyHydrated = false;
    _dailyHydratedKey = null;
    _lastCountedSessionKey = null;
    _uidOverride = null;
    _clock = DateTime.now;
  }

  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(
      const Duration(seconds: 12),
      () => unawaited(persistNow()),
    );
    _cloudTimer?.cancel();
    _cloudTimer = Timer(
      const Duration(seconds: 45),
      () => unawaited(syncCurrentYearToCloud()),
    );
  }

  Future<void> persistNow({int? year}) async {
    final targetYear = year ?? _clock().year;
    final bucket = _buckets[targetYear];
    if (bucket == null) return;
    try {
      final sp = await SharedPreferences.getInstance();
      final key = prefsKeyForYear(targetYear);
      if (!bucket.hydratedFromDisk) {
        final raw = sp.getString(key);
        if (raw != null && raw.isNotEmpty) {
          bucket.mergeFrom(_TvYearBucket.fromJsonString(targetYear, raw));
        }
        bucket.hydratedFromDisk = true;
      }
      bucket.prune(_maxStoredTitles, _maxStoredDays);
      await sp.setString(key, bucket.toJsonString());
    } catch (e) {
      debugPrint('[TvWrapped] Local persist err: $e');
    }
  }

  Future<_TvYearBucket> _loadBucket(int year) async {
    final bucket = _buckets.putIfAbsent(year, () => _TvYearBucket(year));
    if (!bucket.hydratedFromDisk) {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(prefsKeyForYear(year));
      if (raw != null && raw.isNotEmpty) {
        bucket.mergeFrom(_TvYearBucket.fromJsonString(year, raw));
      }
      bucket.hydratedFromDisk = true;
    }
    return bucket;
  }

  /// Fusiona los máximos de `_dailyUsage` (año coincidente) dentro de `bucket.days`
  /// para garantizar que `dailyCounters` siempre refleje lo visto incluso tras
  /// reinicios antes de persistir el bucket anual.
  Future<void> _foldDailyIntoBucket(_TvYearBucket bucket) async {
    await _hydrateDaily();
    final prefix = bucket.year.toString();
    _dailyUsage.forEach((dayKey, usage) {
      if (!dayKey.startsWith(prefix) || dayKey.length != 8) return;
      final c = bucket.dayFor(dayKey);
      if (usage.seconds > c.seconds) c.seconds = usage.seconds;
      if (usage.sessions > c.plays) c.plays = usage.sessions;
      if (usage.opens > c.opens) c.opens = usage.opens;
    });
  }

  Future<void> syncCurrentYearToCloud({int? year}) async {
    if (!_canSyncCloud) return;
    final targetYear = year ?? _clock().year;
    try {
      final bucket = await _loadBucket(targetYear);
      await _foldDailyIntoBucket(bucket);
      if (bucket.totalSeconds == 0 &&
          bucket.totalSessions == 0 &&
          bucket.days.isEmpty) {
        return;
      }
      final uid = InutilAuthService.instance.currentUser!.uid;
      bucket.prune(_maxStoredTitles, _maxStoredDays);
      final payload = bucket.toMap();
      final taste = TvTasteProfileService.instance.computeSummary();
      if (taste.hasSignals) {
        payload['topGenres'] = [
          for (final g in taste.topGenres(6))
            {
              'id': g.key,
              'label': TvTasteProfileService.labelForGenre(g.key),
              'weight': g.value,
            },
        ];
        payload['formatRatio'] = taste.formatRatio;
        payload['completionRate'] = taste.completionRate;
        payload['preferredAudio'] = taste.preferredAudio;
      }
      await InutilFirestoreService.instance.setDocument(
        'users/$uid/data/tv_wrapped_$targetYear',
        payload,
      );
    } catch (e) {
      debugPrint('[TvWrapped] Cloud push err: $e');
    }
  }

  Future<void> pullYearFromCloud({int? year}) async {
    if (!_canSyncCloud) return;
    final targetYear = year ?? _clock().year;
    try {
      final uid = InutilAuthService.instance.currentUser!.uid;
      final remote = await InutilFirestoreService.instance.getDocument(
        'users/$uid/data/tv_wrapped_$targetYear',
      );
      if (remote == null) return;
      final remoteBucket = _TvYearBucket.fromMap(targetYear, remote);
      final local = await _loadBucket(targetYear);
      local.mergeTakingMax(remoteBucket);
      local.prune(_maxStoredTitles, _maxStoredDays);
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        prefsKeyForYear(targetYear, uid: uid),
        local.toJsonString(),
      );
    } catch (e) {
      debugPrint('[TvWrapped] Cloud pull err: $e');
    }
  }

  /// Construye el mapa de Firestore / disco del año actual sin tocar la red
  /// (expuesto para pruebas de esquema como `dailyCounters`).
  @visibleForTesting
  Future<Map<String, dynamic>> exportYearMapForTest({int? year}) async {
    final targetYear = year ?? _clock().year;
    final bucket = await _loadBucket(targetYear);
    await _foldDailyIntoBucket(bucket);
    bucket.prune(_maxStoredTitles, _maxStoredDays);
    return bucket.toMap();
  }

  /// Construye el resumen del año (complementando con `WatchHistory` si aún no
  /// hay suficientes segundos registrados en el motor nuevo).
  Future<InutilTvWrappedSummary> buildSummary({int? year}) async {
    final targetYear = year ?? _clock().year;
    final bucket = await _loadBucket(targetYear);

    if (bucket.totalSeconds >= 60 && bucket.titles.isNotEmpty) {
      final top = bucket.titles.values.toList()
        ..sort((a, b) => b.seconds.compareTo(a.seconds));
      var peakHour = 21;
      var peakSec = -1;
      bucket.hourBuckets.forEach((h, s) {
        if (s > peakSec) {
          peakSec = s;
          peakHour = h;
        }
      });
      return InutilTvWrappedSummary(
        year: targetYear,
        totalSeconds: bucket.totalSeconds,
        totalSessions: bucket.totalSessions,
        topTitles: top.take(5).toList(),
        categorySeconds: Map<String, int>.from(bucket.categorySeconds),
        activeDaysCount: bucket.activeDays.length.clamp(1, 366),
        peakHour: peakHour,
      );
    }

    // Fallback amigable desde el historial real de WatchHistory
    await WatchHistory().load();
    final hist = WatchHistory().items;
    if (hist.isEmpty) {
      return InutilTvWrappedSummary(
        year: targetYear,
        totalSeconds: 0,
        totalSessions: 0,
        topTitles: const [],
        categorySeconds: const {},
        activeDaysCount: 0,
        peakHour: 21,
        fromHistoryFallback: true,
      );
    }

    var totalSec = 0;
    final catSec = <String, int>{};
    final stats = <TvWrappedTitleStat>[];
    for (final h in hist) {
      final sec = h.positionSec > 30 ? h.positionSec.round() : 1200;
      totalSec += sec;
      final cat = h.isAnime ? 'Anime' : (h.isSeries ? 'Series' : 'Películas');
      catSec[cat] = (catSec[cat] ?? 0) + sec;
      stats.add(TvWrappedTitleStat(
        id: h.id,
        title: h.title,
        category: cat,
        posterUrl: h.poster,
        plays: 1,
        seconds: sec,
      ));
    }
    stats.sort((a, b) => b.seconds.compareTo(a.seconds));

    return InutilTvWrappedSummary(
      year: targetYear,
      totalSeconds: totalSec,
      totalSessions: hist.length,
      topTitles: stats.take(5).toList(),
      categorySeconds: catSec,
      activeDaysCount: hist.length.clamp(1, 30),
      peakHour: 21,
      fromHistoryFallback: true,
    );
  }
}

/// Contadores de un día calendario UTC, persistidos en SharedPreferences para que
/// sobrevivan a los cierres bruscos de Android TV.
class _TvDayUsage {
  _TvDayUsage();

  int seconds = 0;
  int sessions = 0;
  int opens = 0;

  /// Títulos vistos hoy: la primera vez que aparece uno se cuenta la sesión, y la
  /// lista se guarda para no contar dos veces la misma tras un reinicio.
  final Set<String> sessionIds = {};

  TvDailyTotals asTotals() => TvDailyTotals(
        minutes: double.parse((seconds / 60).toStringAsFixed(1)),
        sessions: sessions,
        opens: opens,
      );

  Map<String, dynamic> toMap() => <String, dynamic>{
        'seconds': seconds,
        'sessions': sessions,
        'opens': opens,
        'sessionIds': sessionIds.toList(),
      };

  factory _TvDayUsage.fromMap(Map<String, dynamic> m) => _TvDayUsage()
    ..seconds = (m['seconds'] as num?)?.toInt() ?? 0
    ..sessions = (m['sessions'] as num?)?.toInt() ?? 0
    ..opens = (m['opens'] as num?)?.toInt() ?? 0
    ..sessionIds.addAll(
      ((m['sessionIds'] as List?) ?? const <dynamic>[])
          .map((e) => e.toString()),
    );
}

class _TvDayCounters {
  _TvDayCounters({required this.dayKey});

  final String dayKey;
  int seconds = 0;
  int plays = 0;
  int opens = 0;
  final Set<String> sessionIds = {};
}

class _TvYearBucket {
  _TvYearBucket(this.year);

  final int year;
  int totalSeconds = 0;
  int totalSessions = 0;
  final Map<String, TvWrappedTitleStat> titles = {};
  final Map<String, int> categorySeconds = {};
  final Map<int, int> hourBuckets = {};
  final Set<String> activeDays = {};
  final Map<String, _TvDayCounters> days = {};
  bool hydratedFromDisk = false;

  _TvDayCounters dayFor(String dayKey) =>
      days.putIfAbsent(dayKey, () => _TvDayCounters(dayKey: dayKey));

  void mergeFrom(_TvYearBucket other) {
    totalSeconds += other.totalSeconds;
    totalSessions += other.totalSessions;
    activeDays.addAll(other.activeDays);
    other.categorySeconds.forEach((k, v) {
      categorySeconds[k] = (categorySeconds[k] ?? 0) + v;
    });
    other.hourBuckets.forEach((k, v) {
      hourBuckets[k] = (hourBuckets[k] ?? 0) + v;
    });
    other.titles.forEach((k, v) {
      final cur = titles[k];
      if (cur == null) {
        titles[k] = v;
      } else {
        titles[k] = TvWrappedTitleStat(
          id: cur.id,
          title: cur.title,
          category: cur.category,
          posterUrl: cur.posterUrl ?? v.posterUrl,
          plays: cur.plays + v.plays,
          seconds: cur.seconds + v.seconds,
        );
      }
    });
    other.days.forEach((k, v) {
      final cur = dayFor(k);
      cur.seconds += v.seconds;
      cur.plays += v.plays;
      cur.opens += v.opens;
      cur.sessionIds.addAll(v.sessionIds);
    });
  }

  void mergeTakingMax(_TvYearBucket remote) {
    if (remote.totalSeconds > totalSeconds) totalSeconds = remote.totalSeconds;
    if (remote.totalSessions > totalSessions) {
      totalSessions = remote.totalSessions;
    }
    activeDays.addAll(remote.activeDays);
    remote.categorySeconds.forEach((k, v) {
      final cur = categorySeconds[k] ?? 0;
      if (v > cur) categorySeconds[k] = v;
    });
    remote.hourBuckets.forEach((k, v) {
      final cur = hourBuckets[k] ?? 0;
      if (v > cur) hourBuckets[k] = v;
    });
    remote.titles.forEach((k, v) {
      final cur = titles[k];
      if (cur == null || v.seconds > cur.seconds) {
        titles[k] = v;
      }
    });
    remote.days.forEach((k, v) {
      final cur = dayFor(k);
      if (v.seconds > cur.seconds) cur.seconds = v.seconds;
      if (v.plays > cur.plays) cur.plays = v.plays;
      if (v.opens > cur.opens) cur.opens = v.opens;
    });
  }

  void prune(int maxTitles, [int maxDays = 400]) {
    if (titles.length > maxTitles) {
      final sorted = titles.entries.toList()
        ..sort((a, b) => b.value.seconds.compareTo(a.value.seconds));
      titles
        ..clear()
        ..addEntries(sorted.take(maxTitles));
    }
    if (days.length > maxDays) {
      final sortedDays = days.keys.toList()..sort();
      final drop = sortedDays.length - maxDays;
      for (var i = 0; i < drop; i++) {
        days.remove(sortedDays[i]);
      }
    }
  }

  Map<String, dynamic> toMap() {
    final sortedDays = days.values.toList()
      ..sort((a, b) => a.dayKey.compareTo(b.dayKey));
    return <String, dynamic>{
      'year': year,
      'totalSeconds': totalSeconds,
      'totalSessions': totalSessions,
      'titles': titles.values.map((e) => e.toJson()).toList(),
      'categorySeconds': categorySeconds,
      'hourBuckets': hourBuckets.map((k, v) => MapEntry(k.toString(), v)),
      'activeDays': activeDays.toList(),
      'dailyCounters': sortedDays
          .map(
            (c) => <String, dynamic>{
              'day': c.dayKey,
              'seconds': c.seconds,
              'plays': c.plays,
              'opens': c.opens,
            },
          )
          .toList(growable: false),
      'updatedAt': DateTime.now().toIso8601String(),
    };
  }

  String toJsonString() => jsonEncode(toMap());

  factory _TvYearBucket.fromJsonString(int year, String raw) {
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return _TvYearBucket.fromMap(year, m);
    } catch (_) {
      return _TvYearBucket(year);
    }
  }

  factory _TvYearBucket.fromMap(int year, Map<String, dynamic> m) {
    final b = _TvYearBucket(year)
      ..totalSeconds = (m['totalSeconds'] as num?)?.toInt() ?? 0
      ..totalSessions = (m['totalSessions'] as num?)?.toInt() ?? 0;
    final rawTitles = m['titles'];
    if (rawTitles is List) {
      for (final t in rawTitles) {
        if (t is Map) {
          final st = TvWrappedTitleStat.fromJson(t.cast<String, dynamic>());
          if (st.id.isNotEmpty) b.titles[st.id] = st;
        }
      }
    }
    final rawCats = m['categorySeconds'];
    if (rawCats is Map) {
      rawCats.forEach((k, v) {
        b.categorySeconds[k.toString()] = (v as num?)?.toInt() ?? 0;
      });
    }
    final rawHours = m['hourBuckets'];
    if (rawHours is Map) {
      rawHours.forEach((k, v) {
        final h = int.tryParse(k.toString());
        if (h != null) b.hourBuckets[h] = (v as num?)?.toInt() ?? 0;
      });
    }
    final rawDays = m['activeDays'];
    if (rawDays is List) {
      b.activeDays.addAll(rawDays.map((e) => e.toString()));
    }
    final rawDaily = m['dailyCounters'];
    if (rawDaily is List) {
      for (final item in rawDaily) {
        if (item is! Map) continue;
        final dayKey = item['day']?.toString().trim() ?? '';
        if (dayKey.length != 8) continue;
        final c = b.dayFor(dayKey)
          ..seconds = (item['seconds'] as num?)?.toInt() ?? 0
          ..plays = (item['plays'] as num?)?.toInt() ?? 0
          ..opens = (item['opens'] as num?)?.toInt() ?? 0;
        if (c.seconds == 0 && c.plays == 0 && c.opens == 0) {
          b.days.remove(dayKey);
        }
      }
    }
    return b;
  }
}
