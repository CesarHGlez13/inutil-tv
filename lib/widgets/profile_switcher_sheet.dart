import 'package:flutter/material.dart';

import '../screens/parental_control_screen.dart';
import '../services/profile_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import 'parental_lock_overlay.dart';
import 'tv_focusable.dart';

/// Hoja / diálogo de **Perfiles y Modo Niños con PIN Parental** (TV D-pad + Móvil).
class ProfileSwitcherSheet extends StatefulWidget {
  const ProfileSwitcherSheet({super.key});

  static Future<void> show(BuildContext context) {
    debugPrint(
        '[ProfileSwitcherSheet] show() isTv=${TvModeService.of(context)}');
    final isTv = TvModeService.of(context);
    if (isTv) {
      return showDialog<void>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.78),
        builder: (_) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 48, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520, maxHeight: 540),
            child: const ProfileSwitcherSheet(),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: const ProfileSwitcherSheet(),
      ),
    );
  }

  @override
  State<ProfileSwitcherSheet> createState() => _ProfileSwitcherSheetState();
}

class _ProfileSwitcherSheetState extends State<ProfileSwitcherSheet> {
  final _service = ProfileService.instance;
  String? _error;

  Future<void> _selectProfile(UserProfile profile) async {
    if (profile.id == _service.activeProfile.id) {
      Navigator.of(context).pop();
      return;
    }

    var pin = '';
    if (_service.requiresPinToSwitchTo(profile)) {
      final entered = await ParentalPinDialog.show(
        context,
        title: 'Cambiar de perfil',
        subtitle: 'Ingresa tu PIN parental de 4 dígitos.',
        requireValidCurrentPin: true,
      );
      if (entered == null) return;
      pin = entered;
    }

    final ok = await _service.switchProfile(profile.id, pin: pin);
    if (!mounted) return;
    if (!ok) {
      setState(() => _error = 'PIN incorrecto. Inténtalo de nuevo.');
      return;
    }
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          profile.isKids
              ? 'Modo Niños activado (${profile.name})'
              : 'Perfil activo: ${profile.name}',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _configurePin() async {
    if (_service.hasPin) {
      final current = await _askPinDialog(
        title: 'Desactivar PIN parental',
        subtitle: 'Ingresa tu PIN actual de 4 dígitos para quitarlo.',
      );
      if (current == null) return;
      final ok = await _service.clearPin(current);
      if (!mounted) return;
      setState(() => _error = ok ? null : 'PIN actual incorrecto.');
      return;
    }

    final fresh = await _askPinDialog(
      title: 'Crear PIN parental (4 dígitos)',
      subtitle: 'Se pedirá al salir del Modo Niños hacia perfiles de adultos.',
    );
    if (fresh == null) return;
    final ok = await _service.setPin(fresh);
    if (!mounted) return;
    setState(
        () => _error = ok ? null : 'El PIN debe tener exactamente 4 números.');
  }

  Future<void> _createProfile() async {
    final nameCtl = TextEditingController();
    final nameFocus = TvFocusable.createTextFieldFocusNode(controller: nameCtl);
    var isKids = false;
    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final heading = AppColors.contentHeadingFor(ctx);
        final sub = AppColors.contentSubtitleFor(ctx);
        return StatefulBuilder(
          builder: (ctx, setDlg) => AlertDialog(
            backgroundColor: AppColors.elevatedSurfaceFor(ctx),
            title: Text(
              'Nuevo perfil',
              style: TextStyle(color: heading, fontWeight: FontWeight.w800),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtl,
                  focusNode: nameFocus,
                  style: TextStyle(color: heading),
                  decoration: InputDecoration(
                    hintText: 'Nombre (ej. Sala, Sofía...)',
                    hintStyle: TextStyle(color: sub.withValues(alpha: 0.7)),
                  ),
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: isKids,
                  onChanged: (v) => setDlg(() => isKids = v),
                  title: Text(
                    'Perfil infantil (Modo Niños)',
                    style: TextStyle(color: heading, fontSize: 13.5),
                  ),
                  subtitle: Text(
                    'Oculta terror, crimen y canales +18',
                    style: TextStyle(color: sub, fontSize: 11.5),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Crear'),
              ),
            ],
          ),
        );
      },
    );
    final name = nameCtl.text.trim();
    nameCtl.dispose();
    nameFocus.dispose();
    if (created == true && name.isNotEmpty) {
      await _service.addProfile(
        name: name,
        isKids: isKids,
        colorHex: isKids ? 0xFF34D399 : 0xFFC084FC,
      );
      if (mounted) setState(() {});
    }
  }

  Future<String?> _askPinDialog({
    required String title,
    required String subtitle,
  }) async {
    final ctl = TextEditingController();
    final focus = TvFocusable.createTextFieldFocusNode(controller: ctl);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final heading = AppColors.contentHeadingFor(ctx);
        final sub = AppColors.contentSubtitleFor(ctx);
        return AlertDialog(
          backgroundColor: AppColors.elevatedSurfaceFor(ctx),
          title: Text(
            title,
            style: TextStyle(color: heading, fontWeight: FontWeight.w800),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                subtitle,
                style: TextStyle(color: sub, fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctl,
                focusNode: focus,
                autofocus: true,
                obscureText: true,
                maxLength: 4,
                keyboardType: TextInputType.number,
                onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
                style: TextStyle(
                  color: heading,
                  fontSize: 22,
                  letterSpacing: 8,
                  fontWeight: FontWeight.w800,
                ),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: '••••',
                  hintStyle: TextStyle(color: sub.withValues(alpha: 0.45)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(ctl.text.trim()),
              child: const Text('Confirmar'),
            ),
          ],
        );
      },
    );
    ctl.dispose();
    focus.dispose();
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final isTv = TvModeService.of(context);
    final accent = AppColors.accentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final sheetBg = AppColors.cardSurfaceFor(context);
    final tileBg = AppColors.elevatedSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);

    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final active = _service.activeProfile;
        return SafeArea(
          child: Container(
            margin: isTv
                ? EdgeInsets.zero
                : const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
            decoration: BoxDecoration(
              color: sheetBg,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: border,
                width: 0.9,
              ),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(Icons.family_restroom_rounded,
                          color: accent, size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Perfiles y Control Parental',
                          style: TextStyle(
                            color: heading,
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      TvFocusable(
                        descendantsAreFocusable: false,
                        descendantsAreTraversable: false,
                        borderRadius: BorderRadius.circular(18),
                        onTap: () => Navigator.of(context).pop(),
                        child: SizedBox(
                          width: 36,
                          height: 36,
                          child:
                              Icon(Icons.close_rounded, color: sub, size: 20),
                        ),
                      ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      style: const TextStyle(
                        color: Colors.redAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  for (final p in _service.profiles)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: TvFocusable(
                        autofocus: isTv && p.id == active.id,
                        descendantsAreFocusable: false,
                        descendantsAreTraversable: false,
                        borderRadius: BorderRadius.circular(14),
                        focusColor: accent,
                        onTap: () => _selectProfile(p),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                          decoration: BoxDecoration(
                            color: p.id == active.id
                                ? Color(p.colorHex).withValues(alpha: 0.16)
                                : tileBg,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: p.id == active.id
                                  ? Color(p.colorHex).withValues(alpha: 0.65)
                                  : border,
                            ),
                          ),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 18,
                                backgroundColor:
                                    Color(p.colorHex).withValues(alpha: 0.22),
                                child: Icon(
                                  p.isKids
                                      ? Icons.child_care_rounded
                                      : Icons.person_rounded,
                                  color: Color(p.colorHex),
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      p.name,
                                      style: TextStyle(
                                        color: heading,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    Text(
                                      p.id == _service.lockedDeviceProfileId
                                          ? '${p.policy.compactSummary} · Fijado en este equipo'
                                          : (p.policy.isRestricted
                                              ? p.policy.compactSummary
                                              : 'Catálogo completo'),
                                      style: TextStyle(
                                        color: sub,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (p.id == active.id)
                                Icon(
                                  Icons.check_circle_rounded,
                                  color: Color(p.colorHex),
                                  size: 20,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TvFocusable(
                          descendantsAreFocusable: false,
                          descendantsAreTraversable: false,
                          borderRadius: BorderRadius.circular(12),
                          focusColor: accent,
                          onTap: _configurePin,
                          child: OutlinedButton.icon(
                            onPressed: _configurePin,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: heading,
                              side: BorderSide(color: border),
                            ),
                            icon: Icon(
                              _service.hasPin
                                  ? Icons.lock_rounded
                                  : Icons.lock_open_rounded,
                              size: 17,
                            ),
                            label: Text(
                              _service.hasPin ? 'Quitar PIN' : 'PIN parental',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ),
                      ),
                      if (_service.profiles.length < 4 &&
                          !_service.isRestrictedProfile) ...[
                        const SizedBox(width: 8),
                        Expanded(
                          child: TvFocusable(
                            descendantsAreFocusable: false,
                            descendantsAreTraversable: false,
                            borderRadius: BorderRadius.circular(12),
                            focusColor: accent,
                            onTap: _createProfile,
                            child: FilledButton.icon(
                              onPressed: _createProfile,
                              style: FilledButton.styleFrom(
                                backgroundColor: accent,
                                foregroundColor: AppColors.onAccentFor(context),
                              ),
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const Text(
                                'Añadir perfil',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 10),
                  TvFocusable(
                    descendantsAreFocusable: false,
                    descendantsAreTraversable: false,
                    borderRadius: BorderRadius.circular(12),
                    focusColor: accent,
                    onTap: () {
                      final nav = Navigator.of(context);
                      nav.pop();
                      ParentalControlScreen.open(nav.context);
                    },
                    child: OutlinedButton.icon(
                      onPressed: () {
                        final nav = Navigator.of(context);
                        nav.pop();
                        ParentalControlScreen.open(nav.context);
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: accent,
                        side: BorderSide(color: accent.withValues(alpha: 0.45)),
                      ),
                      icon: const Icon(Icons.admin_panel_settings_rounded,
                          size: 18),
                      label: const Text(
                        'Configurar Control Parental (bloqueos, horarios)',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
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
