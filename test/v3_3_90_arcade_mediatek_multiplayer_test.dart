import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_local_server.dart';
import 'package:tubotv/services/arcade_multiplayer_service.dart';

void main() {
  group('Inutix Arcade — Optimización MediaTek / Mali', () {
    test('defaultCoreOptionsFor activa frameskip y opciones rápidas por consola en modo Fluido',
        () {
      final ps1Low = ArcadeLocalServer.defaultCoreOptionsFor('ps1', lowEnd: true);
      expect(ps1Low['pcsx_rearmed_frameskip_type'], 'auto');
      expect(ps1Low['pcsx_rearmed_dithering'], 'disabled');
      expect(ps1Low['pcsx_rearmed_spu_reverb'], 'disabled');
      expect(ps1Low['vsync'], 'disabled');
      expect(ps1Low['rewindEnabled'], 'disabled');

      final n64Low = ArcadeLocalServer.defaultCoreOptionsFor('n64', lowEnd: true);
      expect(n64Low['mupen64plus-43screensize'], '320x240');
      expect(n64Low['mupen64plus-EnableFBEmulation'], 'False');

      final snesLow =
          ArcadeLocalServer.defaultCoreOptionsFor('snes', lowEnd: true);
      expect(snesLow['snes9x_frameskip'], 'auto');

      final gbaLow = ArcadeLocalServer.defaultCoreOptionsFor('gba', lowEnd: true);
      expect(gbaLow['mgba_frameskip'], 'auto');

      final ps1High =
          ArcadeLocalServer.defaultCoreOptionsFor('ps1', lowEnd: false);
      expect(ps1High.containsKey('pcsx_rearmed_frameskip_type'), isFalse);
      expect(ps1High['rewindEnabled'], 'disabled');
    });

    test('ArcadeLocalServer inyecta detector GPU Mali, recorte DPR, core options y puente J1-J4',
        () async {
      final tmp = await Directory.systemTemp.createTemp('inutix_perf_test_');
      final server = ArcadeLocalServer();
      try {
        final romFile = File('${tmp.path}/ctr.chd');
        await romFile.writeAsBytes(Uint8List(2048));
        final saveFile = File('${tmp.path}/ctr.state');
        final ps1Game = ArcadeCatalogService.featuredClassics
            .firstWhere((g) => g.consoleId == 'ps1');
        final ps1Console = ArcadeCatalogService.consoleById('ps1');

        final uri = await server.start(
          game: ps1Game,
          console: ps1Console,
          romFile: romFile,
          saveFile: saveFile,
          accentHexCss: '#0ea5e9',
          perfMode: ArcadePerfMode.performance,
        );

        final res = await http.get(uri);
        expect(res.statusCode, 200);
        expect(res.body, contains('UNMASKED_RENDERER_WEBGL'));
        expect(res.body, contains('EJS_forceLegacyCores = __inutixUseLowEnd'));
        expect(res.body, contains('EJS_disableLocalStorage = true'));
        expect(res.body, contains('pcsx_rearmed_frameskip_type'));
        expect(res.body, contains('window.inutixPlayerBatch'));
        expect(res.body, contains('window.inutixReleasePlayer'));
        expect(res.body, contains('window.inutixSetMirror'));
        expect(res.body, contains("var __inutixPerfModeRequested = 'performance'"));
      } finally {
        await server.stop();
        await tmp.delete(recursive: true);
      }
    });
  });

  group('Inutix Arcade — Multijugador LAN (Host <-> J2/J3 + Espejo)', () {
    test('QR payload serializa y parsea sala correctamente', () {
      final room = ArcadeLanRoom(
        host: '192.168.100.30',
        port: 43210,
        code: '4829',
        gameTitle: 'Crash Team Racing',
        consoleId: 'ps1',
        consoleName: 'PS1',
        hostName: 'Cesar',
        playersCount: 2,
        lastSeen: DateTime.now(),
      );
      final parsed = ArcadeLanRoom.tryParseQrPayload(room.toQrPayload());
      expect(parsed, isNotNull);
      expect(parsed!.host, '192.168.100.30');
      expect(parsed.port, 43210);
      expect(parsed.code, '4829');
      expect(parsed.consoleId, 'ps1');
      expect(parsed.gameTitle, 'Crash Team Racing');
    });

    test(
        'Host WebSocket acepta J2 y J3, rechaza código inválido, reenvía inputs, transmite espejo y libera botones al salir',
        () async {
      final host = ArcadeMultiplayerHost();
      final client2 = ArcadeMultiplayerClient();
      final client3 = ArcadeMultiplayerClient();
      final receivedInputs = <(int, List<List<int>>)>[];
      final disconnectedSlots = <int>[];
      final mirrorStates = <bool>[];
      final inputCompleter = Completer<void>();

      final game = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.consoleId == 'ps1');
      final console = ArcadeCatalogService.consoleById('ps1');

      try {
        final started = await host.start(
          game: game,
          console: console,
          hostName: 'Cesar',
          enableUdpBeacon: false,
          bindAddress: InternetAddress.loopbackIPv4,
          onInput: (slot, batch) {
            receivedInputs.add((slot, batch));
            if (!inputCompleter.isCompleted) inputCompleter.complete();
          },
          onPlayerDisconnected: disconnectedSlots.add,
          onMirrorNeedChanged: mirrorStates.add,
        );
        expect(started, isTrue);
        expect(host.code.length, 4);

        // 1) /info directo devuelve metadatos de la sala
        final probed = await ArcadeLanDiscovery.probeDirect('127.0.0.1', host.port);
        expect(probed, isNotNull);
        expect(probed!.code, host.code);
        expect(probed.consoleId, 'ps1');

        // 2) Código incorrecto es rechazado
        final wrongClient = ArcadeMultiplayerClient();
        final badOk = await wrongClient.connect(
          host: '127.0.0.1',
          port: host.port,
          code: '0000',
          playerName: 'Intruso',
        );
        expect(badOk, isFalse);
        wrongClient.dispose();

        // 3) J2 y J3 se conectan simultáneamente
        final ok2 = await client2.connect(
          host: '127.0.0.1',
          port: host.port,
          code: host.code,
          playerName: 'Luis',
        );
        final ok3 = await client3.connect(
          host: '127.0.0.1',
          port: host.port,
          code: host.code,
          playerName: 'Ana',
        );
        expect(ok2, isTrue);
        expect(ok3, isTrue);
        expect(client2.playerNumber, 2);
        expect(client3.playerNumber, 3);
        expect(host.totalPlayers, 3);

        // 4) J2 envía lote de botones y el Host los recibe en slot 1
        client2.sendInputBatch([
          [8, 1],
          [0, 1],
        ]);
        await inputCompleter.future.timeout(const Duration(seconds: 3));
        expect(receivedInputs.first.$1, 1);
        expect(receivedInputs.first.$2, [
          [8, 1],
          [0, 1],
        ]);

        // 5) J2 activa Pantalla Espejo -> Host recibe callback y transmite fotograma
        final frameCompleter = Completer<Uint8List>();
        client2.mirrorFrameNotifier.addListener(() {
          final v = client2.mirrorFrameNotifier.value;
          if (v != null && !frameCompleter.isCompleted) {
            frameCompleter.complete(v);
          }
        });
        client2.setMirrorEnabled(true);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(host.hasMirrorSubscribers, isTrue);
        expect(mirrorStates.last, isTrue);

        final fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
        host.broadcastMirrorFrame(base64Encode(fakeJpeg));
        final gotFrame =
            await frameCompleter.future.timeout(const Duration(seconds: 3));
        expect(gotFrame, fakeJpeg);

        // 6) Al desconectarse J2, libera botones de slot 1 y apaga espejo
        await client2.disconnect();
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(disconnectedSlots, contains(1));
        expect(host.hasMirrorSubscribers, isFalse);
        expect(host.totalPlayers, 2);
      } finally {
        client2.dispose();
        client3.dispose();
        await host.stop();
        host.dispose();
      }
    });

    test(
        'Multijugador En Línea (wss://api.inutix.com/v1/arcade/ws): autentica por Bearer header (cero token en URL), crea código 6 chars, sincroniza J2 y espejo',
        () async {
      // Mini relay simulando exactamente inutix_relay_edge_go/arcade_hub.go
      final relayServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final seenAuthHeaders = <String>[];
      final seenQueryStrings = <String>[];
      WebSocket? hostSock;
      WebSocket? guestSock;
      String roomCode = 'K7M4P2';

      relayServer.listen((req) async {
        seenAuthHeaders.add(req.headers.value('authorization') ?? '');
        seenQueryStrings.add(req.uri.query);
        final role = req.uri.queryParameters['role'];
        final ws = await WebSocketTransformer.upgrade(req);
        if (role == 'host') {
          hostSock = ws;
          ws.add(jsonEncode({'t': 'hosted', 'code': roomCode, 'maxPlayers': 4}));
          ws.listen((raw) {
            final m = jsonDecode(raw as String) as Map;
            if (m['t'] == 'frame' && guestSock != null) {
              guestSock!.add(jsonEncode({'t': 'frame', 'd': m['d']}));
            }
          });
        } else if (role == 'guest') {
          guestSock = ws;
          ws.add(jsonEncode({
            't': 'welcome',
            'slot': 1,
            'playerNumber': 2,
            'code': roomCode,
            'gameTitle': 'Crash Team Racing',
            'consoleId': 'ps1',
            'consoleName': 'PS1',
            'hostName': 'Cesar',
          }));
          hostSock?.add(jsonEncode({'t': 'join', 'slot': 1, 'name': 'Luis'}));
          ws.listen(
            (raw) {
              final m = jsonDecode(raw as String) as Map;
              if (m['t'] == 'in') {
                hostSock?.add(
                    jsonEncode({'t': 'in', 'slot': 1, 'b': m['b']}));
              } else if (m['t'] == 'mirror') {
                hostSock?.add(jsonEncode({
                  't': 'mirror',
                  'slot': 1,
                  'on': m['on'],
                  'anyMirror': m['on'],
                }));
              }
            },
            onDone: () {
              hostSock?.add(
                  jsonEncode({'t': 'leave', 'slot': 1, 'anyMirror': false}));
            },
          );
        }
      });

      final host = ArcadeMultiplayerHost();
      final client = ArcadeMultiplayerClient();
      final inputs = <(int, List<List<int>>)>[];
      final inputDone = Completer<void>();
      final mirrorDone = Completer<bool>();
      final frameDone = Completer<Uint8List>();
      final ps1Game = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.consoleId == 'ps1');
      final ps1Console = ArcadeCatalogService.consoleById('ps1');
      final wsUrl = 'ws://127.0.0.1:${relayServer.port}/v1/arcade/ws';

      try {
        final okHost = await host.startOnline(
          game: ps1Game,
          console: ps1Console,
          hostName: 'Cesar',
          wsBaseUrlOverride: wsUrl,
          authTokenOverride: 'inutix_ses_test_token_123',
          onInput: (slot, b) {
            inputs.add((slot, b));
            if (!inputDone.isCompleted) inputDone.complete();
          },
          onPlayerDisconnected: (_) {},
          onMirrorNeedChanged: (on) {
            if (on && !mirrorDone.isCompleted) mirrorDone.complete(true);
          },
        );
        expect(okHost, isTrue);
        expect(host.isOnline, isTrue);
        expect(host.code, 'K7M4P2');

        client.mirrorFrameNotifier.addListener(() {
          final v = client.mirrorFrameNotifier.value;
          if (v != null && !frameDone.isCompleted) frameDone.complete(v);
        });
        final okGuest = await client.connectOnline(
          code: 'k7m4p2',
          playerName: 'Luis',
          autoMirror: true,
          wsBaseUrlOverride: wsUrl,
          authTokenOverride: 'inutix_ses_guest_456',
        );
        expect(okGuest, isTrue);
        expect(client.playerNumber, 2);
        expect(client.mirrorEnabled, isTrue);

        // Regla de seguridad: token SIEMPRE en header Bearer y NUNCA en query string
        expect(seenAuthHeaders,
            containsAll(['Bearer inutix_ses_test_token_123', 'Bearer inutix_ses_guest_456']));
        for (final qs in seenQueryStrings) {
          expect(qs, isNot(contains('inutix_ses_')));
          expect(qs, isNot(contains('token')));
        }

        // Espejo automático activado -> Host recibe petición y envía fotograma
        expect(await mirrorDone.future.timeout(const Duration(seconds: 3)), isTrue);
        final jpeg = Uint8List.fromList([0xFF, 0xD8, 1, 2, 3, 4]);
        host.broadcastMirrorFrame(base64Encode(jpeg));
        expect(await frameDone.future.timeout(const Duration(seconds: 3)), jpeg);

        // Input J2 -> llega a Host con slot 1
        client.sendInputBatch([
          [9, 1],
        ]);
        await inputDone.future.timeout(const Duration(seconds: 3));
        expect(inputs.first.$1, 1);
        expect(inputs.first.$2, [
          [9, 1],
        ]);

        // QR online roundtrip
        final qr = host.roomDescriptor!.toQrPayload(isOnline: true);
        final parsed = ArcadeLanRoom.tryParseQrPayload(qr);
        expect(parsed?.host, 'online');
        expect(parsed?.code, 'K7M4P2');
      } finally {
        client.dispose();
        await host.stop();
        host.dispose();
        await relayServer.close(force: true);
      }
    });

    test(
      'Catálogo Arcade clasifica 4J, 2J y 1J (portátiles siempre 1J) con fallback JSON retrocompatible',
      () {
        ArcadeGame byId(String id) =>
            ArcadeCatalogService.featuredClassics.firstWhere((g) => g.id == id);

        // 4 Jugadores reales
        for (final id in const [
          'n64_mk64',
          'n64_smash',
          'n64_goldeneye',
          'n64_starfox',
          'ps1_ctr',
        ]) {
          final g = byId(id);
          expect(g.maxPlayers, 4, reason: '$id debe ser 4J');
          expect(g.isMultiplayer, isTrue);
          expect(g.playersBadge, '4J');
          expect(g.multiplayerNote, isNotEmpty);
        }

        // 2 Jugadores reales
        for (final id in const [
          'snes_sf2t',
          'snes_smk',
          'ps1_tekken3',
          'nes_contra',
          'md_sor2',
          'md_mk2',
          'md_sonic2',
          'ps1_gt1',
          'ps1_thps',
        ]) {
          final g = byId(id);
          expect(g.maxPlayers, 2, reason: '$id debe ser 2J');
          expect(g.isMultiplayer, isTrue);
          expect(g.playersBadge, '2J');
          expect(g.multiplayerNote, isNotEmpty);
        }

        // 1 Jugador reales (incluyendo portátiles GBA/GBC/GB aunque sean carreras)
        for (final id in const [
          'gba_emerald',
          'gba_mksc',
          'n64_oot',
          'n64_sm64',
          'ps1_silenth',
          'ps1_crash2',
          'md_sonic1',
          'gbc_gold',
        ]) {
          final g = byId(id);
          expect(g.maxPlayers, 1, reason: '$id debe ser 1J');
          expect(g.isMultiplayer, isFalse);
          expect(g.playersBadge, '1J');
        }

        // Fallback retrocompatible cuando JSON en caché de disco no trae maxPlayers
        final legacyJson = <String, dynamic>{
          'id': 'n64_mk64_cached',
          'title': 'Mario Kart 64',
          'consoleId': 'n64',
          'fileName': 'Mario Kart 64 (USA).z64',
          'archiveId': 'N64ROMsPACK',
          'sizeBytes': 12345,
          'genre': 'Carreras',
          'boxartUrl': '',
        };
        final hydrated = ArcadeGame.fromJson(legacyJson);
        expect(hydrated.maxPlayers, 4);
        expect(hydrated.isMultiplayer, isTrue);
        expect(hydrated.multiplayerNote, 'Pantalla dividida');

        // Round-trip completo
        final roundTrip = ArcadeGame.fromJson(hydrated.toJson());
        expect(roundTrip.maxPlayers, 4);
        expect(roundTrip.multiplayerNote, 'Pantalla dividida');
      },
    );

    test(
      'WebSocket En Línea ignora connectionFactory global (HttpOverrides) que rompe detachSocket en Android',
      () async {
        final relayServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        relayServer.listen((HttpRequest req) async {
          if (req.uri.path == '/v1/arcade/ws' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.add(jsonEncode({'t': 'hosted', 'code': 'Z9Q2W4'}));
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final host = ArcadeMultiplayerHost();
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = _PoisonConnectionFactoryOverrides();
        try {
          final ok = await host.startOnline(
            game: ArcadeCatalogService.featuredClassics.first,
            console: ArcadeCatalogService.consoleById('nes'),
            hostName: 'Cesar',
            onInput: (_, __) {},
            onPlayerDisconnected: (_) {},
            onMirrorNeedChanged: (_) {},
            wsBaseUrlOverride:
                'ws://127.0.0.1:${relayServer.port}/v1/arcade/ws',
            authTokenOverride: 'inutix_ses_test',
          );
          expect(ok, isTrue, reason: 'No debe fallar por HttpOverrides global');
          expect(host.code, 'Z9Q2W4');
        } finally {
          HttpOverrides.global = prevOverrides;
          await host.stop();
          host.dispose();
          await relayServer.close(force: true);
        }
      },
    );
  });
}

class _PoisonConnectionFactoryOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final c = super.createHttpClient(context);
    c.connectionFactory = (uri, proxyHost, proxyPort) {
      throw const SocketException('poisoned global connectionFactory');
    };
    return c;
  }
}
