import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'adult_content_filter.dart';
import 'firebase_auth_service.dart';
import 'firebase_firestore_service.dart';
import 'inutil_cloud_backup_service.dart';
import 'my_list_service.dart';
import 'watch_history.dart';

/// Nivel de madurez / clasificación de contenido para Control Parental.
enum ParentalMaturityTier {
  littleKids,
  kids,
  teen,
  adult;

  String get id => name;

  String get label => switch (this) {
        ParentalMaturityTier.littleKids => 'Pequeños (0–7)',
        ParentalMaturityTier.kids => 'Niños (8–12)',
        ParentalMaturityTier.teen => 'Juvenil (13+)',
        ParentalMaturityTier.adult => 'Sin restricciones',
      };

  String get shortLabel => switch (this) {
        ParentalMaturityTier.littleKids => 'Pequeños',
        ParentalMaturityTier.kids => 'Niños',
        ParentalMaturityTier.teen => 'Juvenil',
        ParentalMaturityTier.adult => 'Adulto',
      };

  String get description => switch (this) {
        ParentalMaturityTier.littleKids =>
          'Solo infantil curado. Oculta TV en Vivo, Buscador, Arcade y Salas.',
        ParentalMaturityTier.kids =>
          'Contenido infantil y familiar. Filtra TV, Cine, Series, Anime y Arcade.',
        ParentalMaturityTier.teen =>
          'Bloquea contenido sexual, explícito y canales +18. Permite catálogo general.',
        ParentalMaturityTier.adult =>
          'Acceso completo al catálogo y todas las funciones.',
      };

  static ParentalMaturityTier fromId(String? raw, {required bool fallbackKids}) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return fallbackKids
        ? ParentalMaturityTier.kids
        : ParentalMaturityTier.adult;
  }
}

/// Apartados de la aplicación que los papás pueden bloquear por perfil.
enum AppSection {
  liveTv,
  movies,
  series,
  anime,
  arcade,
  search,
  downloads,
  watchParty;

  String get label => switch (this) {
        AppSection.liveTv => 'TV en Vivo',
        AppSection.movies => 'Películas',
        AppSection.series => 'Series',
        AppSection.anime => 'Anime',
        AppSection.arcade => 'Inutix Arcade',
        AppSection.search => 'Buscador',
        AppSection.downloads => 'Descargas',
        AppSection.watchParty => 'Salas de Cine',
      };

  static AppSection? fromId(String raw) {
    for (final s in values) {
      if (s.name == raw) return s;
    }
    return null;
  }
}

/// Política granular de Control Parental por perfil (sincronizada en la cuenta).
@immutable
class ParentalProfilePolicy {
  final ParentalMaturityTier maturity;
  final Set<AppSection> blockedSections;

  /// Límite diario en minutos (`0` = sin límite).
  final int dailyLimitMinutes;

  /// Horario de descanso nocturno ("Hora de dormir").
  final bool bedtimeEnabled;
  final int bedtimeStartHour;
  final int bedtimeEndHour;

  /// Exige PIN parental para entrar a Ajustes desde este perfil.
  final bool blockSettings;

  /// Impide borrar o vaciar descargas desde este perfil.
  final bool blockDownloadsEdit;

  /// Oculta por completo la Bóveda Privada (+18): sin atajos, sin PIN y sin
  /// pistas de acceso desde este perfil.
  final bool hideAdultZone;

  const ParentalProfilePolicy({
    this.maturity = ParentalMaturityTier.adult,
    this.blockedSections = const {},
    this.dailyLimitMinutes = 0,
    this.bedtimeEnabled = false,
    this.bedtimeStartHour = 21,
    this.bedtimeEndHour = 7,
    this.blockSettings = false,
    this.blockDownloadsEdit = false,
    this.hideAdultZone = false,
  });

  factory ParentalProfilePolicy.unrestricted() => const ParentalProfilePolicy();

  factory ParentalProfilePolicy.littleKids() => const ParentalProfilePolicy(
        maturity: ParentalMaturityTier.littleKids,
        blockedSections: {
          AppSection.liveTv,
          AppSection.search,
          AppSection.arcade,
          AppSection.watchParty,
        },
        dailyLimitMinutes: 60,
        bedtimeEnabled: true,
        bedtimeStartHour: 20,
        bedtimeEndHour: 7,
        blockSettings: true,
        blockDownloadsEdit: true,
        hideAdultZone: true,
      );

  factory ParentalProfilePolicy.kids() => const ParentalProfilePolicy(
        maturity: ParentalMaturityTier.kids,
        blockedSections: {AppSection.watchParty},
        dailyLimitMinutes: 0,
        bedtimeEnabled: false,
        bedtimeStartHour: 21,
        bedtimeEndHour: 7,
        blockSettings: true,
        blockDownloadsEdit: true,
        hideAdultZone: true,
      );

  factory ParentalProfilePolicy.teen() => const ParentalProfilePolicy(
        maturity: ParentalMaturityTier.teen,
        blockedSections: {},
        dailyLimitMinutes: 0,
        bedtimeEnabled: false,
        bedtimeStartHour: 22,
        bedtimeEndHour: 7,
        blockSettings: true,
        blockDownloadsEdit: false,
        hideAdultZone: true,
      );

  factory ParentalProfilePolicy.presetFor(ParentalMaturityTier tier) =>
      switch (tier) {
        ParentalMaturityTier.littleKids => ParentalProfilePolicy.littleKids(),
        ParentalMaturityTier.kids => ParentalProfilePolicy.kids(),
        ParentalMaturityTier.teen => ParentalProfilePolicy.teen(),
        ParentalMaturityTier.adult => ParentalProfilePolicy.unrestricted(),
      };

  bool get isKidsTier =>
      maturity == ParentalMaturityTier.littleKids ||
      maturity == ParentalMaturityTier.kids;

  bool get isRestricted =>
      maturity != ParentalMaturityTier.adult ||
      blockedSections.isNotEmpty ||
      dailyLimitMinutes > 0 ||
      bedtimeEnabled ||
      hideAdultZone;

  /// Evalúa si [now] cae dentro del horario de descanso configurado.
  bool isBedtimeAt(DateTime now) {
    if (!bedtimeEnabled) return false;
    final h = now.hour;
    if (bedtimeStartHour == bedtimeEndHour) return false;
    if (bedtimeStartHour > bedtimeEndHour) {
      // Horario nocturno que cruza medianoche (ej. 21:00 -> 07:00)
      return h >= bedtimeStartHour || h < bedtimeEndHour;
    }
    return h >= bedtimeStartHour && h < bedtimeEndHour;
  }

  String get bedtimeLabel =>
      '${bedtimeStartHour.toString().padLeft(2, '0')}:00 – ${bedtimeEndHour.toString().padLeft(2, '0')}:00';

  String get compactSummary {
    final parts = <String>[maturity.shortLabel];
    if (dailyLimitMinutes > 0) {
      final h = dailyLimitMinutes ~/ 60;
      final m = dailyLimitMinutes % 60;
      parts.add(h > 0 ? (m > 0 ? '${h}h ${m}m/día' : '${h}h/día') : '${m}m/día');
    }
    if (bedtimeEnabled) {
      parts.add('Descanso $bedtimeLabel');
    }
    if (blockedSections.isNotEmpty) {
      parts.add('${blockedSections.length} bloq.');
    }
    if (hideAdultZone) parts.add('Sin +18');
    return parts.join(' · ');
  }

  ParentalProfilePolicy copyWith({
    ParentalMaturityTier? maturity,
    Set<AppSection>? blockedSections,
    int? dailyLimitMinutes,
    bool? bedtimeEnabled,
    int? bedtimeStartHour,
    int? bedtimeEndHour,
    bool? blockSettings,
    bool? blockDownloadsEdit,
    bool? hideAdultZone,
  }) =>
      ParentalProfilePolicy(
        maturity: maturity ?? this.maturity,
        blockedSections: blockedSections ?? this.blockedSections,
        dailyLimitMinutes: (dailyLimitMinutes ?? this.dailyLimitMinutes).clamp(0, 720),
        bedtimeEnabled: bedtimeEnabled ?? this.bedtimeEnabled,
        bedtimeStartHour: (bedtimeStartHour ?? this.bedtimeStartHour).clamp(0, 23),
        bedtimeEndHour: (bedtimeEndHour ?? this.bedtimeEndHour).clamp(0, 23),
        blockSettings: blockSettings ?? this.blockSettings,
        blockDownloadsEdit: blockDownloadsEdit ?? this.blockDownloadsEdit,
        hideAdultZone: hideAdultZone ?? this.hideAdultZone,
      );

  Map<String, dynamic> toJson() => {
        'maturity': maturity.id,
        'blockedSections': blockedSections.map((s) => s.name).toList(),
        'dailyLimitMinutes': dailyLimitMinutes,
        'bedtimeEnabled': bedtimeEnabled,
        'bedtimeStartHour': bedtimeStartHour,
        'bedtimeEndHour': bedtimeEndHour,
        'blockSettings': blockSettings,
        'blockDownloadsEdit': blockDownloadsEdit,
        'hideAdultZone': hideAdultZone,
      };

  factory ParentalProfilePolicy.fromJson(
    Map<String, dynamic>? j, {
    required bool fallbackIsKids,
  }) {
    if (j == null) {
      return fallbackIsKids
          ? ParentalProfilePolicy.kids()
          : ParentalProfilePolicy.unrestricted();
    }
    final tier = ParentalMaturityTier.fromId(
      j['maturity']?.toString(),
      fallbackKids: fallbackIsKids,
    );
    final rawBlocked = (j['blockedSections'] as List?) ?? const [];
    final blocked = <AppSection>{};
    for (final raw in rawBlocked) {
      final parsed = AppSection.fromId(raw.toString());
      if (parsed != null) blocked.add(parsed);
    }
    final defaultPolicy = ParentalProfilePolicy.presetFor(tier);
    return ParentalProfilePolicy(
      maturity: tier,
      blockedSections: blocked,
      dailyLimitMinutes:
          ((j['dailyLimitMinutes'] as num?)?.toInt() ?? 0).clamp(0, 720),
      bedtimeEnabled: j['bedtimeEnabled'] == true,
      bedtimeStartHour:
          ((j['bedtimeStartHour'] as num?)?.toInt() ?? defaultPolicy.bedtimeStartHour)
              .clamp(0, 23),
      bedtimeEndHour:
          ((j['bedtimeEndHour'] as num?)?.toInt() ?? defaultPolicy.bedtimeEndHour)
              .clamp(0, 23),
      blockSettings: j['blockSettings'] is bool
          ? j['blockSettings'] == true
          : defaultPolicy.blockSettings,
      blockDownloadsEdit: j['blockDownloadsEdit'] is bool
          ? j['blockDownloadsEdit'] == true
          : defaultPolicy.blockDownloadsEdit,
      hideAdultZone: j['hideAdultZone'] == true,
    );
  }
}

/// Perfil de visualización dentro de una misma cuenta Inutix (Principal, Niños, etc.).
@immutable
class UserProfile {
  final String id;
  final String name;
  final bool isKids;
  final int colorHex;
  final ParentalProfilePolicy policy;

  const UserProfile({
    required this.id,
    required this.name,
    this.isKids = false,
    this.colorHex = 0xFF38BDF8,
    ParentalProfilePolicy? policy,
  }) : policy = policy ??
            (isKids
                ? const ParentalProfilePolicy(
                    maturity: ParentalMaturityTier.kids,
                    blockedSections: {AppSection.watchParty},
                    blockSettings: true,
                    blockDownloadsEdit: true,
                  )
                : const ParentalProfilePolicy());

  UserProfile copyWith({
    String? name,
    bool? isKids,
    int? colorHex,
    ParentalProfilePolicy? policy,
  }) {
    final nextPolicy = policy ?? this.policy;
    final nextKids = isKids ?? nextPolicy.isKidsTier;
    return UserProfile(
      id: id,
      name: name ?? this.name,
      isKids: nextKids,
      colorHex: colorHex ?? this.colorHex,
      policy: nextPolicy,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'isKids': isKids,
        'colorHex': colorHex,
        'policy': policy.toJson(),
      };

  factory UserProfile.fromJson(Map<String, dynamic> j) {
    final rawKids = j['isKids'] == true;
    final policyMap = j['policy'] is Map
        ? Map<String, dynamic>.from(j['policy'] as Map)
        : null;
    final policy = ParentalProfilePolicy.fromJson(
      policyMap,
      fallbackIsKids: rawKids,
    );
    return UserProfile(
      id: (j['id'] ?? 'main').toString(),
      name: (j['name'] ?? 'Principal').toString(),
      isKids: policyMap != null ? policy.isKidsTier : rawKids,
      colorHex: (j['colorHex'] as num?)?.toInt() ?? 0xFF38BDF8,
      policy: policy,
    );
  }
}

/// Gestión de **Perfiles + Modo Niños + PIN Parental de 4 dígitos**.
///
/// - Permite tener hasta 4 perfiles en el mismo dispositivo (por defecto:
///   `Principal` y `Niños`).
/// - Cuando el perfil activo tiene `isKids == true`, filtra automáticamente
///   canales `nsfw` y películas/series de terror, crimen, suspenso adulto o +18.
/// - Si hay un PIN configurado, salir del Modo Niños o desactivar el bloqueo
///   parental exige el PIN de 4 dígitos (guardado como hash SHA-256 con sal).
class ProfileService extends ChangeNotifier {
  ProfileService._();
  static final ProfileService instance = ProfileService._();

  static const _kProfilesKey = 'inutix_profiles_v1';
  static const _kActiveIdKey = 'inutix_active_profile_v1';
  static const _kPinHashKey = 'inutix_parental_pin_hash_v1';
  static const _kPinSalt = 'inutix_tv_parental_2026_v1';
  static const _kVaultPinHashKey = 'inutix_private_vault_pin_hash_v1';
  static const _kVaultPinSalt = 'inutix_tv_private_vault_2026_v1';
  // Claves estrictamente locales del dispositivo (no se sincronizan al celular de los papás).
  static const _kLockedDeviceProfileKey = 'inutix_locked_device_profile_v1';
  static const _kUsageKey = 'inutix_parental_usage_v1';
  static const int _maxFailedPinAttempts = 5;
  static const Duration _pinLockoutDuration = Duration(seconds: 30);

  static const List<UserProfile> _defaultProfiles = [
    UserProfile(
      id: 'main',
      name: 'Principal',
      isKids: false,
      colorHex: 0xFF38BDF8,
    ),
    UserProfile(
      id: 'kids',
      name: 'Niños',
      isKids: true,
      colorHex: 0xFF34D399,
    ),
  ];

  /// Nivel 1 — contenido sexual/explícito: se bloquea SIEMPRE en Modo Niños,
  /// aunque el título coincida con una franquicia infantil.
  static final RegExp _hardAdultRe = RegExp(
    r'(hentai|ecchi|er[oó]tic|eroge|doujin|xxx|\+18|18\+|r-?18|nc-17|tv-ma|'
    r'nsfw|uncensored|sin\s*censura|adulto|adult|porno?|softcore|playboy|'
    r'brazzers|hustler|penthouse|prostitu|escort|stripper|lujuria|seducc|'
    r'harem|yuri|yaoi|boys?\s*love|girls?\s*love|shoujo\s*ai|shounen\s*ai|'
    r'oppai|milf|incest|fetish|bdsm|futanari|netorare|\bntr\b|ahegao|loli|'
    r'shota|succubus|s[uú]cubo|desnud|nudis|\bsex\b|\bsexy\b|sexual|bragas|'
    r'panties|cincuenta\s*sombras|fifty\s*shades|365\s*d[ií]as|365\s*days|'
    r'overflow|redo\s*of\s*healer|kaifuku\s*jutsushi|high\s*school\s*dxd|'
    r'highschool\s*of\s*the\s*dead|ishuzoku|interspecies\s*reviewers|'
    r'bible\s*black|boku\s*no\s*pico|kiss\s*x\s*sis|yosuga\s*no\s*sora|'
    r'school\s*days|prison\s*school|shimoneta|keijo|to\s*love[\s-]*ru|'
    r'monster\s*musume|sekirei|valkyrie\s*drive|queen.?s\s*blade|qwaser|'
    r'isekai\s*meikyuu|mahou\s*shoujo\s*ni\s*akogarete|gushing\s*over|'
    r'mato\s*seihei|chained\s*soldier|shuumatsu\s*no\s*harem|'
    r'world.?s\s*end\s*harem|parallel\s*paradise|futoku\s*no\s*guild|'
    r'immoral\s*guild|peter\s*grill|vermeil|ayakashi\s*triangle|kuroinu|'
    r'mankitsu|bitch|yarichin|nu:\s*carnival|domestic\s*girlfriend|'
    r'kuzu\s*no\s*honkai|plus[\s-]*sized\s*elf|esclav|slave)',
    caseSensitive: false,
  );

  /// Nivel 2 — temas maduros (violencia, terror, crimen, drogas, títulos
  /// adultos conocidos). Bloqueados salvo franquicia infantil verificada.
  static final RegExp _matureThemesRe = RegExp(
    r'(terror|horror|crimen|crime|gore|thriller|suspens[eo]|slasher|seinen|'
    r'josei|16\+|mature|narco|cartel|c[aá]rtel|mafia|sicario|asesin|'
    r'homicidi|masacre|cad[aá]ver|suicidi|tortur|violaci[oó]n|drogas|sangre|'
    r'sangrient|violencia|gore|exorcis|satan|sat[aá]nic|poses[ií]on|'
    r'conjuring|conjuro|ann?abelle|chucky|terrifier|scream|viernes\s*13|'
    r'zombi|psicol[oó]gic|psychological|psicop|murder|killer|殺人|venganza|'
    r'sinister|insidious|resident\s*evil|silent\s*hill|breaking\s*bad|'
    r'euphoria|the\s*boys|rick\s*y\s*morty|rick\s*and\s*morty|south\s*park|'
    r'padre\s*de\s*familia|family\s*guy|american\s*dad|big\s*mouth|'
    r'hazbin\s*hotel|helluva\s*boss|invincible|invencible|castlevania|'
    r'cyberpunk|deadpool|joker|dahmer|squid\s*game|juego\s*del\s*calamar|'
    r'game\s*of\s*thrones|juego\s*de\s*tronos|house\s*of\s*the\s*dragon|'
    r'casa\s*del\s*drag[oó]n|walking\s*dead|peaky\s*blinders|hannibal|'
    r'dexter|bojack|\bsaw\b|se[ñn]or\s*de\s*los\s*cielos|reina\s*del\s*sur|'
    r'sin\s*senos|rosario\s*tijeras|pablo\s*escobar|scarface|john\s*wick|'
    r'pulp\s*fiction|kill\s*bill|fight\s*club|american\s*psycho|'
    r'wolf\s*of\s*wall\s*street|lobo\s*de\s*wall|berserk|goblin\s*slayer|'
    r'chainsaw\s*man|tokyo\s*ghoul|elfen\s*lied|attack\s*on\s*titan|'
    r'shingeki|death\s*note|parasyte|kiseijuu|higurashi|corpse\s*party|'
    r'devilman|hellsing|akame\s*ga\s*kill|mirai\s*nikki|future\s*diary|'
    r'made\s*in\s*abyss|dorohedoro|vinland|jujutsu\s*kaisen|kimetsu|'
    r'demon\s*slayer|solo\s*leveling|mushoku\s*tensei|re:?\s*zero|overlord|'
    r'youjo\s*senki|baki\b|kengan|shuumatsu\s*no\s*valkyrie|ragnarok|'
    r'dandadan|jigokuraku|hell.?s\s*paradise|claymore|gantz|psycho[\s-]*pass|'
    r'ergo\s*proxy|evangelion|perfect\s*blue|akira\b|blood[\s+-]*c\b|'
    r'deadman\s*wonderland|kakegurui|classroom\s*of\s*the\s*elite|'
    r'kanojo\s*okarishimasu|bisque\s*doll|dress[\s-]*up\s*darling|franxx|'
    r'gleipnir|platinum\s*end|tomodachi\s*game|tenkuu\s*shinpan|btooom|'
    r'inuyashiki|banana\s*fish|kill\s*la\s*kill|shokugeki|food\s*wars|'
    r'shinmai\s*maou|tales\s*of\s*wedding\s*rings|ufc|wwe)',
    caseSensitive: false,
  );

  /// Géneros que por sí solos acreditan un título como apto (familia/infantil).
  /// Política *fail-closed*: si no hay género infantil ni franquicia verificada,
  /// el título NO se muestra en Modo Niños.
  static final RegExp _kidsSafeGenreRe = RegExp(
    r'(infantil|ni[ñn]os|kids|familia|familiar|family|animaci[oó]n|'
    r'animation|caricatura|cartoon|kodomo|documental|naturaleza)',
    caseSensitive: false,
  );

  /// Para anime solo vale una etiqueta explícitamente infantil/familiar
  /// (JKAnime entrega `genre: "Serie · Sub Español"` sin géneros reales).
  static final RegExp _kidsSafeAnimeGenreRe = RegExp(
    r'(infantil|ni[ñn]os|kids|familia|familiar|family|kodomo)',
    caseSensitive: false,
  );

  /// Franquicias/títulos infantiles y familiares verificados (se evalúa sólo
  /// contra el TÍTULO para que una sinopsis con "monstruo" o "vampiro" no
  /// bloquee Hotel Transylvania, Monsters Inc. o Coco).
  static final RegExp _kidsSafeFranchiseRe = RegExp(
    r'(disney|pixar|dreamworks|illumination|ghibli|totoro|ponyo|chihiro|'
    r'kiki|howl|arrietty|pok[eé]mon|digimon|doraemon|dragon\s*ball|'
    r'one\s*piece|naruto|boruto|sailor\s*moon|cardcaptor|beyblade|'
    r'yu[\s-]*gi[\s-]*oh|inazuma\s*eleven|captain\s*tsubasa|'
    r'super\s*campeones|sonic|mario|minecraft|bob\s*esponja|spongebob|peppa|'
    r'bluey|paw\s*patrol|patrulla\s*canina|pocoy[oó]|masha|miraculous|'
    r'ladybug|ben\s*10|hora\s*de\s*aventura|adventure\s*time|gumball|'
    r'gravity\s*falls|steven\s*universe|phineas|scooby|tom\s*y\s*jerry|'
    r'tom\s*and\s*jerry|looney\s*tunes|bugs\s*bunny|mickey|minnie|'
    r'pato\s*donald|goofy|garfield|snoopy|peanuts|pitufos|smurfs|barbie|'
    r'my\s*little\s*pony|hello\s*kitty|kirby|yo[\s-]*kai\s*watch|bakugan|'
    r'hamtaro|heidi|astro\s*boy|power\s*rangers|transformers|lego|'
    r'teen\s*titans|j[oó]venes\s*titanes|avatar:?\s*la\s*leyenda|'
    r'avatar:?\s*the\s*last|korra|toy\s*story|\bcars\b|frozen|\bcoco\b|'
    r'encanto|shrek|kung\s*fu\s*panda|madagascar|minions|villano\s*favorito|'
    r'despicable\s*me|hotel\s*transylvania|era\s*de\s*hielo|ice\s*age|'
    r'zootopia|intensamente|inside\s*out|moana|vaiana|\bluca\b|\bsoul\b|'
    r'ratatouille|wall[\s-]*e|nemo|dory|incre[ií]bles|incredibles|'
    r'monsters\s*inc|monsters\s*university|enredados|tangled|aladd?in|'
    r'rey\s*le[oó]n|lion\s*king|bella\s*y\s*la\s*bestia|beauty\s*and\s*the\s*beast|'
    r'cenicienta|cinderella|blancanieves|snow\s*white|pinocho|pinocchio|'
    r'dumbo|bambi|tarz[aá]n|mulan|h[eé]rcules|stitch|ralph|big\s*hero\s*6|'
    r'grandes\s*h[eé]roes|elemental|trolls|ven\s*y\s*canta|\bsing\b|'
    r'mascotas|secret\s*life\s*of\s*pets|jefe\s*en\s*pa[ñn]ales|boss\s*baby|'
    r'croods|entrenar\s*a\s*tu\s*drag[oó]n|how\s*to\s*train|gato\s*con\s*botas|'
    r'puss\s*in\s*boots|paddington|wonka|matilda|harry\s*potter|narnia|'
    r'jumanji|mi\s*pobre\s*angelito|home\s*alone|spy\s*kids|rugrats|'
    r'hey\s*arnold|danny\s*phantom|padrinos\s*m[aá]gicos|fairly\s*odd|'
    r'jimmy\s*neutron|chicas\s*superpoderosas|powerpuff|escandalosos|'
    r'we\s*bare\s*bears|plaza\s*s[eé]samo|sesame\s*street|dora\s*la\s*exploradora|'
    r'backyardigans|octonauts|pj\s*masks|h[eé]roes\s*en\s*pijamas|cocomelon|'
    r'plim\s*plim|grinch|lorax|\bklaus\b|megamente|megamind|ferdinand|'
    r'pollitos\s*en\s*fuga|chicken\s*run|peter\s*rabbit|angry\s*birds|winx|'
    r'hot\s*wheels|winnie|pooh|muppets|spy\s*x\s*family|haikyuu|slam\s*dunk|'
    r'my\s*hero\s*academia|boku\s*no\s*hero|black\s*clover|dr\.?\s*stone|'
    r'little\s*witch\s*academia|precure|pretty\s*cure|yuru\s*camp|bocchi|'
    r'detective\s*conan|saint\s*seiya|caballeros\s*del\s*zodiaco|keroro|'
    r'medabots|chi.?s\s*sweet\s*home|moomin|barakamon)',
    caseSensitive: false,
  );

  /// Allowlist de canales en vivo para Modo Niños (grupos/marcas infantiles,
  /// familiares, educativos y documentales de naturaleza).
  static final RegExp _kidsSafeChannelRe = RegExp(
    r'(infantil|kids|ni[ñn]os|caricatura|dibujos|animad|familia|familiar|'
    r'disney|cartoon|cartoonito|nickelodeon|nick\s*jr|nicktoons|'
    r'discovery\s*kids|boomerang|baby\s*tv|babytv|\bclan\b|pakapaka|'
    r'once\s*ni[ñn]os|semillitas|tooncast|zoomoo|nat\s*geo\s*kids|educativ|'
    r'animal\s*planet|nat\s*geo\s*wild|naturaleza|plim\s*plim|peppa|'
    r'cocomelon|pocoy[oó]|dreamworks|moonbug|ducktv|babyfirst|da\s*vinci)',
    caseSensitive: false,
  );

  /// Chips de género visibles en la UI con el Perfil Niños activo.
  static final RegExp _kidsAllowedChipRe = RegExp(
    r'^(animaci[oó]n|familia|familiar|infantil|kids|aventura|comedia|'
    r'fantas[ií]a|deportes|m[uú]sica|magia|documentales?|para\s*ti|'
    r'populares(\s*hd)?|recientes|estrenos|tendencias|audio\s*latino|'
    r'cl[aá]sicos\s*latino)$',
    caseSensitive: false,
  );

  List<UserProfile> _profiles = List<UserProfile>.from(_defaultProfiles);
  String _activeId = 'main';
  String _pinHash = '';
  String _vaultPinHash = '';
  String? _lockedDeviceProfileId;
  // Mapa `profileId|YYYY-MM-DD` -> {usedSec, bonusMin, bedtimeUnlocked}
  final Map<String, Map<String, dynamic>> _usageByProfileDay = {};
  int _failedPinAttempts = 0;
  DateTime? _pinLockedUntil;
  bool _loaded = false;
  Future<void>? _loadFuture;

  List<UserProfile> get profiles => List.unmodifiable(_profiles);
  UserProfile get activeProfile => _profiles.firstWhere(
        (p) => p.id == _activeId,
        orElse: () => _profiles.first,
      );
  ParentalProfilePolicy get activePolicy => activeProfile.policy;
  bool get isKidsMode => activeProfile.isKids;
  bool get isRestrictedProfile =>
      activeProfile.isKids || activePolicy.isRestricted;
  bool get hasPin => _pinHash.isNotEmpty;
  bool get hasPrivateVaultPin => _vaultPinHash.isNotEmpty;
  String? get lockedDeviceProfileId => _lockedDeviceProfileId;

  bool get isPinLockedOut {
    final until = _pinLockedUntil;
    if (until == null) return false;
    if (DateTime.now().isAfter(until)) {
      _pinLockedUntil = null;
      _failedPinAttempts = 0;
      return false;
    }
    return true;
  }

  int get pinLockoutSeconds {
    if (!isPinLockedOut) return 0;
    final diff = _pinLockedUntil!.difference(DateTime.now()).inSeconds;
    return diff < 1 ? 1 : diff;
  }

  int get remainingPinAttempts =>
      (_maxFailedPinAttempts - _failedPinAttempts).clamp(0, _maxFailedPinAttempts);

  /// Indica si un apartado está permitido para el perfil activo.
  bool isSectionAllowed(AppSection section) =>
      !activePolicy.blockedSections.contains(section);

  /// Ocultamiento de +18 impuesto por el servidor (metrics/paywall).
  bool _serverHideAdultZone = false;

  /// Refresca la bandera de servidor; falla suave (sin red = sin ocultar).
  Future<void> refreshAdultZoneServerFlag() async {
    try {
      _serverHideAdultZone =
          await InutilFirestoreService.instance.isAdultZoneHiddenServer();
    } catch (_) {
      _serverHideAdultZone = false;
    }
    notifyListeners();
  }

  /// Indica si la Bóveda Privada (+18) está permitida para el perfil activo.
  bool get isAdultZoneAllowed =>
      !isKidsMode && !activePolicy.hideAdultZone && !_serverHideAdultZone;

  /// Exige PIN parental para entrar a Ajustes desde un perfil restringido.
  bool get requiresPinForSettings =>
      hasPin && (activePolicy.blockSettings || isKidsMode);

  /// Indica si el perfil activo puede borrar/administrar descargas.
  bool get canEditDownloads => !isKidsMode && !activePolicy.blockDownloadsEdit;

  /// Verifica si se requiere PIN para cambiar desde el perfil actual a [target].
  bool requiresPinToSwitchTo(UserProfile target) {
    if (!hasPin) return false;
    if (target.id == activeProfile.id) return false;
    if (_lockedDeviceProfileId != null &&
        _lockedDeviceProfileId == activeProfile.id &&
        target.id != _lockedDeviceProfileId) {
      return true;
    }
    if (isKidsMode && !target.isKids) return true;
    if (isRestrictedProfile && !target.policy.isRestricted) return true;
    if (activePolicy.maturity == ParentalMaturityTier.littleKids &&
        target.policy.maturity != ParentalMaturityTier.littleKids) {
      return true;
    }
    return false;
  }

  static String _dayKey(String profileId, DateTime now) =>
      '$profileId|${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

  Map<String, dynamic> _usageEntry(String profileId, DateTime now) {
    final key = _dayKey(profileId, now);
    return _usageByProfileDay.putIfAbsent(
      key,
      () => <String, dynamic>{
        'usedSec': 0,
        'bonusMin': 0,
        'bedtimeUnlocked': false,
      },
    );
  }

  int usedSecondsToday({String? profileId, DateTime? now}) {
    final pid = profileId ?? activeProfile.id;
    final current = now ?? DateTime.now();
    final entry = _usageByProfileDay[_dayKey(pid, current)];
    return (entry?['usedSec'] as num?)?.toInt() ?? 0;
  }

  int usedMinutesToday({String? profileId, DateTime? now}) =>
      usedSecondsToday(profileId: profileId, now: now) ~/ 60;

  int bonusMinutesToday({String? profileId, DateTime? now}) {
    final pid = profileId ?? activeProfile.id;
    final current = now ?? DateTime.now();
    final entry = _usageByProfileDay[_dayKey(pid, current)];
    return (entry?['bonusMin'] as num?)?.toInt() ?? 0;
  }

  int? remainingMinutesToday({String? profileId, DateTime? now}) {
    final pid = profileId ?? activeProfile.id;
    final prof = _profiles.where((p) => p.id == pid).firstOrNull;
    if (prof == null || prof.policy.dailyLimitMinutes <= 0) return null;
    final totalAllowedSec =
        (prof.policy.dailyLimitMinutes + bonusMinutesToday(profileId: pid, now: now)) *
            60;
    final used = usedSecondsToday(profileId: pid, now: now);
    final remSec = (totalAllowedSec - used).clamp(0, totalAllowedSec);
    return (remSec / 60).ceil();
  }

  bool isTimeLimitReached({String? profileId, DateTime? now}) {
    final pid = profileId ?? activeProfile.id;
    final prof = _profiles.where((p) => p.id == pid).firstOrNull;
    if (prof == null || prof.policy.dailyLimitMinutes <= 0) return false;
    final totalAllowedSec =
        (prof.policy.dailyLimitMinutes + bonusMinutesToday(profileId: pid, now: now)) *
            60;
    return usedSecondsToday(profileId: pid, now: now) >= totalAllowedSec;
  }

  bool isBedtimeActive({String? profileId, DateTime? now}) {
    final pid = profileId ?? activeProfile.id;
    final current = now ?? DateTime.now();
    final prof = _profiles.where((p) => p.id == pid).firstOrNull;
    if (prof == null || !prof.policy.isBedtimeAt(current)) return false;
    final entry = _usageByProfileDay[_dayKey(pid, current)];
    if (entry?['bedtimeUnlocked'] == true) return false;
    return true;
  }

  /// Devuelve `true` si el perfil activo está bloqueado en este momento por
  /// límite diario de uso o por horario de descanso ("Hora de dormir").
  bool isUsageLockedNow({DateTime? now}) =>
      isTimeLimitReached(now: now) || isBedtimeActive(now: now);

  Future<void> recordForegroundSeconds(int seconds, {DateTime? now}) async {
    if (seconds <= 0) return;
    if (activePolicy.dailyLimitMinutes <= 0) return;
    final current = now ?? DateTime.now();
    final wasLocked = isTimeLimitReached(now: current);
    final entry = _usageEntry(activeProfile.id, current);
    entry['usedSec'] = ((entry['usedSec'] as num?)?.toInt() ?? 0) + seconds;
    final isNowLocked = isTimeLimitReached(now: current);
    await _persistUsage(current);
    if (!wasLocked && isNowLocked) {
      notifyListeners();
    }
  }

  Future<bool> grantExtraTimeMinutes(
    int minutes, {
    String? profileId,
    String pin = '',
    DateTime? now,
  }) async {
    if (minutes <= 0) return false;
    if (hasPin && !verifyPin(pin)) return false;
    final pid = profileId ?? activeProfile.id;
    final current = now ?? DateTime.now();
    final entry = _usageEntry(pid, current);
    entry['bonusMin'] = ((entry['bonusMin'] as num?)?.toInt() ?? 0) + minutes;
    await _persistUsage(current);
    notifyListeners();
    return true;
  }

  Future<bool> unlockBedtimeForToday({
    String? profileId,
    String pin = '',
    DateTime? now,
  }) async {
    if (hasPin && !verifyPin(pin)) return false;
    final pid = profileId ?? activeProfile.id;
    final current = now ?? DateTime.now();
    final entry = _usageEntry(pid, current);
    entry['bedtimeUnlocked'] = true;
    await _persistUsage(current);
    notifyListeners();
    return true;
  }

  Future<void> _persistUsage(DateTime now) async {
    try {
      // Limpia días antiguos (> 7 días) para mantener SharedPreferences mínimo.
      final cutoff = now.subtract(const Duration(days: 7));
      _usageByProfileDay.removeWhere((k, _) {
        final sep = k.lastIndexOf('|');
        if (sep < 0) return true;
        final dt = DateTime.tryParse(k.substring(sep + 1));
        return dt == null || dt.isBefore(cutoff);
      });
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kUsageKey, jsonEncode(_usageByProfileDay));
    } catch (_) {}
  }

  Future<void> load({bool force = false}) {
    if (!force && _loadFuture != null) return _loadFuture!;
    if (_loaded && !force) return Future<void>.value();
    final future = _loadInternal();
    _loadFuture = future;
    return future;
  }

  Future<void> _loadInternal() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_kProfilesKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List && decoded.isNotEmpty) {
          final list = <UserProfile>[];
          for (final item in decoded) {
            if (item is Map) {
              list.add(UserProfile.fromJson(Map<String, dynamic>.from(item)));
            }
          }
          if (list.isNotEmpty) _profiles = list;
        }
      }
      _activeId = sp.getString(_kActiveIdKey) ?? _profiles.first.id;
      _pinHash = sp.getString(_kPinHashKey) ?? '';
      _lockedDeviceProfileId = sp.getString(_kLockedDeviceProfileKey);
      if (_lockedDeviceProfileId != null &&
          _lockedDeviceProfileId!.isNotEmpty &&
          _profiles.any((p) => p.id == _lockedDeviceProfileId)) {
        // Dispositivo fijado en un perfil infantil/restringido: al abrir la app
        // SIEMPRE arranca en ese perfil (ideal para tablet o TV del cuarto).
        _activeId = _lockedDeviceProfileId!;
      } else {
        _lockedDeviceProfileId = null;
      }
      final rawUsage = sp.getString(_kUsageKey);
      _usageByProfileDay.clear();
      if (rawUsage != null && rawUsage.isNotEmpty) {
        final decodedUsage = jsonDecode(rawUsage);
        if (decodedUsage is Map) {
          decodedUsage.forEach((k, v) {
            if (k is String && v is Map) {
              _usageByProfileDay[k] = Map<String, dynamic>.from(v);
            }
          });
        }
      }
      try {
        _vaultPinHash = sp.getString(_kVaultPinHashKey) ?? '';
      } catch (_) {
        _vaultPinHash = '';
      }
      await Future.wait([
        WatchHistory().switchProfile(_activeId),
        MyListService.instance.switchProfile(_activeId),
      ]);
      _loaded = true;
    } catch (_) {
      _loaded = true;
    }
    // Bandera de servidor de +18 (no bloquea el arranque si no hay red).
    unawaited(refreshAdultZoneServerFlag());
    notifyListeners();
  }

  static String _hashPin(String pin, {String? uid}) {
    final cleanUid = (uid ?? '').trim();
    final salt = cleanUid.isNotEmpty ? '${_kPinSalt}_$cleanUid' : _kPinSalt;
    return sha256.convert(utf8.encode('$salt:${pin.trim()}')).toString();
  }

  bool verifyPin(String pin) {
    if (!hasPin) return true;
    if (isPinLockedOut) return false;
    final uid = InutilAuthService.instance.currentUser?.uid ?? '';
    final ok = (uid.isNotEmpty && _hashPin(pin, uid: uid) == _pinHash) ||
        // Retrocompatibilidad con hashes guardados antes de la sal por UID.
        _hashPin(pin) == _pinHash;
    if (ok) {
      _failedPinAttempts = 0;
      _pinLockedUntil = null;
      return true;
    }
    _failedPinAttempts++;
    if (_failedPinAttempts >= _maxFailedPinAttempts) {
      _pinLockedUntil = DateTime.now().add(_pinLockoutDuration);
    }
    return false;
  }

  // ── Bóveda Privada (+18): siempre protegida por PIN, jamás persistida abierta ─

  static String _hashVaultPin(String pin, {String? uid}) {
    final cleanUid = (uid ?? '').trim();
    final salt =
        cleanUid.isNotEmpty ? '${_kVaultPinSalt}_$cleanUid' : _kVaultPinSalt;
    return sha256.convert(utf8.encode('$salt:${pin.trim()}')).toString();
  }

  bool verifyPrivateVaultPin(String pin) {
    if (isKidsMode || !hasPrivateVaultPin) return false;
    final clean = pin.trim();
    if (!RegExp(r'^\d{4}$').hasMatch(clean)) return false;
    final uid = InutilAuthService.instance.currentUser?.uid ?? '';
    if (uid.isNotEmpty && _hashVaultPin(clean, uid: uid) == _vaultPinHash) {
      return true;
    }
    return _hashVaultPin(clean) == _vaultPinHash;
  }

  Future<bool> setPrivateVaultPin(String newPin) async {
    if (isKidsMode) return false;
    final clean = newPin.trim();
    if (!RegExp(r'^\d{4}$').hasMatch(clean)) return false;
    final uid = InutilAuthService.instance.currentUser?.uid ?? '';
    _vaultPinHash = _hashVaultPin(clean, uid: uid);
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kVaultPinHashKey, _vaultPinHash);
    } catch (_) {}
    return true;
  }

  Future<bool> changePrivateVaultPin(String currentPin, String newPin) async {
    if (!verifyPrivateVaultPin(currentPin)) return false;
    return setPrivateVaultPin(newPin);
  }

  Future<bool> clearPrivateVaultPin(String currentPin) async {
    if (!verifyPrivateVaultPin(currentPin)) return false;
    _vaultPinHash = '';
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(_kVaultPinHashKey);
    } catch (_) {}
    return true;
  }

  Future<bool> setPin(String newPin) async {
    final clean = newPin.trim();
    if (!RegExp(r'^\d{4}$').hasMatch(clean)) return false;
    final uid = InutilAuthService.instance.currentUser?.uid ?? '';
    _pinHash = _hashPin(clean, uid: uid);
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kPinHashKey, _pinHash);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
    return true;
  }

  Future<bool> clearPin(String currentPin) async {
    if (!verifyPin(currentPin)) return false;
    _pinHash = '';
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(_kPinHashKey);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
    return true;
  }

  /// Cambia de perfil. Si se intenta salir de un perfil infantil/restringido o
  /// fijado en este equipo y hay PIN, exige [pin].
  /// Recarga el historial y Mi Lista aislados para el perfil seleccionado.
  Future<bool> switchProfile(String profileId, {String pin = ''}) async {
    final target = _profiles.where((p) => p.id == profileId).firstOrNull;
    if (target == null) return false;
    if (requiresPinToSwitchTo(target) && !verifyPin(pin)) {
      return false;
    }
    _activeId = target.id;
    debugPrint(
        '[ProfileService] switchProfile -> ${target.id} (kids=${target.isKids}, tier=${target.policy.maturity.id})');
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kActiveIdKey, _activeId);
      // Cambiar historial y Mi Lista ANTES de notificar a la UI para evitar
      // mostrar un destello con títulos del perfil anterior al entrar a Niños.
      await Future.wait([
        WatchHistory().switchProfile(_activeId),
        MyListService.instance.switchProfile(_activeId),
      ]);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
    notifyListeners();
    return true;
  }

  /// Actualiza la política de Control Parental de [profileId] (exige PIN si existe).
  Future<bool> updateProfilePolicy(
    String profileId,
    ParentalProfilePolicy policy, {
    String pin = '',
  }) async {
    if (hasPin && !verifyPin(pin)) return false;
    final idx = _profiles.indexWhere((p) => p.id == profileId);
    if (idx < 0) return false;
    final current = _profiles[idx];
    final updated = current.copyWith(
      policy: policy,
      isKids: policy.isKidsTier,
    );
    _profiles = [
      for (var i = 0; i < _profiles.length; i++)
        if (i == idx) updated else _profiles[i],
    ];
    notifyListeners();
    await _persistProfiles();
    return true;
  }

  /// Fija (o libera con `null`) el perfil con el que arranca siempre este equipo
  /// (tablet o TV del cuarto de los hijos). Es local al equipo y exige PIN.
  Future<bool> setDeviceLockedProfile(
    String? profileId, {
    String pin = '',
  }) async {
    if (hasPin && !verifyPin(pin)) return false;
    if (profileId != null && !_profiles.any((p) => p.id == profileId)) {
      return false;
    }
    _lockedDeviceProfileId = profileId;
    try {
      final sp = await SharedPreferences.getInstance();
      if (profileId == null) {
        await sp.remove(_kLockedDeviceProfileKey);
      } else {
        await sp.setString(_kLockedDeviceProfileKey, profileId);
      }
    } catch (_) {}
    notifyListeners();
    return true;
  }

  Future<bool> addProfile({
    required String name,
    bool isKids = false,
    int colorHex = 0xFFC084FC,
    ParentalProfilePolicy? policy,
    String pin = '',
  }) async {
    // Impide bypass: desde un perfil restringido con PIN no se puede crear otro
    // perfil sin ingresar el PIN parental.
    if (isRestrictedProfile && hasPin && !verifyPin(pin)) return false;
    final clean = name.trim();
    if (clean.isEmpty || _profiles.length >= 4) return false;
    final id = 'p_${DateTime.now().millisecondsSinceEpoch}';
    final effectivePolicy = policy ??
        (isKids
            ? ParentalProfilePolicy.kids()
            : ParentalProfilePolicy.unrestricted());
    _profiles = [
      ..._profiles,
      UserProfile(
        id: id,
        name: clean,
        isKids: effectivePolicy.isKidsTier,
        colorHex: colorHex,
        policy: effectivePolicy,
      ),
    ];
    notifyListeners();
    await _persistProfiles();
    return true;
  }

  Future<bool> deleteProfile(String id, {String pin = ''}) async {
    if (id == 'main' || _profiles.length <= 1) return false;
    // Evita bypass de control parental borrando el perfil infantil activo.
    if ((isRestrictedProfile || _activeId == id || _lockedDeviceProfileId == id) &&
        hasPin &&
        !verifyPin(pin)) {
      return false;
    }
    _profiles = _profiles.where((p) => p.id != id).toList();
    if (_lockedDeviceProfileId == id) {
      _lockedDeviceProfileId = null;
      try {
        final sp = await SharedPreferences.getInstance();
        await sp.remove(_kLockedDeviceProfileKey);
      } catch (_) {}
    }
    if (_activeId == id) {
      _activeId = _profiles.first.id;
      await Future.wait([
        WatchHistory().switchProfile(_activeId),
        MyListService.instance.switchProfile(_activeId),
      ]);
    }
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove('inutiltv_watch_history_v1_$id');
      await sp.remove('inutiltv_watched_episodes_v1_$id');
      await sp.remove('inutiltv_my_list_v1_$id');
      await sp.remove('inutiltv_my_list_deleted_v1_$id');
    } catch (_) {}
    notifyListeners();
    await _persistProfiles();
    return true;
  }

  /// Verifica si un título VOD es apto para el perfil activo.
  ///
  /// Política de 3 capas (fail-closed) en Modo Niños:
  /// 1. Contenido sexual/explícito → bloqueado siempre.
  /// 2. Franquicia infantil verificada en el título → permitido.
  /// 3. Temas maduros → bloqueado; si no, exige género familiar/infantil
  ///    explícito (para anime sólo `infantil`/`familia`/`kodomo`).
  bool isVodAllowed(VodItem item) {
    final tier = activePolicy.maturity;
    if (tier == ParentalMaturityTier.adult && !isKidsMode) return true;
    if (tier == ParentalMaturityTier.teen && !isKidsMode) {
      // Juvenil (13+): bloquea todo contenido explícito/sexual/NSFW/TV-MA.
      return !isExplicitAdult(item);
    }
    return isVodAllowedForKids(item);
  }

  /// Evaluación pura del filtro infantil (independiente del perfil activo).
  static bool isVodAllowedForKids(VodItem item) {
    // 0. Bloqueo absoluto de contenido adulto explícito (BD JKAnime + TMDB + regex).
    if (isExplicitAdult(item)) return false;
    final db = item.kidsAllowed ?? AdultContentFilter.instance.tmdbKidsAllowed(item);
    if (db != null) return db;
    final combined = '${item.genre} ${item.title} ${item.overview}';
    if (_kidsSafeFranchiseRe.hasMatch(item.title)) return true;
    if (_matureThemesRe.hasMatch(combined)) return false;
    if (item.isAnime) return _kidsSafeAnimeGenreRe.hasMatch(item.genre);
    return _kidsSafeGenreRe.hasMatch(item.genre);
  }

  /// Contenido para adultos (hentai, ecchi, yaoi, yuri, +18, NSFW, erótico,
  /// certificaciones TMDB TV-MA/R/NC-17/18+, y géneros terror/crimen/suspenso).
  ///
  /// Es el filtro unificado que el Perfil Niños aplica en TODAS las listas y
  /// superficies: rápido (O(1) por clave de contenido, 0 tirones en scroll),
  /// respaldado por la BD real de JKAnime + TMDB persistente y sin vaciar el
  /// catálogo familiar ni el shounen mainstream.
  static bool isExplicitAdult(VodItem item) {
    if (item.kidsAllowed == false) return true;
    // 1. Veredicto TMDB persistido (content_ratings TV-MA/18+, release_dates R/NC-17/C/D, adult).
    if (AdultContentFilter.instance.tmdbKidsAllowed(item) == false) return true;
    // 2. BD real de JKAnime (hentai, ecchi, yaoi, yuri, shounen-ai, shoujo-ai, terror)
    //    consultada SIN cachear porque se puebla en background al arrancar.
    if (AdultContentFilter.instance.isAdultSlug(item)) return true;
    // 3. Géneros para adultos en la etiqueta del catálogo (corta y fiable).
    if (_kidsBlockedGenreRe.hasMatch(item.genre)) return true;
    // 4. Memoización por clave de contenido (no por identidad de objeto, para
    //    que `toVodItem()` en Home/Seguir viendo también acierte en O(1)).
    final cacheKey =
        '${item.id}|${item.title}|${item.genre}|${item.overview.length}';
    final cached = _hardAdultByKey[cacheKey];
    if (cached != null) return cached;
    final combined = '${item.genre} ${item.title} ${item.overview}';
    final hit = _hardAdultRe.hasMatch(combined);
    _hardAdultByKey[cacheKey] = hit;
    if (_hardAdultByKey.length > 512) {
      _hardAdultByKey.remove(_hardAdultByKey.keys.first);
    }
    return hit;
  }

  /// Géneros que por sí solos acreditan contenido NO apto para el Perfil Niños:
  /// terror/horror, crimen, suspenso/thriller y etiquetas sexuales/adultas.
  static final RegExp _kidsBlockedGenreRe = RegExp(
    r'\b(terror|horror|gore|slasher|thriller|suspense|suspenso|crimen|crime|'
    r'hentai|ecchi|er[oó]tic[oa]?|yaoi|yuri|adulto?s?)\b',
    caseSensitive: false,
  );

  /// Caché LRU acotada por clave de contenido (máx. 512 entradas) para no
  /// re-evaluar `_hardAdultRe` en cada frame del scroll ni en reconstrucciones
  /// de `WatchProgress.toVodItem()`.
  static final Map<String, bool> _hardAdultByKey = <String, bool>{};

  /// Verifica si un canal en vivo es apto para el perfil activo (allowlist en Niños,
  /// bloqueo de canales explícitos/NSFW en Juvenil).
  bool isChannelAllowed(Channel channel) {
    final tier = activePolicy.maturity;
    if (tier == ParentalMaturityTier.adult && !isKidsMode) return true;
    if (channel.nsfw) return false;
    final combined = '${channel.group} ${channel.name}';
    if (_hardAdultRe.hasMatch(combined)) return false;
    if (tier == ParentalMaturityTier.teen && !isKidsMode) return true;
    if (_matureThemesRe.hasMatch(combined)) return false;
    return _kidsSafeChannelRe.hasMatch(combined);
  }

  /// Indica si un chip/categoría de género debe mostrarse en la UI.
  static bool isKidsAllowedGenreLabel(String label) =>
      _kidsAllowedChipRe.hasMatch(label.trim());

  bool isGenreChipAllowed(String label) {
    if (!isKidsMode) return true;
    return isKidsAllowedGenreLabel(label);
  }

  Future<void> _persistProfiles() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _kProfilesKey,
        jsonEncode(_profiles.map((p) => p.toJson()).toList()),
      );
      await sp.setString(_kActiveIdKey, _activeId);
      InutilTvCloudBackupService.instance.schedulePush();
    } catch (_) {}
  }

  @visibleForTesting
  void resetForTest() {
    _profiles = List<UserProfile>.from(_defaultProfiles);
    _activeId = 'main';
    _pinHash = '';
    _lockedDeviceProfileId = null;
    _usageByProfileDay.clear();
    _failedPinAttempts = 0;
    _pinLockedUntil = null;
    _loaded = false;
    _loadFuture = null;
    _hardAdultByKey.clear();
    notifyListeners();
  }
}
