import 'package:flutter/material.dart';

import '../services/cloud_profile_avatar_service.dart';
import '../theme/app_colors.dart';
import '../theme/inutil_icons.dart';

/// Avatar unificado de cuenta Inutix (sincronizado con Inutix Music vía
/// `users/{uid}/data/backup_profile_avatar`).
///
/// - Si la cuenta tiene foto personalizada en la nube (`kind == 'custom'`),
///   renderiza la foto JPEG real con recorte limpio.
/// - Si tiene un preset creativo (`kind == 'preset'`), renderiza su emblema
///   degradado vectorial (0 KB de assets extra en el APK).
/// - Si aún no hay avatar configurado, muestra el icono sobrio de perfil.
class InutixAccountAvatar extends StatelessWidget {
  const InutixAccountAvatar({
    super.key,
    this.size = 48,
    this.borderRadius = 14,
    this.circular = false,
  });

  final double size;
  final double borderRadius;
  final bool circular;

  static IconData _iconForPreset(InutixProfileAvatarPreset preset) {
    return switch (preset) {
      InutixProfileAvatarPreset.vinylAstronaut => Icons.rocket_launch_rounded,
      InutixProfileAvatarPreset.neonFoxDj => Icons.graphic_eq_rounded,
      InutixProfileAvatarPreset.cyberCatLofi => Icons.pets_rounded,
      InutixProfileAvatarPreset.crystalOwl => Icons.auto_awesome_rounded,
      InutixProfileAvatarPreset.liquidChromeOrb => Icons.blur_circular_rounded,
      InutixProfileAvatarPreset.retroCassetteBot => Icons.smart_toy_rounded,
      InutixProfileAvatarPreset.synthwaveWolf => Icons.bolt_rounded,
      InutixProfileAvatarPreset.auroraHeadphones => Icons.headphones_rounded,
    };
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final radius = BorderRadius.circular(circular ? size / 2 : borderRadius);

    return ListenableBuilder(
      listenable: CloudProfileAvatarService.instance,
      builder: (context, _) {
        final svc = CloudProfileAvatarService.instance;
        final bytes = svc.customBytes;
        final preset = svc.preset;

        Widget content;
        if (svc.kind == 'custom' && bytes != null && bytes.isNotEmpty) {
          content = Image.memory(
            bytes,
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            cacheWidth: (size * 2).round().clamp(64, 320),
          );
        } else if (svc.kind == 'preset' && preset != null) {
          content = DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(preset.primaryHex),
                  Color(preset.secondaryHex),
                ],
              ),
            ),
            child: Center(
              child: Icon(
                _iconForPreset(preset),
                size: size * 0.52,
                color: Colors.white,
              ),
            ),
          );
        } else {
          content = DecoratedBox(
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.14),
            ),
            child: Center(
              child: InutilIcon(
                InutilGlyph.profile,
                size: size * 0.5,
                color: accent,
                filled: true,
              ),
            ),
          );
        }

        return ClipRRect(
          borderRadius: radius,
          child: SizedBox(
            width: size,
            height: size,
            child: content,
          ),
        );
      },
    );
  }
}
