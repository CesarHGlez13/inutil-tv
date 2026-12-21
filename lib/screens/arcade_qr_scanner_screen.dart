import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/arcade_multiplayer_service.dart';
import '../theme/app_colors.dart';

/// Escáner QR nativo para unirse al instante a una sala Multijugador de
/// Inutix Arcade (soporta tanto `inutix-arcade-online://CODIGO` como
/// `inutix-arcade://ip:puerto/codigo` en Wi-Fi local).
class ArcadeQrScannerScreen extends StatefulWidget {
  const ArcadeQrScannerScreen({super.key});

  @override
  State<ArcadeQrScannerScreen> createState() => _ArcadeQrScannerScreenState();
}

class _ArcadeQrScannerScreenState extends State<ArcadeQrScannerScreen> {
  final MobileScannerController _scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _handled = false;
  bool _torchOn = false;
  String? _hintError;

  @override
  void dispose() {
    _scanner.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handled) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim() ?? '';
      if (raw.isEmpty) continue;
      final room = ArcadeLanRoom.tryParseQrPayload(raw);
      if (room != null) {
        _handled = true;
        HapticFeedback.mediumImpact();
        if (mounted) {
          Navigator.of(context).pop<ArcadeLanRoom>(room);
        }
        return;
      }
      if (mounted && _hintError == null) {
        setState(() {
          _hintError =
              'Ese código QR no pertenece a una sala de Inutix Arcade.';
        });
      }
    }
  }

  Future<void> _toggleTorch() async {
    try {
      await _scanner.toggleTorch();
      if (mounted) setState(() => _torchOn = !_torchOn);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text(
          'Escanear QR de Sala Arcade',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        actions: [
          IconButton(
            tooltip: _torchOn ? 'Apagar linterna' : 'Encender linterna',
            onPressed: _toggleTorch,
            icon: Icon(
              _torchOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
              color: _torchOn ? accent : Colors.white70,
            ),
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _scanner,
            onDetect: _onDetect,
            errorBuilder: (context, error) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.videocam_off_rounded,
                        color: Colors.white54,
                        size: 46,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'No se pudo abrir la cámara',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Verifica el permiso de cámara de Inutix TV o escribe el código de 6 letras manualmente.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: 18),
                      FilledButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Volver'),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          // Marco visual centrado
          IgnorePointer(
            child: Center(
              child: Container(
                width: 248,
                height: 248,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: accent,
                    width: 3,
                  ),
                ),
              ),
            ),
          ),
          // Instrucciones inferiores
          Positioned(
            left: 20,
            right: 20,
            bottom: 36,
            child: SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xD90B0D14),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.14),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Apunta la cámara al QR que muestra tu amigo en su pantalla',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _hintError ??
                          'Detecta automáticamente salas En Línea y Local Wi-Fi.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: _hintError != null
                            ? const Color(0xFFFCA5A5)
                            : Colors.white70,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
