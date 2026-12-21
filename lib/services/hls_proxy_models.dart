part of 'hls_stream_proxy.dart';

/// Espejo HLS alternativo del mismo episodio e idioma utilizado para
/// auto-reparar segmentos faltantes (`404`) o huecos (`PNG 70 B`).
class HlsMirrorSource {
  final String url;
  final Map<String, String> headers;

  const HlsMirrorSource({
    required this.url,
    this.headers = const {},
  });
}

class _MirrorPlaylistInfo {
  final List<String> urls;
  final List<({List<String> urls, int width, int height})> variants;
  final double totalDurationSec;

  const _MirrorPlaylistInfo({
    required this.urls,
    required this.variants,
    required this.totalDurationSec,
  });
}

class ProxyRegistration {
  final String sessionId;
  final String localUrl;
  final bool isMp4;

  const ProxyRegistration({
    required this.sessionId,
    required this.localUrl,
    required this.isMp4,
  });
}

class VaultProxyRegistration {
  final String sessionId;
  final String localUrl;
  final bool isMp4;
  final List<String> subtitleUrls;

  const VaultProxyRegistration({
    required this.sessionId,
    required this.localUrl,
    required this.isMp4,
    this.subtitleUrls = const [],
  });
}

class _VaultPlaybackSession {
  final String id;
  final Directory vaultDir;
  final Uint8List key32;
  final Uint8List nonce16;
  final bool isMp4;
  final Map<int, Uint8List> decryptedSegments = {};
  final Map<int, Future<Uint8List?>> inFlight = {};

  _VaultPlaybackSession({
    required this.id,
    required this.vaultDir,
    required this.key32,
    required this.nonce16,
    required this.isMp4,
  });

  void pruneOldSegments(int currentIdx) {
    decryptedSegments.removeWhere((k, _) => k <= currentIdx - 1);
  }

  void clearCache() {
    decryptedSegments.clear();
    inFlight.clear();
  }
}

class PreloadStats {
  final int segmentsCached;
  final int bytesCached;

  const PreloadStats({
    required this.segmentsCached,
    required this.bytesCached,
  });

  bool get hasData => bytesCached > 0 && segmentsCached > 0;
  double get megabytes => bytesCached / (1024 * 1024);
}

class _RewrittenPlaylist {
  final String rewrittenBody;
  final List<int> variantIndices;
  final int? preferredVariantIndex;
  final List<int> segmentIndices;

  const _RewrittenPlaylist({
    required this.rewrittenBody,
    required this.variantIndices,
    required this.preferredVariantIndex,
    required this.segmentIndices,
  });
}

class _ProxySession {
  final String id;
  final bool isMp4;
  final String upstreamMasterUrl;
  final Map<String, String> headers;
  final String tag;
  final List<HlsMirrorSource> fallbackMirrors;
  final bool avoidCrossResolutionSplice;
  DateTime lastAccessedAt = DateTime.now();

  String? rewrittenMaster;
  _RewrittenPlaylist? rewrittenMasterResult;
  Future<_RewrittenPlaylist?>? inFlightMaster;
  final Map<int, String> subPlaylists = {};
  final Map<String, int> _subPlaylistToIdx = {};
  final Map<int, ({int width, int height})> variantResolutions = {};
  final Map<int, int> pinnedVariantOverrides = {};
  final Map<int, String> rewrittenSubPlaylists = {};
  final Map<int, _RewrittenPlaylist> rewrittenSubPlaylistResults = {};
  final Map<int, Future<_RewrittenPlaylist?>> inFlightSubPlaylists = {};
  final Map<int, List<String>> siblingVariantUrls = {};
  final Map<int, Future<List<String>?>> siblingVariantLoaders = {};
  final Map<int, _MirrorPlaylistInfo> mirrorPlaylists = {};
  final Map<int, Future<_MirrorPlaylistInfo?>> mirrorLoaders = {};

  final Map<int, String> segments = {};
  final Map<String, int> _segmentToIdx = {};
  final Map<
      int,
      ({
        int? variantIdx,
        int posInPl,
        int playlistLen,
        double playlistDurationSec
      })> segmentOrigins = {};
  final Map<int, Uint8List> cachedSegments = {};
  final Set<int> deadSegments = {};
  final Map<int, Future<Uint8List?>> inFlightSegments = {};
  List<int> activeMediaSegmentIndices = [];

  final Map<int, String> keys = {};
  final Map<String, int> _keyToIdx = {};
  final Map<int, Uint8List> cachedKeys = {};

  Uint8List? mp4PrefixBytes;
  int? mp4TotalLength;
  String mp4ContentType = 'video/mp4';

  int _cachedBytes = 0;

  _ProxySession({
    required this.id,
    required this.isMp4,
    required this.upstreamMasterUrl,
    required this.headers,
    required this.tag,
    this.fallbackMirrors = const [],
    this.avoidCrossResolutionSplice = false,
  });

  bool released = false;

  int get totalCachedBytes => _cachedBytes + (mp4PrefixBytes?.length ?? 0);

  int registerSubPlaylist(String url) => _subPlaylistToIdx.putIfAbsent(url, () {
        final idx = subPlaylists.length;
        subPlaylists[idx] = url;
        return idx;
      });

  int registerSegment(String url) => _segmentToIdx.putIfAbsent(url, () {
        final idx = segments.length;
        segments[idx] = url;
        return idx;
      });

  int registerKey(String url) => _keyToIdx.putIfAbsent(url, () {
        final idx = keys.length;
        keys[idx] = url;
        return idx;
      });

  void putCachedSegment(int idx, Uint8List data) {
    if (released) return;
    final prev = cachedSegments[idx];
    if (prev != null) _cachedBytes -= prev.length;
    cachedSegments[idx] = data;
    _cachedBytes += data.length;
  }

  void removeCachedSegment(int idx) {
    if (released) return;
    final prev = cachedSegments.remove(idx);
    if (prev != null) _cachedBytes -= prev.length;
  }

  void release() {
    released = true;
    clearCache();
  }

  void clearCache() {
    cachedSegments.clear();
    cachedKeys.clear();
    mp4PrefixBytes = null;
    _cachedBytes = 0;
  }
}
