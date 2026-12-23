import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/calendar.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// Calendar M2 on the demo household (SPEC §10.2): People lanes (FR-CAL-09),
/// drag to move/resize (FR-CAL-14) and weather on events (FR-CAL-19).
/// Saturday Oct 3 has the weekly swim 9:00 at the Rec Center pool, story
/// time 10:30 (Ava, Dad), the farmers market 10:30 and Pizza night 18:00
/// (nobody: the family).
void main() {
  Future<AppHarness> calendar(WidgetTester tester, String view) async {
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/calendar');
    await h.settle();
    await tester.tap(byId('cal.view.$view'));
    await h.settle();
    return h;
  }

  Future<Event> event(AppHarness h, String id) async =>
      (await h.tester.runAsync(() => (h.db.select(h.db.events)..where((e) => e.id.equals(id))).getSingle()))!;

  int at(AppHarness h, int hour, int minute, {LocalDate date = const LocalDate(2026, 10, 3)}) =>
      h.container.read(householdTimeProvider).msAt(date, hour, minute);

  /// One hour of grid, measured from story time's 45-minute block.
  double hourOf() => (paintedSpots('event.block.ev-story').first.rect.height + 2) * 60 / 45;

  /// Long-presses [from] for the deliberate 600 ms, then drags by [by].
  Future<void> drag(AppHarness h, Offset from, Offset by) async {
    final g = await h.tester.startGesture(from);
    await h.tester.pump(const Duration(milliseconds: 700));
    await g.moveBy(by / 2);
    await h.tester.pump();
    await g.moveBy(by / 2);
    await h.tester.pump();
    await g.up();
    await h.settle();
  }

  testWidgets('FR-CAL-09: People shows a lane per person, a Family lane, and pets only when busy', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'people');
    for (final lane in ['family', 'p-mom', 'p-dad', 'p-ava']) {
      expect(byId('cal.lane.2026-10-03.$lane'), findsOneWidget, reason: lane);
    }
    expect(byId('cal.lane.2026-10-03.p-biscuit'), findsNothing, reason: 'the dog has nothing on today');
    // Story time is Ava's and Dad's: it shows in both lanes.
    expect(paintedSpots('event.block.ev-story'), hasLength(2));
    expect(paintedSpots('event.block.ev-pizza'), hasLength(1));

    await tester.tap(byId('cal.people.3-days'));
    await h.settle();
    expect(byId('cal.lane.2026-10-05.p-ava'), findsOneWidget);
    expect(byId('cal.dayhead.2026-10-04'), findsOneWidget);
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-14: long-press and drag moves an event in 15-minute steps; Undo puts it back', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'day');
    final hour = hourOf();
    // A little over an hour down snaps to exactly one hour later.
    await drag(h, paintedSpot('event.block.ev-story').rect.center, Offset(0, hour * 1.05));
    var e = await event(h, 'ev-story');
    expect((e.startMs, e.endMs), (at(h, 11, 30), at(h, 12, 15)));
    expect(find.textContaining('Moved “Library story time”'), findsOneWidget);

    await tester.tap(byId('toast.action'));
    await h.settle();
    e = await event(h, 'ev-story');
    expect((e.startMs, e.endMs), (at(h, 10, 30), at(h, 11, 15)));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-14: dragging the bottom edge changes the length', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'day');
    final hour = hourOf();
    final block = paintedSpot('event.block.ev-story').rect;
    await drag(h, Offset(block.center.dx, block.bottom - 4), Offset(0, hour / 2));
    final e = await event(h, 'ev-story');
    expect((e.startMs, e.endMs), (at(h, 10, 30), at(h, 11, 45)));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-14: moving one day of a repeating event asks which days, and the rest stay', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'week');
    final hour = hourOf();
    await drag(h, paintedSpot('event.block.ev-swim').rect.center, Offset(0, -hour));
    expect(byId('event.scope'), findsOneWidget);
    await tester.tap(byId('event.scope.single'));
    await h.settle();
    final rows = await tester.runAsync(() => (h.db.select(h.db.events)..where((e) => e.recurringParentId.equals('ev-swim'))).get());
    expect(rows, hasLength(1));
    expect((rows!.single.startMs, rows.single.originalStartMs), (at(h, 8, 0), at(h, 9, 0)));
    expect((await event(h, 'ev-swim')).rrule, 'FREQ=WEEKLY;BYDAY=SA', reason: 'the series is untouched');
    await h.shutdown();
    handle.dispose();
  });

  for (final scope in ['following', 'all']) {
    testWidgets('FR-CAL-14: moving a changed day of a repeating event with "$scope" keeps it repeating', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await calendar(tester, 'week');
      final hour = hourOf();
      // The series began weeks ago, so this Saturday is not its first day.
      final from = at(h, 9, 0, date: const LocalDate(2026, 9, 12));
      await h.write((w) => [w.op('events', 'ev-swim', {'start_ms': from, 'end_ms': from + 45 * 60000})]);
      await h.settle();
      await drag(h, paintedSpot('event.block.ev-swim').rect.center, Offset(0, -hour));
      await tester.tap(byId('event.scope.single'));
      await h.settle();
      final changed = (await tester.runAsync(() => (h.db.select(h.db.events)..where((e) => e.recurringParentId.equals('ev-swim'))).getSingle()))!;

      await drag(h, paintedSpot('event.block.${changed.id}').rect.center, Offset(0, -hour));
      await tester.tap(byId('event.scope.$scope'));
      await h.settle();
      final rows = (await tester.runAsync(() => h.db.select(h.db.events).get()))!;
      final swims = RecurrenceExpander(h.container.read(householdTimeProvider)).expand(
        [for (final e in rows) if (e.title == changed.title) e],
        fromMs: at(h, 0, 0, date: const LocalDate(2026, 9, 26)),
        toMs: at(h, 0, 0, date: const LocalDate(2026, 10, 18)),
      );
      expect([for (final o in swims) h.container.read(householdTimeProvider).dateOfMs(o.startMs).iso], ['2026-09-26', '2026-10-03', '2026-10-10', '2026-10-17']);
      expect(swims.last.event.rrule, 'FREQ=WEEKLY;BYDAY=SA');
      await h.shutdown();
      handle.dispose();
    });
  }

  for (final (scope, dates) in const [
    ('following', ['2026-09-26', '2026-10-02', '2026-10-09', '2026-10-16']),
    ('all', ['2026-09-25', '2026-10-02', '2026-10-09', '2026-10-16']),
  ]) {
    testWidgets('FR-CAL-14: a weekly event dragged to another weekday with "$scope" goes on there', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await calendar(tester, 'week');
      final before = await event(h, 'ev-swim');
      final swim = paintedSpot('event.block.ev-swim').rect.center;
      final column = paintedSpots('event.block.ev-daycare').map((s) => s.rect.left).toList()..sort();
      await drag(h, swim, Offset(column[0] - column[1], 0));
      await tester.tap(byId('event.scope.$scope'));
      await h.settle();
      final rows = (await tester.runAsync(() => h.db.select(h.db.events).get()))!;
      final time = h.container.read(householdTimeProvider);
      final swims = RecurrenceExpander(time).expand(
        [for (final e in rows) if (e.title == 'Swim lesson') e],
        fromMs: at(h, 0, 0, date: const LocalDate(2026, 9, 20)),
        toMs: at(h, 0, 0, date: const LocalDate(2026, 10, 18)),
      );
      expect([for (final o in swims) time.dateOfMs(o.startMs).iso], dates);
      expect(swims.last.event.rrule, 'FREQ=WEEKLY;BYDAY=FR');

      await tester.tap(byId('toast.action'));
      await h.settle();
      final after = (await tester.runAsync(() => h.db.select(h.db.events).get()))!;
      final swimNow = after.singleWhere((e) => e.title == 'Swim lesson' && !e.deleted);
      expect((swimNow.id, swimNow.rrule, swimNow.startMs), ('ev-swim', 'FREQ=WEEKLY;BYDAY=SA', before.startMs), reason: 'Undo puts the series back');
      await h.shutdown();
      handle.dispose();
    });
  }

  testWidgets('FR-CAL-13: a new date in the editor moves a rule of several weekdays, and says so', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'week');
    await h.write((w) => [w.op('events', 'ev-swim', {'rrule': 'FREQ=WEEKLY;BYDAY=WE,SA'})]);
    await h.settle();
    final before = await event(h, 'ev-swim');
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await h.settle();
    }

    await tester.tapAt(paintedSpots('event.block.ev-swim').last.rect.center);
    await h.settle();
    await tap(byId('event.sheet.edit'));
    expect(find.text('Every week on Wed, Sat'), findsOneWidget);
    // By way of Wednesday, which the rule has already.
    for (final (day, rule) in const [(7, 'Every week on Wed, Sat'), (9, 'Every week on Wed, Fri')]) {
      await tap(byId('editor.date'));
      await tap(byId('picker.date.2026-10-0$day'));
      expect(find.text(rule), findsOneWidget);
    }
    await tap(byId('editor.save'));
    await tap(byId('event.scope.all'));
    var swim = await event(h, 'ev-swim');
    expect((swim.rrule, swim.startMs), ('FREQ=WEEKLY;BYDAY=WE,FR', at(h, 9, 0, date: const LocalDate(2026, 9, 30))));

    expect(find.text('Saved'), findsOneWidget);
    await tester.tap(byId('toast.action'));
    await h.settle();
    swim = await event(h, 'ev-swim');
    expect((swim.rrule, swim.startMs), (before.rrule, before.startMs), reason: 'Undo puts the series back');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-13: Undo brings a deleted series back', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'week');
    await tester.tapAt(paintedSpot('event.block.ev-swim').rect.center);
    await h.settle();
    for (final id in const ['event.sheet.delete', 'event.scope.all']) {
      await tester.ensureVisible(byId(id));
      await tester.tap(byId(id));
      await h.settle();
    }
    expect((await event(h, 'ev-swim')).deleted, isTrue);
    expect(paintedSpots('event.block.ev-swim'), isEmpty);

    await tester.tap(byId('toast.action'));
    await h.settle();
    expect((await event(h, 'ev-swim')).deleted, isFalse);
    expect(paintedSpots('event.block.ev-swim'), hasLength(1));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-13: a changed day saved for all events leaves its series its name and icon', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'week');
    await drag(h, paintedSpot('event.block.ev-swim').rect.center, Offset(0, -hourOf()));
    await tester.tap(byId('event.scope.single'));
    await h.settle();
    final changed = (await tester.runAsync(() => (h.db.select(h.db.events)..where((e) => e.recurringParentId.equals('ev-swim'))).getSingle()))!;
    // As a day renamed in Google comes: without an icon, so the editor suggests one.
    await h.write((w) => [w.op('events', changed.id, {'title': 'Dentist', 'icon': null})]);
    await h.settle();
    final before = await event(h, 'ev-swim');

    await tester.tapAt(paintedSpot('event.block.${changed.id}').rect.center);
    await h.settle();
    for (final id in const ['event.sheet.edit', 'editor.save', 'event.scope.all']) {
      await tester.ensureVisible(byId(id));
      await tester.tap(byId(id));
      await h.settle();
    }
    final after = await event(h, 'ev-swim');
    expect((after.title, after.icon, after.startMs, after.endMs), (before.title, before.icon, before.startMs, before.endMs));
    final day = await event(h, changed.id);
    expect((day.title, day.icon, day.startMs, day.deleted), ('Dentist', null, changed.startMs, false));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-14: with PINs set, a long press asks for a grown-up instead of lifting', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'day');
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1000)})]);
    await drag(h, paintedSpot('event.block.ev-story').rect.center, const Offset(0, 120));
    expect(byId('grownup.sheet'), findsOneWidget);
    final e = await event(h, 'ev-story');
    expect(e.startMs, at(h, 10, 30));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-19: events with a place or outdoors show their forecast; others don’t', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'agenda');
    expect(byId('event.weather.ev-market'), findsOneWidget, reason: 'outdoor keyword');
    expect(byId('event.weather.ev-swim'), findsWidgets, reason: 'it has a location');
    expect(byId('event.weather.ev-pizza'), findsNothing);
    await tester.tap(byId('event.ev-market').first);
    await h.settle();
    expect(byId('event.sheet.weather'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  /// Titles of everything on [d], once the data has loaded.
  Future<List<String>> titlesOn(AppHarness h, LocalDate d) async {
    final sub = h.container.listen(occurrencesProvider(DayRange.single(d)), (_, _) {});
    await h.settle(5);
    final titles = [for (final o in sub.read().value ?? const <Occurrence>[]) o.event.title];
    sub.close();
    return titles;
  }

  testWidgets('SPEC §12.4: the Hub’s heartbeats recompute nothing; a real change does', (tester) async {
    final h = await AppHarness.demo(tester);
    final counts = <String, int>{};
    void count(String name, ProviderListenable<Object?> p) => h.container.listen(p, (_, _) => counts[name] = (counts[name] ?? 0) + 1);
    count('occurrences', occurrencesProvider(DayRange(h.container.read(todayProvider), 7)));
    count('countdowns', countdownsProvider);
    count('calendars', calendarSourceMapProvider);
    count('enabled', enabledCalendarIdsProvider);
    count('setting', settingProvider(SettingKeys.calendarVirtual));
    await h.write((w) => [settingOp(w, SettingKeys.calendarVirtual, {'birthdays': true, 'holidays': true})]);
    final calendar = h.container.read(calendarSourcesProvider).value!.first;

    // What a Hub writes when a sync found nothing new (an older one does it
    // every few minutes): a time on the calendar, and its health report.
    counts.clear();
    for (var i = 1; i <= 5; i++) {
      await h.write((w) => [w.op('calendar_sources', calendar.id, {'last_sync_ms': i})]);
      await h.write((w) => [settingOp(w, 'integrations.status', {'google': {'ok': true, 'lastRunMs': i}})]);
    }
    expect(counts, isEmpty);

    // A new status shows in Settings, but expands no events again.
    await h.write((w) => [w.op('calendar_sources', calendar.id, {'status': 'error · reconnect needed'})]);
    expect(counts, {'calendars': 1});

    counts.clear();
    await h.write((w) => [w.op('calendar_sources', calendar.id, {'enabled': !calendar.enabled})]);
    expect(counts.keys, containsAll(['occurrences', 'countdowns', 'calendars', 'enabled']));
    counts.clear();
    await h.write((w) => [settingOp(w, SettingKeys.calendarVirtual, {'birthdays': true, 'holidays': false})]);
    expect(counts.keys, containsAll(['setting', 'enabled', 'occurrences']));
    await h.shutdown();
  });

  testWidgets('§12: a calendar window nothing shows is kept briefly for coming back, then let go', (tester) async {
    final h = await AppHarness.demo(tester);
    const week = DayRange(LocalDate(2026, 11, 2), 7);
    final sub = h.container.listen(occurrencesProvider(week), (_, _) {});
    await h.settle(5);
    expect(sub.read().value, isNotNull);
    sub.close();
    await tester.pump(const Duration(minutes: 1));
    expect(h.container.read(occurrencesProvider(week).exists), isTrue, reason: 'paging straight back reuses it');
    final again = h.container.listen(occurrencesProvider(week), (_, _) {});
    expect(again.read().value, isNotNull, reason: 'no reload when it comes back');
    again.close();
    await tester.pump(const Duration(minutes: 3));
    await tester.pump();
    expect(h.container.read(occurrencesProvider(week).exists), isFalse, reason: 'every week ever paged to is not held forever');
    await h.shutdown();
  });

  testWidgets('FR-CAL-18: holidays and birthdays join the calendar, read-only and without duplicates', (tester) async {
    final h = await AppHarness.demo(tester);
    // A Denver household gets US holidays and family days.
    expect(await titlesOn(h, const LocalDate(2026, 10, 31)), contains('Halloween'));
    expect(await titlesOn(h, const LocalDate(2026, 11, 26)), contains('Thanksgiving'));
    expect(h.container.read(calendarSourceMapProvider)[VirtualCalendars.holidays]!.writable, isFalse);
    // Ava already has a birthday event: no second one.
    final ava = LocalDate.parse((await tester.runAsync(() => (h.db.select(h.db.profiles)..where((p) => p.id.equals('p-ava'))).getSingle()))!.birthday!);
    final next = ava.addMonths(12 * (2027 - ava.year));
    expect((await titlesOn(h, next)).where((t) => t.contains('Ava')), ["Ava's birthday"]);
    // A grown-up's birthday, without the age.
    await h.write((w) => [w.op('profiles', 'p-mom', {'birthday': '1990-10-10'})]);
    expect(await titlesOn(h, const LocalDate(2026, 10, 10)), contains('Mom’s birthday'));
    // Halloween counts down for the kids.
    final countdowns = h.container.read(countdownsProvider);
    expect(countdowns.map((c) => c.occurrence.event.id), contains('holiday:US:2026-10-31:halloween'));
    // Switched off in Settings, the holidays go.
    await h.write((w) => [settingOp(w, SettingKeys.calendarVirtual, {'holidays': false})]);
    expect(await titlesOn(h, const LocalDate(2026, 10, 31)), isNot(contains('Halloween')));
    await h.shutdown();
  });
}

