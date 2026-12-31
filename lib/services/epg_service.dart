import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'shared_http_pool.dart';

import '../models/models.dart';
import 'firebase_auth_service.dart';
import 'remote_providers_config.dart';
import 'stream_validator.dart';

/// Programa individual dentro de la guía EPG de un canal de TV en Vivo.
@immutable
class EpgProgram {
  final String title;
  final String description;
  final DateTime start;
  final DateTime stop;

  const EpgProgram({
    required this.title,
    this.description = '',
    required this.start,
    required this.stop,
  });

  bool isAiringAt(DateTime now) => !now.isBefore(start) && now.isBefore(stop);

  double progressAt(DateTime now) {
    final total = stop.difference(start).inSeconds;
    if (total <= 0) return 0;
    final elapsed = now.difference(start).inSeconds;
    return (elapsed / total).clamp(0.0, 1.0);
  }

  int remainingMinutesAt(DateTime now) {
    final rem = stop.difference(now).inMinutes;
    return rem < 1 ? 1 : rem;
  }
}

/// Guía "Ahora / Siguiente" para un canal en vivo.
@immutable
class EpgChannelGuide {
  final EpgProgram? current;
  final EpgProgram? next;

  const EpgChannelGuide({this.current, this.next});

  bool get hasInfo => current != null || next != null;
}

/// Servicio ligero de **Guía EPG (Ahora / Siguiente)** + **Historial de últimos
/// canales / Último canal** (estilo TiviMate) para TV en Vivo.
///
/// Anti-Mod: obtiene la guía EPG exclusivamente desde el endpoint autenticado
/// del servidor (`GET /v1/tv/live/epg`, failover `backup.inutix.com`) con
/// `Authorization: Bearer <idToken>`, `ETag` + `If-None-Match -> 304` y TTL
/// 15 min (`900 s`). Ante `401`/`403` o sin sesión, purga la caché local.
class EpgService extends ChangeNotifier {
  EpgService._() {
    RemoteProvidersConfig.instance.registerAuthRevokedPurger(
      'epg_service',
      clearCache,
    );
  }
  static final EpgService instance = EpgService._();

  static const _kRecentChannelsKey = 'inutix_recent_tv_channels_v1';
  static const _kEpgEtagKey = 'inutix_remote_epg_etag_v1';
  static const _kEpgFetchedAtKey = 'inutix_remote_epg_ts_v1';
  static const Duration _epgRefreshTtl = Duration(seconds: 900);
  static const int _maxRecent = 8;

  final Map<String, List<EpgProgram>> _byNormName = {};
  final List<String> _recentChannelIds = [];
  DateTime? _lastSyncAt;
  String? _etag;
  bool _syncing = false;
  bool _recentLoaded = false;

  @visibleForTesting
  String Function()? bearerTokenProviderOverride;
  @visibleForTesting
  List<String>? epgUrlsOverride;
  @visibleForTesting
  String? cacheDirForTest;

  static bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST');

  String _bearerToken() {
    final override = bearerTokenProviderOverride;
    if (override != null) return override().trim();
    return InutilAuthService.instance.currentUser?.idToken.trim() ?? '';
  }

  List<String> _epgCandidateUrls() {
    final override = epgUrlsOverride;
    if (override != null) return override;
    final urls = <String>[];
    final primary = RemoteProvidersConfig.instance.liveAuthEpgUrl.trim();
    if (primary.isNotEmpty) urls.add(primary);
    const backup = RemoteProvidersConfig.defaultLiveAuthEpgBackupUrl;
    if (!urls.contains(backup)) urls.add(backup);
    return urls;
  }

  Future<File?> _epgCacheFile() async {
    try {
      final dir = cacheDirForTest ??
          (await getApplicationSupportDirectory()).path;
      return File('$dir/inutix_remote_epg_v1.json');
    } catch (_) {
      return null;
    }
  }

  /// Purga en memoria y en disco la guía EPG cacheada (`401`/`403` o logout).
  Future<void> clearCache() async {
    _byNormName.clear();
    _lastSyncAt = null;
    _etag = null;
    try {
      final f = await _epgCacheFile();
      if (f != null && await f.exists()) await f.delete();
    } catch (_) {}
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(_kEpgEtagKey);
      await sp.remove(_kEpgFetchedAtKey);
    } catch (_) {}
    notifyListeners();
  }

  List<String> get recentChannelIds => List.unmodifiable(_recentChannelIds);

  /// Devuelve el ID del canal visto inmediatamente antes del actual (para botón "Último canal").
  String? previousChannelId(String currentChannelId) {
    for (final id in _recentChannelIds) {
      if (id != currentChannelId) return id;
    }
    return null;
  }

  Future<void> loadRecentChannels() async {
    if (_recentLoaded) return;
    _recentLoaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final saved = sp.getStringList(_kRecentChannelsKey);
      if (saved != null) {
        _recentChannelIds
          ..clear()
          ..addAll(saved.take(_maxRecent));
      }
    } catch (_) {}
  }

  /// Registra el canal sintonizado para habilitar "Último canal" y recientes.
  Future<void> recordChannelWatch(String channelId) async {
    if (channelId.trim().isEmpty) return;
    await loadRecentChannels();
    _recentChannelIds.remove(channelId);
    _recentChannelIds.insert(0, channelId);
    if (_recentChannelIds.length > _maxRecent) {
      _recentChannelIds.removeRange(_maxRecent, _recentChannelIds.length);
    }
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList(_kRecentChannelsKey, _recentChannelIds);
    } catch (_) {}
  }

  /// Sincroniza programación EPG en segundo plano desde `GET /v1/tv/live/epg`
  /// (failover `backup.inutix.com`) con `Authorization: Bearer <idToken>` y
  /// `ETag`/`304` (TTL 15 min / 900 s). Ante `401`/`403` o sin sesión, purga
  /// la caché local en memoria y disco.
  Future<void> syncIfStale({http.Client? client, bool force = false}) async {
    if (_syncing) return;
    final token = _bearerToken();
    if (token.isEmpty) {
      if (_byNormName.isNotEmpty || _etag != null) {
        await clearCache();
      }
      return;
    }

    final last = _lastSyncAt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < _epgRefreshTtl &&
        _byNormName.isNotEmpty) {
      return;
    }
    _syncing = true;
    final httpClient = client ?? SharedHttpPool.metadata.client;
    try {
      SharedPreferences? prefs;
      try {
        prefs = await SharedPreferences.getInstance();
      } catch (_) {}

      final cacheFile = await _epgCacheFile();
      final hasDiskCache = cacheFile != null && await cacheFile.exists();

      // Hidratar caché en disco si aún no hay datos en memoria (arranque rápido).
      if (_byNormName.isEmpty && hasDiskCache) {
        try {
          final raw = await cacheFile.readAsString();
          final parsed = client != null
              ? parseCompactEdgeJson(raw)
              : await compute(parseCompactEdgeJson, raw);
          if (parsed.isNotEmpty) {
            _byNormName.addAll(parsed);
            notifyListeners();
          }
        } catch (_) {}
      }

      final lastTs = prefs?.getInt(_kEpgFetchedAtKey) ?? 0;
      final ageMs = DateTime.now().millisecondsSinceEpoch - lastTs;
      if (!force &&
          hasDiskCache &&
          _byNormName.isNotEmpty &&
          lastTs > 0 &&
          ageMs >= 0 &&
          ageMs < _epgRefreshTtl.inMilliseconds) {
        _lastSyncAt = DateTime.fromMillisecondsSinceEpoch(lastTs);
        return;
      }

      final savedEtag =
          _etag ?? (hasDiskCache ? prefs?.getString(_kEpgEtagKey) : null);
      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        'Accept': 'application/json',
        if (savedEtag != null && savedEtag.isNotEmpty)
          'If-None-Match': savedEtag,
      };

      for (final rawUrl in _epgCandidateUrls()) {
        final uri = Uri.tryParse(rawUrl);
        if (uri == null) continue;
        try {
          final res = await httpClient
              .get(uri, headers: headers)
              .timeout(const Duration(seconds: 8));

          if (res.statusCode == 401 || res.statusCode == 403) {
            if (!_isFlutterTest) {
              debugPrint(
                '[EpgService] HTTP ${res.statusCode} en /v1/tv/live/epg — purgando caché EPG',
              );
            }
            await clearCache();
            return;
          }

          if (res.statusCode == 304) {
            _lastSyncAt = DateTime.now();
            await prefs?.setInt(
              _kEpgFetchedAtKey,
              _lastSyncAt!.millisecondsSinceEpoch,
            );
            if (!_isFlutterTest) {
              debugPrint(
                '[EpgService] /v1/tv/live/epg 304 Not Modified (${uri.host})',
              );
            }
            return;
          }

          if (res.statusCode == 200 && res.body.length > 2) {
            final parsed = client != null
                ? parseCompactEdgeJson(res.body)
                : await compute(parseCompactEdgeJson, res.body);
            if (parsed.isNotEmpty) {
              _byNormName
                ..clear()
                ..addAll(parsed);
              _lastSyncAt = DateTime.now();
              final newEtag = res.headers['etag']?.trim();
              if (newEtag != null && newEtag.isNotEmpty) {
                _etag = newEtag;
                await prefs?.setString(_kEpgEtagKey, newEtag);
              }
              await prefs?.setInt(
                _kEpgFetchedAtKey,
                _lastSyncAt!.millisecondsSinceEpoch,
              );
              if (cacheFile != null) {
                try {
                  if (!await cacheFile.parent.exists()) {
                    await cacheFile.parent.create(recursive: true);
                  }
                  final tmp = File('${cacheFile.path}.tmp');
                  await tmp.writeAsString(res.body);
                  await tmp.rename(cacheFile.path);
                } catch (_) {}
              }
              if (!_isFlutterTest) {
                debugPrint(
                  '[EpgService] /v1/tv/live/epg 200 (${parsed.length} canales, host=${uri.host})',
                );
              }
              notifyListeners();
              return;
            }
          }
        } catch (e) {
          if (!_isFlutterTest) {
            debugPrint('[EpgService] Falló ${uri.host} para /v1/tv/live/epg: $e');
          }
        }
      }
    } finally {
      _syncing = false;
    }
  }

  /// Devuelve el programa actual y el siguiente para [channel].
  EpgChannelGuide guideFor(Channel channel, {DateTime? now}) {
    final ref = (now ?? DateTime.now()).toUtc();
    final key = normalizeChannelKey(channel.name);
    var programs = _byNormName[key];
    if (programs == null && channel.id.isNotEmpty) {
      programs = _byNormName[normalizeChannelKey(channel.id)];
    }
    if (programs == null || programs.isEmpty) {
      // Coincidencia por prefijo limpio (ej. "Pluto TV Cine Estelar" -> "cine estelar",
      // "Azteca Uno +1" / "AZTECA UNO 1.1 -1h" -> "azteca uno", "Canal 5 TV Cozumel" -> "canal 5")
      final stripped =
          key.replaceFirst(RegExp(r'^(pluto\s*tv|lg|roku|tubi)\s+'), '').trim();
      if (stripped.length >= 4) {
        programs = _byNormName[stripped];
      }
      if (programs == null || programs.isEmpty) {
        for (final entry in _byNormName.entries) {
          final k = entry.key;
          if (k.length >= 5 &&
              (key.startsWith('$k ') ||
                  key == k ||
                  stripped.startsWith('$k '))) {
            programs = entry.value;
            break;
          }
        }
      }
    }
    if (programs == null || programs.isEmpty) {
      return const EpgChannelGuide();
    }

    EpgProgram? current;
    EpgProgram? next;
    for (final p in programs) {
      if (p.isAiringAt(ref)) {
        current = p;
      } else if (p.start.isAfter(ref) && next == null) {
        next = p;
      }
      if (current != null && next != null) break;
    }
    return EpgChannelGuide(current: current, next: next);
  }

  /// Carga un bloque XMLTV estándar en memoria (para pruebas o guías XMLTV).
  int ingestXmlTv(String xml) {
    final parsed = parseXmlTv(xml);
    _byNormName.addAll(parsed);
    if (parsed.isNotEmpty) notifyListeners();
    return parsed.length;
  }

  static String normalizeChannelKey(String raw) =>
      StreamValidator.normalizeTitle(
        raw.replaceAll(
            RegExp(r'\b(hd|fhd|4k|sd|latino|es|mx|ar|cl)\b',
                caseSensitive: false),
            ' '),
      );

  /// Parsea la respuesta JSON de `api.pluto.tv/v2/channels`.
  static Map<String, List<EpgProgram>> parsePlutoGuideJson(String body) {
    final out = <String, List<EpgProgram>>{};
    try {
      final decoded = jsonDecode(body);
      if (decoded is! List) return out;
      for (final ch in decoded) {
        if (ch is! Map) continue;
        final name = (ch['name'] ?? '').toString().trim();
        final slug = (ch['slug'] ?? '').toString().trim();
        final timelines = ch['timelines'];
        if (name.isEmpty || timelines is! List) continue;
        final list = <EpgProgram>[];
        for (final t in timelines) {
          if (t is! Map) continue;
          final title = (t['title'] ?? '').toString().trim();
          final start =
              DateTime.tryParse((t['start'] ?? '').toString())?.toUtc();
          final stop = DateTime.tryParse((t['stop'] ?? '').toString())?.toUtc();
          if (title.isEmpty ||
              start == null ||
              stop == null ||
              !stop.isAfter(start)) {
            continue;
          }
          final ep = t['episode'];
          final desc =
              ep is Map ? (ep['description'] ?? '').toString().trim() : '';
          list.add(EpgProgram(
              title: title, description: desc, start: start, stop: stop));
        }
        if (list.isEmpty) continue;
        list.sort((a, b) => a.start.compareTo(b.start));
        final normName = normalizeChannelKey(name);
        if (normName.isNotEmpty) out[normName] = list;
        if (slug.isNotEmpty) out[normalizeChannelKey(slug)] = list;
      }
    } catch (_) {}
    return out;
  }

  /// Parsea JSON compacto opcional `{ "channel_name": [ { "t":..., "s": epochMs, "e": epochMs } ] }`.
  static Map<String, List<EpgProgram>> parseCompactEdgeJson(String body) {
    final out = <String, List<EpgProgram>>{};
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return out;
      decoded.forEach((rawKey, rawVal) {
        if (rawVal is! List) return;
        final list = <EpgProgram>[];
        for (final item in rawVal) {
          if (item is! Map) continue;
          final title = (item['t'] ?? item['title'] ?? '').toString().trim();
          final sMs = (item['s'] as num?)?.toInt();
          final eMs = (item['e'] as num?)?.toInt();
          if (title.isEmpty || sMs == null || eMs == null || eMs <= sMs) {
            continue;
          }
          list.add(EpgProgram(
            title: title,
            description: (item['d'] ?? '').toString(),
            start: DateTime.fromMillisecondsSinceEpoch(sMs, isUtc: true),
            stop: DateTime.fromMillisecondsSinceEpoch(eMs, isUtc: true),
          ));
        }
        if (list.isNotEmpty) {
          list.sort((a, b) => a.start.compareTo(b.start));
          out[normalizeChannelKey(rawKey.toString())] = list;
        }
      });
    } catch (_) {}
    return out;
  }

  /// Parser puro y liviano de XMLTV (`<programme start="YYYYMMDDHHMMSS +0000" stop="..." channel="...">`).
  static Map<String, List<EpgProgram>> parseXmlTv(String xml) {
    final out = <String, List<EpgProgram>>{};
    final progRe = RegExp(
      r'<programme\s+([^>]+)>([\s\S]*?)</programme>',
      caseSensitive: false,
    );
    final attrStartRe = RegExp(r'start="([^"]+)"', caseSensitive: false);
    final attrStopRe = RegExp(r'stop="([^"]+)"', caseSensitive: false);
    final attrChanRe = RegExp(r'channel="([^"]+)"', caseSensitive: false);
    final titleRe =
        RegExp(r'<title[^>]*>([\s\S]*?)</title>', caseSensitive: false);
    final descRe =
        RegExp(r'<desc[^>]*>([\s\S]*?)</desc>', caseSensitive: false);

    for (final m in progRe.allMatches(xml)) {
      final attrs = m.group(1) ?? '';
      final inner = m.group(2) ?? '';
      final start = _parseXmlTvTime(attrStartRe.firstMatch(attrs)?.group(1));
      final stop = _parseXmlTvTime(attrStopRe.firstMatch(attrs)?.group(1));
      final chan = attrChanRe.firstMatch(attrs)?.group(1)?.trim() ?? '';
      final title =
          _unescapeXml(titleRe.firstMatch(inner)?.group(1) ?? '').trim();
      final desc =
          _unescapeXml(descRe.firstMatch(inner)?.group(1) ?? '').trim();
      if (start == null ||
          stop == null ||
          chan.isEmpty ||
          title.isEmpty ||
          !stop.isAfter(start)) {
        continue;
      }
      final key = normalizeChannelKey(chan);
      out.putIfAbsent(key, () => []).add(
            EpgProgram(
                title: title, description: desc, start: start, stop: stop),
          );
    }
    for (final list in out.values) {
      list.sort((a, b) => a.start.compareTo(b.start));
    }
    return out;
  }

  static DateTime? _parseXmlTvTime(String? raw) {
    if (raw == null) return null;
    final m =
        RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})\s*([+-]\d{4})?')
            .firstMatch(raw.trim());
    if (m == null) return null;
    final y = int.parse(m.group(1)!);
    final mo = int.parse(m.group(2)!);
    final d = int.parse(m.group(3)!);
    final h = int.parse(m.group(4)!);
    final mi = int.parse(m.group(5)!);
    final s = int.parse(m.group(6)!);
    var dt = DateTime.utc(y, mo, d, h, mi, s);
    final tz = m.group(7);
    if (tz != null && tz.length == 5) {
      final sign = tz.startsWith('-') ? -1 : 1;
      final tzH = int.tryParse(tz.substring(1, 3)) ?? 0;
      final tzM = int.tryParse(tz.substring(3, 5)) ?? 0;
      dt = dt.subtract(Duration(hours: sign * tzH, minutes: sign * tzM));
    }
    return dt;
  }

  static String _unescapeXml(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'");

  @visibleForTesting
  void resetForTest() {
    _byNormName.clear();
    _recentChannelIds.clear();
    _lastSyncAt = null;
    _etag = null;
    _recentLoaded = false;
    bearerTokenProviderOverride = null;
    epgUrlsOverride = null;
    cacheDirForTest = null;
    notifyListeners();
  }
}
