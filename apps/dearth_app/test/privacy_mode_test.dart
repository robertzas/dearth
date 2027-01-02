import 'dart:io';
import 'dart:ui' show Size;

import 'package:dearth_app/app/app.dart';
import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/reminders.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/calendar.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/device_start.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/doorbell/doorbell.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// Privacy mode (SPEC FR-DSP-01, §10.12): photos and clock only until a
/// grown-up enters their PIN. Reminders, doorbells and remote sleep/keep-awake
/// must not leak or replace the private frame.
void main() {
  testWidgets('FR-DSP-01: reminders are suppressed (no banner, no chime) while private and count as shown', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await AppHarness.demo(tester, sound: sound);
    h.container.read(displayProvider.notifier).enterPrivacy();
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    expect(byId('screensaver'), findsOneWidget);

    final time = h.container.read(householdTimeProvider);
    final now = time.nowMs() ~/ 60000 * 60000;
    await h.write((w) => [
          w.op('events', 'ev-piano', {
            'title': 'Piano',
            'source_id': Ids.familyCalendar,
            'start_ms': now + 10 * 60000,
            'end_ms': now + 40 * 60000,
            'profile_ids': ['p-ava'],
            'reminders': [10],
          }),
        ]);
    await h.settle();
    expect(byId('reminder.banner'), findsNothing, reason: 'privacy hides calendar details above the private frame');
    expect(h.container.read(reminderProvider), isEmpty);
    expect(sound.played.where((p) => p.$1 == Sfx.reminder), isEmpty, reason: 'no chime leaks a calendar reminder');
    expect(await tester.runAsync(() => h.db.kvGet('reminders.fired')), contains('ev-piano@${now + 10 * 60000}@10'));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-DSP-01: a banner already up disappears on entering privacy and returns only after exit', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    final time = h.container.read(householdTimeProvider);
    final now = time.nowMs() ~/ 60000 * 60000;
    await h.write((w) => [
          w.op('events', 'ev-swim', {
            'title': 'Swim',
            'source_id': Ids.familyCalendar,
            'start_ms': now + 10 * 60000,
            'end_ms': now + 40 * 60000,
            'reminders': [10],
          }),
        ]);
    await h.settle();
    expect(byId('reminder.banner'), findsOneWidget);
    h.container.read(displayProvider.notifier).enterPrivacy();
    await h.settle();
    expect(byId('reminder.banner'), findsNothing);
    h.container.read(displayProvider.notifier).exitPrivacy();
    await h.settle();
    expect(byId('reminder.banner'), findsOneWidget, reason: 'queued until the PIN exit');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-DSP-01 / FR-HA-03: a doorbell is held (no camera, name or chime) until privacy is exited', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final asked = <String>[];
    final h = await AppHarness.demo(tester, sound: sound, overrides: [
      cameraFrameFetchProvider.overrideWithValue((camera, width) async {
        asked.add(camera);
        throw StateError('offline');
      }),
    ]);
    h.container.read(displayProvider.notifier).enterPrivacy();
    await h.settle();
    final doorbell = h.container.read(doorbellProvider.notifier);
    doorbell.receive({'id': 'r1', 'name': 'Front Door', 'camera': 'camera.front'});
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy, reason: 'a ring never wakes the app under privacy');
    expect(byId('doorbell.popup'), findsNothing);
    expect(byId('doorbell.camera'), findsNothing);
    expect(find.text('Front Door'), findsNothing);
    expect(asked, isEmpty, reason: 'no camera frame is requested while hidden');
    expect(sound.played.where((p) => p.$1 == Sfx.doorbell), isEmpty);
    expect(h.container.read(doorbellProvider)?.id, 'r1', reason: 'the ring is queued');

    h.container.read(displayProvider.notifier).exitPrivacy();
    await h.settle(10);
    expect(byId('doorbell.popup'), findsOneWidget);
    expect(labelOf(tester, 'doorbell.title'), 'Front Door');
    expect(sound.played.where((p) => p.$1 == Sfx.doorbell).length, 1, reason: 'chimes once when shown after exit');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-DSP-01: remote sleep, wake and keep-awake keep the privacy frame until exitPrivacy', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, overrides: [commandHandlerProvider.overrideWith(appCommandHandler)]);
    final display = h.container.read(displayProvider.notifier);
    display.enterPrivacy();
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);

    final slept = await h.container.read(commandHandlerProvider)('sleep', {});
    await h.settle();
    expect(slept['mode'], 'privacy', reason: 'the remote command reports the real mode');
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    expect(h.container.read(displayProvider).privacy, isTrue);
    expect(byId('ss.clock'), findsOneWidget);

    final woke = await h.container.read(commandHandlerProvider)('wake', {});
    await h.settle();
    expect(woke['mode'], 'privacy');
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);

    display.keepAwakeFor(const Duration(minutes: 20));
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy, reason: 'cook mode cannot wake the app under privacy');
    expect(h.container.read(displayProvider).privacy, isTrue);
    expect(h.container.read(displayProvider).keepAwakeUntilMs, greaterThan(h.container.read(appClockProvider).nowMs()));

    display.startScreensaver();
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy, reason: 'the normal photo frame never replaces privacy');

    display.exitPrivacy();
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.active);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-DSP-01: privacy persists across reload/restart until exitPrivacy, and the exit still asks for the PIN', (tester) async {
    final handle = tester.ensureSemantics();
    var h = await AppHarness.demo(tester);
    final adult = await tester.runAsync(() => (h.db.select(h.db.profiles)..where((p) => p.role.equals(ProfileRole.adult))).get());
    await h.write((w) => [w.op('profiles', adult!.first.id, {'pin_hash': hashPin('2468', iterations: 1000)})]);
    h.container.read(displayProvider.notifier).enterPrivacy();
    await h.settle();
    expect(await tester.runAsync(() => h.db.kvGet(StartKeys.privacy)), 'true');

    final db = h.db;
    await h.shutdown();
    // A reload/new tab/reboot builds a fresh container over the same local DB.
    h = await AppHarness.boot(tester, db: db, overrides: [
      initialSessionProvider.overrideWithValue(const Session(mode: SessionMode.demo, admin: true, deviceName: 'This display')),
    ]);
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy, reason: 'reload must not reveal the family UI');
    expect(h.container.read(displayProvider).privacy, isTrue);
    expect(byId('screensaver'), findsOneWidget);
    expect(byId('ss.clock'), findsOneWidget);

    // Long-press on the private frame asks for the grown-up PIN and does not clear privacy.
    await tester.longPress(byId('screensaver'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    expect(h.container.read(displayProvider).privacy, isTrue);
    expect(await tester.runAsync(() => db.kvGet(StartKeys.privacy)), 'true');
    await h.shutdown();

    // exitPrivacy (called by the UI only after the PIN check) clears the stored request.
    h = await AppHarness.boot(tester, db: db, overrides: [
      initialSessionProvider.overrideWithValue(const Session(mode: SessionMode.demo, admin: true, deviceName: 'This display')),
    ]);
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    h.container.read(displayProvider.notifier).exitPrivacy();
    await h.settle();
    expect(await tester.runAsync(() => db.kvGet(StartKeys.privacy)), isNull);
    await h.shutdown();
    h = await AppHarness.boot(tester, db: db, overrides: [
      initialSessionProvider.overrideWithValue(const Session(mode: SessionMode.demo, admin: true, deviceName: 'This display')),
    ]);
    await h.settle();
    expect(h.container.read(displayProvider).privacy, isFalse, reason: 'the next reload is normal only after the PIN exit');
    await h.shutdown();
    handle.dispose();
  });
  testWidgets('FR-DSP-01: the night clock hides tomorrow’s event while private', (tester) async {
    final handle = tester.ensureSemantics();
    final night = AppHarness.defaultNow.add(const Duration(hours: 13));
    final h = await AppHarness.boot(tester, now: night);
    await h.settle();
    await tester.tap(byId('onboarding.demo'));
    await h.settle(30);
    final time = h.container.read(householdTimeProvider);
    final tomorrow = time.today().addDays(1);
    final start = time.msAt(tomorrow, 9);
    await h.write((w) => [
          w.op('events', 'ev-tomorrow', {
            'title': 'Swim lesson',
            'source_id': Ids.familyCalendar,
            'start_ms': start,
            'end_ms': start + 60 * 60000,
            'profile_ids': ['p-ava'],
          }),
        ]);
    await h.settle();
    final controller = h.container.read(displayProvider.notifier);
    controller.state = controller.state.copyWith(mode: DisplayMode.night, privacy: false);
    await h.settle();
    expect(byId('nightclock'), findsOneWidget);
    expect(find.textContaining('Swim lesson'), findsOneWidget, reason: 'the ordinary night clock shows the next event');

    controller.enterPrivacy();
    await h.settle();
    final display = h.container.read(displayProvider);
    expect(display.mode, DisplayMode.night, reason: '21:30 is inside the default 21:00–06:30 night schedule');
    expect(display.privacy, isTrue);
    expect(byId('nightclock'), findsOneWidget);
    expect(find.textContaining('Swim lesson'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-DSP-01: Night starting while privacy is already on keeps tomorrow’s event hidden', (tester) async {
    final handle = tester.ensureSemantics();
    var night = false;
    final h = await AppHarness.demo(tester, e2e: false, overrides: [
      isNightTimeProvider.overrideWith((ref) => night),
    ]);
    final time = h.container.read(householdTimeProvider);
    final tomorrow = time.today().addDays(1);
    final start = time.msAt(tomorrow, 9);
    await h.write((w) => [
          w.op('events', 'ev-tomorrow', {
            'title': 'Swim lesson',
            'source_id': Ids.familyCalendar,
            'start_ms': start,
            'end_ms': start + 60 * 60000,
            'profile_ids': ['p-ava'],
          }),
        ]);
    h.container.read(displayProvider.notifier).enterPrivacy();
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    expect(byId('screensaver'), findsOneWidget);

    night = true;
    h.container.invalidate(isNightTimeProvider);
    await h.settle();
    final display = h.container.read(displayProvider);
    expect(display.mode, DisplayMode.night);
    expect(display.privacy, isTrue);
    expect(byId('nightclock'), findsOneWidget);
    expect(find.textContaining('Swim lesson'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-11: the night clock’s tomorrow event respects the profile filter', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    final time = h.container.read(householdTimeProvider);
    final tomorrow = time.today().addDays(1);
    final start = time.msAt(tomorrow, 9);
    await h.write((w) => [
          w.op('events', 'ev-tomorrow', {
            'title': 'Swim lesson',
            'source_id': Ids.familyCalendar,
            'start_ms': start,
            'end_ms': start + 60 * 60000,
            'profile_ids': ['p-ava'],
          }),
        ]);
    final controller = h.container.read(displayProvider.notifier);
    controller.state = controller.state.copyWith(mode: DisplayMode.night, privacy: false);
    await tester.runAsync(() => setCalendarFilter(h.db, {'p-mom'}));
    await h.settle();
    expect(byId('nightclock'), findsOneWidget);
    expect(find.textContaining('Swim lesson'), findsNothing, reason: 'Ava isn’t in the device’s profile filter');

    await tester.runAsync(() => setCalendarFilter(h.db, {'p-ava'}));
    await h.settle();
    expect(find.textContaining('Swim lesson'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-DSP-01 / SPEC §9.3: entering privacy from Settings locks grown-up mode, so leaving asks for a PIN', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await h.settle();
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();
    expect(h.container.read(grownUpOpenProvider), isTrue, reason: 'Settings is unlocked first');

    h.container.read(routerProvider).go('/settings/screensaver');
    await h.settle();
    await tester.ensureVisible(byId('device.privacy'));
    await h.settle();
    await tester.tap(byId('device.privacy'));
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    expect(h.container.read(displayProvider).privacy, isTrue);
    expect(h.container.read(grownUpOpenProvider), isFalse, reason: 'the cached unlock is cleared on entering privacy');

    await tester.longPress(byId('screensaver'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    expect(byId('pin.dots'), findsOneWidget);
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy, reason: 'the frame stays private until the PIN');
    expect(h.container.read(displayProvider).privacy, isTrue);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-DSP-01 / SPEC §9.3: entering privacy from the kiosk menu also locks grown-up mode', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await h.settle();
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();

    final g = await tester.startGesture(tester.getCenter(byId('kiosk.clock')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle(30);
    expect(byId('kiosk.sheet'), findsOneWidget);
    await tester.tap(byId('kiosk.privacy'));
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    expect(h.container.read(grownUpOpenProvider), isFalse, reason: 'the kiosk unlock is cleared on entering privacy');

    await tester.longPress(byId('screensaver'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-DSP-01 / SEC: an admin unlock is not extended by taps in privacy and leaving needs a fresh PIN after the clock advances', (tester) async {
    stderr.writeln('DBG p start');
    final handle = tester.ensureSemantics();
    final clock = _TestClock(AppHarness.defaultNow);
    final h = await AppHarness.demo(tester, overrides: [appClockProvider.overrideWithValue(clock)]);
    stderr.writeln('DBG p demo');
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await h.settle();
    stderr.writeln('DBG p write');
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();
    stderr.writeln('DBG p unlock1');
    expect(h.container.read(grownUpProvider).proof, isNull, reason: 'an admin/Solo/Toybox unlock is proofless');

    h.container.read(routerProvider).go('/settings/screensaver');
    await h.settle();
    await tester.ensureVisible(byId('device.privacy'));
    await h.settle();
    await tester.tap(byId('device.privacy'));
    await h.settle();
    stderr.writeln('DBG p privacy');
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    expect(h.container.read(grownUpOpenProvider), isFalse, reason: 'entering privacy clears the cached unlock');

    // Even an unlock that raced into privacy must not be extended by a tap:
    // this is the proofless path where pointer-down used to refresh untilMs.
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();
    stderr.writeln('DBG p unlock2');
    final racedUntil = h.container.read(grownUpProvider).untilMs;
    expect(racedUntil, greaterThan(clock.nowMs()));
    clock.t = clock.t.add(const Duration(seconds: 60));
    await tester.tapAt(const Offset(960, 540));
    await h.settle();
    stderr.writeln('DBG p tap');
    expect(h.container.read(grownUpOpenProvider), isFalse);
    expect(h.container.read(grownUpProvider).untilMs, lessThanOrEqualTo(racedUntil), reason: 'a tap in privacy never extends an unlock');
    expect(h.container.read(grownUpProvider).untilMs, 0, reason: 'privacy locks instead of extending');
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);

    // Past the old two-minute window, leaving still asks for the PIN.
    clock.t = clock.t.add(const Duration(minutes: 3));
    await tester.longPress(byId('screensaver'));
    await h.settle();
    stderr.writeln('DBG p longpress');
    expect(byId('grownup.sheet'), findsOneWidget);
    expect(byId('pin.dots'), findsOneWidget);
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    for (final d in '2468'.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    stderr.writeln('DBG p keys');
    await tester.tap(byId('pin.key.ok'));
    await h.settle(10);
    stderr.writeln('DBG p ok');
    expect(byId('grownup.sheet'), findsNothing);
    expect(h.container.read(displayProvider).mode, DisplayMode.active);
    expect(h.container.read(displayProvider).privacy, isFalse);
    await h.shutdown();
    stderr.writeln('DBG p shutdown');
    handle.dispose();
    stderr.writeln('DBG p done');
  }, timeout: const Timeout(Duration(seconds: 40)));
  testWidgets('UX-15/L2: a phone holds the compact clock to open the kiosk menu and enter Privacy mode', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, size: const Size(390, 844));
    await h.settle();
    expect(byId('home.clock'), findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(byId('home.clock')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 100));
    await gesture.up();
    await h.settle(15);
    expect(byId('kiosk.sheet'), findsOneWidget);
    expect(byId('kiosk.privacy'), findsOneWidget);
    await tester.ensureVisible(byId('kiosk.privacy'));
    await tester.tap(byId('kiosk.privacy'));
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.privacy);
    await h.shutdown();
    handle.dispose();
  });

}

class _TestClock extends AppClock {
  _TestClock(this.t) : super(startAt: t);
  DateTime t;

  @override
  DateTime now() => t;
}
