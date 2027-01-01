import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// FR-SET-04: the Sounds and Haptics accessibility settings are honored.
void main() {
  testWidgets('FR-SET-04: sounds off silences timers and reminders; haptics off silences press long-press', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final haptics = <String?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments as String?);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final h = await AppHarness.demo(tester, sound: sound);

    h.container.read(routerProvider).go('/settings/device');
    await h.settle();
    await tester.ensureVisible(byId('device.sounds'));
    await h.settle();
    await tester.tap(byId('device.sounds'));
    await h.settle();
    expect(h.container.read(deviceSettingsProvider).sounds, isFalse);
    await tester.ensureVisible(byId('device.haptics'));
    await h.settle();
    await tester.tap(byId('device.haptics'));
    await h.settle();
    expect(h.container.read(deviceSettingsProvider).haptics, isFalse);
    h.container.read(routerProvider).go('/');
    await h.settle();

    // A finished timer still rings on screen but makes no sound.
    final now = h.container.read(appClockProvider).nowMs();
    await h.write((w) => [w.op('kitchen_timers', 'tm-mute', startTimerFields('Pasta', const Duration(minutes: 10), now - 10 * 60000 - 500))]);
    await h.settle();
    expect(byId('timers.pill'), findsOneWidget);
    expect(sound.played, isEmpty, reason: 'Sounds is off');

    // A due reminder still shows its banner but makes no sound.
    final minute = h.container.read(householdTimeProvider).nowMs() ~/ 60000 * 60000;
    await h.write((w) => [
          w.op('events', 'ev-mute', {
            'title': 'Piano',
            'source_id': Ids.familyCalendar,
            'start_ms': minute + 10 * 60000,
            'end_ms': minute + 40 * 60000,
            'profile_ids': ['p-ava'],
            'reminders': [10],
          }),
        ]);
    await h.settle();
    expect(byId('reminder.banner'), findsOneWidget);
    expect(sound.played, isEmpty, reason: 'Sounds is off');

    // Long-pressing the timer pill opens the timers sheet without a vibration.
    await tester.longPress(byId('timers.pill'));
    await h.settle();
    expect(byId('timers.sheet'), findsOneWidget);
    expect(haptics, isEmpty, reason: 'Haptics is off');

    await h.shutdown();
    handle.dispose();
  });
}
