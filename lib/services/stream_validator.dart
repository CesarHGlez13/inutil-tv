import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'network_config_service.dart';
import 'remote_providers_config.dart';
import 'shared_http_pool.dart';

/// Resultado granular de la validación de un enlace de video:
/// - [valid]: bytes multimedia reales verificados (MPEG-TS, MP4, MKV, AES-128).
/// - [invalid]: el servidor respondió con error HTTP (403/404/5xx) o HTML/DMCA.
/// - [timeout]: la red no alcanzó a responder dentro del límite (útil en redes
///   lentas para conservar el candidato como respaldo si ningún otro ganó rápido).
enum StreamValidationStatus { valid, invalid, timeout }

/// Resultado detallado de sonda con telemetría real de velocidad y latencia.
class StreamProbeResult {
  final StreamValidationStatus status;
  final int latencyMs;
  final double bytesPerSec;
  final int bytesRead;

  const StreamProbeResult({
    required this.status,
    this.latencyMs = 0,
    this.bytesPerSec = 0,
    this.bytesRead = 0,
  });

  bool get isValid => status == StreamValidationStatus.valid;
}

class _HostStats {
  double ewmaBytesPerSec = 0;
  int stallCount = 0;
  DateTime? penalizedUntil;
  DateTime lastUpdated = DateTime.now();
}

/// Monitor en memoria de salud y velocidad real por CDN/servidor de video.
///
/// Aprende en tiempo real qué hosts responden lento o se traban durante la
/// reproducción (p. ej. nodos saturados con throttling `sp=500`) y los degrada
/// automáticamente al final de la cola para que las películas y episodios
/// elijan primero los servidores rápidos y fluidos.
class StreamHostHealth {
  StreamHostHealth._() {
    NetworkConfigService.instance.registerIpCacheInvalidator(
      'stream_host_health',
      clearPenalties,
    );
  }
  static final StreamHostHealth instance = StreamHostHealth._();

  static const Duration _penaltyDuration = Duration(minutes: 12);
  static const double _slowThresholdBytesPerSec = 180 * 1024; // 180 KB/s

  final Map<String, _HostStats> _byHost = {};
  final Map<String, _HostStats> _byServer = {};

  static String _hostKey(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return '';
    // Agrupar subdominios aleatorios del mismo CDN (ej. h85xxx.acek-cdn.com -> acek-cdn.com)
    final parts = host.split('.');
    if (parts.length >= 3) {
      return '${parts[parts.length - 2]}.${parts.last}';
    }
    return host;
  }

  void recordThroughput(
    String url, {
    required int bytes,
    required int elapsedMs,
    String? server,
  }) {
    if (bytes < 4096 || elapsedMs <= 0) return;
    final sample = (bytes * 1000.0) / elapsedMs;
    final now = DateTime.now();

    void update(Map<String, _HostStats> map, String key) {
      if (key.isEmpty) return;
      final st = map.putIfAbsent(key, _HostStats.new);
      st.ewmaBytesPerSec = st.ewmaBytesPerSec <= 0
          ? sample
          : (st.ewmaBytesPerSec * 0.6 + sample * 0.4);
      st.lastUpdated = now;
      if (sample >= _slowThresholdBytesPerSec * 1.5 && st.stallCount > 0) {
        st.stallCount = (st.stallCount - 1).clamp(0, 10);
        if (st.stallCount == 0) st.penalizedUntil = null;
      } else if (bytes >= 32 * 1024 && sample < _slowThresholdBytesPerSec) {
        // Transferencia sostenida por debajo de 180 KB/s: marcar como lento
        st.stallCount = (st.stallCount + 1).clamp(0, 10);
        st.penalizedUntil = now.add(_penaltyDuration);
      }
    }

    update(_byHost, _hostKey(url));
    if (server != null && server.isNotEmpty) {
      update(_byServer, server.toLowerCase());
    }
  }

  void recordStallOrTimeout(String url, {String? server}) {
    final now = DateTime.now();
    void penalize(Map<String, _HostStats> map, String key) {
      if (key.isEmpty) return;
      final st = map.putIfAbsent(key, _HostStats.new);
      st.stallCount = (st.stallCount + 1).clamp(0, 10);
      st.penalizedUntil = now.add(_penaltyDuration);
      st.lastUpdated = now;
    }

    penalize(_byHost, _hostKey(url));
    if (server != null && server.isNotEmpty) {
      penalize(_byServer, server.toLowerCase());
    }
  }

  bool isHostPenalized(String url, {String? server}) {
    final now = DateTime.now();
    final h = _byHost[_hostKey(url)];
    if (h?.penalizedUntil != null && now.isBefore(h!.penalizedUntil!)) {
      return true;
    }
    if (server != null && server.isNotEmpty) {
      final s = _byServer[server.toLowerCase()];
      if (s?.penalizedUntil != null && now.isBefore(s!.penalizedUntil!)) {
        return true;
      }
    }
    return false;
  }

  /// Penalización numérica para ordenar hosts candidatos antes de raspar
  /// (0 = sano/rápido, positivo = degradado por cortes recientes).
  int hostOrderPenalty(String server) {
    final now = DateTime.now();
    final st = _byServer[server.toLowerCase()];
    if (st == null) return 0;
    if (st.penalizedUntil != null && now.isBefore(st.penalizedUntil!)) {
      return 100 + st.stallCount * 10;
    }
    if (st.ewmaBytesPerSec > 0 &&
        st.ewmaBytesPerSec < _slowThresholdBytesPerSec) {
      return 50;
    }
    return 0;
  }

  /// Puntaje compuesto de calidad de red (mayor = mejor/más rápido).
  double scoreFor({
    required String url,
    String? server,
    double probeBytesPerSec = 0,
    int latencyMs = 0,
  }) {
    var score = 0.0;
    final penalized = isHostPenalized(url, server: server);
    if (penalized) score -= 5000.0;

    final hStats = _byHost[_hostKey(url)];
    final sStats = (server != null && server.isNotEmpty)
        ? _byServer[server.toLowerCase()]
        : null;

    final knownSpeed = hStats != null && hStats.ewmaBytesPerSec > 0
        ? hStats.ewmaBytesPerSec
        : (sStats != null && sStats.ewmaBytesPerSec > 0
            ? sStats.ewmaBytesPerSec
            : probeBytesPerSec);

    if (knownSpeed > 0) {
      // Escala en KB/s (ej. 1400 KB/s -> +1400, 100 KB/s -> +100)
      score += (knownSpeed / 1024.0).clamp(0.0, 4000.0);
      if (knownSpeed < _slowThresholdBytesPerSec) {
        score -= 1200.0;
      }
    }

    if (latencyMs > 0) {
      score -= (latencyMs / 10.0).clamp(0.0, 800.0);
    }

    // Heurística y lista remota (`embeds.blockedHosts` / `penalizedHosts` /
    // `penalizedUrlTokens`) desde `GET /v1/tv/resolver-config`.
    final cfg = RemoteProvidersConfig.instance;
    if (cfg.isEmbedHostBlocked(url) ||
        (server != null && server.isNotEmpty && cfg.isEmbedHostBlocked(server))) {
      score -= 9000.0;
    }
    if (cfg.isEmbedHostPenalized(url) ||
        (server != null &&
            server.isNotEmpty &&
            cfg.isEmbedHostPenalized(server))) {
      score -= 350.0;
    }

    return score;
  }

  /// Limpia penalizaciones temporales de hosts tras handoff Wi-Fi ↔ 4G/5G.
  void clearPenalties() {
    for (final st in _byHost.values) {
      st.penalizedUntil = null;
      st.stallCount = 0;
    }
    for (final st in _byServer.values) {
      st.penalizedUntil = null;
      st.stallCount = 0;
    }
  }

  void resetForTest() {
    _byHost.clear();
    _byServer.clear();
  }
}

/// Registro persistente de URLs de streams caídos (TTL 12 h) para evitar
/// reintentar enlaces muertos en TV en Vivo y VOD mientras existan respaldos.
class DeadStreamRegistry {
  DeadStreamRegistry._();
  static final DeadStreamRegistry instance = DeadStreamRegistry._();

  static const String _prefsKey = 'inutiltv_dead_streams_v1';
  static const Duration ttl = Duration(hours: 12);
  static const int _maxEntries = 250;

  final Map<String, int> _deadAtMs = {};
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final cutoff = DateTime.now().subtract(ttl).millisecondsSinceEpoch;
          decoded.forEach((k, v) {
            final ts = (v as num?)?.toInt() ?? 0;
            if (k is String && k.isNotEmpty && ts >= cutoff) {
              _deadAtMs[k] = ts;
            }
          });
        }
      }
    } catch (_) {}
  }

  bool isDead(String url, {DateTime? now}) {
    final ts = _deadAtMs[url];
    if (ts == null) return false;
    final cutoff = (now ?? DateTime.now()).subtract(ttl).millisecondsSinceEpoch;
    if (ts < cutoff) {
      _deadAtMs.remove(url);
      return false;
    }
    return true;
  }

  void recordDead(String url, {DateTime? now}) {
    if (!url.startsWith('http')) return;
    if (url.contains('://127.0.0.1') || url.contains('://localhost')) return;
    _deadAtMs[url] = (now ?? DateTime.now()).millisecondsSinceEpoch;
    unawaited(_persist());
  }

  void recordAlive(String url) {
    if (_deadAtMs.remove(url) != null) {
      unawaited(_persist());
    }
  }

  /// Reordena [sources] poniendo primero las URLs vivas/no marcadas y al final
  /// (o eliminándolas si [dropDeadIfHealthyExists] es true) las caídas.
  List<StreamSource> orderHealthyFirst(
    List<StreamSource> sources, {
    bool dropDeadIfHealthyExists = false,
    DateTime? now,
  }) {
    if (sources.isEmpty) return sources;
    final healthy = <StreamSource>[];
    final dead = <StreamSource>[];
    for (final s in sources) {
      if (isDead(s.url, now: now)) {
        dead.add(s);
      } else {
        healthy.add(s);
      }
    }
    if (dead.isEmpty) return sources;
    if (dropDeadIfHealthyExists && healthy.isNotEmpty) return healthy;
    return [...healthy, ...dead];
  }

  /// Devuelve `true` si TODAS las fuentes de [channel] están marcadas como
  /// caídas dentro del TTL actual (12 h).
  bool isChannelAllDead(Channel channel, {DateTime? now}) {
    if (channel.sources.isEmpty) return true;
    return channel.sources.every((s) => isDead(s.url, now: now));
  }

  /// Reordena canales de TV en Vivo colocando primero los que tienen al menos
  /// una fuente sana y relegando al final (u ocultando si [hideFullyDead] es
  /// true y existen canales sanos) aquellos cuyas fuentes fallaron todas.
  List<Channel> rankHealthyChannelsFirst(
    List<Channel> channels, {
    bool hideFullyDead = false,
    DateTime? now,
  }) {
    if (channels.isEmpty) return channels;
    final healthy = <Channel>[];
    final dead = <Channel>[];
    for (final ch in channels) {
      if (isChannelAllDead(ch, now: now)) {
        dead.add(ch);
      } else {
        healthy.add(ch);
      }
    }
    if (dead.isEmpty) return channels;
    if (hideFullyDead && healthy.isNotEmpty) return healthy;
    return [...healthy, ...dead];
  }

  Future<void> _persist() async {
    try {
      final cutoff = DateTime.now().subtract(ttl).millisecondsSinceEpoch;
      _deadAtMs.removeWhere((_, ts) => ts < cutoff);
      if (_deadAtMs.length > _maxEntries) {
        final sorted = _deadAtMs.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        _deadAtMs
          ..clear()
          ..addEntries(sorted.take(_maxEntries));
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(_deadAtMs));
    } catch (_) {}
  }

  void resetForTest() {
    _deadAtMs.clear();
    _loaded = false;
  }
}

/// Validador real de streams de video (HLS / MP4 / MPEG-TS) para InútilTV.
///
/// Resuelve el problema clásico de "pantalla negra en 0:00": muchos servidores
/// devuelven HTTP 200 en el `.m3u8`, pero sus segmentos `.ts` contienen páginas
/// HTML de DMCA (`File deleted by DMCA request`) o errores 403/404.
/// Este validador inspecciona los primeros bytes reales del primer segmento
/// multimedia antes de entregar el enlace al reproductor.
class StreamValidator {
  StreamValidator._();

  static const String defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  /// Cabeceras completas de navegador para proveedores que filtran User-Agent de robot.
  static const Map<String, String> browserHeaders = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, '
            'like Gecko) Chrome/125.0.0.0 Safari/537.36',
    'Accept': 'application/json,text/html;q=0.9,*/*;q=0.8',
    'Accept-Language': 'es-MX,es;q=0.9,en;q=0.8',
    'sec-ch-ua':
        '"Chromium";v="125", "Not-A.Brand";v="24", "Google Chrome";v="125"',
    'sec-ch-ua-mobile': '?0',
    'sec-ch-ua-platform': '"Windows"',
    'sec-fetch-dest': 'empty',
    'sec-fetch-mode': 'cors',
    'sec-fetch-site': 'same-origin',
  };

  /// Elimina acentos y diacríticos para búsquedas tolerantes (`dragón` -> `dragon`).
  static String stripAccents(String input) {
    const map = {
      'á': 'a',
      'à': 'a',
      'ä': 'a',
      'â': 'a',
      'ã': 'a',
      'é': 'e',
      'è': 'e',
      'ë': 'e',
      'ê': 'e',
      'í': 'i',
      'ì': 'i',
      'ï': 'i',
      'î': 'i',
      'ó': 'o',
      'ò': 'o',
      'ö': 'o',
      'ô': 'o',
      'õ': 'o',
      'ú': 'u',
      'ù': 'u',
      'ü': 'u',
      'û': 'u',
      'ñ': 'n',
      'ç': 'c',
      'Á': 'A',
      'À': 'A',
      'Ä': 'A',
      'Â': 'A',
      'É': 'E',
      'È': 'E',
      'Ë': 'E',
      'Ê': 'E',
      'Í': 'I',
      'Ì': 'I',
      'Ï': 'I',
      'Î': 'I',
      'Ó': 'O',
      'Ò': 'O',
      'Ö': 'O',
      'Ô': 'O',
      'Ú': 'U',
      'Ù': 'U',
      'Ü': 'U',
      'Û': 'U',
      'Ñ': 'N',
      'Ç': 'C',
    };
    final sb = StringBuffer();
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      sb.write(map[ch] ?? ch);
    }
    return sb.toString();
  }

  /// Normaliza un título para deduplicación estricta entre catálogos.
  static final RegExp _reNormalizeParens = RegExp(r'\([^)]*\)|\[[^\]]*\]');
  static final RegExp _reNormalizeNonAlnum = RegExp(r'[^a-z0-9]+');

  static String normalizeTitle(String title) {
    return stripAccents(title)
        .toLowerCase()
        .replaceAll(_reNormalizeParens, ' ')
        .replaceAll(_reNormalizeNonAlnum, ' ')
        .trim();
  }

  /// Inspecciona los primeros bytes de un payload multimedia.
  /// Devuelve `true` solo si corresponden a video real (MPEG-TS, MP4/fMP4, MKV/WebM,
  /// ID3 o segmento cifrado binario) y NUNCA si son HTML/DMCA/JSON de error.
  static bool isPlayableMediaBytes(List<int> bytes) {
    if (bytes.length < 16) return false;

    // 1. Detectar y rechazar texto/HTML/JSON/DMCA en los primeros 256 bytes
    final sampleLen = bytes.length < 256 ? bytes.length : 256;
    final headText = String.fromCharCodes(
      bytes.sublist(0, sampleLen).map((b) => b & 0x7F),
    ).toLowerCase();

    if (headText.contains('<html') ||
        headText.contains('<!doctype') ||
        headText.contains('<head') ||
        headText.contains('<body') ||
        headText.contains('dmca') ||
        headText.contains('file deleted') ||
        headText.contains('access denied') ||
        headText.contains('not found') ||
        headText.contains('forbidden') ||
        headText.contains('error 404') ||
        headText.contains('error 403')) {
      return false;
    }

    final firstChar = bytes.first;
    // Rechazar JSON/XML plano
    if (firstChar == 0x7B /* { */ || firstChar == 0x3C /* < */) {
      return false;
    }

    // 2. Magic bytes conocidos de contenedores de video
    // MPEG-TS sync byte (0x47)
    if (bytes[0] == 0x47) return true;
    // MP4 / fMP4 (ftyp, moof, styp, moov, mdat)
    if (headText.contains('ftyp') ||
        headText.contains('moof') ||
        headText.contains('styp') ||
        headText.contains('moov') ||
        headText.contains('mdat')) {
      return true;
    }
    // Matroska / WebM EBML header (1A 45 DF A3)
    if (bytes[0] == 0x1A &&
        bytes[1] == 0x45 &&
        bytes[2] == 0xDF &&
        bytes[3] == 0xA3) {
      return true;
    }
    // ID3 tag at start of HLS audio/video TS
    if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) {
      return true;
    }
    // PNG-wrapped TS segments (usado por VidHide / StreamWish sobre TikTok/CDN):
    // Exigimos que realmente contenga tramas MPEG-TS (0x47 cada 188B) o carga
    // binaria suficiente para descartar imágenes PNG de error 1x1 vacías.
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      if (findMpegTsSyncOffset(bytes) >= 0) return true;
      if (bytes.length >= 512) return true;
      return false;
    }

    // BMP-wrapped TS segments (ej. StreamWish /stream/... sobre ibyteimg.com
    // con 58 B de cabecera BMP 'BM' antes del 0x47): exigimos sincronización
    // MPEG-TS real (0x47 cada 188B) para rechazar BMPs huecos o de error.
    if (bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return findMpegTsSyncOffset(bytes) >= 0;
    }

    // Segmentos HLS cifrados con AES-128 tienen alta entropía binaria (>= 188B)
    if (bytes.length >= 188) {
      var nonAscii = 0;
      for (var i = 0; i < sampleLen; i++) {
        if (bytes[i] < 0x09 || bytes[i] > 0x7E) nonAscii++;
      }
      if (nonAscii > sampleLen * 0.15) return true;
    }

    return false;
  }

  /// Localiza el offset donde inicia un flujo real MPEG-TS (`0x47` con
  /// periodicidad de paquete de 188 bytes) dentro de un segmento disfrazado
  /// como PNG/JPEG/GIF. Devuelve `-1` si no encuentra sincronización TS.
  static int findMpegTsSyncOffset(List<int> bytes, {int maxScan = 1024}) {
    if (bytes.length < 377) return -1;
    final limit = bytes.length - 376 < maxScan ? bytes.length - 376 : maxScan;
    for (var i = 0; i < limit; i++) {
      if (bytes[i] == 0x47 &&
          bytes[i + 188] == 0x47 &&
          bytes[i + 376] == 0x47) {
        return i;
      }
    }
    // Fallback para segmentos cortos (< 564B): 2 paquetes consecutivos
    final shortLimit =
        bytes.length - 188 < maxScan ? bytes.length - 188 : maxScan;
    for (var i = 0; i < shortLimit; i++) {
      if (bytes[i] == 0x47 && bytes[i + 188] == 0x47) {
        return i;
      }
    }
    return -1;
  }

  /// Detecta si [url] apunta a un playlist HLS o a un segmento con extensión
  /// disfrazada que requiere pasar por el proxy local `127.0.0.1` (.ts puro).
  static bool needsLocalHlsProxy(String url) {
    final l = url.toLowerCase();
    if (l.startsWith('http://127.0.0.1') || l.startsWith('http://localhost')) {
      return false;
    }
    // Los manifiestos HLS oficiales de YouTube (googlevideo.com) ya son 100%
    // estándar con pistas #EXT-X-MEDIA multi-audio y HTTP/2; libmpv los reproduce
    // directo sin necesidad de reescritura de segmentos .image/.png.
    if (l.contains('.googlevideo.com/')) {
      return false;
    }
    return l.contains('.m3u8') ||
        l.contains('/stream/') ||
        l.contains('master.txt') ||
        l.contains('hls');
  }

  /// Cliente HTTP compartido keep-alive de validación (`maxConnectionsPerHost=2`,
  /// `idleTimeout=15s`). Respetando proxy/DNS seguro y reiniciable en handoff.
  static HttpClient _validationClient(Duration timeout) {
    final client = SharedHttpPool.validation.ioClient;
    client.connectionTimeout = timeout;
    return client;
  }

  /// Cierra sockets keep-alive de validación (handoff de red).
  static void resetHttpClient() => SharedHttpPool.validation.resetHttpClient();

  /// Verifica en red que [url] entregue video reproducible real (NO DMCA HTML).
  static Future<bool> validateUrl(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 10),
    int depth = 0,
  }) async {
    final status = await validateUrlDetailed(
      url,
      headers: headers,
      timeout: timeout,
      depth: depth,
    );
    return status == StreamValidationStatus.valid;
  }

  /// Igual que [validateUrl] pero distingue entre rechazo real (`invalid`: 403/404/DMCA)
  /// y vencimiento de tiempo por red lenta (`timeout`), reutilizando el mismo
  /// `HttpClient` keep-alive en toda la cadena HLS para ahorrar 2 handshakes TLS.
  static Future<StreamValidationStatus> validateUrlDetailed(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 10),
    int depth = 0,
    HttpClient? sharedClient,
  }) async {
    final res = await probeUrl(
      url,
      headers: headers,
      timeout: timeout,
      depth: depth,
      sharedClient: sharedClient,
    );
    return res.status;
  }

  /// Sonda de validación + velocidad real: además de comprobar bytes multimedia
  /// reales (rechazando HTML/DMCA/404), mide latencia y velocidad de descarga
  /// de una muestra real del segmento (hasta 48 KB) para detectar servidores
  /// lentos o saturados y priorizar los más rápidos.
  static Future<StreamProbeResult> probeUrl(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 8),
    int depth = 0,
    HttpClient? sharedClient,
    String? server,
  }) async {
    final res = await _probeUrlInner(
      url,
      headers: headers,
      timeout: timeout,
      depth: depth,
      sharedClient: sharedClient,
      server: server,
    );
    // Cada sonda de nivel superior alimenta la caché de la carrera de
    // servidores: así el reproductor ordena por velocidad real medida en
    // la resolución sin volver a tocar la red.
    if (depth == 0) ServerRace.remember(url, res, server: server);
    return res;
  }

  static Future<StreamProbeResult> _probeUrlInner(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 8),
    int depth = 0,
    HttpClient? sharedClient,
    String? server,
  }) async {
    if (depth > 3 || !url.startsWith('http')) {
      return const StreamProbeResult(status: StreamValidationStatus.invalid);
    }

    final client = sharedClient ?? _validationClient(timeout);
    final totalSw = Stopwatch()..start();

    try {
      final uri = Uri.parse(url);
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set('User-Agent', headers['User-Agent'] ?? defaultUserAgent);
      headers.forEach((k, v) {
        if (k.toLowerCase() != 'user-agent') {
          req.headers.set(k, v);
        }
      });
      final lowerUrl = url.toLowerCase();
      final looksLikePlaylistUrl = lowerUrl.contains('.m3u8') ||
          lowerUrl.contains('master.txt') ||
          lowerUrl.contains('/playlist');
      // No enviar Range en playlists .m3u8/.txt (algunos CDNs devuelven 416/403).
      if (!looksLikePlaylistUrl) {
        req.headers.set('Range', 'bytes=0-49151');
      }

      final res = await req.close().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 400) {
        await res.drain<void>().catchError((_) {});
        return StreamProbeResult(
          status: StreamValidationStatus.invalid,
          latencyMs: totalSw.elapsedMilliseconds,
        );
      }

      final readSw = Stopwatch()..start();
      final maxRead = looksLikePlaylistUrl ? 16384 : 49152;
      final bytes = await _readUpTo(res, maxRead).timeout(timeout);
      readSw.stop();
      if (bytes.isEmpty) {
        return StreamProbeResult(
          status: StreamValidationStatus.invalid,
          latencyMs: totalSw.elapsedMilliseconds,
        );
      }

      // ¿Es un playlist HLS (#EXTM3U)?
      final prefixLen = bytes.length < 128 ? bytes.length : 128;
      final prefix = String.fromCharCodes(
        bytes.sublist(0, prefixLen).map((b) => b & 0x7F),
      );
      if (prefix.contains('#EXTM3U')) {
        final text = String.fromCharCodes(bytes.map((b) => b & 0x7F));
        final lines = text
            .split('\n')
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty && !l.startsWith('#'))
            .toList();
        if (lines.isEmpty) {
          return StreamProbeResult(
            status: StreamValidationStatus.invalid,
            latencyMs: totalSw.elapsedMilliseconds,
          );
        }

        var resolvedBase = uri;
        for (final r in res.redirects) {
          resolvedBase = resolvedBase.resolveUri(r.location);
        }
        final nextUri = resolvedBase.resolve(lines.first).toString();
        final nextLower = nextUri.toLowerCase();
        final isSubPlaylist = nextLower.contains('.m3u8') ||
            nextLower.contains('master') ||
            nextLower.contains('index') ||
            nextLower.contains('chunklist') ||
            nextLower.contains('playlist');

        if (isSubPlaylist && depth < 2) {
          return await _probeUrlInner(
            nextUri,
            headers: headers,
            timeout: timeout,
            depth: depth + 1,
            sharedClient: client,
            server: server,
          );
        }

        // Verificar bytes reales + velocidad del primer segmento usando el MISMO client keep-alive
        return await _probeSegmentBytes(
          nextUri,
          headers: headers,
          timeout: timeout,
          client: client,
          server: server,
          totalElapsedBeforeMs: totalSw.elapsedMilliseconds,
        );
      }

      // Stream directo (MP4 / TS / MKV)
      final ok = isPlayableMediaBytes(bytes);
      final elapsedMs = readSw.elapsedMilliseconds.clamp(1, 60000);
      final bps = ok ? (bytes.length * 1000.0) / elapsedMs : 0.0;
      if (ok && bytes.length >= 4096) {
        StreamHostHealth.instance.recordThroughput(
          url,
          bytes: bytes.length,
          elapsedMs: elapsedMs,
          server: server,
        );
      }
      return StreamProbeResult(
        status:
            ok ? StreamValidationStatus.valid : StreamValidationStatus.invalid,
        latencyMs: totalSw.elapsedMilliseconds,
        bytesPerSec: bps,
        bytesRead: bytes.length,
      );
    } on TimeoutException {
      StreamHostHealth.instance.recordStallOrTimeout(url, server: server);
      return StreamProbeResult(
        status: StreamValidationStatus.timeout,
        latencyMs: totalSw.elapsedMilliseconds,
      );
    } on SocketException {
      return StreamProbeResult(
        status: StreamValidationStatus.timeout,
        latencyMs: totalSw.elapsedMilliseconds,
      );
    } catch (_) {
      return StreamProbeResult(
        status: StreamValidationStatus.invalid,
        latencyMs: totalSw.elapsedMilliseconds,
      );
    }
  }

  static Future<StreamProbeResult> _probeSegmentBytes(
    String segmentUrl, {
    required Map<String, String> headers,
    required Duration timeout,
    required HttpClient client,
    String? server,
    int totalElapsedBeforeMs = 0,
  }) async {
    final segSw = Stopwatch()..start();
    try {
      final req = await client.getUrl(Uri.parse(segmentUrl)).timeout(timeout);
      req.headers.set('User-Agent', headers['User-Agent'] ?? defaultUserAgent);
      headers.forEach((k, v) {
        if (k.toLowerCase() != 'user-agent') {
          req.headers.set(k, v);
        }
      });
      // Leer hasta 48 KB reales: ~35 ms en un servidor rápido, pero expone de
      // inmediato CDNs con throttling o estancados tras el primer KB.
      req.headers.set('Range', 'bytes=0-49151');

      final res = await req.close().timeout(timeout);
      if (res.statusCode < 200 || res.statusCode >= 400) {
        await res.drain<void>().catchError((_) {});
        return StreamProbeResult(
          status: StreamValidationStatus.invalid,
          latencyMs: totalElapsedBeforeMs + segSw.elapsedMilliseconds,
        );
      }

      final readSw = Stopwatch()..start();
      final bytes = await _readUpTo(res, 49152).timeout(timeout);
      readSw.stop();
      final ok = isPlayableMediaBytes(bytes);
      final elapsedMs = readSw.elapsedMilliseconds.clamp(1, 60000);
      final bps = ok ? (bytes.length * 1000.0) / elapsedMs : 0.0;
      if (ok && bytes.length >= 4096) {
        StreamHostHealth.instance.recordThroughput(
          segmentUrl,
          bytes: bytes.length,
          elapsedMs: elapsedMs,
          server: server,
        );
      }
      return StreamProbeResult(
        status:
            ok ? StreamValidationStatus.valid : StreamValidationStatus.invalid,
        latencyMs: totalElapsedBeforeMs + segSw.elapsedMilliseconds,
        bytesPerSec: bps,
        bytesRead: bytes.length,
      );
    } on TimeoutException {
      StreamHostHealth.instance
          .recordStallOrTimeout(segmentUrl, server: server);
      return StreamProbeResult(
        status: StreamValidationStatus.timeout,
        latencyMs: totalElapsedBeforeMs + segSw.elapsedMilliseconds,
      );
    } on SocketException {
      return StreamProbeResult(
        status: StreamValidationStatus.timeout,
        latencyMs: totalElapsedBeforeMs + segSw.elapsedMilliseconds,
      );
    } catch (_) {
      return StreamProbeResult(
        status: StreamValidationStatus.invalid,
        latencyMs: totalElapsedBeforeMs + segSw.elapsedMilliseconds,
      );
    }
  }

  static Future<List<int>> _readUpTo(
      HttpClientResponse res, int maxBytes) async {
    final out = <int>[];
    await for (final chunk in res) {
      final remaining = maxBytes - out.length;
      if (remaining <= 0) break;
      if (chunk.length <= remaining) {
        out.addAll(chunk);
      } else {
        out.addAll(chunk.sublist(0, remaining));
        break;
      }
    }
    return out;
  }
}

/// Medición cacheada de un servidor candidato.
class ServerRaceEntry {
  final StreamProbeResult probe;
  final double score;
  final DateTime at;

  const ServerRaceEntry({
    required this.probe,
    required this.score,
    required this.at,
  });
}

/// Candidato a la carrera de servidores.
typedef ServerRaceCandidate = ({
  String url,
  Map<String, String> headers,
  String server,
});

/// Carrera de servidores previa a la reproducción (estilo Netflix ABR inicial).
///
/// Mide en paralelo los primeros candidatos (bytes reales + latencia) y
/// devuelve el orden de más rápido a más lento, para que el reproductor
/// arranque SIEMPRE en el servidor más rápido y no tenga que cambiar a mitad
/// de la película. Reutiliza las mediciones de los scrapers (TTL 90 s), por lo
/// que normalmente no añade latencia.
class ServerRace {
  ServerRace._();

  static const Duration cacheTtl = Duration(seconds: 90);
  static final Map<String, ServerRaceEntry> _cache = {};

  /// Reemplazo de la sonda de red en pruebas.
  @visibleForTesting
  static Future<StreamProbeResult> Function(
    String url,
    Map<String, String> headers,
    Duration timeout,
  )? probeOverride;

  static void remember(String url, StreamProbeResult probe, {String? server}) {
    if (!isRaceable(url)) return;
    _cache[url] = ServerRaceEntry(
      probe: probe,
      score: probe.isValid
          ? StreamHostHealth.instance.scoreFor(
              url: url,
              server: server,
              probeBytesPerSec: probe.bytesPerSec,
              latencyMs: probe.latencyMs,
            )
          : -100000.0,
      at: DateTime.now(),
    );
    if (_cache.length > 300) {
      final cutoff = DateTime.now().subtract(cacheTtl);
      _cache.removeWhere((_, e) => e.at.isBefore(cutoff));
    }
  }

  static ServerRaceEntry? cached(String url) {
    final e = _cache[url];
    if (e == null) return null;
    if (DateTime.now().difference(e.at) > cacheTtl) {
      _cache.remove(url);
      return null;
    }
    return e;
  }

  /// Enlaces que tiene sentido medir (no locales, no YouTube firmados).
  static bool isRaceable(String url) {
    final l = url.toLowerCase();
    if (!l.startsWith('http')) return false;
    if (l.contains('://127.0.0.1') || l.contains('://localhost')) return false;
    if (l.contains('.googlevideo.com/')) return false;
    return true;
  }

  /// Devuelve los índices de [candidates] ordenados de más rápido a más lento:
  /// válidos por puntaje ↓ → pendientes/no medidos (orden original) →
  /// sin respuesta → inválidos. Termina al medir todos, o [grace] después del
  /// primer válido, o al vencer [timeout].
  static Future<List<int>> rankIndices(
    List<ServerRaceCandidate> candidates, {
    int maxCandidates = 4,
    Duration timeout = const Duration(milliseconds: 2800),
    Duration grace = const Duration(milliseconds: 450),
  }) async {
    final n = candidates.length;
    if (n <= 1) return [for (var i = 0; i < n; i++) i];

    final results = <int, ServerRaceEntry>{};
    final toProbe = <int>[];
    for (var i = 0; i < n && i < maxCandidates; i++) {
      final c = candidates[i];
      if (!isRaceable(c.url)) continue;
      final hit = cached(c.url);
      if (hit != null) {
        results[i] = hit;
      } else {
        toProbe.add(i);
      }
    }

    if (toProbe.isNotEmpty) {
      final done = Completer<void>();
      var pending = toProbe.length;
      Timer? graceTimer;
      final hardTimer = Timer(timeout + const Duration(milliseconds: 200), () {
        if (!done.isCompleted) done.complete();
      });
      void armGraceIfValid() {
        if (graceTimer != null || done.isCompleted) return;
        if (results.values.any((e) => e.probe.isValid)) {
          graceTimer = Timer(grace, () {
            if (!done.isCompleted) done.complete();
          });
        }
      }

      armGraceIfValid();
      for (final i in toProbe) {
        final c = candidates[i];
        final probeFn = probeOverride;
        final Future<StreamProbeResult> fut = probeFn != null
            ? probeFn(c.url, c.headers, timeout)
            : StreamValidator.probeUrl(
                c.url,
                headers: c.headers,
                timeout: timeout,
                server: c.server.isEmpty ? null : c.server,
              );
        unawaited(
          fut
              .then((res) {
                if (probeFn != null) remember(c.url, res, server: c.server);
                final e = cached(c.url);
                if (e != null) results[i] = e;
              })
              .catchError((_) {})
              .whenComplete(() {
                pending--;
                armGraceIfValid();
                if (pending <= 0 && !done.isCompleted) done.complete();
              }),
        );
      }
      await done.future;
      hardTimer.cancel();
      graceTimer?.cancel();
    }

    final valid = <int>[];
    final unknown = <int>[];
    final timedOut = <int>[];
    final invalid = <int>[];
    for (var i = 0; i < n; i++) {
      final e = results[i];
      if (e == null) {
        unknown.add(i);
      } else if (e.probe.isValid) {
        valid.add(i);
      } else if (e.probe.status == StreamValidationStatus.timeout) {
        timedOut.add(i);
      } else {
        invalid.add(i);
      }
    }
    valid.sort((a, b) {
      final cmp = results[b]!.score.compareTo(results[a]!.score);
      return cmp != 0 ? cmp : a.compareTo(b);
    });
    return [...valid, ...unknown, ...timedOut, ...invalid];
  }

  /// Reordena [items] (ya ordenados por idioma) poniendo primero el servidor
  /// más rápido DENTRO del grupo de idioma preferido (mismo `rankOf` que el
  /// primero). Nunca mezcla doblajes: el resto de idiomas queda detrás intacto.
  ///
  /// Cuando [dropInvalidIfValidExists] es `true` y al menos un candidato del
  /// grupo preferido fue confirmado válido, descarta los candidatos cuya sonda
  /// ya devolvió `StreamValidationStatus.invalid` (404/403/HTML/DMCA) para que
  /// el reproductor arranque directo sobre servidores válidos sin probar rotos.
  static Future<List<T>> reorderTopGroup<T>(
    List<T> items, {
    required String Function(T) urlOf,
    required Map<String, String> Function(T) headersOf,
    required int Function(T) rankOf,
    String Function(T)? serverOf,
    int maxCandidates = 4,
    Duration timeout = const Duration(milliseconds: 2800),
    bool dropInvalidIfValidExists = false,
  }) async {
    if (items.length < 2) return List<T>.of(items);
    final topRank = rankOf(items.first);
    final group = <T>[];
    final rest = <T>[];
    for (final it in items) {
      (rankOf(it) == topRank ? group : rest).add(it);
    }
    if (group.length < 2) return List<T>.of(items);
    final order = await rankIndices(
      [
        for (final g in group)
          (
            url: urlOf(g),
            headers: headersOf(g),
            server: serverOf?.call(g) ?? '',
          ),
      ],
      maxCandidates: maxCandidates,
      timeout: timeout,
    );
    var orderedGroup = [for (final i in order) group[i]];
    if (dropInvalidIfValidExists) {
      final hasValid = orderedGroup.any((g) {
        final c = cached(urlOf(g));
        return c != null && c.probe.isValid;
      });
      if (hasValid) {
        orderedGroup = orderedGroup.where((g) {
          final c = cached(urlOf(g));
          return c == null ||
              c.probe.isValid ||
              c.probe.status == StreamValidationStatus.timeout;
        }).toList();
      }
    }
    return [...orderedGroup, ...rest];
  }

  @visibleForTesting
  static void resetForTest() {
    _cache.clear();
    probeOverride = null;
  }
}
