import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// M8 / FR-KID-06: an expired visual timer restarts from its full step time
/// instead of immediately re-firing "Time's up!" from a stale zero.
void main() {
  testWidgets('M8: tapping the routine timer after it expires starts a fresh countdown', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    final today = h.container.read(todayProvider);
    await h.write((w) => [
          w.op('routines', 'rt-timer-m8', {
            'title': 'Timer test',
            'emoji': '⏰',
            'kind': 'morning',
            'profile_ids': ['p-ava'],
            'steps': [const RoutineStep(id: 'step-m8', title: 'Wait', emoji: '⏳', timerSeconds: 3).toJson()],
            'rrule': 'FREQ=DAILY',
            'anchor_date': today.iso,
            'active': true,
            'deleted': false,
            'sort_key': 'z',
          }),
        ]);
    h.container.read(routerProvider).go('/kids');
    await h.settle();
    final tile = byId('kids.routine.rt-timer-m8');
    expect(tile, findsOneWidget);
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await h.settle();
    expect(byId('routine.step'), findsOneWidget);
    expect(find.text('0:03'), findsOneWidget);

    await tester.tap(byId('routine.timer'));
    await tester.pump();
    expect(find.text('0:03'), findsOneWidget);
    expect(byId('celebration'), findsNothing);

    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.bySemanticsLabel('Time’s up!'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await h.settle(3);
    expect(byId('celebration'), findsNothing);
    expect(find.text('0:03'), findsOneWidget, reason: 'finished timer returns to its full start display');

    await tester.tap(byId('routine.timer'));
    await tester.pump();
    expect(find.text('0:03'), findsOneWidget, reason: 'restart begins from the full step time');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('0:02'), findsOneWidget);
    expect(byId('celebration'), findsNothing, reason: 'expired timer must not re-fire Time’s up immediately');

    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.bySemanticsLabel('Time’s up!'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
}
