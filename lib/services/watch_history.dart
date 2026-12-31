import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';
import 'inutil_cloud_backup_service.dart';
import 'vod_catalog_service.dart';

/// Registro de reproducción local ("Seguir viendo"), al estilo Netflix.
/// Guarda progreso exacto por título (y episodio activo en Series/Anime)
/// para reanudar exactamente donde te quedaste aunque se cierre la app.
class WatchProgress {
  final String id;
  final String title;
  final String poster;
  final String backdrop;
  final String overview;
  final String rating;
  final String year;
  final String genre;
  final String slug;
  final String provider;
  final bool isSeries;
  final bool isAnime;
  final double positionSec;
  final double durationSec;
  final int seasonNumber;
  final int episodeNumber;
  final String episodeTitle;
  final bool seriesCompleted;
  final int updatedAt;

  const WatchProgress({
    required this.id,
    required this.title,
    this.poster = '',
    this.backdrop = '',
    this.overview = '',
    this.rating = '',
    this.year = '',
    this.genre = '',
    this.slug = '',
    this.provider = '',
    this.isSeries = false,
    this.isAnime = false,
    this.positionSec = 0,
    this.durationSec = 0,
    this.seasonNumber = 1,
    this.episodeNumber = 1,
    this.episodeTitle = '',
    this.seriesCompleted = false,
    this.updatedAt = 0,
  });

  /// Fracción vista 0.0 – 1.0 (mínimo visible 0.03 para que la barra se note).
  double get fraction {
    if (durationSec <= 0) return 0.05;
    return (positionSec / durationSec).clamp(0.03, 0.99).toDouble();
  }

  bool get finished => durationSec > 0 && positionSec / durationSec > 0.93;

  String get label {
    final epPrefix = isSeries ? 'T$seasonNumber·E$episodeNumber · ' : '';
    if (durationSec <= 0) return '${epPrefix}Viendo';
    if (isSeries && finished) {
      return 'T$seasonNumber·E$episodeNumber listo · Siguiente';
    }
    final left = ((durationSec - positionSec) / 60).round();
    if (left <= 0) return '${epPrefix}Casi terminada';
    return '${epPrefix}Quedan $left min';
  }

  /// Reconstruye el item para volver a abrir su detalle/reproductor.
  VodItem toVodItem() => VodItem(
        id: id,
        title: title,
        poster: poster,
        backdrop: backdrop,
        overview: overview,
        rating: rating,
        year: year,
        genre: genre,
        slug: slug,
        provider: provider,
        isSeries: isSeries,
        isAnime: isAnime,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'poster': poster,
        'backdrop': backdrop,
        if (overview.isNotEmpty) 'overview': overview,
        if (rating.isNotEmpty) 'rating': rating,
        'year': year,
        'genre': genre,
        'slug': slug,
        'provider': provider,
        'isSeries': isSeries,
        'isAnime': isAnime,
        'positionSec': positionSec,
        'durationSec': durationSec,
        'seasonNumber': seasonNumber,
        'episodeNumber': episodeNumber,
        'episodeTitle': episodeTitle,
        if (seriesCompleted) 'seriesCompleted': true,
        'updatedAt': updatedAt,
      };

  factory WatchProgress.fromJson(Map<String, dynamic> j) => WatchProgress(
        id: j['id'] as String? ?? '',
        title: j['title'] as String? ?? '',
        poster: j['poster'] as String? ?? '',
        backdrop: j['backdrop'] as String? ?? '',
        overview: j['overview'] as String? ?? '',
        rating: j['rating'] as String? ?? '',
        year: j['year'] as String? ?? '',
        genre: j['genre'] as String? ?? '',
        slug: j['slug'] as String? ?? '',
        provider: j['provider'] as String? ?? '',
        isSeries: j['isSeries'] as bool? ?? false,
        isAnime: j['isAnime'] as bool? ?? false,
        positionSec: (j['positionSec'] as num?)?.toDouble() ?? 0,
        durationSec: (j['durationSec'] as num?)?.toDouble() ?? 0,
        seasonNumber: (j['seasonNumber'] as num?)?.toInt() ?? 1,
        episodeNumber: (j['episodeNumber'] as num?)?.toInt() ?? 1,
        episodeTitle: j['episodeTitle'] as String? ?? '',
        seriesCompleted: j['seriesCompleted'] as bool? ?? false,
        updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

class WatchHistory extends ChangeNotifier {
  static final WatchHistory _instance = WatchHistory._internal();
  factory WatchHistory() => _instance;
  WatchHistory._internal();

  static const _key = 'inutiltv_watch_history_v1';
  static const _watchedEpsKey = 'inutiltv_watched_episodes_v1';
  static const _maxEntries = 120;

  String _profileId = 'main';
  List<WatchProgress> _cache = [];
  Map<String, Set<String>> _watchedEpisodes = {};
  bool _loaded = false;
  bool _loadFailed = false;
  Future<void>? _loadingFuture;
  String? _loadingProfileId;

  String get activeProfileId => _profileId;
  String get _storageKey => _profileId == 'main' ? _key : '${_key}_$_profileId';
  String get _storageWatchedEpsKey =>
      _profileId == 'main' ? _watchedEpsKey : '${_watchedEpsKey}_$_profileId';

  /// Historial ordenado del más reciente al más antiguo.
  List<WatchProgress> get items => List.unmodifiable(_cache);

  /// Elementos activos para el carrusel «Seguir viendo» estilo Netflix:
  /// oculta automáticamente películas ya terminadas (>93%) y series marcadas
  /// como completadas o vistas por el usuario, conservando series en curso
  /// para avanzar al siguiente episodio.
  List<WatchProgress> get continueWatchingItems => List.unmodifiable(
        _cache.where((p) => !p.seriesCompleted && (p.isSeries || !p.finished)),
      );

  /// Cambia el almacén activo al perfil indicado (aislamiento Adulto vs Niños).
  Future<void> switchProfile(String profileId) async {
    final clean = profileId.trim().isEmpty ? 'main' : profileId.trim();
    if (_profileId == clean && _loaded) return;
    _profileId = clean;
    _loaded = false;
    _loadFailed = false;
    _cache = [];
    _watchedEpisodes = {};
    notifyListeners();
    await load();
  }

  /// Copia de solo lectura de episodios marcados como vistos por `seriesId`.
  Map<String, Set<String>> get watchedEpisodesSnapshot => {
        for (final e in _watchedEpisodes.entries)
          e.key: Set<String>.unmodifiable(e.value),
      };

  Future<void> load() async {
    if (_loaded) return;
    final pid = _profileId;
    if (_loadingFuture != null && _loadingProfileId == pid) {
      return _loadingFuture!;
    }
    final key = _storageKey;
    final epsKey = _storageWatchedEpsKey;
    _loadingProfileId = pid;
    final future = () async {
      _loadFailed = false;
      try {
        final sp = await SharedPreferences.getInstance();
        if (pid != _profileId) return;
        final raw = sp.getString(key);
        final parsedCache = <WatchProgress>[];
        if (raw != null && raw.isNotEmpty) {
          final list = (jsonDecode(raw) as List)
              .map((e) => WatchProgress.fromJson(e as Map<String, dynamic>))
              .where((p) => p.id.isNotEmpty && p.title.isNotEmpty)
              .toList();
          list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
          parsedCache.addAll(list.take(_maxEntries));
        }
        final rawEps = sp.getString(epsKey);
        final parsedEps = <String, Set<String>>{};
        if (rawEps != null && rawEps.isNotEmpty) {
          final map = jsonDecode(rawEps) as Map<String, dynamic>;
          parsedEps.addAll(
            map.map(
              (k, v) =>
                  MapEntry(k, (v as List).map((e) => e.toString()).toSet()),
            ),
          );
        }
        if (pid != _profileId) return;
        _cache = parsedCache;
        _watchedEpisodes = parsedEps;
      } catch (_) {
        if (pid != _profileId) return;
        // No marcar _loaded = true tras error de lectura: protege el disco contra
        // sobrescritura accidental y conserva en memoria la última copia válida.
        _loadFailed = true;
        return;
      }
      _loaded = true;
      notifyListeners();
    }();
    _loadingFuture = future;
    try {
      await future;
    } finally {
      if (identical(_loadingFuture, future)) {
        _loadingFuture = null;
        _loadingProfileId = null;
      }
    }
  }

  /// Devuelve el progreso guardado de un título (o null si no existe).
  WatchProgress? progressFor(String id) {
    for (final p in _cache) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Busca el progreso por `id` exacto y, si no existe, por clave canónica del
  /// show (unifica el historial de un mismo anime/serie abierto desde JKAnime,
  /// SeriesKao o Poseidon).
  WatchProgress? progressForItem(VodItem item) {
    final exact = progressFor(item.id);
    if (exact != null) return exact;
    final key = VodCatalogService.canonicalShowKey(item);
    for (final p in _cache) {
      if (VodCatalogService.canonicalShowKey(p.toVodItem()) == key) {
        return p;
      }
    }
    return null;
  }

  /// Comprueba si un episodio específico ya fue marcado como visto.
  bool isEpisodeWatched(String seriesId, int season, int episode) {
    final set = _watchedEpisodes[seriesId];
    if (set == null) return false;
    return set.contains('${season}x$episode');
  }

  /// Comprueba si un episodio fue visto considerando tanto el `id` actual como
  /// la entrada canónica del mismo show en otro proveedor.
  bool isEpisodeWatchedForItem(VodItem item, int season, int episode) {
    if (isEpisodeWatched(item.id, season, episode)) return true;
    final canon = progressForItem(item);
    if (canon != null && canon.id != item.id) {
      return isEpisodeWatched(canon.id, season, episode);
    }
    return false;
  }

  /// Marca un episodio como visto (se dispara automáticamente al superar 85%).
  Future<void> markEpisodeWatched(
      String seriesId, int season, int episode) async {
    await load();
    if (_loadFailed || seriesId.isEmpty) return;
    final set = _watchedEpisodes.putIfAbsent(seriesId, () => <String>{});
    if (set.add('${season}x$episode')) {
      notifyListeners();
      await _persistWatchedEpisodes();
    }
  }

  /// Registra/actualiza el progreso exacto de un título VOD.
  ///
  /// Cuando [notify] es `false` (guardado silencioso periódico durante
  /// reproducción a pantalla completa), actualiza memoria y disco para no
  /// perder el avance si la TV se apaga, pero evita despertar a pantallas
  /// ocultas (`HomeTab`, `VodDetailModal`, `XuperService`) en mitad de un
  /// fotograma de video. Al pausar, completar o cerrar el reproductor se llama
  /// con `notify: true`.
  Future<void> record(
    VodItem item, {
    double positionSec = 0,
    double durationSec = 0,
    int seasonNumber = 1,
    int episodeNumber = 1,
    String episodeTitle = '',
    bool seriesCompleted = false,
    bool notify = true,
  }) async {
    await load();
    if (_loadFailed) return;
    if (item.id.isEmpty || item.title.isEmpty) return;

    // Ignora aperturas menores a 5 segundos solo si es el MISMO episodio/título
    // (así cambiar de Ep. 1 a Ep. 2 y pausar a los 4 s SÍ actualiza al Ep. 2).
    if (positionSec < 5 &&
        durationSec > 0 &&
        positionSec < durationSec * 0.02) {
      final existing = progressForItem(item);
      final sameEpisode = !item.isSeries ||
          (existing != null &&
              existing.seasonNumber == seasonNumber &&
              existing.episodeNumber == episodeNumber);
      if (existing != null && sameEpisode && existing.positionSec >= 5) return;
    }

    if (item.isSeries &&
        durationSec > 0 &&
        (positionSec / durationSec) >= 0.85) {
      final set = _watchedEpisodes.putIfAbsent(item.id, () => <String>{});
      if (set.add('${seasonNumber}x$episodeNumber')) {
        await _persistWatchedEpisodes(triggerBackup: notify);
      }
    }

    final entry = WatchProgress(
      id: item.id,
      title: item.title,
      poster: item.poster,
      backdrop: item.backdrop.isNotEmpty ? item.backdrop : item.poster,
      overview: item.overview,
      rating: item.rating,
      year: item.year,
      genre: item.genre,
      slug: item.slug,
      provider: item.provider,
      isSeries: item.isSeries,
      isAnime: item.isAnime,
      positionSec: positionSec,
      durationSec: durationSec,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      episodeTitle: episodeTitle,
      seriesCompleted: seriesCompleted,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );

    final canonKey = VodCatalogService.canonicalShowKey(item);
    // Migrar episodios vistos si el mismo show cambió de ID/proveedor para no
    // perder las marcas de capítulos completados al consolidar el historial.
    var migratedWatched = false;
    for (final p in _cache) {
      if (p.id != item.id &&
          VodCatalogService.canonicalShowKey(p.toVodItem()) == canonKey) {
        final oldSet = _watchedEpisodes.remove(p.id);
        if (oldSet != null && oldSet.isNotEmpty) {
          final targetSet =
              _watchedEpisodes.putIfAbsent(item.id, () => <String>{});
          final before = targetSet.length;
          targetSet.addAll(oldSet);
          if (targetSet.length > before) migratedWatched = true;
        }
      }
    }
    if (migratedWatched) {
      await _persistWatchedEpisodes(triggerBackup: notify);
    }

    _cache.removeWhere(
      (p) =>
          p.id == item.id ||
          VodCatalogService.canonicalShowKey(p.toVodItem()) == canonKey,
    );
    _cache.insert(0, entry);
    if (_cache.length > _maxEntries) _cache = _cache.take(_maxEntries).toList();
    if (notify) {
      notifyListeners();
    }
    await _persist(triggerBackup: notify);
  }

  /// Marca manualmente un título como visto (estilo «Ya la vi» de Netflix)
  /// y lo retira automáticamente del carrusel «Seguir viendo».
  Future<void> markFinished(
    VodItem item, {
    int seasonNumber = 1,
    int episodeNumber = 1,
  }) async {
    await load();
    if (_loadFailed || item.id.isEmpty) return;
    if (item.isSeries) {
      await markEpisodeWatched(item.id, seasonNumber, episodeNumber);
    }
    await record(
      item,
      positionSec: 100,
      durationSec: 100,
      seasonNumber: seasonNumber,
      episodeNumber: episodeNumber,
      seriesCompleted: item.isSeries,
      notify: true,
    );
  }

  Future<void> remove(String id) async {
    await load();
    _cache.removeWhere((p) => p.id == id);
    notifyListeners();
    await _persist();
  }

  Future<void> clear() async {
    await load();
    _loadFailed = false;
    _cache = [];
    _watchedEpisodes = {};
    notifyListeners();
    await _persist();
    await _persistWatchedEpisodes();
  }

  Future<void> reloadFromDisk() async {
    _loaded = false;
    _loadFailed = false;
    await load();
  }

  Future<void> _persist({bool triggerBackup = true}) async {
    if (_loadFailed) return;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _storageKey,
        jsonEncode(_cache.map((p) => p.toJson()).toList()),
      );
      if (triggerBackup && _profileId == 'main') {
        InutilTvCloudBackupService.instance.schedulePush();
      }
    } catch (_) {}
  }

  Future<void> _persistWatchedEpisodes({bool triggerBackup = true}) async {
    if (_loadFailed) return;
    try {
      final sp = await SharedPreferences.getInstance();
      final encoded = _watchedEpisodes.map((k, v) => MapEntry(k, v.toList()));
      await sp.setString(_storageWatchedEpsKey, jsonEncode(encoded));
      if (triggerBackup && _profileId == 'main') {
        InutilTvCloudBackupService.instance.schedulePush();
      }
    } catch (_) {}
  }
}
