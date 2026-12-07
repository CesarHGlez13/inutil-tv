import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'inutil_cloud_backup_service.dart';

/// Perfil de visualización dentro de una misma cuenta Inutix (Principal, Niños, etc.).
@immutable
class UserProfile {
  final String id;
  final String name;
  final bool isKids;
  final int colorHex;

  const UserProfile({
    required this.id,
    required this.name,
    this.isKids = false,
    this.colorHex = 0xFF38BDF8,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'isKids': isKids,
        'colorHex': colorHex,
      };

  factory UserProfile.fromJson(Map<String, dynamic> j) => UserProfile(
        id: (j['id'] ?? 'main').toString(),
        name: (j['name'] ?? 'Principal').toString(),
        isKids: j['isKids'] == true,
        colorHex: (j['colorHex'] as num?)?.toInt() ?? 0xFF38BDF8,
      );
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

  static final RegExp _blockedKidsGenresRe = RegExp(
    r'\b(terror|horror|crimen|crime|adulto|adult|er[oó]tic|xxx|\+18|gore|thriller|suspenso)\b',
    caseSensitive: false,
  );

  List<UserProfile> _profiles = List<UserProfile>.from(_defaultProfiles);
  String _activeId = 'main';
  String _pinHash = '';
  bool _loaded = false;

  List<UserProfile> get profiles => List.unmodifiable(_profiles);
  UserProfile get activeProfile => _profiles.firstWhere(
        (p) => p.id == _activeId,
        orElse: () => _profiles.first,
      );
  bool get isKidsMode => activeProfile.isKids;
  bool get hasPin => _pinHash.isNotEmpty;

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    _loaded = true;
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
    } catch (_) {}
    notifyListeners();
  }

  static String _hashPin(String pin) =>
      sha256.convert(utf8.encode('$_kPinSalt:${pin.trim()}')).toString();

  bool verifyPin(String pin) {
    if (!hasPin) return true;
    return _hashPin(pin) == _pinHash;
  }

  Future<bool> setPin(String newPin) async {
    final clean = newPin.trim();
    if (!RegExp(r'^\d{4}$').hasMatch(clean)) return false;
    _pinHash = _hashPin(clean);
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kPinHashKey, _pinHash);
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
    } catch (_) {}
    return true;
  }

  /// Cambia de perfil. Si se intenta salir de Modo Niños y hay PIN, exige [pin].
  Future<bool> switchProfile(String profileId, {String pin = ''}) async {
    final target = _profiles.where((p) => p.id == profileId).firstOrNull;
    if (target == null) return false;
    if (isKidsMode && !target.isKids && hasPin && !verifyPin(pin)) {
      return false;
    }
    _activeId = target.id;
    notifyListeners();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kActiveIdKey, _activeId);
    } catch (_) {}
    return true;
  }

  Future<bool> addProfile({
    required String name,
    bool isKids = false,
    int colorHex = 0xFFC084FC,
  }) async {
    final clean = name.trim();
    if (clean.isEmpty || _profiles.length >= 4) return false;
    final id = 'p_${DateTime.now().millisecondsSinceEpoch}';
    _profiles = [
      ..._profiles,
      UserProfile(id: id, name: clean, isKids: isKids, colorHex: colorHex),
    ];
    notifyListeners();
    await _persistProfiles();
    return true;
  }

  Future<bool> deleteProfile(String id) async {
    if (id == 'main' || _profiles.length <= 1) return false;
    _profiles = _profiles.where((p) => p.id != id).toList();
    if (_activeId == id) _activeId = _profiles.first.id;
    notifyListeners();
    await _persistProfiles();
    return true;
  }

  /// Verifica si un título VOD es apto para el perfil activo.
  bool isVodAllowed(VodItem item) {
    if (!isKidsMode) return true;
    final combined = '${item.genre} ${item.title}';
    return !_blockedKidsGenresRe.hasMatch(combined);
  }

  /// Verifica si un canal en vivo es apto para el perfil activo.
  bool isChannelAllowed(Channel channel) {
    if (!isKidsMode) return true;
    if (channel.nsfw) return false;
    final combined = '${channel.group} ${channel.name}';
    return !_blockedKidsGenresRe.hasMatch(combined);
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
    _loaded = false;
    notifyListeners();
  }
}
