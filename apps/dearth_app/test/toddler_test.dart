import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/app/toddler.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/doorbell/doorbell.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

void main() {
  testWidgets('SPEC §11.10: the sixth tap of a storm does not reach the control under the overlay', (tester) async {
    final handle = tester.ensureSemantics();
    var taps = 0;
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => Scaffold(
          body: Center(
            child: DButton(label: 'Tap me', id: 'test.tap', onPressed: () => taps++),
          ),
        ),
      ),
    ]);
    addTearDown(router.dispose);
    final h = await AppHarness.boot(tester, overrides: [
      routerProvider.overrideWithValue(router),
      tapStormEnabledProvider.overrideWithValue(true),
    ]);
    await h.settle();
    expect(byId('test.tap'), findsOneWidget);
    for (var i = 0; i < 6; i++) {
      await tester.tap(byId('test.tap'));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await h.settle();
    expect(byId('littlehands'), findsOneWidget);
    expect(taps, lessThanOrEqualTo(5), reason: 'the triggering sixth pointer is cancelled before the overlay covers the button');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §11.10: a tap storm shows the gentle overlay, blocks what is underneath, and offers the Toybox', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, overrides: [tapStormEnabledProvider.overrideWithValue(true)]);
    await h.settle();
    // Tap a harmless part of Home six times within a second.
    for (var i = 0; i < 6; i++) {
      await tester.tapAt(const Offset(600, 300));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await h.settle();
    expect(byId('littlehands'), findsOneWidget);
    // Underlying controls can't be reached while the overlay is up: neither
    // by pointers nor through screen-reader semantics.
    expect(find.semantics.byLabel(RegExp('Little hands detected')), findsWidgets);
    expect(find.semantics.byPredicate((n) => n.identifier == 'nav.home'), findsNothing, reason: 'the covered shell is excluded from semantics');
    await tester.tapAt(tester.getCenter(find.text('Little hands detected')));
    await h.settle();
    expect(byId('quickadd.sheet'), findsNothing);
    await tester.tap(byId('littlehands.dismiss'));
    await h.settle();
    expect(byId('littlehands'), findsNothing);
    expect(find.semantics.byPredicate((n) => n.identifier == 'nav.home'), findsOneWidget, reason: 'the shell is reachable again');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §9.3: toddler lock hides navigation and notifications and exits only through the grown-up corner', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/settings/screensaver');
    await h.settle();
    await tester.ensureVisible(byId('device.toddlerlock'));
    await h.settle();
    await tester.tap(byId('device.toddlerlock'));
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(byId('screen.toybox'), findsOneWidget, reason: 'toddler lock pins the display to the Toybox');
    expect(byId('nav.more'), findsNothing);
    expect(byId('nav.lock'), findsNothing);
    h.container.read(toastProvider).show('Should stay hidden');
    await h.settle();
    expect(byId('toast'), findsNothing, reason: 'notifications are suppressed');

    final glyph = byId('toybox.grownups');
    final g = await tester.startGesture(tester.getCenter(glyph));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isFalse);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §9.3: toddler lock suppresses reminder and doorbell wake/sound like privacy', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await AppHarness.demo(tester, sound: sound);
    final settings = h.container.read(deviceSettingsProvider);
    await h.write((w) => [
          w.op('devices', Session.demoDeviceId, {
            'settings': jsonEncode({...settings.settingsJson(), 'toddlerLock': true}),
          }),
        ]);
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(byId('screen.toybox'), findsOneWidget);

    final time = h.container.read(householdTimeProvider);
    final now = time.nowMs() ~/ 60000 * 60000;
    await h.write((w) => [
          w.op('events', 'ev-piano', {
            'title': 'Piano',
            'source_id': Ids.familyCalendar,
            'start_ms': now + 10 * 60000,
            'end_ms': now + 40 * 60000,
            'reminders': [10],
          }),
        ]);
    await h.settle();
    expect(byId('reminder.banner'), findsNothing);
    expect(sound.played.where((p) => p.$1 == Sfx.reminder), isEmpty, reason: 'toddler lock suppresses the reminder chime');
    expect(await tester.runAsync(() => h.db.kvGet('reminders.fired')), contains('ev-piano@${now + 10 * 60000}@10'));

    h.container.read(displayProvider.notifier).startScreensaver();
    await h.settle(5);
    expect(h.container.read(displayProvider).mode, DisplayMode.screensaver);
    final doorbell = h.container.read(doorbellProvider.notifier);
    doorbell.receive({'id': 'toddler-ring', 'name': 'Front Door'});
    await h.settle();
    expect(h.container.read(displayProvider).mode, DisplayMode.screensaver, reason: 'toddler lock does not wake the screen for a doorbell');
    expect(sound.played.where((p) => p.$1 == Sfx.doorbell), isEmpty, reason: 'toddler lock suppresses the doorbell chime');
    expect(byId('doorbell.popup'), findsNothing);
    expect(h.container.read(doorbellProvider)?.id, 'toddler-ring', reason: 'the ring is queued like privacy');

    await h.write((w) => [
          w.op('devices', Session.demoDeviceId, {
            'settings': jsonEncode({...settings.settingsJson(), 'toddlerLock': false}),
          }),
        ]);
    await h.settle();
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isFalse);
    expect(h.container.read(displayProvider).mode, DisplayMode.active);
    expect(byId('doorbell.popup'), findsOneWidget);
    expect(sound.played.where((p) => p.$1 == Sfx.doorbell).length, 1, reason: 'queued ring chimes once on exit');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §9.3: with an adult PIN set, a wrong PIN stays on the Toybox and the right PIN exits toddler lock', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await h.write((w) => [
          w.op('devices', Session.demoDeviceId, {
            'settings': jsonEncode({...const DeviceSettings().settingsJson(), 'toddlerLock': true}),
          }),
        ]);
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(byId('screen.toybox'), findsOneWidget);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/toybox');

    final glyph = byId('toybox.grownups');
    final g = await tester.startGesture(tester.getCenter(glyph));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    expect(byId('pin.dots'), findsOneWidget);

    Future<void> enter(String pin) async {
      for (final d in pin.split('')) {
        await tester.tap(byId('pin.key.$d'));
        await h.settle(1);
      }
      await tester.tap(byId('pin.key.ok'));
      await h.settle(10);
    }

    await enter('0000');
    expect(byId('grownup.sheet'), findsOneWidget, reason: 'wrong PIN keeps the PIN sheet up');
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/toybox');
    expect(byId('screen.toybox'), findsOneWidget);

    await enter('2468');
    expect(byId('grownup.sheet'), findsNothing);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isFalse);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §9.3: enabling toddler lock while unlocked still requires a fresh PIN to leave', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await h.settle();
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();
    expect(h.container.read(grownUpOpenProvider), isTrue, reason: 'Settings is unlocked when the switch is tapped');

    h.container.read(routerProvider).go('/settings/screensaver');
    await h.settle();
    await tester.ensureVisible(byId('device.toddlerlock'));
    await h.settle();
    await tester.tap(byId('device.toddlerlock'));
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(byId('screen.toybox'), findsOneWidget);
    expect(h.container.read(grownUpOpenProvider), isFalse, reason: 'enabling toddler lock clears the cached unlock');

    final g = await tester.startGesture(tester.getCenter(byId('toybox.grownups')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    expect(byId('pin.dots'), findsOneWidget);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue, reason: 'toddler lock stays on until the PIN is entered');
    expect(byId('screen.toybox'), findsOneWidget);

    for (final d in '2468'.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await h.settle(10);
    expect(byId('grownup.sheet'), findsNothing);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isFalse);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §9.3 / SEC: taps in toddler lock never extend a proofless admin unlock and leaving needs a fresh PIN after the clock advances', (tester) async {
    stderr.writeln('DBG t start');
    final handle = tester.ensureSemantics();
    final clock = _TestClock(AppHarness.defaultNow);
    final h = await AppHarness.demo(tester, overrides: [appClockProvider.overrideWithValue(clock)]);
    stderr.writeln('DBG t demo');
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await h.settle();
    stderr.writeln('DBG t write');
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();
    stderr.writeln('DBG t unlock1');
    expect(h.container.read(grownUpProvider).proof, isNull, reason: 'an admin/Solo/Toybox unlock is proofless');

    h.container.read(routerProvider).go('/settings/screensaver');
    await h.settle();
    await tester.ensureVisible(byId('device.toddlerlock'));
    await h.settle();
    await tester.tap(byId('device.toddlerlock'));
    await h.settle(30);
    stderr.writeln('DBG t toddler');
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(byId('screen.toybox'), findsOneWidget);
    expect(h.container.read(grownUpOpenProvider), isFalse, reason: 'enabling toddler lock clears the cached unlock');

    // Even an unlock racing into toddler lock must not be extended by a tap:
    // pointer-down on a proofless admin session used to refresh untilMs.
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();
    stderr.writeln('DBG t unlock2');
    final racedUntil = h.container.read(grownUpProvider).untilMs;
    expect(racedUntil, greaterThan(clock.nowMs()));
    clock.t = clock.t.add(const Duration(seconds: 60));
    await tester.tap(byId('toybox.title'));
    await h.settle();
    stderr.writeln('DBG t tap');
    expect(h.container.read(grownUpOpenProvider), isFalse);
    expect(h.container.read(grownUpProvider).untilMs, lessThanOrEqualTo(racedUntil), reason: 'a tap under toddler lock never extends an unlock');
    expect(h.container.read(grownUpProvider).untilMs, 0, reason: 'toddler lock relocks instead of extending');
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);

    // Past the old two-minute window, the corner still asks for the PIN.
    clock.t = clock.t.add(const Duration(minutes: 3));
    final g = await tester.startGesture(tester.getCenter(byId('toybox.grownups')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle();
    stderr.writeln('DBG t longpress');
    expect(byId('grownup.sheet'), findsOneWidget);
    expect(byId('pin.dots'), findsOneWidget);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(byId('screen.toybox'), findsOneWidget);
    for (final d in '2468'.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    stderr.writeln('DBG t keys');
    await tester.tap(byId('pin.key.ok'));
    await h.settle(10);
    stderr.writeln('DBG t ok');
    expect(byId('grownup.sheet'), findsNothing);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isFalse);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/');
    await h.shutdown();
    stderr.writeln('DBG t shutdown');
    handle.dispose();
    stderr.writeln('DBG t done');
  }, timeout: const Timeout(Duration(seconds: 40)));

  testWidgets('SPEC §9.3: a synced toddlerLock transition clears a cached unlock', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await h.settle();
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();
    expect(h.container.read(grownUpOpenProvider), isTrue);

    final settings = h.container.read(deviceSettingsProvider);
    await h.write((w) => [
          w.op('devices', Session.demoDeviceId, {
            'settings': jsonEncode({...settings.settingsJson(), 'toddlerLock': true}),
          }),
        ]);
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(h.container.read(grownUpOpenProvider), isFalse, reason: 'a crossed toddlerLock transition locks grown-up mode');
    expect(byId('screen.toybox'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §9.3: exiting toddler lock navigates Home even while the device stream lags behind the write', (tester) async {
    final handle = tester.ensureSemantics();
    // Delay the synced row stream like a real Drift query behind the write:
    // the router must not navigate while its toddlerLock notifier is stale.
    final h = await AppHarness.demo(tester, overrides: [
      thisDeviceProvider.overrideWith((ref) {
        final db = ref.watch(dbProvider);
        final id = ref.watch(sessionProvider).effectiveDeviceId;
        final source = (db.select(db.devices)..where((d) => d.id.equals(id))).watchSingleOrNull();
        return source.asyncMap((row) async {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          return row;
        });
      }),
    ]);
    h.container.read(routerProvider).go('/settings/screensaver');
    await h.settle();
    await tester.ensureVisible(byId('device.toddlerlock'));
    await h.settle();
    await tester.tap(byId('device.toddlerlock'));
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(byId('screen.toybox'), findsOneWidget);

    final glyph = byId('toybox.grownups');
    final g = await tester.startGesture(tester.getCenter(glyph));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isFalse);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/');
    expect(byId('screen.home'), findsOneWidget);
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
