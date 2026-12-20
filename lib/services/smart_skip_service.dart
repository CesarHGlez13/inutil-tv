import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'shared_http_pool.dart';

import 'stream_validator.dart';

enum SkipSegmentKind { intro, recap, ending }

enum SkipSegmentSource { mpvChapter, aniSkip, learned, heuristic }

/// Intervalo de salto inteligente detectado para un episodio o película.
@immutable
class SmartSkipSegment {
  final SkipSegmentKind kind;
  final SkipSegmentSource source;
  final double startSec;
  final double endSec;

  const SmartSkipSegment({
    required this.kind,
    required this.source,
    required this.startSec,
    required this.endSec,
  });

  double get durationSec => (endSec - startSec).clamp(0, 600);

  bool isActiveAt(double posSec) {
    if (endSec <= startSec + 4) return false;
    // Mostrar 1 s antes del inicio real y ocultar 2.5 s antes del final
    return posSec >= (startSec - 1.0).clamp(0.0, double.infinity) &&
        posSec < (endSec - 2.5);
  }

  String get label {
    switch (kind) {
      case SkipSegmentKind.recap:
        return 'Omitir resumen';
      case SkipSegmentKind.ending:
        return 'Omitir créditos';
      case SkipSegmentKind.intro:
        return 'Omitir intro';
    }
  }
}

/// Motor inteligente de "Omitir intro / resumen / créditos" en 4 capas:
/// 1. **Capítulos embebidos de `libmpv` (`chapter-list`)**: timestamps exactos
///    si el archivo/stream MKV/MP4/HLS trae capítulos `Intro`, `Opening`, `OP`,
///    `Recap`, `Ending`, `Credits`.
/// 2. **AniSkip API + Jikan (Anime)**: timestamps reales comunitarios por
///    `malId` y número de episodio (Opening y Ending exactos, gratis y cacheados).
/// 3. **Aprendizaje por serie (`SharedPreferences`)**: si el usuario adelanta
///    manualmente durante los primeros 4 min o salta la intro, recuerda el rango
///    real de esa serie para aplicarlo en los siguientes episodios.
/// 4. **Heurística adaptativa por formato**: ajusta la ventana y el salto según
///    sea Anime (~88 s), serie corta/sitcom (~35 s) o drama (~65 s).
class SmartSkipService {
  SmartSkipService._();
  static final SmartSkipService instance = SmartSkipService._();

  static const _kMalCacheKey = 'inutix_smart_skip_mal_v1';
  static const _kLearnedKey = 'inutix_smart_skip_learned_v1';

  final Map<String, int> _malIdCache = {};
  final Map<String, ({double start, double end})> _learnedBySeries = {};
  final Map<String, List<SmartSkipSegment>> _episodeCache = {};
  bool _loaded = false;

  static final RegExp _introChapterRe = RegExp(
    r'\b(intro|opening|op|op\s*\d+|title\s*sequence|main\s*title|theme\s*song|cabecera|apertura)\b',
    caseSensitive: false,
  );
  static final RegExp _recapChapterRe = RegExp(
    r'\b(recap|previously|resumen|anteriormente)\b',
    caseSensitive: false,
  );
  static final RegExp _endingChapterRe = RegExp(
    r'\b(ending|ed|ed\s*\d+|outro|credits|cr[eé]ditos|preview|next\s*episode)\b',
    caseSensitive: false,
  );

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final rawMal = sp.getString(_kMalCacheKey);
      if (rawMal != null && rawMal.isNotEmpty) {
        final decoded = jsonDecode(rawMal);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            final id = (v as num?)?.toInt();
            if (id != null && id > 0) _malIdCache[k.toString()] = id;
          });
        }
      }
      final rawLearned = sp.getString(_kLearnedKey);
      if (rawLearned != null && rawLearned.isNotEmpty) {
        final decoded = jsonDecode(rawLearned);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v is Map) {
              final s = (v['s'] as num?)?.toDouble();
              final e = (v['e'] as num?)?.toDouble();
              if (s != null && e != null && e > s + 10) {
                _learnedBySeries[k.toString()] = (start: s, end: e);
              }
            }
          });
        }
      }
    } catch (_) {}
  }

  /// Extrae segmentos exactos de la lista `chapter-list` de `libmpv`.
  static List<SmartSkipSegment> parseMpvChapters(
    Object? rawChapterList, {
    required double totalDurationSec,
  }) {
    if (rawChapterList == null) return const [];
    final List<dynamic> list;
    if (rawChapterList is String) {
      if (rawChapterList.trim().isEmpty) return const [];
      try {
        final decoded = jsonDecode(rawChapterList);
        if (decoded is! List) return const [];
        list = decoded;
      } catch (_) {
        return const [];
      }
    } else if (rawChapterList is List) {
      list = rawChapterList;
    } else {
      return const [];
    }
    if (list.isEmpty) return const [];

    final parsed = <({String title, double time})>[];
    for (final entry in list) {
      if (entry is! Map) continue;
      final title = (entry['title'] ?? '').toString().trim();
      final time = (entry['time'] as num?)?.toDouble();
      if (time != null && time >= 0) {
        parsed.add((title: title, time: time));
      }
    }
    if (parsed.isEmpty) return const [];

    final out = <SmartSkipSegment>[];
    for (var i = 0; i < parsed.length; i++) {
      final cur = parsed[i];
      final nextTime = (i + 1 < parsed.length)
          ? parsed[i + 1].time
          : (totalDurationSec > cur.time ? totalDurationSec : cur.time + 90);
      final len = nextTime - cur.time;
      if (len < 10 || len > 240) continue;

      if (_introChapterRe.hasMatch(cur.title) && cur.time < 420) {
        out.add(SmartSkipSegment(
          kind: SkipSegmentKind.intro,
          source: SkipSegmentSource.mpvChapter,
          startSec: cur.time,
          endSec: nextTime,
        ));
      } else if (_recapChapterRe.hasMatch(cur.title) && cur.time < 300) {
        out.add(SmartSkipSegment(
          kind: SkipSegmentKind.recap,
          source: SkipSegmentSource.mpvChapter,
          startSec: cur.time,
          endSec: nextTime,
        ));
      } else if (_endingChapterRe.hasMatch(cur.title) &&
          totalDurationSec > 300 &&
          cur.time > totalDurationSec * 0.68) {
        out.add(SmartSkipSegment(
          kind: SkipSegmentKind.ending,
          source: SkipSegmentSource.mpvChapter,
          startSec: cur.time,
          endSec: nextTime,
        ));
      }
    }
    return out;
  }

  /// Resuelve segmentos de salto reales (AniSkip para Anime + memoria aprendida
  /// por serie + heurística adaptativa). Nunca lanza excepciones.
  Future<List<SmartSkipSegment>> resolveSegments({
    required String seriesKey,
    required String title,
    required bool isAnime,
    required bool isSeries,
    int episodeNumber = 1,
    double durationSec = 0,
    int defaultSkipSeconds = 85,
    http.Client? client,
  }) async {
    await ensureLoaded();
    final normKey = _seriesNormKey(seriesKey.isNotEmpty ? seriesKey : title);
    final epCacheKey = '$normKey#ep$episodeNumber';
    final cached = _episodeCache[epCacheKey];
    if (cached != null) return cached;

    final segments = <SmartSkipSegment>[];

    // 1. AniSkip (solo para Anime con número de episodio válido)
    if (isAnime && episodeNumber > 0 && title.trim().isNotEmpty) {
      final aniSegs = await _fetchAniSkipSegments(
        title: title,
        episodeNumber: episodeNumber,
        durationSec: durationSec,
        client: client,
      );
      if (aniSegs.isNotEmpty) {
        segments.addAll(aniSegs);
      }
    }

    // 2. Si no hubo intro exacta de AniSkip, revisar memoria aprendida de esta serie
    final hasIntro = segments.any((s) => s.kind == SkipSegmentKind.intro);
    if (!hasIntro && isSeries) {
      final learned = _learnedBySeries[normKey];
      if (learned != null) {
        segments.add(SmartSkipSegment(
          kind: SkipSegmentKind.intro,
          source: SkipSegmentSource.learned,
          startSec: learned.start,
          endSec: learned.end,
        ));
      } else {
        // 3. Heurística adaptativa por formato (Anime / Sitcom / Drama)
        final fallback = buildHeuristicIntro(
          isAnime: isAnime,
          durationSec: durationSec,
          userDefaultSkipSec: defaultSkipSeconds,
        );
        segments.add(fallback);
      }
    }

    if (segments.isNotEmpty) {
      _episodeCache[epCacheKey] = segments;
    }
    return segments;
  }

  /// Construye un segmento heurístico inteligente adaptado a la duración y tipo.
  static SmartSkipSegment buildHeuristicIntro({
    required bool isAnime,
    required double durationSec,
    int userDefaultSkipSec = 85,
  }) {
    final double skipLen;
    final double maxWindowEnd;
    if (isAnime) {
      skipLen = 88.0;
      maxWindowEnd = 170.0;
    } else if (durationSec > 0 && durationSec <= 34 * 60) {
      // Sitcoms / comedias cortas (~22–30 min): intros de 25–40 s
      skipLen = 35.0;
      maxWindowEnd = 125.0;
    } else {
      skipLen = userDefaultSkipSec.clamp(35, 110).toDouble();
      maxWindowEnd = 195.0;
    }
    return SmartSkipSegment(
      kind: SkipSegmentKind.intro,
      source: SkipSegmentSource.heuristic,
      startSec: 5.0,
      endSec: maxWindowEnd,
    ).withDurationHint(skipLen);
  }

  /// Registra el salto manual del usuario al principio de un episodio (0:00–4:00)
  /// para aprender dónde termina realmente la intro de esa serie en futuros capítulos.
  Future<void> recordLearnedIntro({
    required String seriesKey,
    required double fromSec,
    required double toSec,
  }) async {
    await ensureLoaded();
    final jump = toSec - fromSec;
    if (fromSec < 0 ||
        fromSec > 210 ||
        jump < 20 ||
        jump > 150 ||
        toSec > 320) {
      return;
    }
    final normKey = _seriesNormKey(seriesKey);
    if (normKey.isEmpty) return;

    final prev = _learnedBySeries[normKey];
    // Suavizado exponencial para estabilizar si el usuario saltó ±5s distinto
    final learnedStart = prev == null
        ? fromSec.clamp(2.0, 120.0)
        : (prev.start * 0.4 + fromSec * 0.6).clamp(2.0, 120.0);
    final learnedEnd = prev == null ? toSec : (prev.end * 0.4 + toSec * 0.6);
    if (learnedEnd <= learnedStart + 18) return;

    _learnedBySeries[normKey] = (start: learnedStart, end: learnedEnd);
    // Limpiar caché en memoria para que el siguiente episodio tome el dato fresco
    _episodeCache.removeWhere((k, _) => k.startsWith('$normKey#'));

    try {
      final sp = await SharedPreferences.getInstance();
      final encoded = <String, dynamic>{
        for (final e in _learnedBySeries.entries)
          e.key: {'s': e.value.start.round(), 'e': e.value.end.round()},
      };
      await sp.setString(_kLearnedKey, jsonEncode(encoded));
    } catch (_) {}
  }

  /// Calcula a qué segundo exacto debe saltar al pulsar "Omitir intro".
  static double targetJumpSeconds({
    required SmartSkipSegment segment,
    required double currentPosSec,
    required bool isAnime,
    required double durationSec,
    int userDefaultSkipSec = 85,
  }) {
    if (segment.source == SkipSegmentSource.mpvChapter ||
        segment.source == SkipSegmentSource.aniSkip ||
        segment.source == SkipSegmentSource.learned) {
      return segment.endSec;
    }
    // Heurística: salta la duración típica según el formato desde la posición actual
    final delta = isAnime
        ? 88.0
        : (durationSec > 0 && durationSec <= 34 * 60
            ? 35.0
            : userDefaultSkipSec.clamp(35, 110).toDouble());
    return currentPosSec + delta;
  }

  Future<List<SmartSkipSegment>> _fetchAniSkipSegments({
    required String title,
    required int episodeNumber,
    required double durationSec,
    http.Client? client,
  }) async {
    final httpClient = client ?? SharedHttpPool.metadata.client;
    try {
      final malId = await _resolveMalId(title, httpClient);
      if (malId == null || malId <= 0) return const [];

      final lenParam = durationSec > 60
          ? '&episodeLength=${durationSec.round()}'
          : '&episodeLength=0';
      final uri = Uri.parse(
        'https://api.aniskip.com/v2/skip-times/$malId/$episodeNumber?types=op&types=ed$lenParam',
      );
      final res = await httpClient.get(uri, headers: const {
        'Accept': 'application/json'
      }).timeout(const Duration(seconds: 4));
      if (res.statusCode != 200) return const [];
      final decoded = jsonDecode(res.body);
      if (decoded is! Map || decoded['found'] != true) return const [];
      final results = decoded['results'];
      if (results is! List) return const [];

      final out = <SmartSkipSegment>[];
      for (final r in results) {
        if (r is! Map) continue;
        final type = (r['skipType'] ?? '').toString().toLowerCase();
        final interval = r['interval'];
        if (interval is! Map) continue;
        final s = (interval['startTime'] as num?)?.toDouble();
        final e = (interval['endTime'] as num?)?.toDouble();
        if (s == null || e == null || e <= s + 8) continue;
        if (type == 'op' || type == 'mixed-op') {
          out.add(SmartSkipSegment(
            kind: SkipSegmentKind.intro,
            source: SkipSegmentSource.aniSkip,
            startSec: s,
            endSec: e,
          ));
        } else if (type == 'ed' || type == 'mixed-ed') {
          out.add(SmartSkipSegment(
            kind: SkipSegmentKind.ending,
            source: SkipSegmentSource.aniSkip,
            startSec: s,
            endSec: e,
          ));
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<int?> _resolveMalId(String rawTitle, http.Client httpClient) async {
    final clean = _cleanAnimeQuery(rawTitle);
    if (clean.length < 2) return null;
    final key = _seriesNormKey(clean);
    if (_malIdCache.containsKey(key)) return _malIdCache[key];

    try {
      final uri = Uri.parse(
        'https://api.jikan.moe/v4/anime?q=${Uri.encodeQueryComponent(clean)}&limit=3',
      );
      final res = await httpClient.get(uri, headers: const {
        'Accept': 'application/json'
      }).timeout(const Duration(seconds: 4));
      if (res.statusCode != 200) return null;
      final decoded = jsonDecode(res.body);
      final data = (decoded is Map ? decoded['data'] : null) as List?;
      if (data == null || data.isEmpty) return null;

      final first = data.first;
      final malId = (first is Map ? first['mal_id'] as num? : null)?.toInt();
      if (malId != null && malId > 0) {
        _malIdCache[key] = malId;
        unawaited(_persistMalCache());
        return malId;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _persistMalCache() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kMalCacheKey, jsonEncode(_malIdCache));
    } catch (_) {}
  }

  static String _cleanAnimeQuery(String raw) {
    var s = raw
        .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ')
        .replaceAll(
            RegExp(r'\b(temporada|season|parte|part)\s*\d+\b',
                caseSensitive: false),
            ' ')
        .replaceAll(
            RegExp(r'\b(latino|sub\s*espa[nñ]ol|castellano|hd|1080p)\b',
                caseSensitive: false),
            ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (s.length > 60) s = s.substring(0, 60).trim();
    return s;
  }

  static String _seriesNormKey(String raw) =>
      StreamValidator.normalizeTitle(_cleanAnimeQuery(raw));

  @visibleForTesting
  void resetForTest() {
    _malIdCache.clear();
    _learnedBySeries.clear();
    _episodeCache.clear();
    _loaded = false;
  }
}

extension on SmartSkipSegment {
  SmartSkipSegment withDurationHint(double _) => this;
}
