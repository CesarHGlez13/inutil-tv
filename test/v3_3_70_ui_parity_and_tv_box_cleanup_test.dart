import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tubotv/models/models.dart';
import 'package:tubotv/screens/search_screen.dart';
import 'package:tubotv/screens/settings_screen.dart';
import 'package:tubotv/services/app_settings_service.dart';
import 'package:tubotv/services/network_config_service.dart';
import 'package:tubotv/services/remote_catalog_service.dart';
import 'package:tubotv/services/remote_providers_config.dart';
import 'package:tubotv/services/series_health_service.dart';
import 'package:tubotv/services/smart_skip_service.dart';
import 'package:tubotv/services/stream_validator.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/services/tv_remote_focus_controller.dart';
import 'package:tubotv/services/watch_party_service.dart';
import 'package:tubotv/theme/app_colors.dart';
import 'package:tubotv/theme/app_theme.dart';
import 'package:tubotv/widgets/catalog_empty_state.dart';
import 'package:tubotv/widgets/glass_surface.dart';
import 'package:tubotv/widgets/inutil_onboarding_tour.dart';
import 'package:tubotv/widgets/liquid_glass_nav_bar.dart';
import 'package:tubotv/widgets/marquee_text.dart';
import 'package:tubotv/widgets/story_share_sheet.dart';
import 'package:tubotv/widgets/watch_party_sheet.dart';

Widget _wrapApp(
  Widget child, {
  AppVisualTheme visualTheme = AppVisualTheme.inutixOriginal,
  AppShapeStyle shapeStyle = AppShapeStyle.organic,
}) {
  return MaterialApp(
    theme: AppColors.buildDarkTheme(
      accent: AppAccent.white,
      surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
      visualTheme: visualTheme,
      shapeStyle: shapeStyle,
    ),
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TvModeService.instance.setForTest(detectedTv: false, manualOverride: null);
    NetworkConfigService.instance.resetForTest();
  });

  tearDown(() {
    TvModeService.instance.resetForTest();
  });

  group('Paridad UI Inutix Music (temas visuales, forma, Marquee y categorías)', () {
    test('AppSettingsService persiste AppVisualTheme y AppShapeStyle', () async {
      final settings = AppSettingsService.instance;
      await settings.load(force: true);

      await settings.setVisualTheme(AppVisualTheme.pureBlackNeutral);
      await settings.setShapeStyle(AppShapeStyle.studio);
      expect(settings.visualTheme, AppVisualTheme.pureBlackNeutral);
      expect(settings.shapeStyle, AppShapeStyle.studio);

      await settings.load(force: true);
      expect(settings.visualTheme, AppVisualTheme.pureBlackNeutral);
      expect(settings.shapeStyle, AppShapeStyle.studio);

      // Restaurar defaults para no contaminar otros tests
      await settings.setVisualTheme(AppVisualTheme.inutixOriginal);
      await settings.setShapeStyle(AppShapeStyle.organic);
    });

    test('AppColors.buildDarkTheme refleja Carbón, Original y Negro Puro OLED + radios', () {
      final oled = AppColors.buildDarkTheme(
        accent: AppAccent.white,
        surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
        visualTheme: AppVisualTheme.pureBlackNeutral,
        shapeStyle: AppShapeStyle.studio,
      );
      expect(oled.scaffoldBackgroundColor, const Color(0xFF000000));
      expect(oled.extension<AppVisualStyleTheme>()?.shapeStyle.cardRadius, 6.0);

      final carbon = AppColors.buildDarkTheme(
        accent: AppAccent.white,
        surfaceBackgroundMode: SurfaceBackgroundMode.liquidGlass,
        visualTheme: AppVisualTheme.carbonNeutral,
        shapeStyle: AppShapeStyle.editorial,
      );
      expect(carbon.scaffoldBackgroundColor, const Color(0xFF121212));
      expect(carbon.extension<AppVisualStyleTheme>()?.shapeStyle.posterRadius, 10.0);
    });

    testWidgets('MarqueeText renderiza títulos cortos y largos sin overflow', (tester) async {
      await tester.pumpWidget(
        _wrapApp(
          const Scaffold(
            body: Column(
              children: [
                SizedBox(width: 240, child: MarqueeText('Corto')),
                SizedBox(
                  width: 120,
                  child: MarqueeText(
                    'Kyouran Reijou Nia Liston: Byoujaku Reijou ni Tensei shita Kami-goroshi',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Corto'), findsOneWidget);
      expect(
        find.textContaining('Kyouran Reijou Nia Liston'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('GlassSurface en TV Box omite BackdropFilter para máxima fluidez', (tester) async {
      TvModeService.instance.setForTest(detectedTv: true);
      await tester.pumpWidget(
        _wrapApp(
          const Scaffold(
            body: GlassSurface(child: Text('Dock TV')),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Dock TV'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('SearchScreen muestra mosaicos visuales de categorías cuando está vacío', (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrapApp(const SearchScreen()));
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Explorar por categoría'), findsOneWidget);
      expect(find.text('Acción'), findsOneWidget);
      expect(find.text('Ciencia Ficción'), findsOneWidget);
      expect(find.text('Deportes En Vivo'), findsOneWidget);

      await tester.tap(find.text('Acción'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Explorar por categoría'), findsNothing);
    });

    testWidgets('LiquidGlassNavSelectionLayer pinta gota óptica y selecciona pestaña al arrastrar', (tester) async {
      int selected = 0;
      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                height: 52,
                child: StatefulBuilder(
                  builder: (context, setState) => LiquidGlassNavSelectionLayer(
                    selectedOrdinal: selected,
                    itemCount: 5,
                    onOrdinalSelected: (i) => setState(() => selected = i),
                    child: const Row(
                      children: [
                        Expanded(child: Center(child: Text('Inicio'))),
                        Expanded(child: Center(child: Text('En Vivo'))),
                        Expanded(child: Center(child: Text('Cine'))),
                        Expanded(child: Center(child: Text('Series'))),
                        Expanded(child: Center(child: Text('Anime'))),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('bottom-navigation-selection-lens')),
        findsOneWidget,
      );

      // Arrastrar desde Inicio (slot 0) hasta Series (slot 3)
      final navFinder =
          find.byKey(const ValueKey('bottom-navigation-selection-stack'));
      final start = tester.getTopLeft(navFinder) + const Offset(30, 26);
      await tester.dragFrom(start, const Offset(180, 0));
      await tester.pumpAndSettle();
      expect(selected, 3);
    });

    testWidgets('SearchScreen muestra tendencias reales en Series y Anime sin escribir texto', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrapApp(const SearchScreen()));
      // Esperar a que _bootstrap cargue catálogos (respaldo local en entorno hermético)
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 400));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Cambiar a filtro Series
      await tester.tap(find.text('Series').first);
      await tester.pump();
      expect(find.text('Tendencias (Series)'), findsOneWidget);
      expect(find.textContaining('No se pudieron cargar tendencias'), findsNothing);

      // Cambiar a filtro Anime
      await tester.tap(find.text('Anime').first);
      await tester.pump();
      expect(find.text('Tendencias (Anime)'), findsOneWidget);
      expect(find.textContaining('No se pudieron cargar tendencias'), findsNothing);
    });
  });

  group('Limpieza TV Box (oculta VPN corporativa, proxy, inspección TLS, blur y descargas vacías)', () {
    testWidgets('SettingsScreen en TV Box oculta opciones móviles/corporativas y conserva las útiles', (tester) async {
      TvModeService.instance.setForTest(detectedTv: true);
      tester.view.physicalSize = const Size(1280, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrapApp(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 100));

      // Opciones nuevas de paridad visual SÍ están presentes en TV Box
      expect(find.text('Interfaz y vista previa en vivo'), findsOneWidget);
      expect(find.text('Forma de tarjetas'), findsOneWidget);

      // Opciones de red útiles en casa SÍ siguen en TV Box
      expect(find.text('Búsqueda segura de servidores'), findsOneWidget);
      expect(find.text('Comprobar conexión'), findsOneWidget);

      // Opciones sin sentido en TV Box quedan ocultas
      expect(find.text('Modo VPN Inutix'), findsNothing);
      expect(find.text('Redes que revisan el tráfico'), findsNothing);
      expect(find.text('Salida por proxy'), findsNothing);
      expect(find.text('Superficies y barra flotante'), findsNothing);
      expect(find.text('Descargas sin conexión'), findsNothing);
      expect(find.text('Carga anticipada amplia'), findsNothing);
      expect(find.textContaining('Firebase'), findsNothing);
      expect(find.textContaining('Cloud Firestore'), findsNothing);
    });

    testWidgets('SettingsScreen en móvil conserva Modo VPN Inutix, Superficies y Descargas', (tester) async {
      TvModeService.instance.setForTest(detectedTv: false);
      tester.view.physicalSize = const Size(800, 3400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrapApp(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Interfaz y vista previa en vivo'), findsOneWidget);
      expect(find.text('Forma de tarjetas'), findsOneWidget);
      expect(find.text('Superficies y barra flotante'), findsOneWidget);
      expect(find.text('Modo VPN Inutix'), findsOneWidget);
      expect(find.text('Redes que revisan el tráfico'), findsOneWidget);
      expect(find.text('Salida por proxy'), findsOneWidget);
      expect(find.text('Descargas sin conexión'), findsOneWidget);
    });

    testWidgets('CatalogEmptyState en TV Box no ofrece Activar Modo VPN', (tester) async {
      TvModeService.instance.setForTest(detectedTv: true);
      var retries = 0;

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: CatalogEmptyState(
              fallaRed: true,
              onRetry: () => retries++,
              tituloSinResultados: 'Sin títulos',
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Activar Modo VPN'), findsNothing);
      expect(find.text('Reintentar'), findsOneWidget);
      await tester.tap(find.text('Reintentar'));
      expect(retries, 1);
    });

    test('NetworkConfigService rechaza activar VPN real en modo TV Box', () async {
      TvModeService.instance.setForTest(detectedTv: true);
      final ok = await NetworkConfigService.instance.setVpnRealEnabled(true);
      expect(ok, isFalse);
      expect(NetworkConfigService.instance.vpnRealEnabled, isFalse);
    });
  });

  group('Catálogo dinámico Edge sin OTA + salud VOD + Búsqueda pulida', () {
    test('RemoteCatalogService refresca sid/deviceId solo en URLs Pluto TV stitcher legados', () {
      const pluto =
          'https://service-stitcher.clusters.pluto.tv/v1/stitch/embed/hls/channel/123/master.m3u8?sid=old-sid&deviceId=old-dev';
      final refreshed = RemoteCatalogService.refreshFastSessionUrl(pluto);
      expect(refreshed, isNot(equals(pluto)));
      expect(refreshed, isNot(contains('old-sid')));
      expect(refreshed, isNot(contains('old-dev')));

      const plutoIpv4 =
          'https://ipv4.pluto.tv/api/tn/video/playout/v2/stitch/hls/channel/5dcde0277b9384000908e596/master.m3u8?sid=abc&jwt=signed';
      expect(RemoteCatalogService.refreshFastSessionUrl(plutoIpv4), equals(plutoIpv4));

      const regular = 'https://vivo.canaloncelive.tv/securepkgr3/oncemexico/playlist.m3u8?sid=abc';
      expect(RemoteCatalogService.refreshFastSessionUrl(regular), equals(regular));
    });

    test('RemoteCatalogService aplica vod_health.json (espejos, bloqueos y hosts)', () {
      RemoteProvidersConfig.instance.resetToDefaults();
      SeriesHealthService.instance.resetForTest();
      StreamHostHealth.instance.resetForTest();

      RemoteCatalogService.applyVodHealthMap({
        'providers': {
          'pelisflixMirrors': ['https://pelisflix1.gold', 'https://pelisflix.bio'],
          'poseidonMirrors': ['https://www.poseidonhd2.co'],
        },
        'blockedTitles': ['Pelicula Rota Demo'],
        'penalizedHosts': ['slow-embed.example'],
      });

      expect(
        RemoteProvidersConfig.instance.pelisflixMirrors.first,
        'https://pelisflix1.gold',
      );
      expect(
        SeriesHealthService.instance.isKnownBroken('Pelicula Rota Demo'),
        isTrue,
      );
      final filtered = SeriesHealthService.instance.filterAndRankItems(const [
        VodItem(id: '1', title: 'Pelicula Rota Demo'),
        VodItem(id: '2', title: 'Pelicula Sana Demo'),
      ]);
      expect(filtered.map((e) => e.title), ['Pelicula Sana Demo']);
      expect(
        StreamHostHealth.instance.isHostPenalized(
          'https://slow-embed.example/video.m3u8',
          server: 'slow-embed.example',
        ),
        isTrue,
      );

      RemoteProvidersConfig.instance.resetToDefaults();
      SeriesHealthService.instance.resetForTest();
      StreamHostHealth.instance.resetForTest();
    });

    test('RemoteCatalogService descarga, cachea en disco y respeta 304 ETag y guardrail', () async {
      final tmpDir = await Directory.systemTemp.createTemp('inutix_remote_cat_');
      addTearDown(() async {
        RemoteCatalogService.instance.resetForTest();
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      RemoteCatalogService.instance.cacheDirForTest = tmpDir.path;
      RemoteCatalogService.instance.bearerTokenProviderOverride = () => 'tok-live-test';
      RemoteCatalogService.instance.liveCatalogUrlsOverride = const [
        'https://api.inutix.com/v1/tv/live/catalog',
      ];

      final validList = List.generate(
        50,
        (i) => {
          'id': 'ch_$i',
          'name': 'Canal $i',
          'logo': '',
          'group': i < 10 ? 'México' : 'Deportes',
          'country': 'MX',
          'sources': [
            {'url': 'https://cdn.example/live/$i.m3u8', 'quality': 'HD'},
          ],
        },
      );

      String? seenIfNoneMatch;
      var call = 0;
      final client = MockClient((req) async {
        call++;
        seenIfNoneMatch = req.headers['If-None-Match'];
        if (call == 1) {
          return http.Response(
            jsonEncode(validList),
            200,
            headers: {'etag': 'W/"v1-test"', 'content-type': 'application/json'},
          );
        }
        return http.Response('', 304, headers: {'etag': 'W/"v1-test"'});
      });

      final first = await RemoteCatalogService.instance
          .refreshLiveChannels(force: true, client: client);
      expect(first, isNotNull);
      expect(first!.length, 50);

      final cached = await RemoteCatalogService.instance.loadCachedLiveChannels();
      expect(cached.length, 50);
      expect(cached.first.name, 'Canal 0');

      final second = await RemoteCatalogService.instance
          .refreshLiveChannels(force: true, client: client);
      expect(second, isNull);
      expect(seenIfNoneMatch, 'W/"v1-test"');

      // Guardrail: rechaza catálogo remoto con pocos canales (<40)
      final badClient = MockClient(
        (_) async => http.Response(
          jsonEncode(validList.take(5).toList()),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      final rejected = await RemoteCatalogService.instance
          .refreshLiveChannels(force: true, client: badClient);
      expect(rejected, isNull);
    });

    testWidgets('SearchScreen en móvil oculta el botón de teclado TV', (tester) async {
      TvModeService.instance.setForTest(detectedTv: false);
      await tester.pumpWidget(_wrapApp(const SearchScreen()));
      await tester.pump();
      expect(find.byIcon(Icons.keyboard_alt_outlined), findsNothing);
    });

    testWidgets('SearchScreen categoría Acción muestra chip removible y soporta paginación infinita', (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrapApp(const SearchScreen()));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.text('Explorar por categoría'), findsOneWidget);
      await tester.tap(find.text('Acción'));
      await tester.pump(const Duration(milliseconds: 100));

      // Oculta mosaico inicial y muestra chip activo "Acción" con botón de cierre
      expect(find.text('Explorar por categoría'), findsNothing);
      expect(find.text('Acción'), findsWidgets);
      expect(find.byIcon(Icons.close_rounded), findsWidgets);

      // Al cerrar la categoría vuelve al estado inicial sin errores
      await tester.tap(find.byIcon(Icons.close_rounded).first);
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Explorar por categoría'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('TvModeService en hardware TV jamás permite cambiar a modo Celular', () async {
      TvModeService.instance.setForTest(detectedTv: true, manualOverride: null);
      await TvModeService.instance.setManualOverride(false);
      expect(TvModeService.instance.isTv, isTrue);
      expect(TvModeService.instance.manualOverride, isNull);
    });

    test('AppSettingsService persiste Nivelación de diálogos (audioNormalize)', () async {
      final settings = AppSettingsService.instance;
      await settings.load(force: true);
      expect(settings.audioNormalize, isFalse);

      await settings.setAudioNormalize(true);
      expect(settings.audioNormalize, isTrue);

      await settings.load(force: true);
      expect(settings.audioNormalize, isTrue);

      await settings.setAudioNormalize(false);
    });

    testWidgets('SettingsScreen en TV Box oculta selector Celular y muestra Nivelación de diálogos', (tester) async {
      TvModeService.instance.setForTest(detectedTv: true);
      tester.view.physicalSize = const Size(1280, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrapApp(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Diseño de pantalla'), findsNothing);
      expect(find.text('Celular'), findsNothing);
      expect(find.text('Nivelación de diálogos (Modo Noche)'), findsOneWidget);
    });

    test('SmartSkipService parsea capítulos mpv, consulta AniSkip y aprende por serie', () async {
      SmartSkipService.instance.resetForTest();

      // 1. Capítulos embebidos de libmpv
      final mpvSegs = SmartSkipService.parseMpvChapters(
        [
          {'title': 'Recap', 'time': 0.0},
          {'title': 'Opening', 'time': 45.0},
          {'title': 'Episode', 'time': 135.0},
          {'title': 'Ending', 'time': 1320.0},
        ],
        totalDurationSec: 1440.0,
      );
      expect(mpvSegs.length, 3);
      expect(mpvSegs.any((s) => s.kind == SkipSegmentKind.intro && s.startSec == 45 && s.endSec == 135), isTrue);
      expect(mpvSegs.any((s) => s.kind == SkipSegmentKind.ending && s.startSec == 1320), isTrue);

      // 2. AniSkip API + Jikan (mock)
      final mock = MockClient((req) async {
        if (req.url.host == 'api.jikan.moe') {
          return http.Response(
            jsonEncode({'data': [{'mal_id': 40748}]}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (req.url.host == 'api.aniskip.com') {
          return http.Response(
            jsonEncode({
              'found': true,
              'results': [
                {
                  'skipType': 'op',
                  'interval': {'startTime': 62.5, 'endTime': 152.5},
                },
                {
                  'skipType': 'ed',
                  'interval': {'startTime': 1300.0, 'endTime': 1390.0},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      final aniSegs = await SmartSkipService.instance.resolveSegments(
        seriesKey: 'jjk_1',
        title: 'Jujutsu Kaisen',
        isAnime: true,
        isSeries: true,
        episodeNumber: 3,
        durationSec: 1440,
        client: mock,
      );
      expect(aniSegs.any((s) => s.source == SkipSegmentSource.aniSkip && s.endSec == 152.5), isTrue);

      // 3. Aprendizaje automático por serie para episodios siguientes
      await SmartSkipService.instance.recordLearnedIntro(
        seriesKey: 'breaking_bad',
        fromSec: 18,
        toSec: 52,
      );
      final learnedSegs = await SmartSkipService.instance.resolveSegments(
        seriesKey: 'breaking_bad',
        title: 'Breaking Bad',
        isAnime: false,
        isSeries: true,
        episodeNumber: 2,
        durationSec: 2800,
      );
      expect(learnedSegs.first.source, SkipSegmentSource.learned);
      expect(learnedSegs.first.endSec, closeTo(52, 1));
    });

    testWidgets('SettingsScreen filtra secciones en vivo desde la barra de búsqueda', (tester) async {
      TvModeService.instance.setForTest(detectedTv: false);
      tester.view.physicalSize = const Size(800, 2200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrapApp(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.text('Apariencia'), findsOneWidget);
      expect(find.text('Reproducción'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'noche');
      await tester.pump();

      expect(find.text('Reproducción'), findsOneWidget);
      expect(find.text('Nivelación de diálogos (Modo Noche)'), findsOneWidget);
      expect(find.text('Apariencia'), findsNothing);
      expect(find.text('Aplicación'), findsNothing);
    });

    testWidgets('StoryShareSheet renderiza tarjeta 9:16 sin overflow', (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        _wrapApp(
          const Scaffold(
            body: StoryShareSheet(
              item: VodItem(
                id: 'demo_1',
                title: 'Interstellar',
                year: '2014',
                rating: '8.7',
                genre: 'Ciencia Ficción · Drama',
              ),
              subtitle: 'Ciencia Ficción · Drama',
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Compartir tarjeta Story (9:16)'), findsOneWidget);
      expect(find.text('Interstellar'), findsOneWidget);
      expect(find.text('Compartir en Stories'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('WatchPartyService crea sala TV, valida aislamiento con Music, sincroniza y reacciona', () async {
      final db = <String, Map<String, dynamic>>{};
      var now = DateTime.utc(2026, 12, 3, 12, 0, 0);
      var currentUid = 'uid_host';
      var currentName = 'Cesar';

      final party = WatchPartyService.instance;
      party.configureForTest(
        docGetter: (path) async => db[path] == null ? null : Map<String, dynamic>.from(db[path]!),
        docSetter: (path, data, {bool merge = true}) async {
          if (merge && db.containsKey(path)) {
            db[path] = {...db[path]!, ...data};
          } else {
            db[path] = Map<String, dynamic>.from(data);
          }
          return true;
        },
        docDeleter: (path) async {
          db.remove(path);
          return true;
        },
        clock: () => now,
        uidProvider: () => currentUid,
        nameProvider: () => currentName,
      );
      addTearDown(() => party.configureForTest());

      // 1. Crear sala de cine como anfitrión
      final created = await party.createRoom(
        media: const WatchPartyMedia(
          vodId: 'm_interstellar',
          title: 'Interstellar',
          year: '2014',
        ),
        positionMs: 120000,
        isPlaying: true,
      );
      expect(created, isTrue);
      final code = party.room!.code;
      expect(code.startsWith('TV'), isTrue);
      expect(code.length, 6);
      expect(db['listening_rooms/$code']?['kind'], WatchPartyState.kindCinema);
      expect(db['listening_rooms/$code']?['hostUid'], 'uid_host');
      expect(db['listening_rooms/$code']?['code'], code);

      // 2. Simular sala de Inutix Music (sin kind=cinema_room) y verificar rechazo limpio
      db['listening_rooms/MUS999'] = {
        'code': 'MUS999',
        'hostUid': 'other',
        'name': 'Sala Música',
      };
      currentUid = 'uid_guest';
      currentName = 'Ana';
      party.configureForTest(
        docGetter: (path) async => db[path] == null ? null : Map<String, dynamic>.from(db[path]!),
        docSetter: (path, data, {bool merge = true}) async {
          db[path] = merge && db.containsKey(path)
              ? {...db[path]!, ...data}
              : Map<String, dynamic>.from(data);
          return true;
        },
        docDeleter: (path) async {
          db.remove(path);
          return true;
        },
        clock: () => now,
        uidProvider: () => currentUid,
        nameProvider: () => currentName,
      );
      expect(await party.joinRoom('MUS999'), isFalse);
      expect(party.lastError, contains('Inutix Music'));

      // 3. Invitado se une a la sala de cine y calcula sync compensando reloj (+5s)
      expect(await party.joinRoom('Código: $code'), isTrue);
      expect(party.isHost, isFalse);
      expect(party.room!.members.length, 2);

      now = now.add(const Duration(seconds: 5));
      final sync = WatchPartyService.computeGuestSyncAction(
        room: party.room!,
        localIsPlaying: false,
        localPositionMs: 120000,
        now: now,
      );
      expect(sync.shouldTogglePlay, isTrue);
      expect(sync.targetIsPlaying, isTrue);
      expect(sync.shouldSeek, isTrue);
      expect(sync.targetPositionMs, closeTo(125000, 100));

      // 4. Reacciones rápidas y chat actualizan latestReactionNotifier
      expect(await party.sendReaction('🍿'), isTrue);
      expect(party.latestReactionNotifier.value?.emoji, '🍿');
      expect(await party.sendChatMessage('Qué peliculón'), isTrue);
      expect(party.room!.messages.last.text, 'Qué peliculón');

      // 5. Invitado sale sin borrar la sala
      await party.leaveRoom();
      expect(db.containsKey('listening_rooms/$code'), isTrue);
    });

    testWidgets('WatchPartySheet renderiza lobby y sala activa sin overflow', (tester) async {
      TvModeService.instance.setForTest(detectedTv: false);
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        WatchPartyService.instance.configureForTest();
      });

      final db = <String, Map<String, dynamic>>{};
      WatchPartyService.instance.configureForTest(
        docGetter: (p) async => db[p],
        docSetter: (p, d, {bool merge = true}) async {
          db[p] = merge && db.containsKey(p) ? {...db[p]!, ...d} : d;
          return true;
        },
        docDeleter: (p) async {
          db.remove(p);
          return true;
        },
        uidProvider: () => 'u1',
        nameProvider: () => 'Cesar',
      );

      await tester.pumpWidget(
        _wrapApp(
          const Scaffold(
            body: WatchPartySheet(
              initialItem: VodItem(id: 'm1', title: 'Dune: Parte Dos', year: '2024'),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Salas de Cine'), findsOneWidget);
      expect(find.text('Crear Sala de Cine'), findsOneWidget);
      expect(find.text('Unirse'), findsOneWidget);

      await tester.tap(find.text('Crear Sala de Cine'));
      await tester.pumpAndSettle();

      expect(find.text('CÓDIGO DE SALA'), findsOneWidget);
      expect(find.text('🍿'), findsOneWidget);
      expect(find.text('Cerrar Sala de Cine'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('TvRemoteFocusController escribe, envía y activa botones dentro de un Dialog', (tester) async {
      final textCtl = TextEditingController();
      var submittedText = '';
      var buttonPressed = false;
      var stoleToBackground = false;
      addTearDown(textCtl.dispose);

      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    showDialog<void>(
                      context: context,
                      builder: (_) => AlertDialog(
                        content: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextField(
                              controller: textCtl,
                              onSubmitted: (v) => submittedText = v,
                            ),
                            const SizedBox(height: 12),
                            ElevatedButton(
                              onPressed: () => buttonPressed = true,
                              child: const Text('Confirmar'),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      // 1. Escribir desde el control remoto móvil funciona en el TextField del Dialog
      expect(TvRemoteFocusController.injectText('TV8K4M'), isTrue);
      await tester.pump();
      expect(textCtl.text, 'TV8K4M');

      // 2. Enviar desde el control remoto móvil dispara onSubmitted del Dialog
      expect(TvRemoteFocusController.submitText(), isTrue);
      await tester.pump();
      expect(submittedText, 'TV8K4M');

      // 3. Flecha abajo mueve al botón Material dentro del Dialog sin robar foco al fondo
      final moved = TvRemoteFocusController.moveFocus(
        TraversalDirection.down,
        isModalOpen: true,
        isInTvRail: false,
        onFocusRail: () => stoleToBackground = true,
        onFocusContent: () => stoleToBackground = true,
      );
      await tester.pump();
      expect(moved, isTrue);
      expect(stoleToBackground, isFalse);

      // 4. OK remoto activa ElevatedButton (ButtonActivateIntent) correctamente
      expect(
        TvRemoteFocusController.activatePrimaryFocus(isModalOpen: true),
        isTrue,
      );
      await tester.pump();
      expect(buttonPressed, isTrue);
    });

    testWidgets('InutilOnboardingTour muestra Modo VPN en móvil y lo omite en Solo TV', (tester) async {
      // Móvil: 8 pasos, paso 2 es Modo VPN Inutix para redes restringidas
      TvModeService.instance.setForTest(detectedTv: false);
      await tester.pumpWidget(_wrapApp(const InutilOnboardingTour(inactivityDays: 15)));
      expect(find.text('1 de 8'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('onboarding-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('2 de 8'), findsOneWidget);
      expect(find.text('REDES RESTRINGIDAS · MODO VPN'), findsOneWidget);
      expect(find.text('Probar Modo VPN Inutix'), findsOneWidget);

      // Solo TV: 7 pasos, omite VPN y pasa directo a Salas de Cine
      TvModeService.instance.setForTest(detectedTv: true);
      await tester.pumpWidget(
        _wrapApp(
          const InutilOnboardingTour(
            key: ValueKey('tv-tour'),
            inactivityDays: 15,
          ),
        ),
      );
      expect(find.text('1 de 7'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('onboarding-next')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('2 de 7'), findsOneWidget);
      expect(find.text('SALAS DE CINE · WATCH PARTY'), findsOneWidget);
      expect(find.text('REDES RESTRINGIDAS · MODO VPN'), findsNothing);
    });
  });
}
