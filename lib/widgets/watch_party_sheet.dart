import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../screens/player_screen.dart';
import '../services/tv_mode_service.dart';
import '../services/watch_party_service.dart';
import '../theme/app_colors.dart';
import 'tv_focusable.dart';

/// Utilidad para abrir `PlayerScreen` sincronizado con la película/episodio
/// activo de una Sala de Cine.
class WatchPartyLauncher {
  WatchPartyLauncher._();

  static Future<void> openPlayerForRoom(
    BuildContext context,
    WatchPartyState room,
  ) async {
    final media = room.media;
    if (media == null || !media.isValid) return;

    final item = media.toVodItem();
    final episodes = media.isSeries ? [media.toVodEpisode()] : null;
    final playables = media.directUrl.startsWith('http')
        ? [Playable('Sala', media.directUrl)]
        : const <Playable>[];
    final startPos = Duration(milliseconds: room.estimatedPositionMs());

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(
          title: item.title,
          subtitle: media.subtitle,
          posterUrl: item.backdrop.isNotEmpty ? item.backdrop : item.poster,
          playables: playables,
          isVod: true,
          isAnime: item.isAnime,
          animeId: item.isAnime ? item.id : null,
          vodItem: item,
          episodeList: episodes,
          initialEpisodeIndex: 0,
          initialPosition: startPos > Duration.zero ? startPos : null,
        ),
      ),
    );
  }
}

/// Hoja / diálogo interactivo de **Salas de Cine (Watch Party)** compatible con
/// celular táctil y Smart TV (D-pad completo con `TvFocusable`).
class WatchPartySheet extends StatefulWidget {
  final VodItem? initialItem;
  final VodEpisode? initialEpisode;
  final String directUrl;
  final int initialPositionMs;
  final bool initialIsPlaying;
  final bool openedFromPlayer;
  final VoidCallback? onManualResync;

  const WatchPartySheet({
    super.key,
    this.initialItem,
    this.initialEpisode,
    this.directUrl = '',
    this.initialPositionMs = 0,
    this.initialIsPlaying = false,
    this.openedFromPlayer = false,
    this.onManualResync,
  });

  static Future<void> show(
    BuildContext context, {
    VodItem? initialItem,
    VodEpisode? initialEpisode,
    String directUrl = '',
    int initialPositionMs = 0,
    bool initialIsPlaying = false,
    bool openedFromPlayer = false,
    VoidCallback? onManualResync,
  }) {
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
            constraints: const BoxConstraints(maxWidth: 580, maxHeight: 560),
            child: WatchPartySheet(
              initialItem: initialItem,
              initialEpisode: initialEpisode,
              directUrl: directUrl,
              initialPositionMs: initialPositionMs,
              initialIsPlaying: initialIsPlaying,
              openedFromPlayer: openedFromPlayer,
              onManualResync: onManualResync,
            ),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: WatchPartySheet(
          initialItem: initialItem,
          initialEpisode: initialEpisode,
          directUrl: directUrl,
          initialPositionMs: initialPositionMs,
          initialIsPlaying: initialIsPlaying,
          openedFromPlayer: openedFromPlayer,
          onManualResync: onManualResync,
        ),
      ),
    );
  }

  @override
  State<WatchPartySheet> createState() => _WatchPartySheetState();
}

class _WatchPartySheetState extends State<WatchPartySheet> {
  final _party = WatchPartyService.instance;
  final _codeCtl = TextEditingController();
  late final FocusNode _codeFocus = TvFocusable.createTextFieldFocusNode(
    controller: _codeCtl,
    onDoneKey: _joinRoom,
  );
  final _chatCtl = TextEditingController();

  @override
  void dispose() {
    _codeCtl.dispose();
    _codeFocus.dispose();
    _chatCtl.dispose();
    super.dispose();
  }

  Future<void> _createRoom() async {
    final media = widget.initialItem != null
        ? WatchPartyMedia.fromVodItem(
            widget.initialItem!,
            episode: widget.initialEpisode,
            directUrl: widget.directUrl,
          )
        : null;
    final ok = await _party.createRoom(
      media: media,
      positionMs: widget.initialPositionMs,
      isPlaying: widget.initialIsPlaying,
    );
    if (!mounted || !ok) return;

    final room = _party.room;
    if (room != null) {
      await Clipboard.setData(ClipboardData(text: room.code));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Sala ${room.code} creada (código copiado)'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _joinRoom() async {
    final ok = await _party.joinRoom(_codeCtl.text);
    if (!mounted || !ok) return;
    _codeCtl.clear();
    final room = _party.room;
    if (room != null && !widget.openedFromPlayer && room.media != null) {
      final rootNav = Navigator.of(context, rootNavigator: true);
      Navigator.of(context).pop();
      if (rootNav.mounted) {
        await WatchPartyLauncher.openPlayerForRoom(rootNav.context, room);
      }
    }
  }

  Future<void> _sendChat() async {
    final text = _chatCtl.text.trim();
    if (text.isEmpty) return;
    _chatCtl.clear();
    await _party.sendChatMessage(text);
  }

  @override
  Widget build(BuildContext context) {
    final isTv = TvModeService.of(context);
    final accent = AppColors.accentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final sheetBg = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return ListenableBuilder(
      listenable: _party,
      builder: (context, _) {
        final room = _party.room;
        return SafeArea(
          child: Container(
            margin: isTv
                ? EdgeInsets.zero
                : const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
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
                  if (!isTv)
                    Center(
                      child: Container(
                        width: 38,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.white24
                              : Colors.black.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(
                          Icons.groups_rounded,
                          color: accent,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              room == null ? 'Salas de Cine' : room.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: heading,
                                fontSize: 16.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              room == null
                                  ? 'Ve películas y series sincronizadas con amigos'
                                  : (_party.isHost
                                      ? 'Anfitrión · tú controlas la reproducción'
                                      : 'Sincronizado con ${room.hostName}'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: sub,
                                fontSize: 12,
                              ),
                            ),
                          ],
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
                          child: Icon(
                            Icons.close_rounded,
                            color: sub,
                            size: 20,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_party.lastError != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.redAccent.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Text(
                        _party.lastError!,
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFFFFB4B4)
                              : Colors.red.shade800,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (room == null)
                    _buildLobbyBody(context, accent, isTv)
                  else
                    _buildActiveRoomBody(context, room, accent, isTv),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLobbyBody(BuildContext context, Color accent, bool isTv) {
    final item = widget.initialItem;
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final elevated = AppColors.elevatedSurfaceFor(context);
    final inputBg = AppColors.inputSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (item != null) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: elevated,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Crear sala con este título',
                  style: TextStyle(
                    color: sub,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: heading,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (widget.initialEpisode != null)
                  Text(
                    'T${widget.initialEpisode!.seasonNumber} · Ep. ${widget.initialEpisode!.episodeNumber}',
                    style: TextStyle(
                      color: sub,
                      fontSize: 12,
                    ),
                  ),
                const SizedBox(height: 12),
                TvFocusable(
                  autofocus: isTv,
                  descendantsAreFocusable: false,
                  descendantsAreTraversable: false,
                  borderRadius: BorderRadius.circular(14),
                  focusColor: accent,
                  onTap: _party.isBusy ? null : _createRoom,
                  child: SizedBox(
                    height: 44,
                    child: ElevatedButton.icon(
                      onPressed: _party.isBusy ? null : _createRoom,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: AppColors.onAccentFor(context),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: _party.isBusy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.add_circle_outline_rounded,
                              size: 19),
                      label: const Text(
                        'Crear Sala de Cine',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: elevated,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Unirse a una sala existente',
                style: TextStyle(
                  color: heading,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Ingresa el código de 6 caracteres que compartió tu amigo (ej. TV8K4M).',
                style: TextStyle(
                  color: sub,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _codeCtl,
                      focusNode: _codeFocus,
                      textCapitalization: TextCapitalization.characters,
                      maxLength: 10,
                      onSubmitted: (_) => _joinRoom(),
                      style: TextStyle(
                        color: heading,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 2.0,
                      ),
                      decoration: InputDecoration(
                        counterText: '',
                        hintText: 'TV8K4M',
                        hintStyle: TextStyle(
                          color: sub.withValues(alpha: 0.55),
                          letterSpacing: 2.0,
                        ),
                        filled: true,
                        fillColor: inputBg,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: border),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  TvFocusable(
                    descendantsAreFocusable: false,
                    descendantsAreTraversable: false,
                    borderRadius: BorderRadius.circular(12),
                    focusColor: accent,
                    onTap: _party.isBusy ? null : _joinRoom,
                    child: SizedBox(
                      height: 46,
                      child: ElevatedButton(
                        onPressed: _party.isBusy ? null : _joinRoom,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: AppColors.onAccentFor(context),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                        ),
                        child: const Text(
                          'Unirse',
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActiveRoomBody(
    BuildContext context,
    WatchPartyState room,
    Color accent,
    bool isTv,
  ) {
    final activeMembers = room.activeMembers();
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final elevated = AppColors.elevatedSurfaceFor(context);
    final inputBg = AppColors.inputSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Tarjeta de código grande + copiar/invitar
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'CÓDIGO DE SALA',
                      style: TextStyle(
                        color: accent,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.1,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      room.code,
                      style: TextStyle(
                        color: heading,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 3.2,
                      ),
                    ),
                  ],
                ),
              ),
              TvFocusable(
                descendantsAreFocusable: false,
                descendantsAreTraversable: false,
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: room.code));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Código ${room.code} copiado'),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                },
                child: OutlinedButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: room.code));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Código ${room.code} copiado'),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: heading,
                    side: BorderSide(color: border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text('Copiar'),
                ),
              ),
              if (!isTv) ...[
                const SizedBox(width: 6),
                IconButton(
                  tooltip: 'Copiar invitación completa',
                  icon: Icon(Icons.share_rounded, color: heading),
                  onPressed: () {
                    Clipboard.setData(
                      ClipboardData(text: _party.buildInviteMessage()),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content:
                            Text('Invitación copiada para WhatsApp / Telegram'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),

        // Título actual + botón Ir a la película / Resincronizar
        if (room.media != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: elevated,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: border),
            ),
            child: Row(
              children: [
                Icon(
                  room.isPlaying
                      ? Icons.play_circle_filled_rounded
                      : Icons.pause_circle_filled_rounded,
                  color:
                      room.isPlaying ? const Color(0xFF18C75A) : Colors.amber,
                  size: 22,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        room.media!.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: heading,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        room.media!.subtitle.isNotEmpty
                            ? room.media!.subtitle
                            : (room.isPlaying ? 'Reproduciendo' : 'En pausa'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: sub,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!widget.openedFromPlayer)
                  TvFocusable(
                    autofocus: isTv,
                    descendantsAreFocusable: false,
                    descendantsAreTraversable: false,
                    borderRadius: BorderRadius.circular(12),
                    focusColor: accent,
                    onTap: () async {
                      final rootNav =
                          Navigator.of(context, rootNavigator: true);
                      Navigator.of(context).pop();
                      if (rootNav.mounted) {
                        await WatchPartyLauncher.openPlayerForRoom(
                          rootNav.context,
                          room,
                        );
                      }
                    },
                    child: FilledButton(
                      onPressed: () async {
                        final rootNav =
                            Navigator.of(context, rootNavigator: true);
                        Navigator.of(context).pop();
                        if (rootNav.mounted) {
                          await WatchPartyLauncher.openPlayerForRoom(
                            rootNav.context,
                            room,
                          );
                        }
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: accent,
                        foregroundColor: AppColors.onAccentFor(context),
                      ),
                      child: const Text('Ver'),
                    ),
                  )
                else if (!_party.isHost)
                  TvFocusable(
                    descendantsAreFocusable: false,
                    descendantsAreTraversable: false,
                    borderRadius: BorderRadius.circular(12),
                    onTap: () async {
                      await _party.refreshNow();
                      widget.onManualResync?.call();
                    },
                    child: TextButton.icon(
                      onPressed: () async {
                        await _party.refreshNow();
                        widget.onManualResync?.call();
                      },
                      icon: const Icon(Icons.sync_rounded, size: 16),
                      label: const Text('Sync'),
                    ),
                  ),
              ],
            ),
          ),
        ],

        // Participantes conectados
        const SizedBox(height: 12),
        Text(
          'Conectados (${activeMembers.length})',
          style: TextStyle(
            color: sub,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final m in activeMembers)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: elevated,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: m.isHost ? accent : const Color(0xFF18C75A),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      m.isHost ? '${m.displayName} (Host)' : m.displayName,
                      style: TextStyle(
                        color: heading,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),

        // Reacciones rápidas
        const SizedBox(height: 14),
        Text(
          'Reacciones rápidas',
          style: TextStyle(
            color: sub,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final emoji in WatchPartyService.quickReactions)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: TvFocusable(
                    descendantsAreFocusable: false,
                    descendantsAreTraversable: false,
                    borderRadius: BorderRadius.circular(12),
                    focusColor: accent,
                    onTap: () => _party.sendReaction(emoji),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _party.sendReaction(emoji),
                      child: Container(
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: elevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: border),
                        ),
                        child: Text(
                          emoji,
                          style: const TextStyle(fontSize: 20),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),

        // Chat rápido (feed + entrada en móvil)
        if (room.messages.isNotEmpty || !isTv) ...[
          const SizedBox(height: 14),
          if (room.messages.isNotEmpty)
            Container(
              constraints: const BoxConstraints(maxHeight: 110),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: inputBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: border),
              ),
              child: ListView.builder(
                shrinkWrap: true,
                reverse: true,
                itemCount: room.messages.length,
                itemBuilder: (_, idx) {
                  final msg = room.messages[room.messages.length - 1 - idx];
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${msg.senderName}: ',
                            style: TextStyle(
                              color: accent,
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                          TextSpan(
                            text: msg.isReaction ? msg.emoji : msg.text,
                            style: TextStyle(
                              color: heading,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          if (!isTv) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _chatCtl,
                    onSubmitted: (_) => _sendChat(),
                    style: TextStyle(color: heading, fontSize: 13),
                    decoration: InputDecoration(
                      hintText: 'Escribe algo en la sala...',
                      hintStyle: TextStyle(
                        color: sub.withValues(alpha: 0.6),
                        fontSize: 12.5,
                      ),
                      filled: true,
                      fillColor: inputBg,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: border),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _sendChat,
                  style: IconButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: AppColors.onAccentFor(context),
                  ),
                  icon: const Icon(Icons.send_rounded, size: 18),
                ),
              ],
            ),
          ],
        ],

        // Botón salir / cerrar sala
        const SizedBox(height: 16),
        TvFocusable(
          descendantsAreFocusable: false,
          descendantsAreTraversable: false,
          borderRadius: BorderRadius.circular(14),
          focusColor: Colors.redAccent,
          onTap: () async {
            await _party.leaveRoom();
            if (context.mounted) Navigator.of(context).pop();
          },
          child: SizedBox(
            height: 42,
            child: OutlinedButton.icon(
              onPressed: () async {
                await _party.leaveRoom();
                if (context.mounted) Navigator.of(context).pop();
              },
              style: OutlinedButton.styleFrom(
                foregroundColor:
                    isDark ? const Color(0xFFFF8A8A) : Colors.red.shade700,
                side: BorderSide(
                  color: Colors.redAccent.withValues(alpha: 0.45),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              icon: Icon(
                _party.isHost
                    ? Icons.power_settings_new_rounded
                    : Icons.exit_to_app_rounded,
                size: 18,
              ),
              label: Text(
                _party.isHost ? 'Cerrar Sala de Cine' : 'Salir de la sala',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Burbujas flotantes livianas de reacciones y mensajes sobre el reproductor.
/// No usa `BackdropFilter` y escucha solo `latestReactionNotifier` para cero
/// costo sobre el `PlayerScreen` principal.
class WatchPartyFloatingReactions extends StatefulWidget {
  const WatchPartyFloatingReactions({super.key});

  @override
  State<WatchPartyFloatingReactions> createState() =>
      _WatchPartyFloatingReactionsState();
}

class _WatchPartyFloatingReactionsState
    extends State<WatchPartyFloatingReactions> {
  WatchPartyMessage? _visibleMsg;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    WatchPartyService.instance.latestReactionNotifier.addListener(_onIncoming);
  }

  @override
  void dispose() {
    WatchPartyService.instance.latestReactionNotifier
        .removeListener(_onIncoming);
    _hideTimer?.cancel();
    super.dispose();
  }

  void _onIncoming() {
    final msg = WatchPartyService.instance.latestReactionNotifier.value;
    if (msg == null || !mounted) return;
    _hideTimer?.cancel();
    setState(() => _visibleMsg = msg);
    _hideTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _visibleMsg = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final msg = _visibleMsg;
    if (msg == null) return const SizedBox.shrink();

    return IgnorePointer(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        child: Container(
          key: ValueKey(msg.id),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF101218).withValues(alpha: 0.86),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.16),
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (msg.isReaction)
                Text(msg.emoji, style: const TextStyle(fontSize: 22))
              else
                const Icon(
                  Icons.chat_bubble_rounded,
                  color: Colors.white70,
                  size: 15,
                ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  msg.isReaction
                      ? msg.senderName
                      : '${msg.senderName}: ${msg.text}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
