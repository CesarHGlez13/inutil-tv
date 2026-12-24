import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/arcade_native_retro_service.dart';
import '../theme/app_colors.dart';
import 'arcade_touch_gamepad.dart';

/// Alcance donde se guarda el perfil de controles.
enum ArcadeControlProfileScope {
  console('console', 'Esta consola'),
  game('game', 'Solo este juego'),
  global('global', 'Global');

  final String id;
  final String label;
  const ArcadeControlProfileScope(this.id, this.label);
}

/// Centro Pro de Personalización de Controles, Remapeo (Táctil + Bluetooth/USB),
/// Video y 5 Ranuras de Guardado para Inutix Arcade.
class ArcadeControlsStudioSheet extends StatefulWidget {
  final String consoleId;
  final String consoleShortName;
  final String gameTitle;
  final String saveBasePath;
  final bool landscape;
  final bool isNativeActive;
  final ArcadeControlConfig initialConfig;
  final ArcadeControlProfileScope initialScope;
  final bool useAnalogStick;
  final bool crtFilter;
  final int activeSaveSlot;
  final ArcadeNativeRetroService nativeRetro;
  final ValueChanged<ArcadeControlConfig> onConfigChanged;
  final ValueChanged<ArcadeControlProfileScope> onScopeChanged;
  final ValueChanged<bool> onUseAnalogChanged;
  final ValueChanged<bool> onCrtChanged;
  final ValueChanged<int> onSaveSlotSelected;
  final Future<void> Function(int slot) onSaveToSlot;
  final Future<void> Function(int slot) onLoadFromSlot;
  final VoidCallback onOpenVisualEditor;
  final VoidCallback onResetAll;

  const ArcadeControlsStudioSheet({
    super.key,
    required this.consoleId,
    required this.consoleShortName,
    required this.gameTitle,
    required this.saveBasePath,
    required this.landscape,
    required this.isNativeActive,
    required this.initialConfig,
    required this.initialScope,
    required this.useAnalogStick,
    required this.crtFilter,
    required this.activeSaveSlot,
    required this.nativeRetro,
    required this.onConfigChanged,
    required this.onScopeChanged,
    required this.onUseAnalogChanged,
    required this.onCrtChanged,
    required this.onSaveSlotSelected,
    required this.onSaveToSlot,
    required this.onLoadFromSlot,
    required this.onOpenVisualEditor,
    required this.onResetAll,
  });

  @override
  State<ArcadeControlsStudioSheet> createState() =>
      _ArcadeControlsStudioSheetState();
}

class _ArcadeControlsStudioSheetState extends State<ArcadeControlsStudioSheet> {
  static const List<(int, String)> _retroActions = [
    (8, 'A / ○'),
    (0, 'B / ×'),
    (9, 'X / △'),
    (1, 'Y / □'),
    (10, 'L / L1'),
    (11, 'R / R1'),
    (12, 'L2 / Z'),
    (13, 'R2'),
    (2, 'SELECT / FICHA'),
    (3, 'START'),
    (4, 'Arriba'),
    (5, 'Abajo'),
    (6, 'Izquierda'),
    (7, 'Derecha'),
    (14, 'L3'),
    (15, 'R3'),
  ];

  static const List<(String, List<int>)> _macroPresets = [
    ('A+B', [8, 0]),
    ('X+Y', [9, 1]),
    ('L+R', [10, 11]),
    ('A+B+Y', [8, 0, 1]),
    ('A+X', [8, 9]),
    ('B+Y', [0, 1]),
  ];

  int _tab = 0; // 0 = Diseño, 1 = Botones / Remap, 2 = Video y Guardado
  late ArcadeControlConfig _cfg;
  late ArcadeControlProfileScope _scope;
  late bool _useAnalog;
  late bool _crt;
  late int _activeSlot;
  int? _capturingHwBit;
  Map<int, DateTime?> _slotTimestamps = {};

  @override
  void initState() {
    super.initState();
    _cfg = widget.initialConfig;
    _scope = widget.initialScope;
    _useAnalog = widget.useAnalogStick;
    _crt = widget.crtFilter;
    _activeSlot = widget.activeSaveSlot;
    _refreshSlotInfo();
  }

  @override
  void dispose() {
    if (_capturingHwBit != null) {
      widget.nativeRetro.cancelHardwareKeyCapture();
    }
    super.dispose();
  }

  String _slotFilePath(int s) => s == 1
      ? '${widget.saveBasePath}.native'
      : '${widget.saveBasePath}.slot$s.native';

  Future<void> _refreshSlotInfo() async {
    final map = <int, DateTime?>{};
    for (var s = 1; s <= 5; s++) {
      final path = _slotFilePath(s);
      final f = File(path);
      if (await f.exists()) {
        map[s] = (await f.stat()).modified;
      } else {
        map[s] = null;
      }
      final thumb = File('$path.jpg');
      if (await thumb.exists()) {
        await FileImage(thumb).evict();
      }
    }
    if (mounted) setState(() => _slotTimestamps = map);
  }

  void _apply(ArcadeControlConfig next) {
    setState(() => _cfg = next);
    widget.onConfigChanged(next);
  }

  String _actionName(int bit) {
    for (final a in _retroActions) {
      if (a.$1 == bit) return a.$2;
    }
    return 'Botón $bit';
  }

  String? _hwLabelForBit(int bit) {
    for (final e in _cfg.hwKeyMap.entries) {
      if (e.value == bit) {
        return _cfg.hwKeyLabels[e.key] ?? 'Key ${e.key}';
      }
    }
    return null;
  }

  Future<void> _startCaptureHwKey(int bit) async {
    HapticFeedback.selectionClick();
    setState(() => _capturingHwBit = bit);
    final res = await widget.nativeRetro.captureNextHardwareKey();
    if (!mounted) return;
    setState(() => _capturingHwBit = null);
    if (res == null) return;
    final keyCode = (res['keyCode'] as int?) ?? 0;
    final label = (res['label'] ?? 'Key $keyCode').toString();
    if (keyCode <= 0) return;

    final nextMap = Map<int, int>.from(_cfg.hwKeyMap)
      ..removeWhere((_, v) => v == bit)
      ..[keyCode] = bit;
    final nextLabels = Map<int, String>.from(_cfg.hwKeyLabels)
      ..[keyCode] = label;
    _apply(_cfg.copyWith(hwKeyMap: nextMap, hwKeyLabels: nextLabels));
  }

  Future<void> _pickTouchAction(String buttonKey, int currentIdx) async {
    final accent = AppColors.accentFor(context);
    final picked = await showDialog<int>(
      context: context,
      builder: (dCtx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF141722),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          title: Text(
            'Asignar botón «$buttonKey»',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          content: SizedBox(
            width: 300,
            height: 300,
            child: ListView(
              children: [
                for (final a in _retroActions.take(10))
                  ListTile(
                    dense: true,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    selected: a.$1 == currentIdx,
                    selectedTileColor: accent.withValues(alpha: 0.18),
                    title: Text(
                      a.$2,
                      style: TextStyle(
                        color: a.$1 == currentIdx
                            ? Colors.white
                            : const Color(0xFFCBD5E1),
                        fontWeight: a.$1 == currentIdx
                            ? FontWeight.w800
                            : FontWeight.w500,
                      ),
                    ),
                    trailing: a.$1 == currentIdx
                        ? Icon(Icons.check_rounded, color: accent, size: 18)
                        : null,
                    onTap: () => Navigator.of(dCtx).pop(a.$1),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null) return;
    final nextRemap = Map<String, int>.from(_cfg.touchButtonRemap)
      ..[buttonKey] = picked;
    _apply(_cfg.copyWith(touchButtonRemap: nextRemap));
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final onAccent =
        accent.computeLuminance() > 0.55 ? Colors.black : Colors.white;
    final maxH = MediaQuery.sizeOf(context).height * 0.88;

    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: BoxDecoration(
        color: const Color(0xF711131B),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.24),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 10, 10, 6),
              child: Row(
                children: [
                  Icon(Icons.tune_rounded, color: accent, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Centro de Controles Pro',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          '${widget.consoleShortName} · ${widget.gameTitle}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF94A3B8),
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      setState(() => _cfg = const ArcadeControlConfig());
                      widget.onResetAll();
                    },
                    child: const Text(
                      'Restablecer',
                      style: TextStyle(
                        color: Color(0xFF94A3B8),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // ── Pestañas: Diseño · Botones / Remap · Video y Guardado ──────
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    for (final entry in const [
                      (0, Icons.dashboard_customize_rounded, 'Diseño'),
                      (1, Icons.sports_esports_rounded, 'Botones / Remap'),
                      (2, Icons.display_settings_rounded, 'Video y Guardado'),
                    ])
                      Expanded(
                        child: GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _tab = entry.$1);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              color: _tab == entry.$1
                                  ? accent
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  entry.$2,
                                  size: 14,
                                  color: _tab == entry.$1
                                      ? onAccent
                                      : const Color(0xFFCBD5E1),
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    entry.$3,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: _tab == entry.$1
                                          ? onAccent
                                          : const Color(0xFFCBD5E1),
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),

            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 2, 18, 20),
                child: _tab == 0
                    ? _buildLayoutTab(accent, onAccent)
                    : (_tab == 1
                        ? _buildRemapTab(accent, onAccent)
                        : _buildVideoSaveTab(accent, onAccent)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 6),
        child: Text(
          text,
          style: const TextStyle(
            color: Color(0xFF94A3B8),
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
        ),
      );

  Widget _pill({
    required String label,
    required bool active,
    required Color accent,
    required Color onAccent,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(
          color: active ? accent : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active ? accent : Colors.white.withValues(alpha: 0.14),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? onAccent : const Color(0xFFD0D5E0),
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _sliderRow({
    required String title,
    required String valueText,
    required double value,
    required double min,
    required double max,
    required Color accent,
    required ValueChanged<double> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              valueText,
              style: TextStyle(
                color: accent,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: accent,
            inactiveTrackColor: Colors.white.withValues(alpha: 0.14),
            thumbColor: Colors.white,
            overlayColor: accent.withValues(alpha: 0.18),
            trackHeight: 3.5,
          ),
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }

  Widget _switchRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required Color accent,
    required Color onAccent,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(icon, size: 18, color: accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: Color(0xFF8F96A3),
                    fontSize: 11.2,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: onAccent,
            activeTrackColor: accent,
            onChanged: (v) {
              HapticFeedback.selectionClick();
              onChanged(v);
            },
          ),
        ],
      ),
    );
  }

  // ── TAB 0: DISEÑO ──────────────────────────────────────────────────────────
  Widget _buildLayoutTab(Color accent, Color onAccent) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: onAccent,
              padding: const EdgeInsets.symmetric(vertical: 11),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: () {
              Navigator.of(context).pop();
              widget.onOpenVisualEditor();
            },
            icon: const Icon(Icons.open_with_rounded, size: 18),
            label: const Text(
              'Editor libre botón por botón (Mover · Escalar · Ocultar)',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
            ),
          ),
        ),
        if (_cfg.hiddenElements.isNotEmpty) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: _pill(
              label:
                  'Mostrar ${_cfg.hiddenElements.length} botón(es) oculto(s)',
              active: false,
              accent: accent,
              onAccent: onAccent,
              onTap: () => _apply(_cfg.copyWith(hiddenElements: const {})),
            ),
          ),
        ],

        _sectionLabel('Guardar perfil para'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final sc in ArcadeControlProfileScope.values)
              _pill(
                label: sc == ArcadeControlProfileScope.console
                    ? 'Consola (${widget.consoleShortName})'
                    : sc.label,
                active: _scope == sc,
                accent: accent,
                onAccent: onAccent,
                onTap: () {
                  setState(() => _scope = sc);
                  widget.onScopeChanged(sc);
                },
              ),
          ],
        ),

        _sectionLabel('Diseños rápidos'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _pill(
              label: 'Estándar',
              active: !_cfg.leftHanded &&
                  (_cfg.padScale - 1.0).abs() < 0.05 &&
                  !_cfg.hasCustomOffsets,
              accent: accent,
              onAccent: onAccent,
              onTap: () => _apply(
                ArcadeControlConfig.standard.copyWith(
                  arcadeLayout: _cfg.arcadeLayout,
                  aspectMode: _cfg.aspectMode,
                  hapticLevel: _cfg.hapticLevel,
                  hwKeyMap: _cfg.hwKeyMap,
                  hwKeyLabels: _cfg.hwKeyLabels,
                ),
              ),
            ),
            _pill(
              label: 'Compacto',
              active: (_cfg.padScale - 0.85).abs() < 0.05,
              accent: accent,
              onAccent: onAccent,
              onTap: () => _apply(
                _cfg.copyWith(padScale: 0.85, faceScale: 0.85, opacity: 0.62),
              ),
            ),
            _pill(
              label: 'Dedos grandes',
              active: (_cfg.padScale - 1.22).abs() < 0.05,
              accent: accent,
              onAccent: onAccent,
              onTap: () => _apply(
                _cfg.copyWith(padScale: 1.22, faceScale: 1.22, opacity: 0.84),
              ),
            ),
            _pill(
              label: 'Modo Zurdo',
              active: _cfg.leftHanded,
              accent: accent,
              onAccent: onAccent,
              onTap: () => _apply(_cfg.copyWith(leftHanded: !_cfg.leftHanded)),
            ),
          ],
        ),

        _sectionLabel('Dirección (Cruceta / Stick)'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _pill(
              label: 'D-Pad 8 Dir.',
              active: !_useAnalog && !_cfg.showBothDpadAndStick,
              accent: accent,
              onAccent: onAccent,
              onTap: () {
                setState(() => _useAnalog = false);
                widget.onUseAnalogChanged(false);
                _apply(_cfg.copyWith(showBothDpadAndStick: false));
              },
            ),
            _pill(
              label: 'Stick Analógico',
              active: _useAnalog && !_cfg.showBothDpadAndStick,
              accent: accent,
              onAccent: onAccent,
              onTap: () {
                setState(() => _useAnalog = true);
                widget.onUseAnalogChanged(true);
                _apply(_cfg.copyWith(showBothDpadAndStick: false));
              },
            ),
            _pill(
              label: 'D-Pad + Stick juntos',
              active: _cfg.showBothDpadAndStick,
              accent: accent,
              onAccent: onAccent,
              onTap: () => _apply(
                _cfg.copyWith(showBothDpadAndStick: !_cfg.showBothDpadAndStick),
              ),
            ),
          ],
        ),

        if (widget.consoleId == 'arcade') ...[
          _sectionLabel('Botones de Maquinitas'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _pill(
                label: 'Capcom 6 Botones (LP/MP/HP · LK/MK/HK)',
                active: _cfg.arcadeLayout == 'capcom6',
                accent: accent,
                onAccent: onAccent,
                onTap: () => _apply(_cfg.copyWith(arcadeLayout: 'capcom6')),
              ),
              _pill(
                label: 'Neo Geo 4 Botones (A · B · C · D)',
                active: _cfg.arcadeLayout == 'neogeo',
                accent: accent,
                onAccent: onAccent,
                onTap: () => _apply(_cfg.copyWith(arcadeLayout: 'neogeo')),
              ),
            ],
          ),
        ],

        const SizedBox(height: 10),
        _sliderRow(
          title: 'Tamaño D-Pad / Stick',
          valueText: '${(_cfg.padScale * 100).round()}%',
          value: _cfg.padScale,
          min: 0.75,
          max: 1.35,
          accent: accent,
          onChanged: (v) => _apply(_cfg.copyWith(padScale: v)),
        ),
        _sliderRow(
          title: 'Tamaño Botones de Acción',
          valueText: '${(_cfg.faceScale * 100).round()}%',
          value: _cfg.faceScale,
          min: 0.75,
          max: 1.35,
          accent: accent,
          onChanged: (v) => _apply(_cfg.copyWith(faceScale: v)),
        ),
        _sliderRow(
          title: 'Separación entre botones',
          valueText: '${(_cfg.buttonSpacing * 100).round()}%',
          value: _cfg.buttonSpacing,
          min: 0.78,
          max: 1.35,
          accent: accent,
          onChanged: (v) => _apply(_cfg.copyWith(buttonSpacing: v)),
        ),
        _sliderRow(
          title: 'Transparencia / Opacidad',
          valueText: '${(_cfg.opacity * 100).round()}%',
          value: _cfg.opacity,
          min: 0.18,
          max: 1.0,
          accent: accent,
          onChanged: (v) => _apply(_cfg.copyWith(opacity: v)),
        ),
        _sliderRow(
          title: 'Zona muerta del Stick / D-Pad',
          valueText: '${(_cfg.deadzone * 100).round()}%',
          value: _cfg.deadzone,
          min: 0.08,
          max: 0.35,
          accent: accent,
          onChanged: (v) => _apply(_cfg.copyWith(deadzone: v)),
        ),

        _sectionLabel('Vibración háptica'),
        Wrap(
          spacing: 8,
          children: [
            for (final entry in const [(0, 'Apagada'), (1, 'Suave'), (2, 'Fuerte')])
              _pill(
                label: entry.$2,
                active: _cfg.hapticLevel == entry.$1,
                accent: accent,
                onAccent: onAccent,
                onTap: () => _apply(_cfg.copyWith(hapticLevel: entry.$1)),
              ),
          ],
        ),
      ],
    );
  }

  // ── TAB 1: BOTONES / REMAP (TÁCTIL + BLUETOOTH/USB) ────────────────────────
  Widget _buildRemapTab(Color accent, Color onAccent) {
    final faceDefs = ArcadeTouchGamepad.faceButtonsFor(
      widget.consoleId,
      arcadeLayout: _cfg.arcadeLayout,
    );
    final hasLR = ArcadeTouchGamepad.hasShoulders(widget.consoleId);
    final hasDualLR = ArcadeTouchGamepad.hasDualTriggers(widget.consoleId);
    final hasZ = ArcadeTouchGamepad.hasZTrigger(widget.consoleId);

    final touchItems = <(String, int)>[
      for (final b in faceDefs) (b.label, b.inputIndex),
      if (hasLR) ('L1', 10),
      if (hasLR) ('R1', 11),
      if (hasDualLR) ('L2', 12),
      if (hasDualLR) ('R2', 13),
      if (hasZ) ('Z', 12),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _switchRow(
          icon: Icons.bolt_rounded,
          title: 'Botón TURBO (Disparo rápido 15 Hz)',
          subtitle: 'Dispara automáticamente mientras mantienes pulsado',
          value: _cfg.showTurboButton,
          accent: accent,
          onAccent: onAccent,
          onChanged: (v) => _apply(_cfg.copyWith(showTurboButton: v)),
        ),
        if (_cfg.showTurboButton) ...[
          Padding(
            padding: const EdgeInsets.only(left: 28, bottom: 8),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in const [
                  (8, 'A / ○'),
                  (0, 'B / ×'),
                  (9, 'X / △'),
                  (1, 'Y / □'),
                  (10, 'L'),
                  (11, 'R'),
                ])
                  _pill(
                    label: t.$2,
                    active: _cfg.turboTargetIndex == t.$1,
                    accent: const Color(0xFFF59E0B),
                    onAccent: Colors.black,
                    onTap: () => _apply(_cfg.copyWith(turboTargetIndex: t.$1)),
                  ),
              ],
            ),
          ),
        ],

        _switchRow(
          icon: Icons.layers_rounded,
          title: 'Botón COMBO / MACRO (${_cfg.macroLabel})',
          subtitle: 'Pulsa varios botones simultáneos con un solo dedo',
          value: _cfg.showMacroAB,
          accent: accent,
          onAccent: onAccent,
          onChanged: (v) => _apply(_cfg.copyWith(showMacroAB: v)),
        ),
        if (_cfg.showMacroAB) ...[
          Padding(
            padding: const EdgeInsets.only(left: 28, bottom: 8),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final mp in _macroPresets)
                  _pill(
                    label: mp.$1,
                    active: _cfg.macroIndices.join(',') == mp.$2.join(','),
                    accent: const Color(0xFF10B981),
                    onAccent: Colors.black,
                    onTap: () => _apply(_cfg.copyWith(macroIndices: mp.$2)),
                  ),
              ],
            ),
          ),
        ],

        _switchRow(
          icon: Icons.swap_vert_rounded,
          title: 'Invertir A ↔ B / X ↔ Y',
          subtitle: 'Alterna esquema Nintendo vs Xbox/PlayStation',
          value: _cfg.swapAB,
          accent: accent,
          onAccent: onAccent,
          onChanged: (v) => _apply(_cfg.copyWith(swapAB: v)),
        ),

        // ── Remapeo táctil botón por botón ──────────────────────────────────
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _sectionLabel('Remapear botones táctiles (${widget.consoleShortName})'),
            if (_cfg.touchButtonRemap.isNotEmpty)
              TextButton(
                onPressed: () =>
                    _apply(_cfg.copyWith(touchButtonRemap: const {})),
                child: const Text(
                  'Restaurar',
                  style: TextStyle(fontSize: 11.5, color: Color(0xFF38BDF8)),
                ),
              ),
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final item in touchItems)
              Builder(
                builder: (_) {
                  final assigned = _cfg.touchButtonRemap[item.$1] ?? item.$2;
                  final customized = _cfg.touchButtonRemap.containsKey(item.$1);
                  return GestureDetector(
                    onTap: () => _pickTouchAction(item.$1, assigned),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: customized
                            ? const Color(0xFF38BDF8).withValues(alpha: 0.16)
                            : Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: customized
                              ? const Color(0xFF38BDF8)
                              : Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            item.$1,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const Text(
                            ' → ',
                            style: TextStyle(
                              color: Color(0xFF94A3B8),
                              fontSize: 11,
                            ),
                          ),
                          Text(
                            _actionName(assigned),
                            style: TextStyle(
                              color: customized
                                  ? const Color(0xFF7DD3FC)
                                  : const Color(0xFFCBD5E1),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
          ],
        ),

        // ── Remapeo de Mando Físico Bluetooth/USB ───────────────────────────
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _sectionLabel('Remapear mando físico (Bluetooth / USB / TV)'),
            if (_cfg.hwKeyMap.isNotEmpty)
              TextButton(
                onPressed: () => _apply(
                  _cfg.copyWith(hwKeyMap: const {}, hwKeyLabels: const {}),
                ),
                child: const Text(
                  'Limpiar',
                  style: TextStyle(fontSize: 11.5, color: Color(0xFF38BDF8)),
                ),
              ),
          ],
        ),
        if (_capturingHwBit != null)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF38BDF8).withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFF38BDF8)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.sports_esports_rounded,
                  color: Color(0xFF7DD3FC),
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Pulsa ahora el botón en tu mando físico para «${_actionName(_capturingHwBit!)}»…',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.2,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () {
                    widget.nativeRetro.cancelHardwareKeyCapture();
                    setState(() => _capturingHwBit = null);
                  },
                  child: const Text('Cancelar'),
                ),
              ],
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final a in _retroActions.take(10))
              Builder(
                builder: (_) {
                  final mappedLbl = _hwLabelForBit(a.$1);
                  final active = _capturingHwBit == a.$1;
                  return GestureDetector(
                    onTap: () => _startCaptureHwKey(a.$1),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: active
                            ? const Color(0xFF38BDF8).withValues(alpha: 0.28)
                            : (mappedLbl != null
                                ? const Color(0xFF10B981).withValues(alpha: 0.16)
                                : Colors.white.withValues(alpha: 0.06)),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: active
                              ? const Color(0xFF38BDF8)
                              : (mappedLbl != null
                                  ? const Color(0xFF10B981)
                                  : Colors.white.withValues(alpha: 0.14)),
                        ),
                      ),
                      child: Text(
                        mappedLbl != null ? '${a.$2}: $mappedLbl' : '${a.$2} (auto)',
                        style: TextStyle(
                          color: mappedLbl != null || active
                              ? Colors.white
                              : const Color(0xFFCBD5E1),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ],
    );
  }

  // ── TAB 2: VIDEO Y 5 RANURAS DE GUARDADO ───────────────────────────────────
  Widget _buildVideoSaveTab(Color accent, Color onAccent) {
    String fmtDate(DateTime dt) {
      final d = dt.day.toString().padLeft(2, '0');
      final m = dt.month.toString().padLeft(2, '0');
      final hh = dt.hour.toString().padLeft(2, '0');
      final mm = dt.minute.toString().padLeft(2, '0');
      return '$d/$m $hh:$mm';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.isNativeActive) ...[
          _sectionLabel('Filtro de pantalla'),
          Wrap(
            spacing: 8,
            children: [
              _pill(
                label: 'Nítido (Pixel)',
                active: !_crt,
                accent: accent,
                onAccent: onAccent,
                onTap: () {
                  setState(() => _crt = false);
                  widget.onCrtChanged(false);
                },
              ),
              _pill(
                label: 'Retro CRT (Scanlines)',
                active: _crt,
                accent: const Color(0xFF10B981),
                onAccent: Colors.black,
                onTap: () {
                  setState(() => _crt = true);
                  widget.onCrtChanged(true);
                },
              ),
            ],
          ),
        ],

        _sectionLabel('Relación de pantalla'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in const [
              ('original', 'Original (autodetecta vertical/horizontal)'),
              ('wide', 'Ancha (16:9)'),
              ('stretch', 'Pantalla completa'),
            ])
              _pill(
                label: entry.$2,
                active: _cfg.aspectMode == entry.$1,
                accent: accent,
                onAccent: onAccent,
                onTap: () => _apply(_cfg.copyWith(aspectMode: entry.$1)),
              ),
          ],
        ),

        _sectionLabel('Velocidad rápida (botón 2×)'),
        Wrap(
          spacing: 8,
          children: [
            for (final sp in const [1.5, 2.0, 3.0])
              _pill(
                label: sp == sp.roundToDouble() ? '${sp.round()}×' : '$sp×',
                active: (_cfg.fastForwardSpeed - sp).abs() < 0.05,
                accent: accent,
                onAccent: onAccent,
                onTap: () => _apply(_cfg.copyWith(fastForwardSpeed: sp)),
              ),
          ],
        ),

        const SizedBox(height: 6),
        _switchRow(
          icon: Icons.save_as_rounded,
          title: 'Auto-guardado al salir del juego',
          subtitle: 'Guarda automáticamente en tu ranura activa al cerrar',
          value: _cfg.autoSaveOnExit,
          accent: accent,
          onAccent: onAccent,
          onChanged: (v) => _apply(_cfg.copyWith(autoSaveOnExit: v)),
        ),

        if (widget.isNativeActive) ...[
          _sectionLabel('5 Ranuras de Guardado Rápido (con captura real)'),
          for (var s = 1; s <= 5; s++)
            Builder(
              builder: (_) {
                final thumbFile = File('${_slotFilePath(s)}.jpg');
                final hasThumb =
                    _slotTimestamps[s] != null && thumbFile.existsSync();
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: _activeSlot == s
                        ? accent.withValues(alpha: 0.14)
                        : Colors.white.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _activeSlot == s
                          ? accent
                          : Colors.white.withValues(alpha: 0.10),
                    ),
                  ),
                  child: Row(
                    children: [
                      GestureDetector(
                        onTap: () {
                          setState(() => _activeSlot = s);
                          widget.onSaveSlotSelected(s);
                        },
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Container(
                                width: 64,
                                height: 42,
                                color: Colors.black.withValues(alpha: 0.45),
                                child: hasThumb
                                    ? Image.file(
                                        thumbFile,
                                        key: ValueKey(
                                          'slot_${s}_${_slotTimestamps[s]?.millisecondsSinceEpoch}',
                                        ),
                                        fit: BoxFit.cover,
                                        gaplessPlayback: true,
                                      )
                                    : Icon(
                                        _slotTimestamps[s] != null
                                            ? Icons.bookmark_rounded
                                            : Icons.bookmark_border_rounded,
                                        size: 18,
                                        color: _slotTimestamps[s] != null
                                            ? const Color(0xFF10B981)
                                            : const Color(0xFF64748B),
                                      ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Ranura $s${_activeSlot == s ? ' · Activa' : ''}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                Text(
                                  _slotTimestamps[s] != null
                                      ? 'Guardada ${fmtDate(_slotTimestamps[s]!)}'
                                      : 'Vacía',
                                  style: const TextStyle(
                                    color: Color(0xFF94A3B8),
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () async {
                          setState(() => _activeSlot = s);
                          widget.onSaveSlotSelected(s);
                          await widget.onSaveToSlot(s);
                          await _refreshSlotInfo();
                        },
                        child: const Text('Guardar'),
                      ),
                      const SizedBox(width: 4),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          backgroundColor: _slotTimestamps[s] != null
                              ? accent
                              : Colors.white.withValues(alpha: 0.10),
                          foregroundColor: _slotTimestamps[s] != null
                              ? onAccent
                              : const Color(0xFF64748B),
                        ),
                        onPressed: _slotTimestamps[s] == null
                            ? null
                            : () async {
                                setState(() => _activeSlot = s);
                                widget.onSaveSlotSelected(s);
                                Navigator.of(context).pop();
                                await widget.onLoadFromSlot(s);
                              },
                        child: const Text('Cargar'),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ],
    );
  }
}
