import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'shared_http_pool.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/models.dart';
import 'error_telemetry_service.dart';
import 'remote_providers_config.dart';
import 'stream_validator.dart';

/// Sincronizador autónomo multi-fuente para TV en Vivo.
///
/// Anti-Mod: no incluye URLs de listas IPTV ni TDT hardcodeadas en el APK.
/// Consume exclusivamente `liveTv.backupFeeds` entregados por el servidor en
/// `GET /v1/tv/resolver-config` con licencia activa, y purga su caché local
/// automáticamente ante `401`/`403` o cierre de sesión.
class LiveTvSyncService {
  LiveTvSyncService._() {
    RemoteProvidersConfig.instance.registerAuthRevokedPurger(
      'live_tv_sync',
      clearCache,
    );
  }
  static final LiveTvSyncService instance = LiveTvSyncService._();

  static const _kCacheKey = 'inutiltv_live_sync_cache_v3';
  static const _kTimestampKey = 'inutiltv_live_sync_ts_v3';
  static const _cacheTtl = Duration(hours: 12);

  /// Purga la caché en disco de feeds de respaldo Live TV (`401`/`403` / logout).
  Future<void> clearCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kCacheKey);
      await prefs.remove(_kTimestampKey);
    } catch (_) {}
  }

  /// Fusiona fuentes frescas (de caché o red) sobre la lista base [baseChannels].
  /// Devuelve la lista enriquecida sin duplicados de nombre ni URL.
  Future<List<Channel>> syncAndMerge(
    List<Channel> baseChannels, {
    bool forceRefresh = false,
  }) async {
    if (baseChannels.isEmpty &&
        RemoteProvidersConfig.instance.liveBackupFeeds.isEmpty) {
      return const [];
    }
    await DeadStreamRegistry.instance.load();
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastTs = prefs.getInt(_kTimestampKey) ?? 0;
      final age = DateTime.now().millisecondsSinceEpoch - lastTs;

      List<Channel> extra = [];
      if (!forceRefresh && age < _cacheTtl.inMilliseconds) {
        final raw = prefs.getString(_kCacheKey);
        if (raw != null && raw.isNotEmpty) {
          final decoded = jsonDecode(raw) as List;
          extra = decoded
              .map((e) => Channel.fromJson((e as Map).cast<String, dynamic>()))
              .toList();
        }
      }

      if (extra.isEmpty || forceRefresh) {
        extra = await _fetchRemoteBackups();
        if (extra.isNotEmpty) {
          // Guardamos hasta 350 canales/respaldos frescos para no inflar SharedPreferences
          final toSave = extra.take(350).map((c) => c.toJson()).toList();
          await prefs.setString(_kCacheKey, jsonEncode(toSave));
          await prefs.setInt(
            _kTimestampKey,
            DateTime.now().millisecondsSinceEpoch,
          );
        }
      }

      return mergeChannels(baseChannels, extra);
    } catch (e) {
      debugPrint('[LiveTvSyncService] Sync error: $e');
      return mergeChannels(baseChannels, const []);
    }
  }

  /// Valida las fuentes actuales de [channel] y, si todas están caídas, busca
  /// una señal viva de reemplazo en los respaldos remotos (TDTChannels / iptv-org / Free-TV).
  /// Devuelve un [Channel] actualizado si cambió o reparó señales, o `null` si no hubo mejora.
  Future<Channel?> repairChannel(
    Channel channel, {
    Future<StreamProbeResult> Function(String url, Map<String, String> headers)?
        probe,
    Future<List<Channel>> Function()? remoteBackupLoader,
    DeadStreamRegistry? deadRegistry,
  }) async {
    final reg = deadRegistry ?? DeadStreamRegistry.instance;
    await reg.load();
    final doProbe = probe ??
        (String url, Map<String, String> headers) => StreamValidator.probeUrl(
              url,
              headers: headers,
              timeout: const Duration(seconds: 6),
            );

    final alive = <StreamSource>[];
    final dead = <StreamSource>[];
    for (final s in channel.sources) {
      if (!s.url.startsWith('http')) continue;
      final res = await doProbe(s.url, s.headers);
      if (res.isValid) {
        reg.recordAlive(s.url);
        alive.add(s);
      } else {
        reg.recordDead(s.url);
        dead.add(s);
      }
    }

    if (alive.isNotEmpty) {
      final changed = dead.isNotEmpty ||
          alive.length != channel.sources.length ||
          (channel.sources.isNotEmpty &&
              alive.first.url != channel.sources.first.url);
      return changed
          ? Channel(
              id: channel.id,
              name: channel.name,
              logo: channel.logo,
              group: channel.group,
              country: channel.country,
              nsfw: channel.nsfw,
              sources: alive,
            )
          : null;
    }

    // Todas las fuentes actuales fallaron: buscar en respaldos remotos por nombre.
    final key = _channelKey(channel.name);
    if (key.isEmpty) return null;
    final backups = await (remoteBackupLoader ?? _getCachedOrFetchBackups)();
    final existingUrls = channel.sources.map((s) => s.url).toSet();
    final candidates = <StreamSource>[];
    for (final b in backups) {
      if (_channelKey(b.name) != key) continue;
      for (final s in b.sources) {
        if (s.url.startsWith('http') &&
            !existingUrls.contains(s.url) &&
            !reg.isDead(s.url)) {
          candidates.add(s);
          if (candidates.length >= 5) break;
        }
      }
      if (candidates.length >= 5) break;
    }

    final repaired = <StreamSource>[];
    for (final c in candidates) {
      final res = await doProbe(c.url, c.headers);
      if (res.isValid) {
        reg.recordAlive(c.url);
        repaired.add(StreamSource(
          url: c.url,
          quality: 'HD · Señal Reparada',
          headers: c.headers,
          server: c.server,
        ));
        if (repaired.length >= 2) break;
      } else {
        reg.recordDead(c.url);
      }
    }

    if (repaired.isEmpty) return null;
    return Channel(
      id: channel.id,
      name: channel.name,
      logo: channel.logo,
      group: channel.group,
      country: channel.country,
      nsfw: channel.nsfw,
      sources: repaired,
    );
  }

  Future<List<Channel>> _getCachedOrFetchBackups() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kCacheKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List;
        final cached = decoded
            .map((e) => Channel.fromJson((e as Map).cast<String, dynamic>()))
            .toList();
        if (cached.isNotEmpty) return cached;
      }
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'live_tv_sync',
        e,
        context: 'readCachedBackups',
      );
    }
    return _fetchRemoteBackups();
  }

  /// Fusiona [remoteChannels] sobre [baseChannels]:
  /// - Si el canal ya existe (mismo nombre normalizado), agrega sus URLs nuevas
  ///   como fuentes de respaldo (`sources[]`, hasta 4 vivas/no-marcadas) sin duplicar.
  /// - Relega/descarta URLs marcadas caídas en [DeadStreamRegistry] cuando existen fuentes sanas.
  /// - Conserva el orden curado de los canales verificados en `baseChannels`.
  static List<Channel> mergeChannels(
    List<Channel> baseChannels,
    List<Channel> remoteChannels, {
    DeadStreamRegistry? deadRegistry,
  }) {
    final reg = deadRegistry ?? DeadStreamRegistry.instance;
    final byKey = <String, _MutableChannel>{};
    final order = <String>[];

    for (final ch in baseChannels) {
      final k = _channelKey(ch.name);
      if (k.isEmpty) continue;
      if (!byKey.containsKey(k)) {
        byKey[k] = _MutableChannel.from(ch, reg);
        order.add(k);
      } else {
        byKey[k]!.mergeFrom(ch, reg);
      }
    }

    // Agregamos URLs de respaldo a canales existentes (y nuevos de México/España/Deportes)
    for (final r in remoteChannels) {
      final k = _channelKey(r.name);
      if (k.isEmpty) continue;
      final existing = byKey[k];
      if (existing != null) {
        existing.mergeFrom(r, reg);
      }
    }

    final merged = [for (final k in order) byKey[k]!.toChannel(reg)];
    return reg.rankHealthyChannelsFirst(merged);
  }

  Future<List<Channel>> _fetchRemoteBackups() async {
    final feeds = RemoteProvidersConfig.instance.liveBackupFeeds;
    if (feeds.isEmpty) return const [];
    final results = await Future.wait<List<Channel>>([
      for (final f in feeds)
        if (f.kind == 'tdt_json' || f.url.toLowerCase().endsWith('.json'))
          _fetchTdtChannels(f.url)
        else
          _fetchM3uFeed(
            f.url,
            f.group.isNotEmpty ? f.group : 'Internacional',
            f.country,
          ),
    ]);
    return [for (final list in results) ...list];
  }

  Future<List<Channel>> _fetchTdtChannels(String url) async {
    if (url.isEmpty) return const [];
    try {
      final res = await SharedHttpPool.scrapers.client.get(
        Uri.parse(url),
        headers: const {'User-Agent': StreamValidator.defaultUserAgent},
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return [];
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      final countries = (j['countries'] as List?) ?? const [];
      final out = <Channel>[];

      for (final cObj in countries) {
        if (cObj is! Map) continue;
        final cName = (cObj['name'] ?? '').toString();
        final cc = cName.contains('Spain') || cName.contains('España')
            ? 'ES'
            : (cName.contains('Mexico') || cName.contains('México')
                ? 'MX'
                : '');
        for (final amb in (cObj['ambits'] as List?) ?? const []) {
          if (amb is! Map) continue;
          for (final ch in (amb['channels'] as List?) ?? const []) {
            if (ch is! Map) continue;
            final name = _cleanName((ch['name'] ?? '').toString());
            final logo = (ch['logo'] ?? '').toString();
            final sources = <StreamSource>[];
            for (final opt in (ch['options'] as List?) ?? const []) {
              if (opt is! Map) continue;
              final u = (opt['url'] ?? '').toString().trim();
              final fmt = (opt['format'] ?? '').toString().toLowerCase();
              if (u.startsWith('http') &&
                  (fmt.contains('m3u8') || u.contains('.m3u8'))) {
                sources.add(StreamSource(
                  url: u,
                  quality: 'Señal Alterna',
                  server: 'tdtchannels',
                ));
              }
            }
            if (name.isNotEmpty && sources.isNotEmpty) {
              out.add(Channel(
                id: 'tdt_${_channelKey(name)}',
                name: name,
                logo: logo,
                group: cc == 'ES'
                    ? 'España'
                    : (cc == 'MX' ? 'México' : 'Internacional'),
                country: cc,
                sources: sources,
              ));
            }
          }
        }
      }
      return out;
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'live_tv_sync',
        e,
        context: 'fetchTdtChannels',
      );
      return [];
    }
  }

  Future<List<Channel>> _fetchM3uFeed(
    String url,
    String defaultGroup,
    String country,
  ) async {
    try {
      final res = await SharedHttpPool.scrapers.client.get(
        Uri.parse(url),
        headers: const {'User-Agent': StreamValidator.defaultUserAgent},
      ).timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return [];

      final out = <Channel>[];
      final lines = res.body.split('\n');
      String? pendingName;
      String pendingLogo = '';

      for (final raw in lines) {
        final line = raw.trim();
        if (line.startsWith('#EXTINF:')) {
          if (line.contains('[Geo-blocked]') || line.contains('[Not 24/7]')) {
            pendingName = null;
            continue;
          }
          final logoM = RegExp(r'tvg-logo="([^"]*)"').firstMatch(line);
          pendingLogo = logoM?.group(1) ?? '';
          final comma = line.lastIndexOf(',');
          pendingName =
              comma >= 0 ? _cleanName(line.substring(comma + 1)) : null;
        } else if (line.startsWith('http') &&
            pendingName != null &&
            pendingName.isNotEmpty) {
          out.add(Channel(
            id: 'sync_${_channelKey(pendingName)}',
            name: pendingName,
            logo: pendingLogo,
            group: defaultGroup,
            country: country,
            sources: [
              StreamSource(
                url: line,
                quality: 'Señal Alterna',
                server: 'iptv-sync',
              ),
            ],
          ));
          pendingName = null;
        }
      }
      return out;
    } catch (e) {
      ErrorTelemetryService.instance.recordNonFatal(
        'live_tv_sync',
        e,
        context: 'fetchTdtChannels',
      );
      return [];
    }
  }

  static String _cleanName(String s) {
    return s
        .replaceAll(
            RegExp(r'\s*\[(?:Geo-blocked|Not 24/7|Offline)\]\s*',
                caseSensitive: false),
            ' ')
        .replaceAll(
            RegExp(r'\s*\((?:1080p|720p|576p|480p|360p)\)\s*',
                caseSensitive: false),
            ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _channelKey(String name) {
    return StreamValidator.stripAccents(name)
        .toLowerCase()
        .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\b\d+\.\d+\b'), ' ')
        .replaceAll(
          RegExp(
              r'\b(hd|fhd|uhd|4k|sd|1080p|720p|480p|360p|live|tv|mexico|espana|spain)\b'),
          ' ',
        )
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .trim();
  }
}

class _MutableChannel {
  final String id;
  final String name;
  String logo;
  final String group;
  final String country;
  final List<StreamSource> sources;
  final Set<String> seenUrls;

  _MutableChannel({
    required this.id,
    required this.name,
    required this.logo,
    required this.group,
    required this.country,
    required this.sources,
    required this.seenUrls,
  });

  factory _MutableChannel.from(Channel ch, DeadStreamRegistry reg) {
    final ordered = reg.orderHealthyFirst(ch.sources);
    return _MutableChannel(
      id: ch.id,
      name: ch.name,
      logo: ch.logo,
      group: ch.group,
      country: ch.country,
      sources: List.of(ordered),
      seenUrls: ordered.map((s) => s.url).toSet(),
    );
  }

  void mergeFrom(Channel other, DeadStreamRegistry reg) {
    if (logo.isEmpty && other.logo.isNotEmpty) {
      logo = other.logo;
    }
    final incoming = reg.orderHealthyFirst(other.sources);
    for (final s in incoming) {
      final healthyCount = sources.where((x) => !reg.isDead(x.url)).length;
      if (healthyCount >= 4) break;
      if (s.url.startsWith('http') &&
          !reg.isDead(s.url) &&
          seenUrls.add(s.url)) {
        sources.add(StreamSource(
          url: s.url,
          quality: 'HD · Señal ${sources.length + 1}',
          headers: s.headers,
          server: s.server,
        ));
      }
    }
  }

  Channel toChannel(DeadStreamRegistry reg) => Channel(
        id: id,
        name: name,
        logo: logo,
        group: group,
        country: country,
        sources: reg.orderHealthyFirst(
          sources,
          dropDeadIfHealthyExists: true,
        ),
      );
}
