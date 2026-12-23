import 'dart:async';

import 'package:flutter/foundation.dart';

import 'network_config_service.dart';
import 'spatial_audio_service.dart';

/// Utilidades compartidas de calidad honesta decodificada, perfiles de buffer
/// `libmpv` adaptativos (Datos móviles vs Wi-Fi vs TV Box 2 GB), pausas
/// cancelables en datos móviles y telemetría compacta `[TvPlayerTiming]`.
class PlaybackQualityAndTiming {
  const PlaybackQualityAndTiming._();

  /// Construye un badge honesto basado ÚNICAMENTE en los parámetros reales
  /// decodificados por el motor (`videoParams.w`, `videoParams.h`, HDR).
  /// Devuelve `''` si todavía no se ha decodificado ningún fotograma válido.
  static String formatDecodedVideoBadge({
    required int width,
    required int height,
    String? colormatrix,
    String? gamma,
    String? primaries,
  }) {
    if (width <= 0 || height <= 0) return '';
    final res = (height >= 2000 || width >= 3600)
        ? '4K'
        : (height >= 1000 || width >= 1800)
            ? '1080p'
            : (height >= 680 || width >= 1200)
                ? '720p'
                : (height >= 440)
                    ? '480p'
                    : '${height}p';

    final colorSig =
        '${colormatrix ?? ''} ${gamma ?? ''} ${primaries ?? ''}'.toLowerCase();
    final isHdr = colorSig.contains('pq') ||
        colorSig.contains('hlg') ||
        colorSig.contains('smpte2084') ||
        colorSig.contains('arib-std-b67') ||
        colorSig.contains('bt.2020');
    return isHdr ? '$res HDR' : res;
  }

  /// Formatea el badge de audio real decodificado (p. ej. `5.1`, `EAC3`, `AAC`)
  /// únicamente cuando el motor reporta canales o códec reales.
  static String formatDecodedAudioBadge({
    String? codec,
    int? channelCount,
  }) {
    final c = (codec ?? '').trim().toUpperCase();
    final ch = channelCount ?? 0;
    final layout = ch >= 6 ? '5.1' : (ch == 2 ? '2.0' : '');
    if (c.contains('EAC3') || c.contains('E-AC-3')) {
      return layout.isNotEmpty ? 'DD+ $layout' : 'DD+';
    }
    if (c.contains('AC3') || c.contains('AC-3')) {
      return layout.isNotEmpty ? 'AC3 $layout' : 'AC3';
    }
    if (ch >= 6) return '5.1';
    return '';
  }

  /// Etiqueta limpia de origen (`host` sin tokens/query params) para `[TvPlayerTiming]`.
  static String hostLabelForUrl(String url, {String fallback = ''}) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return fallback.isEmpty ? 'unknown' : fallback;
    final uri = Uri.tryParse(trimmed);
    final host = uri?.host.trim() ?? '';
    if (host.isEmpty) return fallback.isEmpty ? 'local' : fallback;
    if (host == '127.0.0.1' || host == 'localhost') {
      return fallback.isNotEmpty ? fallback : 'local-proxy';
    }
    return host;
  }

  /// Formato compacto obligatorio:
  /// `[TvPlayerTiming] net=... tier=... resolve=...ms load=...ms total=...ms src=...`
  static String formatTimingLog({
    required String net,
    required String tier,
    required int resolveMs,
    required int loadMs,
    required int totalMs,
    required String src,
  }) {
    final safeResolve = resolveMs < 0 ? 0 : resolveMs;
    final safeLoad = loadMs < 0 ? 0 : loadMs;
    final safeTotal = totalMs < 0 ? (safeResolve + safeLoad) : totalMs;
    final safeSrc = src.trim().isEmpty ? 'unknown' : src.trim();
    return '[TvPlayerTiming] net=$net tier=$tier '
        'resolve=${safeResolve}ms load=${safeLoad}ms '
        'total=${safeTotal}ms src=$safeSrc';
  }

  /// Emite la línea `[TvPlayerTiming]` usando el estado actual de red.
  static String emitTimingLog({
    required int resolveMs,
    required int loadMs,
    required int totalMs,
    required String src,
  }) {
    final net = NetworkConfigService.instance;
    final line = formatTimingLog(
      net: net.transportLabel,
      tier: net.networkTier,
      resolveMs: resolveMs,
      loadMs: loadMs,
      totalMs: totalMs,
      src: src,
    );
    debugPrint(line);
    return line;
  }

  /// Propiedades `libmpv` calibradas para:
  /// - **Datos móviles (`isCellular`):** buffer reducido para evitar bufferbloat
  ///   en LTE/CGNAT (`8–12 MiB`, readahead `6–14 s`), timeouts agresivos (`7 s`)
  ///   y reconexión rápida (`reconnect_delay_max=3`).
  /// - **TV Box 2 GB (`isTv`):** memoria estrictamente acotada (`10–20 MiB`).
  /// - **Wi-Fi / Ethernet:** buffer completo suave.
  static Map<String, String> buildMpvProps({
    required bool isCellular,
    required bool isTv,
    required bool isVod,
    required bool ultraBuffer,
    required bool audioNormalize,
    bool spatialAudio = false,
    bool hardwareSpatialActive = false,
    bool liveTvPreview = false,
  }) {
    final demuxerMaxBytes = isCellular
        ? (isVod ? '12MiB' : '8MiB')
        : isTv
            ? (isVod ? '36MiB' : '14MiB')
            : (ultraBuffer ? '64MiB' : (liveTvPreview ? '24MiB' : '32MiB'));

    final demuxerMaxBackBytes = isCellular
        ? (isTv ? '2MiB' : '4MiB')
        : (isTv
            ? (liveTvPreview ? '2MiB' : (isVod ? '12MiB' : '4MiB'))
            : (liveTvPreview ? '8MiB' : '16MiB'));

    final readaheadSecs = isCellular
        ? (isVod ? '14' : '6')
        : (isTv ? (isVod ? '45' : '10') : (isVod ? '60' : '12'));

    final networkTimeout = isCellular ? (isVod ? '15' : '7') : (isVod ? '20' : '15');

    // Live TV (`!isVod`): NUNCA usar `multiple_requests=1` porque entra en
    // deadlock (>10s) con los 302 DAI y tokens one-time (`ot/ote`) de
    // `mdstrm.com` (Multimedios / Canal 6 / ADN 40) y `ottera.tv`.
    // VOD celular (`isVod && isCellular`): `timeout=15000000` (15s) evita matar
    // servidores válidos durante picos de latencia 4G/5G CGNAT.
    final streamLavfO = !isVod
        ? (isCellular
            ? 'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=2,http_persistent=0,timeout=7000000'
            : 'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=2,http_persistent=0')
        : (isCellular
            ? 'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=3,multiple_requests=1,timeout=15000000'
            : 'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5,multiple_requests=1');

    return <String, String>{
      'cache': 'yes',
      'cache-pause': 'yes',
      if (!liveTvPreview) 'cache-pause-initial': 'yes',
      // En Android TV / Onn 4K, 0.6s causaba ciclos de pausa cada 4-7s
      // (`Audio device underrun detected`); 2.0s crea colchón estable.
      'cache-pause-wait': isCellular
          ? (isVod ? '0.5' : '0.4')
          : isTv
              ? (isVod ? '2.0' : '1.2')
              : (liveTvPreview ? '1.0' : (isVod ? '0.6' : '0.5')),
      'demuxer-max-bytes': demuxerMaxBytes,
      'demuxer-max-back-bytes': demuxerMaxBackBytes,
      'demuxer-readahead-secs': readaheadSecs,
      if (!liveTvPreview) 'demuxer-seekable-cache': 'yes',
      if (!liveTvPreview)
        'demuxer-lavf-probesize': isCellular ? '524288' : '1048576',
      if (!liveTvPreview)
        'demuxer-lavf-analyzeduration': isCellular ? '0.8' : '1.0',
      'network-timeout': networkTimeout,
      'stream-lavf-o': streamLavfO,
      'framedrop': 'vo',
      'video-sync': 'audio',
      'hwdec-codecs': 'h264,hevc,mpeg4,mpeg2video,vp8,vp9,av1',
      'vd-lavc-threads': isTv ? '2' : '0',
      'interpolation': 'no',
      'deband': 'no',
      'dither-depth': 'no',
      'scale': 'bilinear',
      'cscale': 'bilinear',
      'dscale': 'bilinear',
      'sws-scaler': 'fast-bilinear',
      // En Android TV (Amlogic OpenSLES/AudioTrack), 1.0s evita underruns de audio.
      'audio-buffer': isTv ? '1.0' : '0.5',
      if (!liveTvPreview) 'hr-seek': isTv ? 'no' : 'yes',
      'audio-channels': SpatialAudioService.buildMpvAudioChannels(
        spatialAudio: spatialAudio,
        hardwareSpatialActive: hardwareSpatialActive,
      ),
      'af': SpatialAudioService.buildMpvAudioFilter(
        audioNormalize: audioNormalize,
        spatialAudio: spatialAudio,
        hardwareSpatialActive: hardwareSpatialActive,
      ),
    };
  }

  /// Segundos de espera inicial del guardián anti-pantalla-negra antes de
  /// considerar atascado el arranque. En datos móviles VOD se concede más
  /// margen (16s con respaldo / 24s sin respaldo) para tolerar DNS+TLS+CGNAT
  /// y descarga del primer segmento sin matar un servidor válido.
  static int startupWaitSeconds({
    required bool isCellular,
    required bool isVod,
    required bool hasBackup,
  }) {
    if (!isVod) {
      return isCellular ? 10 : 12;
    }
    if (isCellular) {
      return hasBackup ? 16 : 24;
    }
    return hasBackup ? 11 : 18;
  }

  /// Timeout de `_player.open()` según red y modo.
  static int openTimeoutSeconds({
    required bool isCellular,
    required bool isVod,
  }) {
    if (isVod && isCellular) return 14;
    return 8;
  }

  /// Timeout de registro en `HlsStreamProxy` local.
  static int proxyRegisterTimeoutSeconds({required bool isCellular}) {
    return isCellular ? 12 : 7;
  }

  /// Espera continua de rebuffer en plena reproducción antes de cambiar de
  /// servidor. En datos móviles tolera picos de señal (18s) en lugar de cortar
  /// un servidor que sí reproduce.
  static int midPlaybackRebufferWaitMs({required bool isCellular}) {
    return isCellular ? 18000 : 9000;
  }

  /// Umbral de micro-pausas de rebuffer dentro de la ventana deslizante.
  static int midPlaybackStallCountThreshold({required bool isCellular}) {
    return isCellular ? 5 : 3;
  }

  /// Ventana deslizante para contar micro-pausas de rebuffer.
  static Duration midPlaybackStallWindow({required bool isCellular}) {
    return Duration(seconds: isCellular ? 60 : 45);
  }

  /// Decide si conviene abandonar un servidor que YA reprodujo video válido
  /// durante un episodio de rebuffer:
  /// - En datos móviles (`isCellular`), NUNCA abandona un servidor válido para
  ///   saltar a uno no verificado ni disparar raspado en vivo; solo cambia si
  ///   ya existe otro servidor confirmado válido en caché.
  static bool shouldSwitchServerOnMidPlaybackStall({
    required bool isCellular,
    required bool hasVerifiedBackup,
  }) {
    if (isCellular) return hasVerifiedBackup;
    return true;
  }
}

/// Programa una tarea secundaria de red respetando una pausa cancelable
/// (`1350 ms` por defecto) en datos móviles, o ejecución inmediata en Wi-Fi.
/// Si se reprograma o se llama [cancel] (al cambiar de ítem/canal/episodio o
/// desmontar), la tarea anterior queda cancelada y nunca toca la red.
class CellularDeferredTask {
  Timer? _timer;
  int _generation = 0;

  bool get isScheduled => _timer?.isActive ?? false;

  void schedule(
    FutureOr<void> Function() action, {
    Duration? overrideDelay,
  }) {
    cancel();
    final gen = ++_generation;
    final delay = overrideDelay ??
        NetworkConfigService.instance.cellularBackgroundSettleDelay;
    if (delay <= Duration.zero) {
      unawaited(Future<void>.sync(action));
      return;
    }
    _timer = Timer(delay, () {
      _timer = null;
      if (gen != _generation) return;
      unawaited(Future<void>.sync(action));
    });
  }

  void cancel() {
    _generation++;
    _timer?.cancel();
    _timer = null;
  }
}
