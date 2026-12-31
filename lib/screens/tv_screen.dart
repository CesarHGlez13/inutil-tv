import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' hide Playable;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import '../services/app_settings_service.dart';
import '../services/artwork_cache_service.dart';
import '../services/device_control_service.dart';
import '../services/epg_service.dart';
import '../services/license_guard.dart';
import '../services/fullscreen_playback_coordinator.dart';
import '../services/inutil_cloud_backup_service.dart';
import '../services/inutix_tv_channel_health_service.dart';
import '../services/network_config_service.dart';
import '../services/playback_quality_and_timing.dart';
import '../services/profile_service.dart';
import '../services/remote_catalog_service.dart';
import '../services/sleep_timer_service.dart';
import '../services/stream_validator.dart';
import '../services/tv_daily_usage_service.dart';
import '../services/tv_mode_service.dart';
import '../services/tv_remote_service.dart';
import '../services/xuper_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../theme/inutil_icons.dart';
import '../widgets/fast_artwork.dart';
import '../widgets/inutil_sleep_timer_sheet.dart';
import '../widgets/tv_focusable.dart';
import '../widgets/tv_remote_sheet.dart';
import 'player_screen.dart';

part 'tv_screen_fullscreen_players.dart';
part 'tv_screen_channel_list.dart';

/// Pantalla "TV en Vivo" de InútilTV v3.2.1 — estilo Inútil Music:
/// - 1,183 canales verificados por bytes reales + auto-sincronización de respaldos.
/// - CERO reproducción doble al pasar a pantalla completa o al cambiar de pestaña
///   dentro de `IndexedStack` (pausa y silencia automáticamente cuando `isTabActive`
///   es `false` o la app pasa a segundo plano).
class TvScreen extends StatefulWidget {
  final Channel? initialChannel;
  final bool isTabActive;
  final String? initialCategory;
  final int categoryRequestSeq;

  const TvScreen({
    super.key,
    this.initialChannel,
    this.isTabActive = true,
    this.initialCategory,
    this.categoryRequestSeq = 0,
  });

  @override
  State<TvScreen> createState() => _TvScreenState();
}

class _TvScreenState extends State<TvScreen> with WidgetsBindingObserver {
  static const _recentKey = 'inutiltv_recent_channels_v1';

  static const List<String> _sportsSubTabs = [
    'Destacados',
    'ESPN · Fox · Claro',
    'Fútbol',
    'NFL · NBA · MLB',
    'UFC · Box · MMA',
    'Motor y Otros',
    'Todos',
  ];

  final _service = XuperService();
  final _searchCtl = TextEditingController();
  late final FocusNode _searchFocus = TvFocusable.createTextFieldFocusNode(
    controller: _searchCtl,
    tvKeyboardTitle: 'Buscar canales de TV',
    onChanged: (_) => setState(_applyFilters),
  );
  final List<StreamSubscription<dynamic>> _subs = [];

  // El reproductor de TV en Vivo es *destruible*: se libera por completo
  // (no sólo se detiene) mientras hay una película a pantalla completa,
  // porque las TV Box de 2 GB (Onn 4K) apenas dejan un decodificador
  // MediaCodec libre. Si el de TV queda vivo, la película cae a
  // decodificación por software y se ve trabada.
  Player? _player;
  VideoController? _videoController;
  final List<StreamSubscription<dynamic>> _playerSubs = [];
  Future<void>? _releasingPlayer;
  bool _usingZeroCopyTv = false;
  bool _disposed = false;

  // Cada VideoController necesita su propia vista nativa: al crear un
  // reproductor nuevo cambiamos esta época para que Flutter re-monte <Video>.
  int _videoEpoch = 0;
  // El canal quedó sin señal porque el reproductor se destruyó (película a
  // pantalla completa / pestaña de fondo): hay que volver a sintonizarlo.
  bool _needsRetune = false;

  List<Channel> _all = [];
  List<Channel> _shown = [];
  List<String> _categories = [];
  String _selectedCategory = 'Todos';
  String _selectedSportsSub = 'Destacados';
  Set<String> _favorites = {};
  List<String> _recentIds = [];
  Channel? _currentChannel;
  int _sourceIndex = 0;
  bool _playerLoading = true;
  bool _hasVideo = false;
  String _detectedQuality = '';
  BoxFit _fit = BoxFit.contain;
  bool _showLandscapeControls = true;
  bool _mobileFullscreen = false;
  bool _mobileFsLocked = false;
  bool _mobileMuted = false;
  Timer? _landscapeHideTimer;

  // Modo pantalla completa instantánea (0 ms, sin iconos) para Smart TV / TV Box
  bool _tvFullscreen = false;
  bool _tvMiniGuideOpen = false;
  bool _tvZapBannerVisible = false;
  String? _tvFsToast;
  Timer? _tvZapBannerTimer;
  Timer? _tvFsToastTimer;
  Timer? _tuneWatchdogTimer;
  final Stopwatch _channelSwitchSw = Stopwatch();
  String _channelTimingSrc = '';
  bool _channelTimingLogged = false;
  final Set<String> _repairedChannelIds = {};
  final Set<String> _tokenRefreshRetried = {};
  bool _hadVideoOnCurrentSource = false;
  bool _repairingChannel = false;
  final FocusNode _tvFullscreenFocus = FocusNode();
  final FocusNode _tvFullscreenBtnFocus = FocusNode();
  final ScrollController _channelListScroll = ScrollController();

  bool get _isSportsCategory =>
      _selectedCategory.toLowerCase().contains('deport');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _createPlayer();

    DeviceControlService.setKeepScreenOn(true);

    _subs.add(SleepTimerService.instance.onExpired.listen((reason) {
      if (!mounted) return;
      _player?.pause();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(reason), duration: const Duration(seconds: 3)),
      );
    }));

    // TV en Vivo libera TODO su reproductor mientras haya una película a
    // pantalla completa (los decodificadores MediaCodec son limitados).
    FullscreenPlaybackCoordinator.instance.isActive
        .addListener(_onFullscreenActiveChanged);
    InutilTvCloudBackupService.instance.addListener(_onCloudBackupUpdated);
    _service.addListener(_onCatalogUpdated);
    EpgService.instance.addListener(_onEpgOrProfileUpdated);
    ProfileService.instance.addListener(_onEpgOrProfileUpdated);
    NetworkConfigService.instance.addTransportHandoffListener(
      _onNetworkTransportHandoff,
    );
    unawaited(EpgService.instance.syncIfStale());

    if (widget.initialCategory != null && widget.initialCategory!.isNotEmpty) {
      _selectedCategory = widget.initialCategory!;
    }
    _bootstrap();
  }

  void _onCatalogUpdated() {
    if (!mounted) return;
    final fresh = _service.channels;
    final cats = _service.getLiveCategories();
    setState(() {
      _all = fresh;
      _categories = cats;
      if (!_categories.contains(_selectedCategory) && _categories.isNotEmpty) {
        _selectedCategory = _categories.first;
      }
      _applyFilters();
    });
  }

  DateTime? _lastObservedRestoreAt;

  void _onCloudBackupUpdated() {
    final restoredAt = InutilTvCloudBackupService.instance.lastRestoreAt;
    if (restoredAt == null || restoredAt == _lastObservedRestoreAt) return;
    _lastObservedRestoreAt = restoredAt;
    unawaited(_reloadFavoritesFromDisk());
  }

  Future<void> _reloadFavoritesFromDisk() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final favs = prefs.getStringList('inutiltv_favorite_channels') ?? [];
      final recents = prefs.getStringList(_recentKey) ?? [];
      if (!mounted) return;
      setState(() {
        _favorites = favs.toSet();
        _recentIds = recents;
        if (_selectedCategory == 'Favoritos') _applyFilters();
      });
    } catch (_) {}
  }

  /// Crea el reproductor de TV en Vivo con su salida de vídeo nativa.
  void _createPlayer() {
    final settings = AppSettingsService.instance;
    final isTv = TvModeService.instance.isTv;
    final cfg = PlayerScreen.resolveVideoControllerConfig(
      isTv: isTv,
      hwAcceleration: settings.hwAcceleration,
      forceSoftwareFallback: false,
    );
    _usingZeroCopyTv = isTv && cfg.vo == 'mediacodec_embed';
    final player = Player(
      configuration: PlayerConfiguration(
        logLevel: MPVLogLevel.warn,
        // En TV Box de 2 GB RAM (ej. Onn 4K) evita disparar zram/swap.
        bufferSize: isTv ? 10 * 1024 * 1024 : settings.bufferSizeBytes,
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
    _player = player;
    _videoController = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        // En Smart TV / TV Box (Amlogic/ARMv7), `vo=mediacodec_embed` +
        // `hwdec=mediacodec` renderiza directo en hardware (zero-copy) evitando
        // el cuello de botella de `mediacodec-copy` (~94% CPU en un núcleo), y
        // conmuta automáticamente a `vo=gpu` + `hwdec=no` si el hardware se colgó.
        vo: cfg.vo,
        hwdec: cfg.hwdec,
        enableHardwareAcceleration: cfg.enableHardwareAcceleration,
        // Sin esto, tras destruir y recrear el reproductor la superficie
        // queda enganchada a la vista anterior y deja de llegar vídeo nuevo:
        // la imagen se congela aunque el audio siga avanzando.
        androidAttachSurfaceAfterVideoParameters: false,
      ),
    );
    // Reproductor nuevo -> vista nativa nueva.
    _videoEpoch++;

    _playerSubs.add(player.stream.error.listen((e) {
      if (!mounted) return;
      if (PlayerScreen.isBenignPlaybackError(e)) return;
      _handleChannelStreamFailure();
    }));

    _playerSubs.add(player.stream.videoParams.listen((params) {
      if (!mounted) return;
      final w = params.w ?? 0;
      final h = params.h ?? 0;
      if (w > 0 && h > 0) {
        _tuneWatchdogTimer?.cancel();
        _markCurrentChannelAlive();
        if (!_channelTimingLogged && _channelSwitchSw.isRunning) {
          _channelTimingLogged = true;
          final elapsed = _channelSwitchSw.elapsedMilliseconds;
          _channelSwitchSw.stop();
          PlaybackQualityAndTiming.emitTimingLog(
            resolveMs: 0,
            loadMs: elapsed,
            totalMs: elapsed,
            src: _channelTimingSrc,
          );
        }
        final label = PlaybackQualityAndTiming.formatDecodedVideoBadge(
          width: w,
          height: h,
          colormatrix: params.colormatrix,
          gamma: params.gamma,
          primaries: params.primaries,
        );
        setState(() {
          _hasVideo = true;
          _playerLoading = false;
          _detectedQuality = label;
        });
      }
    }));

    _playerSubs.add(player.stream.buffering.listen((buffering) {
      if (!mounted) return;
      setState(() => _playerLoading = buffering);
    }));

    _playerSubs.add(player.stream.position.listen((pos) {
      if (!mounted) return;
      if (pos > const Duration(milliseconds: 500) && !_hasVideo) {
        _tuneWatchdogTimer?.cancel();
        _markCurrentChannelAlive();
        if (!_channelTimingLogged && _channelSwitchSw.isRunning) {
          _channelTimingLogged = true;
          final elapsed = _channelSwitchSw.elapsedMilliseconds;
          _channelSwitchSw.stop();
          PlaybackQualityAndTiming.emitTimingLog(
            resolveMs: 0,
            loadMs: elapsed,
            totalMs: elapsed,
            src: _channelTimingSrc,
          );
        }
        setState(() {
          _hasVideo = true;
          _playerLoading = false;
        });
      }
    }));
  }

  /// Destruye por completo el reproductor de TV en Vivo: libera el
  /// decodificador MediaCodec, la superficie nativa y los hilos de mpv.
  /// Serializado en `_releasingPlayer` y con timeouts estrictos de 2 s para
  /// evitar crear 2 instancias MediaCodec simultáneas en TV Box de 2 GB.
  Future<void> _releasePlayer() async {
    _tuneWatchdogTimer?.cancel();
    final existing = _releasingPlayer;
    final player = _player;
    final controller = _videoController;
    if (player == null && controller == null) {
      if (existing != null) await existing;
      return;
    }
    _needsRetune = _currentChannel != null;
    _player = null;
    _videoController = null;
    final wasZeroCopy = _usingZeroCopyTv;
    _usingZeroCopyTv = false;
    _hasVideo = false;
    _playerLoading = true;
    final subs = List.of(_playerSubs);
    _playerSubs.clear();
    final future = () async {
      if (existing != null) {
        try {
          await existing;
        } catch (_) {}
      }
      for (final s in subs) {
        try {
          await s.cancel();
        } catch (_) {}
      }
      try {
        await player?.stop().timeout(const Duration(seconds: 2));
        await player?.dispose().timeout(const Duration(seconds: 2));
      } on TimeoutException {
        if (wasZeroCopy) {
          PlayerScreen.markTvZeroCopyPoisoned();
          debugPrint(
            '[TvScreen] mediacodec_embed tardó >2s al liberar; activando modo seguro',
          );
        }
      } catch (_) {}
    }();
    _releasingPlayer = future;
    await future;
    if (identical(_releasingPlayer, future)) {
      _releasingPlayer = null;
    }
    if (mounted && !_disposed) setState(() {});
  }

  /// Vuelve a crear el reproductor de TV en Vivo si ya no hay ninguna
  /// reproducción a pantalla completa que necesite el decodificador.
  Future<void> _maybeRecreatePlayer() async {
    final pending = _releasingPlayer;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    if (!mounted || _disposed || _player != null) return;
    if (FullscreenPlaybackCoordinator.instance.isActive.value) return;
    _createPlayer();
    setState(() {});
  }

  void _onFullscreenActiveChanged() {
    if (!mounted || _disposed) return;
    if (FullscreenPlaybackCoordinator.instance.isActive.value) {
      unawaited(_releasePlayer());
      return;
    }
    unawaited(_maybeRecreatePlayer().then((_) {
      // Cerraron la película: reanuda el canal que estaba sintonizado.
      if (mounted &&
          !_disposed &&
          _needsRetune &&
          _player != null &&
          widget.isTabActive &&
          _currentChannel != null) {
        _switchChannel(_currentChannel!, sourceIndex: _sourceIndex);
      }
    }));
  }

  /// El <Video> de media_kit, sólo mientras existe el reproductor.
  ///
  /// [tag] identifica el sitio de la interfaz y `_videoEpoch` cambia cada vez
  /// que se crea un reproductor: la clave nueva obliga a Flutter a desmontar la
  /// vista nativa vieja, porque el `Video` de media_kit no reacciona al cambio
  /// de controlador en `didUpdateWidget`.
  Widget _buildVideo({BoxFit fit = BoxFit.contain, required String tag}) {
    final vc = _videoController;
    if (vc == null) return const SizedBox.shrink();
    return Video(
      key: ValueKey('tv_video_${tag}_$_videoEpoch'),
      controller: vc,
      fit: fit,
      controls: NoVideoControls,
    );
  }

  @override
  void didUpdateWidget(covariant TvScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.categoryRequestSeq != oldWidget.categoryRequestSeq &&
        widget.initialCategory != null &&
        widget.initialCategory!.isNotEmpty) {
      setState(() {
        _selectedCategory = widget.initialCategory!;
        _applyFilters();
      });
    }
    if (oldWidget.isTabActive != widget.isTabActive) {
      if (!widget.isTabActive) {
        if (_tvFullscreen) {
          _tvFullscreen = false;
          _tvMiniGuideOpen = false;
          AppSettingsService.instance.immersiveLandscape.value = false;
          TvRemoteService.instance.registerActivePlayerHandler(null);
        }
        if (_mobileFullscreen) {
          _mobileFullscreen = false;
          _mobileFsLocked = false;
          AppSettingsService.instance.immersiveLandscape.value = false;
          SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
          if (!TvModeService.instance.isTv) {
            SystemChrome.setPreferredOrientations(DeviceOrientation.values);
          }
        }
        _pauseEmbeddedForBackground();
      } else {
        _resumeEmbeddedIfVisible();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // Cierre de sesión: es el momento de mandar al relay el acumulado del día.
      unawaited(TvDailyUsageService.instance.flush());
      _pauseEmbeddedForBackground();
    } else if (state == AppLifecycleState.resumed && widget.isTabActive) {
      _resumeEmbeddedIfVisible();
    }
  }

  void _pauseEmbeddedForBackground() {
    _landscapeHideTimer?.cancel();
    DeviceControlService.setKeepScreenOn(false);
    // Liberar el decodificador hardware (MediaCodec) al salir de En Vivo
    // evita que Android tenga que reclamar el VPU al abrir una película.
    // Con `stop()` no basta: en las cajas de 2 GB el hilo de la salida
    // `mediacodec_embed` sigue girando al 100 % de un núcleo y la siguiente
    // reproducción se ve trabada, así que destruimos el reproductor.
    if (FullscreenPlaybackCoordinator.instance.isActive.value) return;
    _releasePlayer();
  }

  void _resumeEmbeddedIfVisible() {
    if (!mounted || !widget.isTabActive) return;
    DeviceControlService.setKeepScreenOn(true);
    _maybeRecreatePlayer();
    if (_player == null) return;
    // Siempre re-sintoniza: el reproductor pudo haberse destruido en el fondo.
    _needsRetune = false;
    try {
      if (_currentChannel != null) {
        _switchChannel(_currentChannel!, sourceIndex: _sourceIndex);
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchCtl.dispose();
    _searchFocus.dispose();
    _tvFullscreenFocus.dispose();
    _tvFullscreenBtnFocus.dispose();
    _channelListScroll.dispose();
    _landscapeHideTimer?.cancel();
    _tvZapBannerTimer?.cancel();
    _tvFsToastTimer?.cancel();
    _tuneWatchdogTimer?.cancel();
    if (_tvFullscreen) {
      TvRemoteService.instance.registerActivePlayerHandler(null);
    }
    for (final s in _subs) {
      s.cancel();
    }
    AppSettingsService.instance.immersiveLandscape.value = false;
    DeviceControlService.setKeepScreenOn(false);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (!TvModeService.instance.isTv) {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
    FullscreenPlaybackCoordinator.instance.isActive
        .removeListener(_onFullscreenActiveChanged);
    InutilTvCloudBackupService.instance.removeListener(_onCloudBackupUpdated);
    _service.removeListener(_onCatalogUpdated);
    EpgService.instance.removeListener(_onEpgOrProfileUpdated);
    ProfileService.instance.removeListener(_onEpgOrProfileUpdated);
    NetworkConfigService.instance.removeTransportHandoffListener(
      _onNetworkTransportHandoff,
    );
    for (final s in _playerSubs) {
      s.cancel();
    }
    _playerSubs.clear();
    _disposed = true;
    final pendingRelease = _releasingPlayer;
    final p = _player;
    final wasZeroCopy = _usingZeroCopyTv;
    _player = null;
    _videoController = null;
    Future.microtask(() async {
      if (pendingRelease != null) {
        try {
          await pendingRelease;
        } catch (_) {}
      }
      if (p == null) return;
      try {
        await p.stop().timeout(const Duration(seconds: 2));
        await p.dispose().timeout(const Duration(seconds: 2));
      } on TimeoutException {
        if (wasZeroCopy) {
          PlayerScreen.markTvZeroCopyPoisoned();
        }
      } catch (_) {}
    });
    super.dispose();
  }

  Future<void> _bootstrap() async {
    _categories = _service.getLiveCategories();
    final channels = await _service.getLiveChannels();
    final prefs = await SharedPreferences.getInstance();
    final favs = prefs.getStringList('inutiltv_favorite_channels') ?? [];
    final recents = prefs.getStringList(_recentKey) ?? [];

    if (!mounted) return;
    setState(() {
      _all = channels;
      _favorites = favs.toSet();
      _recentIds = recents;
      if (!_categories.contains(_selectedCategory) && _categories.isNotEmpty) {
        _selectedCategory = _categories.first;
      }
      _applyFilters();
    });

    if (channels.isNotEmpty) {
      final startCh = widget.initialChannel ??
          _findChannelById(recents.isNotEmpty ? recents.first : '') ??
          channels.first;
      _switchChannel(startCh);
    }
  }

  Channel? _findChannelById(String id) {
    if (id.isEmpty) return null;
    for (final c in _all) {
      if (c.id == id) return c;
    }
    return null;
  }

  Future<void> _recordRecent(Channel ch) async {
    _recentIds.remove(ch.id);
    _recentIds.insert(0, ch.id);
    if (_recentIds.length > 10) {
      _recentIds = _recentIds.take(10).toList();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_recentKey, _recentIds);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  Future<void> _toggleFavorite(Channel ch) async {
    setState(() {
      if (_favorites.contains(ch.id)) {
        _favorites.remove(ch.id);
      } else {
        _favorites.add(ch.id);
      }
      if (_selectedCategory == 'Favoritos') _applyFilters();
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        'inutiltv_favorite_channels', _favorites.toList());
    InutilTvCloudBackupService.instance.schedulePush();
  }

  // Excluye falsos positivos (dardos, strongman, canales en turco/alemán)
  static final RegExp _reSportsNoise = RegExp(
    r'\b(darts?|heldinnen|strongman|turk|turkey|türk)\b',
  );
  static final RegExp _reEspnFox = RegExp(
    r'\b(espn|fox\s+sports?|claro\s+sports?|tudn)\b',
  );
  static final RegExp _reFootball = RegExp(
    r'\b(tudn|espn|fox\s+sports?|claro\s+sports?|tnt\s+sports?|tyc|dsports?|'
    r'directv|win\s+sports?|goltv|gol\s+tv|tigo\s+sports?|azteca\s+deportes?|'
    r'vix.*liga|liga\s+mx|bein\s+sports?(?:\s+xtra|\s+usa)?|laliga|futbol|soccer)\b',
  );
  static final RegExp _reUsaLeagues = RegExp(
    r'\b(nba|nfl|mlb|nhl|espn)\b',
  );
  static final RegExp _reCombat = RegExp(
    r'\b(ufc|boxing|boxeo|wwe|fightbox|fight|mma|combat|bellator|kickboxing)\b',
  );
  static final RegExp _reMotorAndMore = RegExp(
    r'\b(f1|formula\s*1|motorsport|motor|racing|nascar|motogp|red\s+bull|eurosport|tennis|golf|outdoor)\b',
  );
  static final RegExp _reSportsFeatured = RegExp(
    r'\b(espn|fox\s+sports?|tudn|claro\s+sports?|tnt\s+sports?|tyc|dsports?|'
    r'directv|win\s+sports?|goltv|tigo\s+sports?|azteca\s+deportes?|'
    r'bein\s+sports?\s+(xtra|usa)|eurosport|nba|nfl|mlb|ufc|fightbox|red\s+bull)\b',
  );

  bool _matchesSportsSub(Channel ch, String sub) {
    final n = StreamValidator.stripAccents(ch.name).toLowerCase();
    if (sub != 'Todos' && _reSportsNoise.hasMatch(n)) return false;
    switch (sub) {
      case 'ESPN · Fox · Claro':
        return _reEspnFox.hasMatch(n);
      case 'Fútbol':
        return _reFootball.hasMatch(n);
      case 'NFL · NBA · MLB':
        return _reUsaLeagues.hasMatch(n);
      case 'UFC · Box · MMA':
        return _reCombat.hasMatch(n);
      case 'Motor y Otros':
        return _reMotorAndMore.hasMatch(n);
      case 'Destacados':
        return _reSportsFeatured.hasMatch(n);
      default:
        return true;
    }
  }

  void _onEpgOrProfileUpdated() {
    if (!mounted) return;
    setState(_applyFilters);
  }

  void _recallLastChannel() {
    final prevId =
        EpgService.instance.previousChannelId(_currentChannel?.id ?? '');
    if (prevId == null) return;
    final prev = _findChannelById(prevId);
    if (prev != null && ProfileService.instance.isChannelAllowed(prev)) {
      _switchChannel(prev);
    }
  }

  void _applyFilters() {
    final q = _searchCtl.text.trim().toLowerCase();
    var list = _all;
    if (ProfileService.instance.isKidsMode) {
      list = list.where(ProfileService.instance.isChannelAllowed).toList();
    }

    if (_selectedCategory == 'Favoritos') {
      list = list.where((c) => _favorites.contains(c.id)).toList();
    } else if (_selectedCategory != 'Todos') {
      list = list.where((c) => c.group == _selectedCategory).toList();
      if (_isSportsCategory && q.isEmpty && _selectedSportsSub != 'Todos') {
        list = list
            .where((c) => _matchesSportsSub(c, _selectedSportsSub))
            .toList();
      }
    }

    if (q.isNotEmpty) {
      list = list
          .where((c) =>
              c.name.toLowerCase().contains(q) ||
              c.group.toLowerCase().contains(q) ||
              c.country.toLowerCase().contains(q))
          .toList();
    }

    _shown = list;
  }

  void _markCurrentChannelAlive() {
    final ch = _currentChannel;
    if (ch == null || ch.sources.isEmpty) return;
    final alreadyReported = _hadVideoOnCurrentSource;
    _hadVideoOnCurrentSource = true;
    final idx = _sourceIndex.clamp(0, ch.sources.length - 1);
    DeadStreamRegistry.instance.recordAlive(ch.sources[idx].url);
    if (!alreadyReported) {
      InutixTvChannelHealthService.instance.recordOutcome(
        channelId: ch.id,
        channelName: ch.name,
        sourceIndex: idx,
        sourceUrl: ch.sources[idx].url,
        ok: true,
        startupMs: _channelSwitchSw.elapsedMilliseconds,
      );
    }
  }

  bool _isDynamicTokenLiveUrl(String url) {
    final l = url.toLowerCase();
    return l.contains('mdstrm.com') ||
        l.contains('ottera.tv') ||
        l.contains('ot=') ||
        l.contains('ote=');
  }

  void _handleChannelStreamFailure() {
    if (!mounted) return;
    _tuneWatchdogTimer?.cancel();
    final ch = _currentChannel;
    if (ch == null || ch.sources.isEmpty) return;

    final failedIdx = _sourceIndex.clamp(0, ch.sources.length - 1);
    final failedUrl = ch.sources[failedIdx].url;
    final retryKey = '${ch.id}#$failedIdx';

    // Si la señal ya había reproducido video (o usa tokens one-time `ot/ote`
    // como `mdstrm.com` / `ottera.tv`), reabrimos la URL maestra original del
    // canal una vez para regenerar el token en vez de quedar en la sub-URL expirada.
    if ((_hadVideoOnCurrentSource || _isDynamicTokenLiveUrl(failedUrl)) &&
        _tokenRefreshRetried.add(retryKey)) {
      _showTvFsToast('Renovando señal en vivo...');
      _switchChannel(ch, sourceIndex: failedIdx, preserveTokenRetry: true);
      return;
    }

    DeadStreamRegistry.instance.recordDead(failedUrl);
    InutixTvChannelHealthService.instance.recordOutcome(
      channelId: ch.id,
      channelName: ch.name,
      sourceIndex: failedIdx,
      sourceUrl: failedUrl,
      ok: false,
      errorCode: 'stream_failed',
    );

    if (_sourceIndex + 1 < ch.sources.length) {
      _showTvFsToast('Probando señal alterna...');
      _switchChannel(ch, sourceIndex: _sourceIndex + 1);
      return;
    }

    if (!_repairingChannel && _repairedChannelIds.add(ch.id)) {
      _repairingChannel = true;
      _showTvFsToast('Buscando señal de respaldo en vivo...');
      unawaited(
        XuperService().validateAndRepairChannel(ch).then((repaired) {
          if (!mounted || _currentChannel?.id != ch.id) return;
          if (repaired != null && repaired.sources.isNotEmpty) {
            _all = XuperService().channels;
            _applyFilters();
            _showTvFsToast('Señal reparada automáticamente');
            _switchChannel(repaired, sourceIndex: 0);
          } else {
            // Todas las fuentes de este canal fallaron y no hubo respaldo vivo:
            // lo ocultamos automáticamente de la lista para que no estorbe.
            XuperService().notifyDeadChannelsUpdated();
            setState(() => _playerLoading = false);
            _showTvFsToast('Señal temporalmente caída');
          }
        }).catchError((Object _) {
          if (mounted && _currentChannel?.id == ch.id) {
            setState(() => _playerLoading = false);
            _showTvFsToast('Señal temporalmente caída');
          }
        }).whenComplete(() {
          _repairingChannel = false;
        }),
      );
      return;
    }

    if (mounted) {
      XuperService().notifyDeadChannelsUpdated();
      setState(() => _playerLoading = false);
      _showTvFsToast('Señal temporalmente caída');
    }
  }

  void _applyLiveMpvProfile({String? effectiveUrl}) {
    final np = _player?.platform;
    if (np is! NativePlayer) return;
    final props = PlaybackQualityAndTiming.buildMpvProps(
      isCellular: NetworkConfigService.instance.isCellular,
      isTv: TvModeService.instance.isTv,
      isVod: false,
      ultraBuffer: AppSettingsService.instance.ultraBuffer,
      audioNormalize: AppSettingsService.instance.audioNormalize,
      liveTvPreview: true,
    );
    if (effectiveUrl != null) {
      props['proxy-url'] =
          NetworkConfigService.mpvProxyForUrl(effectiveUrl) ?? '';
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

  void _onNetworkTransportHandoff(
    NetworkTransport from,
    NetworkTransport to,
  ) {
    if (!mounted) return;
    // Actualizamos perfil libmpv al vuelo (buffer/timeout) sin cortar el video.
    _applyLiveMpvProfile();
  }

  void _switchChannel(
    Channel ch, {
    int sourceIndex = 0,
    bool preserveTokenRetry = false,
  }) {
    if (ch.sources.isEmpty) return;
    if (!preserveTokenRetry) {
      _tokenRefreshRetried.removeWhere((k) => k.startsWith('${ch.id}#'));
    }
    _hadVideoOnCurrentSource = false;
    final verdict = LicenseGuard.check(ProtectedFeature.liveTvChannel);
    if (!verdict.allowed) {
      unawaited(_player?.stop());
      if (mounted) {
        setState(() {
          _playerLoading = false;
          _hasVideo = false;
        });
        _showTvFsToast('Canal no disponible');
      }
      return;
    }
    _tuneWatchdogTimer?.cancel();
    final idx = sourceIndex.clamp(0, ch.sources.length - 1);
    final player = _player;
    if (player == null) {
      // El reproductor está liberado (película fullscreen o pestaña oculta):
      // recordar el canal y marcar `_needsRetune = true` en vez de dejar spinner infinito.
      _needsRetune = true;
      if (mounted) {
        setState(() {
          _currentChannel = ch;
          _sourceIndex = idx;
          _playerLoading = false;
          _hasVideo = false;
        });
      }
      return;
    }
    _needsRetune = false;
    final src = ch.sources[idx];
    final effectiveUrl = RemoteCatalogService.refreshFastSessionUrl(src.url);
    _channelSwitchSw
      ..reset()
      ..start();
    _channelTimingLogged = false;
    _channelTimingSrc = PlaybackQualityAndTiming.hostLabelForUrl(
      effectiveUrl,
      fallback: ch.name,
    );

    final tuneTimeout = NetworkConfigService.instance.isCellular
        ? const Duration(seconds: 8)
        : const Duration(seconds: 12);
    _tuneWatchdogTimer = Timer(tuneTimeout, () {
      if (!mounted || _hasVideo) return;
      if (_currentChannel?.id == ch.id && _sourceIndex == idx) {
        _handleChannelStreamFailure();
      }
    });

    setState(() {
      _currentChannel = ch;
      _sourceIndex = idx;
      _playerLoading = true;
      _hasVideo = false;
      _detectedQuality = '';
    });

    if (TvModeService.instance.isTv) {
      unawaited(
        TvRemoteService.instance.reportTvPlayback(
          isPlaying: true,
          title: ch.name,
          subtitle: ch.group.isNotEmpty ? ch.group : 'TV en Vivo',
          poster: ch.logo,
          isLive: true,
        ),
      );
    }

    unawaited(_recordRecent(ch));
    unawaited(EpgService.instance.recordChannelWatch(ch.id));

    _applyLiveMpvProfile(effectiveUrl: effectiveUrl);

    player.setVolume(100.0);
    unawaited(
      player
          .open(
            Media(
              effectiveUrl,
              httpHeaders: src.headers.isEmpty ? null : src.headers,
            ),
            play: true,
          )
          .timeout(tuneTimeout)
          .catchError((Object e) {
        if (e is TimeoutException && _usingZeroCopyTv) {
          PlayerScreen.markTvZeroCopyPoisoned();
        }
        if (mounted &&
            !_hasVideo &&
            _currentChannel?.id == ch.id &&
            _sourceIndex == idx) {
          _handleChannelStreamFailure();
        }
      }),
    );
  }

  void _nextChannel() {
    if (_shown.isEmpty) return;
    final curIdx = _shown.indexWhere((c) => c.id == _currentChannel?.id);
    final nextIdx = curIdx < 0 ? 0 : (curIdx + 1) % _shown.length;
    _switchChannel(_shown[nextIdx]);
    if (_tvFullscreen) {
      _showTvZapBanner();
    } else {
      _resetLandscapeHideTimer();
    }
  }

  void _previousChannel() {
    if (_shown.isEmpty) return;
    final curIdx = _shown.indexWhere((c) => c.id == _currentChannel?.id);
    final prevIdx = curIdx <= 0 ? _shown.length - 1 : curIdx - 1;
    _switchChannel(_shown[prevIdx]);
    if (_tvFullscreen) {
      _showTvZapBanner();
    } else {
      _resetLandscapeHideTimer();
    }
  }

  void _showTvZapBanner() {
    _tvZapBannerTimer?.cancel();
    if (!mounted) return;
    setState(() => _tvZapBannerVisible = true);
    _tvZapBannerTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _tvZapBannerVisible = false);
    });
  }

  void _showTvFsToast(String message) {
    _tvFsToastTimer?.cancel();
    if (!mounted) return;
    setState(() => _tvFsToast = message);
    _tvFsToastTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _tvFsToast = null);
    });
  }

  void _handleTvRemoteCommand(TvRemoteCommand cmd) {
    if (!mounted) return;
    switch (cmd.action) {
      case 'toggle_play':
        _player?.playOrPause();
        _showTvFsToast(
            (_player?.state.playing ?? false) ? 'Pausa' : 'Reproduciendo');
        break;
      case 'pause':
        _player?.pause();
        _showTvFsToast('Pausado desde tu celular');
        break;
      case 'play':
        _player?.play();
        _showTvFsToast('Reproduciendo');
        break;
      case 'volume_delta':
        final rawDelta = cmd.payload['delta'];
        final delta = (rawDelta is num
                ? rawDelta.toDouble()
                : double.tryParse('${rawDelta ?? ''}')) ??
            10.0;
        final nextVol =
            ((_player?.state.volume ?? 100.0) + delta).clamp(0.0, 100.0);
        _player?.setVolume(nextVol);
        _showTvFsToast('Volumen: ${nextVol.round()}%');
        break;
      case 'next_channel':
        _nextChannel();
        break;
      case 'prev_channel':
        _previousChannel();
        break;
      case 'stop':
        if (_tvFullscreen) _exitTvFullscreen();
        break;
    }
  }

  void _enterTvFullscreen() {
    if (_currentChannel == null) return;
    setState(() {
      _tvFullscreen = true;
      _tvMiniGuideOpen = false;
      _tvZapBannerVisible = true;
    });
    AppSettingsService.instance.immersiveLandscape.value = true;
    TvRemoteService.instance
        .registerActivePlayerHandler(_handleTvRemoteCommand);
    _showTvZapBanner();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tvFullscreen) {
        _tvFullscreenFocus.requestFocus();
      }
    });
  }

  void _exitTvFullscreen() {
    _tvZapBannerTimer?.cancel();
    _tvFsToastTimer?.cancel();
    TvRemoteService.instance.registerActivePlayerHandler(null);
    setState(() {
      _tvFullscreen = false;
      _tvMiniGuideOpen = false;
      _tvZapBannerVisible = false;
      _tvFsToast = null;
    });
    AppSettingsService.instance.immersiveLandscape.value = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_channelListScroll.hasClients && _currentChannel != null) {
        final idx = _shown.indexWhere((c) => c.id == _currentChannel!.id);
        if (idx >= 0) {
          final target = (idx * 72.0 - 120.0)
              .clamp(0.0, _channelListScroll.position.maxScrollExtent);
          _channelListScroll.jumpTo(target);
        }
      }
      _tvFullscreenBtnFocus.requestFocus();
    });
  }

  void _cycleTvAspect() {
    _cycleLandscapeAspect();
    final label = _fit == BoxFit.contain
        ? 'Original'
        : (_fit == BoxFit.cover ? 'Pantalla llena' : 'Expandido');
    _showTvFsToast('Ajuste: $label');
  }

  void _resetLandscapeHideTimer() {
    _landscapeHideTimer?.cancel();
    if (!mounted) return;
    setState(() => _showLandscapeControls = true);
    _landscapeHideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showLandscapeControls = false);
    });
  }

  void _cycleLandscapeAspect() {
    setState(() {
      if (_fit == BoxFit.contain) {
        _fit = BoxFit.cover;
      } else if (_fit == BoxFit.cover) {
        _fit = BoxFit.fill;
      } else {
        _fit = BoxFit.contain;
      }
    });
  }

  /// Expande TV en Vivo a pantalla completa horizontal **sin recargar la señal**
  /// (`0 ms`): reutiliza exactamente el mismo `Player` y `VideoController` ya
  /// conectados en lugar de abrir una segunda conexión que dispara recarga doble
  /// o rechazo por límite de conexiones simultáneas en servidores IPTV.
  Future<void> _openFullScreen() async {
    if (_currentChannel == null || _currentChannel!.sources.isEmpty) return;
    if (TvModeService.instance.isTv) {
      _enterTvFullscreen();
      return;
    }
    setState(() {
      _mobileFullscreen = true;
      _mobileFsLocked = false;
      _showLandscapeControls = true;
    });
    AppSettingsService.instance.immersiveLandscape.value = true;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _resetLandscapeHideTimer();
  }

  /// Sale de pantalla completa móvil sin cortar ni reconectar el stream en vivo.
  void _exitMobileFullscreen() {
    if (TvModeService.instance.isTv) return;
    _landscapeHideTimer?.cancel();
    setState(() {
      _mobileFullscreen = false;
      _mobileFsLocked = false;
    });
    AppSettingsService.instance.immersiveLandscape.value = false;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    Future.delayed(const Duration(milliseconds: 1400), () {
      if (mounted && !_mobileFullscreen && !TvModeService.instance.isTv) {
        SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      }
    });
  }

  void _cycleCurrentChannelSource() {
    final ch = _currentChannel;
    if (ch == null || ch.sources.length <= 1) return;
    final nextIdx = (_sourceIndex + 1) % ch.sources.length;
    _switchChannel(ch, sourceIndex: nextIdx);
    _showTvFsToast('Espejo ${nextIdx + 1}/${ch.sources.length}');
    _resetLandscapeHideTimer();
  }

  void _toggleMobileMute() {
    final next = !_mobileMuted;
    setState(() => _mobileMuted = next);
    _player?.setVolume(next ? 0.0 : 100.0);
    _resetLandscapeHideTimer();
  }

  void _showLandscapeChannelDrawer() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.carbonSurface,
      builder: (ctx) => SafeArea(
        child: Builder(
          builder: (sheetCtx) {
            final heading = AppColors.contentHeadingFor(sheetCtx);
            final sub = AppColors.contentSubtitleFor(sheetCtx);
            final accent = AppColors.accentFor(sheetCtx);
            final border = AppColors.cardBorderFor(sheetCtx);
            return SizedBox(
              height: 320,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _selectedCategory,
                          style: TextStyle(
                            color: heading,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '${_shown.length} canales',
                          style: TextStyle(
                            color: sub,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(color: border),
                  Expanded(
                    child: ListView.builder(
                      itemCount: _shown.length,
                      itemBuilder: (ctx, idx) {
                        final ch = _shown[idx];
                        final active = ch.id == _currentChannel?.id;
                        return ListTile(
                          dense: true,
                          tileColor:
                              active ? accent.withValues(alpha: 0.12) : null,
                          leading: Text(
                            '${idx + 1}'.padLeft(3, '0'),
                            style: TextStyle(
                              color: active ? accent : sub,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                          title: Text(
                            ch.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: active ? accent : heading,
                              fontWeight:
                                  active ? FontWeight.w800 : FontWeight.w500,
                            ),
                          ),
                          trailing: active
                              ? Icon(Icons.equalizer_rounded, color: accent)
                              : null,
                          onTap: () {
                            Navigator.pop(ctx);
                            _switchChannel(ch);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  void _applyState(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  @override
  Widget build(BuildContext context) => _buildTvScreen(context);
}
