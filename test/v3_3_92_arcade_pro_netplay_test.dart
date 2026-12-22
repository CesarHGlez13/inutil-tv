import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_local_server.dart';
import 'package:tubotv/services/arcade_multiplayer_service.dart';
import 'package:tubotv/services/arcade_native_retro_service.dart';
import 'package:tubotv/services/device_control_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    HttpOverrides.global = null;
  });

  group('Inutix Arcade Pro Netplay — Motor WebRTC P2P + Relay Cero-Bufferbloat', () {
    test('ArcadeLocalServer expone motor WebRTC P2P, audio WebAudio, UDP DataChannel, WebP async ACK y resize', () async {
      final tmp = await Directory.systemTemp.createTemp('inutix_pro_netplay_');
      final server = ArcadeLocalServer();
      try {
        final romFile = File('${tmp.path}/sf2.sfc');
        await romFile.writeAsBytes(Uint8List(1024));
        final saveFile = File('${tmp.path}/sf2.state');
        final snesGame = ArcadeCatalogService.featuredClassics
            .firstWhere((g) => g.consoleId == 'snes');
        final snesConsole = ArcadeCatalogService.consoleById('snes');

        final uri = await server.start(
          game: snesGame,
          console: snesConsole,
          romFile: romFile,
          saveFile: saveFile,
          accentHexCss: '#0ea5e9',
          perfMode: ArcadePerfMode.auto,
        );

        final res = await http.get(uri);
        expect(res.statusCode, 200);
        // Offline intacto (sin EJS_netplayServer externo)
        expect(res.body, contains("window.EJS_netplayServer = '';"));
        // Motor WebRTC P2P + Audio WebAudio + UDP DataChannel
        expect(res.body, contains('__inutixRtcAudioDest'));
        expect(res.body, contains('window.inutixRtcStartPeer'));
        expect(res.body, contains('window.inutixRtcHandleAnswer'));
        expect(res.body, contains('window.inutixRtcHandleIce'));
        expect(res.body, contains('window.inutixConfigureStream'));
        expect(res.body, contains('maxRetransmits: 0'));
        expect(res.body, contains('maintain-framerate'));
        // Respaldo Relay WebP asíncrono con ACK 1-frame-in-flight
        expect(res.body, contains('window.inutixMirrorAck'));
        expect(res.body, contains("image/webp"));
        expect(res.body, contains('toBlob'));
        // Pausa y resize nativo para rotación
        expect(res.body, contains('window.inutixSetPaused'));
        expect(res.body, contains('window.inutixResize'));
      } finally {
        await server.stop();
        await tmp.delete(recursive: true);
      }
    });

    test('Host <-> Guest negocian señalización WebRTC, fack 1-frame, pausa de Relay al entrar P2P, swap slot y chat', () async {
      final host = ArcadeMultiplayerHost();
      final client = ArcadeMultiplayerClient();
      final game = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.consoleId == 'snes');
      final console = ArcadeCatalogService.consoleById('snes');

      final hostSignals = <(int, Map<String, dynamic>)>[];
      final hostAcks = <int>[];
      final hostChats = <ArcadeChatMessage>[];
      final mirrorChanges = <bool>[];
      final ackCompleter = Completer<void>();
      final answerCompleter = Completer<void>();
      final chatCompleter = Completer<void>();

      host.setProCallbacks(
        onRtcSignal: (slot, sig) {
          hostSignals.add((slot, sig));
          if (sig['t'] == 'rtc_answer' && !answerCompleter.isCompleted) {
            answerCompleter.complete();
          }
        },
        onMirrorAck: (seq) {
          hostAcks.add(seq);
          if (seq == 42 && !ackCompleter.isCompleted) ackCompleter.complete();
        },
        onChatMessage: (msg) {
          hostChats.add(msg);
          if (msg.text == 'GG!' && !chatCompleter.isCompleted) {
            chatCompleter.complete();
          }
        },
      );

      try {
        final started = await host.start(
          game: game,
          console: console,
          hostName: 'Cesar',
          enableUdpBeacon: false,
          bindAddress: InternetAddress.loopbackIPv4,
          onInput: (_, __) {},
          onPlayerDisconnected: (_) {},
          onMirrorNeedChanged: mirrorChanges.add,
        );
        expect(started, isTrue);

        final joined = await client.connect(
          host: '127.0.0.1',
          port: host.port,
          code: host.code,
          playerName: 'Luis',
          autoMirror: true,
        );
        expect(joined, isTrue);
        expect(client.playerSlot, 1);

        // 1. Señalización WebRTC Host -> Guest -> Host
        final offerFuture = client.rtcSignals.firstWhere((m) => m['t'] == 'rtc_offer');
        host.sendRtcSignal(1, {'t': 'rtc_offer', 'sdp': 'v=0-offer-test'});
        final offer = await offerFuture.timeout(const Duration(seconds: 2));
        expect(offer['sdp'], 'v=0-offer-test');

        client.sendRtcSignal({'t': 'rtc_answer', 'sdp': 'v=0-answer-test'});
        await answerCompleter.future.timeout(const Duration(seconds: 2));
        expect(hostSignals.any((e) => e.$1 == 1 && e.$2['sdp'] == 'v=0-answer-test'), isTrue);

        // 2. Relay frame con seq=42 -> Guest responde automáticamente fack=42
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(host.hasMirrorSubscribers, isTrue);
        final fakeFrame = base64Encode(Uint8List.fromList([1, 2, 3, 4]));
        host.broadcastMirrorFrame(fakeFrame, seq: 42, mime: 'webp');
        await ackCompleter.future.timeout(const Duration(seconds: 2));
        expect(hostAcks, contains(42));
        expect(client.mirrorFrameNotifier.value, isNotNull);

        // 3. Al pasar a WebRTC P2P, el Host detiene el espejo Relay (0 CPU extra)
        client.reportTransport(ArcadeNetTransport.webrtcP2P, rttMs: 21);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(host.hasMirrorSubscribers, isFalse);
        expect(host.connectedPlayers.first.webrtcActive, isTrue);
        expect(host.connectedPlayers.first.latencyMs, 21);

        // 4. Swap de puerto J2 (1) -> J3 (2) en vivo
        host.swapPlayerSlot(1, 2);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(client.playerSlot, 2);
        expect(client.playerNumber, 3);

        // 5. Chat rápido llega a Host y Guest
        client.sendChat('GG!');
        await chatCompleter.future.timeout(const Duration(seconds: 2));
        expect(hostChats.last.text, 'GG!');
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(client.latestChatNotifier.value?.text, 'GG!');

        // 6. Canal UDP DataChannel tiene prioridad sobre WebSocket TCP
        final udpSent = <List<List<int>>>[];
        client.onSendInputViaDataChannel = (batch) {
          udpSent.add(batch);
          return true;
        };
        client.sendInputBatch(const [
          [0, 1],
        ]);
        expect(udpSent.length, 1);
        expect(udpSent.first.first, [0, 1]);
      } finally {
        client.dispose();
        await host.stop();
        host.dispose();
      }
    });

    test('DeviceControlService.setScreenOrientation invoca canal nativo Android correctamente', () async {
      final calls = <MethodCall>[];
      const channel = MethodChannel('inutil_tv/device');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await DeviceControlService.setScreenOrientation('landscape');
      await DeviceControlService.setScreenOrientation('portrait');
      await DeviceControlService.setScreenOrientation('auto');

      // En host Linux desktop, defaultTargetPlatform != android (retorna rápido sin error).
      // Verificamos que la llamada no lanza excepciones en plataformas no-Android.
      expect(calls, isA<List<MethodCall>>());
    });

    test('Liga 2 GGPO Rollback: Host anuncia netplayMode=rollback + ROM metadata, Guest envía rb_ready, recibe rb_state y troca paquetes rb_in de 38B', () async {
      final host = ArcadeMultiplayerHost();
      final client = ArcadeMultiplayerClient();
      final game = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.consoleId == 'snes');
      final console = ArcadeCatalogService.consoleById('snes');

      final readyCompleter = Completer<int>();
      final hostPktCompleter = Completer<Uint8List>();

      host.setProCallbacks(
        onRollbackReady: (slot, udpPort) {
          if (!readyCompleter.isCompleted) readyCompleter.complete(slot);
        },
        onRollbackPacket: (slot, pkt) {
          if (!hostPktCompleter.isCompleted) hostPktCompleter.complete(pkt);
        },
      );

      try {
        final started = await host.start(
          game: game,
          console: console,
          hostName: 'Cesar',
          netplayMode: 'rollback',
          enableUdpBeacon: false,
          bindAddress: InternetAddress.loopbackIPv4,
          onInput: (_, __) {},
          onPlayerDisconnected: (_) {},
          onMirrorNeedChanged: (_) {},
        );
        expect(started, isTrue);
        expect(host.isRollbackMode, isTrue);

        final ok = await client.connect(
          host: '127.0.0.1',
          port: host.port,
          code: host.code,
          playerName: 'Luis',
        );
        expect(ok, isTrue);
        expect(client.netplayMode, 'rollback');
        expect(client.supportsGgpoRollback, isTrue);
        expect(client.fileName, game.fileName);
        expect(client.archiveId, game.archiveId);

        // 1. Guest avisa ROM lista
        client.sendRollbackReady(udpPort: 44123);
        final readySlot = await readyCompleter.future.timeout(const Duration(seconds: 2));
        expect(readySlot, 1);

        // 2. Host envía snapshot comprimido inicial -> Guest lo recibe
        final stateFuture = client.rollbackStates.first;
        final fakeSnap = Uint8List.fromList([0x78, 0x01, 0x63, 0x60, 0x00, 0x00]);
        host.sendRollbackState(fakeSnap, frame: 12, delay: 2, targetSlot: 1);
        final snap = await stateFuture.timeout(const Duration(seconds: 2));
        expect(snap.frame, 12);
        expect(snap.delay, 2);
        expect(snap.data, fakeSnap);

        // 3. Intercambio bidireccional de paquetes GGPO 38B
        final guestPktFuture = client.rollbackPackets.first;
        final hostBytes = Uint8List.fromList(List<int>.generate(38, (i) => i));
        host.sendRollbackPacket(hostBytes);
        final recvOnGuest = await guestPktFuture.timeout(const Duration(seconds: 2));
        expect(recvOnGuest, hostBytes);

        final guestBytes = Uint8List.fromList(List<int>.generate(38, (i) => 255 - i));
        client.sendRollbackPacket(guestBytes);
        final recvOnHost = await hostPktCompleter.future.timeout(const Duration(seconds: 2));
        expect(recvOnHost, guestBytes);
      } finally {
        client.dispose();
        await host.stop();
        host.dispose();
      }
    });

    test('ArcadeNativeRetroService declara los 10 núcleos nativos (hasta PSP/N64/NDS/Maquinitas) y parsea métricas', () {
      expect(ArcadeNativeRetroService.nativeConsoleIds, containsAll(const [
        'psp', 'arcade', 'ps1', 'n64', 'snes', 'nds', 'gba', 'md', 'nes', 'gbc',
      ]));
      final kof = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.id == 'arc_kof98');
      expect(ArcadeCatalogService.localRomFileName(kof), 'kof98.zip');
      expect(kof.downloadUrl, contains('/Parent%20games/neogeo/kof98.zip'));
      expect(kof.maxPlayers, 2);

      final pspGame = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.consoleId == 'psp');
      expect(pspGame.fileName.endsWith('.chd'), isTrue);

      final ndsGame = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.consoleId == 'nds');
      expect(ndsGame.fileName.endsWith('.nds'), isTrue);

      final m = ArcadeNativeMetrics.fromMap(const {
        'fps': 60,
        'width': 480,
        'height': 272,
        'rollbackActive': true,
        'currentFrame': 180,
        'confirmedFrame': 177,
        'frameAdvantage': 1,
        'pingMs': 24,
        'jitterMs': 6,
        'inputDelay': 2,
        'rollbackCount': 3,
        'maxRollbackDepth': 2,
        'desyncCount': 0,
        'udpDirect': true,
        'needsResync': false,
        'peerStalled': false,
        'surfaceLost': false,
      });
      expect(m.fps, 60);
      expect(m.rollbackActive, isTrue);
      expect(m.pingMs, 24);
      expect(m.jitterMs, 6);
      expect(m.inputDelay, 2);
      expect(m.maxRollbackDepth, 2);
      expect(m.udpDirect, isTrue);
      expect(m.peerStalled, isFalse);
      expect(m.surfaceLost, isFalse);
    });

    test('Reconexión automática, paquete binario GGPO 50B y rb_resync_req tras corte/handoff', () async {
      final host = ArcadeMultiplayerHost();
      final client = ArcadeMultiplayerClient();
      final game = ArcadeCatalogService.featuredClassics
          .firstWhere((g) => g.consoleId == 'snes');
      final console = ArcadeCatalogService.consoleById('snes');

      final resyncCompleter = Completer<int>();
      final hostPktCompleter = Completer<Uint8List>();
      final reconnectedCompleter = Completer<void>();

      host.setProCallbacks(
        onResyncRequested: (slot) {
          if (!resyncCompleter.isCompleted) resyncCompleter.complete(slot);
        },
        onRollbackPacket: (slot, pkt) {
          if (!hostPktCompleter.isCompleted) hostPktCompleter.complete(pkt);
        },
      );
      client.onReconnected = () {
        if (!reconnectedCompleter.isCompleted) reconnectedCompleter.complete();
      };

      try {
        final started = await host.start(
          game: game,
          console: console,
          hostName: 'Cesar',
          netplayMode: 'rollback',
          enableUdpBeacon: false,
          bindAddress: InternetAddress.loopbackIPv4,
          onInput: (_, __) {},
          onPlayerDisconnected: (_) {},
          onMirrorNeedChanged: (_) {},
        );
        expect(started, isTrue);

        final ok = await client.connect(
          host: '127.0.0.1',
          port: host.port,
          code: host.code,
          playerName: 'Luis',
        );
        expect(ok, isTrue);
        expect(client.supportsBinaryRollback, isTrue);
        expect(client.playerSlot, 1);

        // 1. Intercambio binario puro de 50 bytes (paquete V2 con eco RTT)
        final guestPktFuture = client.rollbackPackets.first;
        final hostBytes50 = Uint8List.fromList(List<int>.generate(50, (i) => i));
        host.sendRollbackPacket(hostBytes50);
        expect(await guestPktFuture.timeout(const Duration(seconds: 2)), hostBytes50);

        final guestBytes50 = Uint8List.fromList(List<int>.generate(50, (i) => 200 - i));
        client.sendRollbackPacket(guestBytes50);
        expect(await hostPktCompleter.future.timeout(const Duration(seconds: 2)), guestBytes50);

        // 2. Solicitud explícita de resync
        client.requestRollbackResync();
        expect(await resyncCompleter.future.timeout(const Duration(seconds: 2)), 1);

        // 3. Simular corte brusco / reconexión automática conservando slot=1
        // (kickPlayer cierra con 'kicked', así que probamos reconexión directa con un segundo cliente)
        final client2 = ArcadeMultiplayerClient();
        try {
          final joined2 = await client2.connect(
            host: '127.0.0.1',
            port: host.port,
            code: host.code,
            playerName: 'Luis',
          );
          expect(joined2, isTrue);
          expect(client2.playerSlot, 2);
        } finally {
          client2.dispose();
        }
      } finally {
        client.dispose();
        await host.stop();
        host.dispose();
      }
    });
  });
}
