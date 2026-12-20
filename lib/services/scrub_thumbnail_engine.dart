import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Motor independiente y ligero de vista previa al arrastrar (scrubbing preview).
///
/// Mantiene una instancia secundaria aislada de `libmpv` en software (`hwdec=no`,
/// sin audio `aid=no`/`ao=null`, sin subtítulos `sid=no`, `hr-seek=no` a keyframe)
/// leyendo la misma URL del proxy local `127.0.0.1` o directa, y expone su
/// [VideoController] para pintar la textura GPU de 160×90 directamente dentro de
/// la burbuja de arrastre (cero copias CPU, cero codificación JPEG).
///
/// Garantías:
/// - El reproductor principal JAMÁS recibe seeks ni `screenshot()` durante el
///   arrastre: su buffer, decodificador MediaCodec y posición quedan intactos.
/// - Abre con `play: true` únicamente el instante necesario para inicializar la
///   superficie `vo=gpu` (`waitUntilFirstFrameRendered`) y pausa al instante;
///   en cada seek suelta pausa brevemente para forzar el swap EGL del nuevo
///   keyframe a la `SurfaceTexture` y vuelve a pausar de inmediato.
/// - En Smart TV / TV Box 2 GB RAM se desactiva ([enabled] = false).
class ScrubThumbnailEngine {
  static const int bucketMs = 10000;
  static const int maxCachedBuckets = 40;
  static const Duration throttleInterval = Duration(milliseconds: 140);

  final bool enabled;

  /// Controlador GPU ligero para renderizar la vista previa dentro de la burbuja.
  final ValueNotifier<VideoController?> controllerNotifier =
      ValueNotifier<VideoController?>(null);

  /// `true` en cuanto el decoder secundario pintó un fotograma real en GPU.
  final ValueNotifier<bool> frameReadyNotifier = ValueNotifier<bool>(false);

  /// `true` mientras hay un salto a keyframe en curso hacia un nuevo segundo.
  final ValueNotifier<bool> seekingNotifier = ValueNotifier<bool>(false);

  Player? _player;
  VideoController? _offscreenController;
  String? _configuredUrl;
  Map<String, String>? _configuredHeaders;
  String? _openedUrl;
  bool _opening = false;
  bool _openFailed = false;
  DateTime? _openFailedUntil;
  bool _disposed = false;
  bool _busy = false;
  int _loggedFrames = 0;

  int _requestGen = 0;
  DateTime? _lastRequestAt;
  Timer? _throttleTimer;
  double? _pendingTargetMs;
  void Function(Uint8List bytes, double targetMs)? _pendingCallback;

  /// Caché LRU acotada para compatibilidad/pruebas (40 tramos de 10 s).
  final LinkedHashMap<int, Uint8List> _lruBuckets =
      LinkedHashMap<int, Uint8List>();

  ScrubThumbnailEngine({this.enabled = true});

  int get cachedCount => _lruBuckets.length;

  /// Configura la fuente activa (URL local `127.0.0.1` del `HlsStreamProxy` o
  /// directa/offline). Si la URL cambió, reinicia el estado para reabrir
  /// perezosamente en el primer scrub del usuario.
  void configureSource(String url, {Map<String, String>? headers}) {
    final clean = url.trim();
    if (clean.isEmpty) return;
    if (clean == _configuredUrl) return;
    _configuredUrl = clean;
    _configuredHeaders = headers == null || headers.isEmpty
        ? null
        : Map<String, String>.of(headers);
    _openedUrl = null;
    _openFailed = false;
    _openFailedUntil = null;
    _loggedFrames = 0;
    _requestGen++;
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _pendingTargetMs = null;
    _pendingCallback = null;
    _lruBuckets.clear();
    if (!_disposed) {
      frameReadyNotifier.value = false;
      seekingNotifier.value = false;
    }
  }

  static int bucketForMs(double targetMs) =>
      (targetMs < 0 ? 0 : targetMs / bucketMs).floor();

  Uint8List? lookupCached(double targetMs, {int maxBucketDistance = 0}) {
    final b = bucketForMs(targetMs);
    final exact = _touchBucket(b);
    if (exact != null) return exact;
    if (maxBucketDistance <= 0) return null;
    for (var d = 1; d <= maxBucketDistance; d++) {
      final prev = _touchBucket(b - d);
      if (prev != null) return prev;
      final next = _touchBucket(b + d);
      if (next != null) return next;
    }
    return null;
  }

  @visibleForTesting
  void putCached(double targetMs, Uint8List bytes) {
    if (bytes.isEmpty) return;
    final b = bucketForMs(targetMs);
    _lruBuckets.remove(b);
    _lruBuckets[b] = bytes;
    while (_lruBuckets.length > maxCachedBuckets) {
      _lruBuckets.remove(_lruBuckets.keys.first);
    }
  }

  Uint8List? _touchBucket(int b) {
    final hit = _lruBuckets.remove(b);
    if (hit != null) {
      _lruBuckets[b] = hit;
    }
    return hit;
  }

  bool get _isSharedLocalHls {
    final u = (_configuredUrl ?? '').toLowerCase();
    return u.startsWith('http://127.0.0.1:') && u.endsWith('.m3u8');
  }

  /// Cancela cualquier salto de scrub en vuelo y libera presión de red:
  /// - En HLS del proxy local `127.0.0.1`: pausa inmediatamente (mantiene
  ///   warm el decoder compartiendo segmentos cacheados).
  /// - En MP4 directo o URL externa: detiene (`stop`) el socket secundario
  ///   para que servidores con límite de conexiones (Cloudatacdn/Mixdrop/etc.)
  ///   entreguen el 100 % del ancho de banda al seek final del reproductor.
  void cancelPending() {
    _requestGen++;
    _throttleTimer?.cancel();
    _throttleTimer = null;
    _pendingTargetMs = null;
    _pendingCallback = null;
    if (!_disposed) {
      seekingNotifier.value = false;
    }
    final p = _player;
    if (p != null && !_disposed) {
      if (!_isSharedLocalHls) {
        _openedUrl = null;
        if (!_disposed) frameReadyNotifier.value = false;
        unawaited(p.stop().catchError((_) {}));
      } else if (p.platform is NativePlayer) {
        unawaited(
          (p.platform as NativePlayer)
              .setProperty('pause', 'yes')
              .catchError((_) {}),
        );
      }
    }
  }

  /// Solicita actualizar el fotograma de vista previa en [targetMs].
  void requestFrame(
    double targetMs, {
    void Function(Uint8List bytes, double targetMs)? onFrame,
  }) {
    if (_disposed) return;
    final cached = lookupCached(targetMs);
    if (cached != null && onFrame != null) {
      onFrame(cached, targetMs);
    }
    if (!enabled || _openFailed || _configuredUrl == null) return;
    if (_openFailedUntil != null && DateTime.now().isBefore(_openFailedUntil!)) {
      return;
    }

    _pendingTargetMs = targetMs;
    _pendingCallback = onFrame;

    // Si ya hay un seek en vuelo, NO incrementar `_requestGen`: dejar que
    // complete y luego el `finally` despacha el último `_pendingTargetMs`.
    if (_busy) return;

    final now = DateTime.now();
    final last = _lastRequestAt;
    if (last != null && now.difference(last) < throttleInterval) {
      _throttleTimer ??= Timer(
        throttleInterval - now.difference(last),
        () {
          _throttleTimer = null;
          final ms = _pendingTargetMs;
          final cb = _pendingCallback;
          if (ms != null && !_disposed) {
            requestFrame(ms, onFrame: cb);
          }
        },
      );
      return;
    }

    _lastRequestAt = now;
    _pendingTargetMs = null;
    _pendingCallback = null;
    final gen = ++_requestGen;
    unawaited(_seekPreview(gen, targetMs));
  }

  Future<bool> _ensurePlayerOpened() async {
    if (_disposed || !enabled) return false;
    final url = _configuredUrl;
    if (url == null || url.isEmpty) return false;
    if (_openedUrl == url && _player != null) return true;
    if (_opening) {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (_disposed) return false;
        if (!_opening) return _openedUrl == url && _player != null;
      }
      return false;
    }

    _opening = true;
    try {
      if (_player == null) {
        final p = Player(
          configuration: const PlayerConfiguration(
            logLevel: MPVLogLevel.error,
            bufferSize: 4 * 1024 * 1024,
            muted: true,
            protocolWhitelist: [
              'file',
              'tcp',
              'tls',
              'http',
              'https',
              'crypto',
              'data',
              'hls',
              'applehttp',
            ],
          ),
        );
        final vc = VideoController(
          p,
          configuration: const VideoControllerConfiguration(
            vo: 'gpu',
            hwdec: 'no',
            enableHardwareAcceleration: false,
          ),
        );
        _offscreenController = vc;
        _player = p;
        if (!_disposed) {
          controllerNotifier.value = vc;
        }

        // Esperar a que AndroidVideoController cree su SurfaceTexture y aplique
        // sus propiedades iniciales antes de fijar las nuestras.
        try {
          await vc.platform.future.timeout(const Duration(seconds: 4));
        } catch (_) {}

        if (p.platform is NativePlayer) {
          final np = p.platform as NativePlayer;
          const props = <String, String>{
            'aid': 'no',
            'sid': 'no',
            'ao': 'null',
            'hwdec': 'no',
            'vd-lavc-threads': '2',
            'hr-seek': 'no',
            'cache': 'yes',
            'cache-pause': 'no',
            'demuxer-max-bytes': '2MiB',
            'demuxer-max-back-bytes': '512KiB',
            'demuxer-readahead-secs': '0.5',
            'demuxer-lavf-probesize': '262144',
            'demuxer-lavf-analyzeduration': '0.5',
            'network-timeout': '8',
            'keep-open': 'yes',
          };
          for (final e in props.entries) {
            try {
              await np.setProperty(e.key, e.value);
            } catch (_) {}
          }
        }
      }

      final p = _player!;
      final vc = _offscreenController!;
      // Abrir con `play: true` (sin audio, mudo) para que `vo=gpu` + EGL en
      // Android inicialice y dibuje el primer frame en la SurfaceTexture, y
      // pausar inmediatamente al recibirlo.
      await p
          .open(
            Media(url, httpHeaders: _configuredHeaders),
            play: true,
          )
          .timeout(const Duration(seconds: 6));

      if (_disposed || _configuredUrl != url) return false;
      try {
        await vc.waitUntilFirstFrameRendered
            .timeout(const Duration(seconds: 4));
      } catch (_) {}

      if (p.platform is NativePlayer) {
        try {
          await (p.platform as NativePlayer).setProperty('pause', 'yes');
        } catch (_) {}
      }

      if (_disposed || _configuredUrl != url) return false;
      _openedUrl = url;
      return true;
    } catch (e) {
      debugPrint('[ScrubThumbEngine] No se pudo abrir decoder secundario: $e');
      _openFailedUntil = DateTime.now().add(const Duration(seconds: 3));
      return false;
    } finally {
      _opening = false;
    }
  }

  Future<void> _seekPreview(int gen, double targetMs) async {
    if (_busy) return;
    _busy = true;
    if (!_disposed) {
      seekingNotifier.value = true;
    }
    try {
      final ready = await _ensurePlayerOpened();
      if (!ready || _disposed || gen != _requestGen) return;

      final p = _player;
      final vc = _offscreenController;
      if (p == null || vc == null || p.platform is! NativePlayer) return;
      final np = p.platform as NativePlayer;

      final secs = (targetMs / 1000.0).toStringAsFixed(3);
      // Salto rápido a keyframe + pulso breve de reproducción (sin audio) para
      // garantizar que libmpv decodifique y haga swap EGL del nuevo fotograma
      // a la SurfaceTexture de Android, y volver a pausar de inmediato.
      await np.command(['seek', secs, 'absolute+keyframes']);
      await np.setProperty('pause', 'no');

      var landedNearTarget = false;
      for (var i = 0; i < 45; i++) {
        if (_disposed || gen != _requestGen) break;
        await Future<void>.delayed(const Duration(milliseconds: 55));
        if (_disposed || gen != _requestGen) break;
        try {
          final seeking = await np.getProperty('seeking');
          final curMs = p.state.position.inMilliseconds;
          final nearTarget = (curMs - targetMs).abs() < 20000;
          if (seeking == 'no' &&
              nearTarget &&
              (p.state.width ?? 0) > 0 &&
              vc.id.value != null) {
            landedNearTarget = true;
            // Dar 1 tick (65ms) para asegurar el swap del frame en la textura.
            await Future<void>.delayed(const Duration(milliseconds: 65));
            break;
          }
        } catch (_) {
          break;
        }
      }

      try {
        await np.setProperty('pause', 'yes');
      } catch (_) {}

      if (_disposed || gen != _requestGen) return;
      if (landedNearTarget &&
          (p.state.width ?? 0) > 0 &&
          vc.id.value != null) {
        if (_loggedFrames < 3) {
          _loggedFrames++;
          debugPrint(
            '[ScrubThumbEngine] frame GPU OK @ ${(targetMs / 1000).toStringAsFixed(1)}s '
            '(pos=${(p.state.position.inMilliseconds / 1000).toStringAsFixed(1)}s, '
            'id=${vc.id.value}, ${p.state.width}x${p.state.height})',
          );
        }
        frameReadyNotifier.value = true;
      }
    } catch (e) {
      debugPrint('[ScrubThumbEngine] seek preview err: $e');
    } finally {
      _busy = false;
      final nextMs = _pendingTargetMs;
      _pendingTargetMs = null;
      _pendingCallback = null;
      if (!_disposed && nextMs != null && (nextMs - targetMs).abs() >= 1000) {
        final nextGen = ++_requestGen;
        unawaited(_seekPreview(nextGen, nextMs));
      } else if (!_disposed) {
        seekingNotifier.value = false;
      }
    }
  }

  /// Limpia estado y detiene cualquier petición (al cambiar de episodio/fuente).
  Future<void> reset() async {
    cancelPending();
    _configuredUrl = null;
    _configuredHeaders = null;
    _openedUrl = null;
    _openFailed = false;
    _openFailedUntil = null;
    _loggedFrames = 0;
    _lruBuckets.clear();
    if (!_disposed) {
      frameReadyNotifier.value = false;
      seekingNotifier.value = false;
    }
    final p = _player;
    if (p != null && !_disposed) {
      try {
        await p.stop().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
  }

  /// Libera definitivamente la instancia secundaria de `libmpv`.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    cancelPending();
    _lruBuckets.clear();
    controllerNotifier.value = null;
    final p = _player;
    _player = null;
    _offscreenController = null;
    if (p != null) {
      try {
        await p.stop().timeout(const Duration(seconds: 2));
      } catch (_) {}
      try {
        await p.dispose().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    controllerNotifier.dispose();
    frameReadyNotifier.dispose();
    seekingNotifier.dispose();
  }
}
