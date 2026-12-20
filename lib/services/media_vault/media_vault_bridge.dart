import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../network_config_service.dart';
import '../playback_quality_and_timing.dart';
import '../trailer_service.dart';
import 'inutix_media_vault_client.dart';

/// Puente colaborativo entre Inutix TV y el Inutix Media Vault
/// (`https://api.inutix.com`, failover `https://backup.inutix.com`).
///
/// Contrato activo en producción (ver `inutix_media_vault/HANDOFF_CONTRACT.md`):
/// 1. **Consumo**: `GET /v1/media/resolve` y `POST /v1/media/resolve-batch`.
///    La portada HD principal es `cover1200 ?? cover1024 ?? cover512`
///    (`MediaVaultVisualEntry.bestCoverUrl`). Los blobs `/v1/media/blob/*`
///    se descargan con GET/Range conservando sus query params firmados
///    (`?exp=...&sig=...`) y SIN header `Authorization` para que Cloudflare
///    sirva `CF-Cache-Status: HIT`.
/// 2. **Contribución**: `POST /v1/media/contribute` solo en background
///    (fire-and-forget) cuando el Vault confirmó miss para `canvas`,
///    `animated` o `cover1200` y el cliente de TV resolvió exitosamente una
///    fuente oficial (TMDB / tráiler YouTube). Deduplicación por sesión,
///    reglas anti-SSRF y silencio ante `400`/`429` viven dentro de
///    [InutixMediaVaultClient].
class InutixMediaVaultBridge extends ChangeNotifier {
  InutixMediaVaultBridge._();
  static final InutixMediaVaultBridge instance = InutixMediaVaultBridge._();

  /// Cliente activo (reemplazable en pruebas vía [useClientForTest]).
  InutixMediaVaultClient client = InutixMediaVaultClient();

  @visibleForTesting
  void useClientForTest(InutixMediaVaultClient c) => client = c;

  final Map<String, Uri> _primaryCovers = {};
  final Set<String> _resolveAttempted = {};

  /// Portada HD principal resuelta por el Vault para [itemId] (null si aún no).
  Uri? primaryCoverFor(String itemId) => _primaryCovers[itemId];

  /// Resuelve la portada HD principal (`cover1200 ?? cover1024 ?? cover512`)
  /// de un título en el Vault. Devuelve null en miss legítimo o circuit open.
  Future<Uri?> resolvePrimaryCover(VodItem item) async {
    final title = item.title.trim();
    if (title.isEmpty) return null;
    final entry = await client.resolveVisual(
      title: title,
      artist: _vaultArtistFor(item),
    );
    final cover = entry?.bestCoverUrl;
    if (cover != null && _primaryCovers[item.id] != cover) {
      _primaryCovers[item.id] = cover;
      notifyListeners();
    }
    return cover;
  }

  /// Disparador fire-and-forget llamado cuando el cliente de TV resolvió
  /// exitosamente una fuente oficial (enriquecimiento TMDB). Si el Vault
  /// confirma miss para `canvas`/`animated`/`cover1200`, contribuye la fuente
  /// oficial en background (~300 bytes, deduplicado dentro del cliente).
  final CellularDeferredTask _contributeDeferred = CellularDeferredTask();

  void onOfficialTmdbResolve(VodItem item) {
    final title = item.title.trim();
    if (title.isEmpty) return;
    // En datos móviles diferimos la resolución/contribución secundaria 1350 ms
    // (cancelable si el usuario cambia rápido de título) dando prioridad total al stream.
    _contributeDeferred.schedule(() => _resolveAndMaybeContribute(item, title));
  }

  Future<void> _resolveAndMaybeContribute(VodItem item, String title) async {
    if (_resolveAttempted.contains(item.id)) return;
    _resolveAttempted.add(item.id);
    final artist = _vaultArtistFor(item);
    try {
      final entry = await client.resolveVisual(
        title: title,
        artist: artist,
      );
      final cover = entry?.bestCoverUrl;
      if (cover != null && _primaryCovers[item.id] != cover) {
        _primaryCovers[item.id] = cover;
        notifyListeners();
      }
      // Solo contribuimos si el Vault confirmó un miss legítimo (no circuit
      // abierto ni error de red: `entry == null` sin caché conocida).
      if (entry != null && entry.found) return;

      // Fuente oficial 1: tráiler YouTube de TMDB -> kind=canvas.
      final youtubeId = await _resolveYoutubeVideoId(item);
      if (youtubeId != null) {
        await client.contributeVisual(
          title: title,
          artist: artist,
          kind: MediaVaultContributeKind.canvas,
          youtubeVideoId: youtubeId,
        );
      }

      // Fuente oficial 2: póster TMDB -> kind=cover (el cliente aplica la
      // allowlist anti-SSRF; URLs fuera de allowlist se ignoran en silencio).
      final poster = item.poster.trim();
      if (poster.isNotEmpty) {
        await client.contributeVisual(
          title: title,
          artist: artist,
          kind: MediaVaultContributeKind.cover,
          coverUrl: poster,
        );
      }
    } catch (_) {
      // Fire-and-forget: nunca bloquea UI/audio ni muestra errores.
    }
  }

  /// El Vault exige `artista_primario` no vacío para la identidad canónica
  /// (`<titulo_norm>|<artista_primario>`). El VOD de TV no tiene artista, así
  /// que se usa el propio título como artista primario estable y único por
  /// contenido (convención documentada en `HANDOFF_CONTRACT.md`).
  String _vaultArtistFor(VodItem item) => item.title.trim();

  Future<String?> _resolveYoutubeVideoId(VodItem item) async {
    try {
      final url = await TrailerService.instance.resolveTrailerUrl(item);
      if (url == null) return null;
      final uri = Uri.tryParse(url);
      final v = uri?.queryParameters['v']?.trim() ?? '';
      return RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(v) ? v : null;
    } catch (_) {
      return null;
    }
  }

  HttpClient? _blobHttpClient;

  HttpClient get _blobClient {
    final existing = _blobHttpClient;
    if (existing != null) return existing;
    NetworkConfigService.instance.registerHttpClientResetter(
      'media_vault_bridge',
      resetHttpClient,
    );
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5)
      ..idleTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 2;
    _blobHttpClient = c;
    return c;
  }

  /// Cierra conexiones keep-alive de descarga de blobs (handoff Wi-Fi ↔ Datos).
  void resetHttpClient() {
    final stale = _blobHttpClient;
    _blobHttpClient = null;
    try {
      stale?.close(force: true);
    } catch (_) {}
  }

  /// Descarga un blob firmado del Vault (`/v1/media/blob/*?exp=...&sig=...`)
  /// con GET/Range conservando los query params y SIN header `Authorization`,
  /// aprovechando `CF-Cache-Status: HIT` en Cloudflare.
  Future<Uint8List?> fetchVaultBlob(
    Uri blobUrl, {
    int? rangeStart,
    int? rangeEnd,
  }) async {
    try {
      final req =
          await _blobClient.getUrl(blobUrl).timeout(const Duration(seconds: 5));
      if (rangeStart != null || rangeEnd != null) {
        req.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=${rangeStart ?? 0}-${rangeEnd ?? -1}',
        );
      }
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != HttpStatus.ok &&
          res.statusCode != HttpStatus.partialContent) {
        await res.drain<void>();
        return null;
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  void resetForTest() {
    _contributeDeferred.cancel();
    _primaryCovers.clear();
    _resolveAttempted.clear();
  }
}
