import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'arcade_catalog_service.dart';
import 'error_telemetry_service.dart';

/// Perfil de rendimiento del emulador para adaptar gráficos/frameskip a cada GPU.
/// - [auto]: detecta GPUs Mali / PowerVR / gama media (MediaTek Helio/Dimensity)
///   vía `WEBGL_debug_renderer_info` y activa automáticamente el perfil Fluido.
/// - [performance]: fuerza WebGL1 legacy, DPR 1.0, frameskip automático y opciones
///   ligeras por núcleo (ideal para MediaTek / equipos modestos).
/// - [quality]: máxima nitidez (WebGL2 donde aplique, DPR hasta 1.5, sin frameskip).
enum ArcadePerfMode {
  auto('auto', 'Auto'),
  performance('performance', 'Fluido (MediaTek)'),
  quality('quality', 'Alta Calidad');

  final String id;
  final String label;
  const ArcadePerfMode(this.id, this.label);

  static ArcadePerfMode fromId(String? raw) {
    for (final m in values) {
      if (m.id == raw) return m;
    }
    return ArcadePerfMode.auto;
  }
}

/// Servidor HTTP local (`127.0.0.1`) que sirve:
/// - `/play`: contenedor HTML5 fullscreen con EmulatorJS (WASM 100% offline),
///   optimización automática para GPUs Mali / MediaTek, puente multi-jugador
///   (`window.inutixPlayerBatch`) para J1–J4 y captura ligera opcional de espejo.
/// - `/rom`: bytes locales de la ROM descargada (soporta Range y CORS).
/// - `/save`: lectura/escritura binaria del Save State persistente en disco.
class ArcadeLocalServer {
  HttpServer? _server;
  int _port = 0;

  late ArcadeGame _game;
  late ArcadeConsole _console;
  late File _romFile;
  late File _saveFile;
  String _accentHexCss = '#38BDF8';
  ArcadePerfMode _perfMode = ArcadePerfMode.auto;

  Uri get playUri => Uri.parse('http://127.0.0.1:$_port/play');

  /// Opciones oficiales de Libretro (`EJS_defaultOptions`) calibradas por
  /// consola para evitar tirones y crujidos de audio en chips MediaTek/Mali.
  static Map<String, String> defaultCoreOptionsFor(
    String consoleId, {
    required bool lowEnd,
  }) {
    final opts = <String, String>{
      'shader': 'disabled',
      'rewindEnabled': 'disabled',
      if (lowEnd) 'vsync': 'disabled',
    };
    if (!lowEnd) return opts;

    switch (consoleId) {
      case 'ps1':
        opts.addAll(const {
          'pcsx_rearmed_frameskip_type': 'auto',
          'pcsx_rearmed_frameskip_threshold': '33',
          'pcsx_rearmed_frameskip_interval': '2',
          'pcsx_rearmed_dithering': 'disabled',
          'pcsx_rearmed_duping_enable': 'enabled',
          'pcsx_rearmed_neon_interlace_enable': 'disabled',
          'pcsx_rearmed_neon_enhancement_enable': 'disabled',
          'pcsx_rearmed_spu_interpolation': 'simple',
          'pcsx_rearmed_spu_reverb': 'disabled',
        });
        break;
      case 'n64':
        opts.addAll(const {
          'mupen64plus-43screensize': '320x240',
          'mupen64plus-BilinearMode': 'standard',
          'mupen64plus-EnableFBEmulation': 'False',
          'mupen64plus-EnableCopyColorToRDRAM': 'Off',
          'mupen64plus-EnableCopyDepthToRDRAM': 'Off',
          'mupen64plus-FrameDuping': 'True',
          'mupen64plus-ThreadedRenderer': 'False',
        });
        break;
      case 'snes':
        opts.addAll(const {
          'snes9x_frameskip': 'auto',
          'snes9x_frameskip_threshold': '33',
          'snes9x_audio_interpolation': 'none',
          'snes9x_reduce_sprite_flicker': 'disabled',
        });
        break;
      case 'gba':
        opts.addAll(const {
          'mgba_frameskip': 'auto',
          'mgba_frameskip_threshold': '33',
          'mgba_interframe_blending': 'OFF',
        });
        break;
      case 'nes':
        opts.addAll(const {
          'fceumm_frameskip': 'auto',
          'fceumm_sndquality': 'Low',
        });
        break;
      case 'md':
        opts.addAll(const {
          'genesis_plus_gx_audio_filter': 'disabled',
          'genesis_plus_gx_blargg_ntsc_filter': 'disabled',
        });
        break;
      case 'gbc':
      case 'gb':
        opts.addAll(const {
          'gambatte_mix_frames': 'disabled',
        });
        break;
    }
    return opts;
  }

  Future<Uri> start({
    required ArcadeGame game,
    required ArcadeConsole console,
    required File romFile,
    required File saveFile,
    required String accentHexCss,
    ArcadePerfMode perfMode = ArcadePerfMode.auto,
  }) async {
    _game = game;
    _console = console;
    _romFile = romFile;
    _saveFile = saveFile;
    _accentHexCss = accentHexCss;
    _perfMode = perfMode;

    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _port = _server!.port;
    _server!.listen(_handleRequest);
    return playUri;
  }

  Future<void> stop() async {
    try {
      await _server?.close(force: true);
    } catch (_) {}
    _server = null;
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, POST, OPTIONS');
    res.headers.set('Access-Control-Allow-Headers', '*');

    if (req.method == 'OPTIONS') {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }

    try {
      final path = req.uri.path;
      if (path == '/play' || path == '/') {
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType.html;
        res.write(_buildEmulatorHtml());
        await res.close();
        return;
      }

      if (path.startsWith('/rom')) {
        await _serveRomFile(req, res);
        return;
      }

      if (path == '/save') {
        if (req.method == 'POST') {
          final chunks = <int>[];
          await for (final c in req) {
            chunks.addAll(c);
          }
          if (chunks.isNotEmpty) {
            await _saveFile.parent.create(recursive: true);
            await _saveFile.writeAsBytes(chunks, flush: true);
            res.statusCode = HttpStatus.ok;
            res.write('OK');
          } else {
            res.statusCode = HttpStatus.badRequest;
          }
          await res.close();
          return;
        }
        if (await _saveFile.exists() && await _saveFile.length() > 0) {
          res.statusCode = HttpStatus.ok;
          res.headers.contentType = ContentType.binary;
          await res.addStream(_saveFile.openRead());
          await res.close();
          return;
        }
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }

      // Asset local de EmulatorJS (100% offline): sirve desde el bundle
      // Flutter (`rootBundle`) para no depender de cdn.emulatorjs.org.
      if (path.startsWith('/ejs/')) {
        await _serveEmulatorJsAsset(req, res, path);
        return;
      }

      res.statusCode = HttpStatus.notFound;
      await res.close();
    } catch (e) {
      debugPrint('[ArcadeServer] request error: $e');
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {}
    }
  }

  static const Map<String, String> _ejsMimeTypes = {
    '.js': 'application/javascript; charset=utf-8',
    '.css': 'text/css; charset=utf-8',
    '.json': 'application/json; charset=utf-8',
    '.data': 'application/octet-stream',
    '.wasm': 'application/wasm',
  };

  /// Permite inyectar un lector de assets alternativo en pruebas unitarias
  /// (por defecto lee desde `rootBundle` empaquetado en el APK).
  @visibleForTesting
  Future<Uint8List?> Function(String assetKey)? assetLoaderOverride;

  Future<void> _serveEmulatorJsAsset(
    HttpRequest req,
    HttpResponse res,
    String path,
  ) async {
    final rel = path.substring('/ejs/'.length);
    if (rel.isEmpty ||
        rel.contains('..') ||
        rel.startsWith('/') ||
        rel.contains('\\')) {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }

    final primaryKey = 'assets/emulatorjs/$rel';
    final candidates = <String>[primaryKey];
    // Respaldo inteligente entre variantes legacy (WebGL1/default 2D) y WebGL2:
    // EmulatorJS 4.2.3 solicita `*-legacy-wasm.data` por defecto en 2D y
    // `*-wasm.data` en WebGL2 (p. ej. N64 o si el usuario activa WebGL2).
    if (rel.startsWith('cores/') && rel.endsWith('-wasm.data')) {
      if (rel.endsWith('-legacy-wasm.data')) {
        candidates.add(
          'assets/emulatorjs/${rel.replaceFirst('-legacy-wasm.data', '-wasm.data')}',
        );
      } else {
        candidates.add(
          'assets/emulatorjs/${rel.replaceFirst('-wasm.data', '-legacy-wasm.data')}',
        );
      }
    }

    Uint8List? bytes;
    for (final key in candidates) {
      try {
        if (assetLoaderOverride != null) {
          bytes = await assetLoaderOverride!(key);
        } else {
          final byteData = await rootBundle.load(key);
          bytes = byteData.buffer
              .asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
        }
        if (bytes != null) break;
      } catch (_) {
        bytes = null;
      }
    }

    if (bytes == null) {
      debugPrint('[ArcadeServer] asset no encontrado: $primaryKey');
      ErrorTelemetryService.instance.recordNonFatal(
        'arcade_server',
        '404 asset not found: $primaryKey',
        context: _console.id,
      );
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }

    final ext = rel.contains('.') ? rel.substring(rel.lastIndexOf('.')) : '';
    res.statusCode = HttpStatus.ok;
    res.headers
      ..contentType = ContentType.parse(
        _ejsMimeTypes[ext] ?? 'application/octet-stream',
      )
      ..contentLength = bytes.length
      ..set('cache-control', 'public, max-age=604800');
    if (req.method != 'HEAD') {
      res.add(bytes);
    }
    await res.close();
  }

  Future<void> _serveRomFile(HttpRequest req, HttpResponse res) async {
    if (!await _romFile.exists()) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    final len = await _romFile.length();
    final range = req.headers.value(HttpHeaders.rangeHeader);
    res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    res.headers.contentType = ContentType.binary;

    if (range != null && range.startsWith('bytes=')) {
      final parts = range.substring(6).split('-');
      final start = int.tryParse(parts[0]) ?? 0;
      final end = (parts.length > 1 && parts[1].isNotEmpty)
          ? (int.tryParse(parts[1]) ?? (len - 1))
          : (len - 1);
      final clampedEnd = end.clamp(start, len - 1);
      res.statusCode = HttpStatus.partialContent;
      res.headers.set(
          HttpHeaders.contentRangeHeader, 'bytes $start-$clampedEnd/$len');
      res.headers.contentLength = clampedEnd - start + 1;
      await res.addStream(_romFile.openRead(start, clampedEnd + 1));
    } else {
      res.statusCode = HttpStatus.ok;
      res.headers.contentLength = len;
      await res.addStream(_romFile.openRead());
    }
    await res.close();
  }

  String _escapeJs(String s) => s
      .replaceAll('\\', '\\\\')
      .replaceAll("'", "\\'")
      .replaceAll('\n', ' ')
      .replaceAll('\r', ' ');

  String _buildEmulatorHtml() {
    final safeFile = Uri.encodeComponent(_game.fileName);
    final safeTitle = _escapeJs(_game.title);
    final romUrl = 'http://127.0.0.1:$_port/rom/$safeFile';
    final saveUrl = 'http://127.0.0.1:$_port/save';
    final lowEndOptsJson =
        jsonEncode(defaultCoreOptionsFor(_console.id, lowEnd: true));
    final qualityOptsJson =
        jsonEncode(defaultCoreOptionsFor(_console.id, lowEnd: false));
    final perfModeId = _perfMode.id;

    return '''
<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
  <title>$safeTitle</title>
  <style>
    * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; user-select: none; -webkit-user-select: none; }
    html, body {
      margin: 0;
      padding: 0;
      width: 100%;
      height: 100%;
      background: #070709;
      overflow: hidden;
      font-family: system-ui, -apple-system, sans-serif;
      color: #f6f7f8;
      touch-action: none;
    }
    #game {
      width: 100vw;
      height: 100vh;
    }
    #game canvas {
      image-rendering: pixelated;
      image-rendering: crisp-edges;
    }
    /* Ocultamos el gamepad virtual y la barra/engranaje web de EmulatorJS para
       usar el controlador nativo Pro multi-touch y el HUD de Flutter sin
       superposiciones. */
    .ejs_virtualGamepad_parent,
    .ejs_virtualGamepad_open,
    .ejs_menu_bar,
    .ejs_menu_bar_hidden,
    .ejs_menu_button {
      display: none !important;
      pointer-events: none !important;
      opacity: 0 !important;
    }
    #boot-splash {
      position: fixed;
      inset: 0;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      background: #070709;
      z-index: 9999;
      transition: opacity 0.35s ease;
      pointer-events: none;
    }
    .spinner {
      width: 34px;
      height: 34px;
      border-radius: 50%;
      border: 3px solid rgba(255,255,255,0.14);
      border-top-color: $_accentHexCss;
      animation: spin 0.8s linear infinite;
      margin-bottom: 14px;
    }
    @keyframes spin { to { transform: rotate(360deg); } }
    .boot-title { font-weight: 800; font-size: 16px; margin-bottom: 4px; text-align: center; padding: 0 24px; }
    .boot-sub { font-size: 12px; color: #8f96a3; }
  </style>
</head>
<body>
  <div id="boot-splash">
    <div class="spinner"></div>
    <div class="boot-title">$safeTitle</div>
    <div class="boot-sub">Cargando núcleo ${_console.shortName}…</div>
  </div>
  <div id="game"></div>

  <script>
    (function() {
      var localBase = 'http://127.0.0.1:$_port/ejs/';
      function remapExternalUrl(url) {
        if (typeof url !== 'string') return url;
        if (url.indexOf('http://127.0.0.1:$_port/') === 0) return url;
        if (url.indexOf('version.json') !== -1) return localBase + 'version.json';
        var idx = url.indexOf('/data/');
        if (idx !== -1) return localBase + url.substring(idx + 6);
        return null;
      }
      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function(input, init) {
          var url = typeof input === 'string' ? input : (input && input.url ? input.url : '');
          if (url && url.indexOf('http') === 0 && url.indexOf('http://127.0.0.1:$_port/') !== 0) {
            var mapped = remapExternalUrl(url);
            if (mapped) return origFetch.call(window, mapped, init);
            return Promise.resolve(new Response('{}', {
              status: 200,
              headers: { 'Content-Type': 'application/json' }
            }));
          }
          return origFetch.call(window, input, init);
        };
      }
      var origOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method, url) {
        var args = Array.prototype.slice.call(arguments);
        if (typeof url === 'string' && url.indexOf('http') === 0 && url.indexOf('http://127.0.0.1:$_port/') !== 0) {
          var mapped = remapExternalUrl(url);
          if (mapped) args[1] = mapped;
        }
        return origOpen.apply(this, args);
      };
    })();

    // Detección de GPU Mali / MediaTek / PowerVR ANTES de cargar EmulatorJS:
    // en Mali WebView, WebGL2 + DPR 3.0 saturan el bus de memoria y provocan
    // tirones de 15–30 fps y crujidos de audio. Forzamos WebGL1 + DPR 1.0 +
    // opciones Libretro rápidas para lograr 60 fps fluidos.
    var __inutixGpuRenderer = 'unknown';
    var __inutixPerfModeRequested = '$perfModeId';
    var __inutixUseLowEnd = (__inutixPerfModeRequested === 'performance');
    (function detectGpuAndOptimize() {
      try {
        var probe = document.createElement('canvas');
        var gl = probe.getContext('webgl') || probe.getContext('experimental-webgl');
        if (gl) {
          var dbg = gl.getExtension('WEBGL_debug_renderer_info');
          if (dbg) {
            __inutixGpuRenderer = String(gl.getParameter(dbg.UNMASKED_RENDERER_WEBGL) || 'unknown');
          }
        }
      } catch (e) {}

      var isMaliOrBudget = /mali|powervr|img\\s*ge|vivante|tegra|swiftshader|llvmpipe|adreno\\s*\\(?tm\\)?\\s*(3|4|50|51|610|612|616|618|619|702)/i.test(__inutixGpuRenderer);
      var lowHardware = (navigator.hardwareConcurrency && navigator.hardwareConcurrency <= 6) ||
                        (navigator.deviceMemory && navigator.deviceMemory <= 4);

      if (__inutixPerfModeRequested === 'auto') {
        __inutixUseLowEnd = isMaliOrBudget || lowHardware;
      } else if (__inutixPerfModeRequested === 'quality') {
        __inutixUseLowEnd = false;
      }

      // Recorte de DevicePixelRatio: evita renderizar 2400x1080 en juegos retro 240p
      // reduciendo hasta 9x el ancho de banda GPU en MediaTek/Mali.
      var targetDpr = __inutixUseLowEnd ? 1.0 : Math.min(window.devicePixelRatio || 1.0, 1.5);
      try {
        Object.defineProperty(window, 'devicePixelRatio', {
          get: function() { return targetDpr; },
          configurable: true
        });
      } catch (e) {}

      // Asegura preserveDrawingBuffer ligero para captura de video WebRTC / espejo
      var origGetContext = HTMLCanvasElement.prototype.getContext;
      HTMLCanvasElement.prototype.getContext = function(type, attrs) {
        var opts = Object.assign({}, attrs || {});
        if (type === 'webgl' || type === 'webgl2' || type === 'experimental-webgl') {
          opts.antialias = false;
          opts.powerPreference = 'high-performance';
          opts.preserveDrawingBuffer = true;
          if (__inutixUseLowEnd) {
            opts.desynchronized = true;
          }
        }
        return origGetContext.call(this, type, opts);
      };

      // Captura pasiva del audio WebAudio de EmulatorJS para enviarlo por WebRTC
      // (Opus) a los invitados sin alterar el audio local del anfitrión.
      window.__inutixAudioStreams = [];
      try {
        var origAudioConnect = AudioNode.prototype.connect;
        AudioNode.prototype.connect = function(dest) {
          var res = origAudioConnect.apply(this, arguments);
          try {
            if (dest && this.context && dest === this.context.destination &&
                typeof this.context.createMediaStreamDestination === 'function') {
              if (!this.context.__inutixRtcAudioDest) {
                this.context.__inutixRtcAudioDest = this.context.createMediaStreamDestination();
                window.__inutixAudioStreams.push(this.context.__inutixRtcAudioDest.stream);
              }
              if (this !== this.context.__inutixRtcAudioDest) {
                origAudioConnect.call(this, this.context.__inutixRtcAudioDest);
              }
            }
          } catch (e) {}
          return res;
        };
      } catch (e) {}
    })();

    window.EJS_pathtodata = 'http://127.0.0.1:$_port/ejs/';
    window.EJS_player = '#game';
    window.EJS_core = '${_console.ejsCore}';
    window.EJS_gameName = '$safeTitle';
    window.EJS_gameUrl = '$romUrl';
    window.EJS_language = 'es-ES';
    window.EJS_color = '$_accentHexCss';
    window.EJS_backgroundColor = '#070709';
    window.EJS_startOnLoaded = true;
    window.EJS_disableDatabases = true;
    window.EJS_disableLocalStorage = true;
    window.EJS_forceLegacyCores = __inutixUseLowEnd;
    window.EJS_defaultOptions = __inutixUseLowEnd ? $lowEndOptsJson : $qualityOptsJson;
    window.EJS_netplayServer = '';
    window.EJS_AdUrl = '';
    window.EJS_VirtualGamepadSettings = [];
    window.EJS_Buttons = {
      playPause: true,
      restart: true,
      mute: true,
      settings: true,
      fullscreen: false,
      saveState: true,
      loadState: true,
      screenRecord: false,
      gamepad: true,
      cheat: false,
      volume: true,
      saveSavFiles: false,
      loadSavFiles: false,
      quickSave: false,
      quickLoad: false,
      screenshot: false,
      cacheManager: false,
      exitEmulation: false
    };

    function hideSplash() {
      var el = document.getElementById('boot-splash');
      if (el) {
        el.style.opacity = '0';
        setTimeout(function() { if (el && el.parentNode) el.parentNode.removeChild(el); }, 400);
      }
    }

    function notifyBridge(msg) {
      try {
        if (window.InutixBridge) window.InutixBridge.postMessage(msg);
      } catch (e) {}
    }

    // Monitor FPS ligero + Motor Multijugador Híbrido:
    // 1) WebRTC P2P Directo (Parsec/Moonlight): canvas.captureStream + Opus Audio
    //    + UDP RTCDataChannel ({ordered:false, maxRetransmits:0}) para <35ms real.
    // 2) Respaldo Relay Cero-Bufferbloat: WebP/JPEG asíncrono (canvas.toBlob)
    //    con control de ventana 1-frame-in-flight (ACK + watchdog) y calidad adaptativa.
    var __inutixFpsFrames = 0;
    var __inutixFpsLast = performance.now();
    var __inutixMirrorEnabled = false;
    var __inutixMirrorLastSent = 0;
    var __inutixMirrorEncoding = false;
    var __inutixMirrorInFlightSeq = 0;
    var __inutixMirrorInFlightAt = 0;
    var __inutixMirrorSeq = 0;
    var __inutixMirrorLastHash = -1;
    var __inutixMirrorCanvas = null;
    var __inutixMirrorCtx = null;
    var __inutixStreamQuality = 'auto'; // 'low' | 'auto' | 'high'
    var __inutixStreamAudio = true;
    var __inutixWebpSupported = null;

    var __inutixRtcPeers = {};
    var __inutixRtcStream = null;
    var __inutixRtcIceServers = [
      { urls: 'stun:stun.l.google.com:19302' },
      { urls: 'stun:stun1.l.google.com:19302' },
      { urls: 'stun:stun.cloudflare.com:3478' },
      { urls: 'stun:global.stun.twilio.com:3478' }
    ];

    function __inutixGetStreamProfile() {
      var q = __inutixStreamQuality;
      if (q === 'low' || (q === 'auto' && __inutixUseLowEnd)) {
        return {
          rtcFps: 24, rtcBitrate: 380000,
          relayW: 256, relayH: 192, relayQ: 0.48, relayIntervalMs: 66
        };
      }
      if (q === 'high') {
        return {
          rtcFps: 60, rtcBitrate: 1800000,
          relayW: 416, relayH: 312, relayQ: 0.62, relayIntervalMs: 38
        };
      }
      return {
        rtcFps: 30, rtcBitrate: 850000,
        relayW: 320, relayH: 240, relayQ: 0.54, relayIntervalMs: 48
      };
    }

    function __inutixCheckWebpSupport() {
      if (__inutixWebpSupported !== null) return __inutixWebpSupported;
      try {
        var c = document.createElement('canvas');
        c.width = 4; c.height = 4;
        __inutixWebpSupported = c.toDataURL('image/webp').indexOf('data:image/webp') === 0;
      } catch (e) {
        __inutixWebpSupported = false;
      }
      return __inutixWebpSupported;
    }

    window.inutixConfigureStream = function(quality, audioEnabled) {
      if (quality === 'low' || quality === 'auto' || quality === 'high') {
        __inutixStreamQuality = quality;
      }
      if (typeof audioEnabled === 'boolean') {
        __inutixStreamAudio = audioEnabled;
      }
      __inutixMirrorCanvas = null;
      __inutixMirrorCtx = null;
      var prof = __inutixGetStreamProfile();
      Object.keys(__inutixRtcPeers).forEach(function(slot) {
        var entry = __inutixRtcPeers[slot];
        if (!entry || !entry.pc) return;
        try {
          entry.pc.getSenders().forEach(function(sender) {
            if (!sender.track) return;
            if (sender.track.kind === 'video') {
              var params = sender.getParameters() || {};
              if (!params.encodings || !params.encodings.length) params.encodings = [{}];
              params.encodings[0].maxBitrate = prof.rtcBitrate;
              params.encodings[0].maxFramerate = prof.rtcFps;
              params.degradationPreference = 'maintain-framerate';
              sender.setParameters(params).catch(function() {});
            } else if (sender.track.kind === 'audio') {
              sender.track.enabled = __inutixStreamAudio;
            }
          });
        } catch (e) {}
      });
      return 'ok';
    };

    function __inutixEnsureRtcMediaStream() {
      var src = document.querySelector('#game canvas');
      if (!src || typeof src.captureStream !== 'function') return null;
      var prof = __inutixGetStreamProfile();
      if (__inutixRtcStream) {
        var vt = __inutixRtcStream.getVideoTracks()[0];
        if (vt && vt.readyState === 'live') return __inutixRtcStream;
      }
      var stream = src.captureStream(prof.rtcFps);
      try {
        if (window.__inutixAudioStreams && window.__inutixAudioStreams.length > 0) {
          var aStream = window.__inutixAudioStreams[window.__inutixAudioStreams.length - 1];
          var aTracks = aStream.getAudioTracks();
          if (aTracks && aTracks.length > 0) {
            aTracks[0].enabled = __inutixStreamAudio;
            stream.addTrack(aTracks[0]);
          }
        }
      } catch (e) {}
      __inutixRtcStream = stream;
      return stream;
    }

    window.inutixRtcStartPeer = async function(slot) {
      try {
        if (typeof RTCPeerConnection === 'undefined') {
          notifyBridge('rtc_state:' + slot + '|unsupported');
          return 'unsupported';
        }
        window.inutixRtcClosePeer(slot);
        var stream = __inutixEnsureRtcMediaStream();
        if (!stream) {
          notifyBridge('rtc_state:' + slot + '|no_canvas');
          return 'no_canvas';
        }
        var pc = new RTCPeerConnection({
          iceServers: __inutixRtcIceServers,
          bundlePolicy: 'max-bundle',
          rtcpMuxPolicy: 'require'
        });
        var prof = __inutixGetStreamProfile();
        stream.getTracks().forEach(function(track) {
          var sender = pc.addTrack(track, stream);
          if (track.kind === 'video') {
            try {
              var params = sender.getParameters() || {};
              if (!params.encodings || !params.encodings.length) params.encodings = [{}];
              params.encodings[0].maxBitrate = prof.rtcBitrate;
              params.encodings[0].maxFramerate = prof.rtcFps;
              params.degradationPreference = 'maintain-framerate';
              sender.setParameters(params).catch(function() {});
            } catch (e) {}
          }
        });

        // Canal UDP no ordenado / sin retransmisión para mandos instantáneos (Parsec/GGPO)
        var dc = pc.createDataChannel('inutix-ctrl', {
          ordered: false,
          maxRetransmits: 0
        });
        dc.onmessage = function(ev) {
          try {
            var m = JSON.parse(ev.data);
            if (!m) return;
            if (m.t === 'in' && Array.isArray(m.b)) {
              window.inutixPlayerBatch(slot, m.b);
            } else if (m.t === 'p') {
              if (dc.readyState === 'open') {
                dc.send(JSON.stringify({ t: 'q', ts: m.ts }));
              }
            }
          } catch (e) {}
        };
        dc.onopen = function() {
          notifyBridge('rtc_state:' + slot + '|dc_open');
        };

        pc.onicecandidate = function(ev) {
          if (ev.candidate) {
            notifyBridge('rtc_sig:' + JSON.stringify({
              t: 'rtc_ice',
              slot: slot,
              candidate: ev.candidate.candidate,
              sdpMid: ev.candidate.sdpMid,
              sdpMLineIndex: ev.candidate.sdpMLineIndex
            }));
          }
        };
        pc.onconnectionstatechange = function() {
          var st = pc.connectionState || pc.iceConnectionState || 'unknown';
          notifyBridge('rtc_state:' + slot + '|' + st);
          if (st === 'failed' || st === 'closed') {
            window.inutixRtcClosePeer(slot);
          }
        };
        pc.oniceconnectionstatechange = function() {
          var st = pc.iceConnectionState;
          if (st === 'connected' || st === 'completed') {
            notifyBridge('rtc_state:' + slot + '|connected');
          } else if (st === 'failed') {
            notifyBridge('rtc_state:' + slot + '|failed');
          }
        };

        __inutixRtcPeers[slot] = { pc: pc, dc: dc };
        var offer = await pc.createOffer();
        await pc.setLocalDescription(offer);
        notifyBridge('rtc_sig:' + JSON.stringify({
          t: 'rtc_offer',
          slot: slot,
          sdp: offer.sdp
        }));
        return 'ok';
      } catch (e) {
        notifyBridge('rtc_state:' + slot + '|failed');
        return 'err:' + e;
      }
    };

    window.inutixRtcHandleAnswer = async function(slot, sdp) {
      try {
        var entry = __inutixRtcPeers[slot];
        if (!entry || !entry.pc) return 'no_peer';
        await entry.pc.setRemoteDescription({ type: 'answer', sdp: sdp });
        return 'ok';
      } catch (e) {
        return 'err:' + e;
      }
    };

    window.inutixRtcHandleIce = async function(slot, candObj) {
      try {
        var entry = __inutixRtcPeers[slot];
        if (!entry || !entry.pc || !candObj) return 'no_peer';
        await entry.pc.addIceCandidate(candObj);
        return 'ok';
      } catch (e) {
        return 'err:' + e;
      }
    };

    window.inutixRtcClosePeer = function(slot) {
      var entry = __inutixRtcPeers[slot];
      if (!entry) return;
      delete __inutixRtcPeers[slot];
      try { if (entry.dc) entry.dc.close(); } catch (e) {}
      try { if (entry.pc) entry.pc.close(); } catch (e) {}
      if (Object.keys(__inutixRtcPeers).length === 0 && __inutixRtcStream) {
        try {
          __inutixRtcStream.getVideoTracks().forEach(function(t) { t.stop(); });
        } catch (e) {}
        __inutixRtcStream = null;
      }
    };

    window.inutixRtcCloseAll = function() {
      Object.keys(__inutixRtcPeers).forEach(function(slot) {
        window.inutixRtcClosePeer(Number(slot));
      });
    };

    window.inutixSetMirror = function(enabled) {
      __inutixMirrorEnabled = !!enabled;
      if (!__inutixMirrorEnabled) {
        __inutixMirrorInFlightSeq = 0;
        __inutixMirrorEncoding = false;
      }
      return __inutixMirrorEnabled ? 'on' : 'off';
    };

    window.inutixMirrorAck = function(seq) {
      if (seq >= __inutixMirrorInFlightSeq) {
        __inutixMirrorInFlightSeq = 0;
      }
    };

    function __inutixCaptureMirrorFrame(now) {
      if (!__inutixMirrorEnabled || __inutixMirrorEncoding) return;
      var prof = __inutixGetStreamProfile();
      if (now - __inutixMirrorLastSent < prof.relayIntervalMs) return;
      // Control de congestión 1-frame-in-flight (watchdog 220ms si un ACK se pierde)
      if (__inutixMirrorInFlightSeq > 0 && (now - __inutixMirrorInFlightAt) < 220) {
        return;
      }
      __inutixMirrorLastSent = now;
      try {
        var src = document.querySelector('#game canvas');
        if (!src || src.width < 16 || src.height < 16) return;
        if (!__inutixMirrorCanvas ||
            __inutixMirrorCanvas.width !== prof.relayW ||
            __inutixMirrorCanvas.height !== prof.relayH) {
          __inutixMirrorCanvas = document.createElement('canvas');
          __inutixMirrorCanvas.width = prof.relayW;
          __inutixMirrorCanvas.height = prof.relayH;
          __inutixMirrorCtx = __inutixMirrorCanvas.getContext('2d', { alpha: false });
        }
        if (!__inutixMirrorCtx) return;
        __inutixMirrorCtx.drawImage(src, 0, 0, prof.relayW, prof.relayH);

        var mime = __inutixCheckWebpSupport() ? 'image/webp' : 'image/jpeg';
        var shortMime = mime === 'image/webp' ? 'webp' : 'jpeg';
        if (typeof __inutixMirrorCanvas.toBlob === 'function') {
          __inutixMirrorEncoding = true;
          __inutixMirrorCanvas.toBlob(function(blob) {
            if (!blob || !__inutixMirrorEnabled) {
              __inutixMirrorEncoding = false;
              return;
            }
            var reader = new FileReader();
            reader.onloadend = function() {
              __inutixMirrorEncoding = false;
              try {
                var dataUrl = reader.result;
                if (typeof dataUrl !== 'string') return;
                var comma = dataUrl.indexOf(',');
                if (comma === -1) return;
                var b64 = dataUrl.substring(comma + 1);
                var hash = 0;
                for (var i = 0; i < b64.length; i += 11) {
                  hash = ((hash << 5) - hash + b64.charCodeAt(i)) | 0;
                }
                if (hash === __inutixMirrorLastHash) return;
                __inutixMirrorLastHash = hash;
                __inutixMirrorSeq++;
                __inutixMirrorInFlightSeq = __inutixMirrorSeq;
                __inutixMirrorInFlightAt = performance.now();
                notifyBridge('mirror2:' + __inutixMirrorSeq + '|' + shortMime + '|' + b64);
              } catch (e) {}
            };
            reader.onerror = function() { __inutixMirrorEncoding = false; };
            reader.readAsDataURL(blob);
          }, mime, prof.relayQ);
        } else {
          var dataUrl = __inutixMirrorCanvas.toDataURL('image/jpeg', prof.relayQ);
          var comma = dataUrl.indexOf(',');
          if (comma !== -1) {
            __inutixMirrorSeq++;
            __inutixMirrorInFlightSeq = __inutixMirrorSeq;
            __inutixMirrorInFlightAt = performance.now();
            notifyBridge('mirror2:' + __inutixMirrorSeq + '|jpeg|' + dataUrl.substring(comma + 1));
          }
        }
      } catch (e) {
        __inutixMirrorEncoding = false;
      }
    }

    window.inutixSetPaused = function(paused) {
      try {
        if (window.EJS_emulator) {
          if (paused && typeof window.EJS_emulator.pause === 'function') {
            window.EJS_emulator.pause();
            return 'paused';
          }
          if (!paused && typeof window.EJS_emulator.play === 'function') {
            window.EJS_emulator.play();
            return 'playing';
          }
        }
      } catch (e) {}
      return 'err';
    };

    window.inutixResize = function() {
      try {
        window.dispatchEvent(new Event('resize'));
        if (window.EJS_emulator && typeof window.EJS_emulator.handleResize === 'function') {
          window.EJS_emulator.handleResize();
        }
      } catch (e) {}
    };

    function __inutixPerfLoop(now) {
      __inutixFpsFrames++;
      if (now - __inutixFpsLast >= 1000) {
        var fps = Math.round((__inutixFpsFrames * 1000) / (now - __inutixFpsLast));
        __inutixFpsFrames = 0;
        __inutixFpsLast = now;
        notifyBridge('perf:' + fps + '|' + (__inutixUseLowEnd ? 'low' : 'high') + '|' + __inutixGpuRenderer.substring(0, 48));
      }
      if (__inutixMirrorEnabled) {
        __inutixCaptureMirrorFrame(now);
      }
      requestAnimationFrame(__inutixPerfLoop);
    }

    window.EJS_onGameStart = function() {
      hideSplash();
      notifyBridge('started:' + (__inutixUseLowEnd ? 'low' : 'high') + '|' + __inutixGpuRenderer.substring(0, 48));
      requestAnimationFrame(__inutixPerfLoop);
    };
    window.EJS_ready = function() {
      setTimeout(hideSplash, 1000);
    };

    // Detección automática de mandos físicos Bluetooth/USB
    window.addEventListener('gamepadconnected', function() {
      notifyBridge('gamepad:connected');
    });
    window.addEventListener('gamepaddisconnected', function() {
      var pads = navigator.getGamepads ? Array.from(navigator.getGamepads()).filter(Boolean) : [];
      if (pads.length === 0) notifyBridge('gamepad:disconnected');
    });

    // Puente de entrada ultra rápido multi-jugador (playerSlot 0=J1, 1=J2, 2=J3, 3=J4)
    window.inutixPlayerBatch = function(playerSlot, pairs) {
      try {
        var gm = window.EJS_emulator && window.EJS_emulator.gameManager;
        if (!gm || !gm.simulateInput) return;
        var slot = (typeof playerSlot === 'number' && playerSlot >= 0 && playerSlot <= 3) ? playerSlot : 0;
        for (var i = 0; i < pairs.length; i++) {
          gm.simulateInput(slot, pairs[i][0], pairs[i][1]);
        }
      } catch (e) {}
    };

    window.inutixBatch = function(pairs) {
      window.inutixPlayerBatch(0, pairs);
    };

    window.inutixReleasePlayer = function(playerSlot) {
      try {
        var gm = window.EJS_emulator && window.EJS_emulator.gameManager;
        if (!gm || !gm.simulateInput) return;
        for (var idx = 0; idx <= 23; idx++) {
          gm.simulateInput(playerSlot, idx, 0);
        }
      } catch (e) {}
    };

    window.inutixInput = function(idx, val) {
      try {
        var gm = window.EJS_emulator && window.EJS_emulator.gameManager;
        if (gm && gm.simulateInput) gm.simulateInput(0, idx, val);
      } catch (e) {}
    };

    window.inutixSaveState = async function() {
      try {
        if (!window.EJS_emulator || !window.EJS_emulator.gameManager) return 'not_ready';
        var state = window.EJS_emulator.gameManager.getState();
        if (!state) return 'empty';
        var resp = await fetch('$saveUrl', { method: 'POST', body: state });
        return resp.ok ? 'saved' : 'http_error';
      } catch (e) {
        return 'error:' + e;
      }
    };

    window.inutixLoadState = async function() {
      try {
        if (!window.EJS_emulator || !window.EJS_emulator.gameManager) return 'not_ready';
        var resp = await fetch('$saveUrl');
        if (!resp.ok) return 'no_save';
        var buf = new Uint8Array(await resp.arrayBuffer());
        window.EJS_emulator.gameManager.loadState(buf);
        return 'loaded';
      } catch (e) {
        return 'error:' + e;
      }
    };

    window.inutixRestart = function() {
      try {
        if (window.EJS_emulator && window.EJS_emulator.gameManager) {
          window.EJS_emulator.gameManager.restart();
          return 'ok';
        }
      } catch (e) {}
      return 'err';
    };

    window.inutixToggleMute = function() {
      try {
        if (window.EJS_emulator) {
          var muted = !window.EJS_emulator.muted;
          window.EJS_emulator.setVolume(muted ? 0 : 1);
          window.EJS_emulator.muted = muted;
          return muted ? 'muted' : 'unmuted';
        }
      } catch (e) {}
      return 'err';
    };

    setTimeout(hideSplash, 8000);
  </script>
  <script src="http://127.0.0.1:$_port/ejs/loader.js"></script>
</body>
</html>
''';
  }
}
