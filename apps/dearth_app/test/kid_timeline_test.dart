import 'dart:async';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/features/calendar/views/kid_timeline.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// The kid picture timeline (SPEC FR-CAL-10) on the demo household, a
/// Saturday at 8:30: Ava's "Good morning" routine (7:00) is done, swim is
/// next (9:00), and the day ends with dinner and "Bedtime" (19:00).
void main() {
  String label(WidgetTester tester, String id) => tester.getSemantics(byId(id)).label;

  testWidgets('FR-CAL-10: Ava’s day in pictures, in order, with the sun between what’s done and what’s next', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/calendar');
    await h.settle();
    await tester.tap(byId('cal.view.timeline'));
    await h.settle();

    const ava = 'timeline.p-ava';
    expect(byId(ava), findsOneWidget);
    const order = ['routine-rt-morning', 'event-ev-swim', 'event-ev-story', 'event-ev-pizza', 'routine-rt-bedtime'];
    final xs = [for (final id in order) tester.getCenter(byId('$ava.stop.$id')).dx];
    for (var i = 1; i < xs.length; i++) {
      expect(xs[i], greaterThan(xs[i - 1]), reason: '${order[i - 1]} comes before ${order[i]}');
    }
    expect(byId('$ava.stop.dinner'), findsOneWidget, reason: 'tonight’s planned dinner');
    expect(byId('$ava.stop.event-ev-market'), findsOneWidget, reason: 'family outings with Ava in them');
    expect(byId('$ava.stop.event-ev-daycare'), findsNothing, reason: 'no daycare on Saturdays');

    expect(label(tester, '$ava.stop.routine-rt-morning'), endsWith(', done'));
    expect(label(tester, '$ava.stop.event-ev-swim'), isNot(contains('done')));
    final now = tester.getCenter(byId('$ava.now')).dx;
    expect(now, inExclusiveRange(xs[0], xs[1]), reason: '8:30 is between the morning routine and swim');

    await tester.tap(byId('$ava.stop.event-ev-swim'));
    await h.settle();
    expect(byId('timeline.sheet'), findsOneWidget);
    expect(label(tester, 'timeline.sheet.when'), 'At 9:00 AM · in 30 min');
    expect(byId('timeline.sheet.start'), findsNothing, reason: 'events have nothing to start');
    expectNoFallbackText(byId('timeline.sheet'));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §12.4: a minute tick moves now without rebuilding the timeline’s stops', (tester) async {
    final handle = tester.ensureSemantics();
    final minutes = StreamController<DateTime>.broadcast();
    addTearDown(minutes.close);
    final h = await AppHarness.demo(tester, overrides: [minuteProvider.overrideWith((ref) => minutes.stream)]);
    h.container.read(routerProvider).go('/calendar');
    await h.settle();
    await tester.tap(byId('cal.view.timeline'));
    await h.settle();

    Finder stops() => find.descendant(
          of: find.byType(KidTimeline),
          matching: find.byWidgetPredicate((w) => w is DPressable && (w.id ?? '').startsWith('timeline.p-ava.stop.')),
        );
    final before = tester.widgetList<DPressable>(stops()).toList();
    expect(before, isNotEmpty);
    minutes.add(AppHarness.defaultNow.add(const Duration(minutes: 1)));
    await h.settle(3);
    expect(label(tester, 'timeline.p-ava.now'), 'Now, 8:31 AM');
    final after = tester.widgetList<DPressable>(stops()).toList();
    expect(after, hasLength(before.length));
    for (var i = 0; i < before.length; i++) {
      expect(after[i], same(before[i]), reason: '${before[i].id} rebuilt while its display was unchanged');
    }

    // At 9:00 the swim stop starts, so its state changes and it updates.
    minutes.add(AppHarness.defaultNow.add(const Duration(minutes: 30)));
    await h.settle(3);
    final atNine = tester.widgetList<DPressable>(stops()).toList();
    final swim = before.indexWhere((p) => p.id == 'timeline.p-ava.stop.event-ev-swim');
    expect(atNine[swim], isNot(same(before[swim])));
    expect(label(tester, 'timeline.p-ava.stop.event-ev-swim'), contains(', now'));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-10: a timeline stop on a DST change day shows its wall-clock time', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.boot(tester, now: DateTime.utc(2026, 3, 8, 14, 30));
    await h.settle();
    await tester.ensureVisible(byId('onboarding.demo'));
    await h.settle(2);
    await tester.tap(byId('onboarding.demo'));
    await h.settle(30);
    final time = h.container.read(householdTimeProvider);
    expect(time.zoneName, 'America/Denver');
    final today = h.container.read(todayProvider);
    expect(today.iso, '2026-03-08');
    await h.write((w) => [
          w.op('events', 'ev-dst', {
            'source_id': Ids.familyCalendar,
            'title': 'After the jump',
            'start_ms': time.msAt(today, 9),
            'end_ms': time.msAt(today, 10),
            'tz': time.zoneName,
            'profile_ids': const ['p-ava'],
          }),
        ]);
    h.container.read(routerProvider).go('/calendar');
    await h.settle();
    await tester.tap(byId('cal.view.timeline'));
    await h.settle();
    const ava = 'timeline.p-ava';
    expect(label(tester, '$ava.stop.event-ev-dst'), endsWith(', 9a'));
    await tester.tap(byId('$ava.stop.event-ev-dst'));
    await h.settle();
    expect(label(tester, 'timeline.sheet.when'), 'At 9:00 AM · in 30 min');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-10: a routine on the timeline starts from its picture; the Kids screen shows “My day”', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/kids');
    await h.settle();
    expect(byId('kids.myday'), findsOneWidget);
    await tester.tap(byId('timeline.p-ava.stop.routine-rt-bedtime'));
    await h.settle();
    expect(label(tester, 'timeline.sheet.title'), 'Bedtime');
    await tester.tap(byId('timeline.sheet.start'));
    await h.settle();
    expect(byId('timeline.sheet'), findsNothing);
    expect(byId('routine.step'), findsOneWidget, reason: 'the run mode opens');
    await h.shutdown();
    handle.dispose();
  });
}
