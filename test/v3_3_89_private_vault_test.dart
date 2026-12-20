import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/constants/app_info.dart';
import 'package:tubotv/services/adult_catalog_service.dart';
import 'package:tubotv/services/profile_service.dart';

void main() {
  group('Bóveda Privada — AdultCatalogService (Eporner + XVideos)', () {
    test('parseEpornerSearchJson extrae metadata, calidad 4K/HD y paginación',
        () {
      const sampleJson = '''
{
  "count": 2,
  "start": 0,
  "per_page": 30,
  "page": 1,
  "current_page": 1,
  "total_count": 4622353,
  "total_pages": 154079,
  "videos": [
    {
      "id": "bnrfsM2svIP",
      "title": "Latina 4K Session &amp; More",
      "keywords": "latina, 4k, 60fps",
      "views": 225782,
      "rate": "4.58",
      "length_min": "35:49",
      "embed": "https://www.eporner.com/embed/bnrfsM2svIP/",
      "default_thumb": {
        "src": "https://static-ca-cdn.eporner.com/thumbs/test/9_360.jpg"
      }
    }
  ]
}
''';
      final page = AdultCatalogService.parseEpornerSearchJson(
        sampleJson,
        categoryLabel: 'Latina',
      );
      expect(page.totalEstimate, 4622353);
      expect(page.hasMore, isTrue);
      expect(page.videos.length, 1);
      final v = page.videos.first;
      expect(v.id, 'bnrfsM2svIP');
      expect(v.title, 'Latina 4K Session & More');
      expect(v.quality, '4K');
      expect(v.duration, '35:49');
      expect(v.viewsLabel, '226K vistas');
      expect(v.source, AdultSource.eporner);
    });

    test('decodeEpornerHash convierte hex32 en 4 bloques base36 correctamente',
        () {
      // 0000000a -> 'a', 00000024 -> '10', 00000001 -> '1', 00000000 -> '0'
      expect(
        AdultCatalogService.decodeEpornerHash(
            '0000000a000000240000000100000000'),
        'a1010',
      );
      expect(AdultCatalogService.decodeEpornerHash('short'), '');
    });

    test('parseEpornerXhrStreams ordena HLS primero y MP4 de mayor a menor', () {
      const xhr = '''
{
  "sources": {
    "mp4": {
      "360p": {"src": "https://cdn.eporner.com/v360.mp4"},
      "1080p HD": {"src": "https://cdn.eporner.com/v1080.mp4"},
      "720p HD": {"src": "https://cdn.eporner.com/v720.mp4"}
    },
    "hls": {
      "auto": {"src": "https://cdn.eporner.com/master.m3u8"}
    }
  }
}
''';
      final sources = AdultCatalogService.parseEpornerXhrStreams(xhr);
      expect(sources.length, 4);
      expect(sources[0].url, contains('master.m3u8'));
      expect(sources[1].quality, '1080p HD');
      expect(sources[2].quality, '720p HD');
      expect(sources[3].quality, '360p');
    });

    test('parseXVideosHtml extrae título decodificado, thumb, duración y HD',
        () {
      const html = '''
<div id="video_olvetdo4340" data-id="88546690" class="thumb-block">
  <div class="thumb"><a href="/video.olvetdo4340/ejemplo_latino">
    <img src="blank.gif" data-src="https://thumb-cdn77.xvideos-cdn.com/abc/xv_30_t.jpg" />
    <span class="video-hd-mark">1440p</span>
  </a></div>
  <div class="thumb-under">
    <p class="title"><a href="/video.olvetdo4340/ejemplo_latino" title="T&iacute;tulo Espa&ntilde;ol &amp; HD">T&iacute;tulo</a></p>
    <span class="duration">11 min</span>
  </div>
</div>
''';
      final page = AdultCatalogService.parseXVideosHtml(html);
      expect(page.videos.length, 1);
      final v = page.videos.first;
      expect(v.id, 'olvetdo4340');
      expect(v.title, 'Título Español & HD');
      expect(v.duration, '11 min');
      expect(v.quality, '1440P');
      expect(v.source, AdultSource.xvideos);
    });

    test('parseXVideosWatchHtml extrae HLS, MP4 HD y MP4 SD reales', () {
      const watchHtml = '''
html5player.setVideoHLS('https://hls-cdn77.xvideos-cdn.com/test/hls.m3u8');
html5player.setVideoUrlHigh('https://mp4-cdn77.xvideos-cdn.com/test/high.mp4');
html5player.setVideoUrlLow('https://mp4-cdn77.xvideos-cdn.com/test/low.mp4');
''';
      final sources = AdultCatalogService.parseXVideosWatchHtml(watchHtml);
      expect(sources.length, 3);
      expect(sources[0].url, endsWith('hls.m3u8'));
      expect(sources[1].url, endsWith('high.mp4'));
      expect(sources[2].url, endsWith('low.mp4'));
    });

    test('catálogo tiene más de 60 categorías sin IDs duplicados', () {
      final cats = AdultCatalogService.categories;
      expect(cats.length, greaterThanOrEqualTo(60));
      final ids = cats.map((c) => c.id).toSet();
      expect(ids.length, cats.length);
    });
  });

  group('Privacidad y Perfil Niños — Bóveda Privada', () {
    test('whatsNewHighlights nunca expone menciones de contenido adulto/XXX',
        () {
      for (final note in AppInfo.whatsNewHighlights) {
        final lower = note.toLowerCase();
        expect(lower, isNot(contains('pornhub')));
        expect(lower, isNot(contains('zona xxx')));
        expect(lower, isNot(contains('pornograf')));
      }
    });

    test('ProfileService protege PIN de bóveda y bloquea verificación en Niños',
        () async {
      SharedPreferences.setMockInitialValues({});
      final ps = ProfileService.instance;
      await ps.load(force: true);
      await ps.switchProfile('main');
      expect(ps.isKidsMode, isFalse);

      expect(await ps.setPrivateVaultPin('2580'), isTrue);
      expect(ps.hasPrivateVaultPin, isTrue);
      expect(ps.verifyPrivateVaultPin('2580'), isTrue);
      expect(ps.verifyPrivateVaultPin('0000'), isFalse);

      // En Modo Niños jamás se puede validar el PIN ni cambiarlo.
      await ps.switchProfile('kids');
      expect(ps.isKidsMode, isTrue);
      expect(ps.verifyPrivateVaultPin('2580'), isFalse);
      expect(await ps.setPrivateVaultPin('1111'), isFalse);

      // Volver a main para no contaminar otros tests.
      await ps.switchProfile('main');
      expect(await ps.clearPrivateVaultPin('2580'), isTrue);
    });
  });
}
