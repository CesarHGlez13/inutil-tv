import 'dart:async';

import 'network_config_service.dart';

/// Serializa y aplica debounce adaptativo a escrituras hacia la nube
/// (progreso, estado de sesión, presencia, respaldo):
///
/// - **Debounce adaptativo:** `2500 ms` en datos móviles, `1200 ms` en Wi-Fi /
///   Ethernet (o duración custom si se inyecta en pruebas).
/// - **Lock de 1 escritura en vuelo:** si llegan nuevos cambios mientras hay un
///   PATCH/POST activo, se colapsan en un único estado pendiente (`_pending`) y
///   solo se envía el último estado una vez que termina el envío actual.
/// - Evita por completo las ráfagas de PATCH al hacer zapping rápido de canales
///   o cambios de episodio.
class CoalescedCloudWriter<T> {
  CoalescedCloudWriter({
    required Future<void> Function(T payload) writer,
    Duration Function()? debounceProvider,
  })  : _writer = writer,
        _debounceProvider = debounceProvider;

  final Future<void> Function(T payload) _writer;
  final Duration Function()? _debounceProvider;

  Timer? _debounceTimer;
  bool _inFlight = false;
  bool _hasPending = false;
  T? _pendingPayload;

  int _writesExecuted = 0;
  int _coalescedDrops = 0;

  bool get isInFlight => _inFlight;
  bool get hasPending => _hasPending || _debounceTimer != null;
  int get writesExecuted => _writesExecuted;
  int get coalescedDrops => _coalescedDrops;

  Duration get _debounceDelay =>
      _debounceProvider?.call() ??
      NetworkConfigService.instance.cloudWriteDebounce;

  /// Agenda una escritura debounced. Si ya había una pendiente o timer activo,
  /// se colapsa conservando únicamente [payload].
  void schedule(T payload) {
    if (_debounceTimer != null || _hasPending) {
      _coalescedDrops++;
    }
    _pendingPayload = payload;
    _hasPending = true;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounceDelay, () {
      _debounceTimer = null;
      unawaited(_drain());
    });
  }

  /// Fuerza la ejecución inmediata (respetando el lock de 1 escritura en vuelo;
  /// si ya hay una en curso, deja [payload] como siguiente único estado).
  Future<void> flushNow([T? payload]) async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    if (payload != null) {
      if (_hasPending) _coalescedDrops++;
      _pendingPayload = payload;
      _hasPending = true;
    }
    await _drain();
  }

  Future<void> _drain() async {
    if (_inFlight || !_hasPending) return;
    _inFlight = true;
    try {
      while (_hasPending) {
        final next = _pendingPayload as T;
        _pendingPayload = null;
        _hasPending = false;
        _writesExecuted++;
        try {
          await _writer(next);
        } catch (_) {
          // El llamante maneja sus propios logs/reintentos sin romper el drenado.
        }
      }
    } finally {
      _inFlight = false;
    }
  }

  void cancel() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingPayload = null;
    _hasPending = false;
  }
}
