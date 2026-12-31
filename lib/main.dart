import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' hide Playable;

import 'models/models.dart';
import 'screens/anime_screen.dart';
import 'screens/arcade_screen.dart';
import 'screens/downloads_screen.dart';
import 'screens/home_tab.dart';
import 'screens/movies_screen.dart';
import 'screens/parental_control_screen.dart';
import 'screens/player_screen.dart';
import 'screens/search_screen.dart';
import 'screens/series_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/tv_screen.dart';
import 'services/adult_content_filter.dart';
import 'services/app_integrity_service.dart';
import 'services/app_remote_config_service.dart';
import 'services/app_settings_service.dart';
import 'services/artwork_cache_service.dart';
import 'services/cloud_profile_avatar_service.dart';
import 'services/epg_service.dart';
import 'services/error_telemetry_service.dart';
import 'services/firebase_auth_service.dart';
import 'services/firebase_config.dart';
import 'services/inutil_cloud_backup_service.dart';
import 'services/inutil_promo_popup_service.dart';
import 'services/inutix_tv_catalog_cache_client.dart';
import 'services/liquid_nav_metrics.dart';
import 'services/my_list_service.dart';
import 'services/network_config_service.dart';
import 'services/offline_vault_service.dart';
import 'services/profile_service.dart';
import 'services/remote_catalog_service.dart';
import 'services/remote_providers_config.dart';
import 'services/tv_mode_service.dart';
import 'services/tv_remote_focus_controller.dart';
import 'services/tv_remote_service.dart';
import 'services/vod_catalog_service.dart';
import 'services/watch_history.dart';
import 'services/watch_party_service.dart';
import 'services/xuper_service.dart';
import 'theme/app_colors.dart';
import 'theme/app_ui.dart';
import 'theme/inutil_icons.dart';
import 'theme/inutix_seasonal_theme.dart';
import 'theme/new_year_countdown.dart';
import 'widgets/global_seasonal_overlay.dart';
import 'widgets/inutil_auth_gate.dart';
import 'widgets/liquid_glass_nav_bar.dart';
import 'widgets/inutil_onboarding_tour.dart';
import 'widgets/inutil_support_popup.dart';
import 'widgets/inutil_update_gate.dart';
import 'widgets/parental_lock_overlay.dart';
import 'widgets/private_vault_gate.dart';
import 'widgets/profile_switcher_sheet.dart';
import 'widgets/tv_focusable.dart';
import 'widgets/tv_remote_sheet.dart';
import 'widgets/watch_party_sheet.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  ErrorTelemetryService.instance.installGlobalHandlers();
  // Red tolerante a restricciones (Modo VPN integrado, DNS seguro y proxy).
  // Debe quedar lista antes de la primera petición para que el catálogo inicial
  // ya salga cifrado si el usuario dejó el Modo VPN encendido.
  NetworkConfigService.instance.installGlobalOverride();
  unawaited(AppIntegrityService.instance.verify());
  try {
    await NetworkConfigService.instance
        .load()
        .timeout(const Duration(milliseconds: 1500));
  } catch (_) {}
  // Detectar Smart TV / TV Box ANTES del primer frame para no montar jamás la
  // interfaz móvil (shader Liquid Glass + caché amplia) en cajas de 2 GB RAM.
  try {
    await TvModeService.instance
        .initialize()
        .timeout(const Duration(milliseconds: 600));
  } catch (_) {}
  final imageCache = PaintingBinding.instance.imageCache;
  if (TvModeService.instance.isTv) {
    imageCache.maximumSize = 56;
    imageCache.maximumSizeBytes = 24 * 1024 * 1024;
  } else {
    imageCache.maximumSize = 160;
    imageCache.maximumSizeBytes = 72 * 1024 * 1024;
  }
  MediaKit.ensureInitialized();
  ArtworkCacheService.instance.initialize();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(
      DeviceTimeZoneResolver.instance.initialize(
        countryCodeOverride: detectDeviceCountryCode(),
      ),
    );
    unawaited(FirebaseConfig.probeRelayReachabilityAndCache());
    unawaited(AppRemoteConfigService.instance.loadAndRefresh());
    unawaited(RemoteProvidersConfig.instance.loadAndRefresh());
    unawaited(RemoteCatalogService.instance.loadAndRefreshVodHealth());
    // BD de anime adulto (JKAnime hentai/ecchi/yaoi/yuri): carga el caché en
    // disco al instante y refresca en segundo plano sin bloquear la UI.
    unawaited(
      AdultContentFilter.instance.load().then((_) {
        unawaited(AdultContentFilter.instance.refresh());
      }),
    );
    unawaited(
      ProfileService.instance.load().then((_) async {
        final pid = ProfileService.instance.activeProfile.id;
        await Future.wait([
          WatchHistory().switchProfile(pid),
          MyListService.instance.switchProfile(pid),
        ]);
      }),
    );
    unawaited(EpgService.instance.loadRecentChannels());
  });
  runApp(const InutilTvApp());
}

class InutilTvApp extends StatefulWidget {
  const InutilTvApp({super.key});

  @override
  State<InutilTvApp> createState() => _InutilTvAppState();
}

class _InutilTvAppState extends State<InutilTvApp> with WidgetsBindingObserver {
  final _settings = AppSettingsService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settings.load();
    _tuneImageCacheForDevice();
    TvModeService.instance.addListener(_tuneImageCacheForDevice);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    TvModeService.instance.removeListener(_tuneImageCacheForDevice);
    super.dispose();
  }

  @override
  void didHaveMemoryPressure() {
    super.didHaveMemoryPressure();
    // Presión del sistema en primer plano: solo purga imágenes fuera de pantalla
    // y RAM LRU no crítica para evitar parpadeo/re-decode de pósters visibles en
    // TV Box de 2 GB RAM (`clearLiveImages` se reserva para segundo plano).
    PaintingBinding.instance.imageCache.clear();
    ArtworkCacheService.instance.trimMemory(aggressive: false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(AppRemoteConfigService.instance.refresh());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      PaintingBinding.instance.imageCache.clearLiveImages();
      ArtworkCacheService.instance.trimMemory(
        aggressive: TvModeService.instance.isTv,
      );
    }
  }

  /// En TV Box de 2 GB RAM (ej. Onn 4K), limita la caché de texturas GPU para
  /// evitar pausas de GC/swap que traban Gboard TV y el desplazamiento rápido.
  void _tuneImageCacheForDevice() {
    final cache = PaintingBinding.instance.imageCache;
    if (TvModeService.instance.isTv) {
      cache.maximumSize = 56;
      cache.maximumSizeBytes = 24 * 1024 * 1024; // 24 MiB en TV Box 2 GB
    } else {
      cache.maximumSize = 160;
      cache.maximumSizeBytes = 72 * 1024 * 1024; // 72 MiB
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_settings, TvModeService.instance]),
      builder: (context, _) {
        final accent = _settings.accent;
        final surface = _settings.surfaceMode;
        return MaterialApp(
          title: 'Inutix TV',
          debugShowCheckedModeBanner: false,
          // Mapeo global del botón OK (`select`) y botón A de controles Android TV
          // para que cualquier botón/diálogo Material responda al control remoto.
          shortcuts: <ShortcutActivator, Intent>{
            ...WidgetsApp.defaultShortcuts,
            const SingleActivator(LogicalKeyboardKey.select):
                const ActivateIntent(),
            const SingleActivator(LogicalKeyboardKey.gameButtonA):
                const ActivateIntent(),
          },
          themeMode: _settings.themeMode.materialMode,
          theme: AppColors.buildLightTheme(
            accent: accent,
            surfaceBackgroundMode: surface,
            visualTheme: _settings.visualTheme,
            shapeStyle: _settings.shapeStyle,
          ),
          darkTheme: AppColors.buildDarkTheme(
            accent: accent,
            surfaceBackgroundMode: surface,
            visualTheme: _settings.visualTheme,
            shapeStyle: _settings.shapeStyle,
          ),
          builder: (context, child) => Stack(
            children: [
              if (child != null) child,
              const Positioned.fill(
                child: InutixGlobalSeasonalOverlay(),
              ),
            ],
          ),
          home: const InutilUpdateGate(
            child: InutilAuthGate(child: MainScaffold()),
          ),
        );
      },
    );
  }
}

/// Shell principal de InútilTV v3.0 — diseñado 1:1 con el lenguaje visual de
/// Inútil Music:
/// - App 100% para usuario (administración exclusivamente desde Firebase Web).
/// - Encabezado editorial limpio con título tipográfico + acceso a Ajustes.
/// - Cápsula inferior flotante Liquid Glass con glifos geométricos [InutilIcon]
///   y botón circular independiente de búsqueda (firma visual de la familia Inútil).
class MainScaffold extends StatefulWidget {
  const MainScaffold({super.key});

  @override
  State<MainScaffold> createState() => _MainScaffoldState();
}

class _MainScaffoldState extends State<MainScaffold> {
  int _navIndex = 0;
  String? _liveTvCategoryRequest;
  int _liveTvCategoryRequestSeq = 0;
  final Set<int> _mountedTabs = {0};
  bool _tvRailFocused = false;
  bool _liquidCollapsed = false;
  final BackdropKey _liquidGlassChromeBackdropKey = BackdropKey();
  final ValueNotifier<bool> _liquidGlassChromeMoving = ValueNotifier<bool>(
    false,
  );
  Timer? _liquidGlassMotionTimer;
  final FocusNode _tvContentContainerNode = FocusNode(
    debugLabel: 'tv_content_area',
    canRequestFocus: false,
  );
  final FocusNode _tvRailContainerNode = FocusNode(
    debugLabel: 'tv_side_rail',
    canRequestFocus: false,
  );

  static const _tabs = [
    (label: 'Inicio', title: 'Inutix TV', glyph: InutilGlyph.home),
    (label: 'En Vivo', title: 'TV en Vivo', glyph: InutilGlyph.liveTv),
    (label: 'Cine', title: 'Películas', glyph: InutilGlyph.movies),
    (label: 'Series', title: 'Series', glyph: InutilGlyph.series),
    (label: 'Anime', title: 'Anime', glyph: InutilGlyph.anime),
  ];

  Timer? _promoPopupTimer;
  Timer? _parentalUsageTimer;
  bool _wasBedtimeLocked = false;
  int _brandSecretTaps = 0;
  DateTime? _brandSecretLastTap;

  static AppSection? _sectionForTab(int index) => switch (index) {
        1 => AppSection.liveTv,
        2 => AppSection.movies,
        3 => AppSection.series,
        4 => AppSection.anime,
        _ => null,
      };

  List<int> _visibleTabIndices() {
    final profiles = ProfileService.instance;
    return [
      for (var i = 0; i < _tabs.length; i++)
        if (_sectionForTab(i) == null ||
            profiles.isSectionAllowed(_sectionForTab(i)!))
          i,
    ];
  }

  void _onProfilePolicyChanged() {
    if (!mounted) return;
    final activeSec = _sectionForTab(_navIndex);
    final blockedCurrent =
        activeSec != null && !ProfileService.instance.isSectionAllowed(activeSec);
    setState(() {
      if (blockedCurrent) _navIndex = 0;
    });
  }

  void _onBrandLogoTap() {
    if (ProfileService.instance.isRestrictedProfile) return;
    final now = DateTime.now();
    if (_brandSecretLastTap == null ||
        now.difference(_brandSecretLastTap!) > const Duration(seconds: 2)) {
      _brandSecretTaps = 1;
    } else {
      _brandSecretTaps++;
    }
    _brandSecretLastTap = now;
    if (_brandSecretTaps >= 5) {
      _brandSecretTaps = 0;
      _brandSecretLastTap = null;
      unawaited(PrivateVaultGate.open(context));
    }
  }

  void _onBrandLogoLongPress() {
    if (ProfileService.instance.isRestrictedProfile) return;
    _brandSecretTaps = 0;
    unawaited(PrivateVaultGate.open(context));
  }

  @override
  void initState() {
    super.initState();
    ProfileService.instance.addListener(_onProfilePolicyChanged);
    _parentalUsageTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      final isForeground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
      final profiles = ProfileService.instance;
      if (isForeground && profiles.activePolicy.dailyLimitMinutes > 0) {
        unawaited(profiles.recordForegroundSeconds(30));
      }
      final bedtimeNow = profiles.isBedtimeActive();
      if (bedtimeNow != _wasBedtimeLocked) {
        _wasBedtimeLocked = bedtimeNow;
        if (mounted) setState(() {});
      }
    });
    AppSettingsService.instance.load();
    MyListService.instance.load();
    XuperService().initialize();
    if (!TvModeService.instance.isTv) {
      unawaited(LiquidGlassSurface.warmUp());
    }
    TvRemoteService.instance.registerTvLaunchHandler(_handleRemoteTvLaunch);
    TvRemoteService.instance
        .registerSystemNavigationHandler(_handleRemoteNavigation);
    TvRemoteService.instance.start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final delay = TvModeService.instance.isTv
          ? const Duration(milliseconds: 350)
          : Duration.zero;
      Future<void>.delayed(delay, () {
        if (!mounted) return;
        unawaited(OfflineVaultService.instance.initialize());
        unawaited(VodCatalogService().initialize());
      });
      unawaited(_runPostAuthExperience());
      unawaited(
        CloudProfileAvatarService.instance.loadForCurrentUser().then((_) {
          unawaited(CloudProfileAvatarService.instance.pullFromCloud());
        }),
      );
    });
  }

  @override
  void dispose() {
    ProfileService.instance.removeListener(_onProfilePolicyChanged);
    _parentalUsageTimer?.cancel();
    _promoPopupTimer?.cancel();
    _liquidGlassMotionTimer?.cancel();
    _liquidGlassChromeMoving.dispose();
    _tvContentContainerNode.dispose();
    _tvRailContainerNode.dispose();
    TvRemoteService.instance.registerTvLaunchHandler(null);
    TvRemoteService.instance.registerSystemNavigationHandler(null);
    TvRemoteService.instance.stop();
    InutilTvCloudBackupService.instance.stopAutoSync();
    super.dispose();
  }

  /// Abre en la Smart TV la película, episodio o canal enviado desde el celular.
  void _handleRemoteTvLaunch(TvRemoteCommand cmd) {
    if (!mounted) return;
    final nav = Navigator.of(context);
    // Si ya había un reproductor abierto, lo cerramos para evitar doble audio.
    nav.popUntil((route) => route.isFirst);

    if (cmd.action == 'play_vod') {
      final rawItem = cmd.payload['item'];
      if (rawItem is! Map<String, dynamic>) return;
      final item = VodItem.fromJson(rawItem);
      final rawEp = cmd.payload['episode'];
      final ep =
          rawEp is Map<String, dynamic> ? VodEpisode.fromJson(rawEp) : null;
      final posSec = (cmd.payload['positionSec'] as num?)?.toInt() ?? 0;

      nav.push(
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            title: ep != null ? '${item.title} · ${ep.title}' : item.title,
            subtitle: item.genre.isNotEmpty ? item.genre : item.year,
            posterUrl: item.poster,
            playables: ep != null
                ? ep.sources
                    .map(
                      (s) => Playable(
                        s.server.isNotEmpty ? s.server : s.quality,
                        s.url,
                        headers: s.headers,
                        subtitles: s.subtitles,
                      ),
                    )
                    .toList()
                : item.sources
                    .map(
                      (s) => Playable(
                        s.server.isNotEmpty ? s.server : s.quality,
                        s.url,
                        headers: s.headers,
                        subtitles: s.subtitles,
                      ),
                    )
                    .toList(),
            isVod: true,
            isAnime: item.isAnime,
            animeId: item.isAnime ? item.id : null,
            vodItem: item,
            episodeList: ep != null ? [ep] : null,
            initialEpisodeIndex: 0,
            initialPosition: posSec > 5 ? Duration(seconds: posSec) : null,
          ),
        ),
      );
    } else if (cmd.action == 'play_channel') {
      final rawCh = cmd.payload['channel'];
      if (rawCh is! Map<String, dynamic>) return;
      final ch = Channel.fromJson(rawCh);
      nav.push(
        MaterialPageRoute(
          builder: (_) => PlayerScreen(
            title: ch.name,
            subtitle: ch.group,
            posterUrl: ch.logo,
            playables: ch.sources
                .map(
                  (s) => Playable(
                    s.server.isNotEmpty ? s.server : s.quality,
                    s.url,
                    headers: s.headers,
                    subtitles: s.subtitles,
                  ),
                )
                .toList(),
            channelList: [ch],
            initialChannelIndex: 0,
          ),
        ),
      );
    }
  }

  void _simulateKey(LogicalKeyboardKey key) {
    try {
      ServicesBinding.instance.keyEventManager.handleKeyData(
        ui.KeyData(
          timeStamp:
              Duration(milliseconds: DateTime.now().millisecondsSinceEpoch),
          type: ui.KeyEventType.down,
          physical: 0,
          logical: key.keyId,
          character: null,
          synthesized: true,
        ),
      );
      ServicesBinding.instance.keyEventManager.handleKeyData(
        ui.KeyData(
          timeStamp: Duration(
              milliseconds: DateTime.now().millisecondsSinceEpoch + 15),
          type: ui.KeyEventType.up,
          physical: 0,
          logical: key.keyId,
          character: null,
          synthesized: true,
        ),
      );
    } catch (_) {}
  }

  /// Ejecuta acciones del control remoto móvil sobre la navegación y menú de la Smart TV.
  void _handleRemoteNavigation(TvRemoteCommand cmd) {
    if (!mounted) return;
    debugPrint('📺 [MainScaffold] Ejecutando navegación remota: ${cmd.action}');
    final rootNav = Navigator.maybeOf(context, rootNavigator: true);
    final isModalOpen = rootNav?.canPop() ?? false;

    switch (cmd.action) {
      case 'dpad_up':
        TvRemoteFocusController.moveFocus(
          TraversalDirection.up,
          isModalOpen: isModalOpen,
          isInTvRail: _tvRailContainerNode.hasFocus,
          onFocusRail: _focusTvRail,
          onFocusContent: _focusTvContent,
        );
        break;
      case 'dpad_down':
        TvRemoteFocusController.moveFocus(
          TraversalDirection.down,
          isModalOpen: isModalOpen,
          isInTvRail: _tvRailContainerNode.hasFocus,
          onFocusRail: _focusTvRail,
          onFocusContent: _focusTvContent,
        );
        break;
      case 'dpad_left':
        TvRemoteFocusController.moveFocus(
          TraversalDirection.left,
          isModalOpen: isModalOpen,
          isInTvRail: _tvRailContainerNode.hasFocus,
          onFocusRail: _focusTvRail,
          onFocusContent: _focusTvContent,
        );
        break;
      case 'dpad_right':
        TvRemoteFocusController.moveFocus(
          TraversalDirection.right,
          isModalOpen: isModalOpen,
          isInTvRail: _tvRailContainerNode.hasFocus,
          onFocusRail: _focusTvRail,
          onFocusContent: _focusTvContent,
        );
        break;
      case 'dpad_center':
      case 'select':
        TvRemoteFocusController.activatePrimaryFocus(
          isModalOpen: isModalOpen,
          onFallbackFocusContent: _focusTvContent,
          onSimulateKey: _simulateKey,
        );
        break;
      // «Detener» desde el mando del celular: sale del contenido y devuelve la
      // TV a su pantalla, en lugar de quedarse reproduciendo en silencio.
      case 'stop':
        rootNav?.popUntil((route) => route.isFirst);
        break;
      case 'back':
        if (rootNav != null && rootNav.canPop()) {
          rootNav.pop();
        } else if (_navIndex != 0) {
          _selectTab(0);
        } else {
          _simulateKey(LogicalKeyboardKey.goBack);
        }
        break;
      case 'home':
        rootNav?.popUntil((route) => route.isFirst);
        _selectTab(0);
        _focusTvRail();
        break;
      case 'nav_tab':
        final idx = (cmd.payload['index'] as num?)?.toInt() ?? 0;
        if (idx >= 0 && idx < _tabs.length) {
          rootNav?.popUntil((route) => route.isFirst);
          _selectTab(idx);
        }
        break;
      case 'open_search':
        rootNav?.popUntil((route) => route.isFirst);
        _openSearch();
        break;
      case 'keyboard_text':
        final text = (cmd.payload['text'] ?? '').toString();
        if (!TvRemoteFocusController.injectText(text)) {
          SearchScreen.injectText(text);
        }
        break;
      case 'keyboard_submit':
        if (!TvRemoteFocusController.submitText()) {
          SearchScreen.submitSearch();
        }
        break;
      case 'keyboard_clear':
        if (!TvRemoteFocusController.clearText()) {
          SearchScreen.clearSearch();
        }
        break;
    }
  }

  Future<void> _runPostAuthExperience() async {
    if (InutilAuthService.instance.isOnlineValidationDisabled) return;

    // 0. Refrescar configuración remota unificada (`GET /v1/tv/resolver-config`)
    //    con Bearer Auth + ETag/304 ahora que la sesión está activa, luego
    //    sincronizar canales Live TV (`/v1/tv/live/catalog`), guía EPG
    //    (`/v1/tv/live/epg`) y catálogo verificado (`home`).
    unawaited(
      RemoteProvidersConfig.instance.loadAndRefresh(force: true).then((_) {
        unawaited(XuperService().refreshLiveCatalog());
        unawaited(EpgService.instance.syncIfStale(force: true));
      }).catchError((_) {}),
    );
    unawaited(
      InutixTvCatalogCacheClient.instance
          .lookupVerifiedSection('home')
          .then((snap) {
        if (snap != null &&
            (snap.items.isNotEmpty || snap.verifiedKeys.isNotEmpty)) {
          XuperService().notifyDeadChannelsUpdated();
        }
      }).catchError((_) {}),
    );

    // 1. Restaurar respaldo en la nube si la instalación es nueva + auto-sync
    final backup = InutilTvCloudBackupService.instance;
    if (backup.canSync) {
      unawaited(backup.pullAndRestoreIfEmpty());
      backup.startAutoSync();
    }

    // 2. Recorrido guiado interactivo solo la primera vez
    if (await InutilOnboardingTour.shouldShow()) {
      if (!mounted) return;
      await InutilOnboardingTour.show(
        context,
        inactivityDays: InutilAuthService.instance.inactivityPolicyDays,
      );
      return;
    }

    // 3. Pop-up creativo rotativo de apoyo o aviso remoto de Firebase (sin invadir arranque)
    _promoPopupTimer = Timer(const Duration(seconds: 6), () async {
      if (!mounted) return;
      final campaign =
          await InutilPromoPopupService.instance.evaluateScheduledPopup();
      if (!mounted || campaign == null) return;
      await InutilSupportPopupDialog.show(context, campaign);
    });
  }

  void _selectTab(int index) {
    final safe = index.clamp(0, _tabs.length - 1);
    final section = _sectionForTab(safe);
    if (section != null && !ProfileService.instance.isSectionAllowed(section)) {
      return;
    }
    if (safe == _navIndex) return;
    HapticFeedback.selectionClick();
    AppSettingsService.instance.immersiveLandscape.value = false;
    setState(() {
      if (_navIndex == 1 && safe != 1) {
        _liveTvCategoryRequest = null;
      }
      _mountedTabs.add(safe);
      _navIndex = safe;
    });
  }

  void _openSearch() {
    if (!ProfileService.instance.isSectionAllowed(AppSection.search)) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SearchScreen()),
    );
  }

  void _openDownloads() {
    if (!ProfileService.instance.isSectionAllowed(AppSection.downloads)) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const DownloadsScreen()),
    );
  }

  Future<void> _openSettings() async {
    if (ProfileService.instance.requiresPinForSettings) {
      final ok = await ParentalPinDialog.show(
        context,
        title: 'Ajustes protegidos',
        subtitle: 'Ingresa el PIN parental de 4 dígitos para entrar a Ajustes.',
        requireValidCurrentPin: true,
      );
      if (ok == null || !mounted) return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isTv = TvModeService.of(context);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness:
            isDark ? Brightness.light : Brightness.dark,
      ),
      child: ValueListenableBuilder<bool>(
        valueListenable: AppSettingsService.instance.immersiveLandscape,
        builder: (context, isImmersive, _) {
          final tabsStack = IndexedStack(
            index: _navIndex,
            children: [
              ExcludeFocus(
                excluding: _navIndex != 0,
                child: HomeTab(
                  isTabActive: _navIndex == 0,
                  onGoLiveTv: () => _selectTab(1),
                  onGoLiveCategory: (category) {
                    setState(() {
                      _liveTvCategoryRequest = category;
                      _liveTvCategoryRequestSeq++;
                    });
                    _selectTab(1);
                  },
                  onGoMovies: () => _selectTab(2),
                  onGoSeries: () => _selectTab(3),
                  onGoAnime: () => _selectTab(4),
                ),
              ),
              ExcludeFocus(
                excluding: _navIndex != 1,
                child: _mountedTabs.contains(1)
                    ? TvScreen(
                        isTabActive: _navIndex == 1,
                        initialCategory: _liveTvCategoryRequest,
                        categoryRequestSeq: _liveTvCategoryRequestSeq,
                      )
                    : const SizedBox.shrink(),
              ),
              ExcludeFocus(
                excluding: _navIndex != 2,
                child: _mountedTabs.contains(2)
                    ? const MoviesScreen()
                    : const SizedBox.shrink(),
              ),
              ExcludeFocus(
                excluding: _navIndex != 3,
                child: _mountedTabs.contains(3)
                    ? const SeriesScreen()
                    : const SizedBox.shrink(),
              ),
              ExcludeFocus(
                excluding: _navIndex != 4,
                child: _mountedTabs.contains(4)
                    ? const AnimeScreen()
                    : const SizedBox.shrink(),
              ),
            ],
          );

          final parentalLocked = ProfileService.instance.isUsageLockedNow();

          if (isTv) {
            return PopScope(
              canPop: _navIndex == 0 && _tvRailFocused && !isImmersive,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop || isImmersive) return;
                if (!_tvRailFocused) {
                  // En Smart TV, Atrás desde el catálogo regresa el foco al menú lateral
                  _focusTvRail();
                } else if (_navIndex != 0) {
                  _selectTab(0);
                }
              },
              child: Scaffold(
                backgroundColor: theme.scaffoldBackgroundColor,
                body: Stack(
                  children: [
                    SafeArea(
                      child: Row(
                        children: [
                          if (!isImmersive) _buildTvSideRail(context),
                          Expanded(
                            child: Focus(
                              focusNode: _tvContentContainerNode,
                              canRequestFocus: false,
                              child: tabsStack,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (parentalLocked)
                      ParentalTimeLockOverlay(
                        onOpenParentalSettings: () =>
                            ParentalControlScreen.open(context),
                      ),
                  ],
                ),
              ),
            );
          }

          return PopScope(
            canPop: _navIndex == 0 && !isImmersive,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop || isImmersive) return;
              if (_navIndex != 0) {
                if (_liquidCollapsed) {
                  setState(() => _liquidCollapsed = false);
                }
                _selectTab(0);
              }
            },
            child: Scaffold(
              backgroundColor: theme.scaffoldBackgroundColor,
              extendBody: true,
              appBar: isImmersive || parentalLocked
                  ? null
                  : _buildEditorialHeader(context),
              body: Stack(
                children: [
                  NotificationListener<ScrollNotification>(
                    onNotification: _handleMobileScroll,
                    child: tabsStack,
                  ),
                  if (!isImmersive && !parentalLocked) ...[
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        child: Container(
                          key: const ValueKey('bottom-navigation-scrim'),
                          height: liquidNavBottomInset(context) +
                              kLiquidNavHeight +
                              36,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: const [0.0, 0.45, 1.0],
                              colors: [
                                theme.scaffoldBackgroundColor
                                    .withValues(alpha: 0.0),
                                theme.scaffoldBackgroundColor.withValues(
                                  alpha: theme.brightness == Brightness.dark
                                      ? 0.56
                                      : 0.72,
                                ),
                                theme.scaffoldBackgroundColor.withValues(
                                  alpha: theme.brightness == Brightness.dark
                                      ? 0.88
                                      : 0.96,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: _buildFloatingLiquidNav(context),
                    ),
                  ],
                  if (parentalLocked)
                    ParentalTimeLockOverlay(
                      onOpenParentalSettings: () =>
                          ParentalControlScreen.open(context),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _focusTvContent() {
    // Mueve el foco al primer elemento enfocable visible del contenido actual
    // (evitando que el menú lateral atrape al usuario).
    final descendants = _tvContentContainerNode.descendants.where(
      (n) => n.canRequestFocus && !n.skipTraversal && n.context != null,
    );
    if (descendants.isNotEmpty) {
      descendants.first.requestFocus();
    }
  }

  void _focusTvRail() {
    final descendants = _tvRailContainerNode.descendants.where(
      (n) => n.canRequestFocus && !n.skipTraversal && n.context != null,
    );
    if (descendants.isNotEmpty) {
      descendants.first.requestFocus();
    }
  }

  /// Menú lateral nativo para Smart TV / Android TV / TV Box (navegable 100%
  /// con D-pad; usa [Focus] en vez de [FocusScope] para NO atrapar el foco y
  /// permite salir libremente hacia el catálogo con Flecha Derecha).
  Widget _buildTvSideRail(BuildContext context) {
    final theme = Theme.of(context);
    final accent = AppColors.accentFor(context);
    final headingColor = AppColors.contentHeadingFor(context);
    final subColor = AppColors.contentSubtitleFor(context);
    final expanded = _tvRailFocused;

    return Focus(
      focusNode: _tvRailContainerNode,
      canRequestFocus: false,
      onFocusChange: (hasFocus) {
        if (_tvRailFocused != hasFocus) {
          setState(() => _tvRailFocused = hasFocus);
        }
      },
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.arrowRight) {
          // Intento geométrico primero; si no salta, envía foco directo al contenido
          final moved = FocusManager.instance.primaryFocus
                  ?.focusInDirection(TraversalDirection.right) ??
              false;
          if (!moved || _tvRailContainerNode.hasFocus) {
            _focusTvContent();
          }
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 190),
        curve: Curves.easeOutCubic,
        width: expanded ? 236 : 82,
        decoration: BoxDecoration(
          color: theme.scaffoldBackgroundColor,
          border: Border(
            right: BorderSide(
              color: AppColors.dividerFor(context),
              width: 0.9,
            ),
          ),
        ),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final showLabels = constraints.maxWidth >= 135;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Marca Inutix TV
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _onBrandLogoTap,
                  onLongPress: _onBrandLogoLongPress,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 2, 4, 10),
                    child: Row(
                    mainAxisAlignment: showLabels
                        ? MainAxisAlignment.start
                        : MainAxisAlignment.center,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.asset(
                          'assets/logo.png',
                          width: showLabels ? 30 : 34,
                          height: showLabels ? 30 : 34,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                        ),
                      ),
                      if (showLabels) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Inutix',
                            maxLines: 1,
                            overflow: TextOverflow.fade,
                            softWrap: false,
                            style: appTabTitleStyle(context).copyWith(
                              fontSize: 22,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -0.8,
                            ),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'TV',
                            style: TextStyle(
                              color: AppColors.onAccentFor(context),
                              fontSize: 12,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                ),

                // Acceso rápido a Búsqueda
                if (ProfileService.instance.isSectionAllowed(AppSection.search)) ...[
                  _tvRailItem(
                    context,
                    label: 'Buscar',
                    glyph: InutilGlyph.search,
                    selected: false,
                    expanded: showLabels,
                    accent: accent,
                    headingColor: headingColor,
                    subColor: subColor,
                    onTap: _openSearch,
                  ),
                  const SizedBox(height: 2),
                ],

                // Secciones principales (respeta bloqueos del Control Parental)
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final i in _visibleTabIndices()) ...[
                          _tvRailItem(
                            context,
                            label: _tabs[i].label,
                            glyph: _tabs[i].glyph,
                            selected: _navIndex == i,
                            expanded: showLabels,
                            accent: accent,
                            headingColor: headingColor,
                            subColor: subColor,
                            autofocus: i == 0 && _navIndex == 0,
                            onTap: () {
                              if (_navIndex == i) {
                                _focusTvContent();
                              } else {
                                _selectTab(i);
                              }
                            },
                          ),
                          const SizedBox(height: 2),
                        ],
                        if (ProfileService.instance
                            .isSectionAllowed(AppSection.arcade))
                          _tvRailItem(
                            context,
                            label: 'Arcade',
                            glyph: InutilGlyph.sparkles,
                            selected: false,
                            expanded: showLabels,
                            accent: accent,
                            headingColor: headingColor,
                            subColor: subColor,
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const ArcadeScreen(),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

                Divider(color: AppColors.dividerFor(context), height: 10),

                // Descargas (en TV Box solo se muestra si está permitido y existen descargas)
                if (ProfileService.instance
                    .isSectionAllowed(AppSection.downloads))
                  ListenableBuilder(
                    listenable: OfflineVaultService.instance,
                    builder: (context, _) {
                      final vault = OfflineVaultService.instance;
                      if (vault.items.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      final count = vault.activeCount > 0
                          ? vault.activeCount
                          : vault.completedCount;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: _tvRailItem(
                          context,
                          label: count > 0 ? 'Descargas ($count)' : 'Descargas',
                          glyph: InutilGlyph.download,
                          selected: false,
                          expanded: showLabels,
                          accent: accent,
                          headingColor: headingColor,
                          subColor: subColor,
                          onTap: _openDownloads,
                        ),
                      );
                    },
                  ),

                // Salas de Cine (Watch Party — solo si está permitido en el perfil y flag remoto)
                if (ProfileService.instance
                    .isSectionAllowed(AppSection.watchParty))
                  ListenableBuilder(
                    listenable: Listenable.merge([
                      WatchPartyService.instance,
                      AppRemoteConfigService.instance,
                    ]),
                    builder: (context, _) {
                      if (!AppRemoteConfigService
                          .instance.featureFlags.liveRoomsEnabled) {
                        return const SizedBox.shrink();
                      }
                      final party = WatchPartyService.instance;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: _tvRailItem(
                          context,
                          label: party.isInRoom
                              ? 'Sala ${party.room!.code}'
                              : 'Sala de Cine',
                          glyph: InutilGlyph.movies,
                          iconData: Icons.groups_rounded,
                          selected: party.isInRoom,
                          expanded: showLabels,
                          accent: accent,
                          headingColor: headingColor,
                          subColor: subColor,
                          onTap: () => WatchPartySheet.show(context),
                        ),
                      );
                    },
                  ),

                // Perfiles y Modo Niños (PIN parental)
                ListenableBuilder(
                  listenable: ProfileService.instance,
                  builder: (context, _) {
                    final prof = ProfileService.instance.activeProfile;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _tvRailItem(
                        context,
                        label: prof.isKids ? 'Niños' : prof.name,
                        glyph: InutilGlyph.profile,
                        iconData: prof.isKids
                            ? Icons.child_care_rounded
                            : Icons.account_circle_outlined,
                        selected: prof.isKids,
                        expanded: showLabels,
                        accent: prof.isKids ? const Color(0xFF18C75A) : accent,
                        headingColor: headingColor,
                        subColor: subColor,
                        onTap: () => ProfileSwitcherSheet.show(context),
                      ),
                    );
                  },
                ),

                // Ajustes
                _tvRailItem(
                  context,
                  label: 'Ajustes',
                  glyph: InutilGlyph.settings,
                  selected: false,
                  expanded: showLabels,
                  accent: accent,
                  headingColor: headingColor,
                  subColor: subColor,
                  onTap: _openSettings,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _tvRailItem(
    BuildContext context, {
    required String label,
    required InutilGlyph glyph,
    IconData? iconData,
    required bool selected,
    required bool expanded,
    required Color accent,
    required Color headingColor,
    required Color subColor,
    required VoidCallback onTap,
    bool autofocus = false,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return TvFocusable(
      autofocus: autofocus,
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      focusScale: 1.03,
      builder: (context, focused, _) {
        final bg = focused
            ? accent.withValues(alpha: isDark ? 0.22 : 0.16)
            : (selected
                ? accent.withValues(alpha: isDark ? 0.14 : 0.11)
                : Colors.transparent);
        final fg = (focused || selected) ? accent : subColor;
        return Container(
          height: 42,
          padding: EdgeInsets.symmetric(horizontal: expanded ? 12 : 0),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisAlignment:
                expanded ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              if (iconData != null)
                Icon(iconData, size: 20, color: fg)
              else
                InutilIcon(glyph,
                    size: 20, color: fg, filled: selected || focused),
              if (expanded) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: (focused || selected) ? headingColor : subColor,
                      fontSize: 15.0,
                      fontWeight: (focused || selected)
                          ? FontWeight.w800
                          : FontWeight.w600,
                      letterSpacing: -0.1,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Encabezado editorial sobrio (idéntico al ritmo visual de Inútil Music)
  PreferredSizeWidget _buildEditorialHeader(BuildContext context) {
    final theme = Theme.of(context);
    final currentTab = _tabs[_navIndex];
    final headingColor = AppColors.contentHeadingFor(context);

    return PreferredSize(
      preferredSize: const Size.fromHeight(60),
      child: SafeArea(
        bottom: false,
        child: Container(
          height: 58,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            border: Border(
              bottom: BorderSide(
                color: AppColors.dividerFor(context),
                width: 0.7,
              ),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: _navIndex == 0
                    ? GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _onBrandLogoTap,
                        onLongPress: _onBrandLogoLongPress,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(7),
                              child: Image.asset(
                                'assets/logo.png',
                                width: 26,
                                height: 26,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    const SizedBox.shrink(),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Inutix',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: appTabTitleStyle(context).copyWith(
                                  fontSize: 21,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.8,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.accentFor(context),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'TV',
                                style: TextStyle(
                                  color: AppColors.onAccentFor(context),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : Text(
                        currentTab.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: appTabTitleStyle(context).copyWith(fontSize: 21),
                      ),
              ),
              const SizedBox(width: 8),
              // Botón Mi Smart TV / Vincular por QR / Control remoto
              ListenableBuilder(
                listenable: TvRemoteService.instance,
                builder: (context, _) {
                  final online = TvRemoteService.instance.isTvOnline;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      _headerActionButton(
                        context,
                        tooltip: online
                            ? 'Controlar mi Smart TV'
                            : 'Vincular Smart TV con QR',
                        onTap: () => TvRemoteSheet.show(context),
                        child: InutilIcon(
                          InutilGlyph.liveTv,
                          size: 18,
                          color:
                              online ? const Color(0xFF18C75A) : headingColor,
                        ),
                      ),
                      if (online)
                        Positioned(
                          top: 1,
                          right: 1,
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: const Color(0xFF18C75A),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: theme.scaffoldBackgroundColor,
                                width: 1.5,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
              if (ProfileService.instance
                  .isSectionAllowed(AppSection.downloads)) ...[
                const SizedBox(width: 5),
                ListenableBuilder(
                  listenable: OfflineVaultService.instance,
                  builder: (context, _) {
                    final vault = OfflineVaultService.instance;
                    final badgeCount = vault.activeCount > 0
                        ? vault.activeCount
                        : vault.completedCount;
                    final isActive = vault.activeCount > 0;
                    return Stack(
                      clipBehavior: Clip.none,
                      children: [
                        _headerActionButton(
                          context,
                          tooltip: 'Descargas sin conexión',
                          onTap: _openDownloads,
                          child: InutilIcon(
                            InutilGlyph.download,
                            size: 18,
                            color: isActive
                                ? AppColors.accentFor(context)
                                : headingColor,
                          ),
                        ),
                        if (badgeCount > 0)
                          Positioned(
                            top: -2,
                            right: -2,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4.5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: isActive
                                    ? AppColors.accentFor(context)
                                    : const Color(0xFF18C75A),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                badgeCount > 99 ? '99+' : '$badgeCount',
                                style: TextStyle(
                                  color: isActive
                                      ? AppColors.onAccentFor(context)
                                      : Colors.black,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
              if (ProfileService.instance
                  .isSectionAllowed(AppSection.watchParty)) ...[
                ListenableBuilder(
                  listenable: Listenable.merge([
                    WatchPartyService.instance,
                    AppRemoteConfigService.instance,
                  ]),
                  builder: (context, _) {
                    if (!AppRemoteConfigService
                        .instance.featureFlags.liveRoomsEnabled) {
                      return const SizedBox.shrink();
                    }
                    final party = WatchPartyService.instance;
                    final active = party.isInRoom;
                    return Padding(
                      padding: const EdgeInsets.only(left: 5),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          _headerActionButton(
                            context,
                            tooltip: active
                                ? 'Sala ${party.room!.code} (${party.memberCount})'
                                : 'Salas de Cine',
                            onTap: () => WatchPartySheet.show(context),
                            child: Icon(
                              Icons.groups_rounded,
                              size: 19,
                              color: active
                                  ? AppColors.accentFor(context)
                                  : headingColor,
                            ),
                          ),
                          if (active)
                            Positioned(
                              top: -1,
                              right: -1,
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  color: Color(0xFF18C75A),
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ],
              const SizedBox(width: 5),
              ListenableBuilder(
                listenable: ProfileService.instance,
                builder: (context, _) {
                  final prof = ProfileService.instance.activeProfile;
                  final kids = prof.isKids;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      _headerActionButton(
                        context,
                        tooltip: kids
                            ? 'Modo Niños activo (toca para cambiar perfil)'
                            : 'Perfil: ${prof.name}',
                        onTap: () => ProfileSwitcherSheet.show(context),
                        child: Icon(
                          kids
                              ? Icons.child_care_rounded
                              : Icons.account_circle_outlined,
                          size: 19,
                          color: kids ? const Color(0xFF18C75A) : headingColor,
                        ),
                      ),
                      if (kids)
                        Positioned(
                          top: -1,
                          right: -1,
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: Color(0xFF18C75A),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(width: 5),
              _headerActionButton(
                context,
                tooltip: 'Ajustes y Cuenta',
                onTap: _openSettings,
                child: InutilIcon(
                  InutilGlyph.settings,
                  size: 19,
                  color: headingColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _headerActionButton(
    BuildContext context, {
    required String tooltip,
    required VoidCallback onTap,
    required Widget child,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppColors.cardSurfaceFor(context),
        shape: CircleBorder(
          side: BorderSide(color: AppColors.cardBorderFor(context), width: 0.8),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(width: 36, height: 36, child: Center(child: child)),
        ),
      ),
    );
  }

  bool _handleMobileScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta ?? 0.0;
      final pixels = notification.metrics.pixels;
      if (delta.abs() > 0.5) {
        if (!_liquidGlassChromeMoving.value) {
          _liquidGlassChromeMoving.value = true;
        }
        _liquidGlassMotionTimer?.cancel();
        _liquidGlassMotionTimer = Timer(const Duration(milliseconds: 180), () {
          if (mounted && _liquidGlassChromeMoving.value) {
            _liquidGlassChromeMoving.value = false;
          }
        });
      }
      if (pixels <= 16 || delta < -6) {
        if (_liquidCollapsed) setState(() => _liquidCollapsed = false);
      } else if (delta > 10 && pixels > 48) {
        if (!_liquidCollapsed) setState(() => _liquidCollapsed = true);
      }
    }
    return false;
  }

  /// Cápsula inferior flotante Liquid Glass + botón circular de Búsqueda
  /// usando exactamente el mismo motor `LiquidGlassSurface` de Inutix Music
  /// (altura 64 dp, radio 34, blurSigma 8, chromeIntensity 1.16, chromeOpacity
  /// 0.68, refracción GPU acotada sin borde plano, gota 1.22× con desborde
  /// óptico y colapso suave a mini-cápsula circular al desplazarte).
  Widget _buildFloatingLiquidNav(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = AppColors.accentFor(context);
    final inactiveColor =
        theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.72);
    final surfaceMode = AppColors.surfaceBackgroundModeFor(context);
    final useGlassMaterial = surfaceMode.isLiquidGlass;
    final transparent = surfaceMode.usesBackdrop;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final transitionDuration =
        disableAnimations ? Duration.zero : const Duration(milliseconds: 240);
    final contentTransitionDuration = Duration(
      milliseconds: math.min(200, transitionDuration.inMilliseconds),
    );
    const liquidHeight = kLiquidNavHeight; // 64 dp exactos como Inutix Music
    final capsuleRadius = BorderRadius.circular(34);
    final activeTab = _tabs[_navIndex];

    final solidBase = isDark
        ? AppColors.visualThemeFor(context).surfaceDark
        : theme.colorScheme.surfaceContainerHigh;
    final neutralDockFill = transparent
        ? solidBase.withValues(alpha: isDark ? 0.78 : 0.84)
        : solidBase;
    final neutralDockBorder = isDark
        ? Colors.white.withValues(alpha: transparent ? 0.12 : 0.09)
        : Colors.black.withValues(alpha: 0.08);

    final visibleTabs = _visibleTabIndices();
    final selectedOrdinal = visibleTabs.indexOf(_navIndex).clamp(0, visibleTabs.length - 1);
    final allowSearch = ProfileService.instance.isSectionAllowed(AppSection.search);

    final expandedNavItems = Row(
      children: [
        for (final i in visibleTabs)
          Expanded(
            child: _navItem(
              context,
              index: i,
              label: _tabs[i].label,
              glyph: _tabs[i].glyph,
              selected: _navIndex == i,
              accent: accent,
              inactiveColor: inactiveColor,
              onTap: () {
                if (_liquidCollapsed) setState(() => _liquidCollapsed = false);
                _selectTab(i);
              },
            ),
          ),
      ],
    );

    final mainContent = AnimatedSwitcher(
      duration: contentTransitionDuration,
      reverseDuration: contentTransitionDuration,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: <Widget>[
          ...previousChildren,
          if (currentChild != null) currentChild,
        ],
      ),
      child: _liquidCollapsed
          ? LiquidGlassNavSelectionLayer(
              key: const ValueKey('bottom-navigation-liquid-collapsed'),
              selectedOrdinal: 0,
              itemCount: 1,
              useGlassMaterial: useGlassMaterial,
              child: SizedBox.expand(
                child: _navItem(
                  context,
                  index: _navIndex,
                  label: activeTab.label,
                  glyph: activeTab.glyph,
                  selected: true,
                  accent: accent,
                  inactiveColor: inactiveColor,
                  iconOnly: true,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _liquidCollapsed = false);
                  },
                ),
              ),
            )
          : LiquidGlassNavSelectionLayer(
              key: const ValueKey('bottom-navigation-liquid-expanded'),
              selectedOrdinal: selectedOrdinal,
              itemCount: visibleTabs.length,
              useGlassMaterial: useGlassMaterial,
              onOrdinalSelected: (ordinal) {
                if (_liquidCollapsed) setState(() => _liquidCollapsed = false);
                if (ordinal >= 0 && ordinal < visibleTabs.length) {
                  _selectTab(visibleTabs[ordinal]);
                }
              },
              child: expandedNavItems,
            ),
    );

    // En modo Liquid Glass el fondo del contenido es 100% transparente (SIN
    // borde plano gris): `LiquidGlassSurface` pinta el velo neutro, la
    // refracción GPU y el brillo especular curvo idéntico a Inutix Music.
    final mainGlassContent = DecoratedBox(
      key: const ValueKey('bottom-navigation-surface'),
      decoration: BoxDecoration(
        color: useGlassMaterial ? Colors.transparent : neutralDockFill,
        borderRadius: capsuleRadius,
        border: useGlassMaterial
            ? null
            : Border.all(color: neutralDockBorder, width: 0.9),
        boxShadow: useGlassMaterial
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.12),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: SizedBox(
        key: const ValueKey('bottom-navigation-content'),
        child: mainContent,
      ),
    );

    final systemBottom = math.max(
      MediaQuery.viewPaddingOf(context).bottom,
      MediaQuery.paddingOf(context).bottom,
    );
    final bottomInset = systemBottom > 0 ? liquidNavBottomInset(context) : 0.0;

    final searchOrbContent = InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        if (_liquidCollapsed) {
          setState(() => _liquidCollapsed = false);
        }
        _openSearch();
      },
      customBorder: const CircleBorder(),
      splashFactory: NoSplash.splashFactory,
      child: Center(
        child: InutilIcon(
          InutilGlyph.search,
          size: 26,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: AnimatedPadding(
        duration: transitionDuration,
        curve: Curves.easeOutCubic,
        padding: _liquidCollapsed
            ? const EdgeInsets.fromLTRB(
                kLiquidNavSideMargin,
                0,
                kLiquidNavSideMargin,
                8,
              )
            : const EdgeInsets.fromLTRB(
                kLiquidNavSideMargin,
                4,
                kLiquidNavSideMargin,
                4,
              ),
        child: SizedBox(
          height: liquidHeight,
          child: LayoutBuilder(
            builder: (context, constraints) {
              const searchExtent = liquidHeight + 8;
              final expandedMainWidth =
                  math.max(0.0, constraints.maxWidth - searchExtent);
              final collapsedMainWidth =
                  math.min(liquidHeight, expandedMainWidth);
              return TweenAnimationBuilder<double>(
                tween: Tween<double>(end: _liquidCollapsed ? 0 : 1),
                duration: transitionDuration,
                curve: Curves.easeOutCubic,
                child: mainGlassContent,
                builder: (context, value, child) {
                  final mainWidth = ui.lerpDouble(
                    collapsedMainWidth,
                    expandedMainWidth,
                    value,
                  )!;
                  final rtl = Directionality.of(context) == TextDirection.rtl;
                  final envelope = useGlassMaterial &&
                          theme.platform == TargetPlatform.android
                      ? Rect.fromLTWH(
                          rtl ? mainWidth - expandedMainWidth : 0,
                          0,
                          expandedMainWidth,
                          liquidHeight,
                        )
                      : null;
                  final chromeBrightness = Theme.of(context).brightness;
                  final Widget mainSurface = useGlassMaterial
                      ? ValueListenableBuilder<bool>(
                          valueListenable: _liquidGlassChromeMoving,
                          child: child,
                          builder: (context, moving, inner) =>
                              LiquidGlassSurface(
                            key: const ValueKey('bottom-navigation-glass'),
                            borderRadius: capsuleRadius,
                            blurSigma: LiquidGlassSurface.chromeBlurSigmaFor(
                              chromeBrightness,
                            ),
                            intensity: LiquidGlassSurface.chromeIntensityFor(
                              chromeBrightness,
                            ),
                            materialOpacity:
                                LiquidGlassSurface.chromeOpacityFor(
                              chromeBrightness,
                            ),
                            backdropGroupKey: _liquidGlassChromeBackdropKey,
                            backdropEnvelope: envelope,
                            backdropMotion: moving,
                            allowContentOverflow: true,
                            child: inner!,
                          ),
                        )
                      : ClipRRect(
                          borderRadius: capsuleRadius,
                          child: child!,
                        );

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: allowSearch ? mainWidth : constraints.maxWidth,
                        child: mainSurface,
                      ),
                      if (allowSearch) ...[
                        const Spacer(),
                        const SizedBox(width: 8),
                        SizedBox.square(
                          dimension: liquidHeight,
                          child: Tooltip(
                            message: 'Buscar',
                            child: useGlassMaterial
                                ? ValueListenableBuilder<bool>(
                                    valueListenable: _liquidGlassChromeMoving,
                                    child: DecoratedBox(
                                      key: const ValueKey(
                                        'bottom-navigation-search-surface',
                                      ),
                                      decoration: const BoxDecoration(
                                        color: Colors.transparent,
                                        shape: BoxShape.circle,
                                      ),
                                      child: searchOrbContent,
                                    ),
                                    builder: (context, moving, inner) =>
                                        LiquidGlassSurface(
                                      key: const ValueKey(
                                        'bottom-navigation-search-glass',
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        liquidHeight / 2,
                                      ),
                                      blurSigma:
                                          LiquidGlassSurface.chromeBlurSigmaFor(
                                        chromeBrightness,
                                      ),
                                      intensity:
                                          LiquidGlassSurface.chromeIntensityFor(
                                        chromeBrightness,
                                      ),
                                      materialOpacity:
                                          LiquidGlassSurface.chromeOpacityFor(
                                        chromeBrightness,
                                      ),
                                      backdropGroupKey:
                                          _liquidGlassChromeBackdropKey,
                                      backdropMotion: moving,
                                      child: inner!,
                                    ),
                                  )
                                : DecoratedBox(
                                    key: const ValueKey(
                                      'bottom-navigation-search-surface',
                                    ),
                                    decoration: BoxDecoration(
                                      color: neutralDockFill,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: neutralDockBorder,
                                        width: 0.9,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.black.withValues(
                                            alpha: isDark ? 0.45 : 0.12,
                                          ),
                                          blurRadius: 16,
                                          offset: const Offset(0, 6),
                                        ),
                                      ],
                                    ),
                                    child: searchOrbContent,
                                  ),
                          ),
                        ),
                      ],
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _navItem(
    BuildContext context, {
    required int index,
    required String label,
    required InutilGlyph glyph,
    required bool selected,
    required Color accent,
    required Color inactiveColor,
    required VoidCallback onTap,
    bool iconOnly = false,
  }) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 260);

    return InkWell(
      key: ValueKey('bottom-navigation-item-$index'),
      onTap: onTap,
      borderRadius: iconOnly ? null : BorderRadius.circular(22),
      customBorder: iconOnly ? const CircleBorder() : null,
      splashFactory: NoSplash.splashFactory,
      overlayColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.focused)) {
          return accent.withValues(alpha: 0.12);
        }
        return Colors.transparent;
      }),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.25,
        child: TweenAnimationBuilder<double>(
          key: ValueKey('bottom-navigation-selection-$index'),
          tween: Tween<double>(end: selected ? 1 : 0),
          duration: duration,
          curve: Curves.easeOutCubic,
          builder: (context, value, _) {
            final fg = Color.lerp(inactiveColor, accent, value)!;
            if (iconOnly) {
              return Center(
                child: Transform.scale(
                  scale: ui.lerpDouble(1, 1.12, value)!,
                  child: InutilIcon(
                    glyph,
                    color: fg,
                    size: 26,
                    filled: selected,
                  ),
                ),
              );
            }
            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
              alignment: Alignment.center,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Transform.scale(
                    scale: ui.lerpDouble(1, 1.12, value)!,
                    child: InutilIcon(
                      glyph,
                      color: fg,
                      size: 25,
                      filled: value > 0.5,
                    ),
                  ),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall!.copyWith(
                            color: fg,
                            fontSize: 10.8,
                            letterSpacing: 0.08,
                            fontWeight: FontWeight.lerp(
                              FontWeight.w500,
                              FontWeight.w800,
                              value,
                            ),
                          ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Container(
                    width: ui.lerpDouble(0, 16, value)!,
                    height: 2.5,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: value),
                      borderRadius: BorderRadius.circular(99),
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
}
