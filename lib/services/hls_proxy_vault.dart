part of 'hls_stream_proxy.dart';

/// Manejador HTTP local de reproducción offline cifrada (Inutix Vault).
extension _HlsProxyVault on HlsStreamProxy {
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
          HlsStreamProxy.vaultManifestNonceIndex,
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
          HlsStreamProxy.vaultKeyNonceBase + idx,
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
          HlsStreamProxy.vaultSubNonceBase + idx,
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

}
