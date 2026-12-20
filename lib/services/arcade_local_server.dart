import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'arcade_catalog_service.dart';

/// Servidor HTTP local (`127.0.0.1`) que sirve:
/// - `/play`: contenedor HTML5 fullscreen con EmulatorJS (WASM bajo demanda),
///   puente de entrada de latencia cero (`window.inutixBatch`) para el
///   controlador táctil nativo de Flutter y detección automática de mandos
///   Bluetooth/USB.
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

  Uri get playUri => Uri.parse('http://127.0.0.1:$_port/play');

  Future<Uri> start({
    required ArcadeGame game,
    required ArcadeConsole console,
    required File romFile,
    required File saveFile,
    required String accentHexCss,
  }) async {
    _game = game;
    _console = console;
    _romFile = romFile;
    _saveFile = saveFile;
    _accentHexCss = accentHexCss;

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
    res.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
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
    /* Ocultamos el gamepad virtual rígido de EmulatorJS para usar el
       controlador nativo Pro multi-touch de Flutter sin superposiciones. */
    .ejs_virtualGamepad_parent,
    .ejs_virtualGamepad_open,
    .ejs_menu_bar_hidden {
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
    window.EJS_player = '#game';
    window.EJS_core = '${_console.ejsCore}';
    window.EJS_gameName = '$safeTitle';
    window.EJS_gameUrl = '$romUrl';
    window.EJS_pathtodata = 'https://cdn.emulatorjs.org/stable/data/';
    window.EJS_language = 'es-ES';
    window.EJS_color = '$_accentHexCss';
    window.EJS_backgroundColor = '#070709';
    window.EJS_startOnLoaded = true;
    window.EJS_disableDatabases = false;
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

    window.EJS_onGameStart = function() {
      hideSplash();
      notifyBridge('started');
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

    // Puente de entrada ultra rápido (batch en 1 llamada JS)
    window.inutixBatch = function(pairs) {
      try {
        var gm = window.EJS_emulator && window.EJS_emulator.gameManager;
        if (!gm || !gm.simulateInput) return;
        for (var i = 0; i < pairs.length; i++) {
          gm.simulateInput(0, pairs[i][0], pairs[i][1]);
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
  <script src="https://cdn.emulatorjs.org/stable/data/loader.js"></script>
</body>
</html>
''';
  }
}
