import 'package:dearth_app/app/app.dart';
import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/app/reminders.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/device_start.dart';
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
}
