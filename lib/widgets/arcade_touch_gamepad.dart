import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Configuración avanzada persistente del mando táctil y físico de Inutix Arcade.
///
/// Soporta posicionamiento libre normalizado (0..1) por botón INDIVIDUAL de forma
/// independiente para Horizontal (`buttonPositions`) y Vertical (`portraitButtonPositions`),
/// escala individual (`elementScales`), visibilidad individual (`hiddenElements`),
/// cuadrícula magnética (`snapToGrid`) y remapeo táctil + mando Bluetooth/USB.
@immutable
class ArcadeControlConfig {
  final double padScale; // 0.75..1.35 (D-Pad / Stick global)
  final double faceScale; // 0.75..1.35 (Botones de acción global)
  final double buttonSpacing; // 0.78..1.35 (Separación libre entre botones)
  final double opacity; // 0.18..1.0
  final double deadzone; // 0.08..0.35
  final int hapticLevel; // 0 = Apagada, 1 = Suave, 2 = Fuerte
  final bool leftHanded; // Invierte D-Pad a la derecha y botones a la izquierda
  final bool showBothDpadAndStick; // Mostrar D-Pad y Stick simultáneos (N64/PS1/PSP)
  final String arcadeLayout; // 'capcom6' (6 botones) | 'neogeo' (A/B/C/D)
  final bool showTurboButton; // Botón dedicado de disparo rápido (15 Hz)
  final int turboTargetIndex; // Índice Libretro al que dispara TURBO (default 8 = A)
  final bool showMacroAB; // Botón combo/macro personalizable de 1 dedo
  final List<int> macroIndices; // Índices Libretro del combo (default [8, 0] = A+B)
  final bool swapAB; // Invierte A↔B y X↔Y (estilo Xbox/PS vs Nintendo)
  final String aspectMode; // 'original' | 'wide' | 'stretch'
  final double fastForwardSpeed; // 1.5 | 2.0 | 3.0
  final bool autoSaveOnExit; // Guarda automáticamente en la ranura activa al salir
  final bool snapToGrid; // Cuadrícula magnética de alineación en el editor visual
  // Remapeo táctil (etiqueta/clave de botón -> índice Libretro 0..15)
  final Map<String, int> touchButtonRemap;
  // Posición normalizada (0..1, 0..1) por botón individual en Horizontal
  final Map<String, Offset> buttonPositions;
  // Posición normalizada (0..1, 0..1) por botón individual en Vertical
  final Map<String, Offset> portraitButtonPositions;
  // Escala individual por botón/elemento (0.55..1.75)
  final Map<String, double> elementScales;
  // Elementos ocultos individualmente (ej. 'L2', 'FF', 'face_D', 'SELECT')
  final Set<String> hiddenElements;
  // Remapeo personalizado de mandos físicos Bluetooth/USB (Android keyCode -> bit 0..15)
  final Map<int, int> hwKeyMap;
  final Map<int, String> hwKeyLabels;
  // Offsets legacy (conservados por retrocompatibilidad con perfiles viejos)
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
    this.opacity = 0.74,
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
    this.aspectMode = 'stretch',
    this.fastForwardSpeed = 2.0,
    this.autoSaveOnExit = false,
    this.snapToGrid = true,
    this.touchButtonRemap = const {},
    this.buttonPositions = const {},
    this.portraitButtonPositions = const {},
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
      (elementScales[id] ?? 1.0).clamp(0.55, 1.75);

  bool isElementHidden(String id) => hiddenElements.contains(id);

  Map<String, Offset> positionsFor({required bool landscape}) =>
      landscape ? buttonPositions : portraitButtonPositions;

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
      buttonPositions.isNotEmpty ||
      portraitButtonPositions.isNotEmpty ||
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
    bool? snapToGrid,
    Map<String, int>? touchButtonRemap,
    Map<String, Offset>? buttonPositions,
    Map<String, Offset>? portraitButtonPositions,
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
      buttonSpacing: (buttonSpacing ?? this.buttonSpacing).clamp(0.78, 1.35),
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
      snapToGrid: snapToGrid ?? this.snapToGrid,
      touchButtonRemap: touchButtonRemap ?? this.touchButtonRemap,
      buttonPositions: buttonPositions ?? this.buttonPositions,
      portraitButtonPositions:
          portraitButtonPositions ?? this.portraitButtonPositions,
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

  /// Restablece únicamente un botón/elemento individual (posición, escala y visibilidad).
  ArcadeControlConfig resetElement(String id, {required bool landscape}) {
    final nextLand = Map<String, Offset>.from(buttonPositions);
    final nextPort = Map<String, Offset>.from(portraitButtonPositions);
    if (landscape) {
      nextLand.remove(id);
    } else {
      nextPort.remove(id);
    }
    final nextScales = Map<String, double>.from(elementScales)..remove(id);
    final nextHidden = Set<String>.from(hiddenElements)..remove(id);
    return copyWith(
      buttonPositions: nextLand,
      portraitButtonPositions: nextPort,
      elementScales: nextScales,
      hiddenElements: nextHidden,
    );
  }

  /// Restablece todas las posiciones personalizadas, escalas individuales y ocultos.
  ArcadeControlConfig resetOffsets() => copyWith(
        buttonPositions: const {},
        portraitButtonPositions: const {},
        dpadOffset: Offset.zero,
        stickOffset: Offset.zero,
        faceOffset: Offset.zero,
        leftShoulderOffset: Offset.zero,
        rightShoulderOffset: Offset.zero,
        systemBarOffset: Offset.zero,
        elementScales: const {},
        hiddenElements: const {},
      );

  static Map<String, List<double>> _encodePosMap(Map<String, Offset> map) => {
        for (final e in map.entries)
          e.key: [
            double.parse(e.value.dx.toStringAsFixed(4)),
            double.parse(e.value.dy.toStringAsFixed(4)),
          ],
      };

  static Map<String, Offset> _decodePosMap(dynamic raw) {
    final out = <String, Offset>{};
    if (raw is Map) {
      for (final e in raw.entries) {
        final v = e.value;
        if (v is List && v.length >= 2) {
          final x = (v[0] as num?)?.toDouble();
          final y = (v[1] as num?)?.toDouble();
          if (x != null && y != null) {
            out[e.key.toString()] =
                Offset(x.clamp(0.02, 0.98), y.clamp(0.02, 0.98));
          }
        }
      }
    }
    return out;
  }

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
        'aspectModeV2': true,
        'fastForwardSpeed': fastForwardSpeed,
        'autoSaveOnExit': autoSaveOnExit,
        'snapToGrid': snapToGrid,
        'touchButtonRemap': touchButtonRemap,
        'buttonPositions': _encodePosMap(buttonPositions),
        'portraitButtonPositions': _encodePosMap(portraitButtonPositions),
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
          if (v != null) scales[e.key.toString()] = v.clamp(0.55, 1.75);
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
        buttonSpacing: d('buttonSpacing', 1.0).clamp(0.78, 1.35),
        opacity: d('opacity', 0.74).clamp(0.18, 1.0),
        deadzone: d('deadzone', 0.16).clamp(0.08, 0.35),
        hapticLevel: ((m['hapticLevel'] as num?)?.toInt() ?? 1).clamp(0, 2),
        leftHanded: m['leftHanded'] == true,
        showBothDpadAndStick: m['showBothDpadAndStick'] == true,
        arcadeLayout: (m['arcadeLayout'] ?? 'capcom6').toString(),
        showTurboButton: m['showTurboButton'] == true,
        turboTargetIndex:
            ((m['turboTargetIndex'] as num?)?.toInt() ?? 8).clamp(0, 15),
        showMacroAB: m['showMacroAB'] == true,
        macroIndices: macro.isEmpty ? const [8, 0] : macro,
        swapAB: m['swapAB'] == true,
        aspectMode: (m['aspectModeV2'] != true &&
                (m['aspectMode'] == null || m['aspectMode'] == 'original'))
            ? 'stretch'
            : (m['aspectMode'] ?? 'stretch').toString(),
        fastForwardSpeed: d('fastForwardSpeed', 2.0).clamp(1.25, 3.5),
        autoSaveOnExit: m['autoSaveOnExit'] == true,
        snapToGrid: m['snapToGrid'] != false,
        touchButtonRemap: remap,
        buttonPositions: _decodePosMap(m['buttonPositions']),
        portraitButtonPositions: _decodePosMap(m['portraitButtonPositions']),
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

/// Definición de un botón de acción virtual por consola.
class ArcadeFaceButtonDef {
  final String label;
  final int inputIndex;
  final Offset normPos; // Posición relativa canónica 0..1 dentro del cluster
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

enum _ControlKind { dpad, stick, face, shoulder, pill }

class _PlacedControl {
  final String id;
  final String label;
  final _ControlKind kind;
  final Offset center; // Coordenada real en px sobre el lienzo
  final Size size;
  final Color tint;
  final int inputIndex;
  final int pressValue;
  final bool hidden;

  const _PlacedControl({
    required this.id,
    required this.label,
    required this.kind,
    required this.center,
    required this.size,
    required this.tint,
    this.inputIndex = -1,
    this.pressValue = 1,
    this.hidden = false,
  });

  bool get isCircular =>
      kind == _ControlKind.face ||
      kind == _ControlKind.dpad ||
      kind == _ControlKind.stick;

  double get radius => math.min(size.width, size.height) / 2;
}

/// Controlador Táctil Pro a Lienzo Libre (estilo PPSSPP / DuckStation / AetherSX2).
///
/// - **Cero cajas/contenedores fijos:** cada botón (A, B, X, Y, L1, L2, R1, R2,
///   SELECT/FICHA, START, 2×, TURBO, COMBO, D-Pad, Stick) vive libremente sobre
///   la pantalla completa sin recortarse ni deformarse al cambiar tamaño o separación.
/// - **Editor visual individual:** toca cualquier botón para moverlo libremente con
///   guías magnéticas de alineación, pellizca o usa la barra para redimensionar ese
///   botón individualmente (55%–175%) u ocultarlo/mostrarlo.
/// - **Multi-touch deslizante (Roll-Over):** deslizar el pulgar entre dos botones
///   adyacentes presiona ambos con precisión de emulador dedicado.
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
  final ValueChanged<double>? onSelectedElementNormY;
  final void Function(ArcadeControlConfig updated)? onEditConfigChanged;
  final void Function(List<List<int>> batchPairs) onInputBatch;

  /// Habilita arrastre táctil sobre el área libre de video para mover la cámara
  /// (`analogRX/RY`, índices 20..23). Se desactiva al conectar un mando físico.
  final bool touchCameraEnabled;

  /// Multiplicador de sensibilidad del arrastre táctil de cámara (por defecto 1.25).
  final double touchCameraSensitivity;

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
    this.onSelectedElementNormY,
    this.onEditConfigChanged,
    this.touchCameraEnabled = false,
    this.touchCameraSensitivity = 1.25,
  });

  /// Convierte un desplazamiento táctil (px desde el punto de toque inicial) en
  /// ejes Libretro de stick derecho (`RX`/`RY` en `-32767..32767`), respetando
  /// deadzone y sensibilidad.
  static ({int rx, int ry}) computeTouchCameraAxes(
    Offset delta, {
    double sensitivity = 1.25,
    double deadzone = 0.16,
    double maxRadius = 64.0,
  }) {
    if (maxRadius <= 0) return (rx: 0, ry: 0);
    final dx = delta.dx / maxRadius;
    final dy = delta.dy / maxRadius;
    final dist = math.sqrt(dx * dx + dy * dy);
    final dz = deadzone.clamp(0.05, 0.45);
    if (dist < dz) return (rx: 0, ry: 0);
    final scaledDist = (dist * sensitivity.clamp(0.4, 3.0)).clamp(0.0, 1.0);
    final scale = dist > 0.0001 ? scaledDist / dist : 0.0;
    final rx = (dx * scale * 32767).round().clamp(-32767, 32767);
    final ry = (dy * scale * 32767).round().clamp(-32767, 32767);
    return (rx: rx, ry: ry);
  }

  /// Zona de exclusión del minimapa/radar de GTA San Andreas (esquina inferior
  /// izquierda en modo normal, o inferior derecha en modo zurdo).
  static bool isInMinimapExclusionZone(
    Offset pos,
    double width,
    double height, {
    required bool landscape,
    required bool leftHanded,
  }) {
    if (width <= 0 || height <= 0) return false;
    final inY = pos.dy >= height * (landscape ? 0.56 : 0.52);
    if (!inY) return false;
    return leftHanded ? pos.dx >= width * 0.76 : pos.dx <= width * 0.24;
  }

  /// Nombre humano legible para la barra flotante del Editor Visual.
  static String displayNameForElement(String id, {String consoleId = ''}) {
    final isXbox = consoleId == 'xbox' || consoleId == 'xbox360';
    if (id == 'dpad') return 'Cruceta (D-Pad)';
    if (id == 'stick') {
      return (consoleId == 'ps2' || isXbox || consoleId == 'switch')
          ? 'Stick Izquierdo (Mov.)'
          : 'Stick Analógico';
    }
    if (id == 'stick_r') return 'Stick Derecho (Cámara)';
    if (id == 'SELECT') {
      if (consoleId == 'arcade') return 'Ficha';
      if (consoleId == 'md') return 'Mode';
      if (isXbox) return 'Back';
      return 'Select';
    }
    if (id == 'START') return 'Start';
    if (id == 'FF') return 'Velocidad';
    if (id == 'TURBO') return 'Turbo';
    if (id == 'MACRO') return 'Combo';
    if (id == 'L' || id == 'L1' || id == 'L2' || id == 'Z' || id == 'R' ||
        id == 'R1' || id == 'R2') {
      if (isXbox) {
        if (id == 'L1') return 'Gatillo LB';
        if (id == 'L2') return 'Gatillo LT';
        if (id == 'R1') return 'Gatillo RB';
        if (id == 'R2') return 'Gatillo RT';
      }
      return 'Gatillo $id';
    }
    if (id.startsWith('face_')) {
      return 'Botón ${id.substring(5)}';
    }
    return id;
  }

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
            sizeFactor: 0.82,
            tint: Color(0xFF94A3B8),
          ),
          ArcadeFaceButtonDef(
            label: 'Y',
            inputIndex: 9,
            normPos: Offset(0.50, 0.18),
            sizeFactor: 0.82,
            tint: Color(0xFF94A3B8),
          ),
          ArcadeFaceButtonDef(
            label: 'Z',
            inputIndex: 11,
            normPos: Offset(0.82, 0.24),
            sizeFactor: 0.82,
            tint: Color(0xFF94A3B8),
          ),
          ArcadeFaceButtonDef(
            label: 'A',
            inputIndex: 1,
            normPos: Offset(0.16, 0.72),
            sizeFactor: 0.96,
            tint: Color(0xFF60A5FA),
          ),
          ArcadeFaceButtonDef(
            label: 'B',
            inputIndex: 0,
            normPos: Offset(0.50, 0.64),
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
          ArcadeFaceButtonDef(
            label: 'C▲',
            inputIndex: 23,
            normPos: Offset(0.64, 0.10),
            sizeFactor: 0.68,
            tint: Color(0xFFFACC15),
            pressValue: 32767,
          ),
          ArcadeFaceButtonDef(
            label: 'C◀',
            inputIndex: 21,
            normPos: Offset(0.42, 0.27),
            sizeFactor: 0.68,
            tint: Color(0xFFFACC15),
            pressValue: 32767,
          ),
          ArcadeFaceButtonDef(
            label: 'C▶',
            inputIndex: 20,
            normPos: Offset(0.86, 0.27),
            sizeFactor: 0.68,
            tint: Color(0xFFFACC15),
            pressValue: 32767,
          ),
          ArcadeFaceButtonDef(
            label: 'C▼',
            inputIndex: 22,
            normPos: Offset(0.64, 0.44),
            sizeFactor: 0.68,
            tint: Color(0xFFFACC15),
            pressValue: 32767,
          ),
          ArcadeFaceButtonDef(
            label: 'B',
            inputIndex: 1,
            normPos: Offset(0.20, 0.68),
            sizeFactor: 1.02,
            tint: Color(0xFF34D399),
          ),
          ArcadeFaceButtonDef(
            label: 'A',
            inputIndex: 0,
            normPos: Offset(0.54, 0.84),
            sizeFactor: 1.08,
            tint: Color(0xFF60A5FA),
          ),
        ];
      case 'ps1':
      case 'ps2':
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
      case 'xbox':
      case 'xbox360':
        return const [
          ArcadeFaceButtonDef(
            label: 'Y',
            inputIndex: 9,
            normPos: Offset(0.50, 0.16),
            tint: Color(0xFFFACC15),
          ),
          ArcadeFaceButtonDef(
            label: 'X',
            inputIndex: 1,
            normPos: Offset(0.18, 0.48),
            tint: Color(0xFF3B82F6),
          ),
          ArcadeFaceButtonDef(
            label: 'B',
            inputIndex: 8,
            normPos: Offset(0.82, 0.48),
            tint: Color(0xFFEF4444),
          ),
          ArcadeFaceButtonDef(
            label: 'A',
            inputIndex: 0,
            normPos: Offset(0.50, 0.80),
            tint: Color(0xFF22C55E),
          ),
        ];
      case 'nds':
      case '3ds':
      case 'wiiu':
      case 'switch':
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
          return const [
            ArcadeFaceButtonDef(
              label: 'A',
              inputIndex: 0,
              normPos: Offset(0.08, 0.74),
              sizeFactor: 0.94,
              tint: Color(0xFFF87171),
            ),
            ArcadeFaceButtonDef(
              label: 'B',
              inputIndex: 8,
              normPos: Offset(0.36, 0.58),
              sizeFactor: 0.94,
              tint: Color(0xFFFBBF24),
            ),
            ArcadeFaceButtonDef(
              label: 'C',
              inputIndex: 1,
              normPos: Offset(0.64, 0.42),
              sizeFactor: 0.94,
              tint: Color(0xFF34D399),
            ),
            ArcadeFaceButtonDef(
              label: 'D',
              inputIndex: 9,
              normPos: Offset(0.92, 0.26),
              sizeFactor: 0.94,
              tint: Color(0xFF60A5FA),
            ),
          ];
        }
        return const [
          ArcadeFaceButtonDef(
            label: 'LP',
            inputIndex: 1,
            normPos: Offset(0.14, 0.26),
            sizeFactor: 0.90,
            tint: Color(0xFF60A5FA),
          ),
          ArcadeFaceButtonDef(
            label: 'MP',
            inputIndex: 9,
            normPos: Offset(0.50, 0.18),
            sizeFactor: 0.90,
            tint: Color(0xFF34D399),
          ),
          ArcadeFaceButtonDef(
            label: 'HP',
            inputIndex: 10,
            normPos: Offset(0.86, 0.26),
            sizeFactor: 0.90,
            tint: Color(0xFFA78BFA),
          ),
          ArcadeFaceButtonDef(
            label: 'LK',
            inputIndex: 0,
            normPos: Offset(0.14, 0.72),
            sizeFactor: 0.94,
            tint: Color(0xFFFBBF24),
          ),
          ArcadeFaceButtonDef(
            label: 'MK',
            inputIndex: 8,
            normPos: Offset(0.50, 0.64),
            sizeFactor: 0.94,
            tint: Color(0xFFF87171),
          ),
          ArcadeFaceButtonDef(
            label: 'HK',
            inputIndex: 11,
            normPos: Offset(0.86, 0.72),
            sizeFactor: 0.94,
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
            normPos: Offset(0.24, 0.64),
            sizeFactor: 1.08,
            tint: Color(0xFFFBBF24),
          ),
          ArcadeFaceButtonDef(
            label: 'A',
            inputIndex: 8,
            normPos: Offset(0.76, 0.36),
            sizeFactor: 1.08,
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
      consoleId == 'ps2' ||
      consoleId == 'psp' ||
      consoleId == 'nds' ||
      consoleId == '3ds' ||
      consoleId == 'wii' ||
      consoleId == 'gc' ||
      consoleId == 'dc' ||
      consoleId == 'saturn' ||
      consoleId == 'xbox' ||
      consoleId == 'xbox360' ||
      consoleId == 'wiiu' ||
      consoleId == 'switch';

  static bool hasDualTriggers(String consoleId) =>
      consoleId == 'ps1' ||
      consoleId == 'ps2' ||
      consoleId == 'gc' ||
      consoleId == 'wii' ||
      consoleId == '3ds' ||
      consoleId == 'xbox' ||
      consoleId == 'xbox360' ||
      consoleId == 'wiiu' ||
      consoleId == 'switch';

  static bool hasZTrigger(String consoleId) => consoleId == 'n64';

  static bool hasSelectButton(String consoleId) => consoleId != 'n64';

  @override
  State<ArcadeTouchGamepad> createState() => _ArcadeTouchGamepadState();
}

class _ArcadeTouchGamepadState extends State<ArcadeTouchGamepad> {
  // Punteros activos para botones de acción (multi-touch + roll-over libre en toda la pantalla)
  final Map<int, Offset> _facePointers = {};
  final Set<int> _activeFaceIndices = {};
  // Botones simples (gatillos, select, start)
  final Set<int> _pressedSimple = {};
  bool _fastForwardActive = false;
  bool _autofireHeld = false;
  bool _autofirePulse = false;
  Timer? _autofireTimer;
  bool _macroABHeld = false;

  // Estado interactivo del editor visual (arrastre fluido + pellizco + líneas guía)
  double? _pinchStartScale;
  Offset? _dragRawCenter;
  double? _guideLineX;
  double? _guideLineY;
  List<_PlacedControl> _lastPlacedFace = const [];
  // Arrastre táctil de cámara (stick derecho R / índices 20..23) sobre el área de video
  int? _cameraPointer;
  Offset? _cameraOrigin;
  int _lastCamRx = 0;
  int _lastCamRy = 0;

  ArcadeControlConfig get _cfg =>
      widget.config ??
      ArcadeControlConfig(
        padScale: widget.controlScale,
        faceScale: widget.controlScale,
        opacity: widget.opacity,
        hapticLevel: widget.hapticsEnabled ? 1 : 0,
      );

  @override
  void didUpdateWidget(covariant ArcadeTouchGamepad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.touchCameraEnabled && !widget.touchCameraEnabled) ||
        (!oldWidget.editMode && widget.editMode)) {
      _releaseTouchCamera();
    }
  }

  @override
  void dispose() {
    _autofireTimer?.cancel();
    _releaseTouchCamera();
    super.dispose();
  }

  void _emitTouchCamera(int rx, int ry) {
    if (rx == _lastCamRx && ry == _lastCamRy) return;
    _lastCamRx = rx;
    _lastCamRy = ry;
    widget.onInputBatch([
      [20, rx > 0 ? rx : 0],
      [21, rx < 0 ? -rx : 0],
      [22, ry > 0 ? ry : 0],
      [23, ry < 0 ? -ry : 0],
    ]);
  }

  void _releaseTouchCamera() {
    _cameraPointer = null;
    _cameraOrigin = null;
    if (_lastCamRx != 0 || _lastCamRy != 0) {
      _emitTouchCamera(0, 0);
    }
  }

  bool _hitsAnyVisibleControl(Offset pos, List<_PlacedControl> allItems) {
    for (final it in allItems) {
      if (it.hidden) continue;
      if (it.isCircular) {
        if ((pos - it.center).distance <= it.radius * 1.24) return true;
      } else {
        final rect = Rect.fromCenter(
          center: it.center,
          width: it.size.width,
          height: it.size.height,
        ).inflate(10.0);
        if (rect.contains(pos)) return true;
      }
    }
    return false;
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
        ? _pressedSimple.add(inputIndex)
        : _pressedSimple.remove(inputIndex);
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
    final targets =
        _cfg.macroIndices.isEmpty ? const [8, 0] : _cfg.macroIndices;
    widget.onInputBatch([
      for (final idx in targets) [idx, down ? 1 : 0],
    ]);
    if (mounted) setState(() {});
  }

  void _toggleFastForward() {
    if (widget.editMode) return;
    _haptic(strong: true);
    setState(() => _fastForwardActive = !_fastForwardActive);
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
    if (widget.consoleId == 'xbox' || widget.consoleId == 'xbox360') {
      return 'BACK';
    }
    return 'SELECT';
  }

  String _fastForwardLabel() {
    final s = _cfg.fastForwardSpeed;
    if ((s - s.roundToDouble()).abs() < 0.05) return '${s.round()}×';
    return '${s.toStringAsFixed(1)}×';
  }

  List<ArcadeFaceButtonDef> _resolvedFaceDefs() {
    final base = ArcadeTouchGamepad.faceButtonsFor(
      widget.consoleId,
      arcadeLayout: _cfg.arcadeLayout,
    );
    final isXbox =
        widget.consoleId == 'xbox' || widget.consoleId == 'xbox360';
    return base.map((b) {
      int idx = _cfg.touchButtonRemap[b.label] ?? b.inputIndex;
      if (!_cfg.touchButtonRemap.containsKey(b.label) &&
          _cfg.swapAB &&
          !isXbox) {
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
      return ArcadeFaceButtonDef(
        label: b.label,
        inputIndex: idx,
        normPos: b.normPos,
        sizeFactor: b.sizeFactor,
        tint: b.tint,
        pressValue: b.pressValue,
      );
    }).toList();
  }

  void _recomputeFacePointers() {
    if (widget.editMode) return;
    final nextIndices = <int>{};
    final valueByIdx = <int, int>{};

    for (final pos in _facePointers.values) {
      for (final item in _lastPlacedFace) {
        if (item.hidden) continue;
        final hitR = item.radius * 1.24;
        if ((pos - item.center).distance <= hitR) {
          nextIndices.add(item.inputIndex);
          valueByIdx[item.inputIndex] = item.pressValue;
        }
      }
    }

    final batch = <List<int>>[];
    bool anyNew = false;
    for (final idx in nextIndices) {
      if (!_activeFaceIndices.contains(idx)) {
        batch.add([idx, valueByIdx[idx] ?? 1]);
        anyNew = true;
      }
    }
    for (final idx in _activeFaceIndices) {
      if (!nextIndices.contains(idx)) {
        batch.add([idx, 0]);
      }
    }

    if (batch.isNotEmpty) {
      _activeFaceIndices
        ..clear()
        ..addAll(nextIndices);
      if (anyNew) _haptic(strong: true);
      widget.onInputBatch(batch);
      if (mounted) setState(() {});
    }
  }

  /// Calcula la geometría real a lienzo completo (W × H) de CADA botón individual,
  /// sin contenedores fijos que recorten ni deformen los botones al crecer o separarse.
  List<_PlacedControl> _computeLayout(double W, double H) {
    final cfg = _cfg;
    final land = widget.landscape;
    final leftHanded = cfg.leftHanded;
    final padScale = cfg.padScale.clamp(0.75, 1.35);
    final faceScale = cfg.faceScale.clamp(0.75, 1.35);
    final spacing = cfg.buttonSpacing.clamp(0.78, 1.35);
    final posMap = cfg.positionsFor(landscape: land);
    final margin = land ? 12.0 : 10.0;

    Offset clampCenter(Offset c, Size sz) {
      final hw = sz.width / 2;
      final hh = sz.height / 2;
      final minX = math.min(W / 2, hw + 4);
      final maxX = math.max(W / 2, W - hw - 4);
      final minY = math.min(H / 2, hh + 4);
      final maxY = math.max(H / 2, H - hh - 4);
      return Offset(c.dx.clamp(minX, maxX), c.dy.clamp(minY, maxY));
    }

    Offset resolveCenter(String id, Offset defaultCenter, Size sz) {
      final saved = posMap[id];
      if (saved != null) {
        return clampCenter(Offset(saved.dx * W, saved.dy * H), sz);
      }
      return clampCenter(defaultCenter, sz);
    }

    final items = <_PlacedControl>[];

    // ── 1. D-Pad y/o Stick Analógico (+ Stick Derecho cámara en PS2/Xbox/Wii U/Switch) ──
    final bool hasDualSticks = widget.consoleId == 'ps2' ||
        widget.consoleId == 'xbox' ||
        widget.consoleId == 'xbox360' ||
        widget.consoleId == 'wiiu' ||
        widget.consoleId == 'switch';
    final bool dualPad = cfg.showBothDpadAndStick;
    final rawPad = (land
            ? math.min(W * 0.28, H * 0.50)
            : math.min(W * 0.42, H * 0.58))
        .clamp(110.0, 174.0) *
        padScale *
        (dualPad ? 0.80 : 1.0);

    if (dualPad) {
      final maxPad = math.max(74.0, math.min(W * 0.48, H * 0.72));
      final dpadSize = (rawPad * cfg.scaleForElement('dpad'))
          .clamp(74.0, maxPad)
          .toDouble();
      final stickSize = (rawPad * cfg.scaleForElement('stick'))
          .clamp(74.0, maxPad)
          .toDouble();

      final defDpadX = land
          ? (leftHanded ? W - margin - dpadSize / 2 : margin + dpadSize / 2)
          : (leftHanded ? W * 0.80 : W * 0.20);
      final defDpadY =
          land ? (H - margin - stickSize * 0.98 - dpadSize * 0.52) : H * 0.38;

      final defStickX = land
          ? (leftHanded
              ? W - margin - stickSize * 0.96
              : margin + stickSize * 0.96)
          : (leftHanded ? W * 0.66 : W * 0.34);
      final defStickY = land ? (H - margin - stickSize / 2) : H * 0.68;

      final dSz = Size(dpadSize, dpadSize);
      final sSz = Size(stickSize, stickSize);
      items.add(_PlacedControl(
        id: 'dpad',
        label: 'D-Pad',
        kind: _ControlKind.dpad,
        center: resolveCenter('dpad', Offset(defDpadX, defDpadY), dSz),
        size: dSz,
        tint: widget.accent,
        hidden: cfg.isElementHidden('dpad'),
      ));
      items.add(_PlacedControl(
        id: 'stick',
        label: 'Stick',
        kind: _ControlKind.stick,
        center: resolveCenter('stick', Offset(defStickX, defStickY), sSz),
        size: sSz,
        tint: const Color(0xFF38BDF8),
        hidden: cfg.isElementHidden('stick'),
      ));
    } else {
      // Respeta siempre `widget.useAnalogStick`: en PS2 permite alternar en vivo
      // entre Stick Izquierdo y Cruceta digital (necesaria para trucos en GTA SA).
      final useLeftStick = widget.useAnalogStick;
      final padId = useLeftStick ? 'stick' : 'dpad';
      final maxPad = math.max(78.0, math.min(W * 0.48, H * 0.74));
      final padSize = (rawPad * cfg.scaleForElement(padId))
          .clamp(78.0, maxPad)
          .toDouble();
      final pSz = Size(padSize, padSize);
      final defX = land
          ? (leftHanded ? W - margin - padSize / 2 - 4 : margin + padSize / 2 + 4)
          : (leftHanded ? W * 0.75 : W * 0.25);
      final defY = land ? (H - margin - padSize / 2 - 6) : H * 0.50;
      items.add(_PlacedControl(
        id: padId,
        label: useLeftStick ? 'Stick' : 'D-Pad',
        kind: useLeftStick ? _ControlKind.stick : _ControlKind.dpad,
        center: resolveCenter(padId, Offset(defX, defY), pSz),
        size: pSz,
        tint: widget.accent,
        hidden: cfg.isElementHidden(padId),
      ));
    }

    // En consolas dual-stick (PS2, Xbox, Xbox 360, Wii U) mostrar siempre stick derecho para cámara.
    if (hasDualSticks) {
      final rStickSize = (rawPad * 0.68 * cfg.scaleForElement('stick_r'))
          .clamp(72.0, math.max(72.0, math.min(W * 0.26, 112.0)))
          .toDouble();
      final rSz = Size(rStickSize, rStickSize);
      final defRX = land
          ? (leftHanded ? W * 0.31 : W * 0.69)
          : (leftHanded ? W * 0.28 : W * 0.72);
      final defRY = land
          ? (H - margin - 38 - rStickSize / 2)
          : (H - 42 - rStickSize / 2);
      items.add(_PlacedControl(
        id: 'stick_r',
        label: 'Cámara',
        kind: _ControlKind.stick,
        center: resolveCenter('stick_r', Offset(defRX, defRY), rSz),
        size: rSz,
        tint: const Color(0xFF38BDF8),
        hidden: cfg.isElementHidden('stick_r'),
      ));
    }

    // ── 2. Botones de acción INDIVIDUALES (cero caja fija!) ───────────────
    final faceDefs = _resolvedFaceDefs();
    final baseBtnDia = (land
            ? math.min(W * 0.086, H * 0.165)
            : math.min(W * 0.155, H * 0.185))
        .clamp(44.0, 66.0);

    final bool wideCluster =
        (widget.consoleId == 'arcade' || widget.consoleId == 'md');
    final rawSpanX = baseBtnDia * (wideCluster ? 3.05 : 2.65) * faceScale * spacing;
    final rawSpanY = baseBtnDia * (wideCluster ? 2.55 : 2.65) * faceScale * spacing;

    // Limitamos el span del cluster SOLO si excedería la mitad útil de la pantalla
    // para que los botones jamás choquen ni se aplasten contra el borde.
    final maxClusterW = W * (land ? 0.42 : 0.48);
    final maxClusterH = H * (land ? 0.62 : 0.58);
    final maxBtnDia = baseBtnDia * faceScale * 1.15;
    final spanX = math.min(rawSpanX, math.max(80.0, maxClusterW - maxBtnDia));
    final spanY = math.min(rawSpanY, math.max(80.0, maxClusterH - maxBtnDia));

    // Calculamos primero las posiciones relativas al origen (0,0) y su bounding box real
    final relPositions = <Offset>[];
    final btnSizes = <double>[];
    double minX = double.infinity, maxX = double.negativeInfinity;
    double minY = double.infinity, maxY = double.negativeInfinity;

    for (final b in faceDefs) {
      final id = 'face_${b.label}';
      final elScale = cfg.scaleForElement(id);
      final d = (baseBtnDia * faceScale * b.sizeFactor * elScale)
          .clamp(34.0, math.max(34.0, math.min(W * 0.24, 118.0)))
          .toDouble();
      final rx = (b.normPos.dx - 0.5) * spanX;
      final ry = (b.normPos.dy - 0.5) * spanY;
      relPositions.add(Offset(rx, ry));
      btnSizes.add(d);
      minX = math.min(minX, rx - d / 2);
      maxX = math.max(maxX, rx + d / 2);
      minY = math.min(minY, ry - d / 2);
      maxY = math.max(maxY, ry + d / 2);
    }

    // Anclamos el centroide del cluster para que quede impecable y 100% dentro de pantalla
    final double anchorX = leftHanded
        ? (margin + 6 - minX)
        : (W - margin - 6 - maxX);
    final double anchorY = land
        ? (H - margin - 14 - maxY)
        : (H * 0.50 - (minY + maxY) / 2);

    for (int i = 0; i < faceDefs.length; i++) {
      final b = faceDefs[i];
      final id = 'face_${b.label}';
      final d = btnSizes[i];
      final sz = Size(d, d);
      final defCenter = Offset(
        anchorX + relPositions[i].dx,
        anchorY + relPositions[i].dy,
      );
      items.add(_PlacedControl(
        id: id,
        label: b.label,
        kind: _ControlKind.face,
        center: resolveCenter(id, defCenter, sz),
        size: sz,
        tint: b.tint,
        inputIndex: b.inputIndex,
        pressValue: b.pressValue,
        hidden: cfg.isElementHidden(id),
      ));
    }

    // ── 3. Gatillos INDIVIDUALES (L/L1, L2, Z, R/R1, R2) ──────────────────
    final hasLR = ArcadeTouchGamepad.hasShoulders(widget.consoleId);
    final hasDualLR = ArcadeTouchGamepad.hasDualTriggers(widget.consoleId);
    final hasZ = ArcadeTouchGamepad.hasZTrigger(widget.consoleId);
    final avgScale = ((padScale + faceScale) / 2).clamp(0.82, 1.28);

    if (hasLR) {
      final baseTrW = (land ? 76.0 : (hasDualLR ? 60.0 : 78.0)) * avgScale;
      final baseTrH = (land ? 36.0 : 32.0) * avgScale.clamp(0.9, 1.15);
      final topY = land ? (52.0 + baseTrH / 2) : (6.0 + baseTrH / 2);

      void addTrigger({
        required String id,
        required String label,
        required int idx,
        required Color tint,
        required Offset defCenter,
      }) {
        final s = cfg.scaleForElement(id);
        final sz = Size((baseTrW * s).clamp(44.0, 148.0),
            (baseTrH * s).clamp(26.0, 66.0));
        items.add(_PlacedControl(
          id: id,
          label: label,
          kind: _ControlKind.shoulder,
          center: resolveCenter(id, defCenter, sz),
          size: sz,
          tint: tint,
          inputIndex: idx,
          hidden: cfg.isElementHidden(id),
        ));
      }

      final isXboxStyle =
          widget.consoleId == 'xbox' || widget.consoleId == 'xbox360';
      final lId = hasDualLR ? 'L1' : 'L';
      final rId = hasDualLR ? 'R1' : 'R';
      final lLabel = isXboxStyle ? 'LB' : lId;
      final rLabel = isXboxStyle ? 'RB' : rId;
      final lX = leftHanded ? W - margin - baseTrW / 2 : margin + baseTrW / 2;
      final rX = leftHanded ? margin + baseTrW / 2 : W - margin - baseTrW / 2;

      addTrigger(
        id: lId,
        label: lLabel,
        idx: _resolveShoulderIndex('L1', 10),
        tint: widget.accent,
        defCenter: Offset(lX, topY),
      );
      addTrigger(
        id: rId,
        label: rLabel,
        idx: _resolveShoulderIndex('R1', 11),
        tint: widget.accent,
        defCenter: Offset(rX, topY),
      );

      if (hasDualLR) {
        final l2X = land
            ? lX
            : (leftHanded ? lX - baseTrW - 8 : lX + baseTrW + 8);
        final r2X = land
            ? rX
            : (leftHanded ? rX + baseTrW + 8 : rX - baseTrW - 8);
        final secY = land ? (topY + baseTrH + 10) : topY;
        addTrigger(
          id: 'L2',
          label: isXboxStyle ? 'LT' : 'L2',
          idx: _resolveShoulderIndex('L2', 12),
          tint: const Color(0xFF38BDF8),
          defCenter: Offset(l2X, secY),
        );
        addTrigger(
          id: 'R2',
          label: isXboxStyle ? 'RT' : 'R2',
          idx: _resolveShoulderIndex('R2', 13),
          tint: const Color(0xFF38BDF8),
          defCenter: Offset(r2X, secY),
        );
      } else if (hasZ) {
        final zX = land
            ? lX
            : (leftHanded ? lX - baseTrW - 8 : lX + baseTrW + 8);
        final zY = land ? (topY + baseTrH + 10) : topY;
        addTrigger(
          id: 'Z',
          label: 'Z',
          idx: _resolveShoulderIndex('Z', 12),
          tint: const Color(0xFF60A5FA),
          defCenter: Offset(zX, zY),
        );
      }
    }

    // ── 4. Botones de sistema INDIVIDUALES (SELECT/FICHA, START, 2×, TURBO, MACRO)
    final pills = <({String id, String label, int idx, Color tint})>[
      if (ArcadeTouchGamepad.hasSelectButton(widget.consoleId))
        (id: 'SELECT', label: _selectLabel(), idx: 2, tint: widget.accent),
      (id: 'START', label: 'START', idx: 3, tint: widget.accent),
      (id: 'FF', label: _fastForwardLabel(), idx: 27, tint: widget.accent),
      if (cfg.showTurboButton)
        (
          id: 'TURBO',
          label: 'TURBO',
          idx: -2,
          tint: const Color(0xFFF59E0B),
        ),
      if (cfg.showMacroAB)
        (
          id: 'MACRO',
          label: cfg.macroLabel,
          idx: -3,
          tint: const Color(0xFF10B981),
        ),
    ];

    final pillWidths = <double>[];
    final pillHeights = <double>[];
    for (final p in pills) {
      final s = cfg.scaleForElement(p.id);
      final baseW = (p.label.length * 8.2 + 24.0).clamp(52.0, 96.0);
      pillWidths.add((baseW * s).clamp(40.0, 150.0));
      pillHeights.add((30.0 * s).clamp(24.0, 56.0));
    }

    const gap = 10.0;
    final totalPillW = pillWidths.fold<double>(0, (a, b) => a + b) +
        gap * math.max(0, pills.length - 1);
    double cursorX = (W - totalPillW) / 2;
    final pillY = H - (land ? 22.0 : 20.0);

    for (int i = 0; i < pills.length; i++) {
      final p = pills[i];
      final sz = Size(pillWidths[i], pillHeights[i]);
      final defCenter = Offset(cursorX + sz.width / 2, pillY);
      cursorX += sz.width + gap;
      items.add(_PlacedControl(
        id: p.id,
        label: p.label,
        kind: _ControlKind.pill,
        center: resolveCenter(p.id, defCenter, sz),
        size: sz,
        tint: p.tint,
        inputIndex: p.idx,
        hidden: cfg.isElementHidden(p.id),
      ));
    }

    return items;
  }

  void _updateElementPosition(
    _PlacedControl item,
    Offset delta,
    double W,
    double H,
    List<_PlacedControl> allItems,
  ) {
    final cb = widget.onEditConfigChanged;
    if (cb == null) return;

    final hw = item.size.width / 2;
    final hh = item.size.height / 2;
    final minX = math.min(W / 2, hw + 4);
    final maxX = math.max(W / 2, W - hw - 4);
    final minY = math.min(H / 2, hh + 4);
    final maxY = math.max(H / 2, H - hh - 4);

    // Acumulador fluido sin redondear para que el arrastre nunca se trabe en la cuadrícula
    final raw = (_dragRawCenter ?? item.center) + delta;
    final clampedRaw = Offset(raw.dx.clamp(minX, maxX), raw.dy.clamp(minY, maxY));
    _dragRawCenter = clampedRaw;

    var nx = clampedRaw.dx;
    var ny = clampedRaw.dy;

    // Guías magnéticas de alineación con otros botones (±6 px)
    double? snapX;
    double? snapY;
    for (final other in allItems) {
      if (other.id == item.id) continue;
      if ((nx - other.center.dx).abs() <= 6.0 && snapX == null) {
        nx = other.center.dx;
        snapX = other.center.dx;
      }
      if ((ny - other.center.dy).abs() <= 6.0 && snapY == null) {
        ny = other.center.dy;
        snapY = other.center.dy;
      }
    }

    // Snap suave a cuadrícula de 2% cuando no se alineó a otro botón
    double normX = (nx / W).clamp(0.02, 0.98);
    double normY = (ny / H).clamp(0.02, 0.98);
    if (_cfg.snapToGrid) {
      if (snapX == null) normX = (normX * 50).round() / 50.0;
      if (snapY == null) normY = (normY * 50).round() / 50.0;
    }

    if (_guideLineX != snapX || _guideLineY != snapY) {
      setState(() {
        _guideLineX = snapX;
        _guideLineY = snapY;
      });
    }

    widget.onSelectedElementNormY?.call(normY);

    if (widget.landscape) {
      final nextPos = Map<String, Offset>.from(_cfg.buttonPositions)
        ..[item.id] = Offset(normX, normY);
      cb(_cfg.copyWith(buttonPositions: nextPos));
    } else {
      final nextPos = Map<String, Offset>.from(_cfg.portraitButtonPositions)
        ..[item.id] = Offset(normX, normY);
      cb(_cfg.copyWith(portraitButtonPositions: nextPos));
    }
  }

  void _updateElementScale(_PlacedControl item, double nextScale) {
    final cb = widget.onEditConfigChanged;
    if (cb == null) return;
    final clamped = nextScale.clamp(0.55, 1.75);
    final nextMap = Map<String, double>.from(_cfg.elementScales)
      ..[item.id] = clamped;
    cb(_cfg.copyWith(elementScales: nextMap));
  }

  Widget _buildControlVisual(_PlacedControl item, {required bool isEdit}) {
    switch (item.kind) {
      case _ControlKind.dpad:
        return _DirectionalPadPro(
          size: item.size.width,
          consoleId: widget.consoleId,
          useAnalog: false,
          accent: item.tint,
          hapticsEnabled: _cfg.hapticsEnabled,
          deadzone: _cfg.deadzone,
          interactive: !isEdit,
          onBatch: widget.onInputBatch,
        );
      case _ControlKind.stick:
        final isRight = item.id == 'stick_r';
        return _DirectionalPadPro(
          size: item.size.width,
          consoleId: widget.consoleId,
          useAnalog: true,
          isRightStick: isRight,
          badgeLabel: isRight
              ? 'R'
              : ((widget.consoleId == 'ps2' ||
                      widget.consoleId == 'xbox' ||
                      widget.consoleId == 'xbox360' ||
                      widget.consoleId == 'wiiu' ||
                      widget.consoleId == 'switch')
                  ? 'L'
                  : null),
          accent: item.tint,
          hapticsEnabled: _cfg.hapticsEnabled,
          deadzone: _cfg.deadzone,
          interactive: !isEdit,
          onBatch: widget.onInputBatch,
        );
      case _ControlKind.face:
        final pressed = !isEdit && _activeFaceIndices.contains(item.inputIndex);
        return _ProFaceButtonVisual(
          label: item.label,
          diameter: item.size.width,
          tint: item.tint,
          pressed: pressed,
        );
      case _ControlKind.shoulder:
        final pressed = !isEdit && _pressedSimple.contains(item.inputIndex);
        final visual = _ProShoulderVisual(
          label: item.label,
          width: item.size.width,
          height: item.size.height,
          accent: item.tint,
          pressed: pressed,
        );
        if (isEdit) return visual;
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => _setSimpleButton(item.inputIndex, true),
          onPointerUp: (_) => _setSimpleButton(item.inputIndex, false),
          onPointerCancel: (_) => _setSimpleButton(item.inputIndex, false),
          child: visual,
        );
      case _ControlKind.pill:
        final bool pressed;
        if (isEdit) {
          pressed = false;
        } else if (item.id == 'FF') {
          pressed = _fastForwardActive;
        } else if (item.id == 'TURBO') {
          pressed = _autofireHeld;
        } else if (item.id == 'MACRO') {
          pressed = _macroABHeld;
        } else {
          pressed = _pressedSimple.contains(item.inputIndex);
        }
        final visual = _ProPillVisual(
          label: item.label,
          width: item.size.width,
          height: item.size.height,
          accent: item.tint,
          pressed: pressed,
        );
        if (isEdit) return visual;
        if (item.id == 'FF') {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggleFastForward,
            child: visual,
          );
        }
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) {
            if (item.id == 'TURBO') {
              _setAutofireHeld(true);
            } else if (item.id == 'MACRO') {
              _setMacroABHeld(true);
            } else {
              _setSimpleButton(item.inputIndex, true);
            }
          },
          onPointerUp: (_) {
            if (item.id == 'TURBO') {
              _setAutofireHeld(false);
            } else if (item.id == 'MACRO') {
              _setMacroABHeld(false);
            } else {
              _setSimpleButton(item.inputIndex, false);
            }
          },
          onPointerCancel: (_) {
            if (item.id == 'TURBO') {
              _setAutofireHeld(false);
            } else if (item.id == 'MACRO') {
              _setMacroABHeld(false);
            } else {
              _setSimpleButton(item.inputIndex, false);
            }
          },
          child: visual,
        );
    }
  }

  /// Envoltorio limpio en Modo Edición: CERO cajas rectangulares feas.
  /// Cada botón mantiene su forma exacta (círculo o cápsula) con un halo cian
  /// SOLO en el botón seleccionado y soporta arrastre 1 dedo + pellizco 2 dedos.
  Widget _buildEditableItem(
    _PlacedControl item,
    double W,
    double H,
    List<_PlacedControl> allItems,
  ) {
    final isSelected = widget.selectedEditElement == item.id;
    final visual = _buildControlVisual(item, isEdit: true);
    final shape = item.isCircular ? BoxShape.circle : BoxShape.rectangle;
    final radius = item.isCircular
        ? null
        : BorderRadius.circular(item.size.height * 0.45);

    return Positioned(
      left: item.center.dx - item.size.width / 2,
      top: item.center.dy - item.size.height / 2,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onSelectEditElement?.call(item.id);
          widget.onSelectedElementNormY?.call((item.center.dy / H).clamp(0, 1));
        },
        onScaleStart: (details) {
          widget.onSelectEditElement?.call(item.id);
          widget.onSelectedElementNormY?.call((item.center.dy / H).clamp(0, 1));
          _dragRawCenter = item.center;
          _pinchStartScale = _cfg.scaleForElement(item.id);
        },
        onScaleUpdate: (details) {
          if (details.pointerCount >= 2 && _pinchStartScale != null) {
            _updateElementScale(item, _pinchStartScale! * details.scale);
          } else if (details.focalPointDelta != Offset.zero) {
            _updateElementPosition(item, details.focalPointDelta, W, H, allItems);
          }
        },
        onScaleEnd: (_) {
          _dragRawCenter = null;
          _pinchStartScale = null;
          if (_guideLineX != null || _guideLineY != null) {
            setState(() {
              _guideLineX = null;
              _guideLineY = null;
            });
          }
        },
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            Opacity(
              opacity: item.hidden ? 0.28 : 1.0,
              child: Container(
                width: item.size.width,
                height: item.size.height,
                decoration: BoxDecoration(
                  shape: shape,
                  borderRadius: radius,
                  border: isSelected
                      ? Border.all(
                          color: const Color(0xFF38BDF8),
                          width: 2.5,
                        )
                      : Border.all(
                          color: Colors.white.withValues(
                            alpha: item.hidden ? 0.22 : 0.34,
                          ),
                          width: 1.0,
                        ),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: const Color(0xFF38BDF8).withValues(alpha: 0.45),
                            blurRadius: 14,
                            spreadRadius: 1,
                          ),
                        ]
                      : null,
                ),
                child: IgnorePointer(child: visual),
              ),
            ),
            if (item.hidden)
              IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.visibility_off_rounded,
                    size: 14,
                    color: Colors.white70,
                  ),
                ),
              ),
            if (isSelected)
              Positioned(
                top: -22,
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF38BDF8),
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.45),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                    child: Text(
                      item.hidden
                          ? '${item.label} (oculto)'
                          : '${item.label} · ${(_cfg.scaleForElement(item.id) * 100).round()}%',
                      style: const TextStyle(
                        color: Colors.black,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _cfg;
    final effectiveOpacity =
        widget.editMode ? 0.96 : cfg.opacity.clamp(0.18, 1.0);

    return SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final W = constraints.maxWidth;
          final H = constraints.maxHeight;
          if (W <= 0 || H <= 0) return const SizedBox.shrink();

          final allItems = _computeLayout(W, H);
          final faceItems =
              allItems.where((i) => i.kind == _ControlKind.face).toList();
          _lastPlacedFace = faceItems;

          if (widget.editMode) {
            return Stack(
              clipBehavior: Clip.none,
              children: [
                // Fondo con cuadrícula fina y guías de alineación magnéticas
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _EditorGridPainter(
                        showGrid: cfg.snapToGrid,
                        guideX: _guideLineX,
                        guideY: _guideLineY,
                      ),
                    ),
                  ),
                ),
                // Cada control individual libre sobre todo el lienzo
                for (final item in allItems)
                  _buildEditableItem(item, W, H, allItems),
              ],
            );
          }

          // Modo Juego: Multi-touch con Roll-Over real para todos los botones de acción
          // + arrastre táctil de cámara opcional (debajo de los controles, excluye botones/minimapa)
          // + controles individuales de D-Pad, Stick, Gatillos y Sistema.
          return Stack(
            clipBehavior: Clip.none,
            children: [
              if (widget.touchCameraEnabled)
                Positioned.fill(
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: (e) {
                      if (_cameraPointer != null) return;
                      final pos = e.localPosition;
                      if (widget.landscape && pos.dy <= 52.0) return;
                      if (ArcadeTouchGamepad.isInMinimapExclusionZone(
                        pos,
                        W,
                        H,
                        landscape: widget.landscape,
                        leftHanded: cfg.leftHanded,
                      )) {
                        return;
                      }
                      if (_hitsAnyVisibleControl(pos, allItems)) return;
                      _cameraPointer = e.pointer;
                      _cameraOrigin = pos;
                    },
                    onPointerMove: (e) {
                      if (e.pointer != _cameraPointer || _cameraOrigin == null) {
                        return;
                      }
                      final axes = ArcadeTouchGamepad.computeTouchCameraAxes(
                        e.localPosition - _cameraOrigin!,
                        sensitivity: widget.touchCameraSensitivity,
                        deadzone: cfg.deadzone,
                      );
                      _emitTouchCamera(axes.rx, axes.ry);
                    },
                    onPointerUp: (e) {
                      if (e.pointer == _cameraPointer) {
                        _releaseTouchCamera();
                      }
                    },
                    onPointerCancel: (e) {
                      if (e.pointer == _cameraPointer) {
                        _releaseTouchCamera();
                      }
                    },
                    child: const SizedBox.expand(),
                  ),
                ),
              Opacity(
                opacity: effectiveOpacity,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Capa de botones de acción con hit-test global multi-dedo y Roll-Over
                    Positioned.fill(
                      child: Listener(
                        behavior: HitTestBehavior.translucent,
                        onPointerDown: (e) {
                          // Solo capturamos el puntero si cae cerca de algún botón de acción
                          final hitAny = faceItems.any((it) =>
                              !it.hidden &&
                              (e.localPosition - it.center).distance <=
                                  it.radius * 1.24);
                          if (!hitAny) return;
                          _facePointers[e.pointer] = e.localPosition;
                          _recomputeFacePointers();
                        },
                        onPointerMove: (e) {
                          if (!_facePointers.containsKey(e.pointer)) return;
                          _facePointers[e.pointer] = e.localPosition;
                          _recomputeFacePointers();
                        },
                        onPointerUp: (e) {
                          if (_facePointers.remove(e.pointer) != null) {
                            _recomputeFacePointers();
                          }
                        },
                        onPointerCancel: (e) {
                          if (_facePointers.remove(e.pointer) != null) {
                            _recomputeFacePointers();
                          }
                        },
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            for (final item in faceItems)
                              if (!item.hidden)
                                Positioned(
                                  left: item.center.dx - item.size.width / 2,
                                  top: item.center.dy - item.size.height / 2,
                                  child: IgnorePointer(
                                    child: _buildControlVisual(item, isEdit: false),
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ),
                    // D-Pad, Stick, Gatillos y Botones de sistema
                    for (final item in allItems)
                      if (item.kind != _ControlKind.face && !item.hidden)
                        Positioned(
                          left: item.center.dx - item.size.width / 2,
                          top: item.center.dy - item.size.height / 2,
                          child: _buildControlVisual(item, isEdit: false),
                        ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Cuadrícula fina + líneas guía cian de alineación estilo PPSSPP / DuckStation.
class _EditorGridPainter extends CustomPainter {
  final bool showGrid;
  final double? guideX;
  final double? guideY;

  const _EditorGridPainter({
    required this.showGrid,
    this.guideX,
    this.guideY,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Velo muy sutil para dar contraste a los controles durante la edición
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = Colors.black.withValues(alpha: 0.24),
    );

    if (showGrid) {
      final gridPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.06)
        ..strokeWidth = 0.8;
      const cols = 20;
      const rows = 10;
      for (int i = 1; i < cols; i++) {
        final x = size.width * (i / cols);
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
      }
      for (int j = 1; j < rows; j++) {
        final y = size.height * (j / rows);
        canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
      }
    }

    final guidePaint = Paint()
      ..color = const Color(0xFF38BDF8).withValues(alpha: 0.85)
      ..strokeWidth = 1.2;
    if (guideX != null) {
      canvas.drawLine(
          Offset(guideX!, 0), Offset(guideX!, size.height), guidePaint);
    }
    if (guideY != null) {
      canvas.drawLine(
          Offset(0, guideY!), Offset(size.width, guideY!), guidePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _EditorGridPainter oldDelegate) =>
      oldDelegate.showGrid != showGrid ||
      oldDelegate.guideX != guideX ||
      oldDelegate.guideY != guideY;
}

/// Botón circular táctil Pro con gradiente físico cóncavo y brillo instantáneo.
class _ProFaceButtonVisual extends StatelessWidget {
  final String label;
  final double diameter;
  final Color tint;
  final bool pressed;

  const _ProFaceButtonVisual({
    required this.label,
    required this.diameter,
    required this.tint,
    required this.pressed,
  });

  @override
  Widget build(BuildContext context) {
    final fontSize = label.length >= 2 ? diameter * 0.29 : diameter * 0.37;
    return AnimatedScale(
      duration: const Duration(milliseconds: 45),
      scale: pressed ? 0.91 : 1.0,
      child: Container(
        width: diameter,
        height: diameter,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            center: const Alignment(-0.22, -0.25),
            radius: 0.92,
            colors: pressed
                ? [
                    tint.withValues(alpha: 0.95),
                    tint.withValues(alpha: 0.68),
                  ]
                : [
                    const Color(0xFF282C3A).withValues(alpha: 0.90),
                    const Color(0xFF12141C).withValues(alpha: 0.90),
                  ],
          ),
          border: Border.all(
            color: pressed ? Colors.white : tint.withValues(alpha: 0.72),
            width: pressed ? 2.2 : 1.7,
          ),
          boxShadow: [
            BoxShadow(
              color: pressed
                  ? tint.withValues(alpha: 0.55)
                  : Colors.black.withValues(alpha: 0.45),
              blurRadius: pressed ? 14 : 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Container(
          margin: const EdgeInsets.all(2.5),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.white.withValues(alpha: pressed ? 0.35 : 0.08),
              width: 0.9,
            ),
          ),
          child: Center(
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: pressed ? Colors.black : Colors.white,
                fontSize: fontSize,
                fontWeight: FontWeight.w900,
                height: 1.0,
                shadows: pressed
                    ? null
                    : [
                        Shadow(
                          color: Colors.black.withValues(alpha: 0.65),
                          blurRadius: 3,
                        ),
                      ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Gatillo ergonómico Pro (`L1`, `L2`, `R1`, `R2`, `L`, `R`, `Z`).
class _ProShoulderVisual extends StatelessWidget {
  final String label;
  final double width;
  final double height;
  final Color accent;
  final bool pressed;

  const _ProShoulderVisual({
    required this.label,
    required this.width,
    required this.height,
    required this.accent,
    required this.pressed,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(height * 0.42);
    return AnimatedScale(
      duration: const Duration(milliseconds: 45),
      scale: pressed ? 0.93 : 1.0,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: pressed
                ? [
                    accent.withValues(alpha: 0.94),
                    accent.withValues(alpha: 0.68),
                  ]
                : [
                    const Color(0xFF272B39).withValues(alpha: 0.88),
                    const Color(0xFF131620).withValues(alpha: 0.88),
                  ],
          ),
          borderRadius: radius,
          border: Border.all(
            color: pressed
                ? Colors.white
                : accent.withValues(alpha: 0.50),
            width: pressed ? 1.9 : 1.3,
          ),
          boxShadow: [
            BoxShadow(
              color: pressed
                  ? accent.withValues(alpha: 0.45)
                  : Colors.black.withValues(alpha: 0.40),
              blurRadius: pressed ? 10 : 5,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Center(
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              color: pressed ? Colors.black : Colors.white,
              fontSize: (height * 0.39).clamp(11.0, 18.0),
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ),
    );
  }
}

/// Botón píldora individual (`FICHA`/`SELECT`, `START`, `2×`, `TURBO`, `COMBO`).
class _ProPillVisual extends StatelessWidget {
  final String label;
  final double width;
  final double height;
  final Color accent;
  final bool pressed;

  const _ProPillVisual({
    required this.label,
    required this.width,
    required this.height,
    required this.accent,
    required this.pressed,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedScale(
      duration: const Duration(milliseconds: 45),
      scale: pressed ? 0.92 : 1.0,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: pressed
                ? [
                    accent.withValues(alpha: 0.92),
                    accent.withValues(alpha: 0.68),
                  ]
                : [
                    const Color(0xFF232634).withValues(alpha: 0.86),
                    const Color(0xFF12141C).withValues(alpha: 0.86),
                  ],
          ),
          borderRadius: BorderRadius.circular(height * 0.5),
          border: Border.all(
            color: pressed
                ? Colors.white
                : Colors.white.withValues(alpha: 0.24),
            width: pressed ? 1.6 : 1.1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.38),
              blurRadius: 5,
              offset: const Offset(0, 1.5),
            ),
          ],
        ),
        child: Center(
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.fade,
            style: TextStyle(
              color: pressed ? Colors.black : Colors.white.withValues(alpha: 0.94),
              fontSize: (height * 0.35).clamp(9.5, 14.5),
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
            ),
          ),
        ),
      ),
    );
  }
}

/// D-Pad Pro de 8 direcciones con cruz continua real + Joystick Analógico Pro.
class _DirectionalPadPro extends StatefulWidget {
  final double size;
  final String consoleId;
  final bool useAnalog;
  final bool isRightStick;
  final String? badgeLabel;
  final Color accent;
  final bool hapticsEnabled;
  final double deadzone;
  final bool interactive;
  final void Function(List<List<int>> batch) onBatch;

  const _DirectionalPadPro({
    required this.size,
    required this.consoleId,
    required this.useAnalog,
    required this.accent,
    required this.hapticsEnabled,
    required this.onBatch,
    this.isRightStick = false,
    this.badgeLabel,
    this.deadzone = 0.16,
    this.interactive = true,
  });

  @override
  State<_DirectionalPadPro> createState() => _DirectionalPadProState();
}

class _DirectionalPadProState extends State<_DirectionalPadPro> {
  int? _activePointer;
  Offset _thumbNorm = Offset.zero;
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

    final isAnalogConsole = widget.consoleId == 'n64' ||
        widget.consoleId == 'psp' ||
        widget.consoleId == 'ps1' ||
        widget.consoleId == 'ps2' ||
        widget.consoleId == 'wii' ||
        widget.consoleId == 'gc' ||
        widget.consoleId == 'dc' ||
        widget.consoleId == '3ds' ||
        widget.consoleId == 'xbox' ||
        widget.consoleId == 'xbox360' ||
        widget.consoleId == 'wiiu' ||
        widget.consoleId == 'switch';
    if ((isAnalogConsole || widget.isRightStick) && widget.useAnalog) {
      // Zona muerta suave para no comerse movimientos finos de caminata o cámara.
      final dead = dist < (dz * 0.55);
      final axR =
          (!dead && nx > 0) ? (nx * 32767).round().clamp(0, 32767) : 0;
      final axL =
          (!dead && nx < 0) ? (-nx * 32767).round().clamp(0, 32767) : 0;
      final axD =
          (!dead && ny > 0) ? (ny * 32767).round().clamp(0, 32767) : 0;
      final axU =
          (!dead && ny < 0) ? (-ny * 32767).round().clamp(0, 32767) : 0;

      final baseIdx = widget.isRightStick ? 20 : 16;
      final batch = <List<int>>[];
      if ((axR - _lastAxR).abs() > 256 || (axR == 0 && _lastAxR != 0)) {
        _lastAxR = axR;
        batch.add([baseIdx, axR]);
      }
      if ((axL - _lastAxL).abs() > 256 || (axL == 0 && _lastAxL != 0)) {
        _lastAxL = axL;
        batch.add([baseIdx + 1, axL]);
      }
      if ((axD - _lastAxD).abs() > 256 || (axD == 0 && _lastAxD != 0)) {
        _lastAxD = axD;
        batch.add([baseIdx + 2, axD]);
      }
      if ((axU - _lastAxU).abs() > 256 || (axU == 0 && _lastAxU != 0)) {
        _lastAxU = axU;
        batch.add([baseIdx + 3, axU]);
      }
      if (batch.isNotEmpty) widget.onBatch(batch);
      return;
    }

    bool nUp = false, nDown = false, nLeft = false, nRight = false;
    if (dist >= dz) {
      final angle = math.atan2(ny, nx) * 180 / math.pi;
      if (angle >= -67.5 && angle <= 67.5) nRight = true;
      if (angle >= 112.5 || angle <= -112.5) nLeft = true;
      if (angle >= 22.5 && angle <= 157.5) nDown = true;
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

  @override
  void didUpdateWidget(covariant _DirectionalPadPro oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.useAnalog != widget.useAnalog ||
        oldWidget.interactive != widget.interactive) {
      _releaseAll(notifyUi: false);
    }
  }

  @override
  void dispose() {
    _releaseAll(notifyUi: false);
    super.dispose();
  }

  void _releaseAll({bool notifyUi = true}) {
    _activePointer = null;
    if (notifyUi && mounted) {
      setState(() => _thumbNorm = Offset.zero);
    } else {
      _thumbNorm = Offset.zero;
    }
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
    final baseIdx = widget.isRightStick ? 20 : 16;
    if (_lastAxR != 0) {
      _lastAxR = 0;
      batch.add([baseIdx, 0]);
    }
    if (_lastAxL != 0) {
      _lastAxL = 0;
      batch.add([baseIdx + 1, 0]);
    }
    if (_lastAxD != 0) {
      _lastAxD = 0;
      batch.add([baseIdx + 2, 0]);
    }
    if (_lastAxU != 0) {
      _lastAxU = 0;
      batch.add([baseIdx + 3, 0]);
    }
    if (batch.isNotEmpty) widget.onBatch(batch);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    final content = SizedBox(
      width: s,
      height: s,
      child: widget.useAnalog ? _buildAnalogVisual(s) : _buildDpadVisual(s),
    );
    if (!widget.interactive) return content;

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
      child: content,
    );
  }

  Widget _buildAnalogVisual(double s) {
    final knobSize = s * 0.44;
    final maxTravel = (s - knobSize) * 0.40;
    final active = _activePointer != null;

    return Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: s * 0.90,
          height: s * 0.90,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [
                const Color(0xFF181B25).withValues(alpha: 0.72),
                const Color(0xFF0E1017).withValues(alpha: 0.78),
              ],
            ),
            border: Border.all(
              color: active
                  ? widget.accent.withValues(alpha: 0.75)
                  : Colors.white.withValues(alpha: 0.22),
              width: 1.6,
            ),
          ),
        ),
        // Marcas cardinales discretas
        for (final align in const [
          Alignment.topCenter,
          Alignment.bottomCenter,
          Alignment.centerLeft,
          Alignment.centerRight,
        ])
          Align(
            alignment: align,
            child: Padding(
              padding: EdgeInsets.all(s * 0.11),
              child: Container(
                width: 4,
                height: 4,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.24),
                ),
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
                center: const Alignment(-0.22, -0.25),
                colors: [
                  active
                      ? widget.accent.withValues(alpha: 0.95)
                      : const Color(0xFF33384A),
                  active
                      ? widget.accent.withValues(alpha: 0.60)
                      : const Color(0xFF171A24),
                ],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: active ? 0.75 : 0.28),
                width: 1.7,
              ),
              boxShadow: [
                BoxShadow(
                  color: active
                      ? widget.accent.withValues(alpha: 0.45)
                      : Colors.black.withValues(alpha: 0.55),
                  blurRadius: 10,
                ),
              ],
            ),
            child: Center(
              child: Container(
                width: knobSize * 0.56,
                height: knobSize * 0.56,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.16),
                    width: 1,
                  ),
                ),
                child: widget.badgeLabel == null
                    ? null
                    : Center(
                        child: Text(
                          widget.badgeLabel!,
                          style: TextStyle(
                            color: active
                                ? Colors.black
                                : Colors.white.withValues(alpha: 0.78),
                            fontSize: (knobSize * 0.28).clamp(10.0, 16.0),
                            fontWeight: FontWeight.w900,
                            height: 1.0,
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDpadVisual(double s) {
    final armThick = s * 0.31;
    return Stack(
      alignment: Alignment.center,
      children: [
        // Cruz continua sin costuras internas (CustomPainter estilo consola real)
        CustomPaint(
          size: Size(s, s),
          painter: _ContinuousDpadPainter(
            accent: widget.accent,
            up: _up,
            down: _down,
            left: _left,
            right: _right,
          ),
        ),
        Positioned(
          top: s * 0.11,
          child: Icon(
            Icons.keyboard_arrow_up_rounded,
            size: armThick * 0.58,
            color: _up ? widget.accent : Colors.white.withValues(alpha: 0.52),
          ),
        ),
        Positioned(
          bottom: s * 0.11,
          child: Icon(
            Icons.keyboard_arrow_down_rounded,
            size: armThick * 0.58,
            color: _down ? widget.accent : Colors.white.withValues(alpha: 0.52),
          ),
        ),
        Positioned(
          left: s * 0.11,
          child: Icon(
            Icons.keyboard_arrow_left_rounded,
            size: armThick * 0.58,
            color: _left ? widget.accent : Colors.white.withValues(alpha: 0.52),
          ),
        ),
        Positioned(
          right: s * 0.11,
          child: Icon(
            Icons.keyboard_arrow_right_rounded,
            size: armThick * 0.58,
            color:
                _right ? widget.accent : Colors.white.withValues(alpha: 0.52),
          ),
        ),
      ],
    );
  }
}

/// Dibuja la cruz D-Pad en una sola pieza continua con borde uniforme y pivote central.
class _ContinuousDpadPainter extends CustomPainter {
  final Color accent;
  final bool up;
  final bool down;
  final bool left;
  final bool right;

  const _ContinuousDpadPainter({
    required this.accent,
    required this.up,
    required this.down,
    required this.left,
    required this.right,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final c = Offset(s / 2, s / 2);

    // Anillo exterior sutil que marca la zona de diagonales
    canvas.drawCircle(
      c,
      s * 0.46,
      Paint()..color = Colors.black.withValues(alpha: 0.22),
    );
    canvas.drawCircle(
      c,
      s * 0.46,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = Colors.white.withValues(alpha: 0.10),
    );

    final armT = s * 0.31;
    final armL = s * 0.86;
    final r = Radius.circular(s * 0.08);

    final vBar = RRect.fromRectAndRadius(
      Rect.fromCenter(center: c, width: armT, height: armL),
      r,
    );
    final hBar = RRect.fromRectAndRadius(
      Rect.fromCenter(center: c, width: armL, height: armT),
      r,
    );

    final crossPath = Path.combine(
      PathOperation.union,
      Path()..addRRect(vBar),
      Path()..addRRect(hBar),
    );

    // Relleno con gradiente sutil de botón físico
    final fillPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xE8242836), Color(0xE812151E)],
      ).createShader(Rect.fromLTWH(0, 0, s, s));
    canvas.drawPath(crossPath, fillPaint);

    // Iluminación del brazo activo
    void glowArm(Rect rect) {
      canvas.save();
      canvas.clipPath(crossPath);
      canvas.drawRect(
        rect,
        Paint()..color = accent.withValues(alpha: 0.24),
      );
      canvas.restore();
    }

    if (up) glowArm(Rect.fromLTWH(c.dx - armT / 2, 0, armT, c.dy));
    if (down) glowArm(Rect.fromLTWH(c.dx - armT / 2, c.dy, armT, c.dy));
    if (left) glowArm(Rect.fromLTWH(0, c.dy - armT / 2, c.dx, armT));
    if (right) glowArm(Rect.fromLTWH(c.dx, c.dy - armT / 2, c.dx, armT));

    // Borde limpio continuo de toda la cruz
    canvas.drawPath(
      crossPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Colors.white.withValues(alpha: 0.22),
    );

    // Pivote central hundido
    canvas.drawCircle(
      c,
      armT * 0.30,
      Paint()..color = Colors.black.withValues(alpha: 0.36),
    );
    canvas.drawCircle(
      c,
      armT * 0.30,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..color = Colors.white.withValues(alpha: 0.12),
    );
  }

  @override
  bool shouldRepaint(covariant _ContinuousDpadPainter old) =>
      old.up != up ||
      old.down != down ||
      old.left != left ||
      old.right != right ||
      old.accent != accent;
}
