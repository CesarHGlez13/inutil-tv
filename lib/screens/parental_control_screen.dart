import 'package:flutter/material.dart';

import '../services/profile_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_ui.dart';
import '../widgets/parental_lock_overlay.dart';
import '../widgets/tv_focusable.dart';

/// Centro blindado de **Control Parental** de Inutix TV (estilo Netflix / Disney+ / YouTube Kids).
///
/// Permite a los papás configurar por cada perfil:
/// - **Nivel de edad** (1 toque): Pequeños (0–7), Niños (8–12), Juvenil (13+) o Sin restricciones.
/// - **Bloqueo granular por apartado:** TV en Vivo, Películas, Series, Anime,
///   Inutix Arcade, Buscador, Descargas y Salas de Cine.
/// - **Límite de tiempo diario** + bonificación rápida (+15 min hoy).
/// - **Horario de descanso ("Hora de dormir")** con horas personalizables.
/// - **Blindaje del dispositivo:** proteger Ajustes con PIN, impedir borrar
///   descargas y **fijar un perfil al abrir la app** en tablets/TVs de niños.
/// - **PIN de 4 dígitos** con protección anti-fuerza-bruta y sincronización en la cuenta.
class ParentalControlScreen extends StatefulWidget {
  final String verifiedPin;
  final String? initialProfileId;

  const ParentalControlScreen({
    super.key,
    this.verifiedPin = '',
    this.initialProfileId,
  });

  /// Abre el centro de Control Parental exigiendo primero el PIN si está activo.
  static Future<void> open(
    BuildContext context, {
    String? initialProfileId,
  }) async {
    final service = ProfileService.instance;
    var pin = '';
    if (service.hasPin) {
      final entered = await ParentalPinDialog.show(
        context,
        title: 'Control Parental',
        subtitle: 'Ingresa tu PIN parental de 4 dígitos para administrar restricciones.',
        requireValidCurrentPin: true,
      );
      if (entered == null) return;
      pin = entered;
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ParentalControlScreen(
          verifiedPin: pin,
          initialProfileId: initialProfileId,
        ),
      ),
    );
  }

  @override
  State<ParentalControlScreen> createState() => _ParentalControlScreenState();
}

class _ParentalControlScreenState extends State<ParentalControlScreen> {
  final _service = ProfileService.instance;
  late String _sessionPin;
  late String _selectedProfileId;

  static const _dailyLimitOptions = <int>[0, 30, 60, 90, 120, 180];
  static const _bedtimeStartOptions = <int>[19, 20, 21, 22, 23];
  static const _bedtimeEndOptions = <int>[6, 7, 8, 9];

  @override
  void initState() {
    super.initState();
    _sessionPin = widget.verifiedPin;
    final profiles = _service.profiles;
    if (widget.initialProfileId != null &&
        profiles.any((p) => p.id == widget.initialProfileId)) {
      _selectedProfileId = widget.initialProfileId!;
    } else {
      final kids = profiles.where((p) => p.isKids).firstOrNull;
      _selectedProfileId = kids?.id ?? profiles.first.id;
    }
  }

  UserProfile get _selectedProfile => _service.profiles.firstWhere(
        (p) => p.id == _selectedProfileId,
        orElse: () => _service.profiles.first,
      );

  Future<bool> _ensureAuthorized() async {
    if (!_service.hasPin) return true;
    if (_sessionPin.length == 4 && _service.verifyPin(_sessionPin)) return true;
    final entered = await ParentalPinDialog.show(
      context,
      title: 'Confirmar PIN Parental',
      subtitle: 'Ingresa tu PIN de 4 dígitos para guardar este cambio.',
      requireValidCurrentPin: true,
    );
    if (entered == null) return false;
    _sessionPin = entered;
    return true;
  }

  Future<void> _savePolicy(ParentalProfilePolicy next) async {
    if (!await _ensureAuthorized()) return;
    final ok = await _service.updateProfilePolicy(
      _selectedProfile.id,
      next,
      pin: _sessionPin,
    );
    if (!mounted || !ok) return;
    setState(() {});
  }

  Future<void> _toggleSection(AppSection section, bool allow) async {
    final cur = _selectedProfile.policy;
    final nextBlocked = Set<AppSection>.from(cur.blockedSections);
    if (allow) {
      nextBlocked.remove(section);
    } else {
      nextBlocked.add(section);
    }
    await _savePolicy(cur.copyWith(blockedSections: nextBlocked));
  }

  Future<void> _toggleDeviceLock(bool lockToSelected) async {
    if (!await _ensureAuthorized()) return;
    if (lockToSelected && !_service.hasPin) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Crea primero un PIN parental de 4 dígitos para fijar este equipo.'),
        ),
      );
      return;
    }
    final targetId = lockToSelected ? _selectedProfile.id : null;
    await _service.setDeviceLockedProfile(targetId, pin: _sessionPin);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          lockToSelected
              ? 'Este equipo abrirá siempre en ${_selectedProfile.name}.'
              : 'Inicio fijo desactivado en este equipo.',
        ),
      ),
    );
    setState(() {});
  }

  Future<void> _createOrChangePin() async {
    if (_service.hasPin) {
      if (!await _ensureAuthorized()) return;
      if (!mounted) return;
      final fresh = await ParentalPinDialog.show(
        context,
        title: 'Nuevo PIN Parental (4 dígitos)',
        subtitle: 'Elige 4 números nuevos para proteger el control parental.',
      );
      if (fresh == null) return;
      final ok = await _service.setPin(fresh);
      if (!mounted) return;
      if (ok) {
        _sessionPin = fresh;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('PIN parental actualizado y sincronizado.')),
        );
      }
      setState(() {});
      return;
    }

    final fresh = await ParentalPinDialog.show(
      context,
      title: 'Crear PIN Parental (4 dígitos)',
      subtitle: 'Bloquea cambios de perfil, Ajustes y desbloqueos en todos tus equipos.',
    );
    if (fresh == null) return;
    final ok = await _service.setPin(fresh);
    if (!mounted) return;
    if (ok) {
      _sessionPin = fresh;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PIN parental activado.')),
      );
    }
    setState(() {});
  }

  Future<void> _removePin() async {
    if (!_service.hasPin) return;
    if (!await _ensureAuthorized()) return;
    await _service.setDeviceLockedProfile(null, pin: _sessionPin);
    final ok = await _service.clearPin(_sessionPin);
    if (!mounted) return;
    if (ok) {
      _sessionPin = '';
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PIN parental desactivado.')),
      );
    }
    setState(() {});
  }

  Future<void> _createChildProfile() async {
    if (!await _ensureAuthorized()) return;
    if (!mounted) return;
    final ctl = TextEditingController();
    final focus = TvFocusable.createTextFieldFocusNode(controller: ctl);
    var tier = ParentalMaturityTier.kids;

    final created = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final heading = AppColors.contentHeadingFor(ctx);
        final sub = AppColors.contentSubtitleFor(ctx);
        return StatefulBuilder(
          builder: (ctx, setDlg) => AlertDialog(
            backgroundColor: AppColors.elevatedSurfaceFor(ctx),
            title: Text(
              'Nuevo perfil protegido',
              style: TextStyle(color: heading, fontWeight: FontWeight.w800),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: ctl,
                  focusNode: focus,
                  style: TextStyle(color: heading),
                  decoration: InputDecoration(
                    hintText: 'Nombre (ej. Mateo, Sofía...)',
                    hintStyle: TextStyle(color: sub.withValues(alpha: 0.7)),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Nivel inicial:',
                  style: TextStyle(
                    color: sub,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in [
                      ParentalMaturityTier.littleKids,
                      ParentalMaturityTier.kids,
                      ParentalMaturityTier.teen,
                    ])
                      ChoiceChip(
                        label: Text(t.shortLabel),
                        selected: tier == t,
                        onSelected: (_) => setDlg(() => tier = t),
                      ),
                  ],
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

    final name = ctl.text.trim();
    ctl.dispose();
    focus.dispose();
    if (created == true && name.isNotEmpty) {
      final policy = ParentalProfilePolicy.presetFor(tier);
      final ok = await _service.addProfile(
        name: name,
        isKids: policy.isKidsTier,
        colorHex: tier == ParentalMaturityTier.teen ? 0xFFF59E0B : 0xFF34D399,
        policy: policy,
        pin: _sessionPin,
      );
      if (ok && mounted) {
        setState(() {
          _selectedProfileId = _service.profiles.last.id;
        });
      }
    }
  }

  String _limitChipLabel(int minutes) {
    if (minutes <= 0) return 'Sin límite';
    if (minutes < 60) return '$minutes min';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return m == 0 ? '$h h' : '${h}h ${m}m';
  }

  IconData _sectionIcon(AppSection s) => switch (s) {
        AppSection.liveTv => Icons.live_tv_rounded,
        AppSection.movies => Icons.movie_outlined,
        AppSection.series => Icons.tv_rounded,
        AppSection.anime => Icons.auto_awesome_rounded,
        AppSection.arcade => Icons.sports_esports_rounded,
        AppSection.search => Icons.search_rounded,
        AppSection.downloads => Icons.download_done_rounded,
        AppSection.watchParty => Icons.groups_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = AppColors.accentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final cardBg = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);

    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final prof = _selectedProfile;
        final policy = prof.policy;
        final isLockedOnDevice = _service.lockedDeviceProfileId == prof.id;
        final usedMin = _service.usedMinutesToday(profileId: prof.id);
        final remMin = _service.remainingMinutesToday(profileId: prof.id);

        return Scaffold(
          backgroundColor: theme.scaffoldBackgroundColor,
          appBar: AppBar(
            backgroundColor: theme.scaffoldBackgroundColor,
            title: Text(
              'Control Parental',
              style: appTabTitleStyle(context).copyWith(fontSize: 20),
            ),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            children: [
              // 1. Estado del PIN Parental y sincronización en cuenta
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: _service.hasPin
                        ? const Color(0xFF18C75A).withValues(alpha: 0.45)
                        : Colors.amber.withValues(alpha: 0.5),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          _service.hasPin
                              ? Icons.verified_user_rounded
                              : Icons.warning_amber_rounded,
                          color: _service.hasPin
                              ? const Color(0xFF18C75A)
                              : Colors.amber,
                          size: 24,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _service.hasPin
                                    ? 'PIN Parental blindado activo'
                                    : 'Crea un PIN Parental de 4 dígitos',
                                style: TextStyle(
                                  color: heading,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _service.hasPin
                                    ? 'Hash SHA-256 · Bloqueo anti-intentos · Sincronizado en tu cuenta'
                                    : 'Sin PIN, cualquiera puede cambiar de perfil o entrar a Ajustes.',
                                style: TextStyle(color: sub, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: _createOrChangePin,
                          icon: Icon(
                            _service.hasPin
                                ? Icons.password_rounded
                                : Icons.lock_rounded,
                            size: 17,
                          ),
                          label: Text(
                            _service.hasPin ? 'Cambiar PIN' : 'Crear PIN',
                          ),
                        ),
                        if (_service.hasPin)
                          OutlinedButton(
                            onPressed: _removePin,
                            child: const Text('Desactivar PIN'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              // 2. Selector de perfil a configurar
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Perfil a configurar',
                      style: TextStyle(
                        color: heading,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  if (_service.profiles.length < 4)
                    TextButton.icon(
                      onPressed: _createChildProfile,
                      icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
                      label: const Text('Nuevo hijo'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in _service.profiles)
                    ChoiceChip(
                      selected: p.id == prof.id,
                      avatar: Icon(
                        p.isKids
                            ? Icons.child_care_rounded
                            : Icons.person_rounded,
                        size: 16,
                      ),
                      label: Text(p.name),
                      onSelected: (_) =>
                          setState(() => _selectedProfileId = p.id),
                    ),
                ],
              ),

              const SizedBox(height: 18),

              // 3. Nivel de madurez (presets de 1 toque)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Nivel de edad y contenido',
                      style: TextStyle(
                        color: heading,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      policy.maturity.description,
                      style: TextStyle(color: sub, fontSize: 12.5),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final tier in ParentalMaturityTier.values)
                          ChoiceChip(
                            label: Text(tier.label),
                            selected: policy.maturity == tier,
                            onSelected: (_) => _savePolicy(
                              ParentalProfilePolicy.presetFor(tier),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // 4. Bloqueo granular por apartado
              Material(
                color: cardBg,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(color: border),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Apartados permitidos para ${prof.name}',
                        style: TextStyle(
                          color: heading,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Los apartados desactivados desaparecen por completo de la barra e Inicio.',
                        style: TextStyle(color: sub, fontSize: 12),
                      ),
                      const SizedBox(height: 8),
                      for (final section in AppSection.values)
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          secondary: Icon(
                            _sectionIcon(section),
                            color: policy.blockedSections.contains(section)
                                ? sub.withValues(alpha: 0.45)
                                : accent,
                            size: 20,
                          ),
                          title: Text(
                            section.label,
                            style: TextStyle(
                              color: heading,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            policy.blockedSections.contains(section)
                                ? 'Bloqueado'
                                : 'Permitido',
                            style: TextStyle(
                              color: policy.blockedSections.contains(section)
                                  ? Colors.redAccent
                                  : const Color(0xFF18C75A),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          value: !policy.blockedSections.contains(section),
                          onChanged: (allow) => _toggleSection(section, allow),
                        ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 16),

              // 5. Límite diario y Horario de descanso ("Hora de dormir")
              Material(
                color: cardBg,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(color: border),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Límite diario de pantalla',
                        style: TextStyle(
                          color: heading,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        policy.dailyLimitMinutes > 0
                            ? 'Usado hoy: $usedMin min · Restan: ${remMin ?? 0} min'
                            : 'Sin límite diario configurado.',
                        style: TextStyle(color: sub, fontSize: 12.5),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final mins in _dailyLimitOptions)
                            ChoiceChip(
                              label: Text(_limitChipLabel(mins)),
                              selected: policy.dailyLimitMinutes == mins,
                              onSelected: (_) => _savePolicy(
                                policy.copyWith(dailyLimitMinutes: mins),
                              ),
                            ),
                        ],
                      ),
                      if (policy.dailyLimitMinutes > 0) ...[
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: () async {
                            final messenger = ScaffoldMessenger.of(context);
                            if (!await _ensureAuthorized()) return;
                            await _service.grantExtraTimeMinutes(
                              15,
                              profileId: prof.id,
                              pin: _sessionPin,
                            );
                            if (!mounted) return;
                            messenger.showSnackBar(
                              SnackBar(
                                content: Text(
                                  '+15 min extra otorgados a ${prof.name} hoy.',
                                ),
                              ),
                            );
                          },
                          icon: const Icon(Icons.more_time_rounded, size: 17),
                          label: const Text('Dar +15 min extra hoy'),
                        ),
                      ],
                      Divider(color: border, height: 26),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          'Horario de descanso (Hora de dormir)',
                          style: TextStyle(
                            color: heading,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Text(
                          policy.bedtimeEnabled
                              ? 'Bloqueado de ${policy.bedtimeLabel}'
                              : 'Desactivado',
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                        value: policy.bedtimeEnabled,
                        onChanged: (v) =>
                            _savePolicy(policy.copyWith(bedtimeEnabled: v)),
                      ),
                      if (policy.bedtimeEnabled) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Inicio del descanso:',
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          children: [
                            for (final h in _bedtimeStartOptions)
                              ChoiceChip(
                                label:
                                    Text('${h.toString().padLeft(2, '0')}:00'),
                                selected: policy.bedtimeStartHour == h,
                                onSelected: (_) => _savePolicy(
                                  policy.copyWith(bedtimeStartHour: h),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Fin del descanso:',
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          children: [
                            for (final h in _bedtimeEndOptions)
                              ChoiceChip(
                                label:
                                    Text('${h.toString().padLeft(2, '0')}:00'),
                                selected: policy.bedtimeEndHour == h,
                                onSelected: (_) => _savePolicy(
                                  policy.copyWith(bedtimeEndHour: h),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 16),

              // 6. Blindaje del equipo
              Material(
                color: cardBg,
                clipBehavior: Clip.antiAlias,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(color: border),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Blindaje de seguridad',
                        style: TextStyle(
                          color: heading,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          'Proteger Ajustes con PIN',
                          style: TextStyle(color: heading, fontSize: 14),
                        ),
                        subtitle: Text(
                          'Pide PIN parental antes de entrar a Ajustes desde ${prof.name}.',
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                        value: policy.blockSettings,
                        onChanged: (v) =>
                            _savePolicy(policy.copyWith(blockSettings: v)),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          'Impedir borrar descargas',
                          style: TextStyle(color: heading, fontSize: 14),
                        ),
                        subtitle: Text(
                          'Permite reproducir descargas aptas sin poder eliminar la biblioteca.',
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                        value: policy.blockDownloadsEdit,
                        onChanged: (v) =>
                            _savePolicy(policy.copyWith(blockDownloadsEdit: v)),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          'Ocultar sección de adultos (+18)',
                          style: TextStyle(color: heading, fontSize: 14),
                        ),
                        subtitle: Text(
                          'Quita la Bóveda Privada para ${prof.name}: sin atajos, sin PIN y sin pistas de acceso.',
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                        value: policy.hideAdultZone,
                        onChanged: (v) =>
                            _savePolicy(policy.copyWith(hideAdultZone: v)),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          'Fijar ${prof.name} al abrir en este equipo',
                          style: TextStyle(
                            color: heading,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Text(
                          'Solo en este dispositivo (ideal para tablet o TV del cuarto de los niños). Siempre abrirá en ${prof.name}.',
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                        value: isLockedOnDevice,
                        onChanged: _toggleDeviceLock,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
