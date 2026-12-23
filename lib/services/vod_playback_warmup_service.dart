import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'audio_language_priority.dart';
import 'hls_stream_proxy.dart';
import 'network_config_service.dart';
import 'offline_vault_service.dart';
import 'stream_validator.dart';
import 'vod_catalog_service.dart';

/// Paquete ya resuelto y pre-bufferizado en `127.0.0.1` listo para arrancar en <300ms.
class WarmedPlaybackBundle {
  final String key;
  final String sessionId;
  final String localProxyUrl;
  final List<StreamSource> sources;
  final int segmentsCached;
  final int bytesCached;
  final DateTime createdAt;

  const WarmedPlaybackBundle({
    required this.key,
    required this.sessionId,
    required this.localProxyUrl,
    required this.sources,
    required this.segmentsCached,
    required this.bytesCached,
    required this.createdAt,
  });

  bool get isFresh =>
      DateTime.now().difference(createdAt) < const Duration(minutes: 4);
}

/// Precargador especulativo de inicio instantáneo (estilo Netflix / Apple TV).
///
/// Cuando el usuario abre la ficha de una película o serie (`VodDetailModal`),
/// mientras lee el título, sinopsis o selecciona "Reproducir" (2–5 s):
/// 1. Resuelve silenciosamente las fuentes verificadas ordenadas por velocidad real.
/// 2. Registra el mejor servidor en [HlsStreamProxy] (`127.0.0.1`).
/// 3. Pre-descarga los primeros 3 segmentos HLS (~3–5 MB) o primeros 3 MB de MP4.
///
/// Al pulsar "Reproducir":
/// - Si ya terminó: el video arranca en <300 ms desde RAM local.
/// - Si todavía está en curso: `PlayerScreen` se engancha al mismo `Future` en
///   vuelo en lugar de repetir el raspado desde cero.
class VodPlaybackWarmupService {
  VodPlaybackWarmupService._() {
    NetworkConfigService.instance.registerIpCacheInvalidator(
      'vod_playback_warmup',
      cancel,
    );
  }
  static final VodPlaybackWarmupService instance = VodPlaybackWarmupService._();

  /// Activo por defecto en producción; desactivado automáticamente en `flutter test`
  /// salvo que un test lo habilite explícitamente (`enabled = true`).
  bool? _enabledOverride;
  bool get enabled =>
      _enabledOverride ?? !Platform.environment.containsKey('FLUTTER_TEST');
  set enabled(bool value) => _enabledOverride = value;

  int _generation = 0;
  String _activeKey = '';
  Future<WarmedPlaybackBundle?>? _inFlight;
  WarmedPlaybackBundle? _ready;

  static String keyFor(String itemId, VodEpisode? ep) {
    if (ep == null) return 'm_$itemId';
    return 'e_${itemId}_s${ep.seasonNumber}_e${ep.episodeNumber}';
  }

  /// Inicia el precalentamiento en segundo plano para [item] (y opcionalmente [episode]).
  /// Es idempotente si ya está calentando o listo exactamente el mismo título.
  ///
  /// En datos móviles (`isCellular`) resuelve y valida las URLs de servidores
  /// (consumo mínimo de metadatos) para que al pulsar "Reproducir" la lista
  /// válida ya esté lista en 0 ms, pero omite la pre-descarga especulativa de
  /// 3–5 MB de video para no gastar el plan de datos.
  void warmUp({
    required VodItem item,
    VodEpisode? episode,
  }) {
    if (!enabled) return;
    final key = keyFor(item.id, episode);

    if (_ready != null && _ready!.key == key && _ready!.isFresh) return;
    if (_inFlight != null && _activeKey == key) return;

    // Si ya existe en bóveda offline, ya abre en 0 ms desde disco cifrado
    if (episode == null) {
      if (OfflineVaultService.instance.findCompletedMovie(item.id) != null) {
        return;
      }
    } else {
      if (OfflineVaultService.instance.findCompletedEpisode(
            item.id,
            episode.seasonNumber,
            episode.episodeNumber,
          ) !=
          null) {
        return;
      }
    }

    cancel();
    final gen = ++_generation;
    _activeKey = key;
    bool cancelled() => gen != _generation;

    _inFlight = _runWarmup(
      key: key,
      item: item,
      episode: episode,
      cancelled: cancelled,
    ).whenComplete(() {
      if (gen == _generation) {
        _inFlight = null;
      }
    });
  }

  Future<WarmedPlaybackBundle?> _runWarmup({
    required String key,
    required VodItem item,
    required VodEpisode? episode,
    required bool Function() cancelled,
  }) async {
    try {
      final desired = AudioLanguagePriority.resolveDesiredAudioLang();
      final rawSources = (episode != null && episode.sources.isNotEmpty)
          ? episode.sources
          : (episode == null && item.sources.isNotEmpty)
              ? item.sources
              : await VodCatalogService().resolveAllPlaybackSources(
                  item,
                  episode,
                  null,
                  desired,
                );
      if (cancelled() || rawSources.isEmpty) return null;

      final prioritized = AudioLanguagePriority.prioritizeSources(
        rawSources,
        desiredLang: desired,
      );
      // Adelantarse al usuario: mientras lee la ficha medimos los servidores,
      // descartamos los inválidos y dejamos listo el MÁS RÁPIDO del idioma preferido.
      final isCellular = NetworkConfigService.instance.isCellular;
      final sources = await ServerRace.reorderTopGroup<StreamSource>(
        prioritized,
        urlOf: (s) => s.url,
        headersOf: (s) =>
            Map<String, String>.of(s.headers)..remove('X-Inutix-Audio-Url'),
        rankOf: (s) =>
            AudioLanguagePriority.rankForLabel(s.quality, desiredLang: desired),
        serverOf: (s) => s.server,
        timeout: isCellular
            ? const Duration(milliseconds: 4500)
            : const Duration(milliseconds: 2800),
        dropInvalidIfValidExists: true,
      );
      if (cancelled() || sources.isEmpty) return null;

      // En datos móviles NO pre-descargamos 3–5 MB especulativos de video,
      // pero SÍ publicamos la lista de servidores ya resuelta, validada y
      // ordenada para que al pulsar "Reproducir" arranque al instante.
      if (isCellular) {
        final bundle = WarmedPlaybackBundle(
          key: key,
          sessionId: '',
          localProxyUrl: '',
          sources: sources,
          segmentsCached: 0,
          bytesCached: 0,
          createdAt: DateTime.now(),
        );
        _ready = bundle;
        return bundle;
      }
      final primary = sources.first;
      final lowerUrl = primary.url.toLowerCase();
      // YouTube HLS/DASH (googlevideo.com) ya queda cacheado 45 min en
      // YoutubeDirectResolver y libmpv lo reproduce directo con soporte nativo
      // #EXT-X-MEDIA multi-audio; no registrar como sesión MP4 en proxy local.
      if (lowerUrl.contains('.googlevideo.com/')) {
        return null;
      }
      final isHls = StreamValidator.needsLocalHlsProxy(primary.url) ||
          lowerUrl.contains('.m3u8') ||
          lowerUrl.contains('master.txt');
      String? registeredSessionId;
      try {
        final fallbackMirrors = <HlsMirrorSource>[];
        if (isHls && sources.length > 1) {
          final primaryLang =
              AudioLanguagePriority.normalizeLanguage(primary.quality);
          for (var i = 1; i < sources.length; i++) {
            final other = sources[i];
            if (!StreamValidator.needsLocalHlsProxy(other.url)) continue;
            final otherLang =
                AudioLanguagePriority.normalizeLanguage(other.quality);
            if (primaryLang.isNotEmpty &&
                otherLang.isNotEmpty &&
                otherLang != primaryLang) {
              continue;
            }
            fallbackMirrors.add(
              HlsMirrorSource(url: other.url, headers: other.headers),
            );
          }
        }
        final cleanHeaders = Map<String, String>.of(primary.headers)
          ..remove('X-Inutix-Audio-Url');
        final reg = isHls
            ? await HlsStreamProxy.instance.registerHlsSession(
                upstreamUrl: primary.url,
                headers: cleanHeaders,
                tag: 'warm_$key',
                fallbackMirrors: fallbackMirrors,
              )
            : await HlsStreamProxy.instance.registerMp4Session(
                upstreamUrl: primary.url,
                headers: cleanHeaders,
                tag: 'warm_$key',
              );
        registeredSessionId = reg.sessionId;

        if (cancelled()) {
          HlsStreamProxy.instance.releaseSession(reg.sessionId);
          return null;
        }

        // Validamos el upstream bajando los primeros segmentos/bytes ANTES de
        // publicar el bundle: si el servidor primario devuelve 403/timeout, no
        // exponemos una sesión muerta al reproductor.
        final stats = isHls
            ? await HlsStreamProxy.instance.preloadHlsSession(
                reg.sessionId,
                maxSegments: 3,
                maxBytes: 5 * 1024 * 1024,
                isCancelled: cancelled,
              )
            : await HlsStreamProxy.instance.preloadMp4Session(
                reg.sessionId,
                maxBytes: 3 * 1024 * 1024,
                isCancelled: cancelled,
              );

        if (cancelled()) {
          HlsStreamProxy.instance.releaseSession(reg.sessionId);
          return null;
        }

        if (stats.segmentsCached <= 0 && stats.bytesCached <= 0) {
          HlsStreamProxy.instance.releaseSession(reg.sessionId);
          return null;
        }

        final bundle = WarmedPlaybackBundle(
          key: key,
          sessionId: reg.sessionId,
          localProxyUrl: reg.localUrl,
          sources: sources,
          segmentsCached: stats.segmentsCached,
          bytesCached: stats.bytesCached,
          createdAt: DateTime.now(),
        );
        _ready = bundle;
        return bundle;
      } catch (e) {
        if (registeredSessionId != null &&
            _ready?.sessionId != registeredSessionId) {
          HlsStreamProxy.instance.releaseSession(registeredSessionId);
        }
        rethrow;
      }
    } catch (e) {
      debugPrint('[VodWarmup] err: $e');
      return null;
    }
  }

  /// Consume el paquete precalentado si coincide con [itemId] + [episode].
  /// Si aún está resolviendo, espera brevemente (hasta [waitIfInFlight]) para
  /// reutilizar el trabajo en curso y evitar duplicar raspado.
  Future<WarmedPlaybackBundle?> consumeOrAttach(
    String itemId, {
    VodEpisode? episode,
    Duration waitIfInFlight = const Duration(milliseconds: 900),
  }) async {
    final key = keyFor(itemId, episode);

    // 1. Ya listo (total o con proxy ya abierto y segmentos descargándose en RAM)
    final ready = _ready;
    if (ready != null && ready.key == key && ready.isFresh) {
      _ready = null;
      _activeKey = '';
      // Incrementamos generación sin liberar la sesión: el reproductor pasa a ser dueño
      _generation++;
      return ready;
    }
    // Si había una sesión precalentada para OTRO título (o vencida), liberarla ya
    // para no dejar sesiones huérfanas en 127.0.0.1 al navegar rápido entre fichas.
    if (ready != null && ready.key != key) {
      cancel();
    }

    // 2. Todavía resolviendo fuentes para este mismo título -> engancharse
    final running = _inFlight;
    if (running != null && _activeKey == key) {
      try {
        await running.timeout(waitIfInFlight);
      } catch (_) {}
      final nowReady = _ready;
      if (nowReady != null && nowReady.key == key && nowReady.isFresh) {
        _ready = null;
        _activeKey = '';
        _generation++;
        return nowReady;
      }
    } else if (_activeKey.isNotEmpty && _activeKey != key) {
      cancel();
    }

    return null;
  }

  /// Cancela cualquier precalentamiento pendiente y libera su RAM.
  void cancel() {
    _generation++;
    _activeKey = '';
    final old = _ready;
    _ready = null;
    if (old != null && old.sessionId.isNotEmpty) {
      HlsStreamProxy.instance.releaseSession(old.sessionId);
    }
  }
}
