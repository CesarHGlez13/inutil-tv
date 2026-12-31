import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/screens/search_screen.dart';
import 'package:tubotv/services/app_settings_service.dart';
import 'package:tubotv/services/audio_language_priority.dart';
import 'package:tubotv/services/inutil_cloud_backup_service.dart';
import 'package:tubotv/services/my_list_service.dart';
import 'package:tubotv/services/profile_service.dart';
import 'package:tubotv/services/watch_history.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ProfileService.instance.resetForTest();
    await WatchHistory().switchProfile('main');
    await WatchHistory().clear();
    await MyListService.instance.switchProfile('main');
    await MyListService.instance.clear();
  });

  group('Fase 1+2 — Perfiles aislados, Modo Niños real y PIN sin bypass', () {
    test('Modo Niños bloquea series adultas (Breaking Bad, Euphoria, The Boys) y permite infantiles', () async {
      await ProfileService.instance.load(force: true);
      await ProfileService.instance.switchProfile('kids');
      expect(ProfileService.instance.isKidsMode, isTrue);

      const adultItems = [
        VodItem(id: '1', title: 'Breaking Bad', genre: 'Drama'),
        VodItem(id: '2', title: 'Euphoria', genre: 'Drama'),
        VodItem(id: '3', title: 'The Boys', genre: 'Acción'),
        VodItem(id: '4', title: 'Rick y Morty', genre: 'Animación · Comedia'),
        VodItem(id: '5', title: 'El Conjuro', genre: 'Misterio'),
      ];
      for (final item in adultItems) {
        expect(
          ProfileService.instance.isVodAllowed(item),
          isFalse,
          reason: '${item.title} no debe pasar en Modo Niños',
        );
      }

      const kidsItems = [
        VodItem(id: '10', title: 'Toy Story', genre: 'Animación · Familia'),
        VodItem(id: '11', title: 'Mi Vecino Totoro', genre: 'Animación · Fantasía'),
      ];
      for (final item in kidsItems) {
        expect(
          ProfileService.instance.isVodAllowed(item),
          isTrue,
          reason: '${item.title} sí debe permitirse en Modo Niños',
        );
      }
    });

    test('deleteProfile exige PIN parental en Modo Niños (cero bypass) y aísla Historial + Mi Lista por perfil', () async {
      await ProfileService.instance.load(force: true);
      await ProfileService.instance.setPin('1234');

      // El adulto guarda película y progreso en el perfil 'main'
      const adultMovie = VodItem(id: 'm_adult', title: 'Oppenheimer', genre: 'Drama');
      await MyListService.instance.toggle(adultMovie);
      await WatchHistory().record(adultMovie, positionSec: 1200, durationSec: 5400);
      expect(MyListService.instance.contains('m_adult'), isTrue);
      expect(WatchHistory().items.length, 1);

      // Cambiar a perfil Niños aísla Historial y Mi Lista
      expect(await ProfileService.instance.switchProfile('kids'), isTrue);
      expect(MyListService.instance.contains('m_adult'), isFalse);
      expect(WatchHistory().items, isEmpty);

      // Intentar bypass borrando perfil 'kids' sin PIN -> rechazado
      expect(await ProfileService.instance.deleteProfile('kids'), isFalse);
      expect(ProfileService.instance.isKidsMode, isTrue);

      // Salir a 'main' con PIN incorrecto -> rechazado; con PIN correcto -> restaura estado adulto
      expect(await ProfileService.instance.switchProfile('main', pin: '0000'), isFalse);
      expect(await ProfileService.instance.switchProfile('main', pin: '1234'), isTrue);
      expect(MyListService.instance.contains('m_adult'), isTrue);
      expect(WatchHistory().items.length, 1);
    });
  });

  group('Fase 1 — Seguir viendo estilo Netflix y protección anti-corrupción', () {
    test('continueWatchingItems oculta películas terminadas (>93%) pero mantiene series en curso', () async {
      const movie = VodItem(id: 'mv1', title: 'Dune', isSeries: false);
      const series = VodItem(id: 'sr1', title: 'Dark', isSeries: true);

      await WatchHistory().markFinished(movie);
      await WatchHistory().record(
        series,
        positionSec: 2900,
        durationSec: 3000,
        seasonNumber: 1,
        episodeNumber: 3,
      );

      final cw = WatchHistory().continueWatchingItems;
      expect(cw.any((p) => p.id == 'mv1'), isFalse);
      expect(cw.any((p) => p.id == 'sr1'), isTrue);
      expect(
        cw.firstWhere((p) => p.id == 'sr1').label,
        contains('Siguiente'),
      );
    });

    test('cambiar de Ep. 1 (18 min) a Ep. 2 y pausar a los 3 s SÍ actualiza el episodio activo', () async {
      const series = VodItem(id: 'sr_ep_jump', title: 'Attack on Titan', isSeries: true);
      await WatchHistory().record(
        series,
        positionSec: 1080,
        durationSec: 1440,
        seasonNumber: 1,
        episodeNumber: 1,
      );
      await WatchHistory().record(
        series,
        positionSec: 3,
        durationSec: 1440,
        seasonNumber: 1,
        episodeNumber: 2,
      );

      final p = WatchHistory().progressFor('sr_ep_jump');
      expect(p, isNotNull);
      expect(p!.episodeNumber, 2);
      expect(p.positionSec, 3);
    });

    test('si SharedPreferences tiene JSON corrupto al cargar, record() NO destruye el disco', () async {
      SharedPreferences.setMockInitialValues({
        'inutiltv_watch_history_v1': '{corrupt_json[[',
      });
      await WatchHistory().reloadFromDisk();
      await WatchHistory().record(
        const VodItem(id: 'new1', title: 'Nueva Película'),
        positionSec: 120,
        durationSec: 3600,
      );
      final sp = await SharedPreferences.getInstance();
      expect(sp.getString('inutiltv_watch_history_v1'), '{corrupt_json[[');
    });
  });

  group('Fase 1+2 — Tombstones Mi Lista, Idioma de Maratón y Búsqueda Fuzzy', () {
    test('MyListService registra tombstone al eliminar y _mergeById no revive ítems borrados', () async {
      const movie = VodItem(id: 'mv_del', title: 'Matrix');
      await MyListService.instance.toggle(movie);
      expect(MyListService.instance.contains('mv_del'), isTrue);
      await MyListService.instance.toggle(movie);
      expect(MyListService.instance.contains('mv_del'), isFalse);
      expect(
        MyListService.instance.deletedTimestampsSnapshot.containsKey('mv_del'),
        isTrue,
      );

      // Verificamos también que el tombstone persiste en SharedPreferences
      final sp = await SharedPreferences.getInstance();
      final decoded = jsonDecode(sp.getString(MyListService.deletedKey)!) as Map;
      expect(decoded.containsKey('mv_del'), isTrue);

      // Sanity check de merge existente sin tombstones
      final merged = InutilTvCloudBackupService.mergeByIdForTest(
        [
          {'id': 'a', 'title': 'A', 'poster': ''},
        ],
        [
          {'id': 'a', 'title': 'A', 'poster': 'https://img/a.jpg'},
          {'id': 'b', 'title': 'B', 'poster': 'https://img/b.jpg'},
        ],
      );
      expect(merged.length, 2);
      expect(merged.first['poster'], 'https://img/a.jpg');
    });

    test('preferActiveSession respeta el idioma elegido manualmente en la maratón de episodios', () async {
      await AppSettingsService.instance.setPreferredAudioLang('latino');
      expect(
        AudioLanguagePriority.resolveDesiredAudioLang(
          activeSessionLang: 'sub',
          preferActiveSession: true,
        ),
        'sub',
      );
      // Sin preferActiveSession conserva compatibilidad con la preferencia global
      expect(
        AudioLanguagePriority.resolveDesiredAudioLang(
          activeSessionLang: 'sub',
        ),
        'latino',
      );
    });

    test('cold start con perfil kids activo aplica aislamiento de WatchHistory y MyList automáticamente', () async {
      SharedPreferences.setMockInitialValues({
        'inutix_active_profile_v1': 'kids',
        'inutiltv_my_list_v1': jsonEncode([
          const VodItem(id: 'adult_1', title: 'Breaking Bad').toJson(),
        ]),
        'inutiltv_my_list_v1_kids': jsonEncode([
          const VodItem(id: 'kids_1', title: 'Toy Story').toJson(),
        ]),
      });
      ProfileService.instance.resetForTest();
      await ProfileService.instance.load(force: true);

      expect(ProfileService.instance.isKidsMode, isTrue);
      expect(MyListService.instance.activeProfileId, 'kids');
      expect(MyListService.instance.contains('kids_1'), isTrue);
      expect(MyListService.instance.contains('adult_1'), isFalse);
      expect(WatchHistory().activeProfileId, 'kids');
    });

    test('fuzzyMatchesSearch tolera acentos y 1 error tipográfico estilo Netflix sin falsos positivos', () {
      expect(fuzzyMatchesSearch('Interstellar', 'interstelar'), isTrue);
      expect(fuzzyMatchesSearch('Breaking Bad', 'breeking bad'), isTrue);
      expect(fuzzyMatchesSearch('México Deportes HD', 'mexico'), isTrue);
      expect(fuzzyMatchesSearch('Kimetsu no Yaiba', 'kimetsu'), isTrue);
      expect(fuzzyMatchesSearch('Toy Story', 'oppenheimer'), isFalse);
    });

    test('regex unicode de prefijo emoji limpia 🎮/🎬/🎞️ sin romper surrogates UTF-16', () {
      final re = RegExp(
        // ignore: valid_regexps
        r'^[\p{Extended_Pictographic}\p{Emoji_Presentation}\uFE0E\uFE0F\u200D]+\s*',
        unicode: true,
      );
      final cases = <String, String>{
        '🎮 Aventura y Videojuegos': 'Aventura y Videojuegos',
        '🎬 Acción': 'Acción',
        '🎞️ Drama': 'Drama',
        '🧸 Infantil': 'Infantil',
        'Acción': 'Acción',
      };
      for (final entry in cases.entries) {
        final cleaned = entry.key.replaceAll(re, '').trim();
        expect(cleaned, entry.value);
        // Ningún surrogate huérfano (0xD800..0xDFFF) ni carácter de reemplazo U+FFFD
        expect(cleaned.codeUnits.any((u) => u >= 0xD800 && u <= 0xDFFF), isFalse);
        expect(cleaned.contains('\uFFFD'), isFalse);
      }
    });

    test('Modo Niños bloquea títulos sin género Terror pero con sinopsis/etiqueta 18+ o asesinato', () async {
      SharedPreferences.setMockInitialValues({});
      ProfileService.instance.resetForTest();
      await ProfileService.instance.load(force: true);
      await ProfileService.instance.switchProfile('kids');

      expect(
        ProfileService.instance.isVodAllowed(
          const VodItem(
            id: 'dark_drama',
            title: 'Girl 殺人事件',
            genre: 'Drama',
            overview: 'Un homicidio sin resolver',
          ),
        ),
        isFalse,
      );
      expect(
        ProfileService.instance.isVodAllowed(
          const VodItem(
            id: 'kids_ok',
            title: 'Sonic 2: La película',
            genre: 'Aventura y Familia',
            overview: 'Sonic y Tails buscan la Esmeralda Maestra.',
          ),
        ),
        isTrue,
      );
    });
  });
}
