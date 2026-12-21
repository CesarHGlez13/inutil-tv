import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tubotv/models/models.dart';
import 'package:tubotv/screens/parental_control_screen.dart';
import 'package:tubotv/services/profile_service.dart';
import 'package:tubotv/widgets/parental_lock_overlay.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ProfileService.instance.resetForTest();
    await ProfileService.instance.load(force: true);
  });

  group('Control Parental Blindado — ProfileService & Políticas', () {
    test('presets de madurez, bloqueo granular por apartado y serialización JSON',
        () async {
      final svc = ProfileService.instance;
      await svc.setPin('2468');

      // Aplicar preset Pequeños (0–7) al perfil Niños
      final updated = await svc.updateProfilePolicy(
        'kids',
        ParentalProfilePolicy.littleKids(),
        pin: '2468',
      );
      expect(updated, isTrue);
      await svc.switchProfile('kids');

      expect(svc.activePolicy.maturity, ParentalMaturityTier.littleKids);
      expect(svc.isSectionAllowed(AppSection.liveTv), isFalse);
      expect(svc.isSectionAllowed(AppSection.search), isFalse);
      expect(svc.isSectionAllowed(AppSection.arcade), isFalse);
      expect(svc.isSectionAllowed(AppSection.watchParty), isFalse);
      expect(svc.isSectionAllowed(AppSection.movies), isTrue);
      expect(svc.requiresPinForSettings, isTrue);
      expect(svc.canEditDownloads, isFalse);

      // Persistencia: al recargar desde SharedPreferences se conservan todas las reglas
      svc.resetForTest();
      await svc.load(force: true);
      expect(svc.activeProfile.id, 'kids');
      expect(svc.activePolicy.maturity, ParentalMaturityTier.littleKids);
      expect(svc.isSectionAllowed(AppSection.arcade), isFalse);
      expect(svc.activePolicy.dailyLimitMinutes, 60);
    });

    test('nivel Juvenil (13+) bloquea contenido explícito y permite PG-13/general',
        () async {
      final svc = ProfileService.instance;
      await svc.setPin('1357');
      await svc.addProfile(
        name: 'Adolescente',
        policy: ParentalProfilePolicy.teen(),
        pin: '1357',
      );
      final teen = svc.profiles.last;
      await svc.switchProfile(teen.id);

      expect(svc.isKidsMode, isFalse);
      expect(svc.isRestrictedProfile, isTrue);

      const explicitMovie = VodItem(
        id: 'exp_1',
        title: 'Película Erótica +18',
        poster: '',
        year: '2025',
        rating: '18+',
        genre: 'Adulto / Erótico',
        overview: 'Solo adultos',
        isSeries: false,
      );
      const teenAction = VodItem(
        id: 'act_1',
        title: 'Spider-Man: No Way Home',
        poster: '',
        year: '2021',
        rating: 'PG-13',
        genre: 'Acción · Aventura · Ciencia Ficción',
        overview: 'Multiverso de superhéroes',
        isSeries: false,
      );
      const nsfwChannel = Channel(
        id: 'ch_nsfw',
        name: 'Canal Adultos XXX',
        logo: '',
        group: 'Adultos',
        country: 'US',
        nsfw: true,
        sources: [],
      );
      const sportsChannel = Channel(
        id: 'ch_esp',
        name: 'ESPN Deportes',
        logo: '',
        group: 'Deportes',
        country: 'MX',
        sources: [],
      );

      expect(svc.isVodAllowed(explicitMovie), isFalse);
      expect(svc.isVodAllowed(teenAction), isTrue);
      expect(svc.isChannelAllowed(nsfwChannel), isFalse);
      expect(svc.isChannelAllowed(sportsChannel), isTrue);
    });

    test('anti-bypass y anti-fuerza-bruta (5 fallos -> bloqueo 30s)', () async {
      final svc = ProfileService.instance;
      await svc.setPin('9876');
      await svc.switchProfile('kids');

      // No puede crear un perfil adulto nuevo para escapar sin PIN
      expect(
        await svc.addProfile(name: 'Escape', isKids: false, pin: '0000'),
        isFalse,
      );
      // No puede editar política sin PIN válido
      expect(
        await svc.updateProfilePolicy(
          'kids',
          ParentalProfilePolicy.unrestricted(),
          pin: '1111',
        ),
        isFalse,
      );

      // 3 fallos más (total 5) disparan el bloqueo anti-fuerza-bruta de 30s
      expect(svc.verifyPin('2222'), isFalse);
      expect(svc.verifyPin('3333'), isFalse);
      expect(svc.verifyPin('4444'), isFalse);
      expect(svc.isPinLockedOut, isTrue);
      expect(svc.pinLockoutSeconds, greaterThan(0));
      // Incluso el PIN real queda rechazado mientras dure el bloqueo
      expect(svc.verifyPin('9876'), isFalse);
    });

    test('dispositivo fijado en perfil infantil siempre arranca en ese perfil',
        () async {
      final svc = ProfileService.instance;
      await svc.setPin('5555');
      expect(
        await svc.setDeviceLockedProfile('kids', pin: '5555'),
        isTrue,
      );
      expect(svc.lockedDeviceProfileId, 'kids');

      // Incluso si el activo previo era 'main', al reiniciar/recargar la app
      // arranca forzosamente en 'kids'.
      svc.resetForTest();
      await svc.load(force: true);
      expect(svc.activeProfile.id, 'kids');
      expect(svc.lockedDeviceProfileId, 'kids');
    });

    test('límite diario de pantalla + bonificación + horario de descanso nocturno',
        () async {
      final svc = ProfileService.instance;
      await svc.setPin('1234');
      await svc.updateProfilePolicy(
        'kids',
        const ParentalProfilePolicy(
          maturity: ParentalMaturityTier.kids,
          dailyLimitMinutes: 30,
          bedtimeEnabled: true,
          bedtimeStartHour: 21,
          bedtimeEndHour: 7,
          blockSettings: true,
        ),
        pin: '1234',
      );
      await svc.switchProfile('kids');

      final afternoon = DateTime(2026, 12, 20, 15, 0);
      final lateNight = DateTime(2026, 12, 20, 22, 30);
      final earlyMorning = DateTime(2026, 12, 21, 3, 15);

      expect(svc.isBedtimeActive(now: afternoon), isFalse);
      expect(svc.isBedtimeActive(now: lateNight), isTrue);
      expect(svc.isBedtimeActive(now: earlyMorning), isTrue);
      expect(svc.isUsageLockedNow(now: lateNight), isTrue);

      // Papá desbloquea el descanso por hoy
      expect(
        await svc.unlockBedtimeForToday(pin: '1234', now: lateNight),
        isTrue,
      );
      expect(svc.isBedtimeActive(now: lateNight), isFalse);

      // Acumular 30 minutos de uso -> bloquea por límite diario
      await svc.recordForegroundSeconds(1800, now: afternoon);
      expect(svc.isTimeLimitReached(now: afternoon), isTrue);
      expect(svc.remainingMinutesToday(now: afternoon), 0);

      // Papá otorga +15 minutos extra con PIN -> desbloquea inmediatamente
      expect(
        await svc.grantExtraTimeMinutes(15, pin: '1234', now: afternoon),
        isTrue,
      );
      expect(svc.isTimeLimitReached(now: afternoon), isFalse);
      expect(svc.remainingMinutesToday(now: afternoon), 15);
    });
  });

  group('Control Parental Blindado — UI Widgets sin overflow', () {
    testWidgets('ParentalControlScreen y ParentalTimeLockOverlay renderizan en 360dp',
        (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: const ParentalControlScreen(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Control Parental'), findsOneWidget);
      expect(find.text('Nivel de edad y contenido'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Overlay de bloqueo por descanso / tiempo completado
      await ProfileService.instance.setPin('1234');
      await ProfileService.instance.updateProfilePolicy(
        'kids',
        const ParentalProfilePolicy(
          maturity: ParentalMaturityTier.kids,
          dailyLimitMinutes: 30,
        ),
        pin: '1234',
      );
      await ProfileService.instance.switchProfile('kids');
      await ProfileService.instance.recordForegroundSeconds(1800);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: const Scaffold(
            body: Stack(
              children: [
                ParentalTimeLockOverlay(),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Tiempo diario completado'), findsOneWidget);
      expect(find.text('Desbloquear (Papás)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
