import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/services/app_settings_service.dart';
import 'package:tubotv/services/audio_language_priority.dart';
import 'package:tubotv/services/cuevana_poseidon_service.dart';
import 'package:tubotv/services/pelisflix_service.dart';
import 'package:tubotv/services/remote_catalog_service.dart';
import 'package:tubotv/services/serieskao_service.dart';
import 'package:tubotv/services/tv_taste_profile_service.dart';
import 'package:tubotv/services/vod_catalog_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettingsService.instance.setPreferredAudioLang('auto');
  });

  group('v3.3.58 — Prioridad de audio Latino y continuidad entre episodios', () {
    test('normalizeLanguage reconoce Latino, Español y Subtitulado/Inglés', () {
      expect(AudioLanguagePriority.normalizeLanguage('HD · Latino'), 'latino');
      expect(AudioLanguagePriority.normalizeLanguage('LAT'), 'latino');
      expect(AudioLanguagePriority.normalizeLanguage('es-mx'), 'latino');
      expect(
        AudioLanguagePriority.normalizeLanguage('Serie · Latino / Sub'),
        'latino',
      );
      expect(
        AudioLanguagePriority.normalizeLanguage('HD · Español'),
        'espanol',
      );
      expect(AudioLanguagePriority.normalizeLanguage('Castellano'), 'espanol');
      expect(AudioLanguagePriority.normalizeLanguage('ESP'), 'espanol');
      expect(
        AudioLanguagePriority.normalizeLanguage('HD · Subtitulado'),
        'sub',
      );
      expect(AudioLanguagePriority.normalizeLanguage('Sub Español'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('SUB'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('English'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('ENG'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('Inglés'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('VOSE'), 'sub');
      expect(AudioLanguagePriority.normalizeLanguage('Servidor HD'), '');
      // TvTasteProfileService delega en la misma normalización
      expect(
        TvTasteProfileService.normalizeAudioLang('HD · Español'),
        'espanol',
      );
    });

    test('por defecto en auto elige Latino y respeta sesión o ajuste explícito',
        () async {
      expect(AudioLanguagePriority.resolveDesiredAudioLang(), 'latino');
      expect(
        AudioLanguagePriority.resolveDesiredAudioLang(
          activeSessionLang: 'latino',
        ),
        'latino',
      );
      // Si el usuario eligió Sub manualmente en Ep. 1, Ep. 2 conserva Sub
      expect(
        AudioLanguagePriority.resolveDesiredAudioLang(activeSessionLang: 'sub'),
        'sub',
      );
      // Ajuste explícito en configuración siempre gana sobre la sesión
      await AppSettingsService.instance.setPreferredAudioLang('espanol');
      expect(
        AudioLanguagePriority.resolveDesiredAudioLang(activeSessionLang: 'sub'),
        'espanol',
      );
    });

    test(
        'prioritizeSources siempre antepone Latino sobre Subtitulado y conserva velocidad interna',
        () {
      const sources = [
        StreamSource(
          url: 'https://cdn.example/sub_fast.m3u8',
          quality: 'HD · Subtitulado',
          server: 'vidhide',
        ),
        StreamSource(
          url: 'https://cdn.example/esp.m3u8',
          quality: 'HD · Español',
          server: 'streamwish',
        ),
        StreamSource(
          url: 'https://cdn.example/lat_fast.m3u8',
          quality: 'HD · Latino',
          server: 'streamwish',
        ),
        StreamSource(
          url: 'https://cdn.example/lat_backup.m3u8',
          quality: 'HD · Latino',
          server: 'vidhide',
        ),
        StreamSource(
          url: 'http://127.0.0.1:9999/offline.mp4',
          quality: 'Sin conexión',
          server: 'offline',
        ),
      ];

      final ordered = AudioLanguagePriority.prioritizeSources(sources);
      expect(
        ordered.map((s) => s.url).toList(),
        [
          'http://127.0.0.1:9999/offline.mp4',
          'https://cdn.example/lat_fast.m3u8',
          'https://cdn.example/lat_backup.m3u8',
          'https://cdn.example/esp.m3u8',
          'https://cdn.example/sub_fast.m3u8',
        ],
      );
    });

    test(
        'SeriesKaoService.groupEmbedsByLanguageTier nunca mezcla LAT y SUB en el mismo lote',
        () {
      const embeds = [
        DecryptedEmbed(
          language: 'SUB',
          server: 'vidhide',
          url: 'https://vidhide.example/sub1',
        ),
        DecryptedEmbed(
          language: 'LAT',
          server: 'streamwish',
          url: 'https://streamwish.example/lat1',
        ),
        DecryptedEmbed(
          language: 'ENG',
          server: 'streamwish',
          url: 'https://streamwish.example/eng1',
        ),
        DecryptedEmbed(
          language: 'ESP',
          server: 'vidhide',
          url: 'https://vidhide.example/esp1',
        ),
        DecryptedEmbed(
          language: 'LATINO',
          server: 'vidhide',
          url: 'https://vidhide.example/lat2',
        ),
      ];

      final tiers = SeriesKaoService.groupEmbedsByLanguageTier(embeds);
      expect(tiers.length, 3);
      // Nivel 0: SOLO Latino (jamás mezclado con SUB/ENG)
      expect(tiers[0].every((e) => e.langLabel == 'Latino'), isTrue);
      expect(tiers[0].length, 2);
      // Nivel 1: SOLO Español
      expect(tiers[1].every((e) => e.langLabel == 'Español'), isTrue);
      expect(tiers[1].length, 1);
      // Nivel 2: SOLO Subtitulado / Inglés
      expect(tiers[2].every((e) => e.langLabel == 'Subtitulado'), isTrue);
      expect(tiers[2].length, 2);

      // Si el usuario pidió Subtitulado, ese nivel va primero
      final subFirst = SeriesKaoService.groupEmbedsByLanguageTier(
        embeds,
        desiredLang: 'sub',
      );
      expect(subFirst.first.every((e) => e.langLabel == 'Subtitulado'), isTrue);
    });

    test('CuevanaPoseidonService.poseidonLanguageOrder prioriza Latino por defecto',
        () {
      expect(
        CuevanaPoseidonService.poseidonLanguageOrder(),
        const [
          ('latino', 'Latino'),
          ('spanish', 'Español'),
          ('english', 'Subtitulado'),
        ],
      );
      expect(
        CuevanaPoseidonService.poseidonLanguageOrder(desiredLang: 'sub'),
        const [
          ('english', 'Subtitulado'),
          ('latino', 'Latino'),
          ('spanish', 'Español'),
        ],
      );
    });

    test('PelisflixService preserva idioma en template base64 (pelisflix1.gold)',
        () {
      const goldHtml = '''
<ul class="optnslst trsrcbx">
  <li><div data-url="aHR0cHM6Ly9udXBsb2FkLm15L3dhdGNoL2xhdGlubzE=" class="Button sgty">
    <span class="nmopt">01</span><span>LATINO<span>HD • Principal</span></span>
  </div></li>
</ul>
<ul class="optnslst trsrcbx">
  <li><div data-url="aHR0cHM6Ly9udXBsb2FkLm15L3dhdGNoL3N1YjE=" class="Button sgty">
    <span class="nmopt">01</span><span>SUBTITULADO<span>HD • Nuuuppp</span></span>
  </div></li>
</ul>
''';
      final labeled = PelisflixService.labeledPlayerUrlsFromHtml(goldHtml);
      expect(labeled.length, 2);
      expect(labeled[0].url, 'https://nupload.my/watch/latino1');
      expect(labeled[0].lang, 'Latino');
      expect(labeled[1].url, 'https://nupload.my/watch/sub1');
      expect(labeled[1].lang, 'Subtitulado');
    });

    test('PelisflixService preserva idioma y desenvuelve VOE en pelisflix.bio',
        () {
      const bioHtml = '''
<select id="player-language" data-player-language>
  <option value="0" selected>Latino</option>
  <option value="2">Subtitulado</option>
</select>
<select id="player-source" data-player-source>
  <option value="https://nupload.my/watch/lat_ok" data-language="0" selected>Opción 1</option>
  <option value="https://nupload.my/iframe/?url=https%3A%2F%2Fvoe.sx%2Fe%2Fvxlobuzwso8h" data-language="0">Opción 2</option>
  <option value="https://nupload.my/watch/sub_only" data-language="2" hidden disabled>Opción 1</option>
</select>
''';
      final labeled = PelisflixService.labeledPlayerUrlsFromHtml(bioHtml);
      expect(
        labeled,
        containsAllInOrder([
          (url: 'https://nupload.my/watch/lat_ok', lang: 'Latino'),
          (url: 'https://voe.sx/e/vxlobuzwso8h', lang: 'Latino'),
          (url: 'https://nupload.my/watch/sub_only', lang: 'Subtitulado'),
        ]),
      );
    });

    test('PelisflixService.nuploadHeadersFor incluye Referer y Origin de nupload.my',
        () {
      final hdrs = PelisflixService.nuploadHeadersFor(
        'https://nupload.my/watch/J93jz3S0Pnp1Fpn5L0ZuorEcalZRtYRMvIxlmTLGtNSSn4',
      );
      expect(hdrs['Referer'], 'https://nupload.my/');
      expect(hdrs['Origin'], 'https://nupload.my');
      expect(hdrs['User-Agent'], isNotEmpty);
    });

    test('PelisflixService.parseItemsFromHtml soporta tarjetas <article> de pelisflix.bio',
        () {
      const bioSearchHtml = '''
<article class="card">
  <a class="poster" href="https://pelisflix.bio/pelicula/la-nueva-focker/">
    <img src="//s.pelisflix.bio/p/v2/w1/focker.webp" alt="Ahora los suegros son ellos">
  </a>
  <h3><a href="https://pelisflix.bio/pelicula/la-nueva-focker/">Ahora los suegros son ellos</a></h3>
  <div class="card-meta"><span>2026 · </span><span>Película</span></div>
</article>
''';
      final items = PelisflixService().parseItemsFromHtml(bioSearchHtml);
      expect(items.length, 1);
      expect(items.first.slug, 'la-nueva-focker');
      expect(items.first.title, 'Ahora los suegros son ellos');
      expect(items.first.year, '2026');
      expect(items.first.poster, 'https://s.pelisflix.bio/p/v2/w1/focker.webp');
    });

    test('VodCatalogService.extractPlainMovieSlug extrae el slug limpio', () {
      expect(
        VodCatalogService.extractPlainMovieSlug('movies/1400336/la-nueva-focker'),
        'la-nueva-focker',
      );
      expect(
        VodCatalogService.extractPlainMovieSlug('ahora-los-suegros-son-ellos'),
        'ahora-los-suegros-son-ellos',
      );
      expect(VodCatalogService.extractPlainMovieSlug('movies/1400336'), '');
    });

    test('RemoteCatalogService aplica vodOverrides (cine, series, anime y episodio) y hostHeaderRules sin OTA',
        () {
      RemoteCatalogService.clearRemoteOverridesForTest();
      RemoteCatalogService.applyVodHealthMap({
        'hostHeaderRules': {
          'ibra.lat': {
            'Referer': 'https://nupload.my/',
            'Origin': 'https://nupload.my',
          },
        },
        'vodOverrides': {
          'ahora los suegros son ellos': {
            'preferredProvider': 'pelisflix',
            'preferredSlug': 'ahora-los-suegros-son-ellos',
            'disableAutoSubtitles': true,
          },
          'solo leveling:1x3': {
            'preferredProvider': 'jkanime',
            'preferredSlug': 'solo-leveling',
            'pinnedSources': [
              {
                'url': 'https://sv5.ibra.lat/hls/ep3.m3u8',
                'quality': 'Latino HD · Principal',
                'server': 'direct',
              },
            ],
          },
          'stranger things': {
            'preferredProvider': 'serieskao',
          },
        },
      });

      final movieRule = RemoteCatalogService.instance.vodOverrideFor(
        title: 'Ahora los suegros son ellos',
      );
      expect(movieRule, isNotNull);
      expect(movieRule!.preferredProvider, 'pelisflix');
      expect(movieRule.disableAutoSubtitles, isTrue);

      final epRule = RemoteCatalogService.instance.vodOverrideFor(
        title: 'Solo Leveling',
        season: 1,
        episode: 3,
      );
      expect(epRule, isNotNull);
      expect(epRule!.preferredProvider, 'jkanime');
      expect(epRule.pinnedSources.length, 1);

      final seriesRule = RemoteCatalogService.instance.vodOverrideFor(
        title: 'Stranger Things',
        season: 5,
        episode: 2,
      );
      expect(seriesRule, isNotNull);
      expect(seriesRule!.preferredProvider, 'serieskao');

      final enriched = RemoteCatalogService.instance.applyRemoteRulesToSources(
        epRule.pinnedSources,
      );
      expect(enriched.first.headers['Referer'], 'https://nupload.my/');
      expect(enriched.first.headers['Origin'], 'https://nupload.my');

      RemoteCatalogService.clearRemoteOverridesForTest();
    });
  });
}
