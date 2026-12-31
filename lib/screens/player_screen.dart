import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' hide Playable;
import 'package:media_kit_video/media_kit_video.dart';

import '../models/models.dart';
import '../services/app_settings_service.dart';
import '../services/artwork_cache_service.dart';
import '../services/audio_language_priority.dart';
import '../services/device_control_service.dart';
import '../services/epg_service.dart';
import '../services/app_remote_config_service.dart';
import '../services/error_telemetry_service.dart';
import '../services/external_subtitle_service.dart';
import '../services/license_guard.dart';
import '../services/fullscreen_playback_coordinator.dart';
import '../services/hls_stream_proxy.dart';
import '../services/inutil_wrapped_service.dart';
import '../services/inutix_tv_channel_health_service.dart';
import '../services/next_episode_preloader.dart';
import '../services/network_config_service.dart';
import '../services/offline_vault_service.dart';
import '../services/playback_quality_and_timing.dart';
import '../services/scrub_thumbnail_engine.dart';
import '../services/sleep_timer_service.dart';
import '../services/smart_skip_service.dart';
import '../services/spatial_audio_service.dart';
import '../services/stream_validator.dart';
import '../services/tv_daily_usage_service.dart';
import '../services/tv_mode_service.dart';
import '../services/tv_remote_service.dart';
import '../services/tv_taste_profile_service.dart';
import '../services/vod_catalog_service.dart';
import '../services/vod_playback_warmup_service.dart';
import '../services/watch_history.dart';
import '../services/watch_party_service.dart';
import '../services/youtube_direct_resolver.dart';
import '../theme/app_colors.dart';
import '../theme/inutil_icons.dart';
import '../theme/inutix_seasonal_theme.dart';
import '../theme/new_year_countdown.dart';
import '../widgets/fast_artwork.dart';
import '../widgets/inutil_sleep_timer_sheet.dart';
import '../widgets/marquee_text.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/watch_party_sheet.dart';

part 'player_session_logic.dart';
part 'player_overlays_ui.dart';
part 'player_sheets_ui.dart';
part 'player_audio_sub_logic.dart';
part 'player_playback_controller.dart';

class Playable {
  final String label;
  final String url;
  final Map<String, String> headers;
  final List<SubtitleSource> subtitles;

  const Playable(
    this.label,
    this.url, {
    this.headers = const {},
    this.subtitles = const [],
  });
}

/// Reproductor Cinematográfico Minimalista de InútilTV v3.0 — estética Inútil Music:
/// - Paleta obsidiana pura (`#070709`), botones translúcidos en vidrio oscuro y
///   botón principal Play/Pausa en blanco puro (`#FFFFFF` / ícono carbón `#07110A`).
/// - CERO colisión de controles sobre errores o pantalla de carga.
/// - CERO pantalla negra en 0:00: solo oculta el HUD de carga cuando llegan
///   fotogramas reales (`videoParams.w > 0`) o avance real (`position > 600ms`),
///   con cambio automático al siguiente servidor validado tras 9s de estancamiento.
/// - Doble toque izq/der ±10s, gestos brillo/volumen, bloqueo táctil real,
///   Omitir Intro, Siguiente episodio en 5s y cajón lateral de zapping para TV en Vivo.
class PlayerScreen extends StatefulWidget {
  final String title;
  final String subtitle;
  final List<Playable> playables;
  final String posterUrl;
  final bool isVod;
  final bool isAnime;

  /// Modo tráiler: desactiva el failover/cambio de servidor a mitad de
  /// reproducción (`_canAutoRecoverMidPlayback`), que en clips cortos solo
  /// interrumpe la reproducción sin beneficio.
  final bool isTrailer;

  /// Modo privado (Bóveda +18): nunca guarda historial ni Watch Next, ni
  /// reporta gustos, ni expone el título en la notificación del sistema.
  final bool isPrivate;
  final String? animeId;
  final VodItem? vodItem;
  final List<VodEpisode>? episodeList;
  final int initialEpisodeIndex;
  final Duration? initialPosition;
  final String? initialAudioLang;
  final List<Channel>? channelList;
  final int initialChannelIndex;

  const PlayerScreen({
    super.key,
    required this.title,
    this.subtitle = '',
    this.playables = const [],
    this.posterUrl = '',
    this.isVod = false,
    this.isAnime = false,
    this.isTrailer = false,
    this.isPrivate = false,
    this.animeId,
    this.vodItem,
    this.episodeList,
    this.initialEpisodeIndex = 0,
    this.initialPosition,
    this.initialAudioLang,
    this.channelList,
    this.initialChannelIndex = 0,
  });

  /// Terminación real de un archivo directo, para que `libmpv` elija el
  /// demuxer correcto aunque reproduzca desde `127.0.0.1` (por defecto `mp4`).
  static String directFileExtension(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    final match = RegExp(
      r'\.(mp4|mkv|webm|m4v|mov|avi|ts|m2ts|flv)$',
    ).firstMatch(path);
    return match?.group(1) ?? 'mp4';
  }

  /// Errores auxiliares de libmpv (subtítulos externos `timedtext`/`.vtt`/`.srt`,
  /// propiedades opcionales, caché de archivo, metadatos) que NUNCA deben
  /// tumbar la reproducción del video principal ni disparar failover.
  static bool isBenignPlaybackError(String msg) {
    final l = msg.toLowerCase();
    // No tragar errores fatales de red/códec/demuxer que contengan palabras
    // genéricas como "unknown error" o "unsupported codec".
    if (l.contains('failed to open') &&
        !l.contains('timedtext') &&
        !l.contains('.vtt') &&
        !l.contains('.srt') &&
        !l.contains('.ass') &&
        !l.contains('subtitle')) {
      return false;
    }
    return l.contains('deprecated') ||
        l.contains('subtitle') ||
        l.contains('metadata') ||
        l.contains('timedtext') ||
        l.contains('fmt=vtt') ||
        l.contains('.vtt') ||
        l.contains('.srt') ||
        l.contains('.ass') ||
        l.contains('sub-add') ||
        l.contains('failed to create file cache') ||
        l.contains('property not found') ||
        l.contains('option not found') ||
        l.contains('unknown property') ||
        l.contains('unsupported option') ||
        l.contains('audio filter') ||
        l.contains('avfiltergraph') ||
        l.contains('no such filter') ||
        l.contains('creating filter') ||
        l.contains('filter graph') ||
        l.contains('lavfi');
  }

  /// Detecta el fallo fatal silencioso del demuxer HLS de FFmpeg tras un seek
  /// (`hls: Error when loading first segment ...`), tras el cual `libmpv`
  /// congela la imagen indefinidamente sin emitir `stream.error` ni buffering.
  static bool isDeadHlsSeekLog(String text) {
    final l = text.toLowerCase();
    return l.contains('error when loading first segment') ||
        l.contains('hls_read_seek');
  }

  /// Convierte cualquier etiqueta interna de fuente en un nombre limpio para el
  /// usuario final (sin revelar proveedores, hosts externos ni formatos técnicos).
  static String publicServerLabel(int index, String rawLabel) {
    final lower = rawLabel.toLowerCase();
    if (lower.contains('sin conexión') ||
        lower.contains('sin conexion') ||
        lower.contains('offline')) {
      return 'Sin conexión';
    }

    String? lang;
    if (lower.contains('latino')) {
      lang = 'Latino';
    } else if (lower.contains('subtitul') ||
        RegExp(r'\bsub\b').hasMatch(lower)) {
      lang = 'Subtitulado';
    } else if (lower.contains('español') || lower.contains('espanol')) {
      lang = 'Español';
    }

    String? quality;
    if (lower.contains('4k') || lower.contains('2160')) {
      quality = '4K';
    } else if (lower.contains('1080')) {
      quality = '1080p';
    } else if (lower.contains('720')) {
      quality = '720p';
    } else if (lower.contains('hd')) {
      quality = 'HD';
    }

    final parts = <String>['Servidor ${index + 1}'];
    if (lang != null) parts.add(lang);
    if (quality != null && (lang == null || quality != 'HD')) {
      parts.add(quality);
    }
    return parts.join(' · ');
  }

  /// Estado de carga sobrio: sin servidores ni proveedores, solo el
  /// idioma cuando ayuda ('Conectando · Latino...').
  static String _neutralLoadingStatus(String publicLabel) {
    final extra = publicLabel
        .split(' · ')
        .where((p) => !p.startsWith('Servidor') && p != 'Sin conexión')
        .join(' · ');
    return extra.isEmpty ? 'Conectando...' : 'Conectando · $extra...';
  }

  static final RegExp _privateSourcePattern = RegExp(
    r'\b(vidhide|streamwish|filemoon|doodstream|dood|vidara|voe|nupload|mixdrop|jkanime|jkplayer|tioanime|yourupload|serieskao|poseidon\w*|cuevana\w*|pelisflix|embed69|tdtchannels|iptv-org|free-tv|hls|mp4|aes-256|bóveda|boveda|http\s*\d{3})\b',
    caseSensitive: false,
  );

  /// Filtra mensajes de estado antes de mostrarlos en pantalla para evitar
  /// filtrar nombres de fuentes o detalles técnicos al usuario final.
  static String sanitizeStatusMessage(String rawStatus) {
    final trimmed = rawStatus.trim();
    if (trimmed.isEmpty) return 'Preparando reproducción...';
    if (_privateSourcePattern.hasMatch(trimmed)) {
      return 'Conectando al servidor...';
    }
    return trimmed;
  }

  /// Indica si `vo=mediacodec_embed` en Smart TV se colgó durante esta sesión
  /// (p. ej. deadlock de `C2BqBuffer` en `c2.amlogic.avc.decoder`). Mientras
  /// esté activo, las aperturas posteriores usan `vo=gpu` + `hwdec=no` para
  /// garantizar reproducción inmediata sin reiniciar la app.
  static bool _tvZeroCopyPoisoned = false;

  @visibleForTesting
  static bool get isTvZeroCopyPoisoned => _tvZeroCopyPoisoned;

  /// Marca que `vo=mediacodec_embed` se bloqueó en este proceso (p. ej.
  /// detectado también desde `TvScreen` en TV en Vivo) para que las aperturas
  /// futuras usen `vo=gpu` + `hwdec=no` sin colgarse.
  static void markTvZeroCopyPoisoned() {
    _tvZeroCopyPoisoned = true;
  }

  @visibleForTesting
  static void resetTvCodecHealthForTest() {
    _tvZeroCopyPoisoned = false;
  }

  /// Devuelve la configuración `(vo, hwdec, enableHardwareAcceleration)` para
  /// `VideoControllerConfiguration` respetando modo TV y recuperación automática.
  static ({String vo, String hwdec, bool enableHardwareAcceleration})
      resolveVideoControllerConfig({
    required bool isTv,
    required bool hwAcceleration,
    required bool forceSoftwareFallback,
    bool? tvZeroCopyPoisonedOverride,
  }) {
    final poisoned = tvZeroCopyPoisonedOverride ?? _tvZeroCopyPoisoned;
    if (forceSoftwareFallback || (isTv && poisoned)) {
      return (vo: 'gpu', hwdec: 'no', enableHardwareAcceleration: false);
    }
    final useZeroCopyTv = isTv && hwAcceleration;
    return (
      vo: useZeroCopyTv ? 'mediacodec_embed' : 'gpu',
      hwdec:
          useZeroCopyTv ? 'mediacodec' : (hwAcceleration ? 'auto-safe' : 'no'),
      enableHardwareAcceleration: hwAcceleration,
    );
  }

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with SingleTickerProviderStateMixin {
  late Player _player;
  late VideoController _controller;
  bool _usingZeroCopyTv = false;
  int _playGeneration = 0;
  int _autoSubSearchGen = -1;
  bool _didCodecFallbackForCurrent = false;
  final _focusNode = FocusNode();
  final _playPauseFocusNode = FocusNode();
  final _scrubberFocusNode = FocusNode();
  final List<StreamSubscription<dynamic>> _subs = [];

  int _current = 0;
  int _episodeIndex = 0;
  int _channelIndex = 0;
  String _activeTitle = '';
  String _activeSubtitle = '';
  List<Playable> _activePlayables = [];
  final Set<int> _tried = {};

  bool _resolving = false;
  bool _buffering = true;
  bool _hasVideo = false;
  bool _isPlaying = false;
  bool _isLocked = false;
  bool _showControls = true;
  bool _tvSeekBarVisible = false;
  bool _tvLiveBannerVisible = false;
  bool _tvChannelDrawerOpen = false;
  bool _scrubberFocused = false;
  bool _isLandscape = true;
  bool _initialSeekDone = false;
  BoxFit _fit = BoxFit.contain;

  String _statusMessage = 'Preparando reproducción...';
  String? _error;
  String _detectedQuality = '';

  final Stopwatch _switchTotalSw = Stopwatch();
  final Stopwatch _loadSw = Stopwatch();
  int _lastResolveMs = 0;
  String _activeTimingSrc = '';
  bool _timingLoggedForCurrent = false;
  final CellularDeferredTask _smartSkipDeferred = CellularDeferredTask();
  final CellularDeferredTask _subtitleDeferred = CellularDeferredTask();

  String? _hudToast;
  Timer? _hudToastTimer;
  Timer? _hideTimer;
  Timer? _tvSeekBarTimer;
  Timer? _tvLiveBannerTimer;
  Timer? _stallTimer;
  Timer? _rebufferTimer;
  Timer? _progressSaveTimer;
  final List<DateTime> _rebufferTimestamps = [];
  Duration? _resumePositionOverride;
  bool _triedCrossProviderFallback = false;
  bool _switchingMidPlayback = false;
  bool _recoveringDeadSeekDemuxer = false;
  int _seekDemuxerRecoveryCount = 0;

  /// Momento del último seek iniciado por el usuario (o resume). Durante una
  /// ventana corta de gracia el buffer del seek NO se cuenta como stall del
  /// servidor: se da chance al servidor estable de recuperarse en la nueva
  /// posición en vez de cambiar de servidor.
  DateTime? _lastSeekAt;
  static const Duration _seekGraceWindow = Duration(seconds: 10);

  // Ripple doble toque ±10s + coalescencia de seek rápido en TV (evita
  // vaciar MediaCodec en cada pulsación de D-Pad Right/Left).
  int _seekRippleDir = 0;
  int _seekRippleAccum = 0;
  Timer? _seekRippleTimer;
  Timer? _tvSeekCommitTimer;
  Duration? _tvPendingSeekTarget;
  int _tvSeekBurstCount = 0;
  DateTime? _tvLastSeekStepAt;

  // Gestos brillo / volumen + arrastre suave de barra de progreso
  bool _draggingBrightness = false;
  bool _draggingVolume = false;
  double _brightnessVal = 0.6;
  double _volumeVal = 1.0;
  double? _scrubbingMs;
  double? _scrubOriginMs;

  // Motor independiente de miniaturas al arrastrar (scrubbing preview):
  // extrae fotogramas 280px en un decoder software aislado SIN tocar ni
  // vaciar jamás el buffer del reproductor principal.
  late final ScrubThumbnailEngine _scrubThumbEngine = ScrubThumbnailEngine(
    enabled: !TvModeService.instance.isTv,
  );
  Uint8List? _scrubThumbBytes;
  double? _scrubThumbMs;
  int? _scrubThumbAtMs;
  int _scrubSessionGen = 0;
  // El video queda EN PAUSA durante todo el arrastre del scrubber y se reanuda
  // al soltar (solo si estaba reproduciendo antes de tocar la barra).
  bool _wasPlayingBeforeScrub = false;
  int _initialSeekAttempts = 0;
  // Control universal anti-reinicio-a-0 al adelantar/soltar en series y cine:
  // serializa `seek -> play`, conserva el destino real si ocurre failover o
  // reconexión FFmpeg a byte 0, y evita rebotes visuales de la barra.
  int _seekOpGen = 0;
  Duration? _lastRequestedSeekTarget;
  DateTime? _lastRequestedSeekAt;
  Duration? _pendingVisualSeekTarget;
  DateTime? _pendingVisualSeekUntil;

  // Subtítulos Pro: desfase (s), tamaño y color aplicados en tiempo real
  double _subDelaySec = 0.0;
  double _subScale = 1.0;
  Color _subColor = Colors.white;

  // Maratón Series / Anime + Omitir Intro Inteligente + Proxy local 127.0.0.1
  bool _introSkipped = false;
  List<SmartSkipSegment> _smartSkipSegments = const [];
  final Set<SkipSegmentKind> _skippedKinds = {};
  final ValueNotifier<SmartSkipSegment?> _activeSkipSegmentNotifier =
      ValueNotifier<SmartSkipSegment?>(null);
  int _smartSkipReqId = 0;
  double? _manualSkipStartSec;
  Timer? _manualLearnTimer;
  bool _suppressWatchPartySync = false;
  Timer? _watchPartyKeepaliveTimer;
  bool _nextOverlayVisible = false;
  bool _nextOverlayDismissed = false;
  int _nextCountdown = 5;
  Timer? _nextCountdownTimer;
  Timer? _preloadTriggerTimer;
  String? _activeProxySessionId;
  bool _preloadScheduledForCurrent = false;

  bool get _hasEpisodes =>
      widget.episodeList != null && widget.episodeList!.isNotEmpty;

  bool get _hasNextEpisode =>
      _hasEpisodes && _episodeIndex < widget.episodeList!.length - 1;

  bool get _hasChannels =>
      widget.channelList != null && widget.channelList!.isNotEmpty;

  bool _playerReady = false;
  bool _lastAudioNormalize = false;
  bool _lastSpatialAudio = false;

  bool get _isLiveChannelMode =>
      _hasChannels && !widget.isVod && widget.vodItem == null && !_hasEpisodes;

  bool get _isVodMode =>
      !_isLiveChannelMode &&
      (widget.isVod ||
          widget.vodItem != null ||
          _hasEpisodes ||
          (_playerReady && _player.state.duration > Duration.zero));

  /// Solo mostramos controles centrales cuando el video realmente está activo
  /// y NO hay error ni resolución en curso (cero colisión de overlays).
  bool get _canShowCenterPlaybackControls =>
      _error == null && !_resolving && _hasVideo;

  double _sessionWatchedSec = 0;
  bool _sessionTasteFlushed = false;
  String _activeAudioLang = '';

  String get _desiredSessionAudioLang =>
      AudioLanguagePriority.resolveDesiredAudioLang(
        activeSessionLang: _activeAudioLang,
        preferActiveSession: _activeAudioLang.isNotEmpty,
      );

  /// Idioma efectivo actual (servidor activo -> sesión -> preferencia).
  String get _effectiveCurrentAudioLang {
    if (_current >= 0 && _current < _activePlayables.length) {
      final norm = AudioLanguagePriority.normalizeLanguage(
        _activePlayables[_current].label,
      );
      if (norm.isNotEmpty) return norm;
    }
    return _desiredSessionAudioLang;
  }

  static Map<String, String> _probeHeadersOf(Playable p) {
    if (p.headers.isEmpty) return const {};
    return Map<String, String>.of(p.headers)
      ..remove(YoutubeDirectResolver.kExternalAudioHeader);
  }

  @override
  void initState() {
    super.initState();
    _activeTitle = widget.title;
    _activeSubtitle = widget.subtitle;
    if (widget.initialAudioLang != null &&
        widget.initialAudioLang!.trim().isNotEmpty) {
      final norm =
          AudioLanguagePriority.normalizeLanguage(widget.initialAudioLang!);
      if (norm.isNotEmpty) _activeAudioLang = norm;
    }
    _activePlayables = _prioritizePlayablesByAudio(widget.playables);
    _episodeIndex = widget.initialEpisodeIndex;
    // AVISA a TV en Vivo para que destruya su reproductor: en las TV Box de
    // 2 GB sólo hay un decodificador MediaCodec libre y si el de TV lo retiene
    // la película cae a decodificación por software (se ve trabada).
    FullscreenPlaybackCoordinator.instance.begin();
    _channelIndex = widget.initialChannelIndex;

    final settings = AppSettingsService.instance;
    _createPlayerInstance(settings, forceSoftwareFallback: false);
    if (_isVodMode) {
      WatchPartyService.instance.addListener(_onWatchPartyChanged);
      _watchPartyKeepaliveTimer = Timer.periodic(
        const Duration(seconds: 6),
        (_) {
          if (mounted &&
              _hasVideo &&
              WatchPartyService.instance.isHost &&
              _isPlaying) {
            _publishWatchPartyState();
          }
        },
      );
    }
    _lastAudioNormalize = settings.audioNormalize;
    _lastSpatialAudio = settings.spatialAudio;
    settings.addListener(_onAudioSettingsChanged);
    unawaited(
      SpatialAudioService.instance.refresh().then((_) {
        if (mounted && AppSettingsService.instance.spatialAudio) {
          _configureSmoothMpv(AppSettingsService.instance);
        }
      }),
    );
    NetworkConfigService.instance.addTransportHandoffListener(
      _onNetworkTransportHandoff,
    );

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    DeviceControlService.setKeepScreenOn(true);
    DeviceControlService.setPipEnabled(!TvModeService.instance.isTv);
    DeviceControlService.setMediaActionHandler(_handleNativeMediaAction);
    if (_isLiveChannelMode) {
      unawaited(EpgService.instance.syncIfStale());
    }
    DeviceControlService.getBrightness().then((b) {
      if (mounted) _brightnessVal = b;
    });

    if (TvModeService.instance.isTv) {
      // En Smart TV arrancamos en pantalla completa limpia (sin iconos encima)
      _showControls = false;
      TvRemoteService.instance.registerActivePlayerHandler(
        _handleRemoteCommand,
        exclusiveDpad: true,
      );
      unawaited(_syncRemoteTvState());
    } else {
      // En celular: si la TV estaba reproduciendo, la detenemos de inmediato para evitar sonido duplicado
      if (TvRemoteService.instance.isTvOnline) {
        unawaited(TvRemoteService.instance.sendStop());
      }
    }

    _subs.add(SleepTimerService.instance.onExpired.listen((reason) {
      if (!mounted) return;
      _cancelNextEpisodeCountdown();
      _player.pause();
      _showHudToast(reason);
    }));

    _progressSaveTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) {
        // Guardado silencioso durante reproducción: persiste en disco sin
        // disparar rebuilds de HomeTab ni re-ranking síncrono de XuperService
        // (que congelaban el hilo UI/video ~3s cada 15s en Smart TV).
        unawaited(_saveCurrentProgress(notifyListeners: false));
        if (TvModeService.instance.isTv) {
          unawaited(_syncRemoteTvState());
        }
        if (_isPlaying && _hasVideo) {
          _sessionWatchedSec += 15;
          if (_activeAudioLang.isEmpty &&
              _current >= 0 &&
              _current < _activePlayables.length) {
            final detected = AudioLanguagePriority.normalizeLanguage(
              _activePlayables[_current].label,
            );
            if (detected.isNotEmpty) _activeAudioLang = detected;
          }
          final item = widget.vodItem;
          final cat = item != null
              ? (item.isAnime
                  ? 'Anime'
                  : (item.isSeries ? 'Series' : 'Películas'))
              : 'TV en Vivo';
          final safeChannelId = (_hasChannels &&
                  _channelIndex >= 0 &&
                  _channelIndex < widget.channelList!.length)
              ? widget.channelList![_channelIndex].id
              : _activeTitle;
          InutilTvWrappedService.instance.recordWatchDelta(
            id: item?.id ?? safeChannelId,
            title: _activeTitle,
            category: cat,
            posterUrl: widget.posterUrl,
            deltaSeconds: 15,
          );
        }
      },
    );

    if (_hasEpisodes && _activePlayables.isEmpty) {
      _playEpisode(_episodeIndex, applyInitialSeek: true);
    } else if (_hasEpisodes && widget.vodItem != null) {
      _startEpisodeCheckingVaultFirst();
    } else if (widget.vodItem != null) {
      _startMovieCheckingVaultFirst();
    } else if (_activePlayables.isNotEmpty) {
      _play(0);
    } else if (_hasChannels) {
      _playChannelAt(_channelIndex);
    } else {
      _error = 'No hay enlaces disponibles para este título.';
      _buffering = false;
    }

    _resetHideTimer();
  }

  void _createPlayerInstance(
    AppSettingsService settings, {
    required bool forceSoftwareFallback,
  }) {
    final isTv = TvModeService.instance.isTv;
    final cfg = PlayerScreen.resolveVideoControllerConfig(
      isTv: isTv,
      hwAcceleration: settings.hwAcceleration,
      forceSoftwareFallback: forceSoftwareFallback,
    );
    _usingZeroCopyTv = isTv && cfg.vo == 'mediacodec_embed';
    _mpvProxyApplied = null;
    _player = Player(
      configuration: PlayerConfiguration(
        logLevel: MPVLogLevel.warn,
        // En TV Box de 2 GB RAM (ej. Onn 4K) mantiene memoria estable sin swap.
        bufferSize: isTv ? 16 * 1024 * 1024 : settings.bufferSizeBytes,
        protocolWhitelist: const [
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
    _playerReady = true;
    _controller = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        // En Smart TV / TV Box usa decodificación y renderizado directo en
        // hardware (`vo=mediacodec_embed` + `hwdec=mediacodec`, zero-copy sobre
        // SurfaceTexture OpenGLES en MainActivity) para mantener 1080p/4K a
        // ~5% CPU sin los bloqueos de ImageReader/Vulkan ni el cuello de CPU
        // de `mediacodec-copy` (~91% CPU en ARMv7). Si el decodificador de
        // hardware se cuelga, conmuta automáticamente a `vo=gpu` + `hwdec=no`.
        vo: cfg.vo,
        hwdec: cfg.hwdec,
        enableHardwareAcceleration: cfg.enableHardwareAcceleration,
        androidAttachSurfaceAfterVideoParameters: false,
      ),
    );
    _configureSmoothMpv(settings);
    _bindPlayerStreams();
  }

  Future<void> _disposePlayerSafely(
    Player p, {
    required bool wasZeroCopyTv,
    required bool notifyCoordinatorEnd,
  }) async {
    try {
      await p.stop().timeout(const Duration(seconds: 2));
      await p.dispose().timeout(const Duration(seconds: 2));
    } on TimeoutException {
      if (wasZeroCopyTv) {
        PlayerScreen._tvZeroCopyPoisoned = true;
        debugPrint(
          '[PlayerScreen] mediacodec_embed tardó >2s al liberar; '
          'activando modo seguro (vo=gpu/sw) para próximas reproducciones',
        );
      }
    } catch (_) {
    } finally {
      if (notifyCoordinatorEnd) {
        FullscreenPlaybackCoordinator.instance.end();
      }
    }
  }

  /// Auto-recuperación en caliente si `vo=mediacodec_embed` (Amlogic MediaCodec)
  /// se cuelga en `_player.open()` o no puede decodificar un flujo específico:
  /// destruye la instancia colgada con timeout acotado y recrea el reproductor
  /// en modo seguro (`vo=gpu` + `hwdec=no`) reintentando el mismo flujo.
  ///
  /// [poisonProcessWide] sólo debe ser `true` cuando el hardware MediaCodec se
  /// bloqueó de verdad (timeout en `_player.open()` o `dispose()`), para no
  /// degradar futuras reproducciones sanas por un solo servidor lento o raro.
  void _recoverFromDeadlockedTvCodec(
    int index, {
    required bool poisonProcessWide,
  }) {
    if (!mounted) return;
    if (poisonProcessWide) {
      PlayerScreen._tvZeroCopyPoisoned = true;
    }
    _didCodecFallbackForCurrent = true;
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _scrubThumbEngine.cancelPending();
    _scrubSessionGen++;
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();

    final oldPlayer = _player;
    final wasZeroCopy = _usingZeroCopyTv;
    unawaited(
      _disposePlayerSafely(
        oldPlayer,
        wasZeroCopyTv: wasZeroCopy,
        notifyCoordinatorEnd: false,
      ),
    );

    _createPlayerInstance(
      AppSettingsService.instance,
      forceSoftwareFallback: true,
    );
    _tried.remove(index);
    setState(() {
      _buffering = true;
      _hasVideo = false;
      _error = null;
      _statusMessage = 'Optimizando decodificador de TV...';
    });
    unawaited(_play(index));
  }

  /// Configura libmpv para reproducción fluida sin tirones en red y offline.
  void _onNetworkTransportHandoff(
    NetworkTransport from,
    NetworkTransport to,
  ) {
    if (!mounted) return;
    // Ajusta al vuelo buffer/timeouts de libmpv al cambiar Wi-Fi ↔ Datos móviles
    // sin cortar jamás la reproducción en curso.
    _configureSmoothMpv(AppSettingsService.instance);
    if (_hasVideo &&
        _buffering &&
        _isPlaying &&
        !_resolving &&
        _error == null) {
      _armMidPlaybackRebufferWatchdog();
    }
  }

  void _onAudioSettingsChanged() {
    if (!mounted || !_playerReady) return;
    final settings = AppSettingsService.instance;
    if (settings.audioNormalize == _lastAudioNormalize &&
        settings.spatialAudio == _lastSpatialAudio) {
      return;
    }
    _lastAudioNormalize = settings.audioNormalize;
    _lastSpatialAudio = settings.spatialAudio;
    _configureSmoothMpv(settings);
  }

  void _configureSmoothMpv(AppSettingsService settings) {
    if (_player.platform is! NativePlayer) return;
    final np = _player.platform as NativePlayer;
    final isVod = widget.isVod || widget.vodItem != null || _hasEpisodes;
    final isTv = TvModeService.instance.isTv;
    final props = PlaybackQualityAndTiming.buildMpvProps(
      isCellular: NetworkConfigService.instance.isCellular,
      isTv: isTv,
      isVod: isVod,
      ultraBuffer: settings.ultraBuffer,
      audioNormalize: settings.audioNormalize,
      spatialAudio: isVod && !isTv && settings.spatialAudio,
      hardwareSpatialActive: SpatialAudioService.instance.status.active,
    );
    // Redes con proxy obligatorio (empresas, hoteles, aeropuertos): libmpv no
    // usa el proxy del sistema, hay que decírselo explícitamente.
    final proxyUrl = NetworkConfigService.instance.mpvProxyUrl;
    if (proxyUrl != null) {
      props['proxy-url'] = proxyUrl;
      _mpvProxyApplied = proxyUrl;
    }
    for (final e in props.entries) {
      try {
        np.setProperty(e.key, e.value);
      } catch (_) {
        try {
          np.command(['set_option', e.key, e.value]);
        } catch (_) {}
      }
    }
  }

  /// Último `proxy-url` enviado a libmpv, para no reescribirlo en cada apertura.
  String? _mpvProxyApplied;

  /// Proxy para libmpv según la URL que se va a abrir.
  ///
  /// `proxy-url` se aplica a TODAS las peticiones de libmpv, incluidas las de
  /// `127.0.0.1`. Si el video pasa por nuestro proxy local y la red tiene proxy
  /// obligatorio, libmpv le mandaría la URL de loopback al proxy corporativo,
  /// que no puede ver el teléfono, y la reproducción se caería. Por eso cada
  /// apertura fija el valor que le toca a esa URL concreta.
  Future<void> _applyMpvProxyForUrl(String url) async {
    if (_player.platform is! NativePlayer) return;
    final np = _player.platform as NativePlayer;
    final desired = NetworkConfigService.mpvProxyForUrl(url) ?? '';
    if (desired == _mpvProxyApplied) return;
    _mpvProxyApplied = desired;
    try {
      np.setProperty('proxy-url', desired);
    } catch (_) {
      try {
        np.command(['set_option', 'proxy-url', desired]);
      } catch (_) {}
    }
  }

  void _bindPlayerStreams() {
    _subs.add(_player.stream.buffering.listen((b) {
      if (!mounted) return;
      if (_buffering != b) {
        setState(() => _buffering = b);
      }
      if (!b) {
        _rebufferTimer?.cancel();
      } else if (_hasVideo && _isPlaying && !_resolving && _error == null) {
        _armMidPlaybackRebufferWatchdog();
      }
    }));

    _subs.add(_player.stream.playing.listen((p) {
      if (!mounted || _isPlaying == p) return;
      setState(() => _isPlaying = p);
      if (!p) {
        _rebufferTimer?.cancel();
        if (_hasVideo) {
          unawaited(_saveCurrentProgress(notifyListeners: true));
        }
      } else if (_hasVideo && _buffering && !_resolving && _error == null) {
        _armMidPlaybackRebufferWatchdog();
      }
      if (_hasVideo &&
          !_suppressWatchPartySync &&
          WatchPartyService.instance.isHost) {
        _publishWatchPartyState(force: true);
      }
      _syncNativeMediaSession(isPlaying: p);
      // IMPORTANTE: JAMÁS marcamos _hasVideo = true con un timer ciego.
      // Esperamos fotogramas reales (videoParams) o avance real (position > 600ms).
    }));

    _subs.add(_player.stream.videoParams.listen((vp) {
      if (!mounted) return;
      final w = vp.w ?? 0;
      final h = vp.h ?? 0;
      if (w > 0 && h > 0) {
        final firstFrame = !_hasVideo;
        final videoBadge = PlaybackQualityAndTiming.formatDecodedVideoBadge(
          width: w,
          height: h,
          colormatrix: vp.colormatrix,
          gamma: vp.gamma,
          primaries: vp.primaries,
        );
        final audioBadge = PlaybackQualityAndTiming.formatDecodedAudioBadge(
          codec: _player.state.track.audio.codec,
          channelCount: _player.state.audioParams.channelCount,
        );
        final label = audioBadge.isNotEmpty && videoBadge.isNotEmpty
            ? '$videoBadge · $audioBadge'
            : videoBadge;
        if (!_timingLoggedForCurrent) {
          _timingLoggedForCurrent = true;
          final loadMs = _loadSw.isRunning ? _loadSw.elapsedMilliseconds : 0;
          final totalMs = _switchTotalSw.isRunning
              ? _switchTotalSw.elapsedMilliseconds
              : (_lastResolveMs + loadMs);
          _loadSw.stop();
          _switchTotalSw.stop();
          PlaybackQualityAndTiming.emitTimingLog(
            resolveMs: _lastResolveMs,
            loadMs: loadMs,
            totalMs: totalMs,
            src: _activeTimingSrc,
          );
        }
        setState(() {
          _hasVideo = true;
          _buffering = false;
          _error = null;
          _detectedQuality = label;
          if (firstFrame && TvModeService.instance.isTv) {
            _showControls = false;
          }
        });
        _stallTimer?.cancel();
        if (firstFrame) {
          _onVideoReady();
        }
        _tryInitialSeek();
        _scheduleNextEpisodePreload();
      }
    }));

    _subs.add(_player.stream.position.listen((pos) {
      if (!mounted) return;
      if (pos > const Duration(milliseconds: 600) && !_hasVideo) {
        if (!_timingLoggedForCurrent) {
          _timingLoggedForCurrent = true;
          final loadMs = _loadSw.isRunning ? _loadSw.elapsedMilliseconds : 0;
          final totalMs = _switchTotalSw.isRunning
              ? _switchTotalSw.elapsedMilliseconds
              : (_lastResolveMs + loadMs);
          _loadSw.stop();
          _switchTotalSw.stop();
          PlaybackQualityAndTiming.emitTimingLog(
            resolveMs: _lastResolveMs,
            loadMs: loadMs,
            totalMs: totalMs,
            src: _activeTimingSrc,
          );
        }
        setState(() {
          _hasVideo = true;
          _buffering = false;
          _error = null;
          if (TvModeService.instance.isTv) {
            _showControls = false;
          }
        });
        _stallTimer?.cancel();
        _onVideoReady();
        _tryInitialSeek();
        _scheduleNextEpisodePreload();
      }

      if (_hasNextEpisode &&
          !_nextOverlayVisible &&
          !_nextOverlayDismissed &&
          AppSettingsService.instance.autoNextEpisode) {
        final dur = _player.state.duration;
        if (dur > const Duration(minutes: 2)) {
          final remaining = dur - pos;
          if (remaining <= const Duration(seconds: 25) &&
              remaining > const Duration(seconds: 2)) {
            _startNextEpisodeCountdown(seconds: 10);
          }
        }
      }

      _updateActiveSmartSkipForPosition(pos);
    }));

    _subs.add(_player.stream.completed.listen((done) {
      if (!mounted || !done) return;
      // Evita falsos completados cuando un servidor muere/cierra en 0 s sin
      // metadata real de duración (nunca marcar visto ni borrar descarga offline).
      final dur = _player.state.duration;
      final genuineCompletion = _hasVideo &&
          (dur > const Duration(seconds: 25) || _sessionWatchedSec >= 20);
      if (!genuineCompletion) return;
      _saveCurrentProgress(forceCompleted: true);
      final item = widget.vodItem;
      if (item != null) {
        final ep = (_hasEpisodes &&
                _episodeIndex >= 0 &&
                _episodeIndex < widget.episodeList!.length)
            ? widget.episodeList![_episodeIndex]
            : null;
        unawaited(
          OfflineVaultService.instance.onPlaybackCompleted(
            itemId: item.id,
            isSeries: _hasEpisodes,
            seasonNumber: ep?.seasonNumber ?? 1,
            episodeNumber: ep?.episodeNumber ?? 1,
          ),
        );
      }
      if (SleepTimerService.instance.consumeEndOfEpisodeIfArmed()) {
        _player.pause();
        return;
      }
      if (_hasNextEpisode && AppSettingsService.instance.autoNextEpisode) {
        _startNextEpisodeCountdown(seconds: 5);
      }
    }));

    _subs.add(_player.stream.error.listen((msg) {
      if (!mounted || _resolving) return;
      if (_benignError(msg)) return;
      ErrorTelemetryService.instance.recordError(
        category: 'mpv_playback',
        error: msg,
      );
      _failoverOrShowError('Error de transmisión');
    }));

    _subs.add(_player.stream.log.listen((entry) {
      if (entry.level == 'error' ||
          entry.level == 'fatal' ||
          (entry.level == 'warn' &&
              (entry.prefix.contains('vo') ||
                  entry.prefix.contains('vd') ||
                  entry.prefix.contains('ffmpeg') ||
                  entry.prefix.contains('cplayer')))) {
        debugPrint('[mpv/${entry.prefix}/${entry.level}] ${entry.text}');
      }
      if (mounted &&
          _isVodMode &&
          !widget.isTrailer &&
          !_resolving &&
          PlayerScreen.isDeadHlsSeekLog(entry.text)) {
        unawaited(_recoverFromDeadSeekDemuxer());
      }
    }));
  }

  Future<void> _saveCurrentProgress({
    bool forceCompleted = false,
    bool notifyListeners = true,
  }) async {
    if (widget.isPrivate) return;
    final item = widget.vodItem;
    if (item == null) return;
    final pos = _player.state.position.inSeconds.toDouble();
    final dur = _player.state.duration.inSeconds.toDouble();
    if (!forceCompleted && pos < 5) return;

    final ep = (_hasEpisodes &&
            _episodeIndex >= 0 &&
            _episodeIndex < widget.episodeList!.length)
        ? widget.episodeList![_episodeIndex]
        : null;
    final effectiveDur = forceCompleted
        ? (dur > 0 ? dur : (pos > 0 ? pos : 100.0))
        : (dur > 0 ? dur : (pos + 60));
    final effectivePos = forceCompleted ? effectiveDur : pos;
    await WatchHistory().record(
      item,
      seasonNumber: ep?.seasonNumber ?? 1,
      episodeNumber: ep?.episodeNumber ?? 1,
      episodeTitle: ep?.title ?? '',
      positionSec: effectivePos,
      durationSec: effectiveDur,
      seriesCompleted: forceCompleted && item.isSeries && !_hasNextEpisode,
      notify: notifyListeners,
    );
    if (TvModeService.instance.isTv && !forceCompleted && pos >= 10) {
      unawaited(
        DeviceControlService.publishTvWatchNext(
          internalId: item.id,
          title: item.title,
          subtitle: ep != null
              ? 'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} ${ep.title}'
              : item.genre,
          posterUrl: item.poster,
          positionMs: (pos * 1000).round(),
          durationMs: ((dur > 0 ? dur : (pos + 60)) * 1000).round(),
          isEpisode: _hasEpisodes,
        ),
      );
    }
    if (forceCompleted) {
      _flushTasteSession(completed: true);
    }
  }

  void _handleNativeMediaAction(String action) {
    if (!mounted) return;
    switch (action) {
      case 'play':
        _player.play();
        break;
      case 'pause':
      case 'stop':
        _player.pause();
        break;
      case 'toggle':
        _player.playOrPause();
        break;
      case 'next':
        if (_hasNextEpisode) {
          _playEpisode(_episodeIndex + 1);
        } else if (_hasChannels) {
          _playChannelAt((_channelIndex + 1) % widget.channelList!.length);
        }
        break;
      case 'prev':
        if (_hasEpisodes && _episodeIndex > 0) {
          _playEpisode(_episodeIndex - 1);
        } else if (_hasChannels) {
          final len = widget.channelList!.length;
          _playChannelAt((_channelIndex - 1 + len) % len);
        }
        break;
    }
  }

  void _syncNativeMediaSession({bool? isPlaying}) {
    unawaited(
      DeviceControlService.updateMediaSession(
        active: true,
        title: widget.isPrivate
            ? 'Inutix TV'
            : (_activeTitle.isNotEmpty ? _activeTitle : 'Inutix TV'),
        subtitle: widget.isPrivate ? 'Reproducción' : _activeSubtitle,
        isPlaying: isPlaying ?? _isPlaying,
        positionMs: _player.state.position.inMilliseconds,
        durationMs: _player.state.duration.inMilliseconds,
      ),
    );
  }

  void _applySubtitleDelay(double delaySec) {
    final clamped = (delaySec.clamp(-15.0, 15.0) * 10).round() / 10.0;
    setState(() => _subDelaySec = clamped);
    final np = _player.platform;
    if (np is NativePlayer) {
      unawaited(np.setProperty('sub-delay', clamped.toStringAsFixed(1)));
    }
    _showHudToast(
      clamped == 0
          ? 'Subtítulos sincronizados (0.0s)'
          : 'Desfase subtítulos: ${clamped > 0 ? "+" : ""}${clamped.toStringAsFixed(1)}s',
    );
  }

  void _applySubtitleStyle({double? scale, Color? color}) {
    setState(() {
      if (scale != null) _subScale = scale.clamp(0.75, 1.5);
      if (color != null) _subColor = color;
    });
    final np = _player.platform;
    if (np is NativePlayer && scale != null) {
      unawaited(np.setProperty('sub-scale', _subScale.toStringAsFixed(2)));
    }
  }

  void _applyState(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  @override
  void dispose() {
    _scrubSessionGen++;
    unawaited(_scrubThumbEngine.dispose());
    _saveCurrentProgress();
    _flushTasteSession(completed: false);
    // Cierre de sesión (stop del último playback): momento de mandar el acumulado
    // del día al relay. El servicio garantiza una sola escritura por día, así que
    // los cierres extra son no-ops y no añaden timers ni polls.
    unawaited(TvDailyUsageService.instance.flush());
    _hideTimer?.cancel();
    _tvSeekBarTimer?.cancel();
    _tvLiveBannerTimer?.cancel();
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _smartSkipDeferred.cancel();
    _subtitleDeferred.cancel();
    AppSettingsService.instance.removeListener(_onAudioSettingsChanged);
    NetworkConfigService.instance.removeTransportHandoffListener(
      _onNetworkTransportHandoff,
    );
    _hudToastTimer?.cancel();
    _seekRippleTimer?.cancel();
    _tvSeekCommitTimer?.cancel();
    _manualLearnTimer?.cancel();
    _watchPartyKeepaliveTimer?.cancel();
    WatchPartyService.instance.removeListener(_onWatchPartyChanged);
    _activeSkipSegmentNotifier.dispose();
    _nextCountdownTimer?.cancel();
    _preloadTriggerTimer?.cancel();
    _progressSaveTimer?.cancel();
    NextEpisodePreloader.instance.cancel();
    if (_activeProxySessionId != null) {
      HlsStreamProxy.instance.releaseSession(_activeProxySessionId);
      _activeProxySessionId = null;
    }
    for (final s in _subs) {
      s.cancel();
    }
    _focusNode.dispose();
    _playPauseFocusNode.dispose();
    _scrubberFocusNode.dispose();
    if (TvModeService.instance.isTv) {
      // Solo desregistra si el handler sigue siendo el suyo: cuando el celular
      // lanza contenido, este dispose llega después del initState del
      // reproductor nuevo y le robaba el control remoto (stop/pausa/volumen).
      TvRemoteService.instance.unregisterActivePlayerHandler(
        _handleRemoteCommand,
      );
      unawaited(TvRemoteService.instance.clearTvPlayback());
    }
    DeviceControlService.setKeepScreenOn(false);
    DeviceControlService.setPipEnabled(false);
    DeviceControlService.setMediaActionHandler(null);
    unawaited(DeviceControlService.updateMediaSession(active: false));
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (!TvModeService.instance.isTv) {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
    _playGeneration++;
    final p = _player;
    final wasZeroCopy = _usingZeroCopyTv;
    Future.microtask(() async {
      await _disposePlayerSafely(
        p,
        wasZeroCopyTv: wasZeroCopy,
        notifyCoordinatorEnd: true,
      );
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final isTv = TvModeService.of(context);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (isTv && _tvChannelDrawerOpen) {
          setState(() => _tvChannelDrawerOpen = false);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _focusNode.requestFocus();
          });
          return;
        }
        if (isTv && _showControls && _error == null && !_resolving) {
          _setShowControls(false);
          return;
        }
        Navigator.of(context).pop(
          _hasChannels ? widget.channelList![_channelIndex] : null,
        );
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focusNode,
          autofocus: true,
          onKeyEvent: (node, ev) {
            final isDown = ev is KeyDownEvent;
            final isRepeat = ev is KeyRepeatEvent;
            if (!isDown && !isRepeat) return KeyEventResult.ignored;
            final key = ev.logicalKey;

            // Mini-guía de canales abierta en TV
            if (_tvChannelDrawerOpen) {
              if (isDown &&
                  (key == LogicalKeyboardKey.arrowRight ||
                      key == LogicalKeyboardKey.escape ||
                      key == LogicalKeyboardKey.goBack)) {
                setState(() => _tvChannelDrawerOpen = false);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _focusNode.requestFocus();
                });
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            }

            // Teclas multimedia dedicadas de controles Android TV / Onn
            if (isDown &&
                (key == LogicalKeyboardKey.mediaPlayPause ||
                    key == LogicalKeyboardKey.space)) {
              _player.playOrPause();
              if (!_showControls) {
                if (_isVodMode) {
                  _setShowControls(true);
                } else {
                  _showHudToast(
                    _player.state.playing ? 'Pausa' : 'Reproduciendo',
                  );
                }
              } else {
                _resetHideTimer();
              }
              return KeyEventResult.handled;
            }
            if (isDown && key == LogicalKeyboardKey.mediaPlay) {
              _player.play();
              _resetHideTimer();
              return KeyEventResult.handled;
            }
            if (isDown && key == LogicalKeyboardKey.mediaPause) {
              _player.pause();
              if (!_showControls && _isVodMode) _setShowControls(true);
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.mediaFastForward) {
              _seekRelative(10, showMinimalTvBar: isTv);
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.mediaRewind) {
              _seekRelative(-10, showMinimalTvBar: isTv);
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.channelUp && _hasChannels) {
              final next = (_channelIndex + 1) % widget.channelList!.length;
              _playChannelAt(next);
              if (isTv) _showTvLiveBanner();
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.channelDown && _hasChannels) {
              final len = widget.channelList!.length;
              final prev = (_channelIndex - 1 + len) % len;
              _playChannelAt(prev);
              if (isTv) _showTvLiveBanner();
              return KeyEventResult.handled;
            }

            // Con controles completos visibles: navegar botones con D-pad
            if (_showControls) {
              if (isDown &&
                  (key == LogicalKeyboardKey.escape ||
                      key == LogicalKeyboardKey.goBack)) {
                _setShowControls(false);
                return KeyEventResult.handled;
              }
              _resetHideTimer();
              return KeyEventResult.ignored;
            }

            // Con controles ocultos (pantalla completa pura sin iconos):
            if (_isLiveChannelMode) {
              if (key == LogicalKeyboardKey.arrowDown) {
                final next = (_channelIndex + 1) % widget.channelList!.length;
                _playChannelAt(next);
                _showTvLiveBanner();
                return KeyEventResult.handled;
              }
              if (key == LogicalKeyboardKey.arrowUp) {
                final len = widget.channelList!.length;
                final prev = (_channelIndex - 1 + len) % len;
                _playChannelAt(prev);
                _showTvLiveBanner();
                return KeyEventResult.handled;
              }
              if (isRepeat) return KeyEventResult.handled;
              if (key == LogicalKeyboardKey.select ||
                  key == LogicalKeyboardKey.enter ||
                  key == LogicalKeyboardKey.numpadEnter ||
                  key == LogicalKeyboardKey.arrowLeft) {
                setState(() {
                  _tvChannelDrawerOpen = true;
                  _tvLiveBannerVisible = false;
                });
                return KeyEventResult.handled;
              }
              if (key == LogicalKeyboardKey.arrowRight) {
                _cycleAspectFit();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            }

            // VOD (Películas / Series / Anime) en pantalla completa pura:
            // ◀ / ▶ (pulsación simple o mantenida) adelanta/atrasa ±10s con barra limpia
            if (key == LogicalKeyboardKey.arrowRight) {
              _seekRelative(10, showMinimalTvBar: isTv);
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.arrowLeft) {
              _seekRelative(-10, showMinimalTvBar: isTv);
              return KeyEventResult.handled;
            }
            if (isRepeat) return KeyEventResult.handled;

            if (key == LogicalKeyboardKey.select ||
                key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.numpadEnter) {
              if (_tvPendingSeekTarget != null) {
                _commitPendingSeekNow();
                return KeyEventResult.handled;
              }
              if (_canShowCenterPlaybackControls) {
                _player.playOrPause();
              }
              _setShowControls(true);
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.arrowUp ||
                key == LogicalKeyboardKey.arrowDown) {
              _setShowControls(true);
              return KeyEventResult.handled;
            }

            return KeyEventResult.ignored;
          },
          child: ValueListenableBuilder<bool>(
            valueListenable: DeviceControlService.inPipMode,
            builder: (context, inPip, _) => Stack(
              fit: StackFit.expand,
              children: [
                // 1. Lienzo de video real aislado en RepaintBoundary
                RepaintBoundary(
                  child: Center(
                    child: Video(
                      key: ValueKey(_controller),
                      controller: _controller,
                      fit: _fit,
                      controls: NoVideoControls,
                      subtitleViewConfiguration: SubtitleViewConfiguration(
                        style: TextStyle(
                          color: _subColor,
                          fontSize: (18 * _subScale).clamp(13.0, 28.0),
                          fontWeight: FontWeight.w600,
                          shadows: const [
                            Shadow(
                              color: Colors.black,
                              blurRadius: 8,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                        padding: EdgeInsets.fromLTRB(
                          24,
                          0,
                          24,
                          inPip ? 10 : 34,
                        ),
                      ),
                    ),
                  ),
                ),

                if (!inPip) ...[
                  // 1b. Capa estacional acotada al tercio superior del reproductor
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: MediaQuery.sizeOf(context).height / 3,
                    child: IgnorePointer(
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          AppSettingsService.instance,
                          DeviceTimeZoneResolver.instance,
                          AppRemoteConfigService.instance,
                        ]),
                        builder: (_, __) {
                          if (!AppRemoteConfigService
                                  .instance
                                  .featureFlags
                                  .playerSeasonalOverlayEnabled ||
                              !AppRemoteConfigService
                                  .instance.seasonal.enabled) {
                            return const SizedBox.shrink();
                          }
                          final userZoneSpec = DeviceTimeZoneResolver.instance
                              .currentOrFallback(
                                countryCode: detectDeviceCountryCode(),
                              )
                              .spec;
                          final seasonalTheme = resolveActiveSeasonalTheme(
                            AppSettingsService.instance.seasonalEffectMode,
                            userZoneSpec: userZoneSpec,
                          );
                          if (seasonalTheme == ActiveSeasonalTheme.none) {
                            return const SizedBox.shrink();
                          }
                          return InutixSeasonalOverlay(
                            key: const ValueKey('player-top-seasonal-overlay'),
                            theme: seasonalTheme,
                            variant: SeasonalSurfaceVariant.playerTop,
                            userZoneSpec: userZoneSpec,
                          );
                        },
                      ),
                    ),
                  ),

                  // 2. Capa táctil de gestos (tap / doble tap ±10s / brillo & volumen)
                  if (_error == null) _buildGestureLayer(),

                  // 3. Ripple doble toque ±10s
                  if (_seekRippleDir != 0) _buildSeekRippleOverlay(),

                  // 4. Indicador vertical brillo / volumen
                  if (_draggingBrightness || _draggingVolume)
                    _buildVerticalGaugeOverlay(accent),

                  // 5. Pantalla de carga cinematográfica limpia (póster difuminado + estado real)
                  if (_error == null && (_resolving || !_hasVideo))
                    _buildLoadingOverlay(accent),

                  // 6. Spinner sutil de re-buffering mientras ya hay video
                  //    (oculto durante el scrub para no tapar el fotograma).
                  if (_error == null &&
                      _hasVideo &&
                      _buffering &&
                      !_resolving &&
                      _scrubbingMs == null)
                    const Center(
                      child: SizedBox(
                        width: 38,
                        height: 38,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2.6,
                        ),
                      ),
                    ),

                  // 7. Tarjeta de error limpia (NUNCA cubierta por botones de Play)
                  if (_error != null) _buildErrorOverlay(accent),

                  // 8. Controles flotantes minimalistas estilo Inútil Music
                  if (_showControls)
                    _isLocked
                        ? _buildLockedOverlay()
                        : _buildCinemaControls(accent),

                  // 8b. Barra minimalista de adelanto/retroceso en Smart TV (sin iconos)
                  if (isTv &&
                      !_showControls &&
                      _tvSeekBarVisible &&
                      _isVodMode &&
                      _error == null)
                    _buildMinimalTvSeekBar(accent),

                  // 8c. Banner minimalista de cambio de canal en Smart TV (sin iconos)
                  if (isTv &&
                      !_showControls &&
                      !_tvChannelDrawerOpen &&
                      _tvLiveBannerVisible &&
                      _isLiveChannelMode &&
                      _error == null)
                    _buildMinimalTvLiveBanner(),

                  // 8d. Mini-guía lateral de canales para Smart TV en PlayerScreen
                  if (isTv && _tvChannelDrawerOpen && _hasChannels)
                    _buildTvChannelsDrawer(),

                  // 9. Botón flotante inteligente "Omitir intro / resumen / créditos"
                  // (Capítulos mpv + AniSkip Anime + Aprendizaje por serie + Heurística)
                  Positioned(
                    right: 22,
                    bottom: _showControls ? 96 : 28,
                    child: ValueListenableBuilder<SmartSkipSegment?>(
                      valueListenable: _activeSkipSegmentNotifier,
                      builder: (context, seg, _) {
                        if (seg == null ||
                            !_hasVideo ||
                            _isLocked ||
                            _error != null ||
                            _nextOverlayVisible) {
                          return const SizedBox.shrink();
                        }
                        final label = (seg.kind == SkipSegmentKind.ending &&
                                _hasNextEpisode)
                            ? 'Siguiente episodio'
                            : seg.label;
                        return TvFocusable(
                          onTap: () => _performSmartSkip(seg),
                          borderRadius: BorderRadius.circular(24),
                          focusScale: 1.05,
                          child: _glassPillButton(
                            icon: Icons.fast_forward_rounded,
                            label: label,
                            onTap: () => _performSmartSkip(seg),
                          ),
                        );
                      },
                    ),
                  ),

                  // 9b. Burbujas flotantes de reacciones y mensajes de Sala de Cine
                  if (_isVodMode)
                    Positioned(
                      left: 22,
                      bottom: _showControls ? 96 : 28,
                      child: const WatchPartyFloatingReactions(),
                    ),

                  // 10. Tarjeta "Siguiente episodio" en vidrio oscuro (cuenta regresiva 5s)
                  if (_nextOverlayVisible && _hasNextEpisode && _error == null)
                    Positioned(
                      right: 22,
                      bottom: _showControls ? 96 : 26,
                      child: _buildNextEpisodeCard(),
                    ),

                  // 11. Toast flotante superior minimalista (sin BackdropFilter en TV
                  // para evitar readback de GPU sobre SurfaceTexture de video).
                  if (_hudToast != null)
                    Positioned(
                      top: 66,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: RepaintBoundary(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(20),
                            child: _wrapPlayerGlassOverlay(
                              sigmaMobile: 14,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF121318).withValues(
                                    alpha: TvModeService.instance.isTv
                                        ? 0.92
                                        : 0.8,
                                  ),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.14),
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  _hudToast!,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
