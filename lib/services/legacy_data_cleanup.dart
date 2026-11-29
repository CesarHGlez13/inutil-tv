import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_auth_service.dart';
import 'inutil_wrapped_service.dart';
import 'tv_daily_usage_service.dart';

/// Limpieza ÚNICA (una vez por cuenta, al iniciar sesión o arrancar con sesión
/// activa) de las claves locales que versiones anteriores guardaban **por
/// dispositivo** sin `uid` y que contaminaban cuentas compartiendo equipo.
///
/// Reglas:
/// 1. Cubos anuales (`inutiltv_wrapped_stats_v1_<año>`) y contabilidad diaria
///    (`inutiltv_daily_usage_v1`): si aún no se procesó NINGUNA cuenta en este
///    dispositivo (`done.isEmpty`), se **adoptan** renombrándolas a la clave con
///    `uid` de esta primera cuenta (para no perder el progreso del usuario
///    único). Las cuentas siguientes las **borran** sin heredarlas.
/// 2. Marker del reporte diario (`inutiltv_daily_report_sent_v1`): se limpia
///    una vez por dispositivo para permitir la reescritura incremental completa.
class InutilTvLegacyDataCleanup {
  InutilTvLegacyDataCleanup._();
  static final InutilTvLegacyDataCleanup instance =
      InutilTvLegacyDataCleanup._();

  /// Lista de `uid` ya procesados en ESTE dispositivo.
  static const String cleanupFlagKey = 'inutiltv_legacy_data_cleanup_v1';

  /// Patrón de la clave anual legada sin `uid`: `<prefsPrefix><4 dígitos>`.
  static final RegExp legacyBucketKeyPattern =
      RegExp('^${InutilTvWrappedService.prefsPrefix}\\d{4}\$');

  static const String legacyDailyKey = InutilTvWrappedService.dailyKeyPrefix;

  String? _uid;

  @visibleForTesting
  set uidForTesting(String? uid) => _uid = uid;

  bool _running = false;

  Future<Map<String, dynamic>?> runOnce({String? uid}) async {
    if (_running) return null;
    _running = true;
    try {
      final targetUid = (uid ??
              _uid ??
              InutilAuthService.instance.currentUser?.uid ??
              '')
          .trim();
      if (targetUid.isEmpty) return null;

      final prefs = await SharedPreferences.getInstance();
      final done = List<String>.from(
        prefs.getStringList(cleanupFlagKey) ?? const <String>[],
      );
      if (done.contains(targetUid)) return null;

      final isFirstAccount = done.isEmpty;
      final adopted = <String>[];
      final deleted = <String>[];

      // 1. Cubos anuales sin uid: inutiltv_wrapped_stats_v1_<año>
      final legacyYearKeys = prefs
          .getKeys()
          .where((k) => legacyBucketKeyPattern.hasMatch(k))
          .toList(growable: false)
        ..sort();
      for (final key in legacyYearKeys) {
        final year = key.substring(InutilTvWrappedService.prefsPrefix.length);
        final scopedKey =
            '${InutilTvWrappedService.prefsPrefix}${targetUid}_$year';
        final raw = prefs.getString(key);
        if (isFirstAccount && raw != null && raw.isNotEmpty) {
          if (!prefs.containsKey(scopedKey)) {
            await prefs.setString(scopedKey, raw);
          }
          adopted.add(scopedKey);
        } else {
          deleted.add(key);
        }
        await prefs.remove(key);
      }

      // 2. Contabilidad diaria legada sin uid: inutiltv_daily_usage_v1
      if (prefs.containsKey(legacyDailyKey)) {
        final scopedDaily = '${legacyDailyKey}_$targetUid';
        final rawDaily = prefs.getString(legacyDailyKey);
        if (isFirstAccount && rawDaily != null && rawDaily.isNotEmpty) {
          if (!prefs.containsKey(scopedDaily)) {
            await prefs.setString(scopedDaily, rawDaily);
          }
          adopted.add(scopedDaily);
        } else {
          deleted.add(legacyDailyKey);
        }
        await prefs.remove(legacyDailyKey);
      }

      // 3. Limpiar marker viejo en primera migración del dispositivo para
      //    permitir el re-reporte incremental completo al relay.
      final resets = <String>[];
      if (isFirstAccount && prefs.containsKey(TvDailyUsageService.sentKey)) {
        await prefs.remove(TvDailyUsageService.sentKey);
        resets.add(TvDailyUsageService.sentKey);
      }

      done.add(targetUid);
      await prefs.setStringList(cleanupFlagKey, done);

      if (adopted.isNotEmpty || deleted.isNotEmpty || resets.isNotEmpty) {
        debugPrint(
          '[TvLegacyCleanup] uid=$targetUid adoptadas=${adopted.length} '
          'borradas=${deleted.length} resets=${resets.length}',
        );
      }
      return <String, dynamic>{
        'uid': targetUid,
        'adopted': adopted,
        'deleted': deleted,
        'resets': resets,
      };
    } catch (e) {
      debugPrint('[TvLegacyCleanup] Error: $e');
      return null;
    } finally {
      _running = false;
    }
  }
}
