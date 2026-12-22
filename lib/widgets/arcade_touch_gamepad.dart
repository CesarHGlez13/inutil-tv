import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Configuración avanzada persistente del mando táctil y físico de Inutix Arcade.
@immutable
class ArcadeControlConfig {
  final double padScale; // 0.75..1.35 (D-Pad / Stick)
  final double faceScale; // 0.75..1.35 (Botones de acción A/B/X/Y)
  final double buttonSpacing; // 0.78..1.30 (Separación entre botones de acción)
  final double opacity; // 0.18..1.0
  final double deadzone; // 0.08..0.35
  final int hapticLevel; // 0 = Apagada, 1 = Suave, 2 = Fuerte
  final bool leftHanded; // Invierte D-Pad a la derecha y botones a la izquierda
  final bool showBothDpadAndStick; // Mostrar D-Pad y Stick simultáneos (ideal N64/PS1/PSP)
  final String arcadeLayout; // 'capcom6' (6 botones) | 'neogeo' (A/B/C/D)
  final bool showTurboButton; // Botón dedicado de disparo rápido (15 Hz)
  final int turboTargetIndex; // Índice Libretro al que dispara TURBO (default 8 = A)
  final bool showMacroAB; // Botón combo/macro personalizable de 1 dedo
  final List<int> macroIndices; // Índices Libretro del combo (default [8, 0] = A+B)
  final bool swapAB; // Invierte A↔B y X↔Y (estilo Xbox/PS vs Nintendo)
  final String aspectMode; // 'original' | 'wide' | 'stretch'
  final double fastForwardSpeed; // 1.5 | 2.0 | 3.0
  final bool autoSaveOnExit; // Guarda automáticamente en la ranura activa al salir
  // Remapeo táctil (etiqueta/clave de botón -> índice Libretro 0..15)
  final Map<String, int> touchButtonRemap;
  // Escala individual por grupo en el editor visual ('dpad','stick','face','l','r','sys')
  final Map<String, double> elementScales;
  // Elementos ocultos en pantalla ('l','r','sys','ff')
  final Set<String> hiddenElements;
  // Remapeo personalizado de mandos físicos Bluetooth/USB (Android keyCode -> bit 0..15)
  final Map<int, int> hwKeyMap;
  final Map<int, String> hwKeyLabels;
  // Offsets arrastrables en modo horizontal (px relativos a su ancla)
  final Offset dpadOffset;
  final Offset stickOffset;
  final Offset faceOffset;
  final Offset leftShoulderOffset;
  final Offset rightShoulderOffset;
  final Offset systemBarOffset;

  const ArcadeControlConfig({
    this.padScale = 1.0,
    this.faceScale = 1.0,
    this.buttonSpacing = 1.0,
    this.opacity = 0.72,
    this.deadzone = 0.16,
    this.hapticLevel = 1,
    this.leftHanded = false,
    this.showBothDpadAndStick = false,
    this.arcadeLayout = 'capcom6',
    this.showTurboButton = false,
    this.turboTargetIndex = 8,
    this.showMacroAB = false,
    this.macroIndices = const [8, 0],
    this.swapAB = false,
    this.aspectMode = 'original',
    this.fastForwardSpeed = 2.0,
    this.autoSaveOnExit = false,
    this.touchButtonRemap = const {},
    this.elementScales = const {},
    this.hiddenElements = const {},
    this.hwKeyMap = const {},
    this.hwKeyLabels = const {},
    this.dpadOffset = Offset.zero,
    this.stickOffset = Offset.zero,
    this.faceOffset = Offset.zero,
    this.leftShoulderOffset = Offset.zero,
    this.rightShoulderOffset = Offset.zero,
    this.systemBarOffset = Offset.zero,
  });

  static const ArcadeControlConfig standard = ArcadeControlConfig();

  static const ArcadeControlConfig compact = ArcadeControlConfig(
    padScale: 0.85,
    faceScale: 0.85,
    opacity: 0.62,
  );

  static const ArcadeControlConfig large = ArcadeControlConfig(
    padScale: 1.22,
    faceScale: 1.22,
    opacity: 0.84,
  );

  static const ArcadeControlConfig leftHandedPreset = ArcadeControlConfig(
    leftHanded: true,
  );

  bool get hapticsEnabled => hapticLevel > 0;

  double scaleForElement(String id) =>
      (elementScales[id] ?? 1.0).clamp(0.65, 1.45);

  bool isElementHidden(String id) => hiddenElements.contains(id);

  String get macroLabel {
    if (macroIndices.isEmpty) return 'COMBO';
    const names = {
      0: 'B',
      1: 'Y',
      8: 'A',
      9: 'X',
      10: 'L',
      11: 'R',
      12: 'L2',
      13: 'R2',
    };
    return macroIndices.map((i) => names[i] ?? '$i').join('+');
  }

  bool get hasCustomOffsets =>
      dpadOffset != Offset.zero ||
      stickOffset != Offset.zero ||
      faceOffset != Offset.zero ||
      leftShoulderOffset != Offset.zero ||
      rightShoulderOffset != Offset.zero ||
      systemBarOffset != Offset.zero ||
      elementScales.isNotEmpty ||
      hiddenElements.isNotEmpty;

  ArcadeControlConfig copyWith({
    double? padScale,
    double? faceScale,
    double? buttonSpacing,
    double? opacity,
    double? deadzone,
    int? hapticLevel,
    bool? leftHanded,
    bool? showBothDpadAndStick,
    String? arcadeLayout,
    bool? showTurboButton,
    int? turboTargetIndex,
    bool? showMacroAB,
    List<int>? macroIndices,
    bool? swapAB,
    String? aspectMode,
    double? fastForwardSpeed,
    bool? autoSaveOnExit,
    Map<String, int>? touchButtonRemap,
    Map<String, double>? elementScales,
    Set<String>? hiddenElements,
    Map<int, int>? hwKeyMap,
    Map<int, String>? hwKeyLabels,
    Offset? dpadOffset,
    Offset? stickOffset,
    Offset? faceOffset,
    Offset? leftShoulderOffset,
    Offset? rightShoulderOffset,
    Offset? systemBarOffset,
  }) {
    return ArcadeControlConfig(
      padScale: (padScale ?? this.padScale).clamp(0.75, 1.35),
      faceScale: (faceScale ?? this.faceScale).clamp(0.75, 1.35),
      buttonSpacing: (buttonSpacing ?? this.buttonSpacing).clamp(0.78, 1.30),
      opacity: (opacity ?? this.opacity).clamp(0.18, 1.0),
      deadzone: (deadzone ?? this.deadzone).clamp(0.08, 0.35),
      hapticLevel: (hapticLevel ?? this.hapticLevel).clamp(0, 2),
      leftHanded: leftHanded ?? this.leftHanded,
      showBothDpadAndStick: showBothDpadAndStick ?? this.showBothDpadAndStick,
      arcadeLayout: arcadeLayout ?? this.arcadeLayout,
      showTurboButton: showTurboButton ?? this.showTurboButton,
      turboTargetIndex: (turboTargetIndex ?? this.turboTargetIndex).clamp(0, 15),
      showMacroAB: showMacroAB ?? this.showMacroAB,
      macroIndices: macroIndices ?? this.macroIndices,
      swapAB: swapAB ?? this.swapAB,
      aspectMode: aspectMode ?? this.aspectMode,
      fastForwardSpeed: (fastForwardSpeed ?? this.fastForwardSpeed).clamp(1.25, 3.5),
      autoSaveOnExit: autoSaveOnExit ?? this.autoSaveOnExit,
      touchButtonRemap: touchButtonRemap ?? this.touchButtonRemap,
      elementScales: elementScales ?? this.elementScales,
      hiddenElements: hiddenElements ?? this.hiddenElements,
      hwKeyMap: hwKeyMap ?? this.hwKeyMap,
      hwKeyLabels: hwKeyLabels ?? this.hwKeyLabels,
      dpadOffset: dpadOffset ?? this.dpadOffset,
      stickOffset: stickOffset ?? this.stickOffset,
      faceOffset: faceOffset ?? this.faceOffset,
      leftShoulderOffset: leftShoulderOffset ?? this.leftShoulderOffset,
      rightShoulderOffset: rightShoulderOffset ?? this.rightShoulderOffset,
      systemBarOffset: systemBarOffset ?? this.systemBarOffset,
    );
  }

  ArcadeControlConfig resetOffsets() => copyWith(
        dpadOffset: Offset.zero,
        stickOffset: Offset.zero,
        faceOffset: Offset.zero,
        leftShoulderOffset: Offset.zero,
        rightShoulderOffset: Offset.zero,
        systemBarOffset: Offset.zero,
        elementScales: const {},
        hiddenElements: const {},
      );

  Map<String, dynamic> toJson() => {
        'padScale': padScale,
        'faceScale': faceScale,
        'buttonSpacing': buttonSpacing,
        'opacity': opacity,
        'deadzone': deadzone,
        'hapticLevel': hapticLevel,
        'leftHanded': leftHanded,
        'showBothDpadAndStick': showBothDpadAndStick,
        'arcadeLayout': arcadeLayout,
        'showTurboButton': showTurboButton,
        'turboTargetIndex': turboTargetIndex,
        'showMacroAB': showMacroAB,
        'macroIndices': macroIndices,
        'swapAB': swapAB,
        'aspectMode': aspectMode,
        'fastForwardSpeed': fastForwardSpeed,
        'autoSaveOnExit': autoSaveOnExit,
        'touchButtonRemap': touchButtonRemap,
        'elementScales': elementScales,
        'hiddenElements': hiddenElements.toList(),
        'hwKeyMap': {for (final e in hwKeyMap.entries) '${e.key}': e.value},
        'hwKeyLabels': {for (final e in hwKeyLabels.entries) '${e.key}': e.value},
        'dpadDx': dpadOffset.dx,
        'dpadDy': dpadOffset.dy,
        'stickDx': stickOffset.dx,
        'stickDy': stickOffset.dy,
        'faceDx': faceOffset.dx,
        'faceDy': faceOffset.dy,
        'lsDx': leftShoulderOffset.dx,
        'lsDy': leftShoulderOffset.dy,
        'rsDx': rightShoulderOffset.dx,
        'rsDy': rightShoulderOffset.dy,
        'sysDx': systemBarOffset.dx,
        'sysDy': systemBarOffset.dy,
      };

  String encode() => jsonEncode(toJson());

  factory ArcadeControlConfig.decode(String? raw) {
    if (raw == null || raw.isEmpty) return const ArcadeControlConfig();
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return const ArcadeControlConfig();
      double d(String k, double fb) => (m[k] as num?)?.toDouble() ?? fb;
      final remap = <String, int>{};
      if (m['touchButtonRemap'] is Map) {
        for (final e in (m['touchButtonRemap'] as Map).entries) {
          final v = (e.value as num?)?.toInt();
          if (v != null && v >= 0 && v < 16) remap[e.key.toString()] = v;
        }
      }
      final scales = <String, double>{};
      if (m['elementScales'] is Map) {
        for (final e in (m['elementScales'] as Map).entries) {
          final v = (e.value as num?)?.toDouble();
          if (v != null) scales[e.key.toString()] = v.clamp(0.65, 1.45);
        }
      }
      final hidden = <String>{};
      if (m['hiddenElements'] is List) {
        for (final x in (m['hiddenElements'] as List)) {
          hidden.add(x.toString());
        }
      }
      final hwMap = <int, int>{};
      if (m['hwKeyMap'] is Map) {
        for (final e in (m['hwKeyMap'] as Map).entries) {
          final kc = int.tryParse(e.key.toString());
          final bit = (e.value as num?)?.toInt();
          if (kc != null && bit != null && bit >= 0 && bit < 16) {
            hwMap[kc] = bit;
          }
        }
      }
      final hwLbl = <int, String>{};
      if (m['hwKeyLabels'] is Map) {
        for (final e in (m['hwKeyLabels'] as Map).entries) {
          final kc = int.tryParse(e.key.toString());
          if (kc != null) hwLbl[kc] = e.value.toString();
        }
      }
      final macro = <int>[];
      if (m['macroIndices'] is List) {
        for (final x in (m['macroIndices'] as List)) {
          final v = (x as num?)?.toInt();
          if (v != null && v >= 0 && v < 16) macro.add(v);
        }
      }
      return ArcadeControlConfig(
        padScale: d('padScale', 1.0).clamp(0.75, 1.35),
        faceScale: d('faceScale', 1.0).clamp(0.75, 1.35),
        buttonSpacing: d('buttonSpacing', 1.0).clamp(0.78, 1.30),
        opacity: d('opacity', 0.72).clamp(0.18, 1.0),
        deadzone: d('deadzone', 0.16).clamp(0.08, 0.35),
        hapticLevel: ((m['hapticLevel'] as num?)?.toInt() ?? 1).clamp(0, 2),
        leftHanded: m['leftHanded'] == true,
        showBothDpadAndStick: m['showBothDpadAndStick'] == true,
        arcadeLayout: (m['arcadeLayout'] ?? 'capcom6').toString(),
        showTurboButton: m['showTurboButton'] == true,
        turboTargetIndex: ((m['turboTargetIndex'] as num?)?.toInt() ?? 8).clamp(0, 15),
        showMacroAB: m['showMacroAB'] == true,
        macroIndices: macro.isEmpty ? const [8, 0] : macro,
        swapAB: m['swapAB'] == true,
        aspectMode: (m['aspectMode'] ?? 'original').toString(),
        fastForwardSpeed: d('fastForwardSpeed', 2.0).clamp(1.25, 3.5),
        autoSaveOnExit: m['autoSaveOnExit'] == true,
        touchButtonRemap: remap,
        elementScales: scales,
        hiddenElements: hidden,
        hwKeyMap: hwMap,
        hwKeyLabels: hwLbl,
        dpadOffset: Offset(d('dpadDx', 0), d('dpadDy', 0)),
        stickOffset: Offset(d('stickDx', 0), d('stickDy', 0)),
        faceOffset: Offset(d('faceDx', 0), d('faceDy', 0)),
        leftShoulderOffset: Offset(d('lsDx', 0), d('lsDy', 0)),
        rightShoulderOffset: Offset(d('rsDx', 0), d('rsDy', 0)),
        systemBarOffset: Offset(d('sysDx', 0), d('sysDy', 0)),
      );
    } catch (_) {
      return const ArcadeControlConfig();
    }
  }
}

/// Definición de un botón virtual en el cluster derecho.
class ArcadeFaceButtonDef {
  final String label;
  final int inputIndex;
  final Offset normPos; // Coordenada normalizada 0..1 dentro del cluster
  final double sizeFactor;
  final Color tint;
  final int pressValue;

  const ArcadeFaceButtonDef({
    required this.label,
    required this.inputIndex,
    required this.normPos,
    this.sizeFactor = 1.0,
    this.tint = Colors.white,
    this.pressValue = 1,
  });
}

/// Controlador Táctil Pro nativo de Flutter para Inutix Arcade.
///
/// Diseñado con ergonomía de consola portátil (estilo Delta / RetroArch Pro):
/// - **Multi-touch real (`Listener`)**: soporta 5+ dedos simultáneos sin bloqueos.
/// - **D-Pad Pro 8 direcciones con Thumb-Roll**: desliza el pulgar sin levantar
///   el dedo entre izquierda/derecha/arriba/abajo y diagonales suaves.
/// - **Joystick Analógico flotante**: valores proporcionales reales (`0..32767`)
///   en N64 y control direccional fluido en consolas 2D.
/// - **Roll-Over multi-botón en botones de acción**: permite correr+saltar con
///   un solo pulgar (ej. `Y`+`B` en SNES o `B`+`A` en GBA/NES) deslizando la
///   yema sobre la zona compartida entre ambos botones.
/// - **Layouts nativos por consola** (SNES, GBA, NES, GBC, GB, Genesis, N64)
///   con soporte para modo Horizontal (overlay en franjas laterales) y Vertical
///   (consola portátil completa debajo de la pantalla sin tapar el juego).
class ArcadeTouchGamepad extends StatefulWidget {
  final String consoleId;
  final Color accent;
  final bool landscape;
  final bool useAnalogStick;
  final double controlScale;
  final double opacity;
  final bool hapticsEnabled;
  final ArcadeControlConfig? config;
  final bool editMode;
  final String? selectedEditElement;
  final ValueChanged<String>? onSelectEditElement;
  final void Function(ArcadeControlConfig updated)? onEditConfigChanged;
  final void Function(List<List<int>> batchPairs) onInputBatch;

  const ArcadeTouchGamepad({
    super.key,
    required this.consoleId,
    required this.accent,
    required this.landscape,
    required this.useAnalogStick,
    required this.controlScale,
    required this.opacity,
    required this.hapticsEnabled,
    required this.onInputBatch,
    this.config,
    this.editMode = false,
    this.selectedEditElement,
    this.onSelectEditElement,
    this.onEditConfigChanged,
  });

  /// Índices oficiales de Libretro / EmulatorJS por consola.
  static List<ArcadeFaceButtonDef> faceButtonsFor(
    String consoleId, {
    String arcadeLayout = 'capcom6',
  }) {
    switch (consoleId) {
      case 'snes':
        return const [
          ArcadeFaceButtonDef(
            label: 'X',
            inputIndex: 9,
            normPos: Offset(0.50, 0.16),
            tint: Color(0xFF60A5FA),
          ),
          ArcadeFaceButtonDef(
            label: 'Y',
            inputIndex: 1,
            normPos: Offset(0.18, 0.48),
            tint: Color(0xFF34D399),
          ),
          ArcadeFaceButtonDef(
            label: 'A',
            inputIndex: 8,
            normPos: Offset(0.82, 0.48),
            tint: Color(0xFFF87171),
          ),
          ArcadeFaceButtonDef(
            label: 'B',
            inputIndex: 0,
            normPos: Offset(0.50, 0.80),
            tint: Color(0xFFFBBF24),
          ),
        ];
      case 'md':
        return const [
          ArcadeFaceButtonDef(
            label: 'X',
            inputIndex: 10,
            normPos: Offset(0.18, 0.24),
            sizeFactor: 0.78,
            tint: Color(0xFF94A3B8),
          ),
          ArcadeFaceButtonDef(
            label: 'Y',
            inputIndex: 9,
            normPos: Offset(0.50, 0.18),
            sizeFactor: 0.78,
            tint: Color(0xFF94A3B8),
          ),
          ArcadeFaceButtonDef(
            label: 'Z',
            inputIndex: 11,
            normPos: Offset(0.82, 0.24),
            sizeFactor: 0.78,
            tint: Color(0xFF94A3B8),
          ),
          ArcadeFaceButtonDef(
            label: 'A',
            inputIndex: 1,
            normPos: Offset(0.16, 0.70),
            sizeFactor: 0.96,
            tint: Color(0xFF60A5FA),
          ),
          ArcadeFaceButtonDef(
            label: 'B',
            inputIndex: 0,
            normPos: Offset(0.50, 0.62),
            sizeFactor: 0.96,
            tint: Color(0xFFFBBF24),
          ),
          ArcadeFaceButtonDef(
            label: 'C',
            inputIndex: 8,
            normPos: Offset(0.84, 0.56),
            sizeFactor: 0.96,
            tint: Color(0xFFF87171),
          ),
        ];
      case 'n64':
        return const [
          // C-Buttons (joystickInput -> 32767)
          ArcadeFaceButtonDef(
            label: 'C▲',
            inputIndex: 23,
            normPos: Offset(0.62, 0.12),
            sizeFactor: 0.64,
            tint: Color(0xFFFACC15),
            pressValue: 32767,
          ),
          ArcadeFaceButtonDef(
            label: 'C◀',
            inputIndex: 21,
            normPos: Offset(0.42, 0.27),
            sizeFactor: 0.64,
            tint: Color(0xFFFACC15),
            pressValue: 32767,
          ),
          ArcadeFaceButtonDef(
            label: 'C▶',
            inputIndex: 20,
            normPos: Offset(0.82, 0.27),
            sizeFactor: 0.64,
            tint: Color(0xFFFACC15),
            pressValue: 32767,
          ),
          ArcadeFaceButtonDef(
            label: 'C▼',
            inputIndex: 22,
            normPos: Offset(0.62, 0.42),
            sizeFactor: 0.64,
            tint: Color(0xFFFACC15),
            pressValue: 32767,
          ),
          // B y A principales
          ArcadeFaceButtonDef(
            label: 'B',
            inputIndex: 1,
            normPos: Offset(0.24, 0.66),
            sizeFactor: 1.05,
            tint: Color(0xFF34D399),
          ),
          ArcadeFaceButtonDef(
            label: 'A',
            inputIndex: 0,
            normPos: Offset(0.56, 0.80),
            sizeFactor: 1.12,
            tint: Color(0xFF60A5FA),
          ),
        ];
      case 'ps1':
      case 'psp':
        return const [
          ArcadeFaceButtonDef(
            label: '△',
            inputIndex: 9,
            normPos: Offset(0.50, 0.16),
            tint: Color(0xFF34D399),
          ),
          ArcadeFaceButtonDef(
            label: '□',
            inputIndex: 1,
            normPos: Offset(0.18, 0.48),
            tint: Color(0xFFF472B6),
          ),
          ArcadeFaceButtonDef(
            label: '○',
            inputIndex: 8,
            normPos: Offset(0.82, 0.48),
            tint: Color(0xFFF87171),
          ),
          ArcadeFaceButtonDef(
            label: '×',
            inputIndex: 0,
            normPos: Offset(0.50, 0.80),
            tint: Color(0xFF60A5FA),
          ),
        ];
      case 'nds':
        return const [
          ArcadeFaceButtonDef(
            label: 'X',
            inputIndex: 9,
            normPos: Offset(0.50, 0.16),
            tint: Color(0xFF60A5FA),
          ),
          ArcadeFaceButtonDef(
            label: 'Y',
            inputIndex: 1,
            normPos: Offset(0.18, 0.48),
            tint: Color(0xFF34D399),
          ),
          ArcadeFaceButtonDef(
            label: 'A',
            inputIndex: 8,
            normPos: Offset(0.82, 0.48),
            tint: Color(0xFFF87171),
          ),
          ArcadeFaceButtonDef(
            label: 'B',
            inputIndex: 0,
            normPos: Offset(0.50, 0.80),
            tint: Color(0xFFFBBF24),
          ),
        ];
      case 'arcade':
        if (arcadeLayout == 'neogeo') {
          // Layout clásico Neo Geo 4 botones en arco (KOF, Metal Slug, Samurai Shodown)
          return const [
            ArcadeFaceButtonDef(
              label: 'A',
              inputIndex: 0,
              normPos: Offset(0.14, 0.72),
              sizeFactor: 0.90,
              tint: Color(0xFFF87171),
            ),
            ArcadeFaceButtonDef(
              label: 'B',
              inputIndex: 8,
              normPos: Offset(0.37, 0.57),
              sizeFactor: 0.90,
              tint: Color(0xFFFBBF24),
            ),
            ArcadeFaceButtonDef(
              label: 'C',
              inputIndex: 1,
              normPos: Offset(0.60, 0.43),
              sizeFactor: 0.90,
              tint: Color(0xFF34D399),
            ),
            ArcadeFaceButtonDef(
              label: 'D',
              inputIndex: 9,
              normPos: Offset(0.82, 0.29),
              sizeFactor: 0.90,
              tint: Color(0xFF60A5FA),
            ),
          ];
        }
        // Layout 6 botones Capcom / FBNeo (Street Fighter, Marvel vs. Capcom, KOF)
        return const [
          ArcadeFaceButtonDef(
            label: 'LP',
            inputIndex: 1,
            normPos: Offset(0.16, 0.24),
            sizeFactor: 0.88,
            tint: Color(0xFF60A5FA),
          ),
          ArcadeFaceButtonDef(
            label: 'MP',
            inputIndex: 9,
            normPos: Offset(0.50, 0.18),
            sizeFactor: 0.88,
            tint: Color(0xFF34D399),
          ),
          ArcadeFaceButtonDef(
            label: 'HP',
            inputIndex: 10,
            normPos: Offset(0.84, 0.24),
            sizeFactor: 0.88,
            tint: Color(0xFFA78BFA),
          ),
          ArcadeFaceButtonDef(
            label: 'LK',
            inputIndex: 0,
            normPos: Offset(0.16, 0.68),
            sizeFactor: 0.96,
            tint: Color(0xFFFBBF24),
          ),
          ArcadeFaceButtonDef(
            label: 'MK',
            inputIndex: 8,
            normPos: Offset(0.50, 0.62),
            sizeFactor: 0.96,
            tint: Color(0xFFF87171),
          ),
          ArcadeFaceButtonDef(
            label: 'HK',
            inputIndex: 11,
            normPos: Offset(0.84, 0.68),
            sizeFactor: 0.92,
            tint: Color(0xFFFB923C),
          ),
        ];
      case 'gba':
      case 'nes':
      case 'gbc':
      case 'gb':
      default:
        return const [
          ArcadeFaceButtonDef(
            label: 'B',
            inputIndex: 0,
            normPos: Offset(0.28, 0.64),
            sizeFactor: 1.12,
            tint: Color(0xFFFBBF24),
          ),
          ArcadeFaceButtonDef(
            label: 'A',
            inputIndex: 8,
            normPos: Offset(0.74, 0.40),
            sizeFactor: 1.12,
            tint: Color(0xFFF87171),
          ),
        ];
    }
  }

  static bool hasShoulders(String consoleId) =>
      consoleId == 'snes' ||
      consoleId == 'gba' ||
      consoleId == 'n64' ||
      consoleId == 'ps1' ||
      consoleId == 'psp' ||
      consoleId == 'nds';

  static bool hasDualTriggers(String consoleId) => consoleId == 'ps1';

  static bool hasZTrigger(String consoleId) => consoleId == 'n64';

  static bool hasSelectButton(String consoleId) => consoleId != 'n64';

  @override
  State<ArcadeTouchGamepad> createState() => _ArcadeTouchGamepadState();
}

class _ArcadeTouchGamepadState extends State<ArcadeTouchGamepad> {
  final Set<int> _pressedButtons = {};
  bool _fastForwardActive = false;
  bool _autofireHeld = false;
  bool _autofirePulse = false;
  Timer? _autofireTimer;
  bool _macroABHeld = false;

  ArcadeControlConfig get _cfg =>
      widget.config ??
      ArcadeControlConfig(
        padScale: widget.controlScale,
        faceScale: widget.controlScale,
        opacity: widget.opacity,
        hapticLevel: widget.hapticsEnabled ? 1 : 0,
      );

  @override
  void dispose() {
    _autofireTimer?.cancel();
    super.dispose();
  }

  void _haptic({bool strong = false}) {
    final level = _cfg.hapticLevel;
    if (level <= 0) return;
    if (strong || level >= 2) {
      HapticFeedback.lightImpact();
    } else {
      HapticFeedback.selectionClick();
    }
  }

  void _setSimpleButton(int inputIndex, bool down, {int pressValue = 1}) {
    if (widget.editMode) return;
    final changed = down
        ? _pressedButtons.add(inputIndex)
        : _pressedButtons.remove(inputIndex);
    if (!changed) return;
    if (down) _haptic();
    widget.onInputBatch([
      [inputIndex, down ? pressValue : 0],
    ]);
    if (mounted) setState(() {});
  }

  void _setAutofireHeld(bool down) {
    if (widget.editMode || _autofireHeld == down) return;
    _autofireHeld = down;
    _autofireTimer?.cancel();
    final primaryBtn = _cfg.turboTargetIndex;
    if (down) {
      _haptic(strong: true);
      _autofirePulse = true;
      widget.onInputBatch([
        [primaryBtn, 1],
      ]);
      // 15 Hz disparo rápido (34 ms encendido / 34 ms apagado)
      _autofireTimer = Timer.periodic(const Duration(milliseconds: 34), (_) {
        if (!mounted || !_autofireHeld) return;
        _autofirePulse = !_autofirePulse;
        widget.onInputBatch([
          [primaryBtn, _autofirePulse ? 1 : 0],
        ]);
      });
    } else {
      _autofirePulse = false;
      widget.onInputBatch([
        [primaryBtn, 0],
      ]);
    }
    if (mounted) setState(() {});
  }

  void _setMacroABHeld(bool down) {
    if (widget.editMode || _macroABHeld == down) return;
    _macroABHeld = down;
    if (down) _haptic(strong: true);
    final targets = _cfg.macroIndices.isEmpty ? const [8, 0] : _cfg.macroIndices;
    widget.onInputBatch([
      for (final idx in targets) [idx, down ? 1 : 0],
    ]);
    if (mounted) setState(() {});
  }

  void _toggleFastForward() {
    if (widget.editMode) return;
    _haptic(strong: true);
    setState(() => _fastForwardActive = !_fastForwardActive);
    // EmulatorJS / Libretro index 27 = Fast Forward
    widget.onInputBatch([
      [27, _fastForwardActive ? 1 : 0],
    ]);
  }

  int _resolveShoulderIndex(String key, int defaultIdx) {
    return _cfg.touchButtonRemap[key] ?? defaultIdx;
  }

  String _selectLabel() {
    if (widget.consoleId == 'arcade') return 'FICHA';
    if (widget.consoleId == 'md') return 'MODE';
    return 'SELECT';
  }

  String _fastForwardLabel() {
    final s = _cfg.fastForwardSpeed;
    if ((s - s.roundToDouble()).abs() < 0.05) return '${s.round()}×';
    return '${s.toStringAsFixed(1)}×';
  }

  List<ArcadeFaceButtonDef> _resolvedFaceButtons() {
    final base = ArcadeTouchGamepad.faceButtonsFor(
      widget.consoleId,
      arcadeLayout: _cfg.arcadeLayout,
    );
    final spacing = _cfg.buttonSpacing.clamp(0.78, 1.30);
    return base.map((b) {
      // 1. Remapeo táctil explícito por etiqueta (prioridad máxima)
      int idx = _cfg.touchButtonRemap[b.label] ?? b.inputIndex;
      // 2. Intercambio rápido A↔B / X↔Y si no fue remapeado manualmente
      if (!_cfg.touchButtonRemap.containsKey(b.label) && _cfg.swapAB) {
        if (idx == 8) {
          idx = 0;
        } else if (idx == 0) {
          idx = 8;
        } else if (idx == 9) {
          idx = 1;
        } else if (idx == 1) {
          idx = 9;
        }
      }
      // 3. Separación (spacing) desde el centro (0.5, 0.5)
      final nx = (0.5 + (b.normPos.dx - 0.5) * spacing).clamp(0.08, 0.92);
      final ny = (0.5 + (b.normPos.dy - 0.5) * spacing).clamp(0.08, 0.92);
      return ArcadeFaceButtonDef(
        label: b.label,
        inputIndex: idx,
        normPos: Offset(nx, ny),
        sizeFactor: b.sizeFactor,
        tint: b.tint,
        pressValue: b.pressValue,
      );
    }).toList();
  }

  void _nudgeOffset(
    Offset delta,
    Offset Function(ArcadeControlConfig) getter,
    ArcadeControlConfig Function(ArcadeControlConfig, Offset) setter,
    BoxConstraints bounds,
  ) {
    final cb = widget.onEditConfigChanged;
    if (cb == null) return;
    final cur = getter(_cfg);
    final maxX = (bounds.maxWidth * 0.44).clamp(60.0, 360.0);
    final maxY = (bounds.maxHeight * 0.44).clamp(40.0, 240.0);
    final next = Offset(
      (cur.dx + delta.dx).clamp(-maxX, maxX),
      (cur.dy + delta.dy).clamp(-maxY, maxY),
    );
    cb(setter(_cfg, next));
  }

  Widget _wrapEditable({
    required String elementId,
    required Widget child,
    required String tag,
    required Offset offset,
    required void Function(Offset delta) onDrag,
  }) {
    final hidden = _cfg.isElementHidden(elementId);
    if (hidden && !widget.editMode) return const SizedBox.shrink();
    final isSelected = widget.editMode && widget.selectedEditElement == elementId;
    final elScale = _cfg.scaleForElement(elementId);
    final scaledChild = elScale == 1.0
        ? child
        : Transform.scale(scale: elScale, child: child);

    return Transform.translate(
      offset: offset,
      child: widget.editMode
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.onSelectEditElement?.call(elementId),
              onPanStart: (_) => widget.onSelectEditElement?.call(elementId),
              onPanUpdate: (d) => onDrag(d.delta),
              child: Opacity(
                opacity: hidden ? 0.35 : 1.0,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: isSelected
                          ? const Color(0xFF38BDF8)
                          : widget.accent.withValues(alpha: 0.72),
                      width: isSelected ? 2.4 : 1.4,
                    ),
                    color: (isSelected ? const Color(0xFF38BDF8) : widget.accent)
                        .withValues(alpha: isSelected ? 0.22 : 0.10),
                  ),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      IgnorePointer(child: scaledChild),
                      Positioned(
                        top: -12,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFF38BDF8)
                                  : widget.accent,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              hidden ? '$tag (oculto)' : tag,
                              style: TextStyle(
                                color: isSelected
                                    ? Colors.black
                                    : (widget.accent.computeLuminance() > 0.55
                                        ? Colors.black
                                        : Colors.white),
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : scaledChild,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _cfg;
    final padScale = cfg.padScale.clamp(0.75, 1.35);
    final faceScale = cfg.faceScale.clamp(0.75, 1.35);
    final hasLR = ArcadeTouchGamepad.hasShoulders(widget.consoleId);
    final hasDualLR = ArcadeTouchGamepad.hasDualTriggers(widget.consoleId);
    final hasZ = ArcadeTouchGamepad.hasZTrigger(widget.consoleId);
    final hasSelect = ArcadeTouchGamepad.hasSelectButton(widget.consoleId);
    final faceDefs = _resolvedFaceButtons();

    return Opacity(
      opacity: widget.editMode ? 0.95 : cfg.opacity.clamp(0.18, 1.0),
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: widget.landscape ? 14 : 12,
            vertical: widget.landscape ? 8 : 10,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              double padSize;
              double faceSize;

              if (widget.landscape) {
                final maxH = (constraints.maxHeight - 80).clamp(112.0, 250.0);
                final maxW = (constraints.maxWidth * 0.36).clamp(112.0, 250.0);
                final maxDim = math.min(maxH, maxW);
                padSize = (168.0 * padScale).clamp(108.0, maxDim);
                faceSize = (174.0 * faceScale).clamp(108.0, maxDim);
                return _buildLandscapeLayout(
                  constraints: constraints,
                  padSize: padSize,
                  faceSize: faceSize,
                  hasLR: hasLR,
                  hasDualLR: hasDualLR,
                  hasZ: hasZ,
                  hasSelect: hasSelect,
                  faceDefs: faceDefs,
                );
              } else {
                var rawPad = 160.0 * padScale;
                var rawFace = 166.0 * faceScale;
                final maxCombinedW =
                    (constraints.maxWidth - 8.0).clamp(160.0, 900.0);
                if (rawPad + rawFace > maxCombinedW) {
                  final ratio = maxCombinedW / (rawPad + rawFace);
                  rawPad *= ratio;
                  rawFace *= ratio;
                }
                final reservedH = hasLR ? 104.0 : 62.0;
                final maxMiddleH =
                    (constraints.maxHeight - reservedH).clamp(108.0, 360.0);
                padSize = math.min(rawPad, maxMiddleH);
                faceSize = math.min(rawFace, maxMiddleH);
                return _buildPortraitDeckLayout(
                  padSize: padSize,
                  faceSize: faceSize,
                  hasLR: hasLR,
                  hasDualLR: hasDualLR,
                  hasZ: hasZ,
                  hasSelect: hasSelect,
                  faceDefs: faceDefs,
                );
              }
            },
          ),
        ),
      ),
    );
  }

  /// Layout Horizontal: controles ergonómicamente situados en los bordes
  /// izquierdo y derecho, con soporte para Modo Zurdo, D-Pad+Stick simultáneos
  /// y Editor Visual Arrastrable + Redimensionable por elemento.
  Widget _buildLandscapeLayout({
    required BoxConstraints constraints,
    required double padSize,
    required double faceSize,
    required bool hasLR,
    required bool hasDualLR,
    required bool hasZ,
    required bool hasSelect,
    required List<ArcadeFaceButtonDef> faceDefs,
  }) {
    final cfg = _cfg;
    final avgScale = ((cfg.padScale + cfg.faceScale) / 2).clamp(0.8, 1.3);
    final leftHanded = cfg.leftHanded;
    final l1Idx = _resolveShoulderIndex('L1', 10);
    final l2Idx = _resolveShoulderIndex(hasZ ? 'Z' : 'L2', 12);
    final r1Idx = _resolveShoulderIndex('R1', 11);
    final r2Idx = _resolveShoulderIndex('R2', 13);

    final leftTriggers = Column(
      crossAxisAlignment:
          leftHanded ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        _ShoulderTrigger(
          label: hasDualLR ? 'L1' : 'L',
          pressed: _pressedButtons.contains(l1Idx),
          accent: widget.accent,
          width: 82 * avgScale,
          onChanged: (d) => _setSimpleButton(l1Idx, d),
        ),
        if (hasDualLR) ...[
          const SizedBox(height: 8),
          _ShoulderTrigger(
            label: 'L2',
            pressed: _pressedButtons.contains(l2Idx),
            accent: const Color(0xFF38BDF8),
            width: 82 * avgScale,
            onChanged: (d) => _setSimpleButton(l2Idx, d),
          ),
        ] else if (hasZ) ...[
          const SizedBox(height: 8),
          _ShoulderTrigger(
            label: 'Z',
            pressed: _pressedButtons.contains(l2Idx),
            accent: const Color(0xFF60A5FA),
            width: 82 * avgScale,
            onChanged: (d) => _setSimpleButton(l2Idx, d),
          ),
        ],
      ],
    );

    final rightTriggers = Column(
      crossAxisAlignment:
          leftHanded ? CrossAxisAlignment.start : CrossAxisAlignment.end,
      children: [
        _ShoulderTrigger(
          label: hasDualLR ? 'R1' : 'R',
          pressed: _pressedButtons.contains(r1Idx),
          accent: widget.accent,
          width: 82 * avgScale,
          onChanged: (d) => _setSimpleButton(r1Idx, d),
        ),
        if (hasDualLR) ...[
          const SizedBox(height: 8),
          _ShoulderTrigger(
            label: 'R2',
            pressed: _pressedButtons.contains(r2Idx),
            accent: const Color(0xFF38BDF8),
            width: 82 * avgScale,
            onChanged: (d) => _setSimpleButton(r2Idx, d),
          ),
        ],
      ],
    );

    final bool dualPad = cfg.showBothDpadAndStick;
    final dpadWidget = _DirectionalPadPro(
      size: dualPad ? (padSize * 0.78).clamp(96.0, 160.0) : padSize,
      consoleId: widget.consoleId,
      useAnalog: dualPad ? false : widget.useAnalogStick,
      accent: widget.accent,
      hapticsEnabled: cfg.hapticsEnabled,
      deadzone: cfg.deadzone,
      onBatch: widget.onInputBatch,
    );

    final stickWidget = dualPad
        ? _DirectionalPadPro(
            size: (padSize * 0.78).clamp(96.0, 160.0),
            consoleId: widget.consoleId,
            useAnalog: true,
            accent: const Color(0xFF38BDF8),
            hapticsEnabled: cfg.hapticsEnabled,
            deadzone: cfg.deadzone,
            onBatch: widget.onInputBatch,
          )
        : null;

    final faceWidget = _FaceButtonsCluster(
      size: faceSize,
      buttons: faceDefs,
      accent: widget.accent,
      hapticsEnabled: cfg.hapticsEnabled,
      onBatch: widget.onInputBatch,
    );

    final systemBar = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasSelect) ...[
          _SystemPillButton(
            label: _selectLabel(),
            pressed: _pressedButtons.contains(2),
            accent: widget.accent,
            onChanged: (d) => _setSimpleButton(2, d),
          ),
          const SizedBox(width: 10),
        ],
        _SystemPillButton(
          label: 'START',
          pressed: _pressedButtons.contains(3),
          accent: widget.accent,
          onChanged: (d) => _setSimpleButton(3, d),
        ),
        if (!cfg.isElementHidden('ff')) ...[
          const SizedBox(width: 10),
          _SystemPillButton(
            label: _fastForwardLabel(),
            pressed: _fastForwardActive,
            accent: widget.accent,
            toggleMode: true,
            onTapToggle: _toggleFastForward,
          ),
        ],
        if (cfg.showTurboButton) ...[
          const SizedBox(width: 10),
          _SystemPillButton(
            label: 'TURBO',
            pressed: _autofireHeld,
            accent: const Color(0xFFF59E0B),
            onChanged: _setAutofireHeld,
          ),
        ],
        if (cfg.showMacroAB) ...[
          const SizedBox(width: 10),
          _SystemPillButton(
            label: cfg.macroLabel,
            pressed: _macroABHeld,
            accent: const Color(0xFF10B981),
            onChanged: _setMacroABHeld,
          ),
        ],
      ],
    );

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (hasLR)
          Positioned(
            top: 46,
            left: leftHanded ? null : 4,
            right: leftHanded ? 4 : null,
            child: _wrapEditable(
              elementId: 'l',
              tag: 'Gatillos L',
              offset: cfg.leftShoulderOffset,
              onDrag: (d) => _nudgeOffset(
                d,
                (c) => c.leftShoulderOffset,
                (c, o) => c.copyWith(leftShoulderOffset: o),
                constraints,
              ),
              child: leftTriggers,
            ),
          ),
        if (hasLR)
          Positioned(
            top: 46,
            right: leftHanded ? null : 4,
            left: leftHanded ? 4 : null,
            child: _wrapEditable(
              elementId: 'r',
              tag: 'Gatillos R',
              offset: cfg.rightShoulderOffset,
              onDrag: (d) => _nudgeOffset(
                d,
                (c) => c.rightShoulderOffset,
                (c, o) => c.copyWith(rightShoulderOffset: o),
                constraints,
              ),
              child: rightTriggers,
            ),
          ),
        Positioned(
          bottom: dualPad ? 132 : 10,
          left: leftHanded ? null : 4,
          right: leftHanded ? 4 : null,
          child: _wrapEditable(
            elementId: 'dpad',
            tag: (!dualPad && widget.useAnalogStick) ? 'Stick' : 'D-Pad',
            offset: cfg.dpadOffset,
            onDrag: (d) => _nudgeOffset(
              d,
              (c) => c.dpadOffset,
              (c, o) => c.copyWith(dpadOffset: o),
              constraints,
            ),
            child: dpadWidget,
          ),
        ),
        if (stickWidget != null)
          Positioned(
            bottom: 8,
            left: leftHanded ? null : 36,
            right: leftHanded ? 36 : null,
            child: _wrapEditable(
              elementId: 'stick',
              tag: 'Stick',
              offset: cfg.stickOffset,
              onDrag: (d) => _nudgeOffset(
                d,
                (c) => c.stickOffset,
                (c, o) => c.copyWith(stickOffset: o),
                constraints,
              ),
              child: stickWidget,
            ),
          ),
        Positioned(
          bottom: 10,
          right: leftHanded ? null : 4,
          left: leftHanded ? 4 : null,
          child: _wrapEditable(
            elementId: 'face',
            tag: 'Botones',
            offset: cfg.faceOffset,
            onDrag: (d) => _nudgeOffset(
              d,
              (c) => c.faceOffset,
              (c, o) => c.copyWith(faceOffset: o),
              constraints,
            ),
            child: faceWidget,
          ),
        ),
        Positioned(
          bottom: 2,
          left: 0,
          right: 0,
          child: Center(
            child: _wrapEditable(
              elementId: 'sys',
              tag: 'Barra',
              offset: cfg.systemBarOffset,
              onDrag: (d) => _nudgeOffset(
                d,
                (c) => c.systemBarOffset,
                (c, o) => c.copyWith(systemBarOffset: o),
                constraints,
              ),
              child: systemBar,
            ),
          ),
        ),
      ],
    );
  }

  /// Layout Vertical (estilo consola portátil Delta / Game Boy):
  /// Vive debajo de la pantalla de video, cero solapamiento con el juego.
  Widget _buildPortraitDeckLayout({
    required double padSize,
    required double faceSize,
    required bool hasLR,
    required bool hasDualLR,
    required bool hasZ,
    required bool hasSelect,
    required List<ArcadeFaceButtonDef> faceDefs,
  }) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        // Fila superior de gatillos L1/L2 · Z · R2/R1
        if (hasLR)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  _ShoulderTrigger(
                    label: hasDualLR ? 'L1' : 'L',
                    pressed: _pressedButtons.contains(10),
                    accent: widget.accent,
                    width: hasDualLR ? 64 : 84,
                    onChanged: (d) => _setSimpleButton(10, d),
                  ),
                  if (hasDualLR) ...[
                    const SizedBox(width: 6),
                    _ShoulderTrigger(
                      label: 'L2',
                      pressed: _pressedButtons.contains(12),
                      accent: const Color(0xFF38BDF8),
                      width: 60,
                      onChanged: (d) => _setSimpleButton(12, d),
                    ),
                  ] else if (hasZ) ...[
                    const SizedBox(width: 8),
                    _ShoulderTrigger(
                      label: 'Z',
                      pressed: _pressedButtons.contains(12),
                      accent: const Color(0xFF60A5FA),
                      width: 68,
                      onChanged: (d) => _setSimpleButton(12, d),
                    ),
                  ],
                ],
              ),
              Row(
                children: [
                  if (hasDualLR) ...[
                    _ShoulderTrigger(
                      label: 'R2',
                      pressed: _pressedButtons.contains(13),
                      accent: const Color(0xFF38BDF8),
                      width: 60,
                      onChanged: (d) => _setSimpleButton(13, d),
                    ),
                    const SizedBox(width: 6),
                  ],
                  _ShoulderTrigger(
                    label: hasDualLR ? 'R1' : 'R',
                    pressed: _pressedButtons.contains(11),
                    accent: widget.accent,
                    width: hasDualLR ? 64 : 84,
                    onChanged: (d) => _setSimpleButton(11, d),
                  ),
                ],
              ),
            ],
          )
        else
          const SizedBox(height: 8),

        // Fila principal: D-Pad / Joystick + Botones (soporta Modo Zurdo)
        Builder(
          builder: (context) {
            final cfg = _cfg;
            final pad = _DirectionalPadPro(
              size: padSize,
              consoleId: widget.consoleId,
              useAnalog: widget.useAnalogStick,
              accent: widget.accent,
              hapticsEnabled: cfg.hapticsEnabled,
              deadzone: cfg.deadzone,
              onBatch: widget.onInputBatch,
            );
            final face = _FaceButtonsCluster(
              size: faceSize,
              buttons: faceDefs,
              accent: widget.accent,
              hapticsEnabled: cfg.hapticsEnabled,
              onBatch: widget.onInputBatch,
            );
            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: cfg.leftHanded ? [face, pad] : [pad, face],
            );
          },
        ),

        // Fila inferior: Select · Start · 2× · (Turbo / A+B opcionales)
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 10,
          runSpacing: 6,
          children: [
            if (hasSelect)
              _SystemPillButton(
                label: _selectLabel(),
                pressed: _pressedButtons.contains(2),
                accent: widget.accent,
                onChanged: (d) => _setSimpleButton(2, d),
              ),
            _SystemPillButton(
              label: 'START',
              pressed: _pressedButtons.contains(3),
              accent: widget.accent,
              onChanged: (d) => _setSimpleButton(3, d),
            ),
            if (!_cfg.isElementHidden('ff'))
              _SystemPillButton(
                label: _fastForwardLabel(),
                pressed: _fastForwardActive,
                accent: widget.accent,
                toggleMode: true,
                onTapToggle: _toggleFastForward,
              ),
            if (_cfg.showTurboButton)
              _SystemPillButton(
                label: 'TURBO',
                pressed: _autofireHeld,
                accent: const Color(0xFFF59E0B),
                onChanged: _setAutofireHeld,
              ),
            if (_cfg.showMacroAB)
              _SystemPillButton(
                label: _cfg.macroLabel,
                pressed: _macroABHeld,
                accent: const Color(0xFF10B981),
                onChanged: _setMacroABHeld,
              ),
          ],
        ),
      ],
    );
  }
}

/// D-Pad Pro de 8 direcciones con Thumb-Roll continuo + modo Joystick Analógico.
class _DirectionalPadPro extends StatefulWidget {
  final double size;
  final String consoleId;
  final bool useAnalog;
  final Color accent;
  final bool hapticsEnabled;
  final double deadzone;
  final void Function(List<List<int>> batch) onBatch;

  const _DirectionalPadPro({
    required this.size,
    required this.consoleId,
    required this.useAnalog,
    required this.accent,
    required this.hapticsEnabled,
    required this.onBatch,
    this.deadzone = 0.16,
  });

  @override
  State<_DirectionalPadPro> createState() => _DirectionalPadProState();
}

class _DirectionalPadProState extends State<_DirectionalPadPro> {
  int? _activePointer;
  Offset _thumbNorm = Offset.zero; // -1..1 en ambos ejes
  bool _up = false;
  bool _down = false;
  bool _left = false;
  bool _right = false;
  int _lastAxR = 0;
  int _lastAxL = 0;
  int _lastAxD = 0;
  int _lastAxU = 0;

  void _updateFromLocal(Offset localPos) {
    final r = widget.size / 2;
    final dx = (localPos.dx - r) / r;
    final dy = (localPos.dy - r) / r;
    final dist = math.sqrt(dx * dx + dy * dy);
    final clampedDist = dist > 1.0 ? 1.0 : dist;
    final nx = dist > 0.001 ? (dx / dist) * clampedDist : 0.0;
    final ny = dist > 0.001 ? (dy / dist) * clampedDist : 0.0;

    setState(() => _thumbNorm = Offset(nx, ny));

    final dz = widget.deadzone.clamp(0.08, 0.35);

    // En N64/PSP/PS1 + modo analógico enviamos ejes proporcionales reales 16..19
    if ((widget.consoleId == 'n64' ||
            widget.consoleId == 'psp' ||
            widget.consoleId == 'ps1') &&
        widget.useAnalog) {
      final dead = dist < (dz * 0.75);
      final axR = (!dead && nx > 0) ? (nx * 32767).round().clamp(0, 32767) : 0;
      final axL = (!dead && nx < 0) ? (-nx * 32767).round().clamp(0, 32767) : 0;
      final axD = (!dead && ny > 0) ? (ny * 32767).round().clamp(0, 32767) : 0;
      final axU = (!dead && ny < 0) ? (-ny * 32767).round().clamp(0, 32767) : 0;

      final batch = <List<int>>[];
      if ((axR - _lastAxR).abs() > 700 || (axR == 0 && _lastAxR != 0)) {
        _lastAxR = axR;
        batch.add([16, axR]);
      }
      if ((axL - _lastAxL).abs() > 700 || (axL == 0 && _lastAxL != 0)) {
        _lastAxL = axL;
        batch.add([17, axL]);
      }
      if ((axD - _lastAxD).abs() > 700 || (axD == 0 && _lastAxD != 0)) {
        _lastAxD = axD;
        batch.add([18, axD]);
      }
      if ((axU - _lastAxU).abs() > 700 || (axU == 0 && _lastAxU != 0)) {
        _lastAxU = axU;
        batch.add([19, axU]);
      }
      if (batch.isNotEmpty) widget.onBatch(batch);
      return;
    }

    // Modo 8 direcciones (D-Pad Pro con Thumb-Roll o Joystick 2D)
    // Zona muerta calibrada al 17%; sectores angulares con diagonales amplias
    // (±22.5° cardinales, 45° diagonales) para movimiento natural sin trabas.
    bool nUp = false, nDown = false, nLeft = false, nRight = false;
    if (dist >= dz) {
      final angle = math.atan2(ny, nx) * 180 / math.pi; // -180..180
      // Derecha: -67.5..67.5
      if (angle >= -67.5 && angle <= 67.5) nRight = true;
      // Izquierda: >= 112.5 o <= -112.5
      if (angle >= 112.5 || angle <= -112.5) nLeft = true;
      // Abajo: 22.5..157.5
      if (angle >= 22.5 && angle <= 157.5) nDown = true;
      // Arriba: -157.5..-22.5
      if (angle >= -157.5 && angle <= -22.5) nUp = true;
    }

    final batch = <List<int>>[];
    if (nUp != _up) {
      _up = nUp;
      batch.add([4, nUp ? 1 : 0]);
    }
    if (nDown != _down) {
      _down = nDown;
      batch.add([5, nDown ? 1 : 0]);
    }
    if (nLeft != _left) {
      _left = nLeft;
      batch.add([6, nLeft ? 1 : 0]);
    }
    if (nRight != _right) {
      _right = nRight;
      batch.add([7, nRight ? 1 : 0]);
    }

    if (batch.isNotEmpty) {
      if (widget.hapticsEnabled && (nUp || nDown || nLeft || nRight)) {
        HapticFeedback.selectionClick();
      }
      widget.onBatch(batch);
    }
  }

  void _releaseAll() {
    _activePointer = null;
    setState(() => _thumbNorm = Offset.zero);
    final batch = <List<int>>[];
    if (_up) {
      _up = false;
      batch.add([4, 0]);
    }
    if (_down) {
      _down = false;
      batch.add([5, 0]);
    }
    if (_left) {
      _left = false;
      batch.add([6, 0]);
    }
    if (_right) {
      _right = false;
      batch.add([7, 0]);
    }
    if (_lastAxR != 0) {
      _lastAxR = 0;
      batch.add([16, 0]);
    }
    if (_lastAxL != 0) {
      _lastAxL = 0;
      batch.add([17, 0]);
    }
    if (_lastAxD != 0) {
      _lastAxD = 0;
      batch.add([18, 0]);
    }
    if (_lastAxU != 0) {
      _lastAxU = 0;
      batch.add([19, 0]);
    }
    if (batch.isNotEmpty) widget.onBatch(batch);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        if (_activePointer != null) return;
        _activePointer = e.pointer;
        _updateFromLocal(e.localPosition);
      },
      onPointerMove: (e) {
        if (e.pointer != _activePointer) return;
        _updateFromLocal(e.localPosition);
      },
      onPointerUp: (e) {
        if (e.pointer != _activePointer) return;
        _releaseAll();
      },
      onPointerCancel: (e) {
        if (e.pointer != _activePointer) return;
        _releaseAll();
      },
      child: SizedBox(
        width: s,
        height: s,
        child: widget.useAnalog
            ? _buildAnalogVisual(s)
            : _buildDpadVisual(s),
      ),
    );
  }

  Widget _buildAnalogVisual(double s) {
    final knobSize = s * 0.42;
    final maxTravel = (s - knobSize) * 0.42;
    final active = _activePointer != null;

    return Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: s * 0.88,
          height: s * 0.88,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFF13151C).withValues(alpha: 0.72),
            border: Border.all(
              color: active
                  ? widget.accent.withValues(alpha: 0.65)
                  : Colors.white.withValues(alpha: 0.18),
              width: 1.5,
            ),
          ),
        ),
        Transform.translate(
          offset: Offset(
            _thumbNorm.dx * maxTravel,
            _thumbNorm.dy * maxTravel,
          ),
          child: Container(
            width: knobSize,
            height: knobSize,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  active
                      ? widget.accent.withValues(alpha: 0.92)
                      : const Color(0xFF2B2F3D),
                  active
                      ? widget.accent.withValues(alpha: 0.62)
                      : const Color(0xFF181B24),
                ],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: active ? 0.65 : 0.25),
                width: 1.6,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.45),
                  blurRadius: 10,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDpadVisual(double s) {
    final armThick = s * 0.31;
    final armLen = s * 0.88;
    return Stack(
      alignment: Alignment.center,
      children: [
        // Anillo guía sutil para diagonales
        Container(
          width: s * 0.92,
          height: s * 0.92,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.black.withValues(alpha: 0.22),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.08),
              width: 1,
            ),
          ),
        ),
        // Barra vertical de la cruz
        Container(
          width: armThick,
          height: armLen,
          decoration: BoxDecoration(
            color: const Color(0xFF171922).withValues(alpha: 0.88),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.16),
              width: 1.1,
            ),
          ),
        ),
        // Barra horizontal de la cruz
        Container(
          width: armLen,
          height: armThick,
          decoration: BoxDecoration(
            color: const Color(0xFF171922).withValues(alpha: 0.88),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.16),
              width: 1.1,
            ),
          ),
        ),
        // Centro suave
        Container(
          width: armThick * 0.62,
          height: armThick * 0.62,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.black.withValues(alpha: 0.35),
          ),
        ),
        // Indicadores iluminados por dirección
        Positioned(
          top: s * 0.10,
          child: Icon(
            Icons.keyboard_arrow_up_rounded,
            size: armThick * 0.56,
            color: _up ? widget.accent : Colors.white.withValues(alpha: 0.45),
          ),
        ),
        Positioned(
          bottom: s * 0.10,
          child: Icon(
            Icons.keyboard_arrow_down_rounded,
            size: armThick * 0.56,
            color: _down ? widget.accent : Colors.white.withValues(alpha: 0.45),
          ),
        ),
        Positioned(
          left: s * 0.10,
          child: Icon(
            Icons.keyboard_arrow_left_rounded,
            size: armThick * 0.56,
            color: _left ? widget.accent : Colors.white.withValues(alpha: 0.45),
          ),
        ),
        Positioned(
          right: s * 0.10,
          child: Icon(
            Icons.keyboard_arrow_right_rounded,
            size: armThick * 0.56,
            color: _right ? widget.accent : Colors.white.withValues(alpha: 0.45),
          ),
        ),
      ],
    );
  }
}

/// Cluster de botones de acción con soporte multi-touch + **Roll-Over**
/// (deslizar un pulgar sobre dos botones adyacentes los mantiene presionados
/// ambos a la vez, esencial para correr + saltar en plataformas clásicos).
class _FaceButtonsCluster extends StatefulWidget {
  final double size;
  final List<ArcadeFaceButtonDef> buttons;
  final Color accent;
  final bool hapticsEnabled;
  final void Function(List<List<int>> batch) onBatch;

  const _FaceButtonsCluster({
    required this.size,
    required this.buttons,
    required this.accent,
    required this.hapticsEnabled,
    required this.onBatch,
  });

  @override
  State<_FaceButtonsCluster> createState() => _FaceButtonsClusterState();
}

class _FaceButtonsClusterState extends State<_FaceButtonsCluster> {
  final Map<int, Offset> _pointers = {};
  final Set<int> _activeIndices = {};

  void _recomputeButtons() {
    final s = widget.size;
    final baseR = s * 0.18;
    final nextIndices = <int>{};
    final valueByIdx = <int, int>{};

    for (final pos in _pointers.values) {
      // Evaluamos cercanía a cada botón: si el dedo está dentro del radio
      // expandido (1.28x), activa el botón; si está en el puente entre dos
      // botones adyacentes (roll-over), activa ambos simultáneamente.
      for (final b in widget.buttons) {
        final center = Offset(b.normPos.dx * s, b.normPos.dy * s);
        final hitR = baseR * b.sizeFactor * 1.28;
        if ((pos - center).distance <= hitR) {
          nextIndices.add(b.inputIndex);
          valueByIdx[b.inputIndex] = b.pressValue;
        }
      }
    }

    final batch = <List<int>>[];
    bool anyNewPress = false;
    for (final idx in nextIndices) {
      if (!_activeIndices.contains(idx)) {
        batch.add([idx, valueByIdx[idx] ?? 1]);
        anyNewPress = true;
      }
    }
    for (final idx in _activeIndices) {
      if (!nextIndices.contains(idx)) {
        batch.add([idx, 0]);
      }
    }

    if (batch.isNotEmpty) {
      _activeIndices
        ..clear()
        ..addAll(nextIndices);
      if (anyNewPress && widget.hapticsEnabled) {
        HapticFeedback.lightImpact();
      }
      widget.onBatch(batch);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    final baseDia = s * 0.34;

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        _pointers[e.pointer] = e.localPosition;
        _recomputeButtons();
      },
      onPointerMove: (e) {
        if (!_pointers.containsKey(e.pointer)) return;
        _pointers[e.pointer] = e.localPosition;
        _recomputeButtons();
      },
      onPointerUp: (e) {
        _pointers.remove(e.pointer);
        _recomputeButtons();
      },
      onPointerCancel: (e) {
        _pointers.remove(e.pointer);
        _recomputeButtons();
      },
      child: SizedBox(
        width: s,
        height: s,
        child: Stack(
          children: [
            for (final b in widget.buttons)
              Builder(
                builder: (_) {
                  final d = baseDia * b.sizeFactor;
                  final pressed = _activeIndices.contains(b.inputIndex);
                  return Positioned(
                    left: b.normPos.dx * s - d / 2,
                    top: b.normPos.dy * s - d / 2,
                    child: AnimatedScale(
                      duration: const Duration(milliseconds: 55),
                      scale: pressed ? 0.90 : 1.0,
                      child: Container(
                        width: d,
                        height: d,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: pressed
                              ? b.tint.withValues(alpha: 0.85)
                              : const Color(0xFF171922).withValues(alpha: 0.86),
                          border: Border.all(
                            color: pressed
                                ? Colors.white
                                : b.tint.withValues(alpha: 0.55),
                            width: pressed ? 2.0 : 1.5,
                          ),
                          boxShadow: pressed
                              ? [
                                  BoxShadow(
                                    color: b.tint.withValues(alpha: 0.55),
                                    blurRadius: 14,
                                  ),
                                ]
                              : null,
                        ),
                        child: Center(
                          child: Text(
                            b.label,
                            style: TextStyle(
                              color: pressed ? Colors.black : Colors.white,
                              fontSize: d * 0.34,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

class _ShoulderTrigger extends StatelessWidget {
  final String label;
  final bool pressed;
  final Color accent;
  final double width;
  final void Function(bool down) onChanged;

  const _ShoulderTrigger({
    required this.label,
    required this.pressed,
    required this.accent,
    required this.width,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => onChanged(true),
      onPointerUp: (_) => onChanged(false),
      onPointerCancel: (_) => onChanged(false),
      child: AnimatedScale(
        duration: const Duration(milliseconds: 55),
        scale: pressed ? 0.94 : 1.0,
        child: Container(
          width: width,
          height: 40,
          decoration: BoxDecoration(
            color: pressed
                ? accent.withValues(alpha: 0.85)
                : const Color(0xFF171922).withValues(alpha: 0.82),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: pressed
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.22),
              width: 1.3,
            ),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: pressed ? Colors.black : Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SystemPillButton extends StatelessWidget {
  final String label;
  final bool pressed;
  final Color accent;
  final bool toggleMode;
  final void Function(bool down)? onChanged;
  final VoidCallback? onTapToggle;

  const _SystemPillButton({
    required this.label,
    required this.pressed,
    required this.accent,
    this.toggleMode = false,
    this.onChanged,
    this.onTapToggle,
  });

  @override
  Widget build(BuildContext context) {
    final child = AnimatedScale(
      duration: const Duration(milliseconds: 55),
      scale: pressed ? 0.93 : 1.0,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: pressed
              ? accent.withValues(alpha: 0.85)
              : const Color(0xFF171922).withValues(alpha: 0.80),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: pressed
                ? Colors.white
                : Colors.white.withValues(alpha: 0.20),
            width: 1.1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: pressed ? Colors.black : Colors.white.withValues(alpha: 0.9),
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.7,
          ),
        ),
      ),
    );

    if (toggleMode) {
      return GestureDetector(onTap: onTapToggle, child: child);
    }
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => onChanged?.call(true),
      onPointerUp: (_) => onChanged?.call(false),
      onPointerCancel: (_) => onChanged?.call(false),
      child: child,
    );
  }
}
