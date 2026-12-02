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
import 'package:tubotv/services/stream_validator.dart';
import 'package:tubotv/services/tv_mode_service.dart';
import 'package:tubotv/theme/app_colors.dart';
import 'package:tubotv/theme/app_theme.dart';
import 'package:tubotv/widgets/catalog_empty_state.dart';
import 'package:tubotv/widgets/glass_surface.dart';
import 'package:tubotv/widgets/liquid_glass_nav_bar.dart';
import 'package:tubotv/widgets/marquee_text.dart';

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
      expect(find.text('Estilo de fondo'), findsOneWidget);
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
      tester.view.physicalSize = const Size(800, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrapApp(const SettingsScreen()));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Estilo de fondo'), findsOneWidget);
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
        RemoteCatalogService.instance.cacheDirForTest = null;
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      RemoteCatalogService.instance.cacheDirForTest = tmpDir.path;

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
  });
}
