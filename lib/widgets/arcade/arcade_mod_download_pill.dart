import 'package:flutter/material.dart';

import '../../services/arcade_mod_store_service.dart';

/// Píldora flotante global que muestra el progreso en background de descargas
/// de mods GTA SA (`%`, velocidad `MB/s` y conteo concurrente).
class ArcadeModDownloadPill extends StatelessWidget {
  final EdgeInsetsGeometry padding;

  const ArcadeModDownloadPill({
    super.key,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
  });

  @override
  Widget build(BuildContext context) {
    final store = ArcadeModStoreService.instance;
    return ValueListenableBuilder<List<ArcadeModDownloadProgress>>(
      valueListenable: store.activeDownloadsNotifier,
      builder: (context, downloads, _) {
        if (downloads.isEmpty) return const SizedBox.shrink();
        final current = downloads.first;
        final extraCount = downloads.length - 1;
        final speed = current.speedLabel;
        final metaParts = <String>[
          '${current.percent}%',
          if (speed.isNotEmpty) speed,
          if (current.resumed) 'reanudado',
          if (extraCount > 0) '+$extraCount',
        ];
        return Padding(
          padding: padding,
          child: Material(
            color: Colors.transparent,
            child: Container(
              key: const ValueKey('arcade-mod-download-pill'),
              constraints: const BoxConstraints(maxWidth: 360),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: const Color(0xEB0E121A),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: const Color(0xFF3B82F6).withValues(alpha: 0.55),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.52),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF60A5FA),
                        ),
                      ),
                      const SizedBox(width: 9),
                      Flexible(
                        child: Text(
                          current.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        metaParts.join(' · '),
                        style: const TextStyle(
                          color: Color(0xFF93C5FD),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: current.progress > 0 ? current.progress : null,
                      minHeight: 3,
                      backgroundColor: Colors.white.withValues(alpha: 0.12),
                      color: const Color(0xFF3B82F6),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
