import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_auth_service.dart';
import 'firebase_config.dart';
import 'firebase_firestore_service.dart';

/// Reporte diario de telemetría de INUTIX ARCADE al relay
/// (`POST {BASE}/metrics/<uid>/daily`), mismo contrato que Music y TV.
///
/// Cuerpo: total acumulado del día UTC (`arcadeMinutes`, `arcadeSessions`,
/// `arcadeOpens`, `source: "arcade"`, `day: YYYYMMDD`). El relay hace merge
/// por columna, así que reenviar el total es idempotente. Se dispara al
/// cerrar la sesión (dispose del host/cliente) y con gap de 15 min si el
/// total creció; sin timers ni polls nuevos.
///
/// `opens` cuenta aperturas de sesión en línea (host o invitado): es la
/// señal de uso que la app puede contar sin tocar la pantalla de catálogo.
class ArcadeDailyUsageService {
  ArcadeDailyUsageService._();
  static final ArcadeDailyUsageService instance = ArcadeDailyUsageService._();

  static const String _countersKey = 'inutiltv_arcade_daily_v1';
  static const String _sentKey = 'inutiltv_arcade_report_sent_v1';
  static const String _firstSessionKey = 'inutiltv_arcade_first_online_v1';
  static const String _firstPlayKey = 'inutiltv_arcade_first_play_v1';
  static const Duration trialLength = Duration(days: 2);
  static const Duration minGapBetweenReports = Duration(minutes: 15);

  DateTime? _sessionStartedAt;
  bool _flushing = false;
  DateTime Function() _clock = DateTime.now;

  @visibleForTesting
  set clockForTesting(DateTime Function()? clock) =>
      _clock = clock ?? DateTime.now;

  static String _utcDayKey(DateTime utc) {
    final t = utc.isUtc ? utc : utc.toUtc();
    return '${t.year}${t.month.toString().padLeft(2, '0')}'
        '${t.day.toString().padLeft(2, '0')}';
  }

  void noteSessionStart() {
    _sessionStartedAt ??= _clock();
    unawaited(_recordFirstSession());
    unawaited(_recordFirstPlay());
    unawaited(_bump(sessions: 1, opens: 1));
  }

  /// Primera partida Arcade (local u online): arranca el trial de 2 dias.
  void notePlay() => unawaited(_recordFirstPlay());

  /// Arcade desbloqueado si: nunca jugaste (trial por empezar), trial
  /// vigente, o suscripcion paga (relay: GET metrics/<uid>/subscription).
  /// Switch maestro (servidor): false = todo gratis, sin paywall.
  Future<bool> paywallEnabled() async {
    try {
      return await InutilFirestoreService.instance.isArcadePaywallEnabled();
    } catch (_) {
      return false;
    }
  }

  Future<bool> isArcadeUnlocked() async {
    if (!await paywallEnabled()) return true; // switch apagado
    final user = InutilAuthService.instance.currentUser;
    if (user == null) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final first = DateTime.tryParse(prefs.getString(_firstPlayKey) ?? '');
      if (first == null) return true;
      if (_clock().toUtc().isBefore(first.add(trialLength))) return true;
    } catch (_) {}
    try {
      return await InutilFirestoreService.instance.isSubscriptionPaid(user.uid);
    } catch (_) {
      return false;
    }
  }

  Future<void> _recordFirstPlay() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_firstPlayKey) == null) {
        await prefs.setString(_firstPlayKey, _clock().toUtc().toIso8601String());
      }
    } catch (_) {}
  }

  /// Trial de Arcade en línea: 2 días desde la PRIMERA sesión en línea
  /// (no desde el registro). Autoritativo es el hub Go; esto solo evita
  /// abrir la sala localmente cuando ya venció.
  Future<bool> trialExpiredLocal() async {
    if (!await paywallEnabled()) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_firstSessionKey);
      if (raw == null) return false;
      final first = DateTime.tryParse(raw);
      return first != null && _clock().toUtc().isAfter(first.add(trialLength));
    } catch (_) {
      return false;
    }
  }

  Future<void> _recordFirstSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_firstSessionKey) == null) {
        await prefs.setString(_firstSessionKey, _clock().toUtc().toIso8601String());
      }
    } catch (_) {}
  }

  void noteSessionEnd() {
    final started = _sessionStartedAt;
    _sessionStartedAt = null;
    if (started == null) return;
    final seconds = _clock().difference(started).inSeconds.clamp(0, 1 << 31);
    if (seconds > 0) unawaited(_bump(seconds: seconds));
    unawaited(flush());
  }

  Future<void> _bump({int seconds = 0, int sessions = 0, int opens = 0}) async {
    final user = InutilAuthService.instance.currentUser;
    if (user == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_countersKey);
      final all = raw == null
          ? <String, dynamic>{}
          : (jsonDecode(raw) as Map).cast<String, dynamic>();
      final day = _utcDayKey(_clock().toUtc());
      final key = '${user.uid}|$day';
      final cur = (all[key] as Map?)?.cast<String, dynamic>() ?? {};
      cur['seconds'] = ((cur['seconds'] as num?)?.toInt() ?? 0) + seconds;
      cur['sessions'] = ((cur['sessions'] as num?)?.toInt() ?? 0) + sessions;
      cur['opens'] = ((cur['opens'] as num?)?.toInt() ?? 0) + opens;
      all[key] = cur;
      await prefs.setString(_countersKey, jsonEncode(all));
    } catch (e) {
      debugPrint('[ArcadeDailyUsage] bump err: $e');
    }
  }

  Future<bool> flush() async {
    if (_flushing) return false;
    final user = InutilAuthService.instance.currentUser;
    if (user == null || user.idToken.isEmpty) return false;
    if (!InutilAuthService.instance.isAccessAllowed) return false;
    if (!FirebaseConfig.dailyReportEndpointIsRelay) return false;
    _flushing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_countersKey);
      if (raw == null || raw.isEmpty) return false;
      final all = (jsonDecode(raw) as Map).cast<String, dynamic>();
      final now = _clock().toUtc();
      final day = _utcDayKey(now);
      final key = '${user.uid}|$day';
      final cur = (all[key] as Map?)?.cast<String, dynamic>();
      if (cur == null) return false;
      final seconds = (cur['seconds'] as num?)?.toInt() ?? 0;
      final sessions = (cur['sessions'] as num?)?.toInt() ?? 0;
      final opens = (cur['opens'] as num?)?.toInt() ?? 0;
      if (seconds <= 0 && sessions <= 0 && opens <= 0) return false;
      final minutes = double.parse((seconds / 60).toStringAsFixed(1));
      final sent = prefs.getString(_sentKey);
      if (sent != null) {
        final parts = sent.split('|');
        if (parts.length == 6 &&
            parts[0] == user.uid &&
            parts[1] == day &&
            double.tryParse(parts[2]) != null &&
            int.tryParse(parts[3]) != null &&
            int.tryParse(parts[4]) != null &&
            int.tryParse(parts[5]) != null) {
          final grew = minutes > double.parse(parts[2]) ||
              sessions > int.parse(parts[3]) ||
              opens > int.parse(parts[4]);
          if (!grew) return false;
          final postedAt =
              DateTime.fromMillisecondsSinceEpoch(int.parse(parts[5]), isUtc: true);
          if (now.difference(postedAt) < minGapBetweenReports) return false;
        }
      }
      final resp = await InutilFirestoreService.instance.postDailyMetrics(
        uid: user.uid,
        body: <String, dynamic>{
          'arcadeMinutes': minutes,
          'arcadeSessions': sessions,
          'arcadeOpens': opens,
          'source': 'arcade',
          'day': day,
        },
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) return false;
      await prefs.setString(_sentKey, '$key|$minutes|$sessions|$opens|${now.millisecondsSinceEpoch}');
      return true;
    } catch (e) {
      debugPrint('[ArcadeDailyUsage] flush err: $e');
      return false;
    } finally {
      _flushing = false;
    }
  }

  @visibleForTesting
  void resetForTest() {
    _sessionStartedAt = null;
    _flushing = false;
    _clock = DateTime.now;
  }
}
