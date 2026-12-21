import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/services/error_telemetry_service.dart';

void main() {
  group('Pillar #2 — ErrorTelemetryService Observabilidad y Deduplicación', () {
    setUp(() {
      ErrorTelemetryService.instance.configureForTest();
    });

    test('recordNonFatal agrupa errores repetidos en ventana de 10s sin saturar el búfer',
        () {
      final svc = ErrorTelemetryService.instance;
      for (var i = 0; i < 8; i++) {
        svc.recordNonFatal(
          'vod_catalog',
          Exception('SocketException: Failed host lookup'),
          context: 'poseidon.fetchMovies(p=1)',
        );
      }

      expect(svc.recentEvents.length, 1);
      expect(svc.recentEvents.first.count, 8);
      expect(svc.categoryCounts['vod_catalog'], 8);
      expect(svc.totalRecordedErrors, 8);
      expect(svc.remoteReportsSent, 0);
    });

    test('sanitiza secretos y genera resumen por subsistema en buildDiagnosticReport',
        () {
      final svc = ErrorTelemetryService.instance;
      svc.recordNonFatal(
        'hls_proxy',
        Exception('HTTP 403 Bearer eyJhbGciOiJIUzI1NiJ9.secret token=abc123'),
        context: 'fetchRawPlaylist',
      );
      svc.recordNonFatal(
        'scraper_jkanime',
        Exception('Timeout after 7s'),
        context: 'fetchAnimePage(naruto)',
      );

      final report = svc.buildDiagnosticReport(userNote: 'Falló episodio 12');
      expect(report, contains('Resumen por subsistema:'));
      expect(report, contains('hls_proxy=1'));
      expect(report, contains('scraper_jkanime=1'));
      expect(report, contains('Bearer [REDACTED]'));
      expect(report, contains('token=[REDACTED]'));
      expect(report, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(report, isNot(contains('abc123')));
    });
  });
}
