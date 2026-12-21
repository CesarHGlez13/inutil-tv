import 'package:flutter/material.dart';

import '../services/profile_service.dart';
import '../theme/app_colors.dart';
import 'tv_focusable.dart';

/// Diálogo reutilizable y blindado para solicitar/verificar el PIN Parental
/// de 4 dígitos (compatible con teclado táctil y D-Pad en Smart TV).
///
/// Incluye soporte para el bloqueo anti-fuerza-bruta de 30 s tras 5 intentos
/// fallidos consecutivos.
class ParentalPinDialog {
  ParentalPinDialog._();

  /// Muestra el diálogo y devuelve el PIN ingresado (4 dígitos) o `null` si
  /// se canceló. Si [requireValidCurrentPin] es `true`, valida el PIN antes de
  /// cerrar y muestra intentos restantes o cuenta regresiva de bloqueo.
  static Future<String?> show(
    BuildContext context, {
    required String title,
    required String subtitle,
    bool requireValidCurrentPin = false,
  }) async {
    final service = ProfileService.instance;
    final ctl = TextEditingController();
    final focus = TvFocusable.createTextFieldFocusNode(controller: ctl);
    String? errorMsg;

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        final heading = AppColors.contentHeadingFor(ctx);
        final sub = AppColors.contentSubtitleFor(ctx);
        final accent = AppColors.accentFor(ctx);

        return StatefulBuilder(
          builder: (ctx, setDlg) {
            void submit() {
              final entered = ctl.text.trim();
              if (!RegExp(r'^\d{4}$').hasMatch(entered)) {
                setDlg(() => errorMsg = 'Ingresa exactamente 4 dígitos.');
                return;
              }
              if (requireValidCurrentPin) {
                if (service.isPinLockedOut) {
                  setDlg(
                    () => errorMsg =
                        'Demasiados intentos. Espera ${service.pinLockoutSeconds} s.',
                  );
                  return;
                }
                if (!service.verifyPin(entered)) {
                  ctl.clear();
                  setDlg(() {
                    if (service.isPinLockedOut) {
                      errorMsg =
                          'Bloqueado por seguridad (${service.pinLockoutSeconds} s).';
                    } else {
                      errorMsg =
                          'PIN incorrecto (${service.remainingPinAttempts} intentos restantes).';
                    }
                  });
                  return;
                }
              }
              Navigator.of(ctx).pop(entered);
            }

            return AlertDialog(
              backgroundColor: AppColors.elevatedSurfaceFor(ctx),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: AppColors.cardBorderFor(ctx)),
              ),
              title: Row(
                children: [
                  Icon(Icons.shield_rounded, color: accent, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        color: heading,
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                      ),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    subtitle,
                    style: TextStyle(color: sub, fontSize: 12.5, height: 1.35),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: ctl,
                    focusNode: focus,
                    autofocus: true,
                    obscureText: true,
                    maxLength: 4,
                    keyboardType: TextInputType.number,
                    onSubmitted: (_) => submit(),
                    style: TextStyle(
                      color: heading,
                      fontSize: 24,
                      letterSpacing: 10,
                      fontWeight: FontWeight.w900,
                    ),
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: '••••',
                      filled: true,
                      fillColor: AppColors.inputSurfaceFor(ctx),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: AppColors.cardBorderFor(ctx),
                        ),
                      ),
                      hintStyle: TextStyle(color: sub.withValues(alpha: 0.45)),
                    ),
                  ),
                  if (errorMsg != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      errorMsg!,
                      style: const TextStyle(
                        color: Colors.redAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Cancelar'),
                ),
                FilledButton(
                  onPressed: submit,
                  child: const Text('Confirmar'),
                ),
              ],
            );
          },
        );
      },
    );

    ctl.dispose();
    focus.dispose();
    return result;
  }
}

/// Pantalla de pausa amigable que bloquea el uso cuando un perfil infantil o
/// juvenil alcanza su **límite diario de pantalla** o entra en su **horario de
/// descanso ("Hora de dormir")**.
class ParentalTimeLockOverlay extends StatelessWidget {
  final VoidCallback? onOpenParentalSettings;

  const ParentalTimeLockOverlay({
    super.key,
    this.onOpenParentalSettings,
  });

  Future<void> _unlockWithParentPin(BuildContext context) async {
    final service = ProfileService.instance;
    String pin = '';
    if (service.hasPin) {
      final entered = await ParentalPinDialog.show(
        context,
        title: 'Desbloquear Control Parental',
        subtitle: 'Ingresa el PIN de los papás para dar tiempo extra o cambiar de perfil.',
        requireValidCurrentPin: true,
      );
      if (entered == null) return;
      pin = entered;
    }

    if (!context.mounted) return;
    final isBedtime = service.isBedtimeActive();
    final isLimit = service.isTimeLimitReached();

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardSurfaceFor(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        final heading = AppColors.contentHeadingFor(ctx);
        final sub = AppColors.contentSubtitleFor(ctx);
        final accent = AppColors.accentFor(ctx);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Opciones para papás',
                  style: TextStyle(
                    color: heading,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Perfil: ${service.activeProfile.name}',
                  style: TextStyle(color: sub, fontSize: 12.5),
                ),
                const SizedBox(height: 16),
                if (isLimit) ...[
                  FilledButton.icon(
                    onPressed: () async {
                      await service.grantExtraTimeMinutes(15, pin: pin);
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                    icon: const Icon(Icons.more_time_rounded),
                    label: const Text('Dar +15 minutos hoy'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await service.grantExtraTimeMinutes(30, pin: pin);
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                    icon: const Icon(Icons.timer_outlined),
                    label: const Text('Dar +30 minutos hoy'),
                  ),
                  const SizedBox(height: 10),
                ],
                if (isBedtime) ...[
                  FilledButton.icon(
                    onPressed: () async {
                      await service.unlockBedtimeForToday(pin: pin);
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                    icon: const Icon(Icons.nights_stay_outlined),
                    label: const Text('Permitir ver hoy (saltar descanso)'),
                  ),
                  const SizedBox(height: 10),
                ],
                OutlinedButton.icon(
                  onPressed: () async {
                    await service.switchProfile('main', pin: pin);
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  },
                  icon: Icon(Icons.switch_account_rounded, color: accent),
                  label: const Text('Cambiar a perfil Principal'),
                ),
                if (onOpenParentalSettings != null) ...[
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      onOpenParentalSettings!.call();
                    },
                    child: const Text('Abrir Control Parental'),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final service = ProfileService.instance;
    final profile = service.activeProfile;
    final policy = profile.policy;
    final isBedtime = service.isBedtimeActive();
    final accent = AppColors.accentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);

    final title = isBedtime ? '¡Hora de descansar!' : 'Tiempo diario completado';
    final detail = isBedtime
        ? 'El perfil ${profile.name} está en horario de descanso (${policy.bedtimeLabel}).'
        : 'El perfil ${profile.name} alcanzó su límite diario de ${policy.dailyLimitMinutes} minutos.';

    return Positioned.fill(
      child: Material(
        color: Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0.97),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 82,
                      height: 82,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: accent.withValues(alpha: 0.4),
                          width: 1.5,
                        ),
                      ),
                      child: Icon(
                        isBedtime
                            ? Icons.bedtime_rounded
                            : Icons.hourglass_bottom_rounded,
                        color: accent,
                        size: 40,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: heading,
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      detail,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: sub,
                        fontSize: 14,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 26),
                    TvFocusable(
                      autofocus: true,
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => _unlockWithParentPin(context),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 14,
                        ),
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.lock_open_rounded,
                              color: AppColors.onAccentFor(context),
                              size: 19,
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                'Desbloquear (Papás)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.onAccentFor(context),
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
