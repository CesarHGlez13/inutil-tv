import '../models/models.dart';
import 'app_settings_service.dart';

/// Fuente única de verdad para la prioridad de idioma de audio en Inutix TV.
///
/// Reglas de oro:
/// 1. Si el usuario configuró un idioma explícito en Ajustes
///    (`latino`, `espanol`, `sub`), siempre gana.
/// 2. En modo `auto` (por defecto), se respeta el idioma de la sesión activa
///    (p. ej. si está viendo Ep. 1 en Latino, Ep. 2/3/4 continúan en Latino;
///    si eligió manualmente Subtitulado en Ep. 1, Ep. 2 mantiene Subtitulado).
/// 3. Si aún no hay idioma de sesión activo y el modo es `auto`, el idioma
///    preferido por defecto es **Latino** (`latino` > `espanol` > `sub`), para
///    evitar que un episodio salte inesperadamente a inglés/subtitulado.
class AudioLanguagePriority {
  AudioLanguagePriority._();

  static final RegExp _reLatWord = RegExp(r'\blat\b');
  static final RegExp _reEspWord = RegExp(r'\b(?:esp|spa|es)\b');
  static final RegExp _reSubWord = RegExp(r'\b(?:sub|vos|vose)\b');
  static final RegExp _reOrigWord = RegExp(
    r'\b(?:eng|en|jap|jpn|ja|kor|ko|original|orig)\b',
  );
  static final RegExp _reNonAlnum = RegExp(r'[^a-z0-9]+');
  static final RegExp _reWhitespace = RegExp(r'\s+');

  static String _normalizeToken(String input) {
    if (input.isEmpty) return '';
    return input
        .toLowerCase()
        .replaceAll('á', 'a')
        .replaceAll('é', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ü', 'u')
        .replaceAll('ñ', 'n')
        .replaceAll(_reNonAlnum, ' ')
        .replaceAll(_reWhitespace, ' ')
        .trim();
  }

  /// Normaliza cualquier etiqueta de idioma o servidor a uno de:
  /// `'latino'`, `'espanol'`, `'sub'`, o `''` (desconocido/neutro).
  static String normalizeLanguage(String raw) {
    final l = _normalizeToken(raw);
    if (l.isEmpty) return '';

    // 1. Latino primero (si una ficha indica "Latino / Sub", priorizar Latino).
    if (l.contains('latino') ||
        l.contains('es mx') ||
        l.contains('es 419') ||
        l.contains('es la') ||
        _reLatWord.hasMatch(l)) {
      return 'latino';
    }

    // 2. Subtitulado / Idioma original (Inglés, Japonés, Coreano, VOSE) antes
    //    que Español para que "Sub Español" o "JAP" no caigan en "espanol" ni "".
    if (l.contains('subtitul') ||
        l.contains('sub espanol') ||
        l.contains('sub esp') ||
        _reSubWord.hasMatch(l) ||
        l.contains('ingles') ||
        l.contains('english') ||
        l.contains('japones') ||
        l.contains('japanese') ||
        l.contains('coreano') ||
        l.contains('korean') ||
        _reOrigWord.hasMatch(l)) {
      return 'sub';
    }

    // 3. Español de España / Castellano.
    if (l.contains('castellano') ||
        l.contains('espana') ||
        l.contains('espanol') ||
        l.contains('spanish') ||
        l.contains('es es') ||
        _reEspWord.hasMatch(l)) {
      return 'espanol';
    }

    return '';
  }

  /// Convierte códigos ISO-639-1/2 o etiquetas crudas (`spa`, `eng`, `jpn`,
  /// `es-419`, `lat`, `und`) a un nombre humano claro en español.
  /// Devuelve `''` si el código es desconocido o indefinido (`und`, `unknown`).
  static String formatLanguageCode(String? raw) {
    final l = _normalizeToken(raw ?? '');
    if (l.isEmpty ||
        l == 'und' ||
        l == 'unk' ||
        l == 'unknown' ||
        l == 'auto' ||
        l == 'no' ||
        l == 'none') {
      return '';
    }
    if (l.contains('latino') ||
        l == 'lat' ||
        l == 'es 419' ||
        l == 'es mx' ||
        l == 'es la' ||
        l == 'spa 419') {
      return 'Español Latino';
    }
    if (l.contains('castellano') || l == 'es es') {
      return 'Español (España)';
    }
    if (l == 'es' ||
        l == 'spa' ||
        l == 'esp' ||
        l == 'espanol' ||
        l == 'spanish') {
      return 'Español';
    }
    if (l == 'en' || l == 'eng' || l == 'english' || l == 'ingles') {
      return 'Inglés';
    }
    if (l == 'ja' ||
        l == 'jpn' ||
        l == 'jap' ||
        l == 'japanese' ||
        l == 'japones') {
      return 'Japonés';
    }
    if (l == 'ko' || l == 'kor' || l == 'korean' || l == 'coreano') {
      return 'Coreano';
    }
    if (l == 'pt' || l == 'por' || l == 'pt br' || l == 'portugues') {
      return l == 'pt br' ? 'Portugués (Brasil)' : 'Portugués';
    }
    if (l == 'fr' || l == 'fre' || l == 'fra' || l == 'french' || l == 'frances') {
      return 'Francés';
    }
    if (l == 'de' || l == 'ger' || l == 'deu' || l == 'german' || l == 'aleman') {
      return 'Alemán';
    }
    if (l == 'it' || l == 'ita' || l == 'italian' || l == 'italiano') {
      return 'Italiano';
    }
    if (l == 'zh' || l == 'zho' || l == 'chi' || l == 'chinese' || l == 'chino') {
      return 'Chino';
    }
    if (l == 'ru' || l == 'rus' || l == 'russian' || l == 'ruso') {
      return 'Ruso';
    }
    if (l == 'hi' || l == 'hin' || l == 'hindi') {
      return 'Hindi';
    }
    if (l == 'sub' || l == 'vose' || l.contains('subtitul')) {
      return 'Original (Subtitulado)';
    }
    return '';
  }

  /// Indica si los metadatos de una pista corresponden a Español (Latino o España).
  static bool isSpanishTrack({String? title, String? language}) {
    final normLang = normalizeLanguage(language ?? '');
    final normTitle = normalizeLanguage(title ?? '');
    if (normLang == 'latino' || normLang == 'espanol') return true;
    if (normTitle == 'latino' || normTitle == 'espanol') return true;
    final formatted = formatLanguageCode(language);
    return formatted.startsWith('Español');
  }

  /// Indica si una pista de audio embebida corresponde claramente a un idioma
  /// original distinto al español (p. ej. Inglés, Japonés, Coreano, Francés).
  static bool isOriginalNonSpanishTrack({String? title, String? language}) {
    if (isSpanishTrack(title: title, language: language)) return false;
    final langFmt = formatLanguageCode(language);
    if (langFmt.isNotEmpty && !langFmt.startsWith('Español')) return true;
    final titleFmt = formatLanguageCode(title);
    if (titleFmt.isNotEmpty && !titleFmt.startsWith('Español')) return true;
    final normTitle = _normalizeToken(title ?? '');
    return normTitle.contains('original') ||
        normTitle.contains('english') ||
        normTitle.contains('ingles') ||
        normTitle.contains('japanese') ||
        normTitle.contains('japones') ||
        normTitle.contains('korean');
  }

  static String _formatCodec(String? rawCodec) {
    final c = (rawCodec ?? '').trim().toLowerCase();
    if (c.isEmpty) return '';
    if (c.contains('eac3') || c.contains('ec-3') || c.contains('ec3')) {
      return 'Dolby Digital+';
    }
    if (c == 'ac3' || c == 'ac-3') return 'Dolby Digital';
    if (c.contains('truehd')) return 'TrueHD';
    if (c.contains('dts')) return 'DTS';
    if (c.contains('aac')) return 'AAC';
    if (c.contains('opus')) return 'Opus';
    if (c.contains('flac')) return 'FLAC';
    if (c.contains('mp3')) return 'MP3';
    if (c.contains('vorbis')) return 'Vorbis';
    if (c.contains('subrip') || c == 'srt') return 'SRT';
    if (c.contains('webvtt') || c == 'vtt') return 'VTT';
    if (c == 'ass' || c == 'ssa') return 'ASS';
    if (c.contains('pgs')) return 'PGS';
    return c.toUpperCase();
  }

  static String _formatChannels(String? channels, int? count) {
    final ch = (channels ?? '').trim().toLowerCase();
    if (ch.contains('7.1') || count == 8) return '7.1';
    if (ch.contains('5.1') || count == 6) return '5.1';
    if (ch.contains('2.1') || count == 3) return '2.1';
    if (ch.contains('stereo') || ch.contains('2.0') || count == 2) {
      return 'Estéreo';
    }
    if (ch.contains('mono') || ch.contains('1.0') || count == 1) {
      return 'Mono';
    }
    if (count != null && count > 0) return '$count ch';
    return '';
  }

  static bool _isGenericTrackTitle(String? raw) {
    final n = _normalizeToken(raw ?? '');
    if (n.isEmpty) return true;
    return RegExp(
      r'^(?:audio|sound|track|pista|stream|subtitle|subtitulo|sub|und|unknown|default|stereo|main)?\s*\d*$',
    ).hasMatch(n);
  }

  /// Formatea título y subtítulo legibles para una pista de audio embebida,
  /// evitando etiquetas vacías o crípticas como `"Pista 1"` sin contexto.
  static ({String title, String subtitle}) formatAudioTrackInfo({
    String? title,
    String? language,
    String? codec,
    String? channels,
    int? channelsCount,
    int? bitrate,
    bool isDefault = false,
    int index = 1,
    String? fallbackStreamLang,
  }) {
    final cleanTitle = (title ?? '').trim();
    final langHuman = formatLanguageCode(language);
    final titleLangHuman = formatLanguageCode(cleanTitle);

    String displayTitle;
    if (!_isGenericTrackTitle(cleanTitle)) {
      if (titleLangHuman.isNotEmpty &&
          cleanTitle.length <= 6) {
        displayTitle = titleLangHuman;
      } else if (langHuman.isNotEmpty &&
          !_normalizeToken(cleanTitle).contains(_normalizeToken(langHuman))) {
        displayTitle = '$langHuman · $cleanTitle';
      } else {
        displayTitle = cleanTitle;
      }
    } else if (langHuman.isNotEmpty) {
      displayTitle = langHuman;
    } else if (isDefault &&
        fallbackStreamLang != null &&
        fallbackStreamLang.isNotEmpty) {
      final fb = switch (normalizeLanguage(fallbackStreamLang)) {
        'latino' => 'Español Latino',
        'espanol' => 'Español',
        'sub' => 'Audio original',
        _ => '',
      };
      displayTitle = fb.isNotEmpty ? '$fb (Pista $index)' : 'Audio $index';
    } else {
      displayTitle = 'Audio $index';
    }

    final tech = <String>[];
    final chLabel = _formatChannels(channels, channelsCount);
    if (chLabel.isNotEmpty) tech.add(chLabel);
    final codecLabel = _formatCodec(codec);
    if (codecLabel.isNotEmpty) tech.add(codecLabel);
    if (bitrate != null && bitrate >= 16000) {
      tech.add('${(bitrate / 1000).round()} kbps');
    }
    if (tech.isEmpty && isDefault) {
      tech.add('Predeterminada');
    }
    if (tech.isEmpty) {
      tech.add('Pista #$index');
    }
    return (title: displayTitle, subtitle: tech.join(' · '));
  }

  /// Formatea título y subtítulo legibles para una pista de subtítulos.
  static ({String title, String subtitle}) formatSubtitleTrackInfo({
    String? title,
    String? language,
    String? codec,
    bool isDefault = false,
    int index = 1,
  }) {
    final cleanTitle = (title ?? '').trim();
    final langHuman = formatLanguageCode(language);
    final titleLangHuman = formatLanguageCode(cleanTitle);

    String displayTitle;
    if (!_isGenericTrackTitle(cleanTitle)) {
      if (titleLangHuman.isNotEmpty && cleanTitle.length <= 6) {
        displayTitle = titleLangHuman;
      } else if (langHuman.isNotEmpty &&
          !_normalizeToken(cleanTitle).contains(_normalizeToken(langHuman))) {
        displayTitle = '$langHuman · $cleanTitle';
      } else {
        displayTitle = cleanTitle;
      }
    } else if (langHuman.isNotEmpty) {
      displayTitle = langHuman;
    } else {
      displayTitle = 'Subtítulo $index';
    }

    final details = <String>[];
    final codecLabel = _formatCodec(codec);
    if (codecLabel.isNotEmpty) details.add(codecLabel);
    if (isDefault) details.add('Predeterminado');
    return (title: displayTitle, subtitle: details.join(' · '));
  }

  /// Devuelve el idioma objetivo (`'latino'`, `'espanol'` o `'sub'`).
  ///
  /// Cuando [preferActiveSession] es `true` (ej. continuidad de maratón dentro
  /// de una misma serie tras cambio manual de pista), la elección activa de la
  /// sesión tiene prioridad sobre el valor por defecto de Ajustes.
  static String resolveDesiredAudioLang({
    String? activeSessionLang,
    String? configuredOverride,
    bool preferActiveSession = false,
  }) {
    if (preferActiveSession &&
        activeSessionLang != null &&
        activeSessionLang.trim().isNotEmpty) {
      final normSession = normalizeLanguage(activeSessionLang);
      if (normSession.isNotEmpty) return normSession;
    }

    final configured =
        (configuredOverride ?? AppSettingsService.instance.preferredAudioLang)
            .trim()
            .toLowerCase();
    if (configured == 'latino' ||
        configured == 'espanol' ||
        configured == 'sub') {
      return configured;
    }

    if (activeSessionLang != null && activeSessionLang.trim().isNotEmpty) {
      final normSession = normalizeLanguage(activeSessionLang);
      if (normSession.isNotEmpty) return normSession;
    }

    return 'latino';
  }

  /// Orden estricto de niveles de idioma a intentar en los proveedores.
  static List<String> languageTierOrder({
    String? desiredLang,
    String? activeSessionLang,
    String? configuredOverride,
  }) {
    final desired = _effectiveDesired(
      desiredLang: desiredLang,
      activeSessionLang: activeSessionLang,
      configuredOverride: configuredOverride,
    );
    return switch (desired) {
      'espanol' => const ['espanol', 'latino', 'sub'],
      'sub' => const ['sub', 'latino', 'espanol'],
      _ => const ['latino', 'espanol', 'sub'],
    };
  }

  /// Rango numérico para ordenar fuentes de reproducción (menor = mayor prioridad).
  /// - `-1`: descarga local sin conexión.
  /// - `0`: idioma deseado.
  /// - `1..3`: respaldos ordenados sin mezclar inglés delante de Latino.
  static int rankForLabel(
    String label, {
    String? desiredLang,
    String? activeSessionLang,
    String? configuredOverride,
  }) {
    final low = label.toLowerCase();
    if (low.contains('sin conexión') ||
        low.contains('sin conexion') ||
        low.contains('offline')) {
      return -1;
    }

    final desired = _effectiveDesired(
      desiredLang: desiredLang,
      activeSessionLang: activeSessionLang,
      configuredOverride: configuredOverride,
    );
    final lang = normalizeLanguage(label);

    if (desired == 'sub') {
      return switch (lang) {
        'sub' => 0,
        '' => 1,
        'latino' => 2,
        'espanol' => 3,
        _ => 4,
      };
    }

    if (desired == 'espanol') {
      return switch (lang) {
        'espanol' => 0,
        'latino' => 1,
        '' => 2,
        'sub' => 3,
        _ => 4,
      };
    }

    // Default ('latino'): Latino > Español > Sin etiqueta > Subtitulado/Inglés
    return switch (lang) {
      'latino' => 0,
      'espanol' => 1,
      '' => 2,
      'sub' => 3,
      _ => 4,
    };
  }

  /// Ordena de forma estable una lista de [StreamSource] poniendo primero el
  /// idioma deseado y preservando el orden de velocidad/salud dentro del mismo idioma.
  static List<StreamSource> prioritizeSources(
    List<StreamSource> raw, {
    String? desiredLang,
    String? activeSessionLang,
    String? configuredOverride,
  }) {
    if (raw.length <= 1) return List<StreamSource>.of(raw);
    final indexed = <(int idx, int rank, StreamSource src)>[
      for (var i = 0; i < raw.length; i++)
        (
          i,
          rankForLabel(
            raw[i].quality,
            desiredLang: desiredLang,
            activeSessionLang: activeSessionLang,
            configuredOverride: configuredOverride,
          ),
          raw[i],
        ),
    ];
    indexed.sort((a, b) {
      if (a.$2 != b.$2) return a.$2.compareTo(b.$2);
      return a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$3];
  }

  /// Indica si al menos una fuente coincide con el idioma deseado.
  static bool hasDesiredLanguage(
    List<StreamSource> sources, {
    String? desiredLang,
    String? activeSessionLang,
    String? configuredOverride,
  }) {
    final desired = _effectiveDesired(
      desiredLang: desiredLang,
      activeSessionLang: activeSessionLang,
      configuredOverride: configuredOverride,
    );
    return sources.any((s) => normalizeLanguage(s.quality) == desired);
  }

  static String _effectiveDesired({
    String? desiredLang,
    String? activeSessionLang,
    String? configuredOverride,
  }) {
    if (desiredLang != null && desiredLang.trim().isNotEmpty) {
      final norm = normalizeLanguage(desiredLang);
      if (norm.isNotEmpty) return norm;
    }
    return resolveDesiredAudioLang(
      activeSessionLang: activeSessionLang,
      configuredOverride: configuredOverride,
    );
  }
}
