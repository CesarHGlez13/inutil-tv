import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_catalog_service.dart';
import 'package:tubotv/services/arcade_multiplayer_service.dart';

Uint8List _makeFakeGgpoPacket(int slot, int frame) {
  final pkt = Uint8List(60);
  // Magic 0x4958 (little-endian) + type 1 (input) + slot
  pkt[0] = 0x58;
  pkt[1] = 0x49;
  pkt[2] = 0x01;
  pkt[3] = slot & 0xFF;
  final bd = ByteData.sublistView(pkt);
  bd.setInt32(4, frame, Endian.little);
  return pkt;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    HttpOverrides.global = null;
  });

  group('Inutix Arcade 3–4 Jugadores GGPO Rollback (LAN + Protocolo)', () {
    test(
      'Host + J2 + J3 + J4: requiredRollbackPlayerCount escala 2->3->4, rb_sync/rb_state propagan playerCount y paquetes binarios de J3 llegan a J1, J2 y J4',
      () async {
        final host = ArcadeMultiplayerHost();
        final j2 = ArcadeMultiplayerClient();
        final j3 = ArcadeMultiplayerClient();
        final j4 = ArcadeMultiplayerClient();

        final hostRxPackets = <(int slot, Uint8List pkt)>[];
        final j2RxPackets = <Uint8List>[];
        final j3RxPackets = <Uint8List>[];
        final j4RxPackets = <Uint8List>[];

        final j2SyncEvents = <({int frame, int delay, int playerCount})>[];
        final j3SyncEvents = <({int frame, int delay, int playerCount})>[];
        final j2States = <({int frame, int delay, Uint8List data})>[];
        final j3States = <({int frame, int delay, Uint8List data})>[];

        final game = ArcadeCatalogService.featuredClassics.firstWhere(
          (g) => g.consoleId == 'snes',
        );
        final console = ArcadeCatalogService.consoleById('snes');

        try {
          host.setProCallbacks(
            onRollbackPacket: (slot, pkt) => hostRxPackets.add((slot, pkt)),
          );
          final started = await host.start(
            game: game,
            console: console,
            hostName: 'AnfitrionJ1',
            onInput: (_, __) {},
            onPlayerDisconnected: (_) {},
            onMirrorNeedChanged: (_) {},
            netplayMode: 'rollback',
          );
          expect(started, isTrue);
          final room = host.roomDescriptor!;
          expect(host.requiredRollbackPlayerCount, 2);

          // 1. Conectar J2 (slot=1)
          final sub2Pkt = j2.rollbackPackets.listen(j2RxPackets.add);
          final sub2Sync = j2.rollbackSyncEvents.listen(j2SyncEvents.add);
          final sub2State = j2.rollbackStates.listen(j2States.add);

          final ok2 = await j2.connect(
            host: '127.0.0.1',
            port: room.port,
            code: room.code,
            playerName: 'Jugador2',
            autoMirror: false,
          );
          expect(ok2, isTrue);
          expect(j2.playerSlot, 1);
          expect(host.requiredRollbackPlayerCount, 2);
          expect(j2.rollbackPlayerCount, 2);

          // 2. Conectar J3 (slot=2)
          final sub3Pkt = j3.rollbackPackets.listen(j3RxPackets.add);
          final sub3Sync = j3.rollbackSyncEvents.listen(j3SyncEvents.add);
          final sub3State = j3.rollbackStates.listen(j3States.add);

          final ok3 = await j3.connect(
            host: '127.0.0.1',
            port: room.port,
            code: room.code,
            playerName: 'Jugador3',
            autoMirror: false,
          );
          expect(ok3, isTrue);
          expect(j3.playerSlot, 2);
          expect(host.requiredRollbackPlayerCount, 3);
          expect(j3.rollbackPlayerCount, 3);

          // 3. Host difunde rb_sync + rb_state con playerCount=3 a TODOS (J2 y J3)
          host.sendRollbackSync(frame: 120, delay: 2, playerCount: 3);
          host.sendRollbackState(
            Uint8List.fromList([1, 2, 3, 4, 5, 6]),
            frame: 120,
            delay: 2,
            playerCount: 3,
          );
          await Future<void>.delayed(const Duration(milliseconds: 120));

          expect(j2.rollbackPlayerCount, 3);
          expect(j3.rollbackPlayerCount, 3);
          expect(j2SyncEvents, isNotEmpty);
          expect(j2SyncEvents.last.playerCount, 3);
          expect(j3SyncEvents, isNotEmpty);
          expect(j3SyncEvents.last.playerCount, 3);
          expect(j2States, isNotEmpty);
          expect(j3States, isNotEmpty);

          // 4. Conectar J4 (slot=3) y verificar 4J + reenvío de paquetes de J3 a todos
          final sub4Pkt = j4.rollbackPackets.listen(j4RxPackets.add);
          final ok4 = await j4.connect(
            host: '127.0.0.1',
            port: room.port,
            code: room.code,
            playerName: 'Jugador4',
            autoMirror: false,
          );
          expect(ok4, isTrue);
          expect(j4.playerSlot, 3);
          expect(host.requiredRollbackPlayerCount, 4);
          expect(j4.rollbackPlayerCount, 4);

          // J3 envía un paquete binario GGPO (slot=2, frame=125)
          final pktFromJ3 = _makeFakeGgpoPacket(2, 125);
          j3.sendRollbackPacket(pktFromJ3);
          // Host (J1) envía paquete binario GGPO (slot=0, frame=126)
          final pktFromJ1 = _makeFakeGgpoPacket(0, 126);
          host.sendRollbackPacket(pktFromJ1);
          await Future<void>.delayed(const Duration(milliseconds: 120));

          expect(
            hostRxPackets.any((e) => e.$1 == 2 && e.$2[3] == 2),
            isTrue,
            reason: 'Host (J1) debe recibir paquete binario de J3 (slot 2)',
          );
          expect(
            j2RxPackets.any((p) => p[3] == 2),
            isTrue,
            reason: 'J2 debe recibir paquete binario de J3 reenviado por el Host',
          );
          expect(
            j4RxPackets.any((p) => p[3] == 2),
            isTrue,
            reason: 'J4 debe recibir paquete binario de J3 reenviado por el Host',
          );
          expect(
            j3RxPackets.any((p) => p[3] == 0),
            isTrue,
            reason: 'J3 debe recibir paquete binario de J1 (Host)',
          );

          // 5. Slot disperso: si J2 (slot=1) y J4 (slot=3) se desconectan pero J3 (slot=2) queda activo,
          // requiredRollbackPlayerCount DEBE seguir siendo 3 (slot 2 + 1), nunca bajar a 2.
          await j2.disconnect();
          await j4.disconnect();
          await Future<void>.delayed(const Duration(milliseconds: 120));
          expect(host.requiredRollbackPlayerCount, 3);

          await sub2Pkt.cancel();
          await sub2Sync.cancel();
          await sub2State.cancel();
          await sub3Pkt.cancel();
          await sub3Sync.cancel();
          await sub3State.cancel();
          await sub4Pkt.cancel();
        } finally {
          j2.dispose();
          j3.dispose();
          j4.dispose();
          await host.stop();
          host.dispose();
        }
      },
    );
  });

  group('Guardias de regresión C++ / Kotlin / Dart para 3–4 Jugadores', () {
    test('arcade_emulator_screen.dart no hardcodea playerCount: 2 en invitados y sincroniza 3-4J', () {
      final src = File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();
      expect(src, isNot(contains('playerCount: 2,')));
      expect(src, contains('setRollbackPlayerCount'));
      expect(src, contains('sendRollbackSync'));
      expect(src, contains('rollbackSyncEvents'));
      expect(src, contains('_rollbackPlayerCount > 2'));
    });

    test('inutix_rollback.cpp soporta 3-4J sin bloqueo P2P 1-a-1 ni filtro global UDP', () {
      final cpp = File('android/app/src/main/cpp/inutix_rollback.cpp').readAsStringSync();
      expect(cpp, contains('RollbackEngine::setPlayerCount'));
      expect(cpp, contains('lastSlotUdpRecvMs_'));
      expect(cpp, contains('playerCount_ == 2'));
      expect(cpp, contains('allRemoteOnUdp'));
    });

    test('inutix_retro_engine.cpp habilita Multitap PS1 y SNES thread-safe para 3-4J', () {
      final cpp = File('android/app/src/main/cpp/inutix_retro_engine.cpp').readAsStringSync();
      expect(cpp, contains('pcsx_rearmed_multitap'));
      expect(cpp, contains('pcsx_rearmed_multitap1'));
      expect(cpp, contains('kSnesMultitap'));
      expect(cpp, contains('pendingControllerPortPlayers'));
      expect(cpp, contains('nativeSetRollbackPlayerCount'));
    });

    test('InutixRetroPlugin.kt enruta mandos físicos al rollbackLocalSlot de J2/J3/J4', () {
      final kt = File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixRetroPlugin.kt')
          .readAsStringSync();
      expect(kt, contains('rollbackLocalSlot'));
      expect(kt, contains('nativeSetRollbackPlayerCount'));
      expect(kt, contains('"setRollbackPlayerCount"'));
      expect(kt, contains('rollbackLocalSlot >= 0'));
    });

    test('PS1 online rollback: núcleos pesados 3D usan maxRollback=6, determinismo pcsx_rearmed, SyncHold, zlib nivel 6 y analog determinista', () {
      final screen = File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();
      final nativeSvc = File('lib/services/arcade_native_retro_service.dart').readAsStringSync();
      final rb = File('android/app/src/main/cpp/inutix_rollback.cpp').readAsStringSync();
      final eng = File('android/app/src/main/cpp/inutix_retro_engine.cpp').readAsStringSync();

      expect(screen, contains('_isHeavy3dConsole'));
      expect(screen, contains("widget.game.consoleId == 'ps1'"));
      expect(screen, contains('? 6'));
      expect(nativeSvc, contains('if (!is3dAnalogConsole || _rollbackActive)'));

      expect(rb, contains('beginSyncHold'));
      expect(rb, contains('syncHoldActive_'));
      expect(rb, contains('heavyCore_'));
      expect(rb, contains('const int level = (srcLen >= 512u * 1024u) ? 6 : 1;'));
      expect(rb, contains('if (f > rollbackFrom)'));
      expect(rb, contains('if (!syncHoldActive_ && pkt.checksum != 0'));

      expect(eng, contains('pcsx_rearmed_gpu_thread_rendering'));
      expect(eng, contains('pcsx_rearmed_spu_thread'));
      expect(eng, contains('pcsx_rearmed_drc_thread'));
      expect(eng, contains('pcsx_rearmed_cd_readahead'));
      expect(eng, contains('pcsx_rearmed_memcard2'));
      expect(eng, contains('beginSyncHold(cf, 2200)'));
      expect(eng, contains('RETRO_MEMORY_SYSTEM_RAM'));

      // Guardias anti-desync definitivas ("yo vivo / tú muerto") en todas las consolas
      expect(rb, contains('lastRecordedLocalFrame_'));
      expect(rb, contains('windowStallTicks_'));
      expect(rb, contains('unrecoverableDivergence'));
      expect(rb, contains('recordChecksumLocked'));
      expect(rb, contains('lookupChecksumLocked'));
      expect(screen, contains('requestRollbackResync()'));

      // Arcade vertical (FBNeo 240x320, aspect < 1.0) nunca debe estirarse a 4:3/16:9
      final gl = File('android/app/src/main/cpp/inutix_gl_renderer.cpp').readAsStringSync();
      expect(gl, contains('presentSoftwareFrameAspect'));
      expect(gl, contains('presentHwFrameAspect'));
      expect(gl, contains('pillarbox'));
      expect(nativeSvc, contains('(width / height).clamp(0.5, 2.0)'));
      expect(screen, contains('frameAspect'));

      // Arcade vertical (FBNeo 240x320) debe rotarse 90° CW en el frontend para verse horizontal
      expect(gl, contains('rotate90Cw'));
      expect(gl, contains('dispW = rot ? texH : texW'));
      expect(eng, contains('fbneo-vertical-mode'));
      expect(eng, contains('setRotate90Cw'));
    });
  });
}
