import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../services/arcade_multiplayer_service.dart';

/// Receptor híbrido de video/audio/mando para el invitado (J2–J4 / Espectador):
/// 1. **WebRTC P2P Directo (Parsec/Moonlight):** decodificación por hardware
///    MediaCodec (30–60 FPS) + audio Opus real + canal UDP `RTCDataChannel`
///    para entradas sin bloqueo TCP (<35 ms).
/// 2. **Fallback Relay Cero-Bufferbloat:** si el NAT/CGNAT simétrico impide
///    P2P directo en 4.5 s, cambia sin cortes al stream WebP/JPEG con ACK
///    1-frame-in-flight.
class ArcadeGuestStreamView extends StatefulWidget {
  final ArcadeMultiplayerClient client;
  final Color accent;
  final bool audioMuted;
  final bool enableWebRtc;

  const ArcadeGuestStreamView({
    super.key,
    required this.client,
    required this.accent,
    this.audioMuted = false,
    this.enableWebRtc = true,
  });

  @override
  State<ArcadeGuestStreamView> createState() => _ArcadeGuestStreamViewState();
}

class _ArcadeGuestStreamViewState extends State<ArcadeGuestStreamView> {
  WebViewController? _webCtrl;
  StreamSubscription<Map<String, dynamic>>? _sigSub;
  Timer? _fallbackTimer;
  bool _pageReady = false;
  bool _rtcConnected = false;
  bool _dcOpen = false;
  bool _rtcFailed = false;
  final List<Map<String, dynamic>> _pendingSignals = [];

  bool get _canUseWebRtc =>
      widget.enableWebRtc &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      widget.client.supportsWebRtcSignaling;

  @override
  void initState() {
    super.initState();
    if (_canUseWebRtc) {
      _initWebRtcView();
    } else {
      widget.client.reportTransport(
        widget.client.isLan
            ? ArcadeNetTransport.lan
            : ArcadeNetTransport.relay,
      );
    }
  }

  @override
  void didUpdateWidget(covariant ArcadeGuestStreamView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.audioMuted != widget.audioMuted &&
        _webCtrl != null &&
        _pageReady) {
      unawaited(
        _webCtrl!.runJavaScript(
          'window.inutixGuestSetMuted(${widget.audioMuted ? 'true' : 'false'});',
        ),
      );
    }
  }

  Future<void> _initWebRtcView() async {
    try {
      final ctrl = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setBackgroundColor(Colors.black)
        ..addJavaScriptChannel(
          'InutixGuestRtc',
          onMessageReceived: (msg) => _handleJsMessage(msg.message),
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (_) {
              if (!mounted) return;
              _pageReady = true;
              unawaited(
                _webCtrl?.runJavaScript(
                  'window.inutixGuestSetMuted(${widget.audioMuted ? 'true' : 'false'});',
                ),
              );
              for (final sig in _pendingSignals) {
                _dispatchSignalToJs(sig);
              }
              _pendingSignals.clear();
            },
          ),
        );

      final platform = ctrl.platform;
      if (platform is AndroidWebViewController) {
        await platform.setMediaPlaybackRequiresUserGesture(false);
      }

      await ctrl.loadHtmlString(
        _buildGuestRtcHtml(muted: widget.audioMuted),
        baseUrl: 'https://inutix-arcade.local/',
      );
      if (!mounted) return;
      setState(() => _webCtrl = ctrl);

      _sigSub = widget.client.rtcSignals.listen((sig) {
        if (!_pageReady) {
          _pendingSignals.add(sig);
          return;
        }
        _dispatchSignalToJs(sig);
      });

      widget.client.onSendInputViaDataChannel = _sendInputViaUdp;

      // Si el NAT simétrico bloquea P2P tras 4.5s, cae suavemente a Relay Fluido.
      _fallbackTimer = Timer(const Duration(milliseconds: 4500), () {
        if (!mounted || _rtcConnected) return;
        setState(() => _rtcFailed = true);
        widget.client.reportTransport(
          widget.client.isLan
              ? ArcadeNetTransport.lan
              : ArcadeNetTransport.relay,
        );
      });
    } catch (e) {
      debugPrint('[ArcadeGuestRTC] init error: $e');
      if (mounted) {
        setState(() => _rtcFailed = true);
      }
      widget.client.reportTransport(ArcadeNetTransport.relay);
    }
  }

  bool _sendInputViaUdp(List<List<int>> batch) {
    final ctrl = _webCtrl;
    if (!_dcOpen || ctrl == null) return false;
    unawaited(
      ctrl.runJavaScript(
        'window.inutixGuestSendInput(${jsonEncode(batch)});',
      ),
    );
    return true;
  }

  void _dispatchSignalToJs(Map<String, dynamic> sig) {
    final ctrl = _webCtrl;
    if (ctrl == null) return;
    final t = sig['t'];
    if (t == 'rtc_offer') {
      final sdp = (sig['sdp'] ?? '').toString();
      if (sdp.isNotEmpty) {
        unawaited(
          ctrl.runJavaScript(
            'window.inutixGuestHandleOffer(${jsonEncode(sdp)});',
          ),
        );
      }
    } else if (t == 'rtc_ice') {
      final cand = {
        'candidate': sig['candidate'],
        'sdpMid': sig['sdpMid'],
        'sdpMLineIndex': sig['sdpMLineIndex'],
      };
      unawaited(
        ctrl.runJavaScript(
          'window.inutixGuestHandleIce(${jsonEncode(cand)});',
        ),
      );
    }
  }

  void _handleJsMessage(String raw) {
    if (!mounted) return;
    if (raw.startsWith('sig:')) {
      try {
        final decoded = jsonDecode(raw.substring(4));
        if (decoded is Map<String, dynamic>) {
          widget.client.sendRtcSignal(decoded);
        }
      } catch (_) {}
      return;
    }
    if (raw.startsWith('rtt:')) {
      final rtt = int.tryParse(raw.substring(4));
      if (rtt != null) {
        widget.client.updateP2pLatency(rtt);
      }
      return;
    }
    if (raw == 'state:connected' || raw == 'state:video_playing') {
      _fallbackTimer?.cancel();
      if (!_rtcConnected) {
        setState(() {
          _rtcConnected = true;
          _rtcFailed = false;
        });
      }
      widget.client.reportTransport(ArcadeNetTransport.webrtcP2P);
      return;
    }
    if (raw == 'state:dc_open') {
      _dcOpen = true;
      return;
    }
    if (raw == 'state:dc_closed') {
      _dcOpen = false;
      return;
    }
    if (raw == 'state:failed' || raw == 'state:disconnected') {
      _dcOpen = false;
      if (_rtcConnected || !_rtcFailed) {
        setState(() {
          _rtcConnected = false;
          _rtcFailed = true;
        });
      }
      widget.client.reportTransport(
        widget.client.isLan
            ? ArcadeNetTransport.lan
            : ArcadeNetTransport.relay,
      );
    }
  }

  @override
  void dispose() {
    _fallbackTimer?.cancel();
    _sigSub?.cancel();
    if (widget.client.onSendInputViaDataChannel == _sendInputViaUdp) {
      widget.client.onSendInputViaDataChannel = null;
    }
    try {
      _webCtrl?.runJavaScript('window.inutixGuestClose && window.inutixGuestClose();');
    } catch (_) {}
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showRtcVideo = _webCtrl != null && !_rtcFailed && _rtcConnected;

    return Container(
      color: Colors.black,
      width: double.infinity,
      height: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Capa WebRTC hardware (se mantiene montada durante el handshake P2P)
          if (_webCtrl != null && !_rtcFailed)
            Opacity(
              opacity: showRtcVideo ? 1.0 : 0.01,
              child: IgnorePointer(
                child: WebViewWidget(controller: _webCtrl!),
              ),
            ),

          // Capa Relay Fluido Cero-Bufferbloat (activa mientras negocia WebRTC
          // o automáticamente si hay CGNAT simétrico)
          if (!showRtcVideo)
            RepaintBoundary(
              child: ValueListenableBuilder<Uint8List?>(
                valueListenable: widget.client.mirrorFrameNotifier,
                builder: (context, bytes, _) {
                  if (bytes == null || bytes.isEmpty) {
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 26,
                            height: 26,
                            child: CircularProgressIndicator(
                              color: widget.accent,
                              strokeWidth: 2.3,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            _canUseWebRtc && !_rtcFailed
                                ? 'Conectando video P2P ultra-rápido…'
                                : 'Recibiendo pantalla del anfitrión…',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  return Image.memory(
                    bytes,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.low,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  static String _buildGuestRtcHtml({required bool muted}) {
    final mutedAttr = muted ? 'muted' : '';
    return '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
  <style>
    html, body {
      margin: 0; padding: 0; width: 100%; height: 100%;
      background: #000; overflow: hidden;
    }
    video {
      width: 100%; height: 100%;
      object-fit: contain;
      background: #000;
      image-rendering: pixelated;
    }
  </style>
</head>
<body>
  <video id="v" autoplay playsinline $mutedAttr></video>
  <script>
    (function() {
      var pc = null;
      var dc = null;
      var pingTimer = null;
      var pendingIce = [];
      var videoEl = document.getElementById('v');
      var iceServers = [
        { urls: 'stun:stun.l.google.com:19302' },
        { urls: 'stun:stun1.l.google.com:19302' },
        { urls: 'stun:stun.cloudflare.com:3478' },
        { urls: 'stun:global.stun.twilio.com:3478' }
      ];

      function emit(msg) {
        try {
          if (window.InutixGuestRtc) window.InutixGuestRtc.postMessage(msg);
        } catch (e) {}
      }

      window.inutixGuestSetMuted = function(m) {
        if (videoEl) {
          videoEl.muted = !!m;
          if (!videoEl.muted) {
            videoEl.play().catch(function() {});
          }
        }
      };

      window.inutixGuestSendInput = function(batch) {
        if (!dc || dc.readyState !== 'open') return false;
        try {
          dc.send(JSON.stringify({ t: 'in', b: batch }));
          return true;
        } catch (e) {
          return false;
        }
      };

      window.inutixGuestClose = function() {
        if (pingTimer) { clearInterval(pingTimer); pingTimer = null; }
        try { if (dc) dc.close(); } catch (e) {}
        try { if (pc) pc.close(); } catch (e) {}
        dc = null; pc = null;
      };

      window.inutixGuestHandleOffer = async function(sdp) {
        try {
          window.inutixGuestClose();
          pc = new RTCPeerConnection({
            iceServers: iceServers,
            bundlePolicy: 'max-bundle',
            rtcpMuxPolicy: 'require'
          });
          pc.ontrack = function(ev) {
            if (ev.streams && ev.streams[0]) {
              videoEl.srcObject = ev.streams[0];
            } else {
              var ms = videoEl.srcObject || new MediaStream();
              ms.addTrack(ev.track);
              videoEl.srcObject = ms;
            }
            videoEl.play().then(function() {
              emit('state:video_playing');
            }).catch(function() {
              videoEl.muted = true;
              videoEl.play().catch(function() {});
              emit('state:video_playing');
            });
          };
          pc.ondatachannel = function(ev) {
            dc = ev.channel;
            dc.onopen = function() {
              emit('state:dc_open');
              if (pingTimer) clearInterval(pingTimer);
              pingTimer = setInterval(function() {
                if (dc && dc.readyState === 'open') {
                  try { dc.send(JSON.stringify({ t: 'p', ts: Date.now() })); } catch (e) {}
                }
              }, 1500);
            };
            dc.onclose = function() { emit('state:dc_closed'); };
            dc.onmessage = function(msgEv) {
              try {
                var m = JSON.parse(msgEv.data);
                if (m && m.t === 'q' && typeof m.ts === 'number') {
                  emit('rtt:' + Math.max(0, Math.min(999, Date.now() - m.ts)));
                }
              } catch (e) {}
            };
          };
          pc.onicecandidate = function(ev) {
            if (ev.candidate) {
              emit('sig:' + JSON.stringify({
                t: 'rtc_ice',
                candidate: ev.candidate.candidate,
                sdpMid: ev.candidate.sdpMid,
                sdpMLineIndex: ev.candidate.sdpMLineIndex
              }));
            }
          };
          pc.oniceconnectionstatechange = function() {
            var st = pc.iceConnectionState;
            if (st === 'connected' || st === 'completed') {
              emit('state:connected');
            } else if (st === 'failed' || st === 'disconnected' || st === 'closed') {
              emit('state:' + st);
            }
          };

          await pc.setRemoteDescription({ type: 'offer', sdp: sdp });
          for (var i = 0; i < pendingIce.length; i++) {
            try { await pc.addIceCandidate(pendingIce[i]); } catch (e) {}
          }
          pendingIce = [];
          var answer = await pc.createAnswer();
          await pc.setLocalDescription(answer);
          emit('sig:' + JSON.stringify({
            t: 'rtc_answer',
            sdp: answer.sdp
          }));
        } catch (e) {
          emit('state:failed');
        }
      };

      window.inutixGuestHandleIce = async function(cand) {
        if (!cand) return;
        if (!pc || !pc.remoteDescription) {
          pendingIce.push(cand);
          return;
        }
        try { await pc.addIceCandidate(cand); } catch (e) {}
      };
    })();
  </script>
</body>
</html>
''';
  }
}
