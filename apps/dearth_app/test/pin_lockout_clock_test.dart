import 'dart:convert';

import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/env.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// L1: the PIN pad's lockout follows the app clock (demo/E2E/?now= shifted),
/// matching the grown-up controller that records lockedUntilMs.
void main() {
  testWidgets('L1: PIN lockout uses the app clock with a shifted/demo clock', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, overrides: [
      // A clock far from wall time, so a wall-clock pad would hide the lockout.
      appClockProvider.overrideWithValue(AppClock(startAt: DateTime.utc(2026, 7, 1, 18))),
    ]);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await h.write((w) => [
          w.op('devices', Session.demoDeviceId, {
            'settings': jsonEncode({...const DeviceSettings().settingsJson(), 'toddlerLock': true}),
          }),
        ]);
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(byId('screen.toybox'), findsOneWidget);

    final glyph = byId('toybox.grownups');
    final g = await tester.startGesture(tester.getCenter(glyph));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);

    Future<void> enter(String pin) async {
      for (final d in pin.split('')) {
        await tester.tap(byId('pin.key.$d'));
        await h.settle(1);
      }
      await tester.tap(byId('pin.key.ok'));
      await h.settle(10);
    }

    for (var i = 0; i < 5; i++) {
      await enter('0000');
    }
    final lockedUntil = h.container.read(grownUpProvider).lockedUntilMs;
    expect(lockedUntil, greaterThan(h.container.read(appClockProvider).nowMs()));
    expect(find.textContaining('Too many tries — wait a moment'), findsOneWidget);
    // Keys are disabled by the lockout, not accepted and rejected as wrong.
    await tester.tap(byId('pin.key.2'));
    await h.settle(2);
    expect(labelOf(tester, 'pin.dots'), contains('0 of 6'));
    expect(byId('grownup.sheet'), findsOneWidget);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    await h.shutdown();
    handle.dispose();
  });
}
