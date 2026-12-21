import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/error_telemetry_service.dart';
import 'package:tubotv/services/live_tv_sync_service.dart';
import 'package:tubotv/services/provider_circuit_breaker.dart';
import 'package:tubotv/services/stream_validator.dart';

void main() {
  group('Pillar #5 — ProviderCircuitBreaker & Live TV Dead-Channel Resilience',
      () {
    setUp(() {
      ProviderCircuitBreaker.instance.resetForTest();
      ErrorTelemetryService.instance.configureForTest();
      DeadStreamRegistry.instance.resetForTest();
    });

    test('abre circuito tras 3 fallos, falla rápido en 0ms y auto-recupera tras cooldown',
        () async {
      final cb = ProviderCircuitBreaker.instance;
      final t0 = DateTime.now();
      var invocations = 0;

      for (var i = 0; i < 3; i++) {
        final res = await cb.guard<List<String>>(
          'poseidon',
          () async {
            invocations++;
            throw Exception('HTTP 503');
          },
          fallbackValue: const [],
          now: t0,
        );
        expect(res, isEmpty);
      }

      expect(invocations, 3);
      expect(cb.stateOf('poseidon', now: t0), CircuitState.open);
      expect(cb.allowRequest('poseidon', now: t0.add(const Duration(minutes: 2))),
          isFalse);

      // Durante cooldown: guard() NO invoca la acción remota (0 ms fast-fail)
      final fastFail = await cb.guard<List<String>>(
        'poseidon',
        () async {
          invocations++;
          return const ['should-not-run'];
        },
        fallbackValue: const ['fallback'],
        now: t0.add(const Duration(minutes: 2)),
      );
      expect(fastFail, const ['fallback']);
      expect(invocations, 3);

      // El diagnóstico de telemetría reporta automáticamente el proveedor degradado
      final report = ErrorTelemetryService.instance.buildDiagnosticReport();
      expect(report, contains('Proveedores degradados:'));
      expect(report, contains('poseidon=open'));

      // Al expirar el cooldown (6 min), pasa a halfOpen y se recupera al responder bien
      final tAfter = t0.add(const Duration(minutes: 6));
      expect(cb.stateOf('poseidon', now: tAfter), CircuitState.halfOpen);
      final recovered = await cb.guard<List<String>>(
        'poseidon',
        () async {
          invocations++;
          return const ['ok'];
        },
        fallbackValue: const [],
        now: tAfter,
      );
      expect(recovered, const ['ok']);
      expect(invocations, 4);
      expect(cb.stateOf('poseidon', now: tAfter), CircuitState.closed);
    });

    test('LiveTvSyncService.mergeChannels relega canales 100% caídos y los recupera al expirar TTL',
        () {
      final reg = DeadStreamRegistry.instance;
      final t0 = DateTime.now();

      const deadChannel = Channel(
        id: 'ch_dead',
        name: 'Canal Caído HD',
        logo: '',
        group: 'Deportes',
        country: 'MX',
        sources: [
          StreamSource(url: 'https://dead.example.com/live.m3u8', quality: 'HD'),
        ],
      );
      const healthyChannel = Channel(
        id: 'ch_ok',
        name: 'Canal Vivo HD',
        logo: '',
        group: 'Deportes',
        country: 'MX',
        sources: [
          StreamSource(url: 'https://live.example.com/ok.m3u8', quality: 'HD'),
        ],
      );

      reg.recordDead('https://dead.example.com/live.m3u8', now: t0);
      expect(reg.isChannelAllDead(deadChannel, now: t0), isTrue);
      expect(reg.isChannelAllDead(healthyChannel, now: t0), isFalse);

      final ranked = reg.rankHealthyChannelsFirst(
        [deadChannel, healthyChannel],
        now: t0,
      );
      expect(ranked.first.id, 'ch_ok');
      expect(ranked.last.id, 'ch_dead');

      final hidden = reg.rankHealthyChannelsFirst(
        [deadChannel, healthyChannel],
        hideFullyDead: true,
        now: t0,
      );
      expect(hidden.map((c) => c.id), ['ch_ok']);

      // Con mergeChannels también queda relegado automáticamente
      final merged = LiveTvSyncService.mergeChannels(
        [deadChannel, healthyChannel],
        const [],
        deadRegistry: reg,
      );
      expect(merged.first.id, 'ch_ok');

      // Después de 13 horas (TTL 12 h expirado), vuelve a estar elegible
      final tExpired = t0.add(const Duration(hours: 13));
      expect(reg.isChannelAllDead(deadChannel, now: tExpired), isFalse);
    });
  });
}
