import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'arcade_catalog_service.dart';

class _ParsedBoxartIndex {
  final Map<String, Set<String>> exact;
  final Map<String, Map<String, String>> byNorm;
  final Map<String, Map<String, String>> byLoose;
  final Map<String, String> arcadeRoms;

  const _ParsedBoxartIndex({
    required this.exact,
    required this.byNorm,
    required this.byLoose,
    required this.arcadeRoms,
  });
}

_ParsedBoxartIndex? _parseAndBuildIndex(Uint8List gzBytes) {
  final rawJson = utf8.decode(gzip.decode(gzBytes));
  final decoded = jsonDecode(rawJson);
  if (decoded is! Map<String, dynamic>) return null;

  final exact = <String, Set<String>>{};
  final byNorm = <String, Map<String, String>>{};
  final byLoose = <String, Map<String, String>>{};
  final arcadeRoms = <String, String>{};

  final rawArcadeRoms = decoded['_arcade_roms'];
  if (rawArcadeRoms is Map) {
    for (final e in rawArcadeRoms.entries) {
      final k = e.key.toString().toLowerCase().trim();
      final v = e.value?.toString().trim() ?? '';
      if (k.isNotEmpty && v.isNotEmpty) {
        arcadeRoms[k] = v;
      }
    }
  }

  for (final entry in decoded.entries) {
    final cid = entry.key;
    if (cid.startsWith('_')) continue;
    final list = entry.value;
    if (list is! List) continue;

    final exactSet = <String>{};
    final normBest = <String, (int, String)>{};
    final looseBest = <String, (int, String)>{};

    for (final item in list) {
      if (item is! String || item.isEmpty) continue;
      exactSet.add(item);
      final score = ArcadeBoxartIndex._regionPriority(item);

      final nk = ArcadeBoxartIndex.normalizeStrict(item);
      if (nk.isNotEmpty) {
        final prev = normBest[nk];
        if (prev == null || score < prev.$1) {
          normBest[nk] = (score, item);
        }
      }

      final lk = ArcadeBoxartIndex.normalizeLoose(item);
      if (lk.isNotEmpty) {
        final prev = looseBest[lk];
        if (prev == null || score < prev.$1) {
          looseBest[lk] = (score, item);
        }
      }
    }

    exact[cid] = exactSet;
    byNorm[cid] = {for (final e in normBest.entries) e.key: e.value.$2};
    byLoose[cid] = {for (final e in looseBest.entries) e.key: e.value.$2};
  }

  return _ParsedBoxartIndex(
    exact: exact,
    byNorm: byNorm,
    byLoose: byLoose,
    arcadeRoms: arcadeRoms,
  );
}

/// Índice local comprimido (`assets/arcade_boxarts_index.bin`, ~724 KB)
/// con los nombres exactos reales de `Named_Boxarts` en los **16 repos
/// oficiales** de `libretro-thumbnails` (13 retro incl. Wii/PS2/PSP/NDS/Arcade
/// + Xbox clásico, Xbox 360 y Wii U). Switch y Xbox One no existen (HTTP 404).
///
/// Resuelve en O(1) cualquier ROM de Archive.org (aunque difiera en región
/// `(USA, Australia)`, `(USA, Canada)`, `(Rev 1)`, `(Disc 1)`, acentos,
/// prefijo `The` o números romanos) a una carátula oficial HD verificada (HTTP 200)
/// sin gastar cuota de GitHub API ni realizar peticiones extra.
class ArcadeBoxartIndex extends ChangeNotifier {
  ArcadeBoxartIndex._();
  static final ArcadeBoxartIndex instance = ArcadeBoxartIndex._();

  static const String assetPath = 'assets/arcade_boxarts_index.bin';

  bool _loaded = false;
  Future<void>? _loadingFuture;

  final Map<String, Set<String>> _exact = {};
  final Map<String, Map<String, String>> _byNorm = {};
  final Map<String, Map<String, String>> _byLoose = {};
  final Map<String, String> _arcadeRoms = {};

  bool get isLoaded => _loaded;
  bool get isLoading => _loadingFuture != null;

  int get totalEntries =>
      _exact.values.fold<int>(0, (sum, set) => sum + set.length);

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loadingFuture ??= _loadInternal();
  }

  void _applyParsed(_ParsedBoxartIndex parsed) {
    _exact
      ..clear()
      ..addAll(parsed.exact);
    _byNorm
      ..clear()
      ..addAll(parsed.byNorm);
    _byLoose
      ..clear()
      ..addAll(parsed.byLoose);
    _arcadeRoms
      ..clear()
      ..addAll(parsed.arcadeRoms);
  }

  Future<void> _loadInternal() async {
    try {
      final data = await rootBundle.load(assetPath);
      final gzBytes = Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      final parsed = await Isolate.run(() => _parseAndBuildIndex(gzBytes));
      if (parsed != null) {
        _applyParsed(parsed);
        _loaded = true;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[ArcadeBoxartIndex] Error cargando índice local: $e');
    } finally {
      _loadingFuture = null;
    }
  }

  @visibleForTesting
  void loadFromGzipBytesForTest(List<int> gzBytes) {
    final parsed = _parseAndBuildIndex(Uint8List.fromList(gzBytes));
    if (parsed != null) {
      _applyParsed(parsed);
      _loaded = true;
      notifyListeners();
    }
  }

  /// Devuelve el nombre exacto de carátula Libretro para una ROM corta de
  /// Maquinitas Arcade (`kof98.zip`, `fbneo.../dino.zip` -> `Cadillacs and Dinosaurs...`).
  String? resolveArcadeRomExact(String rawFileName) {
    if (!_loaded || rawFileName.isEmpty) return null;
    final base = rawFileName.contains('/')
        ? rawFileName.split('/').last
        : rawFileName;
    final short = _stripRomExt(base).toLowerCase().trim();
    if (short.isEmpty) return null;
    return _arcadeRoms[short];
  }

  /// Devuelve el título legible de una ROM corta de Maquinitas Arcade si existe
  /// en el índice oficial FBNeo.
  String? resolveArcadeDisplayTitle(String rawFileName) {
    final exact = resolveArcadeRomExact(rawFileName);
    if (exact == null || exact.isEmpty) return null;
    return exact
        .replaceAll(RegExp(r'\s*\([^)]*\)'), '')
        .replaceAll('_', ':')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Devuelve el nombre exacto de archivo PNG (sin `.png`) en `Named_Boxarts`
  /// para el juego indicado, o `null` si no existe coincidencia en el índice.
  String? resolveExactName(
    String consoleId, {
    String? existingBoxartUrl,
    String? fileName,
    String? title,
  }) {
    if (!_loaded) return null;
    final exactSet = _exact[consoleId];
    final normMap = _byNorm[consoleId];
    final looseMap = _byLoose[consoleId];
    if (exactSet == null || normMap == null || looseMap == null) return null;

    // 0. Para Maquinitas Arcade (FBNeo/MAME), resuelve por nombre corto de ROM (`kof98`, `dino`, etc.)
    if (consoleId == 'arcade' && fileName != null && fileName.isNotEmpty) {
      final byRom = resolveArcadeRomExact(fileName);
      if (byRom != null && exactSet.contains(byRom)) return byRom;
    }

    // 1. Si la URL existente ya apunta a un PNG real en el repo, úsalo en O(1)
    if (existingBoxartUrl != null &&
        existingBoxartUrl.contains('/Named_Boxarts/') &&
        existingBoxartUrl.endsWith('.png')) {
      final idx = existingBoxartUrl.lastIndexOf('/Named_Boxarts/');
      if (idx >= 0) {
        final encodedName = existingBoxartUrl.substring(
          idx + '/Named_Boxarts/'.length,
          existingBoxartUrl.length - 4,
        );
        try {
          final decodedName = Uri.decodeComponent(encodedName);
          if (exactSet.contains(decodedName)) return decodedName;
          final nk = normalizeStrict(decodedName);
          if (normMap.containsKey(nk)) return normMap[nk];
          final lk = normalizeLoose(decodedName);
          if (looseMap.containsKey(lk)) return looseMap[lk];
        } catch (_) {}
      }
    }

    // 2. Coincidencia exacta o normalizada desde `fileName` (si no es genérico PS1)
    if (fileName != null &&
        fileName.isNotEmpty &&
        fileName.toLowerCase() != 'playstationdisc.chd') {
      final rawBase =
          fileName.contains('/') ? fileName.split('/').last : fileName;
      final base = _stripRomExt(rawBase);
      if (exactSet.contains(base)) return base;
      final nk = normalizeStrict(base);
      if (normMap.containsKey(nk)) return normMap[nk];
      final lk = normalizeLoose(base);
      if (looseMap.containsKey(lk)) return looseMap[lk];
    }

    // 3. Coincidencia normalizada desde el título limpio visible
    if (title != null && title.isNotEmpty) {
      final nk = normalizeStrict(title);
      if (normMap.containsKey(nk)) return normMap[nk];
      final lk = normalizeLoose(title);
      if (looseMap.containsKey(lk)) return looseMap[lk];

      // 4. Fallback sin subtítulo final (ej. "Marvel vs. Capcom - Clash of the Super Heroes - EX Edition")
      final dashIdx = title.lastIndexOf(' - ');
      if (dashIdx > 6) {
        final head = title.substring(0, dashIdx).trim();
        final hnk = normalizeStrict(head);
        if (normMap.containsKey(hnk)) return normMap[hnk];
        final hlk = normalizeLoose(head);
        if (looseMap.containsKey(hlk)) return looseMap[hlk];
      }

      // 5. Fallback por prefijo más corto cuando el título es suficientemente específico
      if (lk.length >= 8) {
        String? bestMatch;
        int bestLen = 1 << 30;
        for (final e in looseMap.entries) {
          if (e.key.startsWith(lk) && e.key.length < bestLen) {
            bestLen = e.key.length;
            bestMatch = e.value;
          }
        }
        if (bestMatch != null) return bestMatch;
      }
    }

    return null;
  }

  /// URL de carátula HD verificada contra el índice oficial de Libretro.
  String resolveBoxartUrl(ArcadeGame game) {
    final exact = resolveExactName(
      game.consoleId,
      existingBoxartUrl: game.boxartUrl,
      fileName: game.fileName,
      title: game.title,
    );
    if (exact == null) return game.boxartUrl;
    final repo = ArcadeCatalogService.consoleById(game.consoleId).libretroRepo;
    return 'https://raw.githubusercontent.com/libretro-thumbnails/'
        '$repo/master/Named_Boxarts/${Uri.encodeComponent(exact)}.png';
  }

  /// Igual que [resolveBoxartUrl], pero cuando el índice local ya cargó y el
  /// juego no existe en Libretro devuelve `''` para evitar peticiones 404 inútiles.
  String resolveVerifiedBoxartUrl(ArcadeGame game) {
    if (game.boxartUrl.isNotEmpty &&
        !game.boxartUrl.contains('libretro-thumbnails')) {
      return game.boxartUrl;
    }
    if (!_loaded) return '';
    final exact = resolveExactName(
      game.consoleId,
      existingBoxartUrl: game.boxartUrl,
      fileName: game.fileName,
      title: game.title,
    );
    if (exact == null) {
      return _exact.containsKey(game.consoleId) ? '' : game.boxartUrl;
    }
    final repo = ArcadeCatalogService.consoleById(game.consoleId).libretroRepo;
    return 'https://raw.githubusercontent.com/libretro-thumbnails/'
        '$repo/master/Named_Boxarts/${Uri.encodeComponent(exact)}.png';
  }

  String resolveBackdropUrl(ArcadeGame game) {
    final url = resolveBoxartUrl(game);
    return url.contains('/Named_Boxarts/')
        ? url.replaceFirst('/Named_Boxarts/', '/Named_Snaps/')
        : url;
  }

  String resolveTitleScreenUrl(ArcadeGame game) {
    final url = resolveBoxartUrl(game);
    return url.contains('/Named_Boxarts/')
        ? url.replaceFirst('/Named_Boxarts/', '/Named_Titles/')
        : url;
  }

  /// Miniatura oficial de Archive.org para ítems PS1 (`psx_*`) si Libretro
  /// no tuviera carátula para un título raro.
  static String? archiveFallbackThumbUrl(ArcadeGame game) {
    if (game.consoleId == 'ps1' &&
        game.archiveId.toLowerCase().startsWith('psx_')) {
      return 'https://archive.org/services/img/${Uri.encodeComponent(game.archiveId)}';
    }
    return null;
  }

  static String _stripRomExt(String raw) => raw.replaceAll(
        RegExp(
          r'\.(zip|7z|sfc|smc|gba|gbc|gb|nes|z64|n64|v64|md|gen|bin|chd|pbp|iso|xiso|xex|nds|3ds|cci|cxi|cdi|gdi|cso|cue|img|rvz|wbfs|ciso|gcm|wua|wud|wux|nsp|xci)$',
          caseSensitive: false,
        ),
        '',
      );

  static String _foldAccents(String s) {
    const map = <String, String>{
      'á': 'a',
      'à': 'a',
      'ä': 'a',
      'â': 'a',
      'ã': 'a',
      'é': 'e',
      'è': 'e',
      'ë': 'e',
      'ê': 'e',
      'í': 'i',
      'ì': 'i',
      'ï': 'i',
      'î': 'i',
      'ó': 'o',
      'ò': 'o',
      'ö': 'o',
      'ô': 'o',
      'õ': 'o',
      'ú': 'u',
      'ù': 'u',
      'ü': 'u',
      'û': 'u',
      'ñ': 'n',
      'ç': 'c',
    };
    final sb = StringBuffer();
    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      sb.write(map[ch] ?? ch);
    }
    return sb.toString();
  }

  static String normalizeStrict(String raw) {
    var s = _stripRomExt(raw);
    s = s
        .replaceAll(RegExp(r'\s*\([^)]*\)'), '')
        .replaceAll(RegExp(r'\s*\[[^\]]*\]'), '')
        .replaceAll('_', ' ');
    s = _foldAccents(s.toLowerCase());
    s = s.replaceAll(RegExp(r',\s*the\b'), '');
    s = s.replaceAll(RegExp(r'^the\s+'), '');
    s = s.replaceAll(RegExp(r'\bviii\b'), '8');
    s = s.replaceAll(RegExp(r'\bvii\b'), '7');
    s = s.replaceAll(RegExp(r'\bvi\b'), '6');
    s = s.replaceAll(RegExp(r'\biv\b'), '4');
    s = s.replaceAll(RegExp(r'\biii\b'), '3');
    s = s.replaceAll(RegExp(r'\bii\b'), '2');
    s = s.replaceAll(RegExp(r'[^a-z0-9]+'), '');
    return s;
  }

  static String normalizeLoose(String raw) {
    var s = _stripRomExt(raw);
    s = s
        .replaceAll(RegExp(r'\s*\([^)]*\)'), '')
        .replaceAll(RegExp(r'\s*\[[^\]]*\]'), '')
        .replaceAll('_', ' ');
    s = _foldAccents(s.toLowerCase());
    s = s.replaceAll(RegExp(r',\s*the\b'), '');
    s = s.replaceAll(RegExp(r'^the\s+'), '');
    s = s.replaceAll(RegExp(r"^(?:disney'?s|disney\s+pixar|disney)\s+"), '');
    s = s.replaceAll(RegExp(r"\bversion\b"), '');
    s = s.replaceAll(RegExp(r'\bviii\b'), '8');
    s = s.replaceAll(RegExp(r'\bvii\b'), '7');
    s = s.replaceAll(RegExp(r'\bvi\b'), '6');
    s = s.replaceAll(RegExp(r'\biv\b'), '4');
    s = s.replaceAll(RegExp(r'\biii\b'), '3');
    s = s.replaceAll(RegExp(r'\bii\b'), '2');
    s = s.replaceAll(RegExp(r'\band\b'), '');
    s = s.replaceAll(RegExp(r'[^a-z0-9]+'), '');
    return s;
  }

  static int _regionPriority(String name) {
    final l = name.toLowerCase();
    final isSpecial = l.contains('(beta') ||
        l.contains('(proto') ||
        l.contains('(demo') ||
        l.contains('(sample') ||
        l.contains('(virtual console') ||
        l.contains('(switch online');
    final penalty = isSpecial ? 10 : 0;
    if (l.contains('(usa)') && !l.contains('(rev')) return 0 + penalty;
    if (l.contains('(usa, europe)') || l.contains('(world)')) return 1 + penalty;
    if (l.contains('(usa')) return 2 + penalty;
    if (l.contains('(europe)')) return 3 + penalty;
    if (l.contains('(europe')) return 4 + penalty;
    if (l.contains('(spain')) return 4 + penalty;
    if (l.contains('(japan)')) return 6 + penalty;
    return 5 + penalty;
  }
}
