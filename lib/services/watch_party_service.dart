import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'firebase_auth_service.dart';
import 'license_guard.dart';
import 'firebase_firestore_service.dart';

typedef WatchPartyDocGetter = Future<Map<String, dynamic>?> Function(
    String path);
typedef WatchPartyDocSetter = Future<bool> Function(
  String path,
  Map<String, dynamic> data, {
  bool merge,
});
typedef WatchPartyDocDeleter = Future<bool> Function(String path);

/// Referencia serializable de la película o episodio activo en una Sala de Cine.
@immutable
class WatchPartyMedia {
  final String vodId;
  final String title;
  final String subtitle;
  final String poster;
  final String backdrop;
  final String year;
  final String genre;
  final String slug;
  final String provider;
  final bool isSeries;
  final bool isAnime;
  final int seasonNumber;
  final int episodeNumber;
  final String episodeTitle;
  final String episodeSlug;
  final String directUrl;

  const WatchPartyMedia({
    required this.vodId,
    required this.title,
    this.subtitle = '',
    this.poster = '',
    this.backdrop = '',
    this.year = '',
    this.genre = '',
    this.slug = '',
    this.provider = '',
    this.isSeries = false,
    this.isAnime = false,
    this.seasonNumber = 1,
    this.episodeNumber = 1,
    this.episodeTitle = '',
    this.episodeSlug = '',
    this.directUrl = '',
  });

  bool get isValid => title.trim().isNotEmpty;

  String get mediaKey => isSeries
      ? '$vodId#s${seasonNumber}e$episodeNumber'
      : (vodId.isNotEmpty ? vodId : title.trim().toLowerCase());

  factory WatchPartyMedia.fromVodItem(
    VodItem item, {
    VodEpisode? episode,
    String directUrl = '',
  }) {
    return WatchPartyMedia(
      vodId: item.id,
      title: item.title,
      subtitle: episode != null
          ? 'T${episode.seasonNumber} · Ep. ${episode.episodeNumber}'
              '${episode.title.isNotEmpty ? " — ${episode.title}" : ""}'
          : '${item.year.isNotEmpty ? "${item.year} · " : ""}${item.genre}',
      poster: item.poster,
      backdrop: item.backdrop,
      year: item.year,
      genre: item.genre,
      slug: item.slug,
      provider: item.provider,
      isSeries: item.isSeries || episode != null,
      isAnime: item.isAnime,
      seasonNumber: episode?.seasonNumber ?? 1,
      episodeNumber: episode?.episodeNumber ?? 1,
      episodeTitle: episode?.title ?? '',
      episodeSlug: episode?.slug ?? '',
      directUrl: directUrl,
    );
  }

  VodItem toVodItem() {
    final ep = isSeries ? toVodEpisode() : null;
    final src = (!isSeries && directUrl.startsWith('http'))
        ? [StreamSource(url: directUrl, quality: 'Sala')]
        : const <StreamSource>[];
    return VodItem(
      id: vodId.isNotEmpty ? vodId : 'party_${title.hashCode}',
      title: title,
      poster: poster,
      backdrop: backdrop,
      year: year,
      genre: genre,
      isSeries: isSeries,
      isAnime: isAnime,
      slug: slug,
      provider: provider,
      sources: src,
      episodes: ep != null ? [ep] : const [],
    );
  }

  VodEpisode toVodEpisode() => VodEpisode(
        id: '${vodId}_s${seasonNumber}e$episodeNumber',
        title:
            episodeTitle.isNotEmpty ? episodeTitle : 'Episodio $episodeNumber',
        episodeNumber: episodeNumber,
        seasonNumber: seasonNumber,
        slug: episodeSlug,
        provider: provider,
        sources: directUrl.startsWith('http')
            ? [StreamSource(url: directUrl, quality: 'Sala')]
            : const [],
      );

  Map<String, dynamic> toJson() => {
        'vodId': vodId,
        'title': title,
        'subtitle': subtitle,
        'poster': poster,
        'backdrop': backdrop,
        'year': year,
        'genre': genre,
        'slug': slug,
        'provider': provider,
        'isSeries': isSeries,
        'isAnime': isAnime,
        'seasonNumber': seasonNumber,
        'episodeNumber': episodeNumber,
        'episodeTitle': episodeTitle,
        'episodeSlug': episodeSlug,
        'directUrl': directUrl,
      };

  static WatchPartyMedia? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final title = (m['title'] ?? '').toString().trim();
    if (title.isEmpty) return null;
    return WatchPartyMedia(
      vodId: (m['vodId'] ?? '').toString(),
      title: title,
      subtitle: (m['subtitle'] ?? '').toString(),
      poster: (m['poster'] ?? '').toString(),
      backdrop: (m['backdrop'] ?? '').toString(),
      year: (m['year'] ?? '').toString(),
      genre: (m['genre'] ?? '').toString(),
      slug: (m['slug'] ?? '').toString(),
      provider: (m['provider'] ?? '').toString(),
      isSeries: m['isSeries'] == true,
      isAnime: m['isAnime'] == true,
      seasonNumber: (m['seasonNumber'] as num?)?.toInt() ?? 1,
      episodeNumber: (m['episodeNumber'] as num?)?.toInt() ?? 1,
      episodeTitle: (m['episodeTitle'] ?? '').toString(),
      episodeSlug: (m['episodeSlug'] ?? '').toString(),
      directUrl: (m['directUrl'] ?? '').toString(),
    );
  }
}

/// Participante conectado en una Sala de Cine.
@immutable
class WatchPartyMember {
  final String uid;
  final String displayName;
  final int lastSeenMs;
  final bool isHost;

  const WatchPartyMember({
    required this.uid,
    required this.displayName,
    required this.lastSeenMs,
    required this.isHost,
  });

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'displayName': displayName,
        'lastSeenMs': lastSeenMs,
        'isHost': isHost,
      };

  static WatchPartyMember? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final uid = (m['uid'] ?? '').toString().trim();
    if (uid.isEmpty) return null;
    return WatchPartyMember(
      uid: uid,
      displayName: (m['displayName'] ?? 'Invitado').toString(),
      lastSeenMs: (m['lastSeenMs'] as num?)?.toInt() ?? 0,
      isHost: m['isHost'] == true,
    );
  }
}

/// Reacción rápida o mensaje corto en el chat de la Sala de Cine.
@immutable
class WatchPartyMessage {
  final String id;
  final String uid;
  final String senderName;
  final String text;
  final String emoji;
  final int createdAtMs;

  const WatchPartyMessage({
    required this.id,
    required this.uid,
    required this.senderName,
    this.text = '',
    this.emoji = '',
    required this.createdAtMs,
  });

  bool get isReaction => emoji.isNotEmpty && text.isEmpty;

  Map<String, dynamic> toJson() => {
        'id': id,
        'uid': uid,
        'senderName': senderName,
        'text': text,
        'emoji': emoji,
        'createdAtMs': createdAtMs,
      };

  static WatchPartyMessage? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final id = (m['id'] ?? '').toString().trim();
    final text = (m['text'] ?? '').toString().trim();
    final emoji = (m['emoji'] ?? '').toString().trim();
    if (id.isEmpty || (text.isEmpty && emoji.isEmpty)) return null;
    return WatchPartyMessage(
      id: id,
      uid: (m['uid'] ?? '').toString(),
      senderName: (m['senderName'] ?? 'Invitado').toString(),
      text: text,
      emoji: emoji,
      createdAtMs: (m['createdAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Estado completo de una Sala de Cine sincronizada.
@immutable
class WatchPartyState {
  static const String kindCinema = 'cinema_room';

  final String code;
  final String kind;
  final String name;
  final String hostUid;
  final String hostName;
  final WatchPartyMedia? media;
  final bool isPlaying;
  final int positionMs;
  final int playbackUpdatedAtMs;
  final double speed;
  final List<WatchPartyMember> members;
  final List<WatchPartyMessage> messages;
  final int updatedAtMs;
  final int expiresAtMs;

  const WatchPartyState({
    required this.code,
    this.kind = kindCinema,
    required this.name,
    required this.hostUid,
    required this.hostName,
    this.media,
    this.isPlaying = false,
    this.positionMs = 0,
    this.playbackUpdatedAtMs = 0,
    this.speed = 1.0,
    this.members = const [],
    this.messages = const [],
    this.updatedAtMs = 0,
    this.expiresAtMs = 0,
  });

  /// Posición estimada compensando el tiempo transcurrido desde el último push.
  int estimatedPositionMs([DateTime? now]) {
    if (!isPlaying || playbackUpdatedAtMs <= 0) {
      return positionMs.clamp(0, 86400000);
    }
    final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final elapsed = (nowMs - playbackUpdatedAtMs).clamp(0, 60000);
    return (positionMs + (elapsed * speed).round()).clamp(0, 86400000);
  }

  /// Participantes activos (vistos en los últimos 45 s, siempre incluye al host).
  List<WatchPartyMember> activeMembers([DateTime? now]) {
    final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    return members
        .where((m) => m.isHost || (nowMs - m.lastSeenMs) <= 45000)
        .toList(growable: false);
  }

  WatchPartyState copyWith({
    String? name,
    WatchPartyMedia? media,
    bool? isPlaying,
    int? positionMs,
    int? playbackUpdatedAtMs,
    double? speed,
    List<WatchPartyMember>? members,
    List<WatchPartyMessage>? messages,
    int? updatedAtMs,
    int? expiresAtMs,
  }) =>
      WatchPartyState(
        code: code,
        kind: kind,
        name: name ?? this.name,
        hostUid: hostUid,
        hostName: hostName,
        media: media ?? this.media,
        isPlaying: isPlaying ?? this.isPlaying,
        positionMs: positionMs ?? this.positionMs,
        playbackUpdatedAtMs: playbackUpdatedAtMs ?? this.playbackUpdatedAtMs,
        speed: speed ?? this.speed,
        members: members ?? this.members,
        messages: messages ?? this.messages,
        updatedAtMs: updatedAtMs ?? this.updatedAtMs,
        expiresAtMs: expiresAtMs ?? this.expiresAtMs,
      );

  Map<String, dynamic> toJson() => {
        'code': code,
        'kind': kind,
        'name': name,
        'hostUid': hostUid,
        'hostName': hostName,
        if (media != null) 'media': media!.toJson(),
        'isPlaying': isPlaying,
        'positionMs': positionMs,
        'playbackUpdatedAtMs': playbackUpdatedAtMs,
        'speed': speed,
        'members': members.map((m) => m.toJson()).toList(),
        'messages': messages.map((m) => m.toJson()).toList(),
        'updatedAtMs': updatedAtMs,
        'expiresAtMs': expiresAtMs,
      };

  static WatchPartyState? fromJson(Map<String, dynamic>? raw) {
    if (raw == null) return null;
    final code = (raw['code'] ?? '').toString().trim().toUpperCase();
    final hostUid = (raw['hostUid'] ?? '').toString().trim();
    if (code.isEmpty || hostUid.isEmpty) return null;

    final rawMembers = raw['members'];
    final members = <WatchPartyMember>[];
    if (rawMembers is List) {
      for (final item in rawMembers) {
        final parsed = WatchPartyMember.fromJson(item);
        if (parsed != null) members.add(parsed);
      }
    }

    final rawMessages = raw['messages'];
    final messages = <WatchPartyMessage>[];
    if (rawMessages is List) {
      for (final item in rawMessages) {
        final parsed = WatchPartyMessage.fromJson(item);
        if (parsed != null) messages.add(parsed);
      }
    }

    return WatchPartyState(
      code: code,
      kind: (raw['kind'] ?? '').toString().trim(),
      name: (raw['name'] ?? 'Sala de Cine').toString(),
      hostUid: hostUid,
      hostName: (raw['hostName'] ?? 'Anfitrión').toString(),
      media: WatchPartyMedia.fromJson(raw['media']),
      isPlaying: raw['isPlaying'] == true,
      positionMs: (raw['positionMs'] as num?)?.toInt() ?? 0,
      playbackUpdatedAtMs: (raw['playbackUpdatedAtMs'] as num?)?.toInt() ?? 0,
      speed: ((raw['speed'] as num?)?.toDouble() ?? 1.0).clamp(0.5, 2.0),
      members: members,
      messages: messages,
      updatedAtMs: (raw['updatedAtMs'] as num?)?.toInt() ?? 0,
      expiresAtMs: (raw['expiresAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Decisión de sincronización que debe aplicar un invitado en su reproductor.
@immutable
class WatchPartySyncAction {
  final bool shouldTogglePlay;
  final bool targetIsPlaying;
  final bool shouldSeek;
  final int targetPositionMs;
  final bool shouldChangeSpeed;
  final double targetSpeed;

  const WatchPartySyncAction({
    this.shouldTogglePlay = false,
    this.targetIsPlaying = false,
    this.shouldSeek = false,
    this.targetPositionMs = 0,
    this.shouldChangeSpeed = false,
    this.targetSpeed = 1.0,
  });

  bool get hasChanges => shouldTogglePlay || shouldSeek || shouldChangeSpeed;
}

/// Servicio de Salas de Cine (Watch Party) de Inutix TV.
///
/// Reutiliza la colección `listening_rooms/{code}` ya desplegada y protegida
/// en `firestore.rules` (proyecto compartido `inutil-music-app`) con prefijo
/// `TV` + `kind: "cinema_room"` para mantenerse 100% aislada de Inutix Music
/// sin tocar servidores, `relay.py` ni reglas de Firestore.
class WatchPartyService extends ChangeNotifier {
  WatchPartyService._();
  static final WatchPartyService instance = WatchPartyService._();

  static const String _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  static const int _maxMessages = 25;
  static const Duration _pollInterval = Duration(milliseconds: 2500);
  static const int _heartbeatEveryMs = 12000;
  static const int _roomTtlMs = 12 * 3600 * 1000;

  static const List<String> quickReactions = [
    '🍿',
    '😂',
    '🔥',
    '😱',
    '❤️',
    '👏'
  ];

  final Random _random = Random.secure();

  WatchPartyDocGetter? _docGetter;
  WatchPartyDocSetter? _docSetter;
  WatchPartyDocDeleter? _docDeleter;
  DateTime Function() _clock = DateTime.now;
  String? Function()? _uidProvider;
  String Function()? _nameProvider;

  WatchPartyState? _room;
  bool _busy = false;
  String? _lastError;
  String? _roomClosedNotice;
  Timer? _pollTimer;
  int _lastHeartbeatMs = 0;
  int _lastPublishMs = 0;
  final Set<String> _seenMessageIds = <String>{};

  /// Notificador liviano de última reacción/mensaje para animar emojis
  /// flotantes sobre `PlayerScreen` sin provocar `setState` del reproductor.
  final ValueNotifier<WatchPartyMessage?> latestReactionNotifier =
      ValueNotifier<WatchPartyMessage?>(null);

  WatchPartyState? get room => _room;
  bool get isInRoom => _room != null;
  bool get isBusy => _busy;
  String? get lastError => _lastError;
  String? get roomClosedNotice => _roomClosedNotice;

  String? get myUid {
    if (_uidProvider != null) return _uidProvider!();
    return InutilAuthService.instance.currentUser?.uid;
  }

  String get myDisplayName {
    if (_nameProvider != null) return _nameProvider!();
    final u = InutilAuthService.instance.currentUser;
    if (u == null) return 'Invitado';
    if (u.displayName.trim().isNotEmpty) return u.displayName.trim();
    if (u.email.contains('@')) return u.email.split('@').first;
    return 'Usuario Inutix';
  }

  bool get isHost => _room != null && myUid != null && _room!.hostUid == myUid;

  int get memberCount => _room?.activeMembers(_clock()).length ?? 0;

  String _docPath(String code) => 'listening_rooms/$code';

  Future<Map<String, dynamic>?> _getDoc(String path) {
    if (_docGetter != null) return _docGetter!(path);
    return InutilFirestoreService.instance.getDocument(path);
  }

  Future<bool> _setDoc(
    String path,
    Map<String, dynamic> data, {
    bool merge = true,
  }) {
    if (_docSetter != null) return _docSetter!(path, data, merge: merge);
    return InutilFirestoreService.instance
        .setDocument(path, data, merge: merge);
  }

  Future<bool> _deleteDoc(String path) {
    if (_docDeleter != null) return _docDeleter!(path);
    return InutilFirestoreService.instance.deleteDocument(path);
  }

  /// Extrae un código de sala limpio de texto libre, enlace o invitación completa.
  static String? parseRoomCode(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    final linkMatch = RegExp(
      r'(?:c[oó]digo(?:\s+de\s+sala)?|sala|room|code)[/=?:\s#-]+([A-Za-z0-9]{4,10})\b',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (linkMatch != null) {
      final candidate = _cleanCode(linkMatch.group(1)!);
      if (candidate != null) return candidate;
    }

    // Si pegaron un mensaje completo de WhatsApp/Telegram, buscar código TVxxxx
    final tvToken = RegExp(r'\b(TV[A-Za-z0-9]{4})\b', caseSensitive: false)
        .firstMatch(trimmed);
    if (tvToken != null) {
      return _cleanCode(tvToken.group(1)!);
    }

    return _cleanCode(trimmed);
  }

  static String? _cleanCode(String raw) {
    final cleaned = raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (cleaned.length < 4 || cleaned.length > 10) return null;
    return cleaned;
  }

  String _generateCode() {
    final suffix = List<String>.generate(
      4,
      (_) => _alphabet[_random.nextInt(_alphabet.length)],
    ).join();
    return 'TV$suffix';
  }

  /// Calcula de forma pura qué debe ajustar el reproductor de un invitado.
  static WatchPartySyncAction computeGuestSyncAction({
    required WatchPartyState room,
    required bool localIsPlaying,
    required int localPositionMs,
    double localSpeed = 1.0,
    DateTime? now,
    int driftToleranceMs = 2500,
  }) {
    final targetPos = room.estimatedPositionMs(now);
    final drift = (targetPos - localPositionMs).abs();
    final shouldPlayToggle = room.isPlaying != localIsPlaying;
    final shouldSeek = drift >= driftToleranceMs;
    final shouldSpeed = (room.speed - localSpeed).abs() >= 0.05;
    return WatchPartySyncAction(
      shouldTogglePlay: shouldPlayToggle,
      targetIsPlaying: room.isPlaying,
      shouldSeek: shouldSeek,
      targetPositionMs: targetPos,
      shouldChangeSpeed: shouldSpeed,
      targetSpeed: room.speed,
    );
  }

  /// Genera un mensaje listo para compartir por WhatsApp / Telegram.
  String buildInviteMessage() {
    final r = _room;
    if (r == null) return '';
    final movie = r.media?.title ?? 'una película';
    return '🍿 Únete a mi Sala de Cine en Inutix TV\n'
        'Película: $movie\n'
        'Código de sala: ${r.code}';
  }

  /// Crea una nueva Sala de Cine con el título actual y arranca la sincronización.
  Future<bool> createRoom({
    String? name,
    WatchPartyMedia? media,
    int positionMs = 0,
    bool isPlaying = false,
    double speed = 1.0,
  }) async {
    final uid = myUid;
    if (uid == null || uid.isEmpty) {
      _lastError = 'Inicia sesión en tu cuenta Inutix para crear una sala.';
      notifyListeners();
      return false;
    }
    if (_docSetter == null) {
      final verdict = LicenseGuard.check(ProtectedFeature.watchParty);
      if (!verdict.allowed) {
        _lastError = verdict.reason;
        notifyListeners();
        return false;
      }
    }

    _busy = true;
    _lastError = null;
    _roomClosedNotice = null;
    notifyListeners();

    try {
      if (_docSetter == null) {
        await InutilAuthService.instance.ensureFreshIdToken();
      }
      final code = _generateCode();
      final nowMs = _clock().millisecondsSinceEpoch;
      final roomName = (name ?? '').trim().isNotEmpty
          ? name!.trim()
          : 'Sala de $myDisplayName';
      final state = WatchPartyState(
        code: code,
        kind: WatchPartyState.kindCinema,
        name: roomName,
        hostUid: uid,
        hostName: myDisplayName,
        media: media,
        isPlaying: isPlaying,
        positionMs: positionMs,
        playbackUpdatedAtMs: nowMs,
        speed: speed,
        members: [
          WatchPartyMember(
            uid: uid,
            displayName: myDisplayName,
            lastSeenMs: nowMs,
            isHost: true,
          ),
        ],
        messages: const [],
        updatedAtMs: nowMs,
        expiresAtMs: nowMs + _roomTtlMs,
      );

      final ok = await _setDoc(_docPath(code), state.toJson(), merge: false);
      if (!ok) {
        _lastError = 'No se pudo crear la sala en este momento.';
        return false;
      }

      _room = state;
      _seenMessageIds.clear();
      _lastHeartbeatMs = nowMs;
      _lastPublishMs = nowMs;
      _startPolling();
      return true;
    } catch (e) {
      _lastError = 'Error al crear sala: $e';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Se une a una Sala de Cine existente usando su código de 6 caracteres.
  Future<bool> joinRoom(String rawCode) async {
    final uid = myUid;
    if (uid == null || uid.isEmpty) {
      _lastError = 'Inicia sesión en tu cuenta Inutix para unirte a una sala.';
      notifyListeners();
      return false;
    }

    final code = parseRoomCode(rawCode);
    if (code == null) {
      _lastError = 'Escribe un código de sala válido (ej. TV8K4M).';
      notifyListeners();
      return false;
    }

    _busy = true;
    _lastError = null;
    _roomClosedNotice = null;
    notifyListeners();

    try {
      if (_docGetter == null) {
        final verdict = LicenseGuard.check(ProtectedFeature.watchParty);
        if (!verdict.allowed) {
          _lastError = verdict.reason;
          _busy = false;
          notifyListeners();
          return false;
        }
        await InutilAuthService.instance.ensureFreshIdToken();
      }
      final raw = await _getDoc(_docPath(code));
      if (raw == null) {
        _lastError = 'No encontramos la sala $code. Verifica el código.';
        return false;
      }

      final parsed = WatchPartyState.fromJson(raw);
      if (parsed == null) {
        _lastError = 'La sala $code no tiene un formato válido.';
        return false;
      }
      if (parsed.kind != WatchPartyState.kindCinema) {
        _lastError = 'Ese código pertenece a una sala de Inutix Music.';
        return false;
      }

      final nowMs = _clock().millisecondsSinceEpoch;
      final updatedMembers = _upsertMember(
        parsed.members,
        WatchPartyMember(
          uid: uid,
          displayName: myDisplayName,
          lastSeenMs: nowMs,
          isHost: parsed.hostUid == uid,
        ),
        nowMs,
      );

      final nextState = parsed.copyWith(
        members: updatedMembers,
        updatedAtMs: nowMs,
      );

      // Conserva `hostUid` y `code` intactos según `firestore.rules`.
      final ok = await _setDoc(_docPath(code), {
        'code': nextState.code,
        'hostUid': nextState.hostUid,
        'members': updatedMembers.map((m) => m.toJson()).toList(),
        'updatedAtMs': nowMs,
      });
      if (!ok) {
        _lastError = 'No se pudo entrar a la sala $code.';
        return false;
      }

      _room = nextState;
      _seenMessageIds
        ..clear()
        ..addAll(nextState.messages.map((m) => m.id));
      _lastHeartbeatMs = nowMs;
      _startPolling();
      return true;
    } catch (e) {
      _lastError = 'No se pudo conectar a la sala: $e';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Publica el estado de reproducción del anfitrión (play/pause/seek/episodio).
  Future<void> publishPlayback({
    required bool isPlaying,
    required int positionMs,
    double speed = 1.0,
    WatchPartyMedia? media,
    bool force = false,
  }) async {
    final current = _room;
    if (current == null || !isHost) return;

    final nowMs = _clock().millisecondsSinceEpoch;
    if (!force && (nowMs - _lastPublishMs) < 900) return;
    _lastPublishMs = nowMs;

    final nextMedia = media ?? current.media;
    final updatedMembers = _upsertMember(
      current.members,
      WatchPartyMember(
        uid: current.hostUid,
        displayName: myDisplayName,
        lastSeenMs: nowMs,
        isHost: true,
      ),
      nowMs,
    );

    final next = current.copyWith(
      media: nextMedia,
      isPlaying: isPlaying,
      positionMs: positionMs.clamp(0, 86400000),
      playbackUpdatedAtMs: nowMs,
      speed: speed.clamp(0.5, 2.0),
      members: updatedMembers,
      updatedAtMs: nowMs,
    );
    _room = next;
    _lastHeartbeatMs = nowMs;
    notifyListeners();

    try {
      await _setDoc(_docPath(current.code), {
        'code': current.code,
        'hostUid': current.hostUid,
        if (nextMedia != null) 'media': nextMedia.toJson(),
        'isPlaying': next.isPlaying,
        'positionMs': next.positionMs,
        'playbackUpdatedAtMs': next.playbackUpdatedAtMs,
        'speed': next.speed,
        'members': updatedMembers.map((m) => m.toJson()).toList(),
        'updatedAtMs': nowMs,
      });
    } catch (_) {}
  }

  /// Envía una reacción rápida (`🍿`, `😂`, `🔥`...) visible sobre el video.
  Future<bool> sendReaction(String emoji) => _appendMessage(emoji: emoji);

  /// Envía un mensaje corto al chat de la sala.
  Future<bool> sendChatMessage(String text) => _appendMessage(text: text);

  Future<bool> _appendMessage({String text = '', String emoji = ''}) async {
    final current = _room;
    final uid = myUid;
    if (current == null || uid == null || uid.isEmpty) return false;

    final cleanText = text.trim();
    final cleanEmoji = emoji.trim();
    if (cleanText.isEmpty && cleanEmoji.isEmpty) return false;

    final nowMs = _clock().millisecondsSinceEpoch;
    final msg = WatchPartyMessage(
      id: '${nowMs}_${_random.nextInt(9999)}',
      uid: uid,
      senderName: myDisplayName,
      text: cleanText.length > 140 ? cleanText.substring(0, 140) : cleanText,
      emoji: cleanEmoji,
      createdAtMs: nowMs,
    );

    final list = [...current.messages, msg];
    final trimmed = list.length > _maxMessages
        ? list.sublist(list.length - _maxMessages)
        : list;

    _seenMessageIds.add(msg.id);
    _room = current.copyWith(messages: trimmed, updatedAtMs: nowMs);
    latestReactionNotifier.value = msg;
    notifyListeners();

    try {
      return await _setDoc(_docPath(current.code), {
        'code': current.code,
        'hostUid': current.hostUid,
        'messages': trimmed.map((m) => m.toJson()).toList(),
        'updatedAtMs': nowMs,
      });
    } catch (_) {
      return false;
    }
  }

  /// Consulta el estado remoto inmediato (usado por polling y botón "Resincronizar").
  Future<void> refreshNow() async {
    final current = _room;
    if (current == null) return;

    try {
      final raw = await _getDoc(_docPath(current.code));
      if (_room == null || _room!.code != current.code) return;

      if (raw == null) {
        _stopPolling();
        _room = null;
        _roomClosedNotice = 'El anfitrión cerró la Sala de Cine.';
        notifyListeners();
        return;
      }

      final remote = WatchPartyState.fromJson(raw);
      if (remote == null || remote.kind != WatchPartyState.kindCinema) return;

      // Detectar nuevas reacciones / mensajes llegados de otros participantes
      WatchPartyMessage? newestIncoming;
      for (final msg in remote.messages) {
        if (_seenMessageIds.add(msg.id)) {
          newestIncoming = msg;
        }
      }

      _room = remote;
      if (newestIncoming != null) {
        latestReactionNotifier.value = newestIncoming;
      }
      notifyListeners();

      // Heartbeat periódico de presencia
      final nowMs = _clock().millisecondsSinceEpoch;
      final uid = myUid;
      if (uid != null &&
          uid.isNotEmpty &&
          (nowMs - _lastHeartbeatMs) >= _heartbeatEveryMs) {
        _lastHeartbeatMs = nowMs;
        final updatedMembers = _upsertMember(
          remote.members,
          WatchPartyMember(
            uid: uid,
            displayName: myDisplayName,
            lastSeenMs: nowMs,
            isHost: remote.hostUid == uid,
          ),
          nowMs,
        );
        unawaited(_setDoc(_docPath(remote.code), {
          'code': remote.code,
          'hostUid': remote.hostUid,
          'members': updatedMembers.map((m) => m.toJson()).toList(),
          'updatedAtMs': nowMs,
        }));
      }
    } catch (_) {}
  }

  /// Sale de la sala (si eres anfitrión, borra el documento; si invitado, te quita).
  Future<void> leaveRoom() async {
    final current = _room;
    final uid = myUid;
    final wasHost = isHost;

    _stopPolling();
    _room = null;
    _roomClosedNotice = null;
    _lastError = null;
    _seenMessageIds.clear();
    notifyListeners();

    if (current == null) return;
    try {
      if (wasHost) {
        await _deleteDoc(_docPath(current.code));
      } else if (uid != null && uid.isNotEmpty) {
        final nowMs = _clock().millisecondsSinceEpoch;
        final remaining = current.members
            .where((m) => m.uid != uid)
            .map((m) => m.toJson())
            .toList();
        await _setDoc(_docPath(current.code), {
          'code': current.code,
          'hostUid': current.hostUid,
          'members': remaining,
          'updatedAtMs': nowMs,
        });
      }
    } catch (_) {}
  }

  void clearNotice() {
    _roomClosedNotice = null;
    _lastError = null;
    notifyListeners();
  }

  void _startPolling() {
    _stopPolling();
    _pollTimer = Timer.periodic(_pollInterval, (_) {
      unawaited(refreshNow());
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  List<WatchPartyMember> _upsertMember(
    List<WatchPartyMember> existing,
    WatchPartyMember self,
    int nowMs,
  ) {
    final filtered = existing
        .where((m) =>
            m.uid != self.uid && (m.isHost || (nowMs - m.lastSeenMs) <= 60000))
        .toList();
    filtered.add(self);
    return filtered;
  }

  @visibleForTesting
  void configureForTest({
    WatchPartyDocGetter? docGetter,
    WatchPartyDocSetter? docSetter,
    WatchPartyDocDeleter? docDeleter,
    DateTime Function()? clock,
    String? Function()? uidProvider,
    String Function()? nameProvider,
  }) {
    _stopPolling();
    _room = null;
    _busy = false;
    _lastError = null;
    _roomClosedNotice = null;
    _seenMessageIds.clear();
    latestReactionNotifier.value = null;
    _docGetter = docGetter;
    _docSetter = docSetter;
    _docDeleter = docDeleter;
    _clock = clock ?? DateTime.now;
    _uidProvider = uidProvider;
    _nameProvider = nameProvider;
    notifyListeners();
  }
}
