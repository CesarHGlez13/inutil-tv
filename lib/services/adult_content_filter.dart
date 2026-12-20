import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'remote_providers_config.dart';
import 'shared_http_pool.dart';
import 'stream_validator.dart';

/// Base de datos local, persistente y reactiva ([ChangeNotifier]) de contenido
/// para adultos (anime y cine/series).
///
/// Combina dos fuentes autoritativas en tiempo real con persistencia en disco:
/// 1. **Directorio de JKAnime**: recorre TODAS las páginas reales (sin limitar a
///    6 ni a `tipo=animes`, cubriendo OVAs/ONAs/películas) de los géneros
///    `hentai`, `ecchi`, `yaoi`, `yuri`, `shounen-ai`, `shoujo-ai` y `terror`.
///    Indexa tanto `slug` como título normalizado para bloquear también copias
///    del mismo anime servidas por SeriesKao o TioAnime.
/// 2. **Veredictos TMDB (`content_ratings` / `release_dates` / `adult` / géneros)**:
///    persiste cada clasificación resuelta por TMDB para que el filtrado en las
///    listas sea O(1) síncrono (0 ms) sin bloquear el scroll.
///
/// Al terminar de cargar desde disco o recibir nuevos lotes de red emite
/// [notifyListeners] (throttled) para que todas las pantallas en Modo Niños se
/// actualicen automáticamente sin dejar pasar títulos adultos.
class AdultContentFilter extends ChangeNotifier {
  AdultContentFilter._();
  static final AdultContentFilter instance = AdultContentFilter._();

  static const String _prefsKey = 'inutiltv_adult_anime_slugs_v2';
  static const String _prefsLegacyKey = 'inutiltv_adult_anime_slugs_v1';
  static const String _prefsTitlesKey = 'inutiltv_adult_anime_titles_v1';
  static const String _prefsTmdbAdultKey = 'inutiltv_tmdb_adult_keys_v1';
  static const String _prefsTmdbSafeKey = 'inutiltv_tmdb_safe_keys_v1';

  /// Géneros verificados contra el directorio real de JKAnime (evita slugs
  /// inválidos como `erotico` o `gore` que JKAnime ignora devolviendo todo el
  /// catálogo).
  static const List<String> _adultGenres = [
    'hentai',
    'ecchi',
    'yaoi',
    'yuri',
    'shounen-ai',
    'shoujo-ai',
    'terror',
  ];

  static const int _maxPagesPerGenre = 20;
  static const int _maxTmdbAdultKeys = 5000;
  static const int _maxTmdbSafeKeys = 1000;

  final Set<String> _adultSlugs = {};
  final Set<String> _adultTitles = {};
  final Set<String> _tmdbAdultKeys = {};
  final Set<String> _tmdbSafeKeys = {};

  Future<void>? _loadFuture;
  bool _refreshing = false;
  Timer? _persistTimer;
  Timer? _notifyTimer;

  int get adultSlugCount => _adultSlugs.length;

  /// Carga el caché persistido (0 red, instantáneo, sin race condition).
  Future<void> load() => _loadFuture ??= _loadInternal();

  Future<void> _loadInternal() async {
    try {
      final sp = await SharedPreferences.getInstance();
      void readInto(String key, Set<String> target) {
        final raw = sp.getString(key);
        if (raw == null || raw.isEmpty) return;
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final e in decoded) {
            if (e is String && e.isNotEmpty) target.add(e);
          }
        }
      }

      readInto(_prefsLegacyKey, _adultSlugs);
      readInto(_prefsKey, _adultSlugs);
      readInto(_prefsTitlesKey, _adultTitles);
      readInto(_prefsTmdbAdultKey, _tmdbAdultKeys);
      readInto(_prefsTmdbSafeKey, _tmdbSafeKeys);
      // En caso de conflicto, lo adulto siempre prevalece.
      _tmdbSafeKeys.removeAll(_tmdbAdultKeys);
      if (_adultSlugs.isNotEmpty || _tmdbAdultKeys.isNotEmpty) {
        _scheduleNotify();
      }
    } catch (_) {}
  }

  /// `true` si el anime pertenece a un género adulto/terror según la BD local
  /// (por slug o por título normalizado, cubriendo JKAnime, SeriesKao y TioAnime).
  bool isAdultSlug(VodItem item) {
    if (!item.isAnime) return false;
    final slug = _normalizeSlug(item.slug);
    if (slug.isNotEmpty && _adultSlugs.contains(slug)) return true;
    final idSlug = _normalizeSlug(item.id);
    if (idSlug.isNotEmpty && _adultSlugs.contains(idSlug)) return true;
    final normTitle = _normalizeTitleKey(item.title);
    if (normTitle.isNotEmpty && _adultTitles.contains(normTitle)) return true;
    return false;
  }

  /// Clave canónica estable para el caché persistente de veredictos TMDB.
  static String tmdbKeyFor(VodItem item) {
    final kind = item.isSeries ? 'tv' : 'mv';
    final norm = _normalizeTitleKey(item.title);
    if (norm.isEmpty) return '';
    return '$kind|$norm';
  }

  /// Consulta síncrona O(1) del veredicto TMDB persistido:
  /// - `false` => bloqueado por TMDB (`adult`, `TV-MA`/`R`/`NC-17`/`18+`, o género adulto)
  /// - `true`  => confirmado apto por TMDB
  /// - `null`  => aún no resuelto
  bool? tmdbKidsAllowed(VodItem item) {
    final key = tmdbKeyFor(item);
    if (key.isEmpty) return null;
    if (_tmdbAdultKeys.contains(key)) return false;
    if (_tmdbSafeKeys.contains(key)) return true;
    return null;
  }

  /// Registra un veredicto de TMDB en memoria + disco (unión, nunca borra previos)
  /// y notifica a la UI si cambió.
  void recordTmdbVerdict(VodItem item, {required bool kidsAllowed}) {
    final key = tmdbKeyFor(item);
    if (key.isEmpty) return;
    bool changed = false;
    if (!kidsAllowed) {
      changed = _tmdbAdultKeys.add(key);
      if (_tmdbSafeKeys.remove(key)) changed = true;
      if (_tmdbAdultKeys.length > _maxTmdbAdultKeys) {
        _tmdbAdultKeys.remove(_tmdbAdultKeys.first);
      }
    } else if (!_tmdbAdultKeys.contains(key)) {
      changed = _tmdbSafeKeys.add(key);
      if (_tmdbSafeKeys.length > _maxTmdbSafeKeys) {
        _tmdbSafeKeys.remove(_tmdbSafeKeys.first);
      }
    }
    if (changed) {
      _schedulePersist();
      _scheduleNotify();
    }
  }

  /// Refresca la BD en segundo plano (fire-and-forget, nunca bloquea la UI).
  /// Hace UNIÓN sobre los slugs previos (jamás pierde datos si un género falla)
  /// y notifica a las pantallas en cuanto llegan nuevos títulos adultos.
  Future<void> refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      await load();
      final beforeSlugs = _adultSlugs.length;
      final beforeTitles = _adultTitles.length;
      for (final genre in _adultGenres) {
        final (slugs, titles) = await _collectGenre(genre);
        if (slugs.isNotEmpty || titles.isNotEmpty) {
          final addedSlug = _adultSlugs.length;
          _adultSlugs.addAll(slugs);
          _adultTitles.addAll(titles);
          if (_adultSlugs.length != addedSlug) {
            _scheduleNotify();
          }
        }
      }
      if (_adultSlugs.length != beforeSlugs ||
          _adultTitles.length != beforeTitles) {
        debugPrint(
          '[AdultContentFilter] BD adulta actualizada: '
          '${_adultSlugs.length} slugs / ${_adultTitles.length} títulos',
        );
        await _persistNow();
        _scheduleNotify();
      }
    } catch (_) {
    } finally {
      _refreshing = false;
    }
  }

  Future<(Set<String>, Set<String>)> _collectGenre(String genre) async {
    final outSlugs = <String>{};
    final outTitles = <String>{};
    final first = await _fetchDirectoryPage(genre, 1);
    if (first == null) return (outSlugs, outTitles);
    final (p1Slugs, p1Titles, totalPages) = first;
    outSlugs.addAll(p1Slugs);
    outTitles.addAll(p1Titles);

    final cappedLast =
        totalPages > _maxPagesPerGenre ? _maxPagesPerGenre : totalPages;
    // Descarga en lotes de 3 páginas en paralelo sin abortar si 1 página da timeout.
    for (var p = 2; p <= cappedLast; p += 3) {
      final batch = <Future<(Set<String>, Set<String>, int)?>>[
        for (var j = p; j < p + 3 && j <= cappedLast; j++)
          _fetchDirectoryPage(genre, j),
      ];
      final results = await Future.wait(batch);
      for (final res in results) {
        if (res == null) continue;
        outSlugs.addAll(res.$1);
        outTitles.addAll(res.$2);
      }
    }
    return (outSlugs, outTitles);
  }

  Future<(Set<String>, Set<String>, int)?> _fetchDirectoryPage(
    String genre,
    int page,
  ) async {
    final baseUrl = RemoteProvidersConfig.instance.jkAnimeBaseUrl;
    // Sin `&tipo=animes` para cubrir también OVAs, ONAs y películas hentai/ecchi.
    final url = '$baseUrl/directorio?p=$page&genero=$genre&filtro=popularidad';
    try {
      final res = await SharedHttpPool.scrapers.client
          .get(Uri.parse(url), headers: StreamValidator.browserHeaders)
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final html = res.body;
      const key = 'var animes = ';
      final st = html.indexOf(key);
      if (st == -1) return null;
      final startIdx = st + key.length;
      final endIdx = html.indexOf(';\n', startIdx);
      if (endIdx == -1) return null;
      final blob = html.substring(startIdx, endIdx);
      final j = jsonDecode(blob);
      if (j is! Map) return null;
      final data = j['data'];
      final lastPage = (j['last_page'] as num?)?.toInt() ?? 1;
      final total = (j['total'] as num?)?.toInt() ?? 0;
      // Guard defensivo: si JKAnime ignora un género inválido y devuelve todo
      // el catálogo (>1000 títulos), jamás contaminar la lista adulta.
      if (total > 1000) return null;
      final slugs = <String>{};
      final titles = <String>{};
      if (data is List) {
        for (final a in data) {
          if (a is! Map) continue;
          final slug = _normalizeSlug(a['slug']?.toString() ?? '');
          if (slug.isNotEmpty) slugs.add(slug);
          final title = _normalizeTitleKey(a['title']?.toString() ?? '');
          if (title.length >= 4) titles.add(title);
        }
      }
      return (slugs, titles, lastPage);
    } catch (_) {
      return null;
    }
  }

  void _scheduleNotify() {
    if (_notifyTimer?.isActive ?? false) return;
    _notifyTimer = Timer(const Duration(milliseconds: 350), () {
      _notifyTimer = null;
      notifyListeners();
    });
  }

  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(seconds: 2), () {
      _persistTimer = null;
      unawaited(_persistNow());
    });
  }

  Future<void> _persistNow() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_prefsKey, jsonEncode(_adultSlugs.toList()..sort()));
      await sp.setString(
        _prefsTitlesKey,
        jsonEncode(_adultTitles.toList()..sort()),
      );
      await sp.setString(
        _prefsTmdbAdultKey,
        jsonEncode(_tmdbAdultKeys.toList()..sort()),
      );
      await sp.setString(
        _prefsTmdbSafeKey,
        jsonEncode(_tmdbSafeKeys.toList()..sort()),
      );
    } catch (_) {}
  }

  static String _normalizeSlug(String slug) => slug
      .trim()
      .toLowerCase()
      .replaceFirst(RegExp(r'^(?:jk_|sk_a_|sk_s_|tio_)'), '');

  static String _normalizeTitleKey(String title) =>
      StreamValidator.normalizeTitle(title);

  /// Útil para pruebas: inyecta slugs sin red y notifica a listeners.
  @visibleForTesting
  void seedSlugs(Iterable<String> slugs, {Iterable<String> titles = const []}) {
    for (final s in slugs) {
      final norm = _normalizeSlug(s);
      if (norm.isNotEmpty) _adultSlugs.add(norm);
    }
    for (final t in titles) {
      final norm = _normalizeTitleKey(t);
      if (norm.isNotEmpty) _adultTitles.add(norm);
    }
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    _persistTimer?.cancel();
    _notifyTimer?.cancel();
    _persistTimer = null;
    _notifyTimer = null;
    _adultSlugs.clear();
    _adultTitles.clear();
    _tmdbAdultKeys.clear();
    _tmdbSafeKeys.clear();
    _loadFuture = null;
    _refreshing = false;
  }
}
