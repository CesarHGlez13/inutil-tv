import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'firebase_auth_service.dart';
import 'firebase_firestore_service.dart';

/// Presets creativos oficiales compartidos con Inutix Music (`DefaultProfileAvatar`).
/// Mantener exactamente los mismos IDs garantiza paridad 1:1 en
/// `users/{uid}/data/backup_profile_avatar`.
enum InutixProfileAvatarPreset {
  vinylAstronaut(
    id: 'vinyl_astronaut',
    label: 'Astronauta',
    primaryHex: 0xFF6366F1,
    secondaryHex: 0xFF0EA5E9,
  ),
  neonFoxDj(
    id: 'neon_fox_dj',
    label: 'Zorro Neón',
    primaryHex: 0xFFF97316,
    secondaryHex: 0xFFEC4899,
  ),
  cyberCatLofi(
    id: 'cyber_cat_lofi',
    label: 'Gato Lo-Fi',
    primaryHex: 0xFFA855F7,
    secondaryHex: 0xFF3B82F6,
  ),
  crystalOwl(
    id: 'crystal_owl',
    label: 'Búho Cristal',
    primaryHex: 0xFF06B6D4,
    secondaryHex: 0xFF10B981,
  ),
  liquidChromeOrb(
    id: 'liquid_chrome_orb',
    label: 'Esfera Hi-Fi',
    primaryHex: 0xFF64748B,
    secondaryHex: 0xFFCBD5E1,
  ),
  retroCassetteBot(
    id: 'retro_cassette_bot',
    label: 'Bot Retro',
    primaryHex: 0xFFEAB308,
    secondaryHex: 0xFFEF4444,
  ),
  synthwaveWolf(
    id: 'synthwave_wolf',
    label: 'Lobo Synth',
    primaryHex: 0xFFEC4899,
    secondaryHex: 0xFF8B5CF6,
  ),
  auroraHeadphones(
    id: 'aurora_headphones',
    label: 'Aurora',
    primaryHex: 0xFF10B981,
    secondaryHex: 0xFF06B6D4,
  );

  const InutixProfileAvatarPreset({
    required this.id,
    required this.label,
    required this.primaryHex,
    required this.secondaryHex,
  });

  final String id;
  final String label;
  final int primaryHex;
  final int secondaryHex;

  static InutixProfileAvatarPreset? fromId(String? raw) {
    final clean = (raw ?? '').trim();
    if (clean.isEmpty) return null;
    for (final p in values) {
      if (p.id == clean) return p;
    }
    return null;
  }
}

/// Servicio unificado de avatar de perfil en la nube (Inutix Music ↔ Inutix TV).
///
/// Lee y escribe exactamente el mismo documento Firestore que Inutix Music:
/// `users/{uid}/data/backup_profile_avatar`:
/// - `kind`: `'custom'` | `'preset'` | `'none'`
/// - `imageBase64`: JPEG compacto (320×320, <= 180 KB) cuando `kind == 'custom'`
/// - `presetId`: ID de [InutixProfileAvatarPreset] cuando `kind == 'preset'`
/// - `updatedAt`: ISO-8601 UTC para resolver conflictos por recencia.
///
/// De esta forma la foto elegida en Inutix Music aparece automáticamente en
/// Inutix TV (móvil y Smart TV) sin configurarla dos veces, y viceversa.
class CloudProfileAvatarService extends ChangeNotifier {
  CloudProfileAvatarService._();
  static final CloudProfileAvatarService instance =
      CloudProfileAvatarService._();

  static const String docSuffix = 'data/backup_profile_avatar';
  static const int maxCloudBytes = 256 * 1024;

  static const String _kPrefPrefix = 'inutix_cloud_avatar_v1';

  @visibleForTesting
  Directory? testSupportDir;

  String _loadedUid = '';
  String _kind = 'none'; // 'custom' | 'preset' | 'none'
  InutixProfileAvatarPreset? _preset;
  Uint8List? _customBytes;
  String _updatedAtIso = '';
  bool _syncing = false;
  int _opGen = 0;

  String get kind => _kind;
  InutixProfileAvatarPreset? get preset => _preset;
  Uint8List? get customBytes => _customBytes;
  String get updatedAtIso => _updatedAtIso;
  bool get hasAvatar =>
      (_kind == 'custom' && _customBytes != null && _customBytes!.isNotEmpty) ||
      (_kind == 'preset' && _preset != null);
  bool get isSyncing => _syncing;

  String _key(String uid, String field) => '${_kPrefPrefix}_${uid}_$field';

  Future<File?> _avatarFileFor(String uid) async {
    try {
      final base = testSupportDir ?? await getApplicationSupportDirectory();
      final dir = Directory('${base.path}/profile_avatars');
      if (!await dir.exists()) await dir.create(recursive: true);
      final safeUid = uid.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      return File('${dir.path}/avatar_$safeUid.jpg');
    } catch (_) {
      return null;
    }
  }

  /// Carga en memoria el avatar local persistido para la cuenta activa.
  Future<void> loadForCurrentUser({String? overrideUid}) async {
    final uid =
        (overrideUid ?? InutilAuthService.instance.currentUser?.uid ?? '')
            .trim();
    if (uid.isEmpty) {
      _clearMemory();
      return;
    }
    if (_loadedUid == uid && (hasAvatar || _updatedAtIso.isNotEmpty)) return;
    _loadedUid = uid;
    try {
      final sp = await SharedPreferences.getInstance();
      final savedKind = sp.getString(_key(uid, 'kind')) ?? 'none';
      final savedPreset = InutixProfileAvatarPreset.fromId(
        sp.getString(_key(uid, 'preset')),
      );
      final savedUpdated = sp.getString(_key(uid, 'updatedAt')) ?? '';
      Uint8List? bytes;
      if (savedKind == 'custom') {
        final file = await _avatarFileFor(uid);
        if (file != null && await file.exists()) {
          final raw = await file.readAsBytes();
          if (raw.isNotEmpty && raw.length <= maxCloudBytes) {
            bytes = raw;
          }
        }
      }
      _kind = (savedKind == 'custom' && bytes != null)
          ? 'custom'
          : (savedKind == 'preset' && savedPreset != null)
              ? 'preset'
              : 'none';
      _preset = _kind == 'preset' ? savedPreset : null;
      _customBytes = _kind == 'custom' ? bytes : null;
      _updatedAtIso = savedUpdated;
      notifyListeners();
    } catch (e) {
      debugPrint('[CloudAvatar] load err: $e');
    }
  }

  /// Descarga `users/{uid}/data/backup_profile_avatar` (compatible con Inutix Music)
  /// y actualiza la copia local si el respaldo remoto es más reciente o no había local.
  Future<bool> pullFromCloud({String? overrideUid}) async {
    final uid =
        (overrideUid ?? InutilAuthService.instance.currentUser?.uid ?? '')
            .trim();
    if (uid.isEmpty) return false;
    if (_syncing) return false;
    _syncing = true;
    final myGen = _opGen;
    try {
      await loadForCurrentUser(overrideUid: uid);
      final doc = await InutilFirestoreService.instance
          .getDocument('users/$uid/$docSuffix');
      if (myGen != _opGen) return false;
      if (doc == null || doc.isEmpty) return false;

      final remoteKind = (doc['kind'] ?? '').toString().trim();
      final remoteUpdatedRaw = (doc['updatedAt'] ?? '').toString().trim();
      final remoteUpdatedAt = DateTime.tryParse(remoteUpdatedRaw)?.toUtc();
      final localUpdatedAt = DateTime.tryParse(_updatedAtIso)?.toUtc();
      final remoteIsNewer = remoteUpdatedAt != null &&
          (localUpdatedAt == null || remoteUpdatedAt.isAfter(localUpdatedAt));

      if (hasAvatar && !remoteIsNewer) return false;

      final sp = await SharedPreferences.getInstance();

      if (remoteKind == 'custom') {
        final b64 = (doc['imageBase64'] ?? '').toString().trim();
        if (b64.isEmpty) return false;
        final bytes = base64Decode(b64);
        if (bytes.isEmpty || bytes.length > maxCloudBytes) return false;
        final file = await _avatarFileFor(uid);
        if (file != null) {
          await file.writeAsBytes(bytes, flush: true);
        }
        _loadedUid = uid;
        _kind = 'custom';
        _customBytes = bytes;
        _preset = null;
        _updatedAtIso = remoteUpdatedRaw;
        await sp.setString(_key(uid, 'kind'), 'custom');
        await sp.remove(_key(uid, 'preset'));
        await sp.setString(_key(uid, 'updatedAt'), remoteUpdatedRaw);
        notifyListeners();
        return true;
      }

      if (remoteKind == 'preset') {
        final preset = InutixProfileAvatarPreset.fromId(
          doc['presetId']?.toString(),
        );
        if (preset == null) return false;
        _loadedUid = uid;
        _kind = 'preset';
        _preset = preset;
        _customBytes = null;
        _updatedAtIso = remoteUpdatedRaw;
        await sp.setString(_key(uid, 'kind'), 'preset');
        await sp.setString(_key(uid, 'preset'), preset.id);
        await sp.setString(_key(uid, 'updatedAt'), remoteUpdatedRaw);
        final file = await _avatarFileFor(uid);
        if (file != null && await file.exists()) {
          await file.delete().catchError((_) => file);
        }
        notifyListeners();
        return true;
      }

      if (remoteKind == 'none' && remoteIsNewer) {
        _loadedUid = uid;
        _kind = 'none';
        _preset = null;
        _customBytes = null;
        _updatedAtIso = remoteUpdatedRaw;
        await sp.setString(_key(uid, 'kind'), 'none');
        await sp.remove(_key(uid, 'preset'));
        await sp.setString(_key(uid, 'updatedAt'), remoteUpdatedRaw);
        final file = await _avatarFileFor(uid);
        if (file != null && await file.exists()) {
          await file.delete().catchError((_) => file);
        }
        notifyListeners();
        return true;
      }

      return false;
    } catch (e) {
      debugPrint('[CloudAvatar] pull err: $e');
      return false;
    } finally {
      _syncing = false;
    }
  }

  /// Selecciona un preset creativo y lo sincroniza en `users/{uid}/data/backup_profile_avatar`
  /// para que también se refleje en Inutix Music.
  Future<bool> setPreset(
    InutixProfileAvatarPreset preset, {
    String? overrideUid,
  }) async {
    final uid =
        (overrideUid ?? InutilAuthService.instance.currentUser?.uid ?? '')
            .trim();
    if (uid.isEmpty) return false;
    _opGen++;
    final stamp = DateTime.now().toUtc().toIso8601String();
    _loadedUid = uid;
    _kind = 'preset';
    _preset = preset;
    _customBytes = null;
    _updatedAtIso = stamp;
    notifyListeners();

    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_key(uid, 'kind'), 'preset');
      await sp.setString(_key(uid, 'preset'), preset.id);
      await sp.setString(_key(uid, 'updatedAt'), stamp);
      final file = await _avatarFileFor(uid);
      if (file != null && await file.exists()) {
        await file.delete().catchError((_) => file);
      }
      return await InutilFirestoreService.instance.setDocument(
        'users/$uid/$docSuffix',
        {
          'kind': 'preset',
          'presetId': preset.id,
          'updatedAt': stamp,
        },
      );
    } catch (e) {
      debugPrint('[CloudAvatar] setPreset err: $e');
      return false;
    }
  }

  /// Sube el estado local actual a `users/{uid}/data/backup_profile_avatar`
  /// si existe un avatar configurado y no hay una versión más reciente en la nube
  /// (jamás pisa una foto nueva elegida desde Inutix Music).
  Future<bool> pushToCloudIfConfigured({String? overrideUid}) async {
    final uid =
        (overrideUid ?? InutilAuthService.instance.currentUser?.uid ?? '')
            .trim();
    if (uid.isEmpty || !hasAvatar) return false;
    final stamp = _updatedAtIso.isNotEmpty
        ? _updatedAtIso
        : DateTime.now().toUtc().toIso8601String();
    try {
      final remote = await InutilFirestoreService.instance
          .getDocument('users/$uid/$docSuffix');
      if (remote != null && remote.isNotEmpty) {
        final remoteUpdatedAt =
            DateTime.tryParse((remote['updatedAt'] ?? '').toString().trim())
                ?.toUtc();
        final localUpdatedAt = DateTime.tryParse(stamp)?.toUtc();
        if (remoteUpdatedAt != null &&
            localUpdatedAt != null &&
            remoteUpdatedAt.isAfter(localUpdatedAt)) {
          // El avatar en la nube (ej. desde Inutix Music) es más reciente:
          // lo respetamos y actualizamos localmente en lugar de sobreescribirlo.
          await pullFromCloud(overrideUid: uid);
          return false;
        }
      }
      if (_kind == 'custom' &&
          _customBytes != null &&
          _customBytes!.isNotEmpty) {
        return await InutilFirestoreService.instance.setDocument(
          'users/$uid/$docSuffix',
          {
            'kind': 'custom',
            'imageBase64': base64Encode(_customBytes!),
            'mimeType': 'image/jpeg',
            'byteLength': _customBytes!.length,
            'updatedAt': stamp,
          },
        );
      }
      if (_kind == 'preset' && _preset != null) {
        return await InutilFirestoreService.instance.setDocument(
          'users/$uid/$docSuffix',
          {
            'kind': 'preset',
            'presetId': _preset!.id,
            'updatedAt': stamp,
          },
        );
      }
    } catch (e) {
      debugPrint('[CloudAvatar] push err: $e');
    }
    return false;
  }

  /// Limpia únicamente el caché en RAM al cambiar de cuenta o cerrar sesión.
  void onAccountChanged() {
    _clearMemory();
  }

  void _clearMemory() {
    _loadedUid = '';
    _kind = 'none';
    _preset = null;
    _customBytes = null;
    _updatedAtIso = '';
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest() {
    testSupportDir = null;
    _syncing = false;
    _clearMemory();
  }
}
