import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'arcade_catalog_service.dart';
import 'arcade_native_retro_service.dart';

/// Tipo de truco soportado por el motor universal de Inutix Arcade.
enum ArcadeCheatKind {
  /// Secuencia de botones inyectada cuadro a cuadro al mando (ej. GTA SA/VC/III/LCS/VCS, CTR, Contra, Sonic).
  buttonSequence,

  /// Código de memoria aplicado en tiempo real vía `retro_cheat_set` (GameShark, Action Replay, Game Genie, PAR, Raw).
  memoryCode,
}

/// Definición unificada de un truco (curado o personalizado por el usuario).
@immutable
class ArcadeCheatEntry {
  final String id;
  final String title;
  final String subtitle;
  final String category;
  final ArcadeCheatKind kind;
  final String code;
  final List<int> sequence;
  final String comboDisplay;
  final bool isCustom;

  const ArcadeCheatEntry({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.category,
    required this.kind,
    this.code = '',
    this.sequence = const [],
    this.comboDisplay = '',
    this.isCustom = false,
  });

  bool get isSequence => kind == ArcadeCheatKind.buttonSequence;
  bool get isMemory => kind == ArcadeCheatKind.memoryCode;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'category': category,
        'kind': isSequence ? 'sequence' : 'memory',
        'code': code,
        'sequence': sequence,
        'comboDisplay': comboDisplay,
        'isCustom': isCustom,
      };

  factory ArcadeCheatEntry.fromJson(Map<String, dynamic> m) {
    final kindStr = (m['kind'] ?? 'memory').toString();
    return ArcadeCheatEntry(
      id: (m['id'] ?? '').toString(),
      title: (m['title'] ?? 'Truco personalizado').toString(),
      subtitle: (m['subtitle'] ?? 'Código personalizado').toString(),
      category: (m['category'] ?? 'Mis códigos').toString(),
      kind: kindStr == 'sequence'
          ? ArcadeCheatKind.buttonSequence
          : ArcadeCheatKind.memoryCode,
      code: (m['code'] ?? '').toString(),
      sequence: ((m['sequence'] as List?) ?? const [])
          .map((e) => (e as num).toInt())
          .toList(growable: false),
      comboDisplay: (m['comboDisplay'] ?? '').toString(),
      isCustom: m['isCustom'] != false,
    );
  }
}

/// Motor universal de trucos para TODOS los juegos y consolas de Inutix Arcade:
/// - Catálogo completo verificado de GTA San Andreas PS2 (56 trucos en 7 categorías).
/// - Biblioteca curada para clásicos de PS2, PSP, PS1, N64, SNES, NES, GBA, NDS,
///   Genesis/MD, GB/GBC, GameCube, Wii y más.
/// - Códigos personalizados persistentes (`SharedPreferences`) para CUALQUIER juego
///   del catálogo (+22,000 títulos) aplicados en tiempo real vía Libretro `retro_cheat_set`.
class ArcadeCheatsService {
  ArcadeCheatsService._();

  // Índices Libretro Joypad (0..15):
  // 0=B(X), 1=Y(Cuadrado), 2=Select, 3=Start, 4=Up, 5=Down, 6=Left, 7=Right,
  // 8=A(Círculo), 9=X(Triángulo), 10=L1, 11=R1, 12=L2, 13=R2
  static const int _x = 0; // Cross / B
  static const int _sq = 1; // Square / Y
  static const int _up = 4;
  static const int _dn = 5;
  static const int _lt = 6;
  static const int _rt = 7;
  static const int _ci = 8; // Circle / A
  static const int _tr = 9; // Triangle / X
  static const int _l1 = 10;
  static const int _r1 = 11;
  static const int _l2 = 12;
  static const int _r2 = 13;

  static String _customKey(String gameId) => 'inutix_arcade_custom_cheats_v1_$gameId';
  static String _enabledKey(String gameId) => 'inutix_arcade_enabled_cheats_v1_$gameId';

  /// Catálogo completo de GTA San Andreas (PS2 - SLUS-20946): 56 trucos oficiales verificados.
  static const List<ArcadeCheatEntry> gtaSaPs2AllCheats = [
    // ── Salud, Armadura y Dinero ──
    ArcadeCheatEntry(
      id: 'gtasa_hesoyam',
      title: 'Salud, Armadura y \$250,000',
      subtitle: 'Repara auto, restaura vida/chaleco y suma \$250K',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r2, _l1, _x, _lt, _dn, _rt, _up, _lt, _dn, _rt, _up],
      comboDisplay: 'R1 R2 L1 X ← ↓ → ↑ ← ↓ → ↑',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_invincible',
      title: 'Salud semi-infinita (balas y fuego)',
      subtitle: 'Inmune a disparos, golpes y fuego (no a explosiones/caídas)',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_dn, _x, _rt, _lt, _rt, _r1, _rt, _dn, _up, _tr],
      comboDisplay: '↓ X → ← → R1 → ↓ ↑ △',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_oxygen',
      title: 'Oxígeno infinito bajo el agua',
      subtitle: 'Bucea sin límite de aire en todo San Andreas',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_dn, _lt, _l1, _dn, _dn, _r2, _dn, _l2, _dn],
      comboDisplay: '↓ ← L1 ↓ ↓ R2 ↓ L2 ↓',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_never_hungry',
      title: 'Nunca tener hambre',
      subtitle: 'CJ nunca pierde músculo ni salud por hambre',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_sq, _l2, _r1, _tr, _up, _sq, _l2, _up, _x],
      comboDisplay: '□ L2 R1 △ ↑ □ L2 ↑ X',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_super_jump',
      title: 'Super salto (10× altura)',
      subtitle: 'Salta encima de edificios y techos',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _up, _tr, _tr, _up, _up, _lt, _rt, _sq, _r2, _r2],
      comboDisplay: '↑ ↑ △ △ ↑ ↑ ← → □ R2 R2',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_mega_punch',
      title: 'Puñetazo mortal (Super golpe)',
      subtitle: 'Manda volando a enemigos de un solo golpe',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _lt, _x, _tr, _r1, _ci, _ci, _ci, _l2],
      comboDisplay: '↑ ← X △ R1 ○ ○ ○ L2',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_adrenaline',
      title: 'Modo Adrenalina',
      subtitle: 'Cámara lenta + fuerza aumentada',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_x, _x, _sq, _r1, _l1, _x, _dn, _lt, _x],
      comboDisplay: 'X X □ R1 L1 X ↓ ← X',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_parachute',
      title: 'Obtener Paracaídas',
      subtitle: 'Equipa paracaídas al instante',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_lt, _rt, _l1, _l2, _r1, _r2, _r2, _up, _dn, _rt, _l1],
      comboDisplay: '← → L1 L2 R1 R2 R2 ↑ ↓ → L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_suicide',
      title: 'Reaparecer en hospital (Suicidio)',
      subtitle: 'Útil si quedas atrapado en el mapa',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_rt, _l2, _dn, _r1, _lt, _lt, _r1, _l1, _l2, _l1],
      comboDisplay: '→ L2 ↓ R1 ← ← R1 L1 L2 L1',
    ),

    // ── Armas y Combate ──
    ArcadeCheatEntry(
      id: 'gtasa_weapons_1',
      title: 'Pack de Armas 1 (Callejero)',
      subtitle: 'Bate, 9mm, Escopeta, Mini SMG, AK-47, Bazuca, Molotov',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r2, _l1, _r2, _lt, _dn, _rt, _up, _lt, _dn, _rt, _up],
      comboDisplay: 'R1 R2 L1 R2 ← ↓ → ↑ ← ↓ → ↑',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_weapons_2',
      title: 'Pack de Armas 2 (Profesional)',
      subtitle: 'Cuchillo, Desert Eagle, Recortada, Tec-9, M4, Francotirador, Lanzallamas',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r2, _l1, _r2, _lt, _dn, _rt, _up, _lt, _dn, _dn, _lt],
      comboDisplay: 'R1 R2 L1 R2 ← ↓ → ↑ ← ↓ ↓ ←',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_weapons_3',
      title: 'Pack de Armas 3 (Pesado / Minigun)',
      subtitle: 'Motosierra, 9mm Silenciada, Spas-12, MP5, M4, Misiles Teledirigidos, C4',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r2, _l1, _r2, _lt, _dn, _rt, _up, _lt, _dn, _dn, _dn],
      comboDisplay: 'R1 R2 L1 R2 ← ↓ → ↑ ← ↓ ↓ ↓',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_inf_ammo',
      title: 'Munición infinita (sin recargar)',
      subtitle: 'Dispara sin parar en todas las armas',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _r1, _sq, _r1, _lt, _r2, _r1, _lt, _sq, _dn, _l1, _l1],
      comboDisplay: 'L1 R1 □ R1 ← R2 R1 ← □ ↓ L1 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_hitman',
      title: 'Nivel Asesino en todas las armas',
      subtitle: 'Armas dobles y puntería al 100%',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_dn, _sq, _x, _lt, _r1, _r2, _lt, _dn, _dn, _l1, _l1, _l1],
      comboDisplay: '↓ □ X ← R1 R2 ← ↓ ↓ L1 L1 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_driveby',
      title: 'Apuntar libremente desde el auto',
      subtitle: 'Dispara manualmente mientras conduces',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _up, _sq, _l2, _rt, _x, _r1, _dn, _r2, _ci],
      comboDisplay: '↑ ↑ □ L2 → X R1 ↓ R2 ○',
    ),

    // ── Policía y Búsqueda ──
    ArcadeCheatEntry(
      id: 'gtasa_wanted_down',
      title: 'Bajar nivel de policía (-2 estrellas)',
      subtitle: 'Limpia tu nivel de búsqueda policial',
      category: 'Policía',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r1, _ci, _r2, _up, _dn, _up, _dn, _up, _dn],
      comboDisplay: 'R1 R1 ○ R2 ↑ ↓ ↑ ↓ ↑ ↓',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_wanted_up',
      title: 'Subir nivel de policía (+2 estrellas)',
      subtitle: 'Invoca persecución policial',
      category: 'Policía',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r1, _ci, _r2, _lt, _rt, _lt, _rt, _lt, _rt],
      comboDisplay: 'R1 R1 ○ R2 ← → ← → ← →',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_never_wanted',
      title: 'Nunca perseguido por la policía',
      subtitle: 'Bloquea permanentemente el nivel de búsqueda en 0',
      category: 'Policía',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _rt, _ci, _rt, _lt, _sq, _tr, _up],
      comboDisplay: '○ → ○ → ← □ △ ↑',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_wanted_6',
      title: 'Nivel máximo de policía (6 estrellas)',
      subtitle: 'Ejército y tanques persiguiéndote',
      category: 'Policía',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _rt, _ci, _rt, _lt, _sq, _x, _dn],
      comboDisplay: '○ → ○ → ← □ X ↓',
    ),

    // ── Vehículos, Aviones y Tanques ──
    ArcadeCheatEntry(
      id: 'gtasa_jetpack',
      title: 'Invocar Jetpack',
      subtitle: 'Equipa el Jetpack militar para volar',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _l2, _r1, _r2, _up, _dn, _lt, _rt, _l1, _l2, _r1, _r2, _up, _dn, _lt, _rt],
      comboDisplay: 'L1 L2 R1 R2 ↑ ↓ ← → L1 L2 R1 R2 ↑ ↓ ← →',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_rhino',
      title: 'Invocar Tanque Rhino',
      subtitle: 'Aparece un tanque militar frente a CJ',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _ci, _l1, _ci, _ci, _ci, _l1, _l2, _r1, _tr, _ci, _tr],
      comboDisplay: '○ ○ L1 ○ ○ ○ L1 L2 R1 △ ○ △',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_hydra',
      title: 'Invocar Avión de Combate Hydra',
      subtitle: 'Jet militar VTOL con misiles',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_tr, _tr, _sq, _ci, _x, _l1, _l1, _dn, _up],
      comboDisplay: '△ △ □ ○ X L1 L1 ↓ ↑',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_hunter',
      title: 'Invocar Helicóptero Hunter',
      subtitle: 'Helicóptero Apache artillado',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _x, _l1, _ci, _ci, _l1, _ci, _r1, _r2, _l2, _l1, _l1],
      comboDisplay: '○ X L1 ○ ○ L1 ○ R1 R2 L2 L1 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_vortex',
      title: 'Invocar Hovercraft Vortex',
      subtitle: 'Aerodeslizador anfibio tierra/agua',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_tr, _tr, _sq, _ci, _x, _l1, _l2, _dn, _dn],
      comboDisplay: '△ △ □ ○ X L1 L2 ↓ ↓',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_stuntplane',
      title: 'Invocar Avioneta Acrobática',
      subtitle: 'Stunt Plane clásico',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _up, _l1, _l2, _dn, _r1, _l1, _l1, _lt, _lt, _x, _tr],
      comboDisplay: '○ ↑ L1 L2 ↓ R1 L1 L1 ← ← X △',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_quad',
      title: 'Invocar Cuatrimoto (Quadbike)',
      subtitle: 'Quad todoterreno ágil',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_lt, _lt, _dn, _dn, _up, _up, _sq, _ci, _tr, _r1, _r2],
      comboDisplay: '← ← ↓ ↓ ↑ ↑ □ ○ △ R1 R2',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_monster',
      title: 'Invocar Monster Truck',
      subtitle: 'Camioneta gigante 4×4',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_rt, _up, _r1, _r1, _r1, _dn, _tr, _tr, _x, _ci, _l1, _l1],
      comboDisplay: '→ ↑ R1 R1 R1 ↓ △ △ X ○ L1 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_hotring1',
      title: 'Invocar Auto de Carreras Hotring #1',
      subtitle: 'NASCAR turbo',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _ci, _r2, _rt, _l1, _l2, _x, _x, _sq, _r1],
      comboDisplay: 'R1 ○ R2 → L1 L2 X X □ R1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_hotring2',
      title: 'Invocar Auto de Carreras Hotring #2',
      subtitle: 'Segunda versión de carreras',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _l1, _ci, _rt, _l1, _r1, _rt, _up, _ci, _r2],
      comboDisplay: 'R2 L1 ○ → L1 R1 → ↑ ○ R2',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_bloodring',
      title: 'Invocar Bloodring Banger',
      subtitle: 'Auto blindado de demolición',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_dn, _r1, _ci, _l2, _l2, _x, _r1, _l1, _lt, _lt],
      comboDisplay: '↓ R1 ○ L2 L2 X R1 L1 ← ←',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_stretch',
      title: 'Invocar Limusina Stretch',
      subtitle: 'Limusina de lujo negra',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _up, _l2, _lt, _lt, _r1, _l1, _ci, _rt],
      comboDisplay: 'R2 ↑ L2 ← ← R1 L1 ○ →',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_rancher',
      title: 'Invocar Camioneta Rancher',
      subtitle: 'SUV todoterreno clásica',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _rt, _rt, _l1, _rt, _up, _sq, _l2],
      comboDisplay: '↑ → → L1 → ↑ □ L2',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_dozer',
      title: 'Invocar Bulldozer',
      subtitle: 'Excavadora pesada',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _l1, _l1, _rt, _rt, _up, _up, _x, _l1, _lt],
      comboDisplay: 'R2 L1 L1 → → ↑ ↑ X L1 ←',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_trashmaster',
      title: 'Invocar Camión de Basura',
      subtitle: 'Trashmaster blindado',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _r1, _ci, _r1, _lt, _lt, _r1, _l1, _ci, _rt],
      comboDisplay: '○ R1 ○ R1 ← ← R1 L1 ○ →',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_caddy',
      title: 'Invocar Carrito de Golf (Caddy)',
      subtitle: 'Carrito compacto rápido',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _l1, _up, _r1, _l2, _x, _r1, _l1, _ci, _x],
      comboDisplay: '○ L1 ↑ R1 L2 X R1 L1 ○ X',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_nitro_all',
      title: 'Nitro en todos los autos',
      subtitle: 'Todos los vehículos tienen turbo NOS',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_lt, _tr, _r1, _l1, _up, _sq, _tr, _dn, _ci, _l2, _l1, _l1],
      comboDisplay: '← △ R1 L1 ↑ □ △ ↓ ○ L2 L1 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_flying_cars',
      title: 'Autos voladores',
      subtitle: 'Acelera y despega como avión con cualquier auto',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_sq, _dn, _l2, _up, _l1, _ci, _up, _x, _lt],
      comboDisplay: '□ ↓ L2 ↑ L1 ○ ↑ X ←',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_drive_water',
      title: 'Conducir sobre el agua',
      subtitle: 'Los autos flotan en mares y ríos',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_rt, _r2, _ci, _r1, _l2, _sq, _r1, _r2],
      comboDisplay: '→ R2 ○ R1 L2 □ R1 R2',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_tank_car',
      title: 'Auto indestructible (explota al chocar)',
      subtitle: 'Tu auto destruye cualquier vehículo que toque',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _l2, _l2, _up, _dn, _dn, _up, _r1, _r2, _r2],
      comboDisplay: 'L1 L2 L2 ↑ ↓ ↓ ↑ R1 R2 R2',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_handling',
      title: 'Manejo perfecto + Salto con L3',
      subtitle: 'Derrape y control profesional en todos los autos',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_tr, _r1, _r1, _lt, _r1, _l1, _r2, _l1],
      comboDisplay: '△ R1 R1 ← R1 L1 R2 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_bunny_hop',
      title: 'Súper salto en bicicleta (BMX)',
      subtitle: 'Salta a más de 30 metros con la bici',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_tr, _sq, _ci, _ci, _sq, _ci, _ci, _l1, _l2, _l2, _r1, _r2],
      comboDisplay: '△ □ ○ ○ □ ○ ○ L1 L2 L2 R1 R2',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_blow_all_cars',
      title: 'Explotar todos los autos cercanos',
      subtitle: 'Detona todos los vehículos alrededor',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _l2, _r1, _l1, _l2, _r2, _sq, _tr, _ci, _tr, _l2, _l1],
      comboDisplay: 'R2 L2 R1 L1 L2 R2 □ △ ○ △ L2 L1',
    ),

    // ── Estadísticas y Pandillas ──
    ArcadeCheatEntry(
      id: 'gtasa_max_muscle',
      title: 'Músculo al máximo',
      subtitle: 'CJ al 100% de musculatura y fuerza',
      category: 'Estadísticas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_tr, _up, _up, _lt, _rt, _sq, _ci, _lt],
      comboDisplay: '△ ↑ ↑ ← → □ ○ ←',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_max_respect',
      title: 'Respeto al máximo',
      subtitle: '100% respeto de Grove Street',
      category: 'Estadísticas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _r1, _tr, _dn, _r2, _x, _l1, _up, _l2, _l2, _l1, _l1],
      comboDisplay: 'L1 R1 △ ↓ R2 X L1 ↑ L2 L2 L1 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_max_sex_appeal',
      title: 'Sex Appeal al máximo',
      subtitle: 'Atractivo al 100%',
      category: 'Estadísticas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _tr, _tr, _up, _ci, _r1, _l2, _up, _tr, _l1, _l1, _l1],
      comboDisplay: '○ △ △ ↑ ○ R1 L2 ↑ △ L1 L1 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_max_driving',
      title: 'Habilidad de conducción y vuelo al 100%',
      subtitle: 'Máxima destreza en autos, motos y aviones',
      category: 'Estadísticas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_sq, _l2, _x, _r1, _l2, _l2, _lt, _r1, _rt, _l1, _l1, _l1],
      comboDisplay: '□ L2 X R1 L2 L2 ← R1 → L1 L1 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_recruit_rpg',
      title: 'Reclutar peatones con Bazuca',
      subtitle: 'Cualquier peatón se une a tu banda con lanzacohetes',
      category: 'Estadísticas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _r2, _r2, _x, _l2, _l1, _r2, _l1, _dn, _x],
      comboDisplay: 'R2 R2 R2 X L2 L1 R2 L1 ↓ X',
    ),

    // ── Clima y Tiempo ──
    ArcadeCheatEntry(
      id: 'gtasa_weather_sunny',
      title: 'Clima soleado claro',
      subtitle: 'Cielo azul despejado en Los Santos',
      category: 'Clima',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _x, _l1, _l1, _l2, _l2, _l2, _dn],
      comboDisplay: 'R2 X L1 L1 L2 L2 L2 ↓',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_weather_storm',
      title: 'Tormenta eléctrica y lluvia',
      subtitle: 'Relámpagos y lluvia intensa',
      category: 'Clima',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _x, _l1, _l1, _l2, _l2, _l2, _ci],
      comboDisplay: 'R2 X L1 L1 L2 L2 L2 ○',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_weather_fog',
      title: 'Niebla densa',
      subtitle: 'Ambiente misterioso con niebla',
      category: 'Clima',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _x, _l1, _l1, _l2, _l2, _l2, _x],
      comboDisplay: 'R2 X L1 L1 L2 L2 L2 X',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_weather_sandstorm',
      title: 'Tormenta de arena',
      subtitle: 'Viento del desierto en todo el mapa',
      category: 'Clima',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _dn, _l1, _l1, _l2, _l2, _l1, _l2, _r1, _r2],
      comboDisplay: '↑ ↓ L1 L1 L2 L2 L1 L2 R1 R2',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_always_midnight',
      title: 'Siempre medianoche (00:00)',
      subtitle: 'Congela la hora en medianoche',
      category: 'Clima',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_sq, _l1, _r1, _rt, _x, _up, _l1, _lt, _lt],
      comboDisplay: '□ L1 R1 → X ↑ L1 ← ←',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_orange_sky',
      title: 'Atardecer naranja permanente (21:00)',
      subtitle: 'Cielo dorado clásico de San Andreas',
      category: 'Clima',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_lt, _lt, _l2, _r1, _rt, _sq, _sq, _l1, _l2, _x],
      comboDisplay: '← ← L2 R1 → □ □ L1 L2 X',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_fast_game',
      title: 'Juego en cámara rápida',
      subtitle: 'Acelera toda la acción',
      category: 'Clima',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_tr, _up, _rt, _dn, _l2, _l1, _sq],
      comboDisplay: '△ ↑ → ↓ L2 L1 □',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_slow_game',
      title: 'Juego en cámara lenta',
      subtitle: 'Efecto Bullet-Time en combates',
      category: 'Clima',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_tr, _up, _rt, _dn, _sq, _r2, _r1],
      comboDisplay: '△ ↑ → ↓ □ R2 R1',
    ),

    // ── Tráfico, Peatones y Mundo ──
    ArcadeCheatEntry(
      id: 'gtasa_sports_traffic',
      title: 'Solo autos deportivos rápidos',
      subtitle: 'Llena las calles de superdeportivos',
      category: 'Mundo',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _l1, _r1, _up, _rt, _up, _x, _l2, _x, _l1],
      comboDisplay: '↑ L1 R1 ↑ → ↑ X L2 X L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_no_traffic',
      title: 'Sin tráfico ni peatones (Calles vacías)',
      subtitle: 'Ideal para probar velocidad y mejorar FPS',
      category: 'Mundo',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_x, _dn, _up, _r2, _dn, _tr, _l1, _tr, _lt],
      comboDisplay: 'X ↓ ↑ R2 ↓ △ L1 △ ←',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_green_lights',
      title: 'Todos los semáforos en verde',
      subtitle: 'Nunca frenes en un cruce',
      category: 'Mundo',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_rt, _r1, _up, _l2, _l2, _lt, _r1, _l1, _r1, _r1],
      comboDisplay: '→ R1 ↑ L2 L2 ← R1 L1 R1 R1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_black_traffic',
      title: 'Tráfico completamente negro',
      subtitle: 'Todos los autos pintados de negro',
      category: 'Mundo',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _l2, _up, _r1, _lt, _x, _r1, _l1, _lt, _ci],
      comboDisplay: '○ L2 ↑ R1 ← X R1 L1 ← ○',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_pink_traffic',
      title: 'Tráfico completamente rosa',
      subtitle: 'Todos los autos en rosa neón',
      category: 'Mundo',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _l1, _dn, _l2, _lt, _x, _r1, _l1, _rt, _ci],
      comboDisplay: '○ L1 ↓ L2 ← X R1 L1 → ○',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_ninja_theme',
      title: 'Tema Ninja / Yakuza',
      subtitle: 'Katana, autos negros y peatones ninja',
      category: 'Mundo',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_x, _x, _dn, _r2, _l2, _ci, _r1, _ci, _sq],
      comboDisplay: 'X X ↓ R2 L2 ○ R1 ○ □',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_peds_riot',
      title: 'Modo Disturbios (Caos total)',
      subtitle: 'Toda la ciudad entra en batalla campal',
      category: 'Mundo',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_dn, _lt, _up, _lt, _x, _r2, _r1, _l2, _l1],
      comboDisplay: '↓ ← ↑ ← X R2 R1 L2 L1',
    ),
    ArcadeCheatEntry(
      id: 'gtasa_peds_armed',
      title: 'Peatones armados',
      subtitle: 'Todos los ciudadanos llevan armas',
      category: 'Mundo',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _r1, _x, _tr, _x, _tr, _up, _dn],
      comboDisplay: 'R2 R1 X △ X △ ↑ ↓',
    ),
  ];

  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  /// Devuelve la biblioteca de trucos curados correspondientes al juego activo
  /// (matcheando tanto por `game.id` como por nombre normalizado y consola).
  static List<ArcadeCheatEntry> curatedCheatsForGame(ArcadeGame game) {
    final cid = game.consoleId.toLowerCase();
    final gid = game.id.toLowerCase();
    final t = _norm(game.title);

    // ── PS2 ──
    if (cid == 'ps2') {
      if (gid == 'ps2_gta_sa' || t.contains('san andreas')) {
        return gtaSaPs2AllCheats;
      }
      if (t.contains('vice city stories')) {
        return _gtaVcsPs2Cheats;
      }
      if (t.contains('vice city')) {
        return _gtaVcPs2Cheats;
      }
      if (t.contains('grand theft auto iii') || t.contains('gta 3') || t.contains('gta iii')) {
        return _gta3Ps2Cheats;
      }
      if (t.contains('bully')) {
        return _bullyPs2Cheats;
      }
    }

    // ── PSP ──
    if (cid == 'psp') {
      if (t.contains('liberty city stories')) {
        return _gtaLcsPspCheats;
      }
      if (t.contains('vice city stories')) {
        return _gtaVcsPspCheats;
      }
    }

    // ── PS1 ──
    if (cid == 'ps1') {
      if (t.contains('crash team racing') || t.contains('ctr')) {
        return _ctrPs1Cheats;
      }
      if (t.contains('crash bandicoot 3') || t.contains('warped')) {
        return _crash3Ps1Cheats;
      }
      if (t.contains('resident evil 2')) {
        return _re2Ps1Cheats;
      }
      if (t.contains('tekken 3')) {
        return _tekken3Ps1Cheats;
      }
      if (t.contains('castlevania') && t.contains('symphony')) {
        return _sotnPs1Cheats;
      }
    }

    // ── N64 ──
    if (cid == 'n64') {
      if (t.contains('mario kart 64')) {
        return _mk64Cheats;
      }
      if (t.contains('super mario 64')) {
        return _sm64Cheats;
      }
      if (t.contains('ocarina of time')) {
        return _ootN64Cheats;
      }
      if (t.contains('majora')) {
        return _mmN64Cheats;
      }
      if (t.contains('super smash bros')) {
        return _ssbN64Cheats;
      }
      if (t.contains('goldeneye')) {
        return _goldeneyeN64Cheats;
      }
    }

    // ── SNES ──
    if (cid == 'snes') {
      if (t.contains('super mario world')) {
        return _smwSnesCheats;
      }
      if (t.contains('super mario kart')) {
        return _smkSnesCheats;
      }
      if (t.contains('donkey kong country') && !t.contains('2') && !t.contains('3')) {
        return _dkcSnesCheats;
      }
      if (t.contains('link to the past')) {
        return _alttpSnesCheats;
      }
      if (t.contains('contra')) {
        return _contra3SnesCheats;
      }
      if (t.contains('mega man x') && !t.contains('2') && !t.contains('3')) {
        return _mmxSnesCheats;
      }
      if (t.contains('super metroid')) {
        return _superMetroidSnesCheats;
      }
    }

    // ── NES ──
    if (cid == 'nes') {
      if (t.contains('contra')) {
        return _contraNesCheats;
      }
      if (t.contains('super mario bros 3')) {
        return _smb3NesCheats;
      }
      if (t.contains('super mario bros')) {
        return _smb1NesCheats;
      }
      if (t.contains('legend of zelda')) {
        return _zeldaNesCheats;
      }
      if (t.contains('bomberman ii') || t.contains('bomberman 2')) {
        return _bomberman2NesCheats;
      }
    }

    // ── GBA ──
    if (cid == 'gba') {
      if (t.contains('emerald') || t.contains('esmeralda')) {
        return _pokemonEmeraldGbaCheats;
      }
      if (t.contains('fire red') || t.contains('firered') || t.contains('rojo fuego')) {
        return _pokemonFireRedGbaCheats;
      }
      if (t.contains('mario kart')) {
        return _mkscGbaCheats;
      }
      if (t.contains('metroid fusion')) {
        return _metroidFusionGbaCheats;
      }
      if (t.contains('minish cap')) {
        return _minishCapGbaCheats;
      }
    }

    // ── NDS ──
    if (cid == 'nds') {
      if (t.contains('new super mario bros')) {
        return _nsmbNdsCheats;
      }
      if (t.contains('mario kart ds')) {
        return _mkdsNdsCheats;
      }
      if (t.contains('platinum') || t.contains('platino')) {
        return _pokemonPlatinumNdsCheats;
      }
    }

    // ── Sega Genesis / Mega Drive ──
    if (cid == 'md' || cid == 'genesis') {
      if (t.contains('sonic') && t.contains('2')) {
        return _sonic2MdCheats;
      }
      if (t.contains('sonic') && t.contains('3')) {
        return _sonic3MdCheats;
      }
      if (t.contains('sonic')) {
        return _sonic1MdCheats;
      }
      if (t.contains('streets of rage 2')) {
        return _sor2MdCheats;
      }
      if (t.contains('mega bomberman')) {
        return _megaBombermanMdCheats;
      }
    }

    // ── GB / GBC ──
    if (cid == 'gb' || cid == 'gbc') {
      if (t.contains('super mario land')) {
        return _smlGbCheats;
      }
      if (t.contains('pokemon') && (t.contains('gold') || t.contains('oro') || t.contains('silver') || t.contains('plata'))) {
        return _pokemonGoldGbcCheats;
      }
      if (t.contains('pokemon') && (t.contains('red') || t.contains('rojo') || t.contains('blue') || t.contains('azul'))) {
        return _pokemonRedGbCheats;
      }
    }

    // ── Trucos rápidos universales por consola cuando el título específico no tiene pack dedicado ──
    return _universalFallbackCheats(cid);
  }

  /// Formato de código sugerido para el diálogo "+ Agregar código" según consola.
  static String codeHintForConsole(String consoleId) {
    switch (consoleId.toLowerCase()) {
      case 'snes':
        return 'Ej: 7E0DBE99 (PAR) o DD64-67A7 (Game Genie)';
      case 'nes':
        return 'Ej: SXIOPO (Game Genie) o 075A:09 (Raw)';
      case 'n64':
        return 'Ej: 8033B21D 0063 (GameShark N64)';
      case 'ps1':
        return 'Ej: 80096B20 0063 (GameShark PS1)';
      case 'gba':
        return 'Ej: 82025840 0044 (CodeBreaker / GameShark GBA)';
      case 'nds':
        return 'Ej: 0208B364 00000063 (Action Replay DS)';
      case 'md':
      case 'genesis':
        return 'Ej: FFFE12:0063 (PAR) o ACLA-AA6R (Game Genie)';
      case 'gb':
      case 'gbc':
        return 'Ej: 01991ED3 (GameShark GB/GBC)';
      case 'psp':
        return 'Ej: _L 0x20123456 0x00000063 (CWCheat)';
      case 'ps2':
        return 'Ej: 20123456 00000063 (Raw / PNACH)';
      case 'gc':
      case 'wii':
        return 'Ej: 04123456 00000063 (Gecko / Action Replay)';
      default:
        return 'Ej: 80012345 0063 (GameShark / Action Replay / Game Genie)';
    }
  }

  // ── Persistencia por juego ───────────────────────────────────────────────

  static Future<List<ArcadeCheatEntry>> loadCustomCheats(String gameId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_customKey(gameId));
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map>()
          .map((e) => ArcadeCheatEntry.fromJson(Map<String, dynamic>.from(e)))
          .where((c) => c.code.trim().isNotEmpty || c.sequence.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveCustomCheats(
    String gameId,
    List<ArcadeCheatEntry> custom,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _customKey(gameId),
        jsonEncode(custom.map((e) => e.toJson()).toList(growable: false)),
      );
    } catch (_) {}
  }

  static Future<Set<String>> loadEnabledMemoryCheatIds(String gameId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_enabledKey(gameId));
      return list == null ? <String>{} : list.toSet();
    } catch (_) {
      return <String>{};
    }
  }

  static Future<void> saveEnabledMemoryCheatIds(
    String gameId,
    Set<String> enabledIds,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_enabledKey(gameId), enabledIds.toList());
    } catch (_) {}
  }

  /// Aplica al core Libretro activo todos los trucos de memoria habilitados.
  static Future<int> applyActiveMemoryCheats({
    required ArcadeGame game,
    required ArcadeNativeRetroService native,
    Set<String>? enabledOverride,
    List<ArcadeCheatEntry>? customOverride,
  }) async {
    final enabled = enabledOverride ?? await loadEnabledMemoryCheatIds(game.id);
    final custom = customOverride ?? await loadCustomCheats(game.id);
    final all = [...curatedCheatsForGame(game), ...custom]
        .where((c) => c.isMemory && c.code.trim().isNotEmpty)
        .toList(growable: false);
    await native.resetCheats();
    var applied = 0;
    var slot = 0;
    for (final cheat in all) {
      final isOn = enabled.contains(cheat.id);
      if (!isOn) continue;
      // Soporta códigos multilínea separados por '+' o salto de línea.
      final normalized = cheat.code
          .trim()
          .replaceAll('\r', '')
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .join('+');
      if (normalized.isEmpty) continue;
      final ok = await native.setCheat(
        index: slot++,
        enabled: true,
        code: normalized,
      );
      if (ok) applied++;
    }
    return applied;
  }

  // ── Packs curados de clásicos por consola ────────────────────────────────

  static const List<ArcadeCheatEntry> _gtaVcPs2Cheats = [
    ArcadeCheatEntry(
      id: 'gtavc_health',
      title: 'Salud al máximo',
      subtitle: 'Restaura vida y repara vehículo',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r2, _l1, _ci, _lt, _dn, _rt, _up, _lt, _dn, _rt, _up],
      comboDisplay: 'R1 R2 L1 ○ ← ↓ → ↑ ← ↓ → ↑',
    ),
    ArcadeCheatEntry(
      id: 'gtavc_armor',
      title: 'Armadura al 100%',
      subtitle: 'Chaleco antibalas completo',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r2, _l1, _x, _lt, _dn, _rt, _up, _lt, _dn, _rt, _up],
      comboDisplay: 'R1 R2 L1 X ← ↓ → ↑ ← ↓ → ↑',
    ),
    ArcadeCheatEntry(
      id: 'gtavc_weapons1',
      title: 'Armas Pack 1 (Calle)',
      subtitle: 'Bate, pistola, escopeta, SMG, molotov',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r2, _l1, _r2, _lt, _dn, _rt, _up, _lt, _dn, _rt, _up],
      comboDisplay: 'R1 R2 L1 R2 ← ↓ → ↑ ← ↓ → ↑',
    ),
    ArcadeCheatEntry(
      id: 'gtavc_weapons2',
      title: 'Armas Pack 2 (Profesional)',
      subtitle: 'Katana, Python, Spas-12, M4, francotirador',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r2, _l1, _r2, _lt, _dn, _rt, _up, _lt, _dn, _dn, _lt],
      comboDisplay: 'R1 R2 L1 R2 ← ↓ → ↑ ← ↓ ↓ ←',
    ),
    ArcadeCheatEntry(
      id: 'gtavc_weapons3',
      title: 'Armas Pack 3 (Minigun / Pesado)',
      subtitle: 'Motosierra, Python, Minigun, M4, granadas',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r2, _l1, _r2, _lt, _dn, _rt, _up, _lt, _dn, _dn, _dn],
      comboDisplay: 'R1 R2 L1 R2 ← ↓ → ↑ ← ↓ ↓ ↓',
    ),
    ArcadeCheatEntry(
      id: 'gtavc_wanted_down',
      title: 'Quitar estrellas de policía',
      subtitle: 'Reduce nivel de búsqueda',
      category: 'Policía',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r1, _r1, _ci, _r2, _up, _dn, _up, _dn, _up, _dn],
      comboDisplay: 'R1 R1 ○ R2 ↑ ↓ ↑ ↓ ↑ ↓',
    ),
    ArcadeCheatEntry(
      id: 'gtavc_rhino',
      title: 'Invocar Tanque Rhino',
      subtitle: 'Tanque militar en Vice City',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _ci, _l1, _ci, _ci, _ci, _l1, _l2, _r1, _tr, _ci, _tr],
      comboDisplay: '○ ○ L1 ○ ○ ○ L1 L2 R1 △ ○ △',
    ),
    ArcadeCheatEntry(
      id: 'gtavc_flying_cars',
      title: 'Autos voladores',
      subtitle: 'Despega con cualquier coche',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_rt, _r2, _ci, _r1, _l2, _dn, _l1, _r1],
      comboDisplay: '→ R2 ○ R1 L2 ↓ L1 R1',
    ),
  ];

  static const List<ArcadeCheatEntry> _gtaVcsPs2Cheats = [
    ArcadeCheatEntry(
      id: 'gtavcs_ps2_health',
      title: 'Salud completa',
      subtitle: 'Restaura vida al 100%',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _dn, _lt, _rt, _ci, _ci, _l1, _r1],
      comboDisplay: '↑ ↓ ← → ○ ○ L1 R1',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_ps2_armor',
      title: 'Armadura al 100%',
      subtitle: 'Chaleco completo',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _dn, _lt, _rt, _sq, _sq, _l1, _r1],
      comboDisplay: '↑ ↓ ← → □ □ L1 R1',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_ps2_money',
      title: 'Dinero +\$250,000',
      subtitle: 'Suma dinero instantáneo',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _dn, _lt, _rt, _x, _x, _l1, _r1],
      comboDisplay: '↑ ↓ ← → X X L1 R1',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_ps2_weapons',
      title: 'Pack de Armas Pesado',
      subtitle: 'Armas de alto poder',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_lt, _rt, _tr, _up, _dn, _ci, _lt, _rt],
      comboDisplay: '← → △ ↑ ↓ ○ ← →',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_ps2_police',
      title: 'Limpiar policía',
      subtitle: 'Sin estrellas de búsqueda',
      category: 'Policía',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _rt, _tr, _tr, _dn, _lt, _x, _x],
      comboDisplay: '↑ → △ △ ↓ ← X X',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_ps2_rhino',
      title: 'Invocar Tanque Rhino',
      subtitle: 'Tanque militar',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _l1, _dn, _r1, _lt, _l1, _rt, _r1],
      comboDisplay: '↑ L1 ↓ R1 ← L1 → R1',
    ),
  ];

  static const List<ArcadeCheatEntry> _gta3Ps2Cheats = [
    ArcadeCheatEntry(
      id: 'gta3_health',
      title: 'Salud completa',
      subtitle: 'Vida al 100%',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _r2, _l1, _r1, _lt, _dn, _rt, _up, _lt, _dn, _rt, _up],
      comboDisplay: 'R2 R2 L1 R1 ← ↓ → ↑ ← ↓ → ↑',
    ),
    ArcadeCheatEntry(
      id: 'gta3_armor',
      title: 'Armadura al 100%',
      subtitle: 'Chaleco completo',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _r2, _l1, _l2, _lt, _dn, _rt, _up, _lt, _dn, _rt, _up],
      comboDisplay: 'R2 R2 L1 L2 ← ↓ → ↑ ← ↓ → ↑',
    ),
    ArcadeCheatEntry(
      id: 'gta3_money',
      title: 'Dinero +\$250,000',
      subtitle: 'Efectivo inmediato',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _r2, _l1, _l1, _lt, _dn, _rt, _up, _lt, _dn, _rt, _up],
      comboDisplay: 'R2 R2 L1 L1 ← ↓ → ↑ ← ↓ → ↑',
    ),
    ArcadeCheatEntry(
      id: 'gta3_weapons',
      title: 'Todas las armas',
      subtitle: 'Arsenal completo de Liberty City',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _r2, _l1, _r2, _lt, _dn, _rt, _up, _lt, _dn, _rt, _up],
      comboDisplay: 'R2 R2 L1 R2 ← ↓ → ↑ ← ↓ → ↑',
    ),
    ArcadeCheatEntry(
      id: 'gta3_wanted_down',
      title: 'Quitar estrellas de policía',
      subtitle: 'Reduce búsqueda policial',
      category: 'Policía',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_r2, _r2, _l1, _r2, _up, _dn, _up, _dn, _up, _dn],
      comboDisplay: 'R2 R2 L1 R2 ↑ ↓ ↑ ↓ ↑ ↓',
    ),
    ArcadeCheatEntry(
      id: 'gta3_rhino',
      title: 'Invocar Tanque Rhino',
      subtitle: 'Tanque militar blindado',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_ci, _ci, _ci, _ci, _ci, _ci, _r1, _l2, _l1, _tr, _ci, _tr],
      comboDisplay: '○ ○ ○ ○ ○ ○ R1 L2 L1 △ ○ △',
    ),
  ];

  static const List<ArcadeCheatEntry> _bullyPs2Cheats = [
    ArcadeCheatEntry(
      id: 'bully_health',
      title: 'Salud completa (en juego)',
      subtitle: 'Mantener L1 y presionar R2 ×3',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _r2, _r2, _r2],
      comboDisplay: 'L1 R2 R2 R2',
    ),
    ArcadeCheatEntry(
      id: 'bully_money',
      title: 'Dinero extra',
      subtitle: 'Agrega dinero para compras',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _tr, _sq, _ci, _x],
      comboDisplay: 'L1 △ □ ○ X',
    ),
  ];

  static const List<ArcadeCheatEntry> _gtaLcsPspCheats = [
    ArcadeCheatEntry(
      id: 'gtalcs_health',
      title: 'Salud al 100%',
      subtitle: 'Restaura toda la vida de Toni',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _r1, _x, _l1, _r1, _sq, _l1, _r1],
      comboDisplay: 'L R X L R □ L R',
    ),
    ArcadeCheatEntry(
      id: 'gtalcs_armor',
      title: 'Armadura al 100%',
      subtitle: 'Chaleco antibalas completo',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _r1, _ci, _l1, _r1, _x, _l1, _r1],
      comboDisplay: 'L R ○ L R X L R',
    ),
    ArcadeCheatEntry(
      id: 'gtalcs_money',
      title: 'Dinero +\$250,000',
      subtitle: 'Suma efectivo inmediato',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _r1, _tr, _l1, _r1, _ci, _l1, _r1],
      comboDisplay: 'L R △ L R ○ L R',
    ),
    ArcadeCheatEntry(
      id: 'gtalcs_weapons1',
      title: 'Armas Pack 1',
      subtitle: 'Puño, cuchillo, molotov, 9mm, escopeta, Tec-9, AK-47',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _sq, _sq, _dn, _lt, _sq, _sq, _rt],
      comboDisplay: '↑ □ □ ↓ ← □ □ →',
    ),
    ArcadeCheatEntry(
      id: 'gtalcs_weapons2',
      title: 'Armas Pack 2',
      subtitle: 'Katana, granadas, Python, Spas-12, M4, francotirador',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _ci, _ci, _dn, _lt, _ci, _ci, _rt],
      comboDisplay: '↑ ○ ○ ↓ ← ○ ○ →',
    ),
    ArcadeCheatEntry(
      id: 'gtalcs_weapons3',
      title: 'Armas Pack 3 (Minigun)',
      subtitle: 'Motosierra, granadas, Python, Spas-12, M4, Minigun',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _x, _x, _dn, _lt, _x, _x, _rt],
      comboDisplay: '↑ X X ↓ ← X X →',
    ),
    ArcadeCheatEntry(
      id: 'gtalcs_wanted_down',
      title: 'Quitar estrellas de policía',
      subtitle: 'Limpia nivel de búsqueda',
      category: 'Policía',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _l1, _tr, _r1, _r1, _x, _sq, _ci],
      comboDisplay: 'L L △ R R X □ ○',
    ),
    ArcadeCheatEntry(
      id: 'gtalcs_rhino',
      title: 'Invocar Tanque Rhino',
      subtitle: 'Aparece tanque militar',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _l1, _lt, _l1, _l1, _rt, _tr, _ci],
      comboDisplay: 'L L ← L L → △ ○',
    ),
    ArcadeCheatEntry(
      id: 'gtalcs_sunny',
      title: 'Clima soleado',
      subtitle: 'Despeja el cielo',
      category: 'Clima',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_l1, _l1, _ci, _r1, _r1, _sq, _tr, _x],
      comboDisplay: 'L L ○ R R □ △ X',
    ),
  ];

  static const List<ArcadeCheatEntry> _gtaVcsPspCheats = [
    ArcadeCheatEntry(
      id: 'gtavcs_psp_health',
      title: 'Salud al 100%',
      subtitle: 'Restaura vida de Vic',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _dn, _lt, _rt, _ci, _ci, _l1, _r1],
      comboDisplay: '↑ ↓ ← → ○ ○ L R',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_psp_armor',
      title: 'Armadura al 100%',
      subtitle: 'Chaleco antibalas completo',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _dn, _lt, _rt, _sq, _sq, _l1, _r1],
      comboDisplay: '↑ ↓ ← → □ □ L R',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_psp_money',
      title: 'Dinero +\$250,000',
      subtitle: 'Efectivo inmediato',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _dn, _lt, _rt, _x, _x, _l1, _r1],
      comboDisplay: '↑ ↓ ← → X X L R',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_psp_weapons3',
      title: 'Armas Pack 3 (Pesado)',
      subtitle: 'Motosierra, lanzacohetes, M4, Minigun',
      category: 'Armas',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_lt, _rt, _tr, _up, _dn, _ci, _lt, _rt],
      comboDisplay: '← → △ ↑ ↓ ○ ← →',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_psp_wanted_down',
      title: 'Quitar estrellas de policía',
      subtitle: 'Sin persecución policial',
      category: 'Policía',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _rt, _tr, _tr, _dn, _lt, _x, _x],
      comboDisplay: '↑ → △ △ ↓ ← X X',
    ),
    ArcadeCheatEntry(
      id: 'gtavcs_psp_rhino',
      title: 'Invocar Tanque Rhino',
      subtitle: 'Tanque militar',
      category: 'Vehículos',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _l1, _dn, _r1, _lt, _l1, _rt, _r1],
      comboDisplay: '↑ L ↓ R ← L → R',
    ),
  ];

  // ── PS1 (GameShark + Secuencias oficiales) ──
  static const List<ArcadeCheatEntry> _ctrPs1Cheats = [
    ArcadeCheatEntry(
      id: 'ctr_wumpa_99',
      title: 'Siempre 10 Frutas Wumpa',
      subtitle: 'Velocidad y armas potenciadas todo el tiempo',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '80096B20 000A',
    ),
    ArcadeCheatEntry(
      id: 'ctr_inf_turbo',
      title: 'Turbo / Boost constante',
      subtitle: 'Aceleración al máximo en cada curva',
      category: 'Vehículos',
      kind: ArcadeCheatKind.memoryCode,
      code: '80096B28 03E8',
    ),
    ArcadeCheatEntry(
      id: 'ctr_unlock_all',
      title: 'Desbloquear todos los personajes y pistas',
      subtitle: 'Incluye Ripper Roo, Papu Papu, Komodo Joe, Pinstripe, N. Tropy',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '8008FBA4 FFFF',
    ),
    ArcadeCheatEntry(
      id: 'ctr_inf_masks',
      title: 'Máscara Aku Aku / Uka Uka infinita',
      subtitle: 'Invulnerabilidad activa en carrera',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '80096B24 0003',
    ),
  ];

  static const List<ArcadeCheatEntry> _crash3Ps1Cheats = [
    ArcadeCheatEntry(
      id: 'crash3_lives',
      title: '99 Vidas infinitas',
      subtitle: 'Nunca pierdas por quedarte sin vidas',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '80068F48 6300',
    ),
    ArcadeCheatEntry(
      id: 'crash3_mask',
      title: 'Aku Aku dorado invencible',
      subtitle: 'Protección máxima en todos los niveles',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '80068F5C 0003',
    ),
  ];

  static const List<ArcadeCheatEntry> _re2Ps1Cheats = [
    ArcadeCheatEntry(
      id: 're2_health',
      title: 'Salud infinita (Fine)',
      subtitle: 'Leon / Claire siempre con salud al máximo',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '800C7E7A 00C8',
    ),
    ArcadeCheatEntry(
      id: 're2_inf_ammo',
      title: 'Munición infinita',
      subtitle: 'Sin gastar balas en el inventario',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '800C8784 0063',
    ),
  ];

  static const List<ArcadeCheatEntry> _tekken3Ps1Cheats = [
    ArcadeCheatEntry(
      id: 'tekken3_p1_health',
      title: 'Vida infinita Jugador 1',
      subtitle: 'Barra de energía siempre llena',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '800A961E 0082',
    ),
    ArcadeCheatEntry(
      id: 'tekken3_unlock_all',
      title: 'Todos los luchadores desbloqueados',
      subtitle: 'Incluye Gon, Dr. Bosconovitch, Bryan, Heihachi, True Ogre',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '80097F2C FFFF+80097F2E FFFF',
    ),
  ];

  static const List<ArcadeCheatEntry> _sotnPs1Cheats = [
    ArcadeCheatEntry(
      id: 'sotn_hp',
      title: 'HP infinito (Alucard)',
      subtitle: 'Salud siempre al máximo',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '80097BA0 03E7',
    ),
    ArcadeCheatEntry(
      id: 'sotn_mp',
      title: 'MP infinito',
      subtitle: 'Hechizos y transformaciones ilimitadas',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '80097BB0 03E7',
    ),
    ArcadeCheatEntry(
      id: 'sotn_hearts',
      title: 'Corazones infinitos (999)',
      subtitle: 'Sub-armas ilimitadas',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '80097BA8 03E7',
    ),
  ];

  // ── N64 (GameShark) ──
  static const List<ArcadeCheatEntry> _mk64Cheats = [
    ArcadeCheatEntry(
      id: 'mk64_always_star',
      title: 'Siempre Estrella Invencible (P1)',
      subtitle: 'Lleva siempre una Estrella lista para usar',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '80165F5B 0007',
    ),
    ArcadeCheatEntry(
      id: 'mk64_always_lightning',
      title: 'Siempre Rayo (P1)',
      subtitle: 'Encoge a todos los rivales cuando quieras',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '80165F5B 000C',
    ),
    ArcadeCheatEntry(
      id: 'mk64_always_shells',
      title: 'Siempre 3 Caparazones Rojos (P1)',
      subtitle: 'Triple caparazón perseguidor infinito',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '80165F5B 0009',
    ),
    ArcadeCheatEntry(
      id: 'mk64_always_golden',
      title: 'Siempre Champiñón Dorado (Turbo)',
      subtitle: 'Aceleración turbo ilimitada',
      category: 'Vehículos',
      kind: ArcadeCheatKind.memoryCode,
      code: '80165F5B 000E',
    ),
    ArcadeCheatEntry(
      id: 'mk64_extra_mode',
      title: 'Desbloquear Modo Extra (Espejo)',
      subtitle: 'Habilita todas las copas en modo espejo',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '800DC589 0001',
    ),
  ];

  static const List<ArcadeCheatEntry> _sm64Cheats = [
    ArcadeCheatEntry(
      id: 'sm64_inf_lives',
      title: 'Vidas infinitas (99)',
      subtitle: 'Nunca Game Over',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '8033B21D 0063',
    ),
    ArcadeCheatEntry(
      id: 'sm64_inf_health',
      title: 'Salud infinita (8/8)',
      subtitle: 'Medidor de vida siempre lleno',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '8133B21E 08FF',
    ),
    ArcadeCheatEntry(
      id: 'sm64_moon_jump',
      title: 'Salto Lunar (Mantener A)',
      subtitle: 'Flota y sube hasta cualquier plataforma',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'D033AFA1 0080+8133B1BC 4220',
    ),
    ArcadeCheatEntry(
      id: 'sm64_all_stars',
      title: '120 Estrellas desbloqueadas',
      subtitle: 'Abre todas las puertas del castillo',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '8033B21A 0078',
    ),
  ];

  static const List<ArcadeCheatEntry> _ootN64Cheats = [
    ArcadeCheatEntry(
      id: 'oot_health',
      title: 'Corazones infinitos (20/20)',
      subtitle: 'Salud máxima permanente',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '8111A600 0140',
    ),
    ArcadeCheatEntry(
      id: 'oot_magic',
      title: 'Magia infinita',
      subtitle: 'Barra verde siempre al 100%',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '8011A603 0060',
    ),
    ArcadeCheatEntry(
      id: 'oot_rupees',
      title: '500 Rupias infinitas',
      subtitle: 'Compra todo sin gastar',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '8111A604 01F4',
    ),
    ArcadeCheatEntry(
      id: 'oot_arrows',
      title: 'Flechas y Bombas infinitas',
      subtitle: 'Munición siempre llena',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '8011A65C 0032+8011A65E 0028',
    ),
  ];

  static const List<ArcadeCheatEntry> _mmN64Cheats = [
    ArcadeCheatEntry(
      id: 'mm_health',
      title: 'Salud infinita',
      subtitle: 'Corazones siempre llenos',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '811EF6A6 0140',
    ),
    ArcadeCheatEntry(
      id: 'mm_magic',
      title: 'Magia infinita',
      subtitle: 'Barra de magia ilimitada',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '801EF6A9 0060',
    ),
    ArcadeCheatEntry(
      id: 'mm_rupees',
      title: '500 Rupias infinitas',
      subtitle: 'Dinero al máximo',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '811EF6AA 01F4',
    ),
  ];

  static const List<ArcadeCheatEntry> _ssbN64Cheats = [
    ArcadeCheatEntry(
      id: 'ssb_unlock_all',
      title: 'Todos los personajes secretos',
      subtitle: 'Luigi, Ness, Captain Falcon, Jigglypuff y escenarios',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '800A4937 00FF+800A4938 00FF',
    ),
    ArcadeCheatEntry(
      id: 'ssb_p1_zero_dmg',
      title: 'Jugador 1 siempre 0% daño',
      subtitle: 'Imposible sacarte del escenario',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '800A4B2B 0000',
    ),
  ];

  static const List<ArcadeCheatEntry> _goldeneyeN64Cheats = [
    ArcadeCheatEntry(
      id: 'ge_inf_health',
      title: 'Salud y Armadura infinita',
      subtitle: 'Modo Agente 00 invencible',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '80069653 0001',
    ),
    ArcadeCheatEntry(
      id: 'ge_all_cheats',
      title: 'Desbloquear todos los trucos del menú',
      subtitle: 'DK Mode, Paintball, Todas las armas, Invencible',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '81069650 FFFF+81069652 FFFF',
    ),
  ];

  // ── SNES (Pro Action Replay / Game Genie) ──
  static const List<ArcadeCheatEntry> _smwSnesCheats = [
    ArcadeCheatEntry(
      id: 'smw_lives',
      title: '99 Vidas infinitas',
      subtitle: 'Contador siempre en 99 vidas',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E0DBE63',
    ),
    ArcadeCheatEntry(
      id: 'smw_cape',
      title: 'Siempre Mario con Capa',
      subtitle: 'Vuela en cualquier nivel',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E001902',
    ),
    ArcadeCheatEntry(
      id: 'smw_star',
      title: 'Estrella Invencible',
      subtitle: 'Inmune a enemigos y obstáculos',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E1490FF',
    ),
    ArcadeCheatEntry(
      id: 'smw_air_jump',
      title: 'Salto infinito en el aire',
      subtitle: 'Salta cuantas veces quieras',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E007200',
    ),
    ArcadeCheatEntry(
      id: 'smw_inf_time',
      title: 'Tiempo infinito',
      subtitle: 'El reloj nunca se acaba',
      category: 'Clima',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E0F3109',
    ),
  ];

  static const List<ArcadeCheatEntry> _smkSnesCheats = [
    ArcadeCheatEntry(
      id: 'smk_coins',
      title: '10 Monedas (Velocidad máxima)',
      subtitle: 'Máxima velocidad punta constante',
      category: 'Vehículos',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E0E000A',
    ),
    ArcadeCheatEntry(
      id: 'smk_star',
      title: 'Siempre Estrella Invencible',
      subtitle: 'Atropella a todos los rivales',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E0D7C04',
    ),
    ArcadeCheatEntry(
      id: 'smk_feather',
      title: 'Siempre Pluma / Turbo',
      subtitle: 'Ítem turbo siempre disponible',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E0D7C01',
    ),
  ];

  static const List<ArcadeCheatEntry> _dkcSnesCheats = [
    ArcadeCheatEntry(
      id: 'dkc_lives',
      title: '99 Vidas infinitas',
      subtitle: 'Donkey y Diddy inmortales',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E057563',
    ),
    ArcadeCheatEntry(
      id: 'dkc_invincible',
      title: 'Invencibilidad',
      subtitle: 'Los enemigos no te dañan',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E168910',
    ),
  ];

  static const List<ArcadeCheatEntry> _alttpSnesCheats = [
    ArcadeCheatEntry(
      id: 'alttp_hearts',
      title: 'Salud infinita (20 corazones)',
      subtitle: 'Link siempre a tope',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7EF36DA0',
    ),
    ArcadeCheatEntry(
      id: 'alttp_magic',
      title: 'Magia infinita',
      subtitle: 'Barra de magia completa',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7EF36E80',
    ),
    ArcadeCheatEntry(
      id: 'alttp_rupees',
      title: '999 Rupias',
      subtitle: 'Dinero máximo',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7EF360E7+7EF36103',
    ),
    ArcadeCheatEntry(
      id: 'alttp_bombs_arrows',
      title: 'Bombas y Flechas infinitas',
      subtitle: 'Nunca te quedes sin munición',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '7EF34332+7EF37732',
    ),
  ];

  static const List<ArcadeCheatEntry> _contra3SnesCheats = [
    ArcadeCheatEntry(
      id: 'c3_lives',
      title: 'Vidas infinitas',
      subtitle: '9 vidas siempre activas',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E1F8A09',
    ),
    ArcadeCheatEntry(
      id: 'c3_bombs',
      title: 'Bombas infinitas',
      subtitle: 'Limpia la pantalla sin límite',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E1F8C09',
    ),
  ];

  static const List<ArcadeCheatEntry> _mmxSnesCheats = [
    ArcadeCheatEntry(
      id: 'mmx_health',
      title: 'Energía infinita',
      subtitle: 'Barra de vida siempre llena',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E0BCF20',
    ),
    ArcadeCheatEntry(
      id: 'mmx_lives',
      title: 'Vidas infinitas',
      subtitle: '9 vidas constantes',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E1F8009',
    ),
  ];

  static const List<ArcadeCheatEntry> _superMetroidSnesCheats = [
    ArcadeCheatEntry(
      id: 'smet_energy',
      title: 'Energía infinita',
      subtitle: 'Samus invencible',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E09C2E7+7E09C303',
    ),
    ArcadeCheatEntry(
      id: 'smet_missiles',
      title: 'Misiles infinitos (99)',
      subtitle: 'Dispara sin gastar misiles',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '7E09C663',
    ),
  ];

  // ── NES ──
  static const List<ArcadeCheatEntry> _contraNesCheats = [
    ArcadeCheatEntry(
      id: 'contra_konami',
      title: 'Código Konami (30 Vidas en Título)',
      subtitle: 'Pulsa en la pantalla de título antes de Start',
      category: 'Jugador',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _up, _dn, _dn, _lt, _rt, _lt, _rt, _x, _ci],
      comboDisplay: '↑ ↑ ↓ ↓ ← → ← → B A',
    ),
    ArcadeCheatEntry(
      id: 'contra_inf_lives',
      title: 'Vidas infinitas (Memoria)',
      subtitle: 'Nunca pierdas vidas',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '0032:09',
    ),
    ArcadeCheatEntry(
      id: 'contra_spread',
      title: 'Arma Spread (S) siempre activa',
      subtitle: 'Disparo múltiple automático',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '00AA:03',
    ),
  ];

  static const List<ArcadeCheatEntry> _smb1NesCheats = [
    ArcadeCheatEntry(
      id: 'smb1_lives',
      title: 'Vidas infinitas',
      subtitle: 'Nunca Game Over',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'SXIOPO',
    ),
    ArcadeCheatEntry(
      id: 'smb1_fire',
      title: 'Siempre Mario de Fuego',
      subtitle: 'Lanza bolas de fuego desde el inicio',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '0756:02',
    ),
    ArcadeCheatEntry(
      id: 'smb1_super_jump',
      title: 'Súper salto lunar',
      subtitle: 'Salta el doble de alto',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'APZLGK',
    ),
  ];

  static const List<ArcadeCheatEntry> _smb3NesCheats = [
    ArcadeCheatEntry(
      id: 'smb3_lives',
      title: '99 Vidas infinitas',
      subtitle: 'Nunca pierdas vidas',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'SLXPLOVS',
    ),
    ArcadeCheatEntry(
      id: 'smb3_tanooki',
      title: 'Siempre Mario Mapache / Vuelo',
      subtitle: 'Poder de cola siempre activo',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '00ED:03',
    ),
  ];

  static const List<ArcadeCheatEntry> _zeldaNesCheats = [
    ArcadeCheatEntry(
      id: 'zelda_nes_hearts',
      title: 'Salud infinita',
      subtitle: 'Corazones siempre llenos',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '0670:FF',
    ),
    ArcadeCheatEntry(
      id: 'zelda_nes_rupees',
      title: '255 Rupias infinitas',
      subtitle: 'Compra todos los ítems',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '066D:FF',
    ),
  ];

  static const List<ArcadeCheatEntry> _bomberman2NesCheats = [
    ArcadeCheatEntry(
      id: 'bman2_lives',
      title: 'Vidas infinitas (9)',
      subtitle: 'Nunca te quedes sin vidas',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '0068:09',
    ),
    ArcadeCheatEntry(
      id: 'bman2_bombs',
      title: 'Máximo de bombas y fuego',
      subtitle: 'Poder máximo de explosión',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '006A:08+006B:08',
    ),
  ];

  // ── GBA ──
  static const List<ArcadeCheatEntry> _pokemonEmeraldGbaCheats = [
    ArcadeCheatEntry(
      id: 'poke_em_candy',
      title: 'Caramelos Raros infinitos (PC)',
      subtitle: 'Saca Caramelos Raros ilimitados del PC',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '82025840 0044',
    ),
    ArcadeCheatEntry(
      id: 'poke_em_masterball',
      title: 'Master Balls infinitas (PC)',
      subtitle: 'Captura cualquier Pokémon al 100%',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '82025840 0001',
    ),
    ArcadeCheatEntry(
      id: 'poke_em_money',
      title: 'Dinero máximo (\$999,999)',
      subtitle: 'Pokédólares ilimitados',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'C051CCF6 975E8DA1+14D4C92B 294603C5',
    ),
    ArcadeCheatEntry(
      id: 'poke_em_walk_walls',
      title: 'Atravesar paredes',
      subtitle: 'Camina por cualquier lugar del mapa',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '7881A409 E2026E0C+8E883EFF 92E9660D',
    ),
  ];

  static const List<ArcadeCheatEntry> _pokemonFireRedGbaCheats = [
    ArcadeCheatEntry(
      id: 'poke_fr_candy',
      title: 'Caramelos Raros infinitos (PC)',
      subtitle: 'Sube de nivel al instante',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '82025840 0044',
    ),
    ArcadeCheatEntry(
      id: 'poke_fr_masterball',
      title: 'Master Balls infinitas (PC)',
      subtitle: 'Captura garantizada',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '82025840 0001',
    ),
    ArcadeCheatEntry(
      id: 'poke_fr_walk_walls',
      title: 'Atravesar paredes',
      subtitle: 'Explora sin barreras',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '509197D3 542975F4+78DA95DF 44018CB4',
    ),
  ];

  static const List<ArcadeCheatEntry> _mkscGbaCheats = [
    ArcadeCheatEntry(
      id: 'mksc_unlock',
      title: 'Desbloquear todas las copas y pistas',
      subtitle: 'Incluye pistas retro de SNES',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '83002B84 FFFF',
    ),
  ];

  static const List<ArcadeCheatEntry> _metroidFusionGbaCheats = [
    ArcadeCheatEntry(
      id: 'mf_energy',
      title: 'Energía infinita',
      subtitle: 'Samus invencible',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '83001310 0833',
    ),
    ArcadeCheatEntry(
      id: 'mf_missiles',
      title: 'Misiles infinitos',
      subtitle: 'Munición ilimitada',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '83001314 00FA',
    ),
  ];

  static const List<ArcadeCheatEntry> _minishCapGbaCheats = [
    ArcadeCheatEntry(
      id: 'mc_hearts',
      title: 'Corazones infinitos',
      subtitle: 'Vida siempre al 100%',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '32002AEA 00A0',
    ),
    ArcadeCheatEntry(
      id: 'mc_rupees',
      title: '999 Rupias',
      subtitle: 'Dinero infinito',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '82002B00 03E7',
    ),
  ];

  // ── NDS ──
  static const List<ArcadeCheatEntry> _nsmbNdsCheats = [
    ArcadeCheatEntry(
      id: 'nsmb_lives',
      title: '99 Vidas infinitas',
      subtitle: 'Nunca Game Over',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '0208B364 00000063',
    ),
    ArcadeCheatEntry(
      id: 'nsmb_star',
      title: 'Estrella invencible',
      subtitle: 'Corre destruyendo todo',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '0208B398 00000200',
    ),
  ];

  static const List<ArcadeCheatEntry> _mkdsNdsCheats = [
    ArcadeCheatEntry(
      id: 'mkds_all_unlock',
      title: 'Desbloquear todos los personajes y karts',
      subtitle: 'R.O.B., Dry Bones, Daisy, Waluigi y todas las copas',
      category: 'Mundo',
      kind: ArcadeCheatKind.memoryCode,
      code: '023CD6EC FFFFFFFF',
    ),
  ];

  static const List<ArcadeCheatEntry> _pokemonPlatinumNdsCheats = [
    ArcadeCheatEntry(
      id: 'poke_plat_money',
      title: 'Dinero máximo (\$999,999)',
      subtitle: 'Pokédólares ilimitados',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '94000130 FFFB0000+B2101D40 00000000+00000090 000F423F+D2000000 00000000',
    ),
  ];

  // ── Genesis / Mega Drive ──
  static const List<ArcadeCheatEntry> _sonic1MdCheats = [
    ArcadeCheatEntry(
      id: 'sonic1_level_select',
      title: 'Selección de Nivel (Pantalla de Título)',
      subtitle: 'Activa el menú secreto de niveles',
      category: 'Mundo',
      kind: ArcadeCheatKind.buttonSequence,
      sequence: [_up, _dn, _lt, _rt],
      comboDisplay: '↑ ↓ ← → (luego A+Start)',
    ),
    ArcadeCheatEntry(
      id: 'sonic1_lives',
      title: 'Vidas infinitas (99)',
      subtitle: 'Sonic nunca pierde vidas',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFFE12:0063',
    ),
    ArcadeCheatEntry(
      id: 'sonic1_rings',
      title: '99 Anillos siempre',
      subtitle: 'Inmortal frente a golpes',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFFE20:0063',
    ),
  ];

  static const List<ArcadeCheatEntry> _sonic2MdCheats = [
    ArcadeCheatEntry(
      id: 'sonic2_lives',
      title: 'Vidas infinitas (99)',
      subtitle: 'Sonic y Tails con vidas ilimitadas',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFFE12:0063',
    ),
    ArcadeCheatEntry(
      id: 'sonic2_rings',
      title: '99 Anillos infinitos',
      subtitle: 'Listo para Super Sonic en todo momento',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFFE20:0063',
    ),
    ArcadeCheatEntry(
      id: 'sonic2_emeralds',
      title: 'Las 7 Esmeraldas del Caos (Super Sonic)',
      subtitle: 'Salta dos veces con 50+ anillos para transformarte',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFFFB1:0007',
    ),
    ArcadeCheatEntry(
      id: 'sonic2_invincible',
      title: 'Invencibilidad permanente',
      subtitle: 'Estrella dorada activa',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFB02B:0001',
    ),
  ];

  static const List<ArcadeCheatEntry> _sonic3MdCheats = [
    ArcadeCheatEntry(
      id: 'sonic3_lives',
      title: 'Vidas infinitas (99)',
      subtitle: 'Sin Game Over',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFFE12:0063',
    ),
    ArcadeCheatEntry(
      id: 'sonic3_rings',
      title: '99 Anillos infinitos',
      subtitle: 'Protección y Super transformación',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFFE20:0063',
    ),
  ];

  static const List<ArcadeCheatEntry> _sor2MdCheats = [
    ArcadeCheatEntry(
      id: 'sor2_lives',
      title: 'Vidas infinitas (9)',
      subtitle: 'Jugador 1 inmortal',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFEF81:0009',
    ),
    ArcadeCheatEntry(
      id: 'sor2_health',
      title: 'Salud infinita Jugador 1',
      subtitle: 'Barra amarilla siempre llena',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FFEF80:0068',
    ),
  ];

  static const List<ArcadeCheatEntry> _megaBombermanMdCheats = [
    ArcadeCheatEntry(
      id: 'mbman_lives',
      title: 'Vidas infinitas (9)',
      subtitle: 'Nunca pierdas partidas en historia',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: 'FF1210:0009',
    ),
  ];

  // ── GB / GBC ──
  static const List<ArcadeCheatEntry> _smlGbCheats = [
    ArcadeCheatEntry(
      id: 'sml_lives',
      title: '99 Vidas infinitas',
      subtitle: 'Nunca Game Over',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '019915DA',
    ),
  ];

  static const List<ArcadeCheatEntry> _pokemonGoldGbcCheats = [
    ArcadeCheatEntry(
      id: 'pgold_money',
      title: 'Dinero máximo',
      subtitle: 'Pokédólares ilimitados',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '010F73D5+014274D5+013F75D5',
    ),
    ArcadeCheatEntry(
      id: 'pgold_masterball',
      title: 'Master Balls en tienda',
      subtitle: 'Compra Master Balls en cualquier tienda',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '0101F0D0',
    ),
  ];

  static const List<ArcadeCheatEntry> _pokemonRedGbCheats = [
    ArcadeCheatEntry(
      id: 'pred_money',
      title: 'Dinero máximo',
      subtitle: 'Pokédólares ilimitados',
      category: 'Jugador',
      kind: ArcadeCheatKind.memoryCode,
      code: '019947D3+019948D3+019949D3',
    ),
    ArcadeCheatEntry(
      id: 'pred_masterball',
      title: 'Master Ball en primer objeto',
      subtitle: '99 Master Balls en mochila',
      category: 'Armas',
      kind: ArcadeCheatKind.memoryCode,
      code: '01011ED3+01631FD3',
    ),
  ];

  static List<ArcadeCheatEntry> _universalFallbackCheats(String consoleId) {
    // Secuencia clásica Konami disponible en juegos retro como acceso rápido universal
    // además del botón "+ Agregar código" para cualquier GameShark / Action Replay / Game Genie.
    if (consoleId == 'nes' ||
        consoleId == 'snes' ||
        consoleId == 'gb' ||
        consoleId == 'gbc' ||
        consoleId == 'gba' ||
        consoleId == 'ps1' ||
        consoleId == 'arcade') {
      return const [
        ArcadeCheatEntry(
          id: 'universal_konami_code',
          title: 'Código Konami clásico',
          subtitle: 'Secuencia clásica compatible con decenas de juegos Konami',
          category: 'Clásico',
          kind: ArcadeCheatKind.buttonSequence,
          sequence: [_up, _up, _dn, _dn, _lt, _rt, _lt, _rt, _x, _ci],
          comboDisplay: '↑ ↑ ↓ ↓ ← → ← → B A',
        ),
      ];
    }
    return const [];
  }
}
