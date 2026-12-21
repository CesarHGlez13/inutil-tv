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
import '../services/error_telemetry_service.dart';
import '../services/external_subtitle_service.dart';
import '../services/license_guard.dart';
import '../services/fullscreen_playback_coordinator.dart';
import '../services/hls_stream_proxy.dart';
import '../services/inutil_wrapped_service.dart';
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
import '../widgets/fast_artwork.dart';
import '../widgets/inutil_sleep_timer_sheet.dart';
import '../widgets/marquee_text.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/watch_party_sheet.dart';

part 'player_session_logic.dart';
part 'player_overlays_ui.dart';
part 'player_sheets_ui.dart';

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
        l.contains('unsupported option');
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

  /// Busca y activa automáticamente subtítulos en español (embebidos primero y
  /// OpenSubtitles v3 en línea como respaldo) cuando se reproduce en idioma
  /// original y no hay subtítulos activos todavía.
  Future<void> _autoEnableSpanishSubtitlesIfNeeded(
    int gen, {
    bool forceSearch = false,
  }) async {
    if (!mounted || gen != _playGeneration) return;
    final activeSubId = _player.state.track.subtitle.id;
    if (activeSubId != 'no' && activeSubId != 'auto' && !forceSearch) {
      return;
    }

    // 1. Pista de subtítulos embebida en español (instantáneo).
    final embeddedSubs = _player.state.tracks.subtitle
        .where((s) => s.id != 'no' && s.id != 'auto')
        .toList();
    for (final s in embeddedSubs) {
      if (AudioLanguagePriority.isSpanishTrack(
        title: s.title,
        language: s.language,
      )) {
        try {
          await _player.setSubtitleTrack(s);
          return;
        } catch (_) {}
      }
    }

    // 2. Respaldo automático con subtítulos en línea (Español).
    final item = widget.vodItem;
    if (item == null || widget.isTrailer || widget.isPrivate) return;
    if (!forceSearch && _autoSubSearchGen == gen) return;
    _autoSubSearchGen = gen;

    final ep = (_hasEpisodes &&
            _episodeIndex >= 0 &&
            _episodeIndex < widget.episodeList!.length)
        ? widget.episodeList![_episodeIndex]
        : null;
    try {
      final results = await ExternalSubtitleService.instance.search(
        title: item.title,
        year: item.year,
        isSeries: item.isSeries,
        seasonNumber: ep?.seasonNumber ?? 1,
        episodeNumber: ep?.episodeNumber ?? 1,
        language: 'es',
      );
      if (!mounted || gen != _playGeneration || results.isEmpty) return;
      final curSub = _player.state.track.subtitle.id;
      if (curSub != 'no' && curSub != 'auto') return;

      final best = results.firstWhere(
        (e) =>
            AudioLanguagePriority.normalizeLanguage(e.language) == 'latino' ||
            AudioLanguagePriority.normalizeLanguage(e.language) == 'espanol' ||
            e.language.toLowerCase().contains('español') ||
            e.language.toLowerCase().contains('espanol') ||
            e.language.toLowerCase() == 'es',
        orElse: () => results.first,
      );
      final path =
          await ExternalSubtitleService.instance.downloadToTempFile(best);
      if (!mounted || gen != _playGeneration || path == null) return;
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(
          path,
          title: best.label.isNotEmpty ? best.label : 'Español',
          language: best.language.isNotEmpty ? best.language : 'es',
        ),
      );
      _showHudToast('Subtítulos en español activados');
    } catch (_) {}
  }

  /// Cambia entre Español Latino, Español e Idioma Original (Subtitulado)
  /// conservando el segundo exacto de reproducción. Primero verifica pistas de
  /// audio embebidas en el archivo actual (cambio instantáneo 0 ms con
  /// subtítulos automáticos en español); si no hay pista embebida, busca en los
  /// servidores cargados o resuelve al vuelo en fuentes alternas.
  Future<void> _switchAudioLanguage(String targetLang) async {
    final normTarget = AudioLanguagePriority.normalizeLanguage(targetLang);
    if (normTarget.isEmpty) return;
    final labelHuman = switch (normTarget) {
      'latino' => 'Español Latino',
      'espanol' => 'Español',
      'sub' => 'Original (Subtitulado)',
      _ => targetLang,
    };

    final reqEp = _episodeIndex;
    final prevPos = _effectiveResumePosition();
    final prevLang = _activeAudioLang;
    _activeAudioLang = normTarget;
    if (_hasNextEpisode) {
      NextEpisodePreloader.instance.cancel();
      _preloadTriggerTimer?.cancel();
      _preloadScheduledForCurrent = false;
    }
    unawaited(
      TvTasteProfileService.instance.recordAudioChoice(
        labelHuman,
        item: widget.vodItem,
      ),
    );

    // 0. Revisar si el video actual YA incluye una pista de audio embebida del
    //    idioma pedido (p. ej. multi-audio Latino + Inglés/Japonés).
    if (_hasVideo) {
      final embeddedAudios = _player.state.tracks.audio
          .where((a) => a.id != 'no' && a.id != 'auto')
          .toList();
      if (embeddedAudios.length > 1) {
        AudioTrack? embeddedMatch;
        if (normTarget == 'sub') {
          for (final a in embeddedAudios) {
            if (AudioLanguagePriority.isOriginalNonSpanishTrack(
              title: a.title,
              language: a.language,
            )) {
              embeddedMatch = a;
              break;
            }
          }
        } else {
          for (final a in embeddedAudios) {
            final meta = '${a.title ?? ''} ${a.language ?? ''}';
            if (AudioLanguagePriority.normalizeLanguage(meta) == normTarget) {
              embeddedMatch = a;
              break;
            }
          }
          if (embeddedMatch == null && normTarget == 'latino') {
            for (final a in embeddedAudios) {
              if (AudioLanguagePriority.isSpanishTrack(
                title: a.title,
                language: a.language,
              )) {
                embeddedMatch = a;
                break;
              }
            }
          }
        }
        if (embeddedMatch != null) {
          await _player.setAudioTrack(embeddedMatch);
          if (!mounted) return;
          if (normTarget == 'sub') {
            _showHudToast('Audio original con subtítulos en español');
            unawaited(
              _autoEnableSpanishSubtitlesIfNeeded(
                _playGeneration,
                forceSearch: true,
              ),
            );
          } else {
            await _player.setSubtitleTrack(SubtitleTrack.no());
            _showHudToast('Audio: $labelHuman');
          }
          return;
        }
      }
    }

    // 1. Buscar primero en los servidores ya resueltos para este título/episodio
    //    (omitiendo servidores que ya fallaron/expiraron en DeadStreamRegistry).
    final matchIdx = _activePlayables.indexWhere(
      (p) =>
          AudioLanguagePriority.normalizeLanguage(p.label) == normTarget &&
          !DeadStreamRegistry.instance.isDead(p.url),
    );
    if (matchIdx >= 0) {
      if (matchIdx == _current && _hasVideo) {
        if (normTarget == 'sub') {
          unawaited(_autoEnableSpanishSubtitlesIfNeeded(_playGeneration));
        }
        _showHudToast('Audio: $labelHuman');
        return;
      }
      if (prevPos > const Duration(seconds: 2)) {
        _resumePositionOverride = prevPos;
        _initialSeekDone = false;
        _initialSeekAttempts = 0;
      }
      _tried.clear();
      _triedCrossProviderFallback = false;
      _showHudToast('Cambiando audio a $labelHuman...');
      await _play(matchIdx);
      return;
    }

    // 2. Resolución cruzada entre fuentes (p. ej. Latino <-> Original/Sub).
    final item = widget.vodItem;
    if (item == null) {
      _activeAudioLang = prevLang;
      _showHudToast('$labelHuman no disponible aquí');
      return;
    }
    final ep = (_hasEpisodes &&
            _episodeIndex >= 0 &&
            _episodeIndex < widget.episodeList!.length)
        ? widget.episodeList![_episodeIndex]
        : null;
    _showHudToast('Buscando $labelHuman...');
    var fresh = await VodCatalogService()
        .resolveAllPlaybackSources(
          item,
          ep,
          null,
          normTarget,
        )
        .timeout(const Duration(seconds: 15), onTimeout: () => const []);
    if (!mounted || _episodeIndex != reqEp) return;
    var hasDesired = AudioLanguagePriority.hasDesiredLanguage(
      fresh,
      desiredLang: normTarget,
    );
    if (fresh.isEmpty || !hasDesired) {
      final alt = await VodCatalogService()
          .resolveAlternativeProviderSources(
            item,
            ep,
            null,
            normTarget,
          )
          .timeout(const Duration(seconds: 12), onTimeout: () => const []);
      if (!mounted || _episodeIndex != reqEp) return;
      if (alt.isNotEmpty) {
        final existing = fresh.map((s) => s.url).toSet();
        fresh = [
          ...alt,
          ...fresh.where((s) => existing.contains(s.url)),
        ];
        hasDesired = AudioLanguagePriority.hasDesiredLanguage(
          fresh,
          desiredLang: normTarget,
        );
      }
    }
    if (fresh.isEmpty || !hasDesired) {
      _activeAudioLang = prevLang;
      _showHudToast(
        ep != null
            ? '$labelHuman no disponible para este capítulo'
            : '$labelHuman no disponible para este título',
      );
      return;
    }
    if (prevPos > const Duration(seconds: 2)) {
      _resumePositionOverride = prevPos;
      _initialSeekDone = false;
      _initialSeekAttempts = 0;
    }
    _tried.clear();
    _triedCrossProviderFallback = false;
    _activePlayables = _prioritizePlayablesByAudio([
      for (final s in fresh)
        Playable(
          s.quality.isEmpty ? 'Servidor HD' : s.quality,
          s.url,
          headers: s.headers,
          subtitles: s.subtitles,
        ),
    ]);
    await _play(0);
  }

  List<Playable> _prioritizePlayablesByAudio(List<Playable> raw) {
    if (raw.length <= 1) return List<Playable>.of(raw);
    final desired = _desiredSessionAudioLang;
    final indexed = <(int idx, int rank, Playable p)>[
      for (var i = 0; i < raw.length; i++)
        (
          i,
          AudioLanguagePriority.rankForLabel(
            raw[i].label,
            desiredLang: desired,
          ),
          raw[i],
        ),
    ];
    indexed.sort((a, b) {
      if (a.$2 != b.$2) return a.$2.compareTo(b.$2);
      return a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$3];
  }

  int _audioRankOf(Playable p) => AudioLanguagePriority.rankForLabel(
        p.label,
        desiredLang: _desiredSessionAudioLang,
      );

  static Map<String, String> _probeHeadersOf(Playable p) {
    if (p.headers.isEmpty) return const {};
    return Map<String, String>.of(p.headers)
      ..remove(YoutubeDirectResolver.kExternalAudioHeader);
  }

  /// Carrera previa: deja en el índice 0 el servidor MÁS RÁPIDO del idioma
  /// preferido antes de abrir `libmpv`, para no arrancar en uno lento y
  /// tener que cambiar a mitad de la reproducción. Usa mediciones cacheadas
  /// de la resolución (0 ms) y sólo sondea lo que no se midió.
  Future<void> _preselectFastestServer() async {
    if (widget.isTrailer || !_isVodMode || _activePlayables.length < 2) return;
    final before = _activePlayables;
    final topRank = _audioRankOf(before.first);
    final sameLang = before.where((p) => _audioRankOf(p) == topRank).length;
    if (sameLang < 2) return;
    final needsNetwork = before
        .where((p) => _audioRankOf(p) == topRank)
        .take(4)
        .any((p) =>
            ServerRace.isRaceable(p.url) && ServerRace.cached(p.url) == null);
    if (needsNetwork && mounted) {
      setState(() => _statusMessage = 'Eligiendo el servidor más rápido...');
    }
    final sw = Stopwatch()..start();
    final ordered = await ServerRace.reorderTopGroup<Playable>(
      before,
      urlOf: (p) => p.url,
      headersOf: _probeHeadersOf,
      rankOf: _audioRankOf,
      timeout: NetworkConfigService.instance.isCellular
          ? const Duration(milliseconds: 3500)
          : const Duration(milliseconds: 2800),
    );
    if (!mounted || !identical(before, _activePlayables)) return;
    _activePlayables = ordered;
    debugPrint(
      '[ServerRace] ${sw.elapsedMilliseconds}ms '
      'primario=${PlaybackQualityAndTiming.hostLabelForUrl(ordered.first.url, fallback: '?')} '
      'cambio=${ordered.first.url != before.first.url}',
    );
  }

  /// Antes de cambiar de servidor por trabón, vuelve a medir los no probados
  /// del mismo idioma para saltar directo al más rápido (no en cadena).
  Future<void> _refreshUntriedRace() async {
    if (_activePlayables.length < 2) return;
    final curRank = (_current >= 0 && _current < _activePlayables.length)
        ? _audioRankOf(_activePlayables[_current])
        : null;
    final idx = <int>[
      for (var i = 0; i < _activePlayables.length; i++)
        if (!_tried.contains(i) &&
            (curRank == null || _audioRankOf(_activePlayables[i]) == curRank))
          i,
    ];
    if (idx.isEmpty) return;
    await ServerRace.rankIndices(
      [
        for (final i in idx)
          (
            url: _activePlayables[i].url,
            headers: _probeHeadersOf(_activePlayables[i]),
            server: '',
          ),
      ],
      maxCandidates: 4,
      timeout: const Duration(milliseconds: 2200),
    );
  }

  void _flushTasteSession({bool completed = false}) {
    final item = widget.vodItem;
    if (item == null || _sessionTasteFlushed) return;
    final pos = _player.state.position.inSeconds.toDouble();
    final dur = _player.state.duration.inSeconds.toDouble();
    final watched = _sessionWatchedSec > pos ? _sessionWatchedSec : pos;
    if (!completed && watched < 20) return;
    _sessionTasteFlushed = true;
    final lang = _activeAudioLang.isNotEmpty
        ? _activeAudioLang
        : (_current >= 0 && _current < _activePlayables.length
            ? _activePlayables[_current].label
            : '');
    unawaited(
      TvTasteProfileService.instance.recordPlaybackSession(
        item: item,
        watchedSec: completed && dur > 0 ? dur : watched,
        durationSec: dur,
        audioLang: lang,
        completed: completed,
      ),
    );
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
    }));
  }

  bool get _canAutoRecoverMidPlayback {
    // Tráilers: nunca hacer failover a mitad de reproducción. Un tráiler es
    // corto (1–3 min) y cambiar de servidor en plena carga solo lo interrumpe;
    // mejor dejar que libmpv termine de-bufferizar el stream actual.
    if (widget.isTrailer) return false;
    if (_switchingMidPlayback || _resolving || _error != null) return false;
    if (_nextUntried() != null) return true;
    return _isVodMode && widget.vodItem != null && !_triedCrossProviderFallback;
  }

  /// Devuelve la posición real que el usuario espera conservar ante un cambio
  /// de servidor o reconexión: si hubo un seek manual reciente (< 25 s) y
  /// `libmpv` todavía reporta `< 8 s` (o aún no completó el salto), prevalece
  /// el destino del seek para impedir que jamás reinicie desde 0:00.
  Duration _effectiveResumePosition() {
    final pos = _player.state.position;
    final req = _lastRequestedSeekTarget;
    final reqAt = _lastRequestedSeekAt;
    if (req != null &&
        reqAt != null &&
        req > const Duration(seconds: 5) &&
        DateTime.now().difference(reqAt) < const Duration(seconds: 25)) {
      if (pos < const Duration(seconds: 8) ||
          (pos - req).abs() > const Duration(seconds: 15)) {
        return req;
      }
    }
    return pos;
  }

  /// `true` mientras el buffer actual pueda atribuirse a un seek reciente y no
  /// a una caída real del servidor.
  bool get _inSeekGrace {
    final at = _lastSeekAt;
    if (at == null) return false;
    return DateTime.now().difference(at) < _seekGraceWindow;
  }

  /// Marca el timestamp del seek y cancela cualquier watchdog de rebuffer
  /// activo: el buffer que sigue es esperable tras un seek, no un stall.
  void _markSeek() {
    _lastSeekAt = DateTime.now();
    _rebufferTimer?.cancel();
    final now = DateTime.now();
    _rebufferTimestamps
        .removeWhere((t) => now.difference(t) > const Duration(seconds: 45));
    // Si ya estábamos en buffering cuando se inició el seek, libmpv puede no
    // re-emitir `buffering == true`: re-arma el watchdog para que un seek
    // colgado igual haga failover (sin contar timestamp, es gracia de seek).
    if (_buffering &&
        _hasVideo &&
        _isPlaying &&
        !_resolving &&
        _error == null &&
        !widget.isTrailer &&
        // Durante el arrastre del scrubber no se dispara failover: los seeks
        // rápidos a keyframe de la vista previa generan buffering esperable.
        _scrubbingMs == null) {
      final graceRestanteMs =
          (_seekGraceWindow - now.difference(_lastSeekAt!)).inMilliseconds;
      int waitMs = 7000;
      if (graceRestanteMs + 3000 > waitMs) {
        waitMs = graceRestanteMs + 3000;
      }
      _rebufferTimer = Timer(Duration(milliseconds: waitMs), () {
        if (!mounted ||
            !_hasVideo ||
            !_buffering ||
            !_isPlaying ||
            _resolving) {
          return;
        }
        unawaited(_onMidPlaybackStall());
      });
    }
  }

  /// Guardián anti-trabado en plena reproducción:
  /// - Si el servidor se queda pausado cargando >= 7s seguidos, o se traba
  ///   3 veces en menos de 45s (típico CDN saturado), cambia automáticamente
  ///   a un servidor más rápido conservando el segundo exacto de reproducción.
  void _armMidPlaybackRebufferWatchdog() {
    if (!_isVodMode || !_canAutoRecoverMidPlayback) return;
    // Durante el arrastre del scrubber el buffering es esperable (seeks de la
    // vista previa): no lo contamos como stall del servidor para no cortar la
    // reproducción ni cambiar de fuente en mitad del scrub.
    if (_scrubbingMs != null) return;
    final now = DateTime.now();
    _rebufferTimestamps
        .removeWhere((t) => now.difference(t) > const Duration(seconds: 45));

    // En gracia de seek el buffer es esperable: no lo contamos como stall del
    // servidor (evita que tres «+10s» disparen «≥3 en 45s»), pero sí armamos
    // el timer con un tope amplio para que un seek muerto igual haga failover.
    final inGrace = _inSeekGrace;
    if (!inGrace) {
      _rebufferTimestamps.add(now);
    }

    if (!inGrace && _rebufferTimestamps.length >= 3) {
      _rebufferTimer?.cancel();
      unawaited(_onMidPlaybackStall());
      return;
    }

    int waitMs = 7000;
    if (inGrace && _lastSeekAt != null) {
      final graceRestanteMs =
          (_seekGraceWindow - now.difference(_lastSeekAt!)).inMilliseconds;
      if (graceRestanteMs + 3000 > waitMs) {
        waitMs = graceRestanteMs + 3000;
      }
    }

    _rebufferTimer?.cancel();
    _rebufferTimer = Timer(Duration(milliseconds: waitMs), () {
      if (!mounted || !_hasVideo || !_buffering || !_isPlaying || _resolving) {
        return;
      }
      unawaited(_onMidPlaybackStall());
    });
  }

  Future<void> _onMidPlaybackStall() async {
    if (!mounted || _switchingMidPlayback || _resolving) return;
    // Si aún estamos en gracia de seek y el buffer sigue, puede ser del seek:
    // no cambies de servidor todavía; reprograma y reevalúa al expirar.
    if (_inSeekGrace && _buffering && _isPlaying) {
      final now = DateTime.now();
      final graceRestanteMs =
          (_seekGraceWindow - now.difference(_lastSeekAt!)).inMilliseconds;
      int waitMs = 7000;
      if (graceRestanteMs + 3000 > waitMs) {
        waitMs = graceRestanteMs + 3000;
      }
      _rebufferTimer?.cancel();
      _rebufferTimer = Timer(Duration(milliseconds: waitMs), () {
        if (!mounted ||
            !_hasVideo ||
            !_buffering ||
            !_isPlaying ||
            _resolving) {
          return;
        }
        unawaited(_onMidPlaybackStall());
      });
      return;
    }
    _switchingMidPlayback = true;
    _rebufferTimer?.cancel();
    try {
      // Penalizar el servidor actual para que futuras películas lo eviten
      if (_current >= 0 && _current < _activePlayables.length) {
        final failedUrl = _activePlayables[_current].url;
        StreamHostHealth.instance.recordStallOrTimeout(failedUrl);
        DeadStreamRegistry.instance.recordDead(failedUrl);
      }

      // Conservar el segundo exacto donde se pausó (o el destino del último
      // seek manual si libmpv aún estaba saltando o se reinició a 0:00).
      final pos = _effectiveResumePosition();
      if (pos > const Duration(seconds: 5)) {
        _resumePositionOverride = pos;
        _initialSeekDone = false;
        _initialSeekAttempts = 0;
      }

      await _refreshUntriedRace();
      if (!mounted) return;
      final next = _nextUntried();
      if (next != null) {
        _showHudToast('Cambiando a un servidor más rápido...');
        await _play(next);
        return;
      }

      if (await _tryCrossProviderFailover()) {
        return;
      }
    } finally {
      _switchingMidPlayback = false;
    }
  }

  Future<bool> _tryCrossProviderFailover() async {
    if (!_isVodMode || widget.vodItem == null || _triedCrossProviderFallback) {
      return false;
    }
    _triedCrossProviderFallback = true;
    final item = widget.vodItem!;
    final ep = (_hasEpisodes &&
            _episodeIndex >= 0 &&
            _episodeIndex < widget.episodeList!.length)
        ? widget.episodeList![_episodeIndex]
        : null;
    final startGen = _playGeneration;
    final startEp = _episodeIndex;
    _showHudToast('Buscando un servidor más rápido...');

    final altSources =
        await VodCatalogService().resolveAlternativeProviderSources(
      item,
      ep,
      null,
      _desiredSessionAudioLang,
    );
    if (!mounted ||
        altSources.isEmpty ||
        _episodeIndex != startEp ||
        _playGeneration != startGen) {
      return false;
    }

    final existingUrls = _activePlayables.map((p) => p.url).toSet();
    final fresh = _prioritizePlayablesByAudio(<Playable>[
      for (final s in altSources)
        if (existingUrls.add(s.url))
          Playable(
            s.quality.isEmpty ? 'Servidor HD' : s.quality,
            s.url,
            headers: s.headers,
            subtitles: s.subtitles,
          ),
    ]);
    if (fresh.isEmpty) return false;

    final startIndex = _activePlayables.length;
    _activePlayables = [..._activePlayables, ...fresh];
    await _play(startIndex);
    return true;
  }

  void _failoverOrShowError(String reason) {
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _smartSkipDeferred.cancel();
    _subtitleDeferred.cancel();
    // Preservar el segundo exacto de reproducción (o el destino del último seek
    // manual) antes de cambiar de servidor para no reiniciar jamás desde 0:00.
    if (_isVodMode) {
      final pos = _effectiveResumePosition();
      if (pos > const Duration(seconds: 5)) {
        _resumePositionOverride = pos;
        _initialSeekDone = false;
        _initialSeekAttempts = 0;
      }
    }
    if (_current >= 0 && _current < _activePlayables.length) {
      final failedUrl = _activePlayables[_current].url;
      StreamHostHealth.instance.recordStallOrTimeout(failedUrl);
      DeadStreamRegistry.instance.recordDead(failedUrl);
    }
    final next = _nextUntried();
    if (next != null) {
      _tried.add(next);
      _showHudToast('Cambiando a un servidor más rápido...');
      _play(next);
    } else if (_isVodMode &&
        widget.vodItem != null &&
        !_triedCrossProviderFallback) {
      unawaited(_tryCrossProviderFailover().then((recovered) {
        if (!recovered && mounted && !_hasVideo) {
          setState(() {
            _error =
                'No fue posible reproducir este título en este momento.\nIntenta reintentar o prueba otro episodio.';
            _buffering = false;
            _hasVideo = false;
          });
        }
      }));
    } else {
      setState(() {
        _error =
            'No fue posible reproducir este título en este momento.\nIntenta reintentar o prueba otro episodio.';
        _buffering = false;
        _hasVideo = false;
      });
    }
  }

  void _tryInitialSeek() {
    if (_initialSeekDone) return;
    final overridePos = _resumePositionOverride;
    final target = overridePos ?? widget.initialPosition;
    if (target != null && target > const Duration(seconds: 5)) {
      final gen = _playGeneration;
      final dur = _player.state.duration;
      // Si el demuxer aún no conoce la duración real (HLS/proxy recién abierto),
      // diferimos el salto hasta 4 veces antes de ejecutarlo a ciegas, sin perder
      // jamás la posición de reanudación.
      if (dur == Duration.zero && _initialSeekAttempts < 4) {
        _initialSeekAttempts++;
        Future.delayed(const Duration(milliseconds: 350), () {
          if (!mounted || gen != _playGeneration || _initialSeekDone) return;
          _tryInitialSeek();
        });
        return;
      }
      _initialSeekDone = true;
      _initialSeekAttempts = 0;
      _resumePositionOverride = null;
      Future.delayed(const Duration(milliseconds: 220), () {
        if (!mounted || gen != _playGeneration) return;
        final latestDur = _player.state.duration;
        if (latestDur == Duration.zero ||
            target < latestDur - const Duration(seconds: 10)) {
          _showHudToast(overridePos != null
              ? 'Continuando en ${_fmt(target)}'
              : 'Reanudando en ${_fmt(target)}');
          unawaited(_commitSeekAndResume(target, resumePlayback: false));
        }
      });
    } else {
      _initialSeekDone = true;
      _initialSeekAttempts = 0;
    }
  }

  /// Verifica si el error `Failed to open <url>` corresponde únicamente a un
  /// archivo de subtítulos externo (y no al stream de video/audio principal).
  bool _benignError(String msg) {
    if (PlayerScreen.isBenignPlaybackError(msg)) return true;
    final l = msg.toLowerCase();
    if (l.contains('can not open external file') &&
        (l.contains('timedtext') ||
            l.contains('.vtt') ||
            l.contains('.srt') ||
            l.contains('sub'))) {
      return true;
    }
    return false;
  }

  /// Siguiente servidor a intentar: el MÁS RÁPIDO medido (caché de la
  /// carrera) del mismo idioma que el actual; si no hay mediciones, el
  /// siguiente en orden (que ya viene priorizado por idioma).
  int? _nextUntried() {
    int? firstUntried;
    int? best;
    var bestScore = double.negativeInfinity;
    final curRank = (_current >= 0 && _current < _activePlayables.length)
        ? _audioRankOf(_activePlayables[_current])
        : null;
    for (var i = 0; i < _activePlayables.length; i++) {
      if (_tried.contains(i)) continue;
      firstUntried ??= i;
      final p = _activePlayables[i];
      if (curRank != null && _audioRankOf(p) != curRank) continue;
      final m = ServerRace.cached(p.url);
      if (m != null && m.probe.isValid && m.score > bestScore) {
        best = i;
        bestScore = m.score;
      }
    }
    return best ?? firstUntried;
  }

  /// Programa la precarga silenciosa de los primeros ~2-3 min del siguiente
  /// episodio (Series y Anime) tras 6s de reproducción estable.
  void _scheduleNextEpisodePreload() {
    if (_preloadScheduledForCurrent) return;
    if (!_hasNextEpisode || widget.vodItem == null) return;
    if (!AppSettingsService.instance.preloadNextEpisode) return;
    // En datos móviles priorizamos 100% el stream activo: no precargamos N+1.
    if (NetworkConfigService.instance.isCellular) return;

    _preloadScheduledForCurrent = true;
    _preloadTriggerTimer?.cancel();
    final nextEp = widget.episodeList![_episodeIndex + 1];
    final item = widget.vodItem!;
    // Si el siguiente episodio ya está en la bóveda offline, ya es instantáneo (0 MB de red)
    if (OfflineVaultService.instance.findCompletedEpisode(
          item.id,
          nextEp.seasonNumber,
          nextEp.episodeNumber,
        ) !=
        null) {
      return;
    }
    _preloadTriggerTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted || _error != null) return;
      unawaited(
        NextEpisodePreloader.instance.preloadNext(
          item: item,
          nextEpisode: nextEp,
          preferredAudioLang: _desiredSessionAudioLang,
        ),
      );
    });
  }

  Future<void> _startMovieCheckingVaultFirst() async {
    final item = widget.vodItem!;
    if (await _tryOpenOfflineMovie(item, applyInitialSeek: true)) return;
    if (!mounted) return;
    if (_activePlayables.isNotEmpty) {
      await _preselectFastestServer();
      if (!mounted) return;
      await _play(0);
    } else {
      await _resolveAndPlayVodItem(item, applyInitialSeek: true);
    }
  }

  Future<void> _startEpisodeCheckingVaultFirst() async {
    final item = widget.vodItem!;
    final ep = widget.episodeList![_episodeIndex];
    if (await _tryOpenOfflineEpisode(
      item,
      ep,
      _episodeIndex,
      applyInitialSeek: true,
    )) {
      return;
    }
    if (!mounted) return;
    if (_activePlayables.isNotEmpty) {
      await _preselectFastestServer();
      if (!mounted) return;
      await _play(0);
    } else {
      await _playEpisode(_episodeIndex, applyInitialSeek: true);
    }
  }

  Future<bool> _tryOpenOfflineMovie(
    VodItem item, {
    bool applyInitialSeek = false,
  }) async {
    await OfflineVaultService.instance.initialize();
    final entry = OfflineVaultService.instance.findCompletedMovie(item.id);
    if (entry == null) return false;
    final handle = await OfflineVaultService.instance.openVaultPlayback(entry);
    if (!mounted || handle == null) return false;

    _activePlayables = [
      Playable(
        'Sin conexión',
        handle.localUrl,
        subtitles: handle.subtitles,
      ),
    ];
    if (!applyInitialSeek) _initialSeekDone = true;
    _showHudToast('Reproduciendo sin conexión');
    await _play(
      0,
      preloadedSessionId: handle.sessionId,
      preloadedLocalUrl: handle.localUrl,
    );
    return true;
  }

  Future<bool> _tryOpenOfflineEpisode(
    VodItem item,
    VodEpisode ep,
    int index, {
    bool applyInitialSeek = false,
  }) async {
    await OfflineVaultService.instance.initialize();
    final entry = OfflineVaultService.instance.findCompletedEpisode(
      item.id,
      ep.seasonNumber,
      ep.episodeNumber,
    );
    if (entry == null) return false;
    final handle = await OfflineVaultService.instance.openVaultPlayback(entry);
    if (!mounted || handle == null) return false;

    setState(() {
      _episodeIndex = index;
      _activeSubtitle =
          'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.title}';
      _resetSmartSkipForNewEpisode();
      _nextOverlayDismissed = false;
      _tried.clear();
    });
    _activePlayables = [
      Playable(
        'Sin conexión',
        handle.localUrl,
        subtitles: handle.subtitles,
      ),
    ];
    if (!applyInitialSeek) _initialSeekDone = true;
    _showHudToast('Ep. ${ep.episodeNumber} sin conexión');
    await _play(
      0,
      preloadedSessionId: handle.sessionId,
      preloadedLocalUrl: handle.localUrl,
    );
    return true;
  }

  bool _enforcePlaybackLicenseGuard({bool isOfflineLocal = false}) {
    final verdict = LicenseGuard.check(
      isOfflineLocal
          ? ProtectedFeature.vodPlaybackOffline
          : ProtectedFeature.vodPlaybackOnline,
    );
    if (verdict.allowed) return true;
    final reason = verdict.reason.isNotEmpty
        ? verdict.reason
        : 'Tu licencia no está autorizada para reproducir en este dispositivo.';
    if (mounted) {
      setState(() {
        _resolving = false;
        _buffering = false;
        _hasVideo = false;
        _error = reason;
      });
    }
    return false;
  }

  Future<void> _play(
    int index, {
    String? preloadedSessionId,
    String? preloadedLocalUrl,
  }) async {
    if (index < 0 || index >= _activePlayables.length) {
      if (mounted) {
        setState(() {
          _buffering = false;
          _hasVideo = false;
          _error =
              'No fue posible reproducir este título en este momento.\nIntenta reintentar o prueba otro episodio.';
        });
      }
      return;
    }
    final gen = ++_playGeneration;
    final playable = _activePlayables[index];
    if (_activeAudioLang.isEmpty) {
      final detected = AudioLanguagePriority.normalizeLanguage(playable.label);
      if (detected.isNotEmpty) _activeAudioLang = detected;
    }
    final publicLabel = PlayerScreen.publicServerLabel(index, playable.label);
    final isOfflineLocal =
        preloadedLocalUrl != null && publicLabel == 'Sin conexión';
    if (!_enforcePlaybackLicenseGuard(isOfflineLocal: isOfflineLocal)) return;
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _smartSkipDeferred.cancel();
    _subtitleDeferred.cancel();
    _rebufferTimestamps.clear();
    _lastSeekAt = null;
    _seekOpGen++;
    _pendingVisualSeekTarget = null;
    _pendingVisualSeekUntil = null;
    _tried.add(index);
    if (!_switchTotalSw.isRunning) {
      _switchTotalSw
        ..reset()
        ..start();
      _lastResolveMs = 0;
    }
    _loadSw
      ..reset()
      ..start();
    _timingLoggedForCurrent = false;
    _activeTimingSrc = PlaybackQualityAndTiming.hostLabelForUrl(
      playable.url,
      fallback: publicLabel,
    );
    setState(() {
      _current = index;
      _resolving = false;
      _buffering = true;
      _hasVideo = false;
      _error = null;
      _detectedQuality = '';
      _statusMessage = preloadedLocalUrl != null
          ? (publicLabel == 'Sin conexión'
              ? 'Cargando descarga sin conexión...'
              : 'Iniciando reproducción...')
          : PlayerScreen._neutralLoadingStatus(publicLabel);
    });

    // Guardián anti-pantalla-negra ARMADO ANTES de abrir proxy o `libmpv`:
    // si `registerHlsSession` o `_player.open()` se bloquean (p. ej. MediaCodec
    // colgado en Android TV), el temporizador dispara igual y jamás deja al
    // usuario atrapado indefinidamente en "Conectando...".
    final hasBackup = _nextUntried() != null ||
        (_isVodMode && widget.vodItem != null && !_triedCrossProviderFallback);
    final isCellular = NetworkConfigService.instance.isCellular;
    final initialWaitSec = isCellular
        ? (!_isVodMode ? 7 : (hasBackup ? 7 : 14))
        : (!_isVodMode ? 12 : (hasBackup ? 11 : 18));
    _stallTimer = Timer(Duration(seconds: initialWaitSec), () {
      if (!mounted ||
          gen != _playGeneration ||
          _hasVideo ||
          _error != null ||
          _resolving) {
        return;
      }
      // Si todavía hay servidores de respaldo, primero hacemos failover de
      // servidor manteniendo hardware zero-copy (~5% CPU). Sólo caemos a
      // software (`vo=gpu/sw`) como último recurso para este flujo si ya no
      // quedan respaldos (p. ej. códec no soportado por hardware en TV).
      if (!hasBackup && _usingZeroCopyTv && !_didCodecFallbackForCurrent) {
        debugPrint(
          '[PlayerScreen] Sin respaldos y sin fotogramas tras ${initialWaitSec}s '
          'en mediacodec_embed; intentando decodificador seguro (vo=gpu/sw)',
        );
        _recoverFromDeadlockedTvCodec(index, poisonProcessWide: false);
        return;
      }
      _failoverOrShowError('Tiempo de espera agotado');
    });

    try {
      String urlToOpen = playable.url;
      String? externalAudioUrl;
      String? uaForExternalAudio;
      Map<String, String>? headersToOpen;
      if (playable.headers.isNotEmpty) {
        final copy = Map<String, String>.of(playable.headers);
        externalAudioUrl =
            copy.remove(YoutubeDirectResolver.kExternalAudioHeader);
        uaForExternalAudio = copy['User-Agent'];
        headersToOpen = copy.isEmpty ? null : copy;
      }

      // Liberar sesión de proxy anterior si es diferente a la nueva
      if (_activeProxySessionId != null &&
          _activeProxySessionId != preloadedSessionId) {
        HlsStreamProxy.instance.releaseSession(_activeProxySessionId);
        _activeProxySessionId = null;
      }

      if (preloadedLocalUrl != null && preloadedSessionId != null) {
        // ¡Cambio instantáneo! El siguiente episodio ya está pre-bufferizado en 127.0.0.1
        _activeProxySessionId = preloadedSessionId;
        urlToOpen = preloadedLocalUrl;
        headersToOpen = null;
      } else if (_isVodMode &&
          (StreamValidator.needsLocalHlsProxy(playable.url) ||
              NetworkConfigService.instance.restrictionsActive)) {
        // En VOD todo pasa por nuestro proxy local 127.0.0.1:
        // - HLS: normaliza segmentos .image/.png -> .ts y recorta cabeceras
        //   PNG falsas antes de entregarlos a libmpv.
        // - Archivos directos: sólo cuando la red tiene proxy o DNS seguro,
        //   para que libmpv nunca dependa del DNS de la red (127.0.0.1 no
        //   requiere resolver nada).
        final isHls = StreamValidator.needsLocalHlsProxy(playable.url);
        final fallbackMirrors = <HlsMirrorSource>[];
        if (isHls) {
          final currentLang =
              AudioLanguagePriority.normalizeLanguage(playable.label);
          for (var i = 0; i < _activePlayables.length; i++) {
            if (i == index) continue;
            final other = _activePlayables[i];
            if (DeadStreamRegistry.instance.isDead(other.url)) continue;
            if (!StreamValidator.needsLocalHlsProxy(other.url)) continue;
            final otherLang =
                AudioLanguagePriority.normalizeLanguage(other.label);
            // Solo usar como espejo de segmentos servidores del mismo idioma
            // para no mezclar doblajes en medio de una escena.
            if (currentLang.isNotEmpty &&
                otherLang.isNotEmpty &&
                otherLang != currentLang) {
              continue;
            }
            fallbackMirrors.add(
              HlsMirrorSource(url: other.url, headers: other.headers),
            );
          }
        }
        final reg = isHls
            ? await HlsStreamProxy.instance
                .registerHlsSession(
                  upstreamUrl: playable.url,
                  headers: headersToOpen ?? const {},
                  tag: _activeTitle,
                  eagerWarmup: true,
                  fallbackMirrors: fallbackMirrors,
                )
                .timeout(const Duration(seconds: 7))
            : await HlsStreamProxy.instance
                .registerMp4Session(
                  upstreamUrl: playable.url,
                  headers: headersToOpen ?? const {},
                  tag: _activeTitle,
                  extension: PlayerScreen.directFileExtension(playable.url),
                )
                .timeout(const Duration(seconds: 7));
        if (!mounted || gen != _playGeneration) {
          HlsStreamProxy.instance.releaseSession(reg.sessionId);
          return;
        }
        _activeProxySessionId = reg.sessionId;
        urlToOpen = reg.localUrl;
        headersToOpen = null;
      }

      await _applyMpvProxyForUrl(urlToOpen);
      if (!mounted || gen != _playGeneration) return;

      await _player
          .open(
            Media(urlToOpen, httpHeaders: headersToOpen),
            play: true,
          )
          .timeout(const Duration(seconds: 8));
      if (!mounted || gen != _playGeneration) return;

      // Configura la misma fuente en el motor de miniaturas (lazy: solo abre el
      // decoder secundario cuando el usuario realmente arrastra la barra).
      if (_isVodMode && !widget.isTrailer) {
        _scrubThumbEngine.configureSource(
          urlToOpen,
          headers: headersToOpen,
        );
      }

      // Si el stream adaptativo trae pista de audio AAC externa (YouTube),
      // aseguramos el mismo User-Agent en libmpv y cargamos vía AudioTrack.uri
      // (comando nativo audio-add; nunca setProperty('audio-files') que parte por ':').
      if (externalAudioUrl != null && externalAudioUrl.isNotEmpty) {
        final uaForAudio = uaForExternalAudio ?? headersToOpen?['User-Agent'];
        unawaited(() async {
          try {
            if (uaForAudio != null &&
                uaForAudio.isNotEmpty &&
                _player.platform is NativePlayer) {
              await (_player.platform as NativePlayer)
                  .setProperty('user-agent', uaForAudio);
            }
            await _player.setAudioTrack(AudioTrack.uri(externalAudioUrl!));
          } catch (e) {
            ErrorTelemetryService.instance.recordNonFatal(
              'player_audio',
              e,
              context: 'setExternalAudioTrack',
            );
          }
        }());
      }

      final playableLang =
          AudioLanguagePriority.normalizeLanguage(playable.label);
      final effectiveAudioLang =
          playableLang.isNotEmpty ? playableLang : _activeAudioLang;
      final isHardsubAnimeSource = widget.isAnime &&
          (playable.url.contains('jkdesa') ||
              playable.url.contains('jkanime') ||
              playable.url.contains('playmudos') ||
              playable.url.contains('yourupload'));
      if (playable.subtitles.isNotEmpty &&
          effectiveAudioLang != 'latino' &&
          effectiveAudioLang != 'espanol') {
        final firstSub = playable.subtitles.first;
        final subDelay = NetworkConfigService.instance.isCellular
            ? NetworkConfigService.instance.cellularBackgroundSettleDelay
            : const Duration(milliseconds: 900);
        _subtitleDeferred.schedule(
          () {
            if (!mounted || gen != _playGeneration) return;
            try {
              _player.setSubtitleTrack(
                SubtitleTrack.uri(
                  firstSub.url,
                  title: firstSub.label.isNotEmpty ? firstSub.label : 'Español',
                  language: firstSub.language,
                ),
              );
            } catch (e) {
              ErrorTelemetryService.instance.recordNonFatal(
                'player_subtitle',
                e,
                context: 'setSubtitleTrack',
              );
            }
          },
          overrideDelay: subDelay,
        );
      } else if (_isVodMode &&
          !widget.isTrailer &&
          effectiveAudioLang == 'sub' &&
          !isHardsubAnimeSource) {
        // Fuente en idioma original sin subtítulos adjuntos: activar pista
        // embebida en español o buscar subtítulos en español automáticamente.
        _subtitleDeferred.schedule(
          () => unawaited(_autoEnableSpanishSubtitlesIfNeeded(gen)),
          overrideDelay: const Duration(milliseconds: 1400),
        );
      }
    } on TimeoutException catch (e) {
      if (!mounted || gen != _playGeneration) return;
      ErrorTelemetryService.instance.recordNonFatal(
        'player_open',
        e,
        context: 'timeout(idx=$index)',
      );
      if (_usingZeroCopyTv && !_didCodecFallbackForCurrent) {
        debugPrint(
          '[PlayerScreen] _player.open() excedió 8s en mediacodec_embed; '
          'recuperando en modo seguro (vo=gpu/sw)',
        );
        _recoverFromDeadlockedTvCodec(index, poisonProcessWide: true);
        return;
      }
      _failoverOrShowError('Tiempo de espera al abrir flujo');
    } catch (e, st) {
      if (!mounted || gen != _playGeneration) return;
      ErrorTelemetryService.instance.recordNonFatal(
        'player_open',
        e,
        stackTrace: st,
        context: 'openStream(idx=$index)',
      );
      _failoverOrShowError('Error al abrir flujo');
    }
  }

  Future<void> _resolveAndPlayVodItem(
    VodItem item, {
    bool applyInitialSeek = false,
  }) async {
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _smartSkipDeferred.cancel();
    _subtitleDeferred.cancel();
    _triedCrossProviderFallback = false;
    // 0. ¿Ya está descargada en la bóveda offline? 0 ms, 0 MB de datos móviles.
    if (await _tryOpenOfflineMovie(item, applyInitialSeek: applyInitialSeek)) {
      return;
    }
    if (!mounted) return;
    if (!_enforcePlaybackLicenseGuard(isOfflineLocal: false)) return;

    // 0.5. ¿Ya está PRECALENTADA desde VodDetailModal? Arranque instantáneo (<300 ms)!
    setState(() {
      _resolving = true;
      _buffering = true;
      _hasVideo = false;
      _error = null;
      _tried.clear();
      _statusMessage = 'Preparando reproducción...';
    });
    final warmed = await VodPlaybackWarmupService.instance.consumeOrAttach(
      item.id,
      waitIfInFlight: const Duration(seconds: 5),
    );
    if (!mounted) {
      if (warmed != null) {
        HlsStreamProxy.instance.releaseSession(warmed.sessionId);
      }
      return;
    }
    if (warmed != null && warmed.sources.isNotEmpty) {
      final rawPlayables = [
        for (final s in warmed.sources)
          Playable(
            s.quality.isEmpty ? 'Servidor HD' : s.quality,
            s.url,
            headers: s.headers,
            subtitles: s.subtitles,
          ),
      ];
      _activePlayables = _prioritizePlayablesByAudio(rawPlayables);
      if (!applyInitialSeek) _initialSeekDone = true;
      final samePrimary = _activePlayables.isNotEmpty &&
          _activePlayables.first.url == warmed.sources.first.url;
      if (samePrimary) {
        await _play(
          0,
          preloadedSessionId: warmed.sessionId,
          preloadedLocalUrl: warmed.localProxyUrl,
        );
      } else {
        HlsStreamProxy.instance.releaseSession(warmed.sessionId);
        await _play(0);
      }
      return;
    }

    setState(() {
      _statusMessage = 'Buscando servidores disponibles...';
    });

    final resolveSw = Stopwatch()..start();
    _switchTotalSw
      ..reset()
      ..start();
    _lastResolveMs = 0;

    final sources = await VodCatalogService().resolveAllPlaybackSources(
      item,
      null,
      (status) {
        if (mounted) {
          setState(
            () => _statusMessage = PlayerScreen.sanitizeStatusMessage(status),
          );
        }
      },
      _desiredSessionAudioLang,
    );
    _lastResolveMs = resolveSw.elapsedMilliseconds;

    if (!mounted) return;
    if (sources.isEmpty) {
      setState(() {
        _resolving = false;
        _buffering = false;
        _error =
            'Ningún servidor respondió con video válido para "${item.title}".';
      });
      return;
    }

    _activePlayables = _prioritizePlayablesByAudio([
      for (final s in sources)
        Playable(
          s.quality.isEmpty ? 'Servidor HD' : s.quality,
          s.url,
          headers: s.headers,
          subtitles: s.subtitles,
        ),
    ]);
    if (!applyInitialSeek) _initialSeekDone = true;
    await _preselectFastestServer();
    if (!mounted) return;
    await _play(0);
  }

  Future<void> _playEpisode(int index, {bool applyInitialSeek = false}) async {
    if (!_hasEpisodes || index < 0 || index >= widget.episodeList!.length) {
      return;
    }
    if (_hasVideo) {
      unawaited(_saveCurrentProgress(notifyListeners: false));
    }
    _flushTasteSession(completed: false);
    _sessionWatchedSec = 0;
    _sessionTasteFlushed = false;
    _cancelNextEpisodeCountdown();
    _stallTimer?.cancel();
    _rebufferTimer?.cancel();
    _smartSkipDeferred.cancel();
    _subtitleDeferred.cancel();
    _triedCrossProviderFallback = false;
    _didCodecFallbackForCurrent = false;
    _resumePositionOverride = null;
    _initialSeekDone = !applyInitialSeek;
    _initialSeekAttempts = 0;
    _lastRequestedSeekTarget = null;
    _preloadTriggerTimer?.cancel();
    _preloadScheduledForCurrent = false;
    _wasPlayingBeforeScrub = false;
    _scrubThumbBytes = null;
    _scrubThumbMs = null;
    _scrubThumbAtMs = null;
    _scrubSessionGen++;
    unawaited(_scrubThumbEngine.reset());

    final ep = widget.episodeList![index];
    final item = widget.vodItem;

    // 0. ¿Ya está descargado en la bóveda offline? 0 ms, 0 MB, Modo Avión 100 %.
    if (item != null) {
      if (await _tryOpenOfflineEpisode(
        item,
        ep,
        index,
        applyInitialSeek: applyInitialSeek,
      )) {
        return;
      }
      if (!mounted) return;
    }
    if (!_enforcePlaybackLicenseGuard(isOfflineLocal: false)) return;

    // 1. ¿Ya está PRECARGADO en segundo plano? ¡Salto instantáneo <300 ms!
    if (item != null) {
      final preloaded = NextEpisodePreloader.instance.consumeIfReady(
        item.id,
        ep,
        preferredAudioLang: _desiredSessionAudioLang,
      );
      if (preloaded != null && preloaded.sources.isNotEmpty) {
        setState(() {
          _episodeIndex = index;
          _activeSubtitle =
              'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.title}';
          _resetSmartSkipForNewEpisode();
          _nextOverlayDismissed = false;
          _tried.clear();
        });
        final rawPlayables = [
          for (final s in preloaded.sources)
            Playable(
              s.quality.isEmpty ? 'Servidor HD' : s.quality,
              s.url,
              headers: s.headers,
              subtitles: s.subtitles,
            ),
        ];
        _activePlayables = _prioritizePlayablesByAudio(rawPlayables);
        if (!applyInitialSeek) _initialSeekDone = true;
        final samePrimary = _activePlayables.isNotEmpty &&
            _activePlayables.first.url == preloaded.sources.first.url;
        if (samePrimary) {
          final mb = (preloaded.bytesCached / (1024 * 1024));
          _showHudToast(
            mb >= 0.5
                ? '⚡ Ep. ${ep.episodeNumber} precargado (${mb.toStringAsFixed(1)} MB) · al instante'
                : '⚡ Ep. ${ep.episodeNumber} listo al instante',
          );
          await _play(
            0,
            preloadedSessionId: preloaded.sessionId,
            preloadedLocalUrl: preloaded.localProxyUrl,
          );
        } else {
          HlsStreamProxy.instance.releaseSession(preloaded.sessionId);
          await _play(0);
        }
        return;
      }

      // 1.5. ¿Ya está PRECALENTADO desde VodDetailModal? Arranque instantáneo!
      final warmed = await VodPlaybackWarmupService.instance.consumeOrAttach(
        item.id,
        episode: ep,
        waitIfInFlight: const Duration(seconds: 5),
      );
      if (!mounted) {
        if (warmed != null) {
          HlsStreamProxy.instance.releaseSession(warmed.sessionId);
        }
        return;
      }
      if (warmed != null && warmed.sources.isNotEmpty) {
        setState(() {
          _episodeIndex = index;
          _activeSubtitle =
              'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.title}';
          _resetSmartSkipForNewEpisode();
          _nextOverlayDismissed = false;
          _tried.clear();
        });
        final rawPlayables = [
          for (final s in warmed.sources)
            Playable(
              s.quality.isEmpty ? 'Servidor HD' : s.quality,
              s.url,
              headers: s.headers,
              subtitles: s.subtitles,
            ),
        ];
        _activePlayables = _prioritizePlayablesByAudio(rawPlayables);
        if (!applyInitialSeek) _initialSeekDone = true;
        final samePrimary = _activePlayables.isNotEmpty &&
            _activePlayables.first.url == warmed.sources.first.url;
        if (samePrimary) {
          await _play(
            0,
            preloadedSessionId: warmed.sessionId,
            preloadedLocalUrl: warmed.localProxyUrl,
          );
        } else {
          HlsStreamProxy.instance.releaseSession(warmed.sessionId);
          await _play(0);
        }
        return;
      }
    }

    if (!mounted) return;
    setState(() {
      _episodeIndex = index;
      _activeSubtitle =
          'T${ep.seasonNumber} · Ep. ${ep.episodeNumber} — ${ep.title}';
      _resolving = true;
      _buffering = true;
      _hasVideo = false;
      _error = null;
      _resetSmartSkipForNewEpisode();
      _nextOverlayDismissed = false;
      _tried.clear();
      _statusMessage = 'Resolviendo Episodio ${ep.episodeNumber}...';
    });

    if (ep.sources.isNotEmpty) {
      _activePlayables = _prioritizePlayablesByAudio([
        for (final s in ep.sources)
          Playable(
            s.quality.isEmpty ? 'Servidor HD' : s.quality,
            s.url,
            headers: s.headers,
            subtitles: s.subtitles,
          ),
      ]);
      if (!applyInitialSeek) _initialSeekDone = true;
      await _preselectFastestServer();
      if (!mounted) return;
      await _play(0);
      return;
    }

    if (item == null) {
      setState(() {
        _resolving = false;
        _buffering = false;
        _error = 'No se encontraron fuentes para este episodio.';
      });
      return;
    }

    final epResolveSw = Stopwatch()..start();
    _switchTotalSw
      ..reset()
      ..start();
    _lastResolveMs = 0;

    final sources = await VodCatalogService().resolveAllPlaybackSources(
      item,
      ep,
      (status) {
        if (mounted) {
          setState(
            () => _statusMessage = PlayerScreen.sanitizeStatusMessage(status),
          );
        }
      },
      _desiredSessionAudioLang,
    );
    _lastResolveMs = epResolveSw.elapsedMilliseconds;

    if (!mounted) return;
    if (sources.isEmpty) {
      setState(() {
        _resolving = false;
        _buffering = false;
        _error =
            'Ningún servidor respondió para T${ep.seasonNumber}·E${ep.episodeNumber}.\nPrueba el siguiente episodio o reintenta.';
      });
      return;
    }

    _activePlayables = _prioritizePlayablesByAudio([
      for (final s in sources)
        Playable(
          s.quality.isEmpty ? 'Servidor HD' : s.quality,
          s.url,
          headers: s.headers,
          subtitles: s.subtitles,
        ),
    ]);
    if (!applyInitialSeek) _initialSeekDone = true;
    await _preselectFastestServer();
    if (!mounted) return;
    await _play(0);
  }

  Future<void> _playChannelAt(int index) async {
    if (!_hasChannels) return;
    _switchTotalSw
      ..reset()
      ..start();
    _lastResolveMs = 0;
    final safeIdx =
        ((index % widget.channelList!.length) + widget.channelList!.length) %
            widget.channelList!.length;
    final ch = widget.channelList![safeIdx];
    _channelIndex = safeIdx;
    _activeTitle = ch.name;
    _activeSubtitle = ch.group;
    _tried.clear();
    _activePlayables = [
      for (final s in ch.sources)
        Playable(
          s.quality.isEmpty ? 'Señal En Vivo' : s.quality,
          s.url,
          headers: s.headers,
        ),
    ];
    if (_activePlayables.isEmpty) {
      setState(() {
        _error = 'Este canal no tiene señales disponibles.';
        _buffering = false;
      });
      return;
    }
    await _play(0);
  }

  void _startNextEpisodeCountdown({int seconds = 5}) {
    _nextCountdownTimer?.cancel();
    setState(() {
      _nextOverlayVisible = true;
      _nextCountdown = seconds;
    });
    _nextCountdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_nextCountdown <= 1) {
        t.cancel();
        _playEpisode(_episodeIndex + 1);
      } else {
        setState(() => _nextCountdown--);
      }
    });
  }

  void _cancelNextEpisodeCountdown({bool dismiss = false}) {
    _nextCountdownTimer?.cancel();
    if (mounted) {
      setState(() {
        _nextOverlayVisible = false;
        if (dismiss) _nextOverlayDismissed = true;
      });
    }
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
