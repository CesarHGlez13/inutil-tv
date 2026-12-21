import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'error_telemetry_service.dart';
import 'network_config_service.dart';
import 'signed_stream_url_service.dart';
import 'stream_validator.dart';
import 'tv_mode_service.dart';
import 'vault_crypto.dart';

/// Proxy HTTP local (`127.0.0.1:<puerto_efímero>`) de InútilTV v3.1.
///
/// Resuelve simultáneamente DOS problemas críticos de streaming Android (`libmpv`):
/// 1. **Segmentos HLS disfrazados (VidHide / StreamWish / TikTok CDN):**
///    Estos servidores entregan segmentos con extensión `.image`/`.png`/`.jpg`
///    y un prefijo PNG falso de ~70 bytes antes de la trama MPEG-TS `0x47`.
///    `ffmpeg`/`libmpv` rechaza `.image` con `not in allowed_segment_extensions`.
///    Este proxy reescribe todo playlist a URLs locales `/seg/<idx>.ts`, inyecta
///    `Referer`/`Origin`/`User-Agent` y recorta el prefijo falso al vuelo para
///    emitir `video/mp2t` 100 % limpio.
/// 2. **Precarga instantánea del siguiente episodio (Series y Anime):**
///    Permite pre-descargar en segundo plano los primeros 2–3 minutos (~16 MB)
///    de segmentos HLS o primeros 10 MB de MP4 en memoria RAM acotada, sirviendo
///    esos bloques en <5 ms desde `127.0.0.1` al cambiar de episodio y haciendo
///    proxy transparente del resto del archivo.
class HlsStreamProxy {
  HlsStreamProxy._() {
    NetworkConfigService.instance.registerHttpClientResetter(
      'hls_stream_proxy',
      resetHttpClient,
    );
  }
  static final HlsStreamProxy instance = HlsStreamProxy._();

  static const int _maxTotalCacheBytes = 42 * 1024 * 1024; // 42 MB máx. global
  static const int _maxSessions = 6;
  static Duration get _connectTimeout => const Duration(seconds: 5);
  static Duration get _upstreamTimeout =>
      NetworkConfigService.instance.isCellular
          ? const Duration(seconds: 7)
          : const Duration(seconds: 12);

  HttpServer? _server;
  HttpClient? _sharedHttpClient;
  int _port = 0;
  int _nextSessionSeq = 0;
  double _ewmaBytesPerSec = 0;
  final Map<String, _ProxySession> _sessions = {};
  final Map<String, _VaultPlaybackSession> _vaultSessions = {};
  Future<void>? _starting;

  /// Estima cuántos segmentos adelantar según el ancho de banda real medido.
  /// En redes lentas (< 200 KB/s ≈ 1.6 Mbps) limita el lookahead a +1 segmento
  /// para que el segmento actual reciba todo el ancho de banda sin saturarse.
  @visibleForTesting
  static int adaptiveLookaheadForThroughput(double bytesPerSec) {
    if (bytesPerSec <= 0) return 3; // aún sin medir: balanceado
    if (bytesPerSec < 200 * 1024) return 1; // red lenta (3G / 4G débil)
    if (bytesPerSec < 600 * 1024) return 2; // red media
    return 4; // Wi-Fi / fibra rápida
  }

  void _recordThroughput(int bytes, int elapsedMs) {
    if (bytes < 4096 || elapsedMs <= 0) return;
    final sample = (bytes * 1000.0) / elapsedMs;
    _ewmaBytesPerSec = _ewmaBytesPerSec <= 0
        ? sample
        : (_ewmaBytesPerSec * 0.65 + sample * 0.35);
  }

  HttpClient get _httpClient {
    final existing = _sharedHttpClient;
    if (existing != null) return existing;
    final isCellular = NetworkConfigService.instance.isCellular;
    final c = HttpClient()
      ..connectionTimeout = _connectTimeout
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = isCellular ? 2 : 6
      ..badCertificateCallback = (_, __, ___) => true;
    // Video: atraviesa el proxy corporativo / DNS seguro cuando están activos.
    NetworkConfigService.instance.apply(
      c,
      tolerateBadCertificates: true,
      connectTimeout: _connectTimeout,
    );
    _sharedHttpClient = c;
    return c;
  }

  /// Un cambio de red (Wi-Fi ↔ Datos), proxy o DNS seguro invalida el pool
  /// keep-alive antiguo para no arrastrar sockets zombis.
  void resetHttpClient() => _resetUpstreamClient();

  void _resetUpstreamClient() {
    final c = _sharedHttpClient;
    if (c == null) return;
    _sharedHttpClient = null;
    c.close(force: true);
  }

  int get port => _port;
  bool get isRunning => _server != null && _port > 0;

  Future<void> ensureStarted() async {
    if (_server != null && _port > 0) return;
    if (_starting != null) return _starting;
    // Reacciona a cambios de proxy / DNS seguro definidos en Ajustes.
    NetworkConfigService.instance.removeListener(_resetUpstreamClient);
    NetworkConfigService.instance.addListener(_resetUpstreamClient);
    _starting = _startInternal();
    try {
      await _starting;
    } finally {
      _starting = null;
    }
  }

  Future<void> _startInternal() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _port = server.port;
    server.listen(
      _handleRequest,
      onError: (Object e) => debugPrint('[HlsStreamProxy] Server error: $e'),
    );
  }

  /// Registra un flujo HLS remoto y devuelve su URL local `http://127.0.0.1:...`
  /// lista para `media_kit` (con extensión `.ts` garantizada y recorte de header
  /// PNG falso).
  ///
  /// Si [eagerWarmup] es `true`, comienza en segundo plano a descargar el
  /// master playlist, la variante preferida y los primeros 2 segmentos antes
  /// incluso de que `libmpv` abra el socket local.
  Future<ProxyRegistration> registerHlsSession({
    required String upstreamUrl,
    Map<String, String> headers = const {},
    String? tag,
    bool eagerWarmup = false,
    List<HlsMirrorSource> fallbackMirrors = const [],
    bool? avoidCrossResolutionSplice,
  }) async {
    await ensureStarted();
    _evictOldSessionsIfNeeded();

    final id = 's${++_nextSessionSeq}_${DateTime.now().millisecondsSinceEpoch}';
    final session = _ProxySession(
      id: id,
      isMp4: false,
      upstreamMasterUrl: upstreamUrl,
      headers: Map<String, String>.from(headers),
      tag: tag ?? '',
      fallbackMirrors: List<HlsMirrorSource>.unmodifiable(fallbackMirrors),
      avoidCrossResolutionSplice:
          avoidCrossResolutionSplice ?? TvModeService.instance.isTv,
    );
    _sessions[id] = session;

    if (eagerWarmup) {
      unawaited(_warmHlsStartup(session));
    }

    final rawLocalUrl = 'http://127.0.0.1:$_port/s/$id/master.m3u8';
    final signedLocalUrl = SignedStreamUrlService.instance.signUrl(
      rawLocalUrl,
      ttl: const Duration(hours: 4),
      scope: id,
    );
    return ProxyRegistration(
      sessionId: id,
      localUrl: signedLocalUrl,
      isMp4: false,
    );
  }

  /// Calienta silenciosamente el playlist maestro, su variante preferida y los
  /// primeros 2 segmentos en paralelo para recortar el arranque en frío.
  Future<void> _warmHlsStartup(_ProxySession session) async {
    try {
      final master = await _ensureMasterPlaylist(session);
      if (master == null || !_sessions.containsKey(session.id)) return;
      if (master.variantIndices.isNotEmpty) {
        final bestVarIdx =
            master.preferredVariantIndex ?? master.variantIndices.first;
        final sub = await _ensureSubPlaylist(session, bestVarIdx);
        if (sub != null &&
            sub.segmentIndices.isNotEmpty &&
            _sessions.containsKey(session.id)) {
          _triggerLookahead(session, sub.segmentIndices.first - 1, maxAhead: 2);
        }
      } else if (master.segmentIndices.isNotEmpty) {
        _triggerLookahead(session, master.segmentIndices.first - 1,
            maxAhead: 2);
      }
    } catch (_) {}
  }

  /// Registra un MP4 directo para precarga de sus primeros bytes y proxy de
  /// rangos `206 Partial Content`.
  ///
  /// [extension] conserva la terminación real del archivo upstream (`.mkv`,
  /// `.webm`...) para que `libmpv` elija el demuxer correcto al ver la URL
  /// local; por defecto `mp4`.
  Future<ProxyRegistration> registerMp4Session({
    required String upstreamUrl,
    Map<String, String> headers = const {},
    String? tag,
    String extension = 'mp4',
  }) async {
    await ensureStarted();
    _evictOldSessionsIfNeeded();

    final id = 'm${++_nextSessionSeq}_${DateTime.now().millisecondsSinceEpoch}';
    final session = _ProxySession(
      id: id,
      isMp4: true,
      upstreamMasterUrl: upstreamUrl,
      headers: Map<String, String>.from(headers),
      tag: tag ?? '',
    );
    _sessions[id] = session;

    final safeExt =
        RegExp(r'^[a-z0-9]{1,5}$').hasMatch(extension) ? extension : 'mp4';
    final rawLocalUrl = 'http://127.0.0.1:$_port/m/$id/video.$safeExt';
    final signedLocalUrl = SignedStreamUrlService.instance.signUrl(
      rawLocalUrl,
      ttl: const Duration(hours: 4),
      scope: id,
    );
    return ProxyRegistration(
      sessionId: id,
      localUrl: signedLocalUrl,
      isMp4: true,
    );
  }

  /// Precarga en memoria los primeros ~2–3 minutos de un playlist HLS registrado
  /// (selecciona automáticamente la variante de mejor calidad si es master).
  /// Devuelve la cantidad de segmentos y bytes cacheados.
  Future<PreloadStats> preloadHlsSession(
    String sessionId, {
    int maxSegments = 22,
    int maxBytes = 16 * 1024 * 1024,
    bool Function()? isCancelled,
    void Function(int done, int target, int bytes)? onProgress,
  }) async {
    final session = _sessions[sessionId];
    if (session == null || session.isMp4) {
      return const PreloadStats(segmentsCached: 0, bytesCached: 0);
    }

    // 1. Resolver master -> media playlist y reescribir segmentos
    final masterResult = await _fetchAndRewritePlaylist(
      session,
      session.upstreamMasterUrl,
    );
    if (masterResult == null || (isCancelled?.call() ?? false)) {
      return const PreloadStats(segmentsCached: 0, bytesCached: 0);
    }
    session.rewrittenMaster = masterResult.rewrittenBody;

    // Si es un master con variantes, precargar la mejor variante (primera o mayor ancho de banda)
    if (masterResult.variantIndices.isNotEmpty) {
      final bestVarIdx = masterResult.preferredVariantIndex ??
          masterResult.variantIndices.first;
      final varUrl = session.subPlaylists[bestVarIdx];
      if (varUrl != null && !(isCancelled?.call() ?? false)) {
        final mediaRes = await _fetchAndRewritePlaylist(session, varUrl);
        if (mediaRes != null) {
          session.rewrittenSubPlaylists[bestVarIdx] = mediaRes.rewrittenBody;
          session.activeMediaSegmentIndices = mediaRes.segmentIndices;
        }
      }
    } else {
      session.activeMediaSegmentIndices = masterResult.segmentIndices;
    }

    final segIndices = session.activeMediaSegmentIndices;
    if (segIndices.isEmpty) {
      return const PreloadStats(segmentsCached: 0, bytesCached: 0);
    }

    // Precargar claves AES-128 si el playlist está cifrado
    for (final keyIdx in session.keys.keys.toList()) {
      if (isCancelled?.call() ?? false) break;
      await _fetchKeyBytes(session, keyIdx);
    }

    final targetCount =
        segIndices.length < maxSegments ? segIndices.length : maxSegments;
    var cachedCount = 0;
    var cachedBytes = 0;

    // Descarga en lotes paralelos de 3 segmentos para calentar 2-3 min rápido
    const batchSize = 3;
    for (var i = 0; i < targetCount; i += batchSize) {
      if (isCancelled?.call() ?? false) break;
      if (cachedBytes >= maxBytes) break;

      final end = (i + batchSize < targetCount) ? i + batchSize : targetCount;
      final batch = segIndices.sublist(i, end);

      final results = await Future.wait(
        batch.map((segIdx) async {
          if (isCancelled?.call() ?? false) return null;
          return _fetchSegmentBytes(session, segIdx, storeInCache: true);
        }),
      );

      for (final bytes in results) {
        if (bytes != null && bytes.isNotEmpty) {
          cachedCount++;
          cachedBytes += bytes.length;
        }
      }
      onProgress?.call(cachedCount, targetCount, cachedBytes);
      _enforceGlobalByteBudget(protectedSessionId: sessionId);
    }

    return PreloadStats(
      segmentsCached: cachedCount,
      bytesCached: cachedBytes,
    );
  }

  /// Precarga los primeros [maxBytes] (por defecto 10 MB) de un MP4 directo.
  Future<PreloadStats> preloadMp4Session(
    String sessionId, {
    int maxBytes = 10 * 1024 * 1024,
    bool Function()? isCancelled,
    void Function(int done, int target, int bytes)? onProgress,
  }) async {
    final session = _sessions[sessionId];
    if (session == null || !session.isMp4) {
      return const PreloadStats(segmentsCached: 0, bytesCached: 0);
    }

    try {
      final uri = Uri.parse(session.upstreamMasterUrl);
      final req = await _httpClient.getUrl(uri).timeout(_upstreamTimeout);
      _applyUpstreamHeaders(req, session.headers);
      req.headers.set('Range', 'bytes=0-${maxBytes - 1}');

      final res = await req.close().timeout(_upstreamTimeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return const PreloadStats(segmentsCached: 0, bytesCached: 0);
      }

      final contentRange = res.headers.value(HttpHeaders.contentRangeHeader);
      if (contentRange != null) {
        final m = RegExp(r'/(\d+)$').firstMatch(contentRange);
        if (m != null) {
          session.mp4TotalLength = int.tryParse(m.group(1)!);
        }
      }
      session.mp4TotalLength ??=
          res.contentLength > 0 ? res.contentLength : null;
      session.mp4ContentType = res.headers.contentType?.mimeType ?? 'video/mp4';

      final builder = BytesBuilder(copy: false);
      var lastReported = 0;
      var stoppedEarly = false;
      await for (final chunk in res) {
        if (isCancelled?.call() ?? false) {
          stoppedEarly = true;
          break;
        }
        final remaining = maxBytes - builder.length;
        if (remaining <= 0) {
          stoppedEarly = true;
          break;
        }
        if (chunk.length <= remaining) {
          builder.add(chunk);
        } else {
          builder.add(chunk.sublist(0, remaining));
          stoppedEarly = true;
          break;
        }
        if (builder.length - lastReported >= 512 * 1024) {
          lastReported = builder.length;
          onProgress?.call(
            (builder.length / (1024 * 1024)).round(),
            (maxBytes / (1024 * 1024)).round(),
            builder.length,
          );
        }
      }
      if (stoppedEarly) {
        unawaited(res.drain<void>().catchError((_) {}));
      }

      if (isCancelled?.call() ?? false) {
        return const PreloadStats(segmentsCached: 0, bytesCached: 0);
      }

      final data = builder.takeBytes();
      if (data.isEmpty || !StreamValidator.isPlayableMediaBytes(data)) {
        return const PreloadStats(segmentsCached: 0, bytesCached: 0);
      }

      session.mp4PrefixBytes = data;
      _enforceGlobalByteBudget(protectedSessionId: sessionId);
      onProgress?.call(1, 1, data.length);
      return PreloadStats(segmentsCached: 1, bytesCached: data.length);
    } catch (e) {
      debugPrint('[HlsStreamProxy] MP4 preload err: $e');
      return const PreloadStats(segmentsCached: 0, bytesCached: 0);
    }
  }

  /// Registra una sesión de reproducción OFFLINE cifrada (Bóveda AES-256-CTR)
  /// para HLS o MP4. Descifra al vuelo en RAM sin escribir jamás un solo byte
  /// descifrado en disco.
  Future<VaultProxyRegistration> registerVaultSession({
    required Directory vaultDir,
    required Uint8List key32,
    required Uint8List nonce16,
    required bool isMp4,
    int subtitleCount = 0,
  }) async {
    await ensureStarted();
    while (_vaultSessions.length >= 4) {
      final oldestKey = _vaultSessions.keys.first;
      _vaultSessions.remove(oldestKey)?.clearCache();
    }
    final id = 'v${++_nextSessionSeq}_${DateTime.now().millisecondsSinceEpoch}';
    _vaultSessions[id] = _VaultPlaybackSession(
      id: id,
      vaultDir: vaultDir,
      key32: key32,
      nonce16: nonce16,
      isMp4: isMp4,
    );

    final subUrls = [
      for (var i = 0; i < subtitleCount; i++)
        'http://127.0.0.1:$_port/v/$id/sub/$i.vtt',
    ];
    return VaultProxyRegistration(
      sessionId: id,
      localUrl: isMp4
          ? 'http://127.0.0.1:$_port/v/$id/video.mp4'
          : 'http://127.0.0.1:$_port/v/$id/master.m3u8',
      isMp4: isMp4,
      subtitleUrls: subUrls,
    );
  }

  /// Libera una sesión específica y su caché en RAM.
  void releaseSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return;
    _sessions.remove(sessionId)?.release();
    _vaultSessions.remove(sessionId)?.clearCache();
  }

  /// Libera todas las sesiones excepto [keepSessionId].
  void releaseAllExcept(String? keepSessionId) {
    final toRemove = _sessions.keys
        .where((id) => id != keepSessionId)
        .toList(growable: false);
    for (final id in toRemove) {
      _sessions.remove(id)?.release();
    }
    final vaultToRemove = _vaultSessions.keys
        .where((id) => id != keepSessionId)
        .toList(growable: false);
    for (final id in vaultToRemove) {
      _vaultSessions.remove(id)?.clearCache();
    }
  }

  /// Detiene el servidor local (solo en shutdown/pruebas).
  Future<void> close() async {
    for (final s in _sessions.values) {
      s.release();
    }
    for (final v in _vaultSessions.values) {
      v.clearCache();
    }
    _sessions.clear();
    _vaultSessions.clear();
    _sharedHttpClient?.close(force: true);
    _sharedHttpClient = null;
    final srv = _server;
    _server = null;
    _port = 0;
    await srv?.close(force: true);
  }

  /// Recorta cualquier cabecera disfrazada (PNG, JPEG, GIF, WebP, texto basura)
  /// antepuesta a un segmento MPEG-TS real (`0x47 ... 188B ... 0x47`).
  /// Si ya inicia en `0x47` o es fMP4/ID3/AES-128 válido, se devuelve intacto.
  static Uint8List stripDisguisedHeader(Uint8List bytes) {
    return validateAndStripSegment(bytes) ?? bytes;
  }

  /// Valida y limpia un segmento HLS descargado antes de entregarlo a `libmpv`.
  ///
  /// Devuelve `null` si el CDN entregó basura que provocaría un salto de
  /// 10–20 segundos en la reproducción:
  /// - Segmento disfrazado de imagen (PNG/JPEG/GIF/BMP/WebP) **hueco** (sin
  ///   ningún paquete MPEG-TS `0x47`, p. ej. el PNG vacío de 70 bytes que
  ///   devuelve TikTok CDN / `embedwish` / `smoothpre` cuando recorta un chunk).
  /// - Respuestas diminutas (< 188 bytes) o páginas de error HTML/JSON/XML.
  static Uint8List? validateAndStripSegment(Uint8List bytes) {
    // Un solo paquete MPEG-TS mide 188 bytes; cualquier payload menor que eso
    // (como los 70 B de cabecera PNG hueca o 36 B de JSON 404) nunca es video.
    if (bytes.length < 188) return null;

    // Ya inicia en sync byte MPEG-TS
    if (bytes[0] == 0x47) return bytes;

    // fMP4 (ftyp / moof / styp) o ID3 al inicio -> válido sin recortar
    if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) return bytes;
    if (bytes.length >= 8) {
      final box = String.fromCharCodes(bytes.sublist(4, 8));
      if (box == 'ftyp' || box == 'moof' || box == 'styp' || box == 'free') {
        return bytes;
      }
    }

    // Cabecera de imagen disfrazada (PNG, JPEG, GIF, BMP, WebP):
    // DEBE contener un flujo MPEG-TS real detrás; si no lo tiene, es un chunk
    // hueco/recortado por el CDN y jamás debe servirse como HTTP 200.
    final isDisguisedImage = (bytes[0] == 0x89 &&
            bytes[1] == 0x50 &&
            bytes[2] == 0x4E &&
            bytes[3] == 0x47) ||
        (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) ||
        (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) ||
        (bytes[0] == 0x42 && bytes[1] == 0x4D) ||
        (bytes[0] == 0x52 &&
            bytes[1] == 0x49 &&
            bytes[2] == 0x46 &&
            bytes[3] == 0x46);

    if (isDisguisedImage) {
      final tsOff = StreamValidator.findMpegTsSyncOffset(bytes);
      if (tsOff > 0 && bytes.length - tsOff >= 188) {
        return Uint8List.sublistView(bytes, tsOff);
      }
      return null;
    }

    // Rechazar páginas de error HTML/JSON/XML devueltas con HTTP 200
    if (bytes[0] == 0x3C || bytes[0] == 0x7B) {
      final head = utf8
          .decode(bytes.sublist(0, bytes.length < 64 ? bytes.length : 64),
              allowMalformed: true)
          .trimLeft()
          .toLowerCase();
      if (head.startsWith('<!doctype') ||
          head.startsWith('<html') ||
          head.startsWith('<?xml') ||
          head.startsWith('{"error') ||
          head.startsWith('{"code') ||
          head.startsWith('{"message')) {
        return null;
      }
    }

    return bytes;
  }

  // ── Enrutamiento HTTP local ────────────────────────────────────────────────

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      final segs = req.uri.pathSegments;
      if (segs.length < 3) {
        req.response
          ..statusCode = HttpStatus.notFound
          ..close();
        return;
      }

      final kind =
          segs[0]; // 's' (HLS), 'm' (MP4) o 'v' (Bóveda Offline cifrada)
      final sessionId = segs[1];

      if (kind == 'v') {
        final vs = _vaultSessions[sessionId];
        if (vs == null) {
          req.response
            ..statusCode = HttpStatus.notFound
            ..close();
          return;
        }
        await _handleVaultRequest(req, vs, segs);
        return;
      }

      final session = _sessions[sessionId];
      if (session == null) {
        req.response
          ..statusCode = HttpStatus.notFound
          ..close();
        return;
      }
      session.lastAccessedAt = DateTime.now();

      if (kind == 'm' && session.isMp4) {
        if (!SignedStreamUrlService.instance.verifyUri(
          req.uri,
          scope: sessionId,
        )) {
          req.response
            ..statusCode = HttpStatus.forbidden
            ..close();
          return;
        }
        await _serveMp4(req, session);
        return;
      }

      if (kind == 's' && !session.isMp4) {
        final action = segs[2];
        if (action == 'master.m3u8') {
          if (!SignedStreamUrlService.instance.verifyUri(
            req.uri,
            scope: sessionId,
          )) {
            req.response
              ..statusCode = HttpStatus.forbidden
              ..close();
            return;
          }
          await _serveMasterPlaylist(req, session);
          return;
        }
        if (action == 'pl' && segs.length >= 4) {
          final idx = int.tryParse(segs[3].replaceAll('.m3u8', ''));
          if (idx != null) {
            await _serveSubPlaylist(req, session, idx);
            return;
          }
        }
        if (action == 'seg' && segs.length >= 4) {
          final idx = int.tryParse(segs[3].replaceAll('.ts', ''));
          if (idx != null) {
            await _serveSegment(req, session, idx);
            return;
          }
        }
        if (action == 'key' && segs.length >= 4) {
          final idx = int.tryParse(segs[3].replaceAll('.bin', ''));
          if (idx != null) {
            await _serveKey(req, session, idx);
            return;
          }
        }
      }

      req.response
        ..statusCode = HttpStatus.notFound
        ..close();
    } catch (e) {
      debugPrint('[HlsStreamProxy] Request err: $e');
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<_RewrittenPlaylist?> _ensureMasterPlaylist(_ProxySession session) {
    final cached = session.rewrittenMasterResult;
    if (cached != null) return Future.value(cached);
    final running = session.inFlightMaster;
    if (running != null) return running;

    final future = () async {
      try {
        final fetched = await _fetchAndRewritePlaylist(
          session,
          session.upstreamMasterUrl,
        );
        if (fetched != null) {
          session.rewrittenMaster = fetched.rewrittenBody;
          session.rewrittenMasterResult = fetched;
          if (fetched.segmentIndices.isNotEmpty) {
            session.activeMediaSegmentIndices = fetched.segmentIndices;
          }
        }
        return fetched;
      } finally {
        session.inFlightMaster = null;
      }
    }();
    session.inFlightMaster = future;
    return future;
  }

  Future<_RewrittenPlaylist?> _ensureSubPlaylist(
    _ProxySession session,
    int idx,
  ) {
    final cached = session.rewrittenSubPlaylistResults[idx];
    if (cached != null) return Future.value(cached);
    final running = session.inFlightSubPlaylists[idx];
    if (running != null) return running;
    final upstream = session.subPlaylists[idx];
    if (upstream == null) return Future.value(null);

    final future = () async {
      try {
        final fetched = await _fetchAndRewritePlaylist(
          session,
          upstream,
          variantIdx: idx,
        );
        if (fetched != null) {
          session.rewrittenSubPlaylists[idx] = fetched.rewrittenBody;
          session.rewrittenSubPlaylistResults[idx] = fetched;
          if (fetched.segmentIndices.isNotEmpty) {
            session.activeMediaSegmentIndices = fetched.segmentIndices;
          }
        }
        return fetched;
      } finally {
        session.inFlightSubPlaylists.remove(idx);
      }
    }();
    session.inFlightSubPlaylists[idx] = future;
    return future;
  }

  Future<void> _serveMasterPlaylist(
    HttpRequest req,
    _ProxySession session,
  ) async {
    var body = session.rewrittenMaster;
    if (body == null) {
      final fetched = await _ensureMasterPlaylist(session);
      if (fetched == null) {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
        return;
      }
      body = fetched.rewrittenBody;
      if (fetched.variantIndices.isNotEmpty) {
        // Adelantar sub-playlist y primeros 2 segmentos mientras libmpv parsea el master
        final bestVarIdx =
            fetched.preferredVariantIndex ?? fetched.variantIndices.first;
        unawaited(_ensureSubPlaylist(session, bestVarIdx).then((sub) {
          if (sub != null &&
              sub.segmentIndices.isNotEmpty &&
              _sessions.containsKey(session.id)) {
            _triggerLookahead(session, sub.segmentIndices.first - 1,
                maxAhead: 2);
          }
        }));
      } else if (fetched.segmentIndices.isNotEmpty) {
        _triggerLookahead(session, fetched.segmentIndices.first - 1,
            maxAhead: 2);
      }
    }

    final bytes = utf8.encode(body);
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/vnd.apple.mpegurl',
    );
    req.response.headers.set(HttpHeaders.contentLengthHeader, bytes.length);
    req.response.add(bytes);
    await req.response.close();
  }

  Future<void> _serveSubPlaylist(
    HttpRequest req,
    _ProxySession session,
    int idx,
  ) async {
    var body = session.rewrittenSubPlaylists[idx];
    if (body == null) {
      final upstream = session.subPlaylists[idx];
      if (upstream == null) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final fetched = await _ensureSubPlaylist(session, idx);
      if (fetched == null) {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
        return;
      }
      body = fetched.rewrittenBody;
      if (fetched.segmentIndices.isNotEmpty) {
        // Comenzar a descargar los primeros 2 segmentos en paralelo mientras libmpv parsea
        _triggerLookahead(session, fetched.segmentIndices.first - 1,
            maxAhead: 2);
      }
    }

    final bytes = utf8.encode(body);
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/vnd.apple.mpegurl',
    );
    req.response.headers.set(HttpHeaders.contentLengthHeader, bytes.length);
    req.response.add(bytes);
    await req.response.close();
  }

  Future<void> _serveSegment(
    HttpRequest req,
    _ProxySession session,
    int idx,
  ) async {
    // Disparar lookahead INMEDIATAMENTE antes de esperar el segmento actual:
    // así N+1..N+ahead se descargan en paralelo con N (cero cascada secuencial).
    _triggerLookahead(session, idx);

    // 1. Respuesta instantánea desde memoria si ya fue precargado (<5ms!)
    var bytes = session.cachedSegments[idx];
    if (bytes == null) {
      bytes = await _fetchSegmentBytes(session, idx, storeInCache: false);
    } else {
      // Ventana deslizante compacta en Smart TV (2 GB RAM): libera segmentos ya
      // entregados ordenados por índice (no orden de inserción) para evitar
      // retener segmentos viejos o expulsar futuros tras un seek hacia atrás.
      final maxKeep = TvModeService.instance.isTv ? 6 : 24;
      final behindKeep = TvModeService.instance.isTv ? 2 : 4;
      if (session.cachedSegments.length > maxKeep) {
        final sortedKeys = session.cachedSegments.keys.toList()..sort();
        for (final oldest in sortedKeys) {
          if (session.cachedSegments.length <= maxKeep) break;
          if (oldest < idx - behindKeep) {
            session.removeCachedSegment(oldest);
          } else {
            break;
          }
        }
      }
    }

    if (bytes == null || bytes.isEmpty) {
      // Devolver 404 (y NO 502): con `reconnect=1` FFmpeg reintenta 5xx en
      // bucle infinito sobre un segmento hueco permanente, congelando el
      // demuxer; 404 hace que libmpv avance de inmediato sin bucle de reintentos.
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp2t');
    req.response.headers.set(HttpHeaders.contentLengthHeader, bytes.length);
    req.response.add(bytes);
    await req.response.close();
  }

  void _triggerLookahead(_ProxySession session, int currentIdx,
      {int? maxAhead}) {
    final isTv = TvModeService.instance.isTv;
    var ahead = maxAhead ?? adaptiveLookaheadForThroughput(_ewmaBytesPerSec);
    if (NetworkConfigService.instance.isCellular && ahead > 1) {
      ahead = 1;
    }
    if (isTv && ahead > 2) ahead = 2;
    final maxSessionBytes = isTv ? 14 * 1024 * 1024 : 28 * 1024 * 1024;
    for (var offset = 1; offset <= ahead; offset++) {
      final nextIdx = currentIdx + offset;
      if (!session.segments.containsKey(nextIdx)) continue;
      if (session.cachedSegments.containsKey(nextIdx)) continue;
      if (session.inFlightSegments.containsKey(nextIdx)) continue;
      if (session.totalCachedBytes > maxSessionBytes) break;
      unawaited(
        _fetchSegmentBytes(session, nextIdx, storeInCache: true).whenComplete(
          () => _enforceGlobalByteBudget(protectedSessionId: session.id),
        ),
      );
    }
  }

  Future<void> _serveKey(
    HttpRequest req,
    _ProxySession session,
    int idx,
  ) async {
    final bytes = await _fetchKeyBytes(session, idx);
    if (bytes == null) {
      req.response.statusCode = HttpStatus.badGateway;
      await req.response.close();
      return;
    }
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/octet-stream',
    );
    req.response.headers.set(HttpHeaders.contentLengthHeader, bytes.length);
    req.response.add(bytes);
    await req.response.close();
  }

  Future<void> _serveMp4(HttpRequest req, _ProxySession session) async {
    final prefix = session.mp4PrefixBytes;
    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);

    // Servir desde el prefijo precargado SIN truncar jamás a 3 MiB:
    // - Si el cliente pidió un rango acotado completamente dentro del prefijo
    //   (`requestedEnd < prefix.length`), responder al instante en 0 ms.
    // - Si el rango es abierto (`bytes=0-` o sin `Range`, o excede el prefijo),
    //   enviar primero el prefijo en RAM y continuar en la MISMA respuesta HTTP
    //   haciendo streaming desde `prefix.length` hacia arriba, evitando el EOF
    //   prematuro (`Stream ends prematurely at 3145728`) que corrompía MP4/seeks.
    if (prefix != null && prefix.isNotEmpty) {
      var start = 0;
      int? requestedEnd;
      var hasValidRange = false;
      if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
        final spec = rangeHeader.substring('bytes='.length).split(',').first;
        final parts = spec.split('-');
        final parsedStart = int.tryParse(parts[0].trim());
        if (parsedStart != null && parsedStart >= 0) {
          start = parsedStart;
          hasValidRange = true;
          if (parts.length > 1 && parts[1].trim().isNotEmpty) {
            requestedEnd = int.tryParse(parts[1].trim());
          }
        }
      }

      final totalLen = session.mp4TotalLength;
      if (start < prefix.length &&
          requestedEnd != null &&
          requestedEnd < prefix.length &&
          requestedEnd >= start) {
        final slice = Uint8List.sublistView(prefix, start, requestedEnd + 1);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers
            .set(HttpHeaders.contentTypeHeader, session.mp4ContentType);
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers
            .set(HttpHeaders.contentLengthHeader, slice.length);
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$requestedEnd/${totalLen ?? "*"}',
        );
        req.response.add(slice);
        await req.response.close();
        return;
      }

      if (start < prefix.length &&
          totalLen != null &&
          totalLen > prefix.length) {
        final targetEnd = (requestedEnd != null && requestedEnd < totalLen - 1)
            ? requestedEnd
            : (totalLen - 1);
        if (targetEnd >= prefix.length) {
          try {
            final upReq = await _httpClient
                .getUrl(Uri.parse(session.upstreamMasterUrl))
                .timeout(_upstreamTimeout);
            _applyUpstreamHeaders(upReq, session.headers);
            upReq.headers.set(
              HttpHeaders.rangeHeader,
              'bytes=${prefix.length}-$targetEnd',
            );
            final upRes = await upReq.close().timeout(_upstreamTimeout);
            if (upRes.statusCode == HttpStatus.partialContent) {
              final fullSliceLen = targetEnd - start + 1;
              req.response.statusCode =
                  hasValidRange ? HttpStatus.partialContent : HttpStatus.ok;
              req.response.headers
                  .set(HttpHeaders.contentTypeHeader, session.mp4ContentType);
              req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
              req.response.headers
                  .set(HttpHeaders.contentLengthHeader, fullSliceLen);
              if (hasValidRange) {
                req.response.headers.set(
                  HttpHeaders.contentRangeHeader,
                  'bytes $start-$targetEnd/$totalLen',
                );
              }
              req.response.add(Uint8List.sublistView(prefix, start));
              await req.response.addStream(upRes);
              await req.response.close();
              return;
            }
            unawaited(upRes.drain<void>().catchError((_) {}));
          } catch (_) {
            // Si falló la continuación empalmada, caer al proxy directo limpio.
          }
        }
      }
    }

    // Proxy streaming directo con pool Keep-Alive (rango exacto del cliente)
    try {
      final upReq = await _httpClient
          .getUrl(Uri.parse(session.upstreamMasterUrl))
          .timeout(_upstreamTimeout);
      _applyUpstreamHeaders(upReq, session.headers);
      if (rangeHeader != null) {
        upReq.headers.set(HttpHeaders.rangeHeader, rangeHeader);
      }
      final upRes = await upReq.close().timeout(_upstreamTimeout);

      req.response.statusCode = upRes.statusCode;
      final ct = upRes.headers.value(HttpHeaders.contentTypeHeader);
      if (ct != null) {
        req.response.headers.set(HttpHeaders.contentTypeHeader, ct);
      }
      final cr = upRes.headers.value(HttpHeaders.contentRangeHeader);
      if (cr != null) {
        req.response.headers.set(HttpHeaders.contentRangeHeader, cr);
      }
      final ar = upRes.headers.value(HttpHeaders.acceptRangesHeader);
      if (ar != null) {
        req.response.headers.set(HttpHeaders.acceptRangesHeader, ar);
      } else if (upRes.statusCode == HttpStatus.partialContent) {
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      }
      if (upRes.contentLength >= 0) {
        req.response.headers
            .set(HttpHeaders.contentLengthHeader, upRes.contentLength);
      }
      await req.response.addStream(upRes);
      await req.response.close();
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  // ── Reproducción OFFLINE cifrada desde Bóveda (AES-256-CTR al vuelo) ──────

  static const int vaultManifestNonceIndex = 999999;
  static const int vaultKeyNonceBase = 500000;
  static const int vaultSubNonceBase = 700000;

  Future<void> _handleVaultRequest(
    HttpRequest req,
    _VaultPlaybackSession vs,
    List<String> segs,
  ) async {
    final action = segs[2];

    if (action == 'video.mp4' && vs.isMp4) {
      final file = File('${vs.vaultDir.path}/media.ivlt');
      if (!await file.exists()) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final totalLen = await file.length();
      var start = 0;
      var end = totalLen - 1;
      var isRange = false;
      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
      if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
        isRange = true;
        final spec = rangeHeader.substring(6).split(',').first.trim();
        final parts = spec.split('-');
        start = int.tryParse(parts[0].trim()) ?? 0;
        if (parts.length > 1 && parts[1].trim().isNotEmpty) {
          end = int.tryParse(parts[1].trim()) ?? (totalLen - 1);
        }
        start = start.clamp(0, totalLen > 0 ? totalLen - 1 : 0);
        end = end.clamp(start, totalLen > 0 ? totalLen - 1 : 0);
      }

      final length = totalLen == 0 ? 0 : (end - start + 1);
      req.response.statusCode =
          isRange ? HttpStatus.partialContent : HttpStatus.ok;
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
      req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      req.response.headers.set(HttpHeaders.contentLengthHeader, length);
      if (isRange) {
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$totalLen',
        );
      }

      final raf = await file.open(mode: FileMode.read);
      try {
        await raf.setPosition(start);
        var offset = start;
        var remaining = length;
        const chunkSize =
            256 * 1024; // 256 KB en Isolate trabajador + backpressure
        while (remaining > 0) {
          final toRead = remaining < chunkSize ? remaining : chunkSize;
          final encrypted = await raf.read(toRead);
          if (encrypted.isEmpty) break;
          final plain = await VaultCrypto.transformOffMainThread(
            encrypted,
            key32: vs.key32,
            nonce16: vs.nonce16,
            byteOffset: offset,
          );
          req.response.add(plain);
          // Backpressure TCP real: si libmpv cierra o hace seek, salimos al instante
          // sin acumular cientos de MB en RAM ni provocar pausas de GC.
          await req.response.flush();
          offset += encrypted.length;
          remaining -= encrypted.length;
        }
      } catch (_) {
        // Cliente cerró la conexión anticipadamente (p. ej. al hacer seek/salir)
      } finally {
        await raf.close();
      }
      try {
        await req.response.close();
      } catch (_) {}
      return;
    }

    if (action == 'master.m3u8' && !vs.isMp4) {
      final file = File('${vs.vaultDir.path}/manifest.ivlt');
      if (!await file.exists()) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final enc = await file.readAsBytes();
      final plainBytes = await VaultCrypto.transformOffMainThread(
        enc,
        key32: vs.key32,
        nonce16: VaultCrypto.deriveSegmentNonce(
          vs.nonce16,
          vaultManifestNonceIndex,
        ),
      );
      final base = 'http://127.0.0.1:$_port/v/${vs.id}';
      final playlist = utf8
          .decode(plainBytes, allowMalformed: true)
          .replaceAll('{{BASE}}', base);
      final outBytes = utf8.encode(playlist);
      // Pre-descifrar los primeros 2 segmentos en segundo plano para arranque 0 ms
      _triggerVaultLookahead(vs, -1);
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/vnd.apple.mpegurl',
      );
      req.response.headers
          .set(HttpHeaders.contentLengthHeader, outBytes.length);
      req.response.add(outBytes);
      await req.response.close();
      return;
    }

    if (action == 'seg' && segs.length >= 4 && !vs.isMp4) {
      final idx = int.tryParse(segs[3].replaceAll('.ts', ''));
      if (idx == null) {
        req.response.statusCode = HttpStatus.badRequest;
        await req.response.close();
        return;
      }
      final plain = await _loadVaultSegment(vs, idx);
      if (plain == null) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      // Purgar segmentos ya reproducidos y pre-descifrar +2 en el Isolate trabajador
      vs.pruneOldSegments(idx);
      _triggerVaultLookahead(vs, idx);

      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp2t');
      req.response.headers.set(HttpHeaders.contentLengthHeader, plain.length);
      req.response.add(plain);
      await req.response.close();
      return;
    }

    if (action == 'key' && segs.length >= 4) {
      final idx = int.tryParse(segs[3].replaceAll('.bin', ''));
      if (idx == null) {
        req.response.statusCode = HttpStatus.badRequest;
        await req.response.close();
        return;
      }
      final file = File('${vs.vaultDir.path}/key_$idx.ivlt');
      if (!await file.exists()) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final enc = await file.readAsBytes();
      final plain = VaultCrypto.transformAtOffset(
        enc,
        key32: vs.key32,
        nonce16: VaultCrypto.deriveSegmentNonce(
          vs.nonce16,
          vaultKeyNonceBase + idx,
        ),
      );
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      req.response.headers.set(HttpHeaders.contentLengthHeader, plain.length);
      req.response.add(plain);
      await req.response.close();
      return;
    }

    if (action == 'sub' && segs.length >= 4) {
      final idx = int.tryParse(segs[3].replaceAll('.vtt', ''));
      if (idx == null) {
        req.response.statusCode = HttpStatus.badRequest;
        await req.response.close();
        return;
      }
      final file = File('${vs.vaultDir.path}/sub_$idx.ivlt');
      if (!await file.exists()) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final enc = await file.readAsBytes();
      final plain = VaultCrypto.transformAtOffset(
        enc,
        key32: vs.key32,
        nonce16: VaultCrypto.deriveSegmentNonce(
          vs.nonce16,
          vaultSubNonceBase + idx,
        ),
      );
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        'text/vtt; charset=utf-8',
      );
      req.response.headers.set(HttpHeaders.contentLengthHeader, plain.length);
      req.response.add(plain);
      await req.response.close();
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  Future<Uint8List?> _loadVaultSegment(
      _VaultPlaybackSession vs, int idx) async {
    final cached = vs.decryptedSegments[idx];
    if (cached != null) return cached;
    final running = vs.inFlight[idx];
    if (running != null) return running;

    final future = () async {
      try {
        final name = 'seg_${idx.toString().padLeft(5, '0')}.ivlt';
        final file = File('${vs.vaultDir.path}/$name');
        if (!await file.exists()) return null;
        final enc = await file.readAsBytes();
        final plain = await VaultCrypto.transformOffMainThread(
          enc,
          key32: vs.key32,
          nonce16: VaultCrypto.deriveSegmentNonce(vs.nonce16, idx),
        );
        return plain;
      } catch (_) {
        return null;
      } finally {
        vs.inFlight.remove(idx);
      }
    }();
    vs.inFlight[idx] = future;
    return future;
  }

  void _triggerVaultLookahead(_VaultPlaybackSession vs, int currentIdx) {
    for (var offset = 1; offset <= 2; offset++) {
      final nextIdx = currentIdx + offset;
      if (nextIdx < 0) continue;
      if (vs.decryptedSegments.containsKey(nextIdx)) continue;
      if (vs.inFlight.containsKey(nextIdx)) continue;
      if (vs.decryptedSegments.length >= 3) break;
      unawaited(
        _loadVaultSegment(vs, nextIdx).then((bytes) {
          if (bytes != null && _vaultSessions.containsKey(vs.id)) {
            vs.decryptedSegments[nextIdx] = bytes;
          }
        }),
      );
    }
  }

  // ── Descarga y reescritura de playlists / segmentos ────────────────────────

  Future<_RewrittenPlaylist?> _fetchAndRewritePlaylist(
    _ProxySession session,
    String upstreamUrl, {
    int? variantIdx,
  }) async {
    final uri = Uri.parse(upstreamUrl);
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final req = await _httpClient.getUrl(uri).timeout(_connectTimeout);
        _applyUpstreamHeaders(req, session.headers);
        final res = await req.close().timeout(_upstreamTimeout);
        if (res.statusCode < 200 || res.statusCode >= 300) {
          await res.drain<void>().catchError((_) {});
          if (attempt < 2) {
            await Future<void>.delayed(
              Duration(milliseconds: attempt == 0 ? 250 : 750),
            );
          }
          continue;
        }

        var resolvedBase = uri;
        for (final r in res.redirects) {
          resolvedBase = resolvedBase.resolveUri(r.location);
        }

        final rawBytes = await _readAllBytes(res).timeout(_upstreamTimeout);
        final text = utf8.decode(rawBytes, allowMalformed: true);
        if (!text.contains('#EXTM3U')) {
          if (attempt < 2) {
            await Future<void>.delayed(
              Duration(milliseconds: attempt == 0 ? 250 : 750),
            );
          }
          continue;
        }

        final lines = text.split(RegExp(r'\r?\n'));
        final out = StringBuffer();
        final masterHeaderLines = <String>[];
        final masterVariantBlocks =
            <({int plIdx, String? streamInfLine, String localUrl})>[];
        final variantIndices = <int>[];
        final segmentIndices = <int>[];
        var lastLineWasStreamInf = false;
        String? lastStreamInfLine;
        var lastBandwidth = 0;
        ({int width, int height})? lastResolution;
        var bestBandwidth = -1;
        var totalDurationSec = 0.0;
        int? preferredVariantIdx;
        final preferLowBitrate =
            _ewmaBytesPerSec > 0 && _ewmaBytesPerSec < 350 * 1024;
        var bestSlowBandwidth = 1 << 30;

        for (final rawLine in lines) {
          final line = rawLine.trim();
          if (line.isEmpty) continue;

          if (line.startsWith('#')) {
            if (line.startsWith('#EXT-X-STREAM-INF')) {
              lastLineWasStreamInf = true;
              lastStreamInfLine = line;
              final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
              lastBandwidth = int.tryParse(bwMatch?.group(1) ?? '') ?? 0;
              final resMatch = RegExp(
                r'RESOLUTION=(\d+)x(\d+)',
                caseSensitive: false,
              ).firstMatch(line);
              if (resMatch != null) {
                final w = int.tryParse(resMatch.group(1) ?? '') ?? 0;
                final h = int.tryParse(resMatch.group(2) ?? '') ?? 0;
                lastResolution =
                    (w > 0 && h > 0) ? (width: w, height: h) : null;
              } else {
                lastResolution = null;
              }
              out.writeln(line);
            } else if (line.startsWith('#EXT-X-KEY') ||
                line.startsWith('#EXT-X-MAP') ||
                line.startsWith('#EXT-X-MEDIA')) {
              // Reescribir URI="..." hacia /key/ o /pl/ local
              final rewrittenTag = line.replaceAllMapped(
                RegExp(r'URI="([^"]+)"'),
                (m) {
                  final abs = resolvedBase.resolve(m.group(1)!).toString();
                  if (line.startsWith('#EXT-X-MEDIA') &&
                      abs.toLowerCase().contains('.m3u8')) {
                    final plIdx = session.registerSubPlaylist(abs);
                    return 'URI="http://127.0.0.1:$_port/s/${session.id}/pl/$plIdx.m3u8"';
                  }
                  final keyIdx = session.registerKey(abs);
                  return 'URI="http://127.0.0.1:$_port/s/${session.id}/key/$keyIdx.bin"';
                },
              );
              out.writeln(rewrittenTag);
              masterHeaderLines.add(rewrittenTag);
            } else {
              if (line.startsWith('#EXTINF:')) {
                final m = RegExp(r'#EXTINF:([0-9.]+)').firstMatch(line);
                if (m != null) {
                  totalDurationSec += double.tryParse(m.group(1)!) ?? 0.0;
                }
              }
              out.writeln(line);
              masterHeaderLines.add(line);
            }
            continue;
          }

          final absUrl = resolvedBase.resolve(line).toString();
          final looksLikePlaylist = lastLineWasStreamInf ||
              absUrl.toLowerCase().contains('.m3u8') ||
              absUrl.toLowerCase().contains('chunklist') ||
              absUrl.toLowerCase().contains('index-');

          if (looksLikePlaylist) {
            final plIdx = session.registerSubPlaylist(absUrl);
            variantIndices.add(plIdx);
            if (lastResolution != null) {
              session.variantResolutions[plIdx] = lastResolution;
            }
            if (preferLowBitrate && lastBandwidth > 0) {
              if (lastBandwidth < bestSlowBandwidth) {
                bestSlowBandwidth = lastBandwidth;
                preferredVariantIdx = plIdx;
              }
            } else if (lastBandwidth >= bestBandwidth) {
              bestBandwidth = lastBandwidth;
              preferredVariantIdx = plIdx;
            }
            final localPlUrl =
                'http://127.0.0.1:$_port/s/${session.id}/pl/$plIdx.m3u8';
            out.writeln(localPlUrl);
            masterVariantBlocks.add((
              plIdx: plIdx,
              streamInfLine: lastStreamInfLine,
              localUrl: localPlUrl,
            ));
          } else {
            final segIdx = session.registerSegment(absUrl);
            segmentIndices.add(segIdx);
            out.writeln(
                'http://127.0.0.1:$_port/s/${session.id}/seg/$segIdx.ts');
          }
          lastLineWasStreamInf = false;
          lastStreamInfLine = null;
          lastBandwidth = 0;
          lastResolution = null;
        }

        if (segmentIndices.isNotEmpty) {
          final plLen = segmentIndices.length;
          for (var pos = 0; pos < plLen; pos++) {
            final segId = segmentIndices[pos];
            // No sobrescribir origen de variante válida si se re-procesa sin variantIdx
            if (variantIdx != null || !session.segmentOrigins.containsKey(segId)) {
              session.segmentOrigins[segId] = (
                variantIdx: variantIdx,
                posInPl: pos,
                playlistLen: plLen,
                playlistDurationSec: totalDurationSec,
              );
            }
          }
        }

        // En Android TV (`vo=mediacodec_embed` + `hwdec=mediacodec`, Amlogic
        // `c2.amlogic.avc.decoder`), exponer múltiples resoluciones en el master
        // permite a FFmpeg/libmpv alternar 720p <-> 1080p en medio del stream,
        // lo que dispara el deadlock de `C2BqBuffer` (`Discard frames from
        // previous generation`). Exponemos ÚNICAMENTE la variante óptima
        // seleccionada manteniendo todas las variantes hermanas registradas en
        // `session.subPlaylists` para rescate consistente en `seg#0` o igual
        // resolución.
        var finalBody = out.toString();
        if (variantIdx == null &&
            session.avoidCrossResolutionSplice &&
            masterVariantBlocks.length > 1) {
          final chosenIdx =
              preferredVariantIdx ?? masterVariantBlocks.first.plIdx;
          final chosen = masterVariantBlocks.firstWhere(
            (b) => b.plIdx == chosenIdx,
            orElse: () => masterVariantBlocks.first,
          );
          final lockedOut = StringBuffer();
          for (final h in masterHeaderLines) {
            lockedOut.writeln(h);
          }
          if (chosen.streamInfLine != null) {
            lockedOut.writeln(chosen.streamInfLine);
          }
          lockedOut.writeln(chosen.localUrl);
          finalBody = lockedOut.toString();
        }

        return _RewrittenPlaylist(
          rewrittenBody: finalBody,
          variantIndices: variantIndices,
          preferredVariantIndex: preferredVariantIdx,
          segmentIndices: segmentIndices,
        );
      } catch (e) {
        debugPrint(
            '[HlsStreamProxy] Playlist fetch err (intento ${attempt + 1}): $e');
        if (attempt < 2) {
          await Future<void>.delayed(
            Duration(milliseconds: attempt == 0 ? 250 : 750),
          );
        }
      }
    }
    return null;
  }

  Future<Uint8List?> _fetchSegmentBytes(
    _ProxySession session,
    int segIdx, {
    required bool storeInCache,
  }) async {
    final existing = session.cachedSegments[segIdx];
    if (existing != null) return existing;
    if (session.deadSegments.contains(segIdx)) return null;

    final inFlight = session.inFlightSegments[segIdx];
    if (inFlight != null) return inFlight;

    final upstream = session.segments[segIdx];
    if (upstream == null) return null;

    final future = () async {
      try {
        // 0) Si esta variante ya fue fijada a una variante hermana sana al
        //    arrancar (p. ej. seg#0 estaba hueco en 720p y se rescató en 1080p),
        //    servir todos los segmentos desde esa misma variante para mantener
        //    resolución 100 % constante y evitar reconfiguraciones de MediaCodec.
        final origin = session.segmentOrigins[segIdx];
        final pinnedAlt = (origin != null && origin.variantIdx != null)
            ? session.pinnedVariantOverrides[origin.variantIdx!]
            : null;
        if (pinnedAlt != null && origin != null) {
          final altUrls = await _loadSiblingVariantUrls(session, pinnedAlt);
          if (altUrls != null && origin.posInPl < altUrls.length) {
            final pinnedBytes = await _fetchValidRawSegment(
              altUrls[origin.posInPl],
              session.headers,
              maxAttempts: 3,
              recordHealth: true,
            );
            if (pinnedBytes != null) {
              if (storeInCache) {
                session.putCachedSegment(segIdx, pinnedBytes);
              }
              return pinnedBytes;
            }
          }
          // En Smart TV (pos > 0) no caer de vuelta a la variante vieja de
          // otra resolución; intentar rescate seguro (misma resolución) y si
          // no existe, marcar segmento irrecuperable para evitar bucle 502.
          if (session.avoidCrossResolutionSplice && origin.posInPl > 0) {
            final rescued = await _rescueBrokenSegment(session, segIdx);
            if (rescued != null) {
              if (storeInCache) {
                session.putCachedSegment(segIdx, rescued);
              }
              return rescued;
            }
            session.deadSegments.add(segIdx);
            return null;
          }
        }

        // 1) Descarga primaria con hasta 3 intentos y detección estricta de
        //    segmentos huecos (p. ej. PNG vacío de 70 B de TikTok CDN).
        final primary = await _fetchValidRawSegment(
          upstream,
          session.headers,
          maxAttempts: 3,
          recordHealth: true,
        );
        if (primary != null) {
          // Si mientras descargábamos este segmento en paralelo (`lookahead`)
          // `seg#0` fijó otra variante hermana, descartar el bloque de la
          // variante vieja para no mezclar resoluciones.
          if (origin != null &&
              origin.variantIdx != null &&
              session.pinnedVariantOverrides.containsKey(origin.variantIdx!)) {
            final newlyPinned =
                session.pinnedVariantOverrides[origin.variantIdx!]!;
            final altUrls = await _loadSiblingVariantUrls(session, newlyPinned);
            if (altUrls != null && origin.posInPl < altUrls.length) {
              final pinnedBytes = await _fetchValidRawSegment(
                altUrls[origin.posInPl],
                session.headers,
                maxAttempts: 3,
                recordHealth: true,
              );
              if (pinnedBytes != null) {
                if (storeInCache) {
                  session.putCachedSegment(segIdx, pinnedBytes);
                }
                return pinnedBytes;
              }
            }
          }
          if (storeInCache) {
            session.putCachedSegment(segIdx, primary);
          }
          return primary;
        }

        // 2) Auto-reparación al vuelo (cero saltos de 10-20s): si el CDN
        //    devolvió 404 o un PNG hueco de 70 B, rescatar el mismo índice
        //    de segmento desde una variante hermana (480p/720p/1080p) o desde
        //    un servidor espejo del mismo episodio e idioma.
        final rescued = await _rescueBrokenSegment(session, segIdx);
        if (rescued != null) {
          if (storeInCache) {
            session.putCachedSegment(segIdx, rescued);
          }
          return rescued;
        }
        session.deadSegments.add(segIdx);
        return null;
      } finally {
        session.inFlightSegments.remove(segIdx);
      }
    }();

    session.inFlightSegments[segIdx] = future;
    return future;
  }

  Future<Uint8List?> _fetchValidRawSegment(
    String upstreamUrl,
    Map<String, String> headers, {
    int maxAttempts = 2,
    bool recordHealth = false,
  }) async {
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final sw = Stopwatch()..start();
        final req = await _httpClient
            .getUrl(Uri.parse(upstreamUrl))
            .timeout(_connectTimeout);
        _applyUpstreamHeaders(req, headers);
        if (attempt > 0) {
          req.headers.set('Cache-Control', 'no-cache');
        }
        final res = await req.close().timeout(_upstreamTimeout);
        if (res.statusCode < 200 || res.statusCode >= 300) {
          await res.drain<void>().catchError((_) {});
          if (attempt + 1 < maxAttempts) {
            await Future<void>.delayed(
              Duration(milliseconds: attempt == 0 ? 220 : 550),
            );
          }
          continue;
        }

        final raw = await _readAllBytes(res).timeout(_upstreamTimeout);
        sw.stop();
        if (raw.isEmpty) continue;

        final clean = validateAndStripSegment(raw);
        if (clean == null) {
          // Segmento hueco/corrupto (p. ej. PNG de 70 B sin MPEG-TS): jamás
          // entregarlo a libmpv ni cachearlo.
          debugPrint(
            '[HlsStreamProxy] Segmento hueco/corrupto (${raw.length} B, '
            'intento ${attempt + 1}/$maxAttempts): $upstreamUrl',
          );
          if (attempt + 1 < maxAttempts) {
            await Future<void>.delayed(
              Duration(milliseconds: attempt == 0 ? 120 : 240),
            );
          }
          continue;
        }

        if (recordHealth) {
          _recordThroughput(raw.length, sw.elapsedMilliseconds);
          StreamHostHealth.instance.recordThroughput(
            upstreamUrl,
            bytes: raw.length,
            elapsedMs: sw.elapsedMilliseconds,
          );
        }
        return clean;
      } catch (_) {
        if (recordHealth) {
          StreamHostHealth.instance.recordStallOrTimeout(upstreamUrl);
        }
        if (attempt + 1 < maxAttempts) {
          await Future<void>.delayed(
            Duration(milliseconds: attempt == 0 ? 220 : 550),
          );
        }
      }
    }
    return null;
  }

  static bool _isSameResolution(
    ({int width, int height})? a,
    ({int width, int height})? b,
  ) {
    if (a == null || b == null) return false;
    return a.width == b.width && a.height == b.height;
  }

  /// Rescata un segmento faltante (404) o hueco (PNG de 70 B) probando:
  /// 1. Variantes hermanas del mismo `master.m3u8` (idéntica línea de tiempo PTS).
  ///    - Si el fallo ocurre en `seg#0` (`posInPl == 0`), fija toda la sesión a
  ///      la variante hermana sana para no mezclar resoluciones al iniciar.
  ///    - En Smart TV (`avoidCrossResolutionSplice == true`, `mediacodec_embed`
  ///      en Amlogic) jamás empalma en medio del video una resolución distinta
  ///      (p. ej. 1080p dentro de 720p), porque provoca `Discard frames from
  ///      previous generation` y deadlock permanente de `C2BqBuffer`.
  /// 2. Servidores espejo HLS del mismo episodio/idioma con igual conteo de
  ///    segmentos y duración alineada (±4 s), priorizando misma resolución.
  Future<Uint8List?> _rescueBrokenSegment(
    _ProxySession session,
    int segIdx,
  ) async {
    final origin = session.segmentOrigins[segIdx];
    if (origin == null) return null;

    final effectiveVarIdx = origin.variantIdx != null
        ? (session.pinnedVariantOverrides[origin.variantIdx!] ??
            origin.variantIdx!)
        : null;
    final origRes = effectiveVarIdx != null
        ? session.variantResolutions[effectiveVarIdx]
        : null;
    final strictSameResMidStream =
        session.avoidCrossResolutionSplice && origin.posInPl > 0;

    Future<Uint8List?> trySiblings({required bool sameResOnly}) async {
      if (session.subPlaylists.length <= 1) return null;
      final siblingKeys = session.subPlaylists.keys
          .where((k) => k != effectiveVarIdx && k != origin.variantIdx)
          .toList()
        ..sort((a, b) => b.compareTo(a)); // preferir mayor calidad primero
      for (final altVarIdx in siblingKeys) {
        final altRes = session.variantResolutions[altVarIdx];
        final matchesRes = _isSameResolution(origRes, altRes);
        if (sameResOnly && !matchesRes) continue;
        if (!sameResOnly && matchesRes) continue;
        final altUrls = await _loadSiblingVariantUrls(session, altVarIdx);
        if (altUrls == null || altUrls.isEmpty) continue;
        if ((altUrls.length - origin.playlistLen).abs() > 1) continue;
        if (origin.posInPl >= altUrls.length) continue;
        final rescued = await _fetchValidRawSegment(
          altUrls[origin.posInPl],
          session.headers,
          maxAttempts: 2,
          recordHealth: false,
        );
        if (rescued != null) {
          if (origin.posInPl == 0 && origin.variantIdx != null) {
            final oldVarIdx = origin.variantIdx!;
            session.pinnedVariantOverrides[oldVarIdx] = altVarIdx;
            // Purgar cualquier segmento adelantado (`lookahead`) de la variante
            // vieja ya guardado en caché antes de que `seg#0` terminara.
            final staleKeys = session.cachedSegments.keys
                .where((k) =>
                    k != segIdx &&
                    session.segmentOrigins[k]?.variantIdx == oldVarIdx)
                .toList();
            for (final k in staleKeys) {
              session.removeCachedSegment(k);
            }
          }
          debugPrint(
            '[HlsStreamProxy] Auto-reparado seg#$segIdx (pos ${origin.posInPl}) '
            'desde variante hermana #$altVarIdx (${rescued.length} B)'
            '${origin.posInPl == 0 ? ' [variante fijada]' : ''}',
          );
          return rescued;
        }
      }
      return null;
    }

    Future<Uint8List?> tryMirrors({required bool sameResOnly}) async {
      for (var mIdx = 0; mIdx < session.fallbackMirrors.length; mIdx++) {
        final mirror = session.fallbackMirrors[mIdx];
        final mirrorPl = await _loadMirrorPlaylist(session, mIdx, mirror);
        if (mirrorPl == null || mirrorPl.urls.isEmpty) continue;
        final countAligned =
            (mirrorPl.urls.length - origin.playlistLen).abs() <= 1;
        final durationAligned = origin.playlistDurationSec <= 0 ||
            mirrorPl.totalDurationSec <= 0 ||
            (mirrorPl.totalDurationSec - origin.playlistDurationSec).abs() <=
                4.0;
        if (!countAligned || !durationAligned) continue;
        if (origin.posInPl >= mirrorPl.urls.length) continue;

        for (final candidate in mirrorPl.variants) {
          if (origin.posInPl >= candidate.urls.length) continue;
          final candRes = (candidate.width > 0 && candidate.height > 0)
              ? (width: candidate.width, height: candidate.height)
              : null;
          final matchesRes = origRes == null ||
              candRes == null ||
              _isSameResolution(origRes, candRes);
          if (sameResOnly && !matchesRes) continue;
          if (!sameResOnly && matchesRes) continue;
          final rescued = await _fetchValidRawSegment(
            candidate.urls[origin.posInPl],
            mirror.headers,
            maxAttempts: 2,
            recordHealth: false,
          );
          if (rescued != null) {
            debugPrint(
              '[HlsStreamProxy] Auto-reparado seg#$segIdx (pos ${origin.posInPl}) '
              'desde servidor espejo #$mIdx (${rescued.length} B)',
            );
            return rescued;
          }
        }
      }
      return null;
    }

    // Capa 1: variantes hermanas de la MISMA resolución (cero reconfiguración).
    final sameResSibling = await trySiblings(sameResOnly: true);
    if (sameResSibling != null) return sameResSibling;

    // Capa 2: en Smart TV a mitad de reproducción (pos > 0), priorizar espejos
    // de la MISMA resolución y jamás inyectar una resolución distinta que
    // bloquee el decodificador hardware Amlogic `c2.amlogic.avc.decoder`.
    if (strictSameResMidStream) {
      final sameResMirror = await tryMirrors(sameResOnly: true);
      if (sameResMirror != null) return sameResMirror;
      debugPrint(
        '[HlsStreamProxy] Omitiendo empalme de resolución distinta en TV para '
        'seg#$segIdx (pos ${origin.posInPl}) para evitar bloqueo de MediaCodec',
      );
      return null;
    }

    // Capa 3 (móvil o arranque `pos == 0`): variante hermana de otra resolución
    // (en `pos == 0` fija toda la variante para mantener resolución uniforme).
    final anySibling = await trySiblings(sameResOnly: false);
    if (anySibling != null) return anySibling;

    // Capa 4: servidores espejo (primero igual resolución, luego cualquiera).
    final sameResMirror = await tryMirrors(sameResOnly: true);
    if (sameResMirror != null) return sameResMirror;
    return tryMirrors(sameResOnly: false);
  }

  Future<List<String>?> _loadSiblingVariantUrls(
    _ProxySession session,
    int variantIdx,
  ) {
    final cached = session.siblingVariantUrls[variantIdx];
    if (cached != null) return Future<List<String>?>.value(cached);
    final inFlight = session.siblingVariantLoaders[variantIdx];
    if (inFlight != null) return inFlight;

    final upstream = session.subPlaylists[variantIdx];
    if (upstream == null) return Future<List<String>?>.value(null);

    final fut = () async {
      try {
        final parsed = await _fetchRawMediaPlaylistUrls(
          upstream,
          session.headers,
        );
        if (parsed != null && parsed.urls.isNotEmpty) {
          session.siblingVariantUrls[variantIdx] = parsed.urls;
          return parsed.urls;
        }
        return null;
      } finally {
        session.siblingVariantLoaders.remove(variantIdx);
      }
    }();
    session.siblingVariantLoaders[variantIdx] = fut;
    return fut;
  }

  Future<_MirrorPlaylistInfo?> _loadMirrorPlaylist(
    _ProxySession session,
    int mirrorIdx,
    HlsMirrorSource mirror,
  ) {
    final cached = session.mirrorPlaylists[mirrorIdx];
    if (cached != null) return Future<_MirrorPlaylistInfo?>.value(cached);
    final inFlight = session.mirrorLoaders[mirrorIdx];
    if (inFlight != null) return inFlight;

    final fut = () async {
      try {
        final first = await _fetchRawPlaylistText(mirror.url, mirror.headers);
        if (first == null) return null;

        final variantEntries = <({String url, int width, int height})>[];
        final directSegs = <String>[];
        var totalDur = 0.0;
        var nextIsVariant = false;
        var nextW = 0;
        var nextH = 0;
        for (final rawLine in first.text.split(RegExp(r'\r?\n'))) {
          final line = rawLine.trim();
          if (line.isEmpty) continue;
          if (line.startsWith('#')) {
            if (line.startsWith('#EXT-X-STREAM-INF')) {
              nextIsVariant = true;
              final resMatch = RegExp(
                r'RESOLUTION=(\d+)x(\d+)',
                caseSensitive: false,
              ).firstMatch(line);
              nextW = int.tryParse(resMatch?.group(1) ?? '') ?? 0;
              nextH = int.tryParse(resMatch?.group(2) ?? '') ?? 0;
            } else if (line.startsWith('#EXTINF:')) {
              final m = RegExp(r'#EXTINF:([0-9.]+)').firstMatch(line);
              if (m != null) totalDur += double.tryParse(m.group(1)!) ?? 0.0;
            }
            continue;
          }
          final abs = first.resolvedBase.resolve(line).toString();
          if (nextIsVariant ||
              abs.toLowerCase().contains('.m3u8') ||
              abs.toLowerCase().contains('index-')) {
            variantEntries.add((url: abs, width: nextW, height: nextH));
          } else {
            directSegs.add(abs);
          }
          nextIsVariant = false;
          nextW = 0;
          nextH = 0;
        }

        if (directSegs.isNotEmpty) {
          final info = _MirrorPlaylistInfo(
            urls: directSegs,
            variants: [(urls: directSegs, width: 0, height: 0)],
            totalDurationSec: totalDur,
          );
          session.mirrorPlaylists[mirrorIdx] = info;
          return info;
        }

        // Master playlist: cargar variantes ordenadas de mayor a menor calidad
        final orderedVars = variantEntries.reversed.toList();
        final variants = <({List<String> urls, int width, int height})>[];
        var dur = 0.0;
        for (final v in orderedVars.take(3)) {
          final sub = await _fetchRawMediaPlaylistUrls(v.url, mirror.headers);
          if (sub != null && sub.urls.isNotEmpty) {
            variants.add((urls: sub.urls, width: v.width, height: v.height));
            if (dur <= 0) dur = sub.totalDurationSec;
          }
        }
        if (variants.isEmpty) return null;
        final info = _MirrorPlaylistInfo(
          urls: variants.first.urls,
          variants: variants,
          totalDurationSec: dur,
        );
        session.mirrorPlaylists[mirrorIdx] = info;
        return info;
      } catch (_) {
        return null;
      } finally {
        session.mirrorLoaders.remove(mirrorIdx);
      }
    }();
    session.mirrorLoaders[mirrorIdx] = fut;
    return fut;
  }

  Future<({Uri resolvedBase, String text})?> _fetchRawPlaylistText(
    String url,
    Map<String, String> headers,
  ) async {
    try {
      final uri = Uri.parse(url);
      final req = await _httpClient.getUrl(uri).timeout(_connectTimeout);
      _applyUpstreamHeaders(req, headers);
      final res = await req.close().timeout(_upstreamTimeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await res.drain<void>().catchError((_) {});
        return null;
      }
      var resolvedBase = uri;
      for (final r in res.redirects) {
        resolvedBase = resolvedBase.resolveUri(r.location);
      }
      final rawBytes = await _readAllBytes(res).timeout(_upstreamTimeout);
      final text = utf8.decode(rawBytes, allowMalformed: true);
      if (!text.contains('#EXTM3U')) return null;
      return (resolvedBase: resolvedBase, text: text);
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'hls_proxy',
        e,
        context: 'fetchRawPlaylist',
      );
      return null;
    }
  }

  Future<({List<String> urls, double totalDurationSec})?>
      _fetchRawMediaPlaylistUrls(
    String url,
    Map<String, String> headers,
  ) async {
    final fetched = await _fetchRawPlaylistText(url, headers);
    if (fetched == null) return null;
    final urls = <String>[];
    var totalDur = 0.0;
    for (final rawLine in fetched.text.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#')) {
        if (line.startsWith('#EXTINF:')) {
          final m = RegExp(r'#EXTINF:([0-9.]+)').firstMatch(line);
          if (m != null) totalDur += double.tryParse(m.group(1)!) ?? 0.0;
        }
        continue;
      }
      urls.add(fetched.resolvedBase.resolve(line).toString());
    }
    return (urls: urls, totalDurationSec: totalDur);
  }

  Future<Uint8List?> _fetchKeyBytes(_ProxySession session, int keyIdx) async {
    final cached = session.cachedKeys[keyIdx];
    if (cached != null) return cached;
    final upstream = session.keys[keyIdx];
    if (upstream == null) return null;

    try {
      final req = await _httpClient
          .getUrl(Uri.parse(upstream))
          .timeout(_upstreamTimeout);
      _applyUpstreamHeaders(req, session.headers);
      final res = await req.close().timeout(_upstreamTimeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await res.drain<void>().catchError((_) {});
        return null;
      }
      final raw = await _readAllBytes(res);
      if (raw.isNotEmpty) session.cachedKeys[keyIdx] = raw;
      return raw;
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'hls_proxy',
        e,
        context: 'fetchKeyBytes(idx=$keyIdx)',
      );
      return null;
    }
  }

  void _applyUpstreamHeaders(
      HttpClientRequest req, Map<String, String> headers) {
    req.headers.set(
      'User-Agent',
      headers['User-Agent'] ?? StreamValidator.defaultUserAgent,
    );
    headers.forEach((k, v) {
      if (k.toLowerCase() != 'user-agent') {
        req.headers.set(k, v);
      }
    });
  }

  Future<Uint8List> _readAllBytes(
    HttpClientResponse res, {
    int maxBytes = 24 * 1024 * 1024,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      if (builder.length + chunk.length > maxBytes) {
        unawaited(res.drain<void>().catchError((_) {}));
        throw StateError('Upstream response exceeded ${maxBytes ~/ (1024 * 1024)} MiB');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  void _evictOldSessionsIfNeeded() {
    while (_sessions.length >= _maxSessions) {
      String? oldestId;
      DateTime? oldestTime;
      for (final e in _sessions.entries) {
        if (oldestTime == null || e.value.lastAccessedAt.isBefore(oldestTime)) {
          oldestTime = e.value.lastAccessedAt;
          oldestId = e.key;
        }
      }
      if (oldestId == null) break;
      _sessions.remove(oldestId)?.release();
    }
  }

  int get _effectiveMaxTotalCacheBytes =>
      TvModeService.instance.isTv ? 28 * 1024 * 1024 : _maxTotalCacheBytes;

  void _enforceGlobalByteBudget({String? protectedSessionId}) {
    var total = 0;
    for (final s in _sessions.values) {
      total += s.totalCachedBytes;
    }
    final limit = _effectiveMaxTotalCacheBytes;
    if (total <= limit) return;

    final ordered = _sessions.values
        .where((s) => s.id != protectedSessionId)
        .toList()
      ..sort((a, b) => a.lastAccessedAt.compareTo(b.lastAccessedAt));

    for (final s in ordered) {
      if (total <= limit) break;
      total -= s.totalCachedBytes;
      s.clearCache();
    }
  }
}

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
