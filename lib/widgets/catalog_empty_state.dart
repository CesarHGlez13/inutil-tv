import 'package:flutter/material.dart';

import '../services/network_config_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../theme/inutil_icons.dart';

/// Estado vacío honesto de las pestañas de catálogo (Cine, Series y Anime).
///
/// Cuando los servidores no dejaron traer títulos no sirve de nada decir
/// «prueba con otro término»: se explica lo que pasó y se ofrece reintentar o
/// activar el Modo VPN integrado con un solo toque (en móvil; en TV Box no se
/// ofrece VPN corporativo).
class CatalogEmptyState extends StatelessWidget {
  const CatalogEmptyState({
    super.key,
    required this.fallaRed,
    required this.onRetry,
    required this.tituloSinResultados,
    this.icono = InutilGlyph.movies,
  });

  /// true cuando el intento terminó con problemas de red (a diferencia de una
  /// búsqueda normal que simplemente no trajo nada).
  final bool fallaRed;
  final VoidCallback onRetry;
  final String tituloSinResultados;
  final InutilGlyph icono;

  Future<void> _activarVpnYReintentar() async {
    await NetworkConfigService.instance.setVpnRealEnabled(true);
    onRetry();
  }

  @override
  Widget build(BuildContext context) {
    final subColor = AppColors.contentSubtitleFor(context);
    final accent = AppColors.accentFor(context);
    final isTv = TvModeService.of(context);
    final vpnActivo = !isTv && NetworkConfigService.instance.vpnRealEnabled;
    final mostrarBotonVpn = fallaRed && !isTv && !vpnActivo;

    final titulo = fallaRed ? 'No llegó el catálogo' : tituloSinResultados;
    final detalle = fallaRed
        ? (isTv
            ? 'Los servidores del catálogo no respondieron en tu conexión. '
                'Reintenta en un momento o revisa tu red en Ajustes.'
            : (vpnActivo
                ? 'El túnel VPN no recibió respuesta de los servidores. Reintenta '
                    'en un momento o revisa tu conexión en Ajustes.'
                : 'Tu red no deja entrar a los servidores del catálogo. Activa el '
                    'Modo VPN Inutix para salir cifrado o reintenta en un momento.'))
        : 'Prueba con otro término o género.';

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            InutilIcon(icono, size: 44, color: subColor),
            const SizedBox(height: 12),
            Text(
              titulo,
              textAlign: TextAlign.center,
              style: appListCardTitleStyle(context),
            ),
            const SizedBox(height: 6),
            Text(
              detalle,
              textAlign: TextAlign.center,
              style: appListCardSubtitleStyle(context),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                if (mostrarBotonVpn)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: AppColors.onAccentFor(context),
                    ),
                    onPressed: _activarVpnYReintentar,
                    icon: const Icon(Icons.vpn_lock_rounded, size: 18),
                    label: const Text('Activar Modo VPN'),
                  ),
                if (mostrarBotonVpn)
                  OutlinedButton.icon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Reintentar'),
                  )
                else
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: AppColors.onAccentFor(context),
                    ),
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Reintentar'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
