part of 'hls_stream_proxy.dart';

/// Descarga, reescritura HLS, validación de segmentos y rescate multi-espejo.
extension _HlsProxyPlaylist on HlsStreamProxy {
  // ── Descarga y reescritura de playlists / segmentos ────────────────────────

  Future<_RewrittenPlaylist?> _fetchAndRewritePlaylist(
    _ProxySession session,
    String upstreamUrl, {
    int? variantIdx,
  }) async {
    final uri = Uri.parse(upstreamUrl);
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final req = await _httpClient.getUrl(uri).timeout(HlsStreamProxy._connectTimeout);
        _applyUpstreamHeaders(req, session.headers);
        final res = await req.close().timeout(HlsStreamProxy._upstreamTimeout);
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

        final rawBytes = await _readAllBytes(res).timeout(HlsStreamProxy._upstreamTimeout);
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
        var permanentUpstreamFail = false;
        final primary = await _fetchValidRawSegment(
          upstream,
          session.headers,
          maxAttempts: 3,
          recordHealth: true,
          onPermanentFailure: () => permanentUpstreamFail = true,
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
        // Solo envenenar deadSegments ante fallo permanente del CDN (404/410 o
        // payload hueco), NUNCA por un timeout transitorio de datos móviles.
        if (permanentUpstreamFail) {
          session.deadSegments.add(segIdx);
        }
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
    VoidCallback? onPermanentFailure,
  }) async {
    var sawPermanent = false;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final sw = Stopwatch()..start();
        final req = await _httpClient
            .getUrl(Uri.parse(upstreamUrl))
            .timeout(HlsStreamProxy._connectTimeout);
        _applyUpstreamHeaders(req, headers);
        if (attempt > 0) {
          req.headers.set('Cache-Control', 'no-cache');
        }
        final res = await req.close().timeout(HlsStreamProxy._upstreamTimeout);
        if (res.statusCode < 200 || res.statusCode >= 300) {
          final code = res.statusCode;
          await res.drain<void>().catchError((_) {});
          if (code == 404 || code == 410) sawPermanent = true;
          debugPrint(
            '[HlsStreamProxy] Segment HTTP $code (intento ${attempt + 1}/$maxAttempts)',
          );
          if (attempt + 1 < maxAttempts) {
            await Future<void>.delayed(
              Duration(milliseconds: attempt == 0 ? 220 : 550),
            );
          }
          continue;
        }

        final raw = await _readAllBytes(res).timeout(HlsStreamProxy._upstreamTimeout);
        sw.stop();
        if (raw.isEmpty) continue;

        final clean = HlsStreamProxy.validateAndStripSegment(raw);
        if (clean == null) {
          sawPermanent = true;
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
      } catch (e) {
        sawPermanent = false;
        debugPrint(
          '[HlsStreamProxy] Segment err (intento ${attempt + 1}/$maxAttempts): $e',
        );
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
    if (sawPermanent) onPermanentFailure?.call();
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
        final matchesRes = _HlsProxyPlaylist._isSameResolution(origRes, altRes);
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
              _HlsProxyPlaylist._isSameResolution(origRes, candRes);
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
      final req = await _httpClient.getUrl(uri).timeout(HlsStreamProxy._connectTimeout);
      _applyUpstreamHeaders(req, headers);
      final res = await req.close().timeout(HlsStreamProxy._upstreamTimeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        await res.drain<void>().catchError((_) {});
        return null;
      }
      var resolvedBase = uri;
      for (final r in res.redirects) {
        resolvedBase = resolvedBase.resolveUri(r.location);
      }
      final rawBytes = await _readAllBytes(res).timeout(HlsStreamProxy._upstreamTimeout);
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
          .timeout(HlsStreamProxy._upstreamTimeout);
      _applyUpstreamHeaders(req, session.headers);
      final res = await req.close().timeout(HlsStreamProxy._upstreamTimeout);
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

}
