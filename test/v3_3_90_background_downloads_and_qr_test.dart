import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/arcade_multiplayer_service.dart';
import 'package:tubotv/services/background_download_service.dart';

class _RecordingBgBridge implements BackgroundDownloadBridge {
  int permissionRequests = 0;
  int stopCalls = 0;
  final List<({String title, String subtitle, int progress, bool indeterminate})>
      progressUpdates = [];
  final List<({String title, String subtitle})> completedNotices = [];

  @override
  Future<void> requestNotificationPermission() async {
    permissionRequests++;
  }

  @override
  Future<void> updateProgress({
    required String title,
    required String subtitle,
    required int progress,
    required bool indeterminate,
  }) async {
    progressUpdates.add((
      title: title,
      subtitle: subtitle,
      progress: progress,
      indeterminate: indeterminate,
    ));
  }

  @override
  Future<void> notifyCompleted({
    required String title,
    required String subtitle,
  }) async {
    completedNotices.add((title: title, subtitle: subtitle));
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }
}

void main() {
  group('v3.3.90 — Descargas en Segundo Plano + Escáner QR Arcade', () {
    late _RecordingBgBridge bridge;

    setUp(() {
      bridge = _RecordingBgBridge();
      BackgroundDownloadService.instance.setBridgeForTest(bridge);
    });

    tearDown(() {
      BackgroundDownloadService.instance.resetBridgeForTest();
    });

    test(
      'BackgroundDownloadService coordina VOD + Arcade simultáneos y detiene el servicio al vaciar la cola',
      () {
        final bg = BackgroundDownloadService.instance;
        expect(bg.isForegroundActive, isFalse);

        // 1. Arranca episodio de anime
        bg.reportProgress(
          taskId: 'vod:jjk_s3_e12',
          title: 'Jujutsu Kaisen T3·E12',
          subtitle: '30% · 45.0 MB / 150.0 MB',
          progress: 0.30,
        );
        expect(bg.isForegroundActive, isTrue);
        expect(bg.activeTaskCount, 1);
        expect(bridge.permissionRequests, 1);
        expect(bridge.progressUpdates.last.title,
            'Descargando Jujutsu Kaisen T3·E12');
        expect(bridge.progressUpdates.last.progress, 30);

        // 2. En paralelo arranca ROM de PS1
        bg.reportProgress(
          taskId: 'arcade:ps1_ctr',
          title: 'Crash Team Racing (PS1)',
          subtitle: '50% · 150.0 MB / 300.0 MB',
          progress: 0.50,
        );
        expect(bg.activeTaskCount, 2);
        expect(bridge.permissionRequests, 1,
            reason: 'Solo pide permiso de notificaciones una vez');
        expect(bridge.progressUpdates.last.title, contains('(+1)'));
        expect(bridge.progressUpdates.last.progress, 40); // promedio (30+50)/2

        // 3. Termina el episodio -> notifica completado, PERO NO detiene el servicio porque sigue PS1
        bg.reportCompleted(
          taskId: 'vod:jjk_s3_e12',
          title: 'Jujutsu Kaisen T3·E12',
          subtitle: 'Lista en Descargas para ver sin conexión',
        );
        expect(bg.isForegroundActive, isTrue);
        expect(bg.activeTaskCount, 1);
        expect(bridge.stopCalls, 0);
        expect(bridge.completedNotices.length, 1);
        expect(
          bridge.completedNotices.first.title,
          'Descarga lista · Jujutsu Kaisen T3·E12',
        );

        // 4. Termina ROM de PS1 -> notifica completado y detiene el ForegroundService inmediatamente
        bg.reportCompleted(
          taskId: 'arcade:ps1_ctr',
          title: 'Crash Team Racing (PS1)',
          subtitle: 'ROM lista offline (300.0 MB)',
        );
        expect(bg.isForegroundActive, isFalse);
        expect(bg.activeTaskCount, 0);
        expect(bridge.stopCalls, 1);
        expect(bridge.completedNotices.length, 2);
      },
    );

    test(
      'BackgroundDownloadService libera WakeLock/servicio limpio al cancelar o fallar',
      () {
        final bg = BackgroundDownloadService.instance;
        bg.reportProgress(
          taskId: 'vod:movie_1',
          title: 'Película Demo',
          progress: 0.15,
        );
        expect(bg.isForegroundActive, isTrue);
        bg.finishTask('vod:movie_1');
        expect(bg.isForegroundActive, isFalse);
        expect(bridge.stopCalls, 1);
        // Llamada idempotente extra no spamea stop()
        bg.finishTask('vod:movie_1');
        expect(bridge.stopCalls, 1);
      },
    );

    test(
      'Escáner QR Arcade parsea salas En Línea y Local Wi-Fi y rechaza QRs ajenos',
      () {
        final online = ArcadeLanRoom.tryParseQrPayload(
          'inutix-arcade-online://k7m4p2',
        );
        expect(online, isNotNull);
        expect(online!.host, 'online');
        expect(online.code, 'K7M4P2');

        final lan = ArcadeLanRoom.tryParseQrPayload(
          'inutix-arcade://192.168.100.30:41235?code=4821&console=n64&game=Mario+Kart+64',
        );
        expect(lan, isNotNull);
        expect(lan!.host, '192.168.100.30');
        expect(lan.port, 41235);
        expect(lan.code, '4821');
        expect(lan.consoleId, 'n64');

        expect(ArcadeLanRoom.tryParseQrPayload('https://google.com'), isNull);
        expect(
          ArcadeLanRoom.tryParseQrPayload('inutix-tv-pair://33JLYR6D'),
          isNull,
        );
      },
    );
  });
}
