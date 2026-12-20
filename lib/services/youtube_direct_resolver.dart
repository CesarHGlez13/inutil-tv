import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/models.dart';
import 'shared_http_pool.dart';

/// Resuelve un `videoId` de YouTube a streams directos reproducibles dentro de
/// `PlayerScreen` (libmpv/media_kit), evitando sacar al usuario a la app externa
/// de YouTube tanto para **Tráilers oficiales** como para **Inutix Lab · Series IA**.
///
/// Estrategia multi-perfil validada en vivo (HTTP 206 verificado):
/// 1. `IOS` (`clientId: 5`, `20.10.4`) -> `adaptiveFormats` directos sin cifrar:
///    video H.264 `1080p` (`itag 137`) / `720p` (`itag 136`) + audio AAC (`itag 140`)
///    acoplado vía cabecera interna [kExternalAudioHeader] para `libmpv --audio-files`.
/// 2. `VISIONOS` (`clientId: 101`) -> manifiesto `hlsManifestUrl` muxed.
/// 3. `ANDROID_VR` (`clientId: 28`) -> MP4 progresivo muxed (`formats[].url`).
/// Además extrae subtítulos en español (`captionTracks`, con traducción automática
/// `&tlang=es&fmt=vtt` si el video está en inglés).
class YoutubeDirectResolver {
  YoutubeDirectResolver._();
  static final YoutubeDirectResolver instance = YoutubeDirectResolver._();

  /// Header interno (eliminado antes de salir a red) que indica a `PlayerScreen`
  /// acoplar una pista de audio AAC externa en libmpv (`audio-files`).
  static const String kExternalAudioHeader = 'X-Inutix-Audio-Url';

  static final RegExp _videoIdRe = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static final RegExp _watchRe = RegExp(r'[?&]v=([A-Za-z0-9_-]{11})');
  static final RegExp _shortRe = RegExp(r'youtu\.be/([A-Za-z0-9_-]{11})');
  static final RegExp _embedRe =
      RegExp(r'youtube\.com/(?:embed|shorts)/([A-Za-z0-9_-]{11})');

  final Map<String, ({List<StreamSource> sources, DateTime expiresAt})> _cache =
      {};
  String? _visitorData;
  DateTime? _visitorDataExpiresAt;

  static final RegExp _visitorDataRe = RegExp(r'"VISITOR_DATA":"([^"]+)"');

  Future<String> _ensureVisitorData(http.Client httpClient) async {
    final cached = _visitorData;
    final exp = _visitorDataExpiresAt;
    if (cached != null &&
        cached.isNotEmpty &&
        exp != null &&
        DateTime.now().isBefore(exp)) {
      return cached;
    }
    try {
      final res = await httpClient.get(
        Uri.parse('https://music.youtube.com/'),
        headers: const {
          'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) '
              'AppleWebKit/605.1.15 (KHTML, like Gecko) '
              'Version/26.0 Safari/605.1.15',
        },
      ).timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final m = _visitorDataRe.firstMatch(res.body);
        final vd = m?.group(1)?.trim() ?? '';
        if (vd.isNotEmpty) {
          _visitorData = vd;
          _visitorDataExpiresAt =
              DateTime.now().add(const Duration(minutes: 30));
          return vd;
        }
      }
    } catch (_) {}
    return cached ?? '';
  }

  /// Extrae un `videoId` de 11 caracteres desde una URL, `yt:<id>` o ID plano.
  static String? extractVideoId(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('yt:')) {
      final id = s.substring(3).trim();
      return _videoIdRe.hasMatch(id) ? id : null;
    }
    if (_videoIdRe.hasMatch(s)) return s;
    for (final re in [_watchRe, _shortRe, _embedRe]) {
      final m = re.firstMatch(s);
      if (m != null) return m.group(1);
    }
    return null;
  }

  /// Resuelve fuentes reproducibles (1080p H.264 + AAC / HLS / MP4) para [videoIdOrUrl].
  Future<List<StreamSource>> resolveSources(
    String videoIdOrUrl, {
    String labelPrefix = 'HD',
    http.Client? client,
  }) async {
    final vid = extractVideoId(videoIdOrUrl);
    if (vid == null) return const [];

    final cached = _cache[vid];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return cached.sources;
    }

    final httpClient = client ?? SharedHttpPool.scrapers.client;
    final visitorData =
        client == null ? await _ensureVisitorData(httpClient) : '';
    const profiles = [
      // Perfil #1 (probado en producción en Inutix Music + deep-range 200/206):
      // VISIONOS 1.02 devuelve manifiesto HLS muxado completo (hasta 1080p60 +
      // audio AAC/doblado integrado) y adaptativos sin 403 en todo el video.
      (
        name: 'VISIONOS',
        cid: '101',
        ver: '1.02',
        host: 'music.youtube.com',
        ua: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15',
        extra: <String, Object>{
          'deviceMake': 'Apple',
          'deviceModel': 'RealityDevice17,1',
          'osName': 'visionOS',
          'osVersion': '26.5.23O471',
        },
      ),
      // Perfil #2: VISIONOS 0.1 en www.youtube.com (respaldo HLS + adaptativo)
      (
        name: 'VISIONOS',
        cid: '101',
        ver: '0.1',
        host: 'www.youtube.com',
        ua: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 14_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15',
        extra: <String, Object>{
          'deviceMake': 'Apple',
          'deviceModel': 'RealityDevice14,1',
          'osName': 'VISION_OS',
          'osVersion': '1.3',
          'platform': 'MOBILE',
        },
      ),
      // Perfil #3: IOS respaldo para videos donde VISIONOS no devuelva OK
      (
        name: 'IOS',
        cid: '5',
        ver: '20.10.4',
        host: 'www.youtube.com',
        ua: 'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
        extra: <String, Object>{
          'deviceMake': 'Apple',
          'deviceModel': 'iPhone16,2',
          'osName': 'iPhone',
          'osVersion': '18.3.2.22D82',
        },
      ),
    ];

    final sources = <StreamSource>[];
    final seenUrls = <String>{};
    List<SubtitleSource> subtitles = const [];

    for (final p in profiles) {
      try {
        final clientCtx = <String, Object>{
          'clientName': p.name,
          'clientVersion': p.ver,
          'userAgent': p.ua,
          'hl': 'es',
          'gl': 'MX',
          ...p.extra,
          if (visitorData.isNotEmpty) 'visitorData': visitorData,
        };
        final body = jsonEncode({
          'videoId': vid,
          'contentCheckOk': true,
          'racyCheckOk': true,
          'context': {
            'client': clientCtx,
          },
        });
        final reqHeaders = <String, String>{
          'Accept': '*/*',
          'Content-Type': 'application/json',
          'User-Agent': p.ua,
          'X-Goog-Api-Format-Version': '1',
          'X-YouTube-Client-Name': p.cid,
          'X-YouTube-Client-Version': p.ver,
          'Origin': 'https://${p.host}',
          'X-Origin': 'https://${p.host}',
          'Referer': 'https://${p.host}/',
          if (visitorData.isNotEmpty) 'X-Goog-Visitor-Id': visitorData,
        };
        final res = await httpClient
            .post(
              Uri.parse(
                  'https://${p.host}/youtubei/v1/player?prettyPrint=false'),
              headers: reqHeaders,
              body: body,
            )
            .timeout(const Duration(seconds: 6));
        if (res.statusCode != 200) continue;
        final decoded = jsonDecode(res.body);
        if (decoded is! Map<String, dynamic>) continue;
        final status =
            (decoded['playabilityStatus'] as Map?)?['status']?.toString();
        if (status != 'OK') continue;

        if (subtitles.isEmpty) {
          subtitles = _extractSpanishSubtitles(decoded);
        }

        final sd = decoded['streamingData'];
        if (sd is! Map) continue;

        // 1. Formatos adaptativos directos (H.264 60fps/30fps + VP9 fallback) + audio AAC:
        //    En VISIONOS responden 200/206 en todo el archivo y arrancan en <1.5s en libmpv
        //    sin descargar 15 sub-playlists HLS.
        final adaptive = sd['adaptiveFormats'];
        if (adaptive is List) {
          final audioUrl = _pickBestAacAudioUrl(adaptive);
          if (audioUrl != null && audioUrl.startsWith('http')) {
            final addedTiers = <String>{};
            for (final wanted in const [
              (itag: 299, tier: '1080p', label: '1080p60'),
              (itag: 137, tier: '1080p', label: '1080p'),
              (itag: 298, tier: '720p', label: '720p60'),
              (itag: 136, tier: '720p', label: '720p'),
              (itag: 135, tier: '480p', label: '480p'),
            ]) {
              if (addedTiers.contains(wanted.tier)) continue;
              final vUrl = _findFormatUrlByItag(adaptive, wanted.itag);
              if (vUrl != null && seenUrls.add(vUrl)) {
                addedTiers.add(wanted.tier);
                sources.add(
                  StreamSource(
                    url: vUrl,
                    quality: '$labelPrefix · ${wanted.label}',
                    server: 'inutix_yt',
                    headers: {
                      'User-Agent': p.ua,
                      kExternalAudioHeader: audioUrl,
                    },
                    subtitles: subtitles,
                  ),
                );
              }
            }
          }
        }

        // 2. Manifiesto HLS completo como respaldo multi-bitrate (audio+video muxados)
        final hlsUrl = (sd['hlsManifestUrl'] ?? '').toString().trim();
        if (hlsUrl.startsWith('http') && seenUrls.add(hlsUrl)) {
          sources.add(
            StreamSource(
              url: hlsUrl,
              quality: '$labelPrefix · 1080p HLS',
              server: 'inutix_yt',
              headers: {'User-Agent': p.ua},
              subtitles: subtitles,
            ),
          );
        }

        // 3. Formatos muxed progresivos (respaldo universal)
        final formats = sd['formats'];
        if (formats is List) {
          final muxed = <Map>[
            for (final f in formats)
              if (f is Map && (f['url'] ?? '').toString().startsWith('http')) f,
          ]..sort((a, b) {
              final ha = (a['height'] as num?)?.toInt() ?? 0;
              final hb = (b['height'] as num?)?.toInt() ?? 0;
              return hb.compareTo(ha);
            });
          for (final f in muxed.take(2)) {
            final u = f['url'].toString();
            if (!seenUrls.add(u)) continue;
            final h = (f['height'] as num?)?.toInt() ?? 720;
            final qLabel = h >= 1080 ? '1080p' : (h >= 720 ? '720p' : 'HD');
            sources.add(
              StreamSource(
                url: u,
                quality: '$labelPrefix · $qLabel',
                server: 'inutix_yt',
                headers: {'User-Agent': p.ua},
                subtitles: subtitles,
              ),
            );
          }
        }

        if (sources.isNotEmpty) break;
      } catch (e) {
        debugPrint('[YoutubeDirectResolver] ${p.name} error ($vid): $e');
      }
    }

    if (sources.isNotEmpty) {
      _cache[vid] = (
        sources: List.unmodifiable(sources),
        expiresAt: DateTime.now().add(const Duration(minutes: 45)),
      );
      if (_cache.length > 80) {
        _cache.remove(_cache.keys.first);
      }
    }
    return sources;
  }

  static String? _findFormatUrlByItag(List<dynamic> formats, int itag) {
    for (final f in formats) {
      if (f is Map && (f['itag'] as num?)?.toInt() == itag) {
        final u = (f['url'] ?? '').toString().trim();
        if (u.startsWith('http')) return u;
      }
    }
    return null;
  }

  static String? _pickBestAacAudioUrl(List<dynamic> formats) {
    // Prioridad: itag 140 (128kbps AAC) en español > itag 140 default > itag 139.
    String? best140Es;
    String? best140Default;
    String? best139Es;
    String? best139Default;
    for (final f in formats) {
      if (f is! Map) continue;
      final itag = (f['itag'] as num?)?.toInt();
      if (itag != 140 && itag != 139) continue;
      final u = (f['url'] ?? '').toString().trim();
      if (!u.startsWith('http')) continue;
      final track = f['audioTrack'];
      final isEs = track is Map &&
          (track['id'] ?? '').toString().toLowerCase().startsWith('es');
      final isDefault = track is Map && track['audioIsDefault'] == true;
      if (itag == 140) {
        if (isEs) best140Es ??= u;
        if (isDefault || best140Default == null) best140Default = u;
      } else {
        if (isEs) best139Es ??= u;
        if (isDefault || best139Default == null) best139Default = u;
      }
    }
    return best140Es ?? best140Default ?? best139Es ?? best139Default;
  }

  static List<SubtitleSource> _extractSpanishSubtitles(
    Map<String, dynamic> decoded,
  ) {
    final out = <SubtitleSource>[];
    try {
      final captions = decoded['captions'];
      if (captions is! Map) return const [];
      final renderer = captions['playerCaptionsTracklistRenderer'];
      if (renderer is! Map) return const [];
      final tracks = renderer['captionTracks'];
      if (tracks is! List) return const [];

      Map? esDirect;
      Map? enTrack;
      for (final t in tracks) {
        if (t is! Map) continue;
        final code = (t['languageCode'] ?? '').toString().toLowerCase();
        final baseUrl = (t['baseUrl'] ?? '').toString();
        if (!baseUrl.startsWith('http')) continue;
        if (code.startsWith('es')) {
          esDirect ??= t;
        } else if (code.startsWith('en')) {
          enTrack ??= t;
        }
      }

      if (esDirect != null) {
        final raw = esDirect['baseUrl'].toString();
        final vttUrl = raw.contains('fmt=') ? raw : '$raw&fmt=vtt';
        out.add(SubtitleSource(url: vttUrl, label: 'Español', language: 'es'));
      } else if (enTrack != null) {
        final raw = enTrack['baseUrl'].toString();
        final sep = raw.contains('?') ? '&' : '?';
        out.add(
          SubtitleSource(
            url: '$raw${sep}tlang=es&fmt=vtt',
            label: 'Español (Auto)',
            language: 'es',
          ),
        );
      }
    } catch (_) {}
    return out;
  }

  void clearCache() => _cache.clear();
}
