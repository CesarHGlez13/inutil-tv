import 'package:flutter/foundation.dart';

import 'error_telemetry_service.dart';
import 'network_config_service.dart';
import 'remote_providers_config.dart';

enum CircuitState { closed, open, halfOpen }

@immutable
class ProviderHealthSnapshot {
  final String provider;
  final CircuitState state;
  final int consecutiveFailures;
  final int totalFailures;
  final int totalSuccesses;
  final Duration remainingCooldown;
  final String lastError;

  const ProviderHealthSnapshot({
    required this.provider,
    required this.state,
    required this.consecutiveFailures,
    required this.totalFailures,
    required this.totalSuccesses,
    required this.remainingCooldown,
    required this.lastError,
  });

  bool get isHealthy => state == CircuitState.closed;
}

class _ProviderCircuitEntry {
  int consecutiveFailures = 0;
  int totalFailures = 0;
  int totalSuccesses = 0;
  DateTime? openedAt;
  String lastError = '';
}

/// Circuit Breaker ligero por proveedor/scraper para Inutix TV.
///
/// Evita que un scraper caído o bloqueado (`poseidon`, `pelisflix`, `serieskao`,
/// `jkanime`, `tioanime`, `archive_org`) consuma 8–10 s de timeout en cada
/// navegación del usuario:
/// - Tras [failureThreshold] fallos consecutivos (defecto: 3), abre el circuito
///   durante [cooldown] (defecto: 5 min) y falla en 0 ms para pasar al respaldo.
/// - Al expirar el cooldown pasa a `halfOpen` y permite un intento real de
///   auto-recuperación; si responde bien, el circuito se cierra al instante.
class ProviderCircuitBreaker {
  ProviderCircuitBreaker._() {
    NetworkConfigService.instance.registerIpCacheInvalidator(
      'provider_circuit_breaker',
      resetAll,
    );
  }
  static final ProviderCircuitBreaker instance = ProviderCircuitBreaker._();

  static int get defaultFailureThreshold =>
      RemoteProvidersConfig.instance.circuitFailureThreshold;
  static Duration get defaultCooldown =>
      RemoteProvidersConfig.instance.circuitCooldownDuration;

  final Map<String, _ProviderCircuitEntry> _entries = {};

  /// Evalúa si el proveedor [provider] puede recibir tráfico en este instante.
  bool allowRequest(
    String provider, {
    DateTime? now,
    int? failureThreshold,
    Duration? cooldown,
  }) {
    final state = stateOf(
      provider,
      now: now,
      failureThreshold: failureThreshold,
      cooldown: cooldown,
    );
    return state != CircuitState.open;
  }

  CircuitState stateOf(
    String provider, {
    DateTime? now,
    int? failureThreshold,
    Duration? cooldown,
  }) {
    final thr = failureThreshold ?? defaultFailureThreshold;
    final cd = cooldown ?? defaultCooldown;
    final e = _entries[provider];
    if (e == null || e.consecutiveFailures < thr) {
      return CircuitState.closed;
    }
    final opened = e.openedAt;
    if (opened == null) return CircuitState.closed;
    final current = now ?? DateTime.now();
    if (current.difference(opened) >= cd) {
      return CircuitState.halfOpen;
    }
    return CircuitState.open;
  }

  void recordSuccess(String provider) {
    final e = _entries.putIfAbsent(provider, _ProviderCircuitEntry.new);
    e.consecutiveFailures = 0;
    e.totalSuccesses++;
    e.openedAt = null;
  }

  void recordFailure(
    String provider,
    Object error, {
    DateTime? now,
    int? failureThreshold,
    String context = '',
  }) {
    final thr = failureThreshold ?? defaultFailureThreshold;
    final e = _entries.putIfAbsent(provider, _ProviderCircuitEntry.new);
    e.consecutiveFailures++;
    e.totalFailures++;
    e.lastError = error.toString();
    if (e.consecutiveFailures >= thr) {
      e.openedAt = now ?? DateTime.now();
    }
    ErrorTelemetryService.instance.recordNonFatal(
      'provider_$provider',
      error,
      context: context,
    );
  }

  /// Ejecuta [action] protegido por circuit breaker. Si el proveedor está
  /// abierto (en cooldown), retorna [fallbackValue] en 0 ms sin bloquear red.
  Future<T> guard<T>(
    String provider,
    Future<T> Function() action, {
    required T fallbackValue,
    bool Function(T result)? treatAsSuccess,
    String context = '',
    DateTime? now,
    int? failureThreshold,
    Duration? cooldown,
  }) async {
    if (!allowRequest(
      provider,
      now: now,
      failureThreshold: failureThreshold,
      cooldown: cooldown,
    )) {
      return fallbackValue;
    }
    try {
      final result = await action();
      final ok = treatAsSuccess == null ? true : treatAsSuccess(result);
      if (ok) {
        recordSuccess(provider);
      }
      return result;
    } catch (e) {
      recordFailure(
        provider,
        e,
        now: now,
        failureThreshold: failureThreshold,
        context: context,
      );
      return fallbackValue;
    }
  }

  List<ProviderHealthSnapshot> snapshots({
    DateTime? now,
    int? failureThreshold,
    Duration? cooldown,
  }) {
    final current = now ?? DateTime.now();
    final cd = cooldown ?? defaultCooldown;
    return _entries.entries.map((entry) {
      final e = entry.value;
      final st = stateOf(
        entry.key,
        now: current,
        failureThreshold: failureThreshold,
        cooldown: cd,
      );
      var rem = Duration.zero;
      if (st == CircuitState.open && e.openedAt != null) {
        final elapsed = current.difference(e.openedAt!);
        rem = elapsed < cd ? cd - elapsed : Duration.zero;
      }
      return ProviderHealthSnapshot(
        provider: entry.key,
        state: st,
        consecutiveFailures: e.consecutiveFailures,
        totalFailures: e.totalFailures,
        totalSuccesses: e.totalSuccesses,
        remainingCooldown: rem,
        lastError: e.lastError,
      );
    }).toList(growable: false);
  }

  /// Resumen compacto de proveedores degradados para diagnósticos.
  String degradedSummary({DateTime? now}) {
    final tripped = snapshots(now: now)
        .where((s) => s.state != CircuitState.closed)
        .toList();
    if (tripped.isEmpty) return '';
    return tripped
        .map((s) =>
            '${s.provider}=${s.state.name}(${s.consecutiveFailures}err)')
        .join(', ');
  }

  /// Limpia todos los circuitos abiertos (p. ej. al cambiar de Wi-Fi ↔ 4G/5G)
  /// para evitar bloqueos fantasma de 5 minutos en la nueva interfaz de red.
  void resetAll() {
    _entries.clear();
  }

  @visibleForTesting
  void resetForTest() {
    _entries.clear();
  }
}
