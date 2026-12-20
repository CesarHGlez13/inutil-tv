import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';
import 'inutil_cloud_backup_service.dart';
import 'tv_taste_profile_service.dart';
import 'vod_catalog_service.dart';

/// "Mi Lista" persistente para Películas, Series y Anime de InútilTV.
class MyListService extends ChangeNotifier {
  MyListService._();
  static final MyListService instance = MyListService._();

  static const _key = 'inutiltv_my_list_v1';
  static const deletedKey = 'inutiltv_my_list_deleted_v1';
  static const _maxItems = 80;
  static const _maxTombstones = 120;

  String _profileId = 'main';
  List<VodItem> _items = [];
  Map<String, int> _deletedAt = {};
  bool _loaded = false;
  bool _loadFailed = false;
  Future<void>? _loadingFuture;
  String? _loadingProfileId;

  String get activeProfileId => _profileId;
  String get _storageKey => _profileId == 'main' ? _key : '${_key}_$_profileId';
  String get _storageDeletedKey =>
      _profileId == 'main' ? deletedKey : '${deletedKey}_$_profileId';

  List<VodItem> get items => List.unmodifiable(_items);
  Map<String, int> get deletedTimestampsSnapshot =>
      Map.unmodifiable(_deletedAt);

  bool contains(String id) => _items.any((it) => it.id == id);

  /// Comprueba si el título está en Mi Lista por `id` o por clave canónica
  /// (ej. el mismo anime abierto desde JKAnime, SeriesKao o Poseidon).
  bool containsItem(VodItem item) {
    if (contains(item.id)) return true;
    final key = VodCatalogService.canonicalShowKey(item);
    return _items.any((it) => VodCatalogService.canonicalShowKey(it) == key);
  }

  /// Cambia el almacén de Mi Lista al perfil indicado (Adulto vs Niños).
  Future<void> switchProfile(String profileId) async {
    final clean = profileId.trim().isEmpty ? 'main' : profileId.trim();
    if (_profileId == clean && _loaded) return;
    _profileId = clean;
    _loaded = false;
    _loadFailed = false;
    _items = [];
    _deletedAt = {};
    notifyListeners();
    await load();
  }

  Future<void> load() async {
    if (_loaded) return;
    final pid = _profileId;
    if (_loadingFuture != null && _loadingProfileId == pid) {
      return _loadingFuture!;
    }
    final key = _storageKey;
    final delKey = _storageDeletedKey;
    _loadingProfileId = pid;
    final future = () async {
      _loadFailed = false;
      try {
        final sp = await SharedPreferences.getInstance();
        if (pid != _profileId) return;
        final raw = sp.getString(key);
        final parsedItems = <VodItem>[];
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw) as List;
          parsedItems.addAll(
            decoded
                .whereType<Map>()
                .map((e) => VodItem.fromJson(e.cast<String, dynamic>()))
                .where((v) => v.id.isNotEmpty && v.title.isNotEmpty)
                .take(_maxItems),
          );
        }
        final rawDel = sp.getString(delKey);
        final parsedDel = <String, int>{};
        if (rawDel != null && rawDel.isNotEmpty) {
          final decodedDel = jsonDecode(rawDel);
          if (decodedDel is Map) {
            for (final e in decodedDel.entries) {
              if (e.value is num) {
                parsedDel[e.key.toString()] = (e.value as num).toInt();
              }
            }
          }
        }
        if (pid != _profileId) return;
        _items = parsedItems;
        _deletedAt = parsedDel;
      } catch (_) {
        if (pid != _profileId) return;
        // Proteger contra sobrescritura accidental de disco ante error transitorio.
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

  void _recordTombstone(String id) {
    if (id.isEmpty) return;
    _deletedAt[id] = DateTime.now().millisecondsSinceEpoch;
    if (_deletedAt.length > _maxTombstones) {
      final sorted = _deletedAt.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      _deletedAt = Map.fromEntries(sorted.take(_maxTombstones));
    }
  }

  /// Alterna un título en Mi Lista y devuelve `true` si quedó guardado.
  Future<bool> toggle(VodItem item) async {
    await load();
    if (_loadFailed) return containsItem(item);
    final canonKey = VodCatalogService.canonicalShowKey(item);
    var idx = _items.indexWhere((it) => it.id == item.id);
    if (idx < 0) {
      idx = _items.indexWhere(
        (it) => VodCatalogService.canonicalShowKey(it) == canonKey,
      );
    }
    bool added;
    if (idx >= 0) {
      final removedId = _items[idx].id;
      _items.removeAt(idx);
      _recordTombstone(removedId);
      if (removedId != item.id) _recordTombstone(item.id);
      added = false;
    } else {
      _deletedAt.remove(item.id);
      // Guardar versión ligera (sin lista gigante de episodios embebida)
      final compact = VodItem(
        id: item.id,
        title: item.title,
        poster: item.poster,
        backdrop: item.backdrop,
        overview: item.overview,
        year: item.year,
        genre: item.genre,
        rating: item.rating,
        duration: item.duration,
        isSeries: item.isSeries,
        isAnime: item.isAnime,
        slug: item.slug,
        provider: item.provider,
        quality: item.quality,
        sources: item.sources.take(3).toList(),
        seasonRefs: item.seasonRefs,
      );
      _items.insert(0, compact);
      if (_items.length > _maxItems) {
        _items = _items.take(_maxItems).toList();
      }
      added = true;
    }
    notifyListeners();
    await _persist();
    unawaited(
      TvTasteProfileService.instance.recordMyListSignal(item, added: added),
    );
    return added;
  }

  Future<void> remove(String id) async {
    await load();
    if (_loadFailed) return;
    final removed = _items.where((it) => it.id == id).toList();
    _items.removeWhere((it) => it.id == id);
    _recordTombstone(id);
    notifyListeners();
    await _persist();
    if (removed.isNotEmpty) {
      unawaited(
        TvTasteProfileService.instance
            .recordMyListSignal(removed.first, added: false),
      );
    }
  }

  Future<void> clear() async {
    await load();
    _loadFailed = false;
    for (final it in _items) {
      _recordTombstone(it.id);
    }
    _items = [];
    notifyListeners();
    await _persist();
  }

  Future<void> reloadFromDisk() async {
    _loaded = false;
    _loadFailed = false;
    await load();
  }

  Future<void> _persist() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _storageKey,
        jsonEncode(_items.map((e) => e.toJson()).toList()),
      );
      await sp.setString(_storageDeletedKey, jsonEncode(_deletedAt));
      if (_profileId == 'main') {
        InutilTvCloudBackupService.instance.schedulePush();
      }
    } catch (_) {}
  }
}
