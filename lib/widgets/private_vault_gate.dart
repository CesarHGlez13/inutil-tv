import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../screens/adult_zone_screen.dart';
import '../services/profile_service.dart';
import '../theme/app_colors.dart';
import '../theme/inutil_icons.dart';
import 'tv_focusable.dart';

/// Puerta de acceso con PIN a la Bóveda Privada (+18).
///
/// - En Perfil Niños (`ProfileService.instance.isKidsMode`) NO hace nada: ni
///   abre diálogos ni muestra pistas.
/// - Jamás deja la bóveda abierta en Inicio ni en Ajustes: siempre exige el
///   PIN de 4 dígitos para entrar.
class PrivateVaultGate {
  const PrivateVaultGate._();

  static Future<void> open(BuildContext context) async {
    final ps = ProfileService.instance;
    await ps.refreshAdultZoneServerFlag();
    if (!context.mounted || !ps.isAdultZoneAllowed) return;

    HapticFeedback.mediumImpact();
    final granted = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _PrivateVaultPinDialog(isSetup: !ps.hasPrivateVaultPin),
    );
    if (granted != true || !context.mounted || !ps.isAdultZoneAllowed) return;

    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const AdultZoneScreen()),
    );
  }

  /// Diálogo para cambiar el PIN actual desde dentro de la Bóveda Privada.
  static Future<bool> showChangePinDialog(BuildContext context) async {
    final ps = ProfileService.instance;
    await ps.refreshAdultZoneServerFlag();
    if (!context.mounted || !ps.isAdultZoneAllowed) return false;
    final changed = await showDialog<bool>(
      context: context,
      builder: (ctx) => const _ChangeVaultPinDialog(),
    );
    return changed == true;
  }
}

class _PrivateVaultPinDialog extends StatefulWidget {
  final bool isSetup;
  const _PrivateVaultPinDialog({required this.isSetup});

  @override
  State<_PrivateVaultPinDialog> createState() => _PrivateVaultPinDialogState();
}

class _PrivateVaultPinDialogState extends State<_PrivateVaultPinDialog> {
  final _pinCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  bool _ageConfirmed = false;
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _pinCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final ps = ProfileService.instance;
    if (ps.isKidsMode) {
      if (mounted) Navigator.of(context).pop(false);
      return;
    }

    final pin = _pinCtrl.text.trim();
    if (!RegExp(r'^\d{4}$').hasMatch(pin)) {
      setState(() => _error = 'Ingresa un PIN numérico de 4 dígitos.');
      return;
    }

    if (widget.isSetup) {
      if (!_ageConfirmed) {
        setState(() =>
            _error = 'Confirma que eres mayor de 18 años para continuar.');
        return;
      }
      if (_confirmCtrl.text.trim() != pin) {
        setState(() => _error = 'Los PIN no coinciden.');
        return;
      }
      setState(() {
        _busy = true;
        _error = null;
      });
      final ok = await ps.setPrivateVaultPin(pin);
      if (!mounted) return;
      Navigator.of(context).pop(ok);
      return;
    }

    if (!ps.verifyPrivateVaultPin(pin)) {
      HapticFeedback.heavyImpact();
      setState(() {
        _error = 'PIN incorrecto.';
        _pinCtrl.clear();
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final cardSurface = AppColors.cardSurfaceFor(context);
    final inputSurface = AppColors.inputSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final radius = AppColors.cardRadiusFor(context);

    return Dialog(
      backgroundColor: cardSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: border, width: 1),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Center(
                        child: InutilIcon(
                          InutilGlyph.lock,
                          size: 20,
                          color: accent,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.isSetup
                                ? 'Configurar Bóveda Privada'
                                : 'Bóveda Privada',
                            style: TextStyle(
                              color: heading,
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.isSetup
                                ? 'Acceso protegido con PIN (+18)'
                                : 'Ingresa tu PIN de 4 dígitos',
                            style: TextStyle(
                              color: subtitle,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                if (_error != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.liveRed.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: AppColors.liveRed.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      _error!,
                      style: const TextStyle(
                        color: AppColors.liveRed,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _pinCtrl,
                  autofocus: true,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  maxLength: 4,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: heading,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 12,
                  ),
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                    hintText: '• • • •',
                    hintStyle: TextStyle(
                      color: subtitle.withValues(alpha: 0.5),
                      letterSpacing: 10,
                    ),
                    labelText: widget.isSetup ? 'Nuevo PIN (4 dígitos)' : 'PIN',
                    labelStyle: TextStyle(color: subtitle, fontSize: 13),
                    counterText: '',
                    filled: true,
                    fillColor: inputSurface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: accent, width: 1.5),
                    ),
                  ),
                  onSubmitted: (_) {
                    if (!widget.isSetup) _submit();
                  },
                ),
                if (widget.isSetup) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _confirmCtrl,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    maxLength: 4,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: heading,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 12,
                    ),
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: InputDecoration(
                      hintText: '• • • •',
                      hintStyle: TextStyle(
                        color: subtitle.withValues(alpha: 0.5),
                        letterSpacing: 10,
                      ),
                      labelText: 'Confirmar PIN',
                      labelStyle: TextStyle(color: subtitle, fontSize: 13),
                      counterText: '',
                      filled: true,
                      fillColor: inputSurface,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: accent, width: 1.5),
                      ),
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
                  const SizedBox(height: 10),
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () =>
                        setState(() => _ageConfirmed = !_ageConfirmed),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Checkbox(
                            value: _ageConfirmed,
                            activeColor: accent,
                            checkColor: AppColors.onAccentFor(context),
                            onChanged: (v) =>
                                setState(() => _ageConfirmed = v ?? false),
                          ),
                          Expanded(
                            child: Text(
                              'Confirmo que soy mayor de 18 años. Este espacio es privado y nunca guarda historial en Inicio.',
                              style: TextStyle(
                                color: subtitle,
                                fontSize: 12,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TvFocusable(
                      borderRadius: BorderRadius.circular(12),
                      onTap: _busy
                          ? null
                          : () => Navigator.of(context).pop(false),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Text(
                          'Cancelar',
                          style: TextStyle(
                            color: subtitle,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TvFocusable(
                      borderRadius: BorderRadius.circular(12),
                      onTap: _busy ? null : _submit,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          widget.isSetup ? 'Activar y entrar' : 'Entrar',
                          style: TextStyle(
                            color: AppColors.onAccentFor(context),
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChangeVaultPinDialog extends StatefulWidget {
  const _ChangeVaultPinDialog();

  @override
  State<_ChangeVaultPinDialog> createState() => _ChangeVaultPinDialogState();
}

class _ChangeVaultPinDialogState extends State<_ChangeVaultPinDialog> {
  final _oldCtrl = TextEditingController();
  final _newCtrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _oldCtrl.dispose();
    _newCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final oldPin = _oldCtrl.text.trim();
    final newPin = _newCtrl.text.trim();
    if (!RegExp(r'^\d{4}$').hasMatch(newPin)) {
      setState(() => _error = 'El nuevo PIN debe tener 4 dígitos.');
      return;
    }
    final ok = await ProfileService.instance
        .changePrivateVaultPin(oldPin, newPin);
    if (!mounted) return;
    if (!ok) {
      setState(() => _error = 'El PIN actual no es correcto.');
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final subtitle = AppColors.contentSubtitleFor(context);
    final cardSurface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);

    return AlertDialog(
      backgroundColor: cardSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppColors.cardRadiusFor(context)),
        side: BorderSide(color: border),
      ),
      title: Text(
        'Cambiar PIN de Bóveda',
        style: TextStyle(
          color: heading,
          fontWeight: FontWeight.w800,
          fontSize: 17,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_error != null) ...[
            Text(
              _error!,
              style: const TextStyle(color: AppColors.liveRed, fontSize: 12),
            ),
            const SizedBox(height: 10),
          ],
          TextField(
            controller: _oldCtrl,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 4,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: TextStyle(color: heading),
            decoration: InputDecoration(
              labelText: 'PIN actual',
              labelStyle: TextStyle(color: subtitle),
              counterText: '',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _newCtrl,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 4,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: TextStyle(color: heading),
            decoration: InputDecoration(
              labelText: 'Nuevo PIN (4 dígitos)',
              labelStyle: TextStyle(color: subtitle),
              counterText: '',
            ),
            onSubmitted: (_) => _save(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text('Cancelar', style: TextStyle(color: subtitle)),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: AppColors.onAccentFor(context),
          ),
          onPressed: _save,
          child: const Text('Guardar'),
        ),
      ],
    );
  }
}
