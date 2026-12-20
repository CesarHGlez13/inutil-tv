import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../firebase_config.dart';
import '../network_config_service.dart';
import 'visual_track_identity.dart';

/// Winning visual media kind returned by the Inutix Media Vault cascade.
enum MediaVaultVisualWinner { canvas, animated, cover }

/// Contribution asset kind accepted by `POST /v1/media/contribute`.
enum MediaVaultContributeKind { canvas, animated, cover }

/// Immutable media blob descriptor from `/v1/media/resolve`.
@immutable
class MediaVaultBlob {
  const MediaVaultBlob({
    required this.sha256,
    required this.mimeType,
    required this.bytes,
    required this.width,
    required this.height,
    required this.url,
    this.durationMs = 0,
    this.sourceKind = '',
  });

  final String sha256;
  final String mimeType;
  final int bytes;
  final int width;
  final int height;
  final Uri url;
  final int durationMs;
  final String sourceKind;

  static MediaVaultBlob? fromJson(
    Object? raw, {
    required Uri baseUri,
  }) {
    if (raw is! Map) return null;
    final rawUrl = (raw['url'] ?? '').toString().trim();
    if (rawUrl.isEmpty) return null;
    final resolvedUrl =
        rawUrl.startsWith('http://') || rawUrl.startsWith('https://')
            ? Uri.tryParse(rawUrl)
            : baseUri.resolve(rawUrl);
    if (resolvedUrl == null) return null;
    return MediaVaultBlob(
      sha256: (raw['sha256'] ?? '').toString().trim(),
      mimeType: (raw['mimeType'] ?? '').toString().trim(),
      bytes: (raw['bytes'] as num?)?.toInt() ?? 0,
      width: (raw['width'] as num?)?.toInt() ?? 0,
      height: (raw['height'] as num?)?.toInt() ?? 0,
      url: resolvedUrl,
      durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
      sourceKind: (raw['sourceKind'] ?? '').toString().trim(),
    );
  }
}

/// Resolution entry returned by `GET /v1/media/resolve` or `POST /v1/media/resolve-batch`.
@immutable
class MediaVaultVisualEntry {
  const MediaVaultVisualEntry({
    required this.found,
    required this.canonicalKey,
    this.title = '',
    this.artist = '',
    this.album = '',
    this.videoId = '',
    this.durationMs = 0,
    this.winner = MediaVaultVisualWinner.cover,
    this.canvas,
    this.animated,
    this.cover512,
    this.cover1024,
    this.cover1200,
  });

  final bool found;
  final String canonicalKey;
  final String title;
  final String artist;
  final String album;
  final String videoId;
  final int durationMs;
  final MediaVaultVisualWinner winner;
  final MediaVaultBlob? canvas;
  final MediaVaultBlob? animated;
  final MediaVaultBlob? cover512;
  final MediaVaultBlob? cover1024;
  final MediaVaultBlob? cover1200;

  Uri? get bestCoverUrl => cover1200?.url ?? cover1024?.url ?? cover512?.url;

  /// Picks the definitive video URL according to the user's selected mode.
  Uri? videoUrlForMode({required bool canvasMode, required bool animatedMode}) {
    if (canvasMode) {
      return canvas?.url ?? animated?.url;
    }
    if (animatedMode) {
      // Compatible with both separated (`animated`) and legacy single-blob
      // (`canvas` with `sourceKind` containing `apple_animated`) responses.
      if (animated != null) return animated!.url;
      if (canvas != null &&
          canvas!.sourceKind.toLowerCase().contains('apple')) {
        return canvas!.url;
      }
      return null;
    }
    return null;
  }

  static MediaVaultVisualEntry? fromJson(
    Object? raw, {
    required Uri baseUri,
  }) {
    if (raw is! Map) return null;
    final found = raw['found'] == true || raw['resolved'] == true;
    final key = (raw['canonicalKey'] ?? '').toString().trim();
    if (!found && key.isEmpty) {
      return MediaVaultVisualEntry(found: false, canonicalKey: key);
    }
    final canvasBlob = MediaVaultBlob.fromJson(raw['canvas'], baseUri: baseUri);
    final animatedBlob = MediaVaultBlob.fromJson(
      raw['animated'],
      baseUri: baseUri,
    );
    final cover512 = MediaVaultBlob.fromJson(raw['cover512'], baseUri: baseUri);
    final cover1024 = MediaVaultBlob.fromJson(
      raw['cover1024'],
      baseUri: baseUri,
    );
    final cover1200 = MediaVaultBlob.fromJson(
      raw['cover1200'],
      baseUri: baseUri,
    );
    final rawWinner = (raw['winner'] ?? '').toString().trim().toLowerCase();
    final MediaVaultVisualWinner winner;
    if (rawWinner == 'canvas' && canvasBlob != null) {
      winner = MediaVaultVisualWinner.canvas;
    } else if (rawWinner == 'animated' &&
        (animatedBlob != null || canvasBlob != null)) {
      winner = MediaVaultVisualWinner.animated;
    } else if (canvasBlob != null) {
      final isAppleLegacy =
          canvasBlob.sourceKind.toLowerCase().contains('apple') &&
              animatedBlob == null;
      winner = isAppleLegacy
          ? MediaVaultVisualWinner.animated
          : MediaVaultVisualWinner.canvas;
    } else if (animatedBlob != null) {
      winner = MediaVaultVisualWinner.animated;
    } else {
      winner = MediaVaultVisualWinner.cover;
    }

    return MediaVaultVisualEntry(
      found: found,
      canonicalKey: key,
      title: (raw['title'] ?? '').toString().trim(),
      artist: (raw['artist'] ?? '').toString().trim(),
      album: (raw['album'] ?? '').toString().trim(),
      videoId: (raw['videoId'] ?? '').toString().trim(),
      durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
      winner: winner,
      canvas: canvasBlob,
      animated: animatedBlob,
      cover512: cover512,
      cover1024: cover1024,
      cover1200: cover1200,
    );
  }
}

/// Request item for `/v1/media/resolve-batch`.
@immutable
class MediaVaultTrackQuery {
  const MediaVaultTrackQuery({
    required this.title,
    required this.artist,
    this.album = '',
    this.videoId = '',
  });

  final String title;
  final String artist;
  final String album;
  final String videoId;

  String get canonicalKey => canonicalVisualTrackKey(title, artist);
}

/// Computes the canonical track key shared byte-for-byte with
/// `inutix_media_vault/identity.py` (`HANDOFF_CONTRACT.md`).
String canonicalVisualTrackKey(String title, String artist) {
  final t =
      normalVisualText(withoutFeaturedTitle(cleanVisualTrackTitle(title)));
  final a = normalVisualText(primaryVisualArtist(artist));
  if (t.isEmpty || a.isEmpty) return '';
  return '$t|$a';
}

/// Computes the canonical album key (`album|primary_artist`) so all tracks
/// belonging to the same album—and album detail pages—share 1 single animated
/// cover blob (`SHA-256`) on the Media Vault server without duplication.
String canonicalVisualAlbumKey(String album, String artist) {
  final al = normalVisualText(cleanVisualTrackTitle(album));
  final a = normalVisualText(primaryVisualArtist(artist));
  if (al.isEmpty || a.isEmpty) return '';
  return '$al|$a';
}

final RegExp _vaultBlobPathPattern = RegExp(
  r'^/v1/media/blob/(canvas|animated|cover)/([a-f0-9]{64})$',
);

/// Returns a signature-free, host-independent cache key for immutable Inutix
/// Media Vault blobs (`/v1/media/blob/<group>/<sha256>?exp=...&sig=...`) so
/// Smart Cache, [PlaybackVisualCache], and `AnimatedCoverVisualEngine` reuse
/// the exact same local file across sibling album tracks, fresh HMAC signatures,
/// and `api.inutix.com` <-> `backup.inutix.com` failover.
String canonicalVisualAssetKey(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri != null) {
    final match = _vaultBlobPathPattern.firstMatch(uri.path);
    if (match != null) {
      return 'inutix-vault-blob/${match.group(1)}/${match.group(2)}';
    }
  }
  return trimmed;
}

/// URI convenience wrapper for [canonicalVisualAssetKey].
String? canonicalVisualAssetUriKey(Uri? uri) {
  if (uri == null) return null;
  final key = canonicalVisualAssetKey(uri.toString());
  return key.isEmpty ? null : key;
}

typedef VaultHttpGet = Future<({int statusCode, String body})?> Function(
  Uri uri,
  Map<String, String> headers,
  Duration timeout,
);

typedef VaultHttpPost = Future<({int statusCode, String body})?> Function(
  Uri uri,
  Map<String, String> headers,
  String jsonBody,
  Duration timeout,
);

/// Client for the private Inutix Media Vault (`HANDOFF_CONTRACT.md`).
///
/// Features:
///  - Aggressive `1.8 s` per-request timeout so blocked/slow relays never stall
///    playback transitions.
///  - 5-minute circuit breaker after 2 consecutive network/proxy/404/501 errors
///    so corporate Wi-Fi firewalls incur zero ongoing latency.
///  - Automatic failover from `api.inutix.com` to `backup.inutix.com`.
///  - In-memory TTL cache with synchronous `peekCached` for Frame-0 resolution.
class InutixMediaVaultClient {
  InutixMediaVaultClient({
    List<String>? baseUrls,
    String Function()? bearerTokenProvider,
    VaultHttpGet? httpGet,
    VaultHttpPost? httpPost,
    DateTime Function()? clock,
    this.requestTimeout = const Duration(milliseconds: 1800),
    this.circuitCooldown = const Duration(minutes: 5),
  })  : _explicitBaseUrls = baseUrls,
        _bearerTokenProvider = bearerTokenProvider ?? _defaultTokenProvider,
        _httpGet = httpGet ?? _defaultHttpGet,
        _httpPost = httpPost ?? _defaultHttpPost,
        _clock = clock ?? DateTime.now;

  static const int _maxCacheEntries = 300;
  static const int _maxAlbumCacheEntries = 180;
  static const int _maxContributedEntries = 600;
  static const Duration _hitTtl = Duration(minutes: 30);
  static const Duration _missTtl = Duration(minutes: 5);
  static const int _failuresToTripCircuit = 2;
  static final RegExp _youtubeVideoIdPattern = RegExp(r'^[A-Za-z0-9_-]{11}$');

  static HttpClient? _sharedHttpClient;
  static bool _resetterRegistered = false;

  static HttpClient _client() {
    if (!_resetterRegistered) {
      _resetterRegistered = true;
      NetworkConfigService.instance.registerHttpClientResetter(
        'media_vault_client',
        resetHttpClient,
      );
    }
    return _sharedHttpClient ??= (HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 2);
  }

  /// Cierra y recrea el cliente HTTP keep-alive compartido (p. ej. handoff Wi-Fi ↔ Datos).
  static void resetHttpClient() {
    final stale = _sharedHttpClient;
    _sharedHttpClient = null;
    try {
      stale?.close(force: true);
    } catch (_) {}
  }

  /// Resolves active Media Vault hosts dynamically so builds without explicit
  /// `--dart-define=FB_CLOUD_RELAY_HOST` still reach `api.inutix.com` and
  /// `backup.inutix.com` as soon as an authenticated Inutix session is present.
  List<String> _effectiveBaseUrls() {
    final explicit = _explicitBaseUrls;
    if (explicit != null) return explicit;

    final urls = List<String>.from(FirebaseConfig.mediaVaultBaseUrls);
    if (urls.isEmpty && _bearerTokenProvider().trim().isNotEmpty) {
      urls.add('https://api.inutix.com');
      urls.add('https://backup.inutix.com');
    }
    return urls;
  }

  static String _defaultTokenProvider() {
    return FirebaseConfig.activeSessionTokenProvider?.call().trim() ?? '';
  }

  final List<String>? _explicitBaseUrls;
  final String Function() _bearerTokenProvider;
  final VaultHttpGet _httpGet;
  final VaultHttpPost _httpPost;
  final DateTime Function() _clock;
  final Duration requestTimeout;
  final Duration circuitCooldown;

  final Map<String, ({MediaVaultVisualEntry? entry, DateTime expiresAt})>
      _cache = {};
  final Map<String, ({MediaVaultVisualEntry? entry, DateTime expiresAt})>
      _albumCache = {};
  final Map<String, Future<MediaVaultVisualEntry?>> _inFlight = {};

  int _consecutiveFailures = 0;
  DateTime? _circuitOpenUntil;

  bool get isCircuitOpen {
    final until = _circuitOpenUntil;
    if (until == null) return false;
    if (_clock().isAfter(until)) {
      _circuitOpenUntil = null;
      _consecutiveFailures = 0;
      return false;
    }
    return true;
  }

  /// Resets the circuit breaker immediately (e.g., when switching Wi-Fi/cellular).
  void resetCircuitBreaker() {
    _consecutiveFailures = 0;
    _circuitOpenUntil = null;
  }

  /// Synchronous Frame-0 cache peek (checks exact track key first, then falls
  /// back to the shared album animated cover cache when [album] is provided).
  ({bool known, MediaVaultVisualEntry? entry}) peekCached({
    required String title,
    required String artist,
    String album = '',
  }) {
    final now = _clock();
    final key = canonicalVisualTrackKey(title, artist);
    if (key.isEmpty) return (known: true, entry: null);
    final cached = _cache[key];
    if (cached != null) {
      if (cached.expiresAt.isAfter(now)) {
        if (cached.entry != null) {
          return (known: true, entry: cached.entry);
        }
        // Track itself had no Canvas/entry; check if its album already has a
        // cached animated cover so sibling album tracks still hit Frame 0.
        final albumHit = _peekAlbumCachedEntry(album, artist, now);
        if (albumHit != null) {
          return (known: true, entry: albumHit);
        }
        return (known: true, entry: null);
      }
      _cache.remove(key);
    }
    final albumHit = _peekAlbumCachedEntry(album, artist, now);
    if (albumHit != null) {
      return (known: true, entry: albumHit);
    }
    return (known: false, entry: null);
  }

  /// Synchronous Frame-0 cache peek for an album detail page (`album|artist`).
  ({bool known, MediaVaultVisualEntry? entry}) peekAlbumCached({
    required String album,
    required String artist,
  }) {
    final key = canonicalVisualAlbumKey(album, artist);
    if (key.isEmpty) return (known: true, entry: null);
    final cached = _albumCache[key];
    if (cached == null) return (known: false, entry: null);
    if (cached.expiresAt.isAfter(_clock())) {
      return (known: true, entry: cached.entry);
    }
    _albumCache.remove(key);
    return (known: false, entry: null);
  }

  MediaVaultVisualEntry? _peekAlbumCachedEntry(
    String album,
    String artist,
    DateTime now,
  ) {
    final albumKey = canonicalVisualAlbumKey(album, artist);
    if (albumKey.isEmpty) return null;
    final cached = _albumCache[albumKey];
    if (cached == null) return null;
    if (!cached.expiresAt.isAfter(now)) {
      _albumCache.remove(albumKey);
      return null;
    }
    final entry = cached.entry;
    if (entry == null) return null;
    return entry.animated != null ? entry : null;
  }

  Map<String, String> _headers() {
    final token = _bearerTokenProvider().trim();
    return <String, String>{
      'Accept': 'application/json',
      'User-Agent': 'InutixMusic/2.6.4',
      if (token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  /// Resolves a single track via `GET /v1/media/resolve`, passing [album] so
  /// the server can fall back to the shared album animated cover (`album_key`).
  Future<MediaVaultVisualEntry?> resolveVisual({
    required String title,
    required String artist,
    String album = '',
    String videoId = '',
  }) async {
    final baseUrls = _effectiveBaseUrls();
    final key = canonicalVisualTrackKey(title, artist);
    if (key.isEmpty || baseUrls.isEmpty || isCircuitOpen) return null;

    final peek = peekCached(title: title, artist: artist, album: album);
    if (peek.known) return peek.entry;

    final pending = _inFlight[key];
    if (pending != null) return pending;

    final future = _fetchSingle(
      baseUrls: baseUrls,
      canonicalKey: key,
      title: title,
      artist: artist,
      album: album,
      videoId: videoId,
    );
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(key);
    }
  }

  /// Resolves an album's animated cover / HD art directly via
  /// `GET /v1/media/resolve?album=...&artist=...&kind=album`.
  Future<MediaVaultVisualEntry?> resolveAlbumVisual({
    required String album,
    required String artist,
  }) async {
    final baseUrls = _effectiveBaseUrls();
    final albumKey = canonicalVisualAlbumKey(album, artist);
    if (albumKey.isEmpty || baseUrls.isEmpty || isCircuitOpen) return null;

    final peek = peekAlbumCached(album: album, artist: artist);
    if (peek.known) return peek.entry;

    final flightKey = 'album:$albumKey';
    final pending = _inFlight[flightKey];
    if (pending != null) return pending;

    final future = _fetchAlbum(
      baseUrls: baseUrls,
      albumKey: albumKey,
      album: album,
      artist: artist,
    );
    _inFlight[flightKey] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(flightKey);
    }
  }

  Future<MediaVaultVisualEntry?> _fetchSingle({
    required List<String> baseUrls,
    required String canonicalKey,
    required String title,
    required String artist,
    required String album,
    required String videoId,
  }) async {
    final headers = _headers();
    if (!headers.containsKey('Authorization')) {
      return null;
    }

    var allInfraFailed = true;
    for (final baseStr in baseUrls) {
      final base = Uri.tryParse(baseStr);
      if (base == null) continue;
      final uri = base.replace(
        path: '/v1/media/resolve',
        queryParameters: <String, String>{
          if (videoId.trim().isNotEmpty) 'videoId': videoId.trim(),
          'title': title.trim(),
          'artist': artist.trim(),
          if (album.trim().isNotEmpty) 'album': album.trim(),
        },
      );
      final resp = await _httpGet(uri, headers, requestTimeout);
      if (resp == null) continue;

      if (resp.statusCode == 200) {
        _recordSuccess();
        final decoded = _tryDecodeJson(resp.body);
        final entry = MediaVaultVisualEntry.fromJson(decoded, baseUri: base);
        if (entry != null && entry.found) {
          _storeCache(canonicalKey, entry, _hitTtl);
          _indexEntryAlbumIfAnimated(
            entry,
            fallbackAlbum: album,
            fallbackArtist: artist,
          );
          return entry;
        }
        _storeCache(canonicalKey, null, _missTtl);
        return null;
      }

      if (resp.statusCode == 404) {
        final decoded = _tryDecodeJson(resp.body);
        if (decoded is Map && decoded.containsKey('found')) {
          // Legitimate Vault miss (`{"found": false}`): Vault is healthy!
          _recordSuccess();
          _storeCache(canonicalKey, null, _missTtl);
          return null;
        }
        // Generic HTML/text 404 (endpoint not mounted yet or corporate proxy).
        continue;
      }

      if (resp.statusCode == 401) {
        // Auth expired/rejected: do not spam retries, trip cooldown briefly.
        allInfraFailed = true;
        break;
      }
    }

    if (allInfraFailed) {
      _recordInfraFailure();
    }
    return null;
  }

  Future<MediaVaultVisualEntry?> _fetchAlbum({
    required List<String> baseUrls,
    required String albumKey,
    required String album,
    required String artist,
  }) async {
    final headers = _headers();
    if (!headers.containsKey('Authorization')) {
      return null;
    }

    var allInfraFailed = true;
    for (final baseStr in baseUrls) {
      final base = Uri.tryParse(baseStr);
      if (base == null) continue;
      final uri = base.replace(
        path: '/v1/media/resolve',
        queryParameters: <String, String>{
          'kind': 'album',
          'album': album.trim(),
          'artist': artist.trim(),
        },
      );
      final resp = await _httpGet(uri, headers, requestTimeout);
      if (resp == null) continue;

      if (resp.statusCode == 200) {
        _recordSuccess();
        final decoded = _tryDecodeJson(resp.body);
        final entry = MediaVaultVisualEntry.fromJson(decoded, baseUri: base);
        if (entry != null && entry.found) {
          _storeAlbumCache(albumKey, entry, _hitTtl);
          return entry;
        }
        _storeAlbumCache(albumKey, null, _missTtl);
        return null;
      }

      if (resp.statusCode == 404) {
        final decoded = _tryDecodeJson(resp.body);
        if (decoded is Map && decoded.containsKey('found')) {
          _recordSuccess();
          _storeAlbumCache(albumKey, null, _missTtl);
          return null;
        }
        continue;
      }

      if (resp.statusCode == 401) {
        allInfraFailed = true;
        break;
      }
    }

    if (allInfraFailed) {
      _recordInfraFailure();
    }
    return null;
  }

  /// Resolves up to 25 tracks in 1 HTTP call via `POST /v1/media/resolve-batch`.
  /// Falls back gracefully to an empty map if the server has not yet deployed
  /// the batch endpoint or is unreachable.
  Future<Map<String, MediaVaultVisualEntry>> resolveBatch(
    List<MediaVaultTrackQuery> queries, {
    String mode = 'canvas',
  }) async {
    final baseUrls = _effectiveBaseUrls();
    if (queries.isEmpty || baseUrls.isEmpty || isCircuitOpen) {
      return const <String, MediaVaultVisualEntry>{};
    }

    final results = <String, MediaVaultVisualEntry>{};
    final uncached = <MediaVaultTrackQuery>[];
    final seen = <String>{};

    for (final q in queries) {
      final key = q.canonicalKey;
      if (key.isEmpty || !seen.add(key)) continue;
      final peek = peekCached(
        title: q.title,
        artist: q.artist,
        album: q.album,
      );
      if (peek.known) {
        if (peek.entry != null) results[key] = peek.entry!;
      } else {
        uncached.add(q);
        if (uncached.length >= 25) break;
      }
    }

    if (uncached.isEmpty) return results;

    final headers = <String, String>{
      ..._headers(),
      'Content-Type': 'application/json',
    };
    if (!headers.containsKey('Authorization')) return results;

    final body = jsonEncode(<String, dynamic>{
      'mode': mode,
      'tracks': uncached
          .map(
            (q) => <String, String>{
              'title': q.title,
              'artist': q.artist,
              if (q.album.isNotEmpty) 'album': q.album,
              if (q.videoId.isNotEmpty) 'videoId': q.videoId,
            },
          )
          .toList(growable: false),
    });

    for (final baseStr in baseUrls) {
      final base = Uri.tryParse(baseStr);
      if (base == null) continue;
      final uri = base.replace(path: '/v1/media/resolve-batch');
      final resp = await _httpPost(uri, headers, body, requestTimeout);
      if (resp == null) continue;
      if (resp.statusCode == 200) {
        _recordSuccess();
        final decoded = _tryDecodeJson(resp.body);
        final items = decoded is Map ? decoded['items'] : null;
        if (items is List) {
          for (final raw in items) {
            final entry = MediaVaultVisualEntry.fromJson(raw, baseUri: base);
            if (entry == null || entry.canonicalKey.isEmpty) continue;
            if (entry.found) {
              _storeCache(entry.canonicalKey, entry, _hitTtl);
              _indexEntryAlbumIfAnimated(entry);
              results[entry.canonicalKey] = entry;
            } else {
              _storeCache(entry.canonicalKey, null, _missTtl);
            }
          }
        }
        return results;
      }
      // 404/501 means batch endpoint isn't deployed yet: do not trip main
      // resolve circuit if it's just an unimplemented route.
      if (resp.statusCode == 404 || resp.statusCode == 501) {
        return results;
      }
    }

    _recordInfraFailure();
    return results;
  }

  /// Fetches daily/weekly trending tracks already seeded in Hot SSD via
  /// `GET /v1/media/trends`. Returns empty list cleanly if unavailable.
  Future<List<MediaVaultVisualEntry>> fetchTrends({
    String window = 'daily',
    List<String> genres = const <String>[],
    int limit = 20,
  }) async {
    final baseUrls = _effectiveBaseUrls();
    if (baseUrls.isEmpty || isCircuitOpen) {
      return const <MediaVaultVisualEntry>[];
    }
    final headers = _headers();
    if (!headers.containsKey('Authorization')) {
      return const <MediaVaultVisualEntry>[];
    }
    final queryParams = <String, String>{
      'window': window,
      'limit': limit.clamp(1, 40).toString(),
      if (genres.isNotEmpty) 'genres': genres.join(','),
    };
    for (final baseStr in baseUrls) {
      final base = Uri.tryParse(baseStr);
      if (base == null) continue;
      final uri = base.replace(
        path: '/v1/media/trends',
        queryParameters: queryParams,
      );
      final resp = await _httpGet(uri, headers, requestTimeout);
      if (resp == null) continue;
      if (resp.statusCode == 200) {
        _recordSuccess();
        final decoded = _tryDecodeJson(resp.body);
        final rawList = decoded is Map ? decoded['items'] : decoded;
        if (rawList is! List) return const <MediaVaultVisualEntry>[];
        final list = <MediaVaultVisualEntry>[];
        for (final raw in rawList) {
          final entry = MediaVaultVisualEntry.fromJson(raw, baseUri: base);
          if (entry != null && entry.found) {
            if (entry.canonicalKey.isNotEmpty) {
              _storeCache(entry.canonicalKey, entry, _hitTtl);
            }
            _indexEntryAlbumIfAnimated(entry);
            list.add(entry);
          }
        }
        return list;
      }
      if (resp.statusCode == 404 || resp.statusCode == 501) {
        return const <MediaVaultVisualEntry>[];
      }
    }
    return const <MediaVaultVisualEntry>[];
  }

  final Set<String> _contributedKeys = <String>{};

  static bool _isAllowedCanvasSourceHost(String host) =>
      host == 'video-ssl.itunes.apple.com' || host == 'mvod.itunes.apple.com';

  static bool _isAllowedAnimatedSourceHost(String host) =>
      host == 'mvod.itunes.apple.com' ||
      host == 'video-ssl.itunes.apple.com' ||
      host == 'mzstatic.com' ||
      host.endsWith('.mzstatic.com');

  static bool _isAllowedCoverHost(String host) =>
      host == 'mzstatic.com' ||
      host.endsWith('.mzstatic.com') ||
      host == 'lh3.googleusercontent.com' ||
      host == 'yt3.googleusercontent.com' ||
      host == 'i.ytimg.com' ||
      host == 'resources.tidal.com' ||
      host == 'dzcdn.net' ||
      host.endsWith('.dzcdn.net');

  static String? _validatedHttpsUrl(
    String? raw,
    bool Function(String host) hostAllowed,
  ) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'https') return null;
    final host = uri.host.toLowerCase();
    if (host.isEmpty || !hostAllowed(host)) return null;
    return uri.toString();
  }

  static String? _extractValidYouTubeId(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    if (_youtubeVideoIdPattern.hasMatch(trimmed)) return trimmed;
    final uri = Uri.tryParse(trimmed);
    if (uri != null) {
      final v = uri.queryParameters['v']?.trim() ?? '';
      if (_youtubeVideoIdPattern.hasMatch(v)) return v;
      if (uri.host.toLowerCase().contains('youtu.be') &&
          uri.pathSegments.isNotEmpty) {
        final seg = uri.pathSegments.first.trim();
        if (_youtubeVideoIdPattern.hasMatch(seg)) return seg;
      }
    }
    return null;
  }

  void _rememberContributed(String dedupeKey) {
    if (_contributedKeys.length >= _maxContributedEntries) {
      _contributedKeys.remove(_contributedKeys.first);
    }
    _contributedKeys.add(dedupeKey);
  }

  /// Fire-and-forget collaborative contribution (`POST /v1/media/contribute`)
  /// sending ~300 bytes of verified official metadata so the server worker can
  /// persist Canvas / Apple Animated / Cover 1200 blobs once for all users.
  ///
  /// Strictly enforces the server anti-SSRF allowlist client-side, deduplicates
  /// per session in memory, never sends ephemeral `googlevideo.com` URLs, and
  /// swallows 400/429/network errors silently without disturbing playback.
  Future<String?> contributeVisual({
    required String title,
    required String artist,
    String album = '',
    required MediaVaultContributeKind kind,
    String? youtubeVideoId,
    Uri? sourceUrl,
    String? coverUrl,
  }) async {
    final baseUrls = _effectiveBaseUrls();
    if (baseUrls.isEmpty || isCircuitOpen) return null;

    final cleanTitle = title.trim();
    final cleanArtist = artist.trim();
    final cleanAlbum = album.trim();
    final canonicalKey = canonicalVisualTrackKey(cleanTitle, cleanArtist);
    if (canonicalKey.isEmpty) return null;
    final albumKey = canonicalVisualAlbumKey(cleanAlbum, cleanArtist);

    final dedupeSubject = (kind == MediaVaultContributeKind.animated ||
                kind == MediaVaultContributeKind.cover) &&
            albumKey.isNotEmpty
        ? albumKey
        : canonicalKey;
    final dedupeKey = '${kind.name}:$dedupeSubject';
    if (_contributedKeys.contains(dedupeKey)) return null;

    String? validYtId;
    String? validSourceUrl;
    String? validCoverUrl;

    switch (kind) {
      case MediaVaultContributeKind.canvas:
        validYtId = _extractValidYouTubeId(youtubeVideoId);
        // Never transmit ephemeral signed `googlevideo.com` URLs to the server.
        if (validYtId == null && sourceUrl != null) {
          final host = sourceUrl.host.toLowerCase();
          if (!host.contains('googlevideo.com')) {
            validSourceUrl = _validatedHttpsUrl(
              sourceUrl.toString(),
              _isAllowedCanvasSourceHost,
            );
          }
        }
        if (validYtId == null && validSourceUrl == null) return null;
      case MediaVaultContributeKind.animated:
        validSourceUrl = _validatedHttpsUrl(
          sourceUrl?.toString(),
          _isAllowedAnimatedSourceHost,
        );
        if (validSourceUrl == null) return null;
      case MediaVaultContributeKind.cover:
        validCoverUrl = _validatedHttpsUrl(coverUrl, _isAllowedCoverHost);
        if (validCoverUrl == null) return null;
    }

    final headers = <String, String>{
      ..._headers(),
      'Content-Type': 'application/json',
    };
    if (!headers.containsKey('Authorization')) return null;

    // Mark immediately before awaiting network so parallel triggers from
    // PlayerPanel + UnifiedVisualResolver never duplicate a contribution.
    _rememberContributed(dedupeKey);

    final payload = <String, dynamic>{
      'canonicalKey': canonicalKey,
      'albumKey': albumKey.isNotEmpty ? albumKey : canonicalKey,
      'title': cleanTitle,
      'artist': cleanArtist,
      'album': cleanAlbum,
      'kind': kind.name,
      if (validYtId != null) 'youtubeVideoId': validYtId,
      if (validSourceUrl != null) 'sourceUrl': validSourceUrl,
      if (validCoverUrl != null) 'coverUrl': validCoverUrl,
    };
    final body = jsonEncode(payload);

    for (final baseStr in baseUrls) {
      final base = Uri.tryParse(baseStr);
      if (base == null) continue;
      final uri = base.replace(path: '/v1/media/contribute');
      final resp = await _httpPost(uri, headers, body, requestTimeout);
      if (resp == null) continue;
      if (resp.statusCode == 200 || resp.statusCode == 202) {
        final decoded = _tryDecodeJson(resp.body);
        final status =
            decoded is Map ? (decoded['status'] ?? '').toString().trim() : '';
        return status.isNotEmpty
            ? status
            : (resp.statusCode == 200 ? 'exists' : 'accepted');
      }
      // Contract: 400 / 429 / 404 / 501 are ignored silently without tripping
      // the main resolve circuit and remain marked in `_contributedKeys`.
      if (resp.statusCode == 400 ||
          resp.statusCode == 401 ||
          resp.statusCode == 404 ||
          resp.statusCode == 429 ||
          resp.statusCode == 501) {
        return null;
      }
    }
    return null;
  }

  void _indexEntryAlbumIfAnimated(
    MediaVaultVisualEntry entry, {
    String fallbackAlbum = '',
    String fallbackArtist = '',
  }) {
    if (entry.animated == null) return;
    final album = entry.album.isNotEmpty ? entry.album : fallbackAlbum;
    final artist = entry.artist.isNotEmpty ? entry.artist : fallbackArtist;
    final albumKey = canonicalVisualAlbumKey(album, artist);
    if (albumKey.isNotEmpty) {
      _storeAlbumCache(albumKey, entry, _hitTtl);
    }
  }

  void _storeCache(
    String key,
    MediaVaultVisualEntry? entry,
    Duration ttl,
  ) {
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = (entry: entry, expiresAt: _clock().add(ttl));
  }

  void _storeAlbumCache(
    String albumKey,
    MediaVaultVisualEntry? entry,
    Duration ttl,
  ) {
    if (_albumCache.length >= _maxAlbumCacheEntries) {
      _albumCache.remove(_albumCache.keys.first);
    }
    _albumCache[albumKey] = (entry: entry, expiresAt: _clock().add(ttl));
  }

  void _recordSuccess() {
    _consecutiveFailures = 0;
    _circuitOpenUntil = null;
  }

  void _recordInfraFailure() {
    _consecutiveFailures++;
    if (_consecutiveFailures >= _failuresToTripCircuit) {
      _circuitOpenUntil = _clock().add(circuitCooldown);
    }
  }

  static Object? _tryDecodeJson(String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty ||
        (!trimmed.startsWith('{') && !trimmed.startsWith('['))) {
      return null;
    }
    try {
      return jsonDecode(trimmed);
    } catch (_) {
      return null;
    }
  }

  static Future<({int statusCode, String body})?> _defaultHttpGet(
    Uri uri,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    try {
      final req = await _client().getUrl(uri).timeout(timeout);
      headers.forEach(req.headers.set);
      final resp = await req.close().timeout(timeout);
      final body = await resp.transform(utf8.decoder).join().timeout(timeout);
      return (statusCode: resp.statusCode, body: body);
    } catch (_) {
      return null;
    }
  }

  static Future<({int statusCode, String body})?> _defaultHttpPost(
    Uri uri,
    Map<String, String> headers,
    String jsonBody,
    Duration timeout,
  ) async {
    try {
      final req = await _client().postUrl(uri).timeout(timeout);
      headers.forEach(req.headers.set);
      req.add(utf8.encode(jsonBody));
      final resp = await req.close().timeout(timeout);
      final body = await resp.transform(utf8.decoder).join().timeout(timeout);
      return (statusCode: resp.statusCode, body: body);
    } catch (_) {
      return null;
    }
  }
}
