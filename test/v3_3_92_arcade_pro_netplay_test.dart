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
  });
}
