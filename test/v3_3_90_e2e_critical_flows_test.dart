import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/error_telemetry_service.dart';
import 'package:tubotv/services/live_tv_sync_service.dart';
import 'package:tubotv/services/profile_service.dart';
import 'package:tubotv/services/provider_circuit_breaker.dart';
import 'package:tubotv/services/stream_validator.dart';
import 'package:tubotv/services/watch_history.dart';
import 'package:tubotv/widgets/arcade_detail_modal.dart';
import 'package:tubotv/widgets/arcade_touch_gamepad.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ErrorTelemetryService.instance.configureForTest();
    ProviderCircuitBreaker.instance.resetForTest();
    DeadStreamRegistry.instance.resetForTest();
  });

  group('Pillar #6 — E2E Critical Flows Suite', () {
    testWidgets('E2E #1: Perfil Niños aísla contenido +18 y exige PIN al salir',
        (tester) async {
      final profiles = ProfileService.instance;
      await profiles.load();
      await profiles.setPin('4321');
      final enteredKids = await profiles.switchProfile('kids');
      expect(enteredKids, isTrue);
      expect(profiles.isKidsMode, isTrue);

      const adultItem = VodItem(
        id: 'adult_01',
        title: 'Contenido XXX Erótico +18',
        poster: '',
        year: '2025',
        rating: '18+',
        genre: 'Hentai / Adulto',
        overview: 'Solo adultos',
        isSeries: false,
      );
      const kidsItem = VodItem(
        id: 'kids_01',
        title: 'Toy Story',
        poster: '',
        year: '1995',
        rating: 'G',
        genre: 'Animación · Aventura · Familia',
        overview: 'Aventura infantil de juguetes',
        isSeries: false,
      );

      expect(profiles.isVodAllowed(adultItem), isFalse);
      expect(profiles.isVodAllowed(kidsItem), isTrue);
      expect(profiles.isGenreChipAllowed('Hentai'), isFalse);

      // Salir sin PIN falla; salir con PIN correcto tiene éxito
      expect(await profiles.switchProfile('main', pin: '0000'), isFalse);
      expect(profiles.isKidsMode, isTrue);
      expect(await profiles.switchProfile('main', pin: '4321'), isTrue);
      expect(profiles.isKidsMode, isFalse);
    });

    testWidgets(
        'E2E #2: Arcade catálogo → ficha detalle → juegos similares → gamepad táctil + núcleo offline verificado',
        (tester) async {
      final game = ArcadeCatalogService.featuredClassics.first;
      final console = ArcadeCatalogService.consoleById(game.consoleId);

      // Verifica núcleo nativo C++ ARM64 empaquetado para la consola del juego seleccionado
      const nativeCoreMap = {
        'psp': 'libretro_ppsspp.so',
        'arcade': 'libretro_fbalpha2012.so',
        'ps1': 'libretro_pcsx_rearmed.so',
        'n64': 'libretro_mupen64plus_next_gles3.so',
        'snes': 'libretro_snes9x.so',
        'nds': 'libretro_melonds.so',
        'gba': 'libretro_mgba.so',
        'md': 'libretro_genesis_plus_gx.so',
        'nes': 'libretro_fceumm.so',
        'gbc': 'libretro_gambatte.so',
        'gb': 'libretro_gambatte.so',
      };
      final nativeSo = nativeCoreMap[console.id]!;
      expect(
          File('android/app/src/main/jniLibs/arm64-v8a/$nativeSo').existsSync(),
          isTrue);

      final dispatched = <List<List<int>>>[];
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var playTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: ArcadeDetailModal(
              game: game,
              onPlay: (_) async => playTapped = true,
              onSelectSimilar: (_) {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text(game.title), findsWidgets);
      expect(find.text('Títulos Similares'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Transición al controlador táctil Pro en horizontal y despacho de input real
      tester.view.physicalSize = const Size(900, 420);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: ArcadeTouchGamepad(
              consoleId: game.consoleId,
              accent: Colors.blueAccent,
              opacity: 0.8,
              controlScale: 1.0,
              useAnalogStick: false,
              hapticsEnabled: false,
              landscape: true,
              onInputBatch: dispatched.add,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('START'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(dispatched, isNotEmpty);
      expect(playTapped, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'E2E #3: Reproducción → progreso guardado → reanudación exacta en WatchHistory',
        (tester) async {
      final history = WatchHistory();
      await history.clear();

      const series = VodItem(
        id: 'jjk_e2e',
        title: 'Jujutsu Kaisen',
        poster: '',
        year: '2020',
        rating: '8.7',
        genre: 'Anime · Acción',
        overview: 'Hechiceros y maldiciones',
        isSeries: true,
        isAnime: true,
      );

      await history.record(
        series,
        positionSec: 742,
        durationSec: 1440,
        seasonNumber: 2,
        episodeNumber: 5,
        episodeTitle: 'Premature Death',
      );

      final saved = history.progressForItem(series);
      expect(saved, isNotNull);
      expect(saved!.seasonNumber, 2);
      expect(saved.episodeNumber, 5);
      expect(saved.positionSec, closeTo(742, 0.5));
      expect(saved.durationSec, closeTo(1440, 0.5));
      expect(saved.positionSec / saved.durationSec, closeTo(742 / 1440, 0.01));
    });

    testWidgets(
        'E2E #4: Circuit Breaker + Telemetría deduplicada + Live TV auto-demotion',
        (tester) async {
      final cb = ProviderCircuitBreaker.instance;
      final tel = ErrorTelemetryService.instance;
      final dead = DeadStreamRegistry.instance;
      final now = DateTime.now();

      for (var i = 0; i < 3; i++) {
        await cb.guard<List<VodItem>>(
          'jkanime',
          () async => throw Exception('HTTP 502 Bearer secret.jwt.token'),
          fallbackValue: const [],
          context: 'e2e.anime',
          now: now,
        );
      }

      expect(cb.allowRequest('jkanime', now: now), isFalse);
      final report = tel.buildDiagnosticReport(userNote: 'E2E check');
      expect(report, contains('jkanime=open'));
      expect(report, contains('Bearer [REDACTED]'));
      expect(report, isNot(contains('secret.jwt.token')));

      const ch1 = Channel(
        id: 'ch_1',
        name: 'Azteca 7',
        logo: '',
        group: 'México',
        country: 'MX',
        sources: [
          StreamSource(url: 'https://down.example.com/a7.m3u8', quality: 'HD'),
        ],
      );
      const ch2 = Channel(
        id: 'ch_2',
        name: 'Las Estrellas',
        logo: '',
        group: 'México',
        country: 'MX',
        sources: [
          StreamSource(url: 'https://up.example.com/est.m3u8', quality: 'HD'),
        ],
      );

      dead.recordDead('https://down.example.com/a7.m3u8', now: now);
      final merged = LiveTvSyncService.mergeChannels(
        const [ch1, ch2],
        const [],
        deadRegistry: dead,
      );
      expect(merged.first.name, 'Las Estrellas');
      expect(merged.last.name, 'Azteca 7');
    });
  });
}
