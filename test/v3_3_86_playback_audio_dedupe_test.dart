import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/audio_language_priority.dart';
import 'package:tubotv/services/jkanime_service.dart';
import 'package:tubotv/services/serieskao_service.dart';
import 'package:tubotv/services/vod_catalog_service.dart';

void main() {
  group('v3.3.86 — Audio original (JAP/Sub) y etiquetas claras de pistas', () {
    test('normalizeLanguage reconoce JAP/JPN/Original/Coreano como sub', () {
      expect(AudioLanguagePriority.normalizeLanguage('JAP'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('HD · JAP'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('jpn'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('Japonés'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('Original'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('KOR'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('LAT'), 'latino');
      expect(AudioLanguagePriority.normalizeLanguage('es-419'), 'latino');
      expect(AudioLanguagePriority.normalizeLanguage('Castellano'), 'espanol');
    });

    test('SeriesKao agrupa embeds JAP en el primer tier cuando desiredLang=sub',
        () {
      const embeds = [
        DecryptedEmbed(
          language: 'LAT',
          server: 'vidhide',
          url: 'https://vidhide.example/lat',
        ),
        DecryptedEmbed(
          language: 'JAP',
          server: 'voe',
          url: 'https://voe.example/jap',
        ),
        DecryptedEmbed(
          language: 'JAP',
          server: 'streamwish',
          url: 'https://streamwish.example/jap',
        ),
      ];
      final tiers = SeriesKaoService.groupEmbedsByLanguageTier(
        embeds,
        desiredLang: 'sub',
      );
      expect(tiers, isNotEmpty);
      expect(tiers.first.every((e) => e.language == 'JAP'), isTrue);
      expect(tiers.first.first.langLabel, 'Subtitulado');
    });

    test('formatAudioTrackInfo traduce ISO, canales y códec sin "Pista 1" cruda',
        () {
      final eng51 = AudioLanguagePriority.formatAudioTrackInfo(
        title: '',
        language: 'eng',
        codec: 'eac3',
        channels: '5.1',
        channelsCount: 6,
        bitrate: 384000,
        index: 2,
      );
      expect(eng51.title, 'Inglés');
      expect(eng51.subtitle, '5.1 · Dolby Digital+ · 384 kbps');

      final latStereo = AudioLanguagePriority.formatAudioTrackInfo(
        title: 'Español Latino',
        language: 'es-419',
        codec: 'aac',
        channelsCount: 2,
        index: 1,
      );
      expect(latStereo.title, 'Español Latino');
      expect(latStereo.subtitle, 'Estéreo · AAC');

      final untaggedDefault = AudioLanguagePriority.formatAudioTrackInfo(
        title: '',
        language: 'und',
        codec: 'aac',
        channelsCount: 2,
        isDefault: true,
        index: 1,
        fallbackStreamLang: 'latino',
      );
      expect(untaggedDefault.title, 'Español Latino (Pista 1)');
      expect(untaggedDefault.subtitle, 'Estéreo · AAC');

      expect(
        AudioLanguagePriority.isOriginalNonSpanishTrack(language: 'jpn'),
        isTrue,
      );
      expect(
        AudioLanguagePriority.isOriginalNonSpanishTrack(language: 'eng'),
        isTrue,
      );
      expect(
        AudioLanguagePriority.isOriginalNonSpanishTrack(language: 'spa'),
        isFalse,
      );
      expect(
        AudioLanguagePriority.isSpanishTrack(language: 'es-419'),
        isTrue,
      );
    });

    test('formatSubtitleTrackInfo muestra idioma humano y códec limpio', () {
      final subEs = AudioLanguagePriority.formatSubtitleTrackInfo(
        title: '',
        language: 'spa',
        codec: 'subrip',
        isDefault: true,
        index: 1,
      );
      expect(subEs.title, 'Español');
      expect(subEs.subtitle, 'SRT · Predeterminado');
    });
  });

  group('v3.3.86 — Respaldo de episodios anime (JKAnime var servers y slug T3)',
      () {
    test('JkAnimeService.extractRemoteServerEmbeds decodifica VOE y StreamWish',
        () {
      final voeB64 = base64.encode(utf8.encode('https://voe.sx/e/abc12345'));
      final swB64 =
          base64.encode(utf8.encode('https://streamwish.to/e/xyz98765'));
      final html = '''
        <script>
        var servers = [
          {"remote":"$swB64","server":"Streamwish","slug":"streamwish"},
          {"remote":"$voeB64","server":"VOE","slug":"voe"},
          {"remote":"not-a-url","server":"Unknown"}
        ];
        </script>
      ''';
      final embeds = JkAnimeService.extractRemoteServerEmbeds(html);
      expect(embeds.length, 2);
      expect(embeds.first.server, 'voe');
      expect(embeds.first.url, 'https://voe.sx/e/abc12345');
      expect(embeds.last.server, 'streamwish');
      expect(embeds.last.url, 'https://streamwish.to/e/xyz98765');
    });

    test('resolveJkSeasonSlugForEpisode prioriza secondarySlug y seasonRefs T3',
        () {
      const item = VodItem(
        id: 'sk_a_jujutsu-kaisen',
        title: 'Jujutsu Kaisen',
        slug: 'jujutsu-kaisen',
        provider: 'serieskao',
        isSeries: true,
        isAnime: true,
        seasonRefs: [
          VodSeasonRef(
            seasonNumber: 3,
            title: 'Jujutsu Kaisen: Shimetsu Kaiyuu - Zenpen',
            slug: 'jujutsu-kaisen-shimetsu-kaiyuu-zenpen',
            provider: 'jkanime',
          ),
        ],
      );
      const epWithSecondary = VodEpisode(
        id: 'sk_jujutsu-kaisen_3x12',
        title: 'Episodio 12',
        episodeNumber: 12,
        seasonNumber: 3,
        provider: 'serieskao',
        slug: 'jujutsu-kaisen/3/12',
        secondaryProvider: 'jkanime',
        secondarySlug: 'jujutsu-kaisen-shimetsu-kaiyuu-zenpen/12',
      );
      expect(
        VodCatalogService.resolveJkSeasonSlugForEpisode(item, epWithSecondary),
        'jujutsu-kaisen-shimetsu-kaiyuu-zenpen',
      );

      const epWithoutSecondary = VodEpisode(
        id: 'sk_jujutsu-kaisen_3x12',
        title: 'Episodio 12',
        episodeNumber: 12,
        seasonNumber: 3,
        provider: 'serieskao',
        slug: 'jujutsu-kaisen/3/12',
      );
      expect(
        VodCatalogService.resolveJkSeasonSlugForEpisode(
          item,
          epWithoutSecondary,
        ),
        'jujutsu-kaisen-shimetsu-kaiyuu-zenpen',
      );

      // Si no hay slug JK de T3, jamás debe devolver el slug base de T1.
      const itemNoRefs = VodItem(
        id: 'jk_jujutsu-kaisen',
        title: 'Jujutsu Kaisen',
        slug: 'jujutsu-kaisen',
        provider: 'jkanime',
        isSeries: true,
        isAnime: true,
      );
      expect(
        VodCatalogService.resolveJkSeasonSlugForEpisode(
          itemNoRefs,
          epWithoutSecondary,
        ),
        isEmpty,
      );
    });
  });

  group('v3.3.86 — Deduplicación de películas bilingües y mismo póster TMDB',
      () {
    test('Fusiona Kaigyoku/Gyokusetsu y El tesoro escondido en una sola ficha',
        () {
      const jkMovie = VodItem(
        id: 'jk_jujutsu-kaisen-movie-kaigyoku-gyokusetsu',
        title: 'Jujutsu Kaisen Movie: Kaigyoku/Gyokusetsu',
        slug: 'jujutsu-kaisen-movie-kaigyoku-gyokusetsu',
        provider: 'jkanime',
        isSeries: false,
        isAnime: true,
        genre: 'Película · Sub Español',
        poster: 'https://cdn.jkdesa.com/assets/images/animes/image/jjk-kg.jpg',
      );
      const skMovie = VodItem(
        id: 'sk_m_jjk-tesoro',
        title:
            'JUJUTSU KAISEN: El tesoro escondido / El tesoro perdido - La película',
        slug: 'jujutsu-kaisen-tesoro',
        provider: 'poseidon',
        isSeries: false,
        isAnime: true,
        year: '2025',
        genre: 'Animación · Latino · Sub',
        poster: 'https://image.tmdb.org/t/p/w500/jjkTesoro2025Poster.jpg',
      );
      const execMovie = VodItem(
        id: 'po_jjk_exec',
        title: 'JUJUTSU KAISEN: Ejecución',
        slug: 'jujutsu-kaisen-ejecucion',
        provider: 'poseidon',
        isSeries: false,
        isAnime: false,
        year: '2025',
        genre: 'Película · Latino · Sub',
        poster: 'https://image.tmdb.org/t/p/w500/jjkEjecucion2025Poster.jpg',
      );

      final grouped = VodCatalogService.filterAndRankSearchResults(
        [jkMovie, skMovie, execMovie],
        'jujutsu',
      );
      expect(grouped.length, 2);
      expect(
        grouped.any((m) => m.title.toLowerCase().contains('tesoro escondido')),
        isTrue,
      );
      expect(
        grouped.any((m) => m.title.toLowerCase().contains('ejecuci')),
        isTrue,
      );
    });

    test('Fusiona dos películas con título distinto si comparten póster TMDB',
        () {
      const a = VodItem(
        id: 'po_1',
        title: 'Some Anime Movie: Romaji Arc',
        slug: 'some-anime-romaji',
        provider: 'jkanime',
        isSeries: false,
        isAnime: true,
        genre: 'Sub Español',
        poster: 'https://image.tmdb.org/t/p/w342/sharedTmdbHash998877.jpg',
      );
      const b = VodItem(
        id: 'po_2',
        title: 'Alguna Película: Arco Traducido',
        slug: 'alguna-pelicula-traducida',
        provider: 'poseidon',
        isSeries: false,
        isAnime: true,
        genre: 'Latino · Sub',
        poster: 'https://image.tmdb.org/t/p/w500/sharedTmdbHash998877.jpg',
      );
      final grouped = VodCatalogService.groupByShowStateless([a, b]);
      expect(grouped.length, 1);
      expect(grouped.first.title, 'Alguna Película: Arco Traducido');
    });
  });
}
