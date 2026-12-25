import 'package:dearth_app/features/calendar/event_draft.dart';
import 'package:dearth_app/features/calendar/event_ops.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// FR-CAL-13 recurring edits ("this event / this and following / all") and
/// deletes, verified through real recurrence expansion.
void main() {
  late DearthDb db;
  late Mutator m;
  late HouseholdTime time;
  const masterId = 'swim';
  const monday = LocalDate(2026, 10, 5);

  MakeOp op() => (table, id, fields, {kind = OpKind.upsert}) => m.makeOp(table, id, fields, kind: kind);

  Future<List<Event>> events() => db.select(db.events).get();

  Future<List<Occurrence>> week(LocalDate start, [int days = 21]) async =>
      RecurrenceExpander(time).expand(await events(), fromMs: time.startOfDayMs(start), toMs: time.startOfDayMs(start.addDays(days)));

  Future<Event> master() async => (await events()).firstWhere((e) => e.id == masterId);

  setUp(() async {
    ensureTimeZones();
    db = DearthDb(NativeDatabase.memory());
    m = Mutator(store: SyncStore(db), clock: HlcClock('test'), sink: (_) async {});
    time = HouseholdTime.named('America/Denver', clock: () => DateTime.utc(2026, 10, 3, 15));
    // Weekly swim on Mondays 9:00–9:45, starting Oct 5.
    const d = EventDraft(title: 'Swim', date: monday, sourceId: 'cal', durationMinutes: 45, rrule: 'FREQ=WEEKLY;BYDAY=MO');
    await m.commit(createEventOps(op(), d, time, id: masterId));
  });

  tearDown(() => db.close());

  test('the series expands weekly', () async {
    final occ = await week(monday);
    expect(occ.map((o) => time.dateOfMs(o.startMs)), [monday, monday.addDays(7), monday.addDays(14)]);
  });

  test('FR-CAL-13 this event: one instance changes, the rest stay', () async {
    final second = (await week(monday))[1];
    final d = EventDraft.fromOccurrence(second, time, master: await master()).copyWith(title: 'Swim (pool closed?)', startMinute: 10 * 60);
    await m.commit(updateEventOps(op(), second, d, EditScope.single, time, master: await master()));
    final occ = await week(monday);
    expect(occ.map((o) => o.event.title), ['Swim', 'Swim (pool closed?)', 'Swim']);
    expect(time.minuteOfDay(occ[1].startMs), 10 * 60);
    expect(occ[1].event.id, exceptionId(masterId, second.startMs), reason: 'deterministic exception id');
  });

  test('FR-CAL-13 editing the same instance twice converges on one row', () async {
    final second = (await week(monday))[1];
    for (final title in ['A', 'B']) {
      final current = (await week(monday))[1];
      final d = EventDraft.fromOccurrence(current, time, master: await master()).copyWith(title: title);
      await m.commit(updateEventOps(op(), current, d, EditScope.single, time, master: await master()));
    }
    final rows = (await events()).where((e) => e.recurringParentId == masterId);
    expect(rows, hasLength(1));
    expect(rows.single.originalStartMs, second.startMs);
    expect((await week(monday))[1].event.title, 'B');
  });

  test('FR-CAL-13 this and following: the series splits at the instance', () async {
    final second = (await week(monday))[1];
    final d = EventDraft.fromOccurrence(second, time, master: await master()).copyWith(title: 'Swim (new coach)');
    await m.commit(updateEventOps(op(), second, d, EditScope.following, time, master: await master()));
    final occ = await week(monday);
    expect(occ.map((o) => o.event.title), ['Swim', 'Swim (new coach)', 'Swim (new coach)']);
    expect((await master()).rrule, contains('UNTIL='));
  });

  test('FR-CAL-13 this and following: a series with a count keeps its total', () async {
    // Ten Mondays, Oct 5 to Dec 7, across the clock change on Nov 1.
    await m.commit([op()('events', masterId, {'rrule': 'RRULE:FREQ=WEEKLY;COUNT=10;BYDAY=MO'})]);
    final all = await week(monday, 120);
    expect(all, hasLength(10));

    // A skipped lesson before the split is still one of the ten.
    await m.commit(deleteEventOps(op(), all[1], EditScope.single, time, master: await master()));
    final dates = [for (final o in all) if (o != all[1]) time.dateOfMs(o.startMs)];

    Future<void> renameFrom(LocalDate day, String title) async {
      final o = (await week(monday, 120)).firstWhere((o) => time.dateOfMs(o.startMs) == day);
      final rows = await events();
      final series = rows.firstWhere((e) => e.id == masterIdOf(o));
      final d = EventDraft.fromOccurrence(o, time, master: series).copyWith(title: title);
      await m.commit(updateEventOps(op(), o, d, EditScope.following, time, master: series, exceptions: [for (final e in rows) if (e.recurringParentId == series.id) e]));
    }

    await renameFrom(time.dateOfMs(all[4].startMs), 'New coach');
    var occ = await week(monday, 120);
    expect(occ.map((o) => time.dateOfMs(o.startMs)), dates);
    expect(occ.map((o) => o.event.title), [for (var i = 0; i < 3; i++) 'Swim', for (var i = 0; i < 6; i++) 'New coach']);
    expect(occ.last.event.rrule, 'RRULE:FREQ=WEEKLY;COUNT=6;BYDAY=MO');

    // The new part splits the same way, down to its last lesson.
    await renameFrom(time.dateOfMs(all[9].startMs), 'Party');
    occ = await week(monday, 120);
    expect(occ.map((o) => time.dateOfMs(o.startMs)), dates);
    expect(occ.last.event.rrule, 'RRULE:FREQ=WEEKLY;COUNT=1;BYDAY=MO');
  });

  test('FR-CAL-13 this and following: an all-day series with a count keeps its total', () async {
    const d = EventDraft(title: 'Camp', date: monday, sourceId: 'cal', allDay: true, rrule: 'FREQ=DAILY;INTERVAL=2;COUNT=5');
    await m.commit([op()('events', masterId, const {}, kind: OpKind.delete), ...createEventOps(op(), d, time, id: 'camp')]);
    final all = await week(monday);
    final camp = (await events()).firstWhere((e) => e.id == 'camp');
    await m.commit(updateEventOps(op(), all[2], EventDraft.fromOccurrence(all[2], time, master: camp).copyWith(title: 'Camp B'), EditScope.following, time, master: camp));
    final occ = await week(monday);
    expect(occ.map((o) => o.startDate), [for (var i = 0; i < 5; i++) monday.addDays(2 * i)]);
    expect(occ.map((o) => o.event.title), ['Camp', 'Camp', 'Camp B', 'Camp B', 'Camp B']);
  });

  /// Changes the instance on [day] and, with "this and following", the rest.
  Future<void> changeFrom(LocalDate day, EventDraft Function(EventDraft d) change, {EditScope scope = EditScope.following}) async {
    final o = (await week(monday, 120)).firstWhere((o) => time.dateOfMs(o.startMs) == day);
    final rows = await events();
    final series = rows.firstWhere((e) => e.id == masterIdOf(o));
    final exceptions = [for (final e in rows) if (e.recurringParentId == series.id && !e.deleted) e];
    await m.commit(updateEventOps(op(), o, change(EventDraft.fromOccurrence(o, time, master: series)), scope, time, master: series, exceptions: exceptions));
  }

  Future<void> deleteDay(LocalDate day) async {
    final o = (await week(monday, 120)).firstWhere((o) => time.dateOfMs(o.startMs) == day);
    await m.commit(deleteEventOps(op(), o, EditScope.single, time, master: (await events()).firstWhere((e) => e.id == masterIdOf(o))));
  }

  Future<List<String>> starts([int days = 63]) async =>
      [for (final o in await week(monday, days)) '${time.dateOfMs(o.startMs).iso.substring(5)} ${o.allDay ? 'all day' : time.minuteOfDay(o.startMs) ~/ 60}'];

  test('FR-CAL-13 this and following: days deleted later in the series stay deleted', () async {
    // Deleted on the wall, and as Google and ICS feeds say it.
    await deleteDay(const LocalDate(2026, 10, 12));
    await deleteDay(const LocalDate(2026, 11, 9));
    await m.commit([op()('events', masterId, {'exdates': [time.msAt(const LocalDate(2026, 11, 23), 9)]})]);
    expect(await starts(), ['10-05 9', '10-19 9', '10-26 9', '11-02 9', '11-16 9', '11-30 9']);

    // From Monday to Sunday and an hour later; the clocks change that Sunday.
    await changeFrom(const LocalDate(2026, 10, 26), (d) => d.copyWith(date: const LocalDate(2026, 11, 1), startMinute: 10 * 60, rrule: 'FREQ=WEEKLY;BYDAY=SU'));
    expect(await starts(), ['10-05 9', '10-19 9', '11-01 10', '11-08 10', '11-22 10', '12-06 10']);

    // The new part splits the same way.
    await changeFrom(const LocalDate(2026, 11, 8), (d) => d.copyWith(title: 'New coach'));
    expect(await starts(), ['10-05 9', '10-19 9', '11-01 10', '11-08 10', '11-22 10', '12-06 10']);

    // From a series' first day on is all of it.
    await deleteDay(const LocalDate(2026, 12, 6));
    await changeFrom(const LocalDate(2026, 11, 8), (d) => d.copyWith(startMinute: 11 * 60));
    expect(await starts(70), ['10-05 9', '10-19 9', '11-01 10', '11-08 11', '11-22 11', '12-13 11']);
  });

  test('FR-CAL-13 this and following: days deleted later in an all-day series stay deleted', () async {
    const d = EventDraft(title: 'Camp', date: monday, sourceId: 'cal', allDay: true, rrule: 'FREQ=DAILY;INTERVAL=2;COUNT=6');
    await m.commit([op()('events', masterId, const {}, kind: OpKind.delete), ...createEventOps(op(), d, time, id: 'camp')]);
    await deleteDay(monday.addDays(6));
    await changeFrom(monday.addDays(2), (d) => d.copyWith(date: monday.addDays(3)));
    expect(await starts(), ['10-05 all day', '10-08 all day', '10-10 all day', '10-14 all day', '10-16 all day']);
    await changeFrom(monday.addDays(5), (d) => d.copyWith(allDay: false, startMinute: 8 * 60));
    expect(await starts(), ['10-05 all day', '10-08 all day', '10-10 8', '10-14 8', '10-16 8']);
  });

  /// The dates only, for a series that keeps its time.
  Future<String> dates([int days = 28]) async => [for (final s in await starts(days)) s.split(' ').first].join(' ');

  Future<void> rule(String rrule, {LocalDate from = monday}) =>
      m.commit([op()('events', masterId, {'rrule': rrule, 'start_ms': time.msAt(from, 9), 'end_ms': time.msAt(from, 9, 45)})]);

  test('FR-CAL-13 this and following: a weekly event moved to another weekday goes on there', () async {
    await deleteDay(const LocalDate(2026, 10, 26));
    // As a drag does it: another day, the same rule.
    await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(date: const LocalDate(2026, 10, 13)));
    expect(await dates(35), '10-05 10-13 10-20 11-03', reason: 'the day deleted later stays deleted');
    // Back to another week's Sunday, across the clock change.
    await changeFrom(const LocalDate(2026, 11, 3), (d) => d.copyWith(date: const LocalDate(2026, 11, 1)));
    expect(await starts(42), ['10-05 9', '10-13 9', '10-20 9', '11-01 9', '11-08 9', '11-15 9']);
  });

  test('FR-CAL-13 all events: a weekly event moved to another weekday moves whole', () async {
    await deleteDay(const LocalDate(2026, 10, 19));
    await changeFrom(const LocalDate(2026, 11, 2), (d) => d.copyWith(date: const LocalDate(2026, 11, 3)), scope: EditScope.all);
    expect(await dates(35), '10-06 10-13 10-27 11-03');
    // Over the clock change (Nov 1) the time of day stays.
    await changeFrom(const LocalDate(2026, 11, 3), (d) => d.copyWith(date: const LocalDate(2026, 10, 31)), scope: EditScope.all);
    expect(await starts(35), ['10-10 9', '10-24 9', '10-31 9', '11-07 9']);
  });

  test('FR-CAL-13 a changed day given another weekday takes the rest of the series there', () async {
    await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(date: const LocalDate(2026, 10, 14)), scope: EditScope.single);
    await changeFrom(const LocalDate(2026, 10, 14), (d) => d.copyWith(date: const LocalDate(2026, 10, 15)));
    expect(await dates(), '10-05 10-15 10-22 10-29');
  });

  group('FR-CAL-13 a series on several weekdays:', () {
    setUp(() => rule('FREQ=WEEKLY;BYDAY=TU,TH', from: const LocalDate(2026, 10, 6)));

    test('one of them moves, the others stay', () async {
      await deleteDay(const LocalDate(2026, 10, 20));
      await deleteDay(const LocalDate(2026, 10, 22));
      await changeFrom(const LocalDate(2026, 10, 13), (d) => d.copyWith(date: const LocalDate(2026, 10, 14)));
      expect(await dates(), '10-06 10-08 10-14 10-15 10-28 10-29');
    });

    test('moved past another one, or back before it, every day is there once', () async {
      await rule('FREQ=WEEKLY;COUNT=8;BYDAY=TU,TH', from: const LocalDate(2026, 10, 6));
      await changeFrom(const LocalDate(2026, 10, 13), (d) => d.copyWith(date: const LocalDate(2026, 10, 16)));
      expect(await dates(35), '10-06 10-08 10-15 10-16 10-22 10-23 10-29 10-30');
      await changeFrom(const LocalDate(2026, 10, 23), (d) => d.copyWith(date: const LocalDate(2026, 10, 21)));
      expect(await dates(35), '10-06 10-08 10-15 10-16 10-21 10-22 10-28 10-29');
    });

    test('back before one the series still has, it isn’t there twice and none is lost', () async {
      await rule('FREQ=WEEKLY;COUNT=8;BYDAY=TU,TH', from: const LocalDate(2026, 10, 6));
      await changeFrom(const LocalDate(2026, 10, 15), (d) => d.copyWith(date: const LocalDate(2026, 10, 12), startMinute: 10 * 60));
      expect(await starts(35), ['10-06 9', '10-08 9', '10-12 10', '10-13 9', '10-19 10', '10-20 10', '10-26 10', '10-27 10']);
    });

    test('moved onto another one, they all stay', () async {
      await changeFrom(const LocalDate(2026, 10, 15), (d) => d.copyWith(date: const LocalDate(2026, 10, 13), startMinute: 10 * 60));
      expect(await starts(21), ['10-06 9', '10-08 9', '10-13 9', '10-15 10', '10-20 10', '10-22 10']);
    });

    test('all events: from the first week on, changed days of the others stay changed', () async {
      await changeFrom(const LocalDate(2026, 10, 15), (d) => d.copyWith(title: 'Gala'), scope: EditScope.single);
      await deleteDay(const LocalDate(2026, 10, 20));
      await changeFrom(const LocalDate(2026, 10, 13), (d) => d.copyWith(date: const LocalDate(2026, 10, 16)), scope: EditScope.all);
      expect(await dates(), '10-08 10-09 10-15 10-16 10-22 10-29 10-30');
      expect((await week(monday))[2].event.title, 'Gala');
      // To before the day the series began on.
      await changeFrom(const LocalDate(2026, 10, 16), (d) => d.copyWith(date: const LocalDate(2026, 10, 12)), scope: EditScope.all);
      expect(await dates(), '10-05 10-08 10-12 10-15 10-22 10-26 10-29');
    });

    test('all events: its first day can start it later', () async {
      await rule('FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR');
      await changeFrom(monday, (d) => d.copyWith(date: const LocalDate(2026, 10, 8)), scope: EditScope.all);
      expect(await dates(9), '10-08 10-09 10-12 10-13');
      // Another day moved onto one it has changes nothing.
      await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(date: const LocalDate(2026, 10, 13)), scope: EditScope.all);
      expect(await dates(9), '10-08 10-09 10-12 10-13');
    });
  });

  group('FR-CAL-13 every two weeks on several weekdays, a day moved into a week between leaves the others in theirs:', () {
    // Tuesdays and Fridays from October 6 on.
    setUp(() => rule('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,FR', from: const LocalDate(2026, 10, 6)));

    Future<String?> last() async => (await events()).lastWhere((e) => !e.deleted && (e.rrule ?? '').isNotEmpty).rrule;

    for (final scope in [EditScope.following, EditScope.all]) {
      final all = scope == EditScope.all;

      test('${scope.name}: to a later day', () async {
        await changeFrom(const LocalDate(2026, 10, 23), (d) => d.copyWith(date: const LocalDate(2026, 10, 26)), scope: scope);
        expect(await dates(63), '10-06 10-${all ? '12' : '09'} 10-20 10-26 11-03 11-09 11-17 11-23 12-01');
        expect(await last(), 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TU;WKST=TU');
        // And back.
        await changeFrom(const LocalDate(2026, 11, 9), (d) => d.copyWith(date: const LocalDate(2026, 11, 6)), scope: scope);
        expect(await dates(63), '10-06 10-09 10-20 10-2${all ? 3 : 6} 11-03 11-06 11-17 11-20 12-01 12-04');
      });

      test('${scope.name}: to an earlier day', () async {
        await changeFrom(const LocalDate(2026, 10, 20), (d) => d.copyWith(date: const LocalDate(2026, 10, 18)), scope: scope);
        expect(await dates(49), '${all ? '' : '10-06 '}10-09 10-18 10-23 11-01 11-06 11-15 11-20');
      });

      test('${scope.name}: a week later, on the same weekday', () async {
        await changeFrom(const LocalDate(2026, 10, 9), (d) => d.copyWith(date: const LocalDate(2026, 10, 16)), scope: scope);
        expect(await dates(49), '10-06 10-16 10-20 10-30 11-03 11-13 11-17');
      });

      test('${scope.name}: onto the weekday of the other, it is every week', () async {
        await changeFrom(const LocalDate(2026, 10, 9), (d) => d.copyWith(date: const LocalDate(2026, 10, 13)), scope: scope);
        expect(await dates(49), '10-06 10-13 10-20 10-27 11-03 11-10 11-17');
        expect(await last(), 'FREQ=WEEKLY;BYDAY=TU');
      });

      for (final end in ['COUNT=8', 'UNTIL=20261121T055959Z']) {
        test('${scope.name}: with $end, and deleted and changed days', () async {
          await rule('FREQ=WEEKLY;INTERVAL=2;$end;BYDAY=TU,FR', from: const LocalDate(2026, 10, 6));
          expect(await dates(70), '10-06 10-09 10-20 10-23 11-03 11-06 11-17 11-20');
          await deleteDay(const LocalDate(2026, 11, 3));
          await deleteDay(const LocalDate(2026, 11, 6));
          await changeFrom(const LocalDate(2026, 11, 17), (d) => d.copyWith(title: 'Gala'), scope: EditScope.single);
          await changeFrom(const LocalDate(2026, 10, 9), (d) => d.copyWith(date: const LocalDate(2026, 10, 12)), scope: scope);
          expect(await dates(70), '10-06 10-12 10-20 10-26 11-17 11-23');
          expect([for (final o in await week(monday, 70)) if (o.event.title == 'Gala') time.dateOfMs(o.startMs)], [const LocalDate(2026, 11, 17)]);
        });
      }

      test('${scope.name}: in a series from Google, with weeks from Sunday', () async {
        await rule('FREQ=WEEKLY;WKST=SU;INTERVAL=2;BYDAY=TU,SU', from: const LocalDate(2026, 10, 6));
        expect(await dates(42), '10-06 10-18 10-20 11-01 11-03 11-15');
        await changeFrom(const LocalDate(2026, 10, 18), (d) => d.copyWith(title: 'Call'), scope: scope);
        expect(await dates(42), '10-06 10-18 10-20 11-01 11-03 11-15');
        await changeFrom(const LocalDate(2026, 11, 1), (d) => d.copyWith(date: const LocalDate(2026, 10, 31)), scope: scope);
        expect(await dates(42), all ? '10-06 10-17 10-20 10-31 11-03 11-14' : '10-06 10-18 10-20 10-31 11-03 11-14');
      });
    }

    test('back past the other, it isn’t there twice', () async {
      await changeFrom(const LocalDate(2026, 10, 23), (d) => d.copyWith(date: const LocalDate(2026, 10, 18)));
      expect(await dates(49), '10-06 10-09 10-18 10-20 11-01 11-03 11-15 11-17');
      await changeFrom(const LocalDate(2026, 11, 1), (d) => d.copyWith(date: const LocalDate(2026, 11, 14)));
      expect(await dates(63), '10-06 10-09 10-18 10-20 11-03 11-14 11-17 11-28 12-01');
    });

    test('three days that no week holds: the moved one goes where it is put', () async {
      await rule('FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE,FR');
      await changeFrom(const LocalDate(2026, 10, 9), (d) => d.copyWith(date: const LocalDate(2026, 10, 13)), scope: EditScope.all);
      expect(await dates(35), '10-05 10-13 10-14 10-19 10-27 10-28 11-02');
    });
  });

  test('FR-CAL-13 a monthly event moved to another day goes on there', () async {
    await rule('FREQ=MONTHLY;BYDAY=2TU', from: const LocalDate(2026, 10, 13));
    await deleteDay(const LocalDate(2027, 1, 12));
    await changeFrom(const LocalDate(2026, 11, 10), (d) => d.copyWith(date: const LocalDate(2026, 11, 11)));
    expect(await dates(150), '10-13 11-11 12-09 02-10');
    await changeFrom(const LocalDate(2026, 12, 9), (d) => d.copyWith(date: const LocalDate(2026, 12, 13), rrule: 'FREQ=MONTHLY;BYMONTHDAY=13'));
    expect(await dates(100), '10-13 11-11 12-13');
  });

  /// Every day as "10-05 9 Swim 45", with its notes.
  Future<List<String>> days([int count = 28]) async => [
        for (final o in await week(monday.addDays(-7), count))
          '${time.dateOfMs(o.startMs).iso.substring(5)} ${time.minuteOfDay(o.startMs) ~/ 60} ${o.event.title} ${o.durationMs ~/ 60000}${o.event.notes == null ? '' : ' ${o.event.notes}'}',
      ];

  group('FR-CAL-13 changing a series from a changed day', () {
    const day = LocalDate(2026, 10, 12);

    /// One day is a gala: earlier, longer, and maybe on another day.
    Future<void> gala([LocalDate on = day]) =>
        changeFrom(day, (d) => d.copyWith(title: 'Gala', date: on, startMinute: 8 * 60, durationMinutes: 90), scope: EditScope.single);

    for (final (what, on, change, following, all) in <(String, LocalDate, EventDraft Function(EventDraft), List<String>, List<String>)>[
      (
        'a new time lands the series there, under its own name',
        day,
        (d) => d.copyWith(startMinute: 7 * 60),
        ['10-05 9 Swim 45', '10-12 7 Gala 90', '10-19 7 Swim 45'],
        ['10-05 7 Swim 45', '10-12 7 Gala 90', '10-19 7 Swim 45'],
      ),
      (
        'back at the time of the series, only the day moves',
        day,
        (d) => d.copyWith(startMinute: 9 * 60),
        ['10-05 9 Swim 45', '10-12 9 Gala 90', '10-19 9 Swim 45'],
        ['10-05 9 Swim 45', '10-12 9 Gala 90', '10-19 9 Swim 45'],
      ),
      (
        'another weekday',
        day,
        (d) => d.copyWith(date: day.addDays(2), startMinute: 7 * 60),
        ['10-05 9 Swim 45', '10-14 7 Gala 90', '10-21 7 Swim 45'],
        ['10-07 7 Swim 45', '10-14 7 Gala 90', '10-21 7 Swim 45'],
      ),
      (
        'a day that was on another weekday already',
        day.addDays(1),
        (d) => d.copyWith(startMinute: 7 * 60),
        ['10-05 9 Swim 45', '10-13 7 Gala 90', '10-20 7 Swim 45'],
        ['10-06 7 Swim 45', '10-13 7 Gala 90', '10-20 7 Swim 45'],
      ),
      (
        'a new length leaves the times',
        day.addDays(1),
        (d) => d.copyWith(durationMinutes: 60),
        ['10-05 9 Swim 45', '10-13 8 Gala 60', '10-19 9 Swim 60'],
        ['10-05 9 Swim 60', '10-13 8 Gala 60', '10-19 9 Swim 60'],
      ),
      (
        'a note, as the editor saves it',
        day,
        (d) => d.copyWith(notes: 'Goggles', location: ''),
        ['10-05 9 Swim 45', '10-12 8 Gala 90 Goggles', '10-19 9 Swim 45 Goggles'],
        ['10-05 9 Swim 45 Goggles', '10-12 8 Gala 90 Goggles', '10-19 9 Swim 45 Goggles'],
      ),
    ]) {
      test('this and following: $what', () async {
        await gala(on);
        await changeFrom(on, change);
        expect(await days(), following);
      });

      test('all events: $what', () async {
        await gala(on);
        await changeFrom(on, change, scope: EditScope.all);
        expect(await days(), all);
      });
    }

    test('all events: a day with nothing of its own left is a plain one again', () async {
      await changeFrom(day, (d) => d.copyWith(startMinute: 8 * 60), scope: EditScope.single);
      await changeFrom(day, (d) => d.copyWith(startMinute: 7 * 60), scope: EditScope.all);
      expect(await days(), ['10-05 7 Swim 45', '10-12 7 Swim 45', '10-19 7 Swim 45']);
      expect((await events()).where((e) => e.recurringParentId != null && !e.deleted), isEmpty);
    });

    test('this and following: from the last day on, that day stays what it is', () async {
      await rule('FREQ=WEEKLY;BYDAY=MO');
      await gala();
      await changeFrom(day, (d) => d.copyWith(startMinute: 7 * 60, clearRrule: true));
      expect(await days(), ['10-05 9 Swim 45', '10-12 7 Gala 90']);
    });

    test('all events: an all-day series takes the time one of its days is dropped at', () async {
      const d = EventDraft(title: 'Camp', date: monday, sourceId: 'cal', allDay: true, rrule: 'FREQ=WEEKLY;BYDAY=MO');
      await m.commit([op()('events', masterId, const {}, kind: OpKind.delete), ...createEventOps(op(), d, time, id: 'camp')]);
      await changeFrom(day, (d) => d.copyWith(allDay: false, startMinute: 8 * 60, durationMinutes: 120), scope: EditScope.single);
      await changeFrom(day, (d) => d.copyWith(notes: 'Hat'), scope: EditScope.all);
      expect(await starts(21), ['10-05 all day', '10-12 8', '10-19 all day']);
      await changeFrom(day, (d) => d.copyWith(startMinute: 10 * 60), scope: EditScope.all);
      expect(await days(), ['10-05 10 Camp 120 Hat', '10-12 10 Camp 120 Hat', '10-19 10 Camp 120 Hat']);
    });
  });

  group('FR-CAL-13 the other changed days of a series', () {
    const first = LocalDate(2026, 10, 12);

    /// The 19th is a gala, the 26th is an hour earlier, Nov 2 is on the Tuesday
    /// (the clocks have changed by then), and Nov 9 is off.
    setUp(() async {
      Future<void> one(LocalDate day, EventDraft Function(EventDraft d) change) => changeFrom(day, change, scope: EditScope.single);
      await one(const LocalDate(2026, 10, 19), (d) => d.copyWith(title: 'Gala', durationMinutes: 90));
      await one(const LocalDate(2026, 10, 26), (d) => d.copyWith(startMinute: 8 * 60));
      await one(const LocalDate(2026, 11, 2), (d) => d.copyWith(date: const LocalDate(2026, 11, 3)));
      await deleteDay(const LocalDate(2026, 11, 9));
    });

    for (final (what, change, before, after) in <(String, EventDraft Function(EventDraft), String, List<String>)>[
      (
        'a new name and note reach all but the one with its own name',
        (d) => d.copyWith(title: 'Dive', notes: 'Goggles'),
        '10-05 9 Dive 45 Goggles',
        ['10-12 9 Dive 45 Goggles', '10-19 9 Gala 90 Goggles', '10-26 8 Dive 45 Goggles', '11-03 9 Dive 45 Goggles', '11-16 9 Dive 45 Goggles'],
      ),
      (
        'a new time reaches those without their own',
        (d) => d.copyWith(startMinute: 10 * 60, durationMinutes: 60),
        '10-05 10 Swim 60',
        ['10-12 10 Swim 60', '10-19 10 Gala 90', '10-26 8 Swim 60', '11-03 10 Swim 60', '11-16 10 Swim 60'],
      ),
      (
        'another weekday takes along those that had none of their own',
        (d) => d.copyWith(date: first.addDays(2)),
        '10-07 9 Swim 45',
        ['10-14 9 Swim 45', '10-21 9 Gala 90', '10-28 8 Swim 45', '11-03 9 Swim 45', '11-18 9 Swim 45'],
      ),
      (
        'the weekday one of them was moved to already',
        (d) => d.copyWith(date: first.addDays(1)),
        '10-06 9 Swim 45',
        ['10-13 9 Swim 45', '10-20 9 Gala 90', '10-27 8 Swim 45', '11-03 9 Swim 45', '11-17 9 Swim 45'],
      ),
      (
        'every two weeks, those of the weeks between go',
        (d) => d.copyWith(date: first.addDays(1), rrule: 'FREQ=WEEKLY;INTERVAL=2;BYDAY=TU'),
        '',
        ['10-13 9 Swim 45', '10-27 8 Swim 45', '11-24 9 Swim 45'],
      ),
    ]) {
      test('this and following: $what', () async {
        await changeFrom(first, change);
        expect(await days(63), ['10-05 9 Swim 45', ...after, if (after.last.startsWith('11-1')) after.last.replaceFirstMapped(RegExp(r'11-(\d+)'), (d) => '11-${int.parse(d[1]!) + 7}')]);
      });

      if (before.isNotEmpty) {
        test('all events: $what', () async {
          await changeFrom(first, change, scope: EditScope.all);
          expect(await days(56), [before, ...after]);
        });
      }
    }

    test('all events: a week later, each is still the one of its day', () async {
      // As Google names a day's row.
      const id = 'google-26';
      final row = (await events()).firstWhere((e) => e.originalStartMs == time.msAt(const LocalDate(2026, 10, 26), 9));
      await m.commit([
        op()('events', row.id, const {}, kind: OpKind.delete),
        op()('events', id, {'title': 'Test', 'start_ms': row.startMs, 'end_ms': row.endMs, 'recurring_parent_id': masterId, 'original_start_ms': row.originalStartMs, 'source_id': 'cal'}),
      ]);
      await changeFrom(first, (d) => d.copyWith(date: first.addDays(7)), scope: EditScope.all);
      expect(await days(63), ['10-12 9 Swim 45', '10-19 9 Swim 45', '10-26 9 Gala 90', '11-02 8 Test 45', '11-03 9 Swim 45', '11-23 9 Swim 45']);
      // One row a day, and none both dropped and changed.
      final changed = [for (final e in await events()) if (e.recurringParentId == masterId && !e.deleted) e];
      expect(changed.map((e) => time.dateOfMs(e.originalStartMs!).iso.substring(5)), unorderedEquals(['10-26', '11-02', '11-09']));
      expect(changed.firstWhere((e) => e.title == 'Gala').id, id, reason: 'the 26th is that row in Google');
    });

    test('all events: a change that leaves a changed day as it is doesn’t write it', () async {
      final o = (await week(monday)).first;
      final rows = await events();
      final series = await master();
      final d = EventDraft.fromOccurrence(o, time, master: series).copyWith(title: 'Dive');
      final ops = updateEventOps(op(), o, d, EditScope.all, time, master: series, exceptions: [for (final e in rows) if (e.recurringParentId == masterId) e]);
      expect(ops.skip(1).map((o) => o.fields.keys.toList()), everyElement(['title']));
      expect(ops, hasLength(3), reason: 'the series, the 26th and Nov 2, but not the gala');
    });

    test('an all-day series that gets a time', () async {
      const d = EventDraft(title: 'Camp', date: monday, sourceId: 'cal', allDay: true, rrule: 'FREQ=WEEKLY;COUNT=5;BYDAY=MO');
      await m.commit([for (final e in await events()) op()('events', e.id, const {}, kind: OpKind.delete), ...createEventOps(op(), d, time, id: 'camp')]);
      await changeFrom(const LocalDate(2026, 10, 19), (d) => d.copyWith(title: 'Hike', date: const LocalDate(2026, 10, 20)), scope: EditScope.single);
      await changeFrom(const LocalDate(2026, 11, 2), (d) => d.copyWith(title: 'Show', allDay: false, startMinute: 17 * 60), scope: EditScope.single);
      await changeFrom(first, (d) => d.copyWith(notes: 'Hat'));
      expect(await starts(), ['10-05 all day', '10-12 all day', '10-20 all day', '10-26 all day', '11-02 17']);
      await changeFrom(first, (d) => d.copyWith(allDay: false, startMinute: 10 * 60));
      expect(await days(63), ['10-05 0 Camp 1440', '10-12 10 Camp 60 Hat', '10-20 10 Hike 60 Hat', '10-26 10 Camp 60 Hat', '11-02 17 Show 60 Hat']);
    });
  });

  group('FR-CAL-13 the last day of a series with an end date', () {
    const last = LocalDate(2026, 10, 19);
    Future<String> until() async => [for (final e in await events()) if (!e.deleted && (e.rrule ?? '').contains('UNTIL')) e].last.rrule!.split('UNTIL=').last;

    for (final (what, end, tuesday, hourLater) in [
      ('a date', '20261019', '20261020', '20261019'),
      ('its exact start', '20261019T150000Z', '20261020T150000Z', '20261019T160000Z'),
      ('the end of its day, as Google has it', '20261020T055959Z', '20261020T150000Z', '20261020T055959Z'),
    ]) {
      for (final scope in [EditScope.following, EditScope.all]) {
        test('${scope.name}: it moves to a later day or time and stays ($what)', () async {
          await rule('FREQ=WEEKLY;UNTIL=$end;BYDAY=MO');
          await changeFrom(last, (d) => d.copyWith(startMinute: 10 * 60), scope: scope);
          expect(await starts(), scope == EditScope.all ? ['10-05 10', '10-12 10', '10-19 10'] : ['10-05 9', '10-12 9', '10-19 10']);
          expect(await until(), startsWith(hourLater));

          await changeFrom(last, (d) => d.copyWith(date: last.addDays(1), startMinute: 9 * 60), scope: scope);
          expect(await starts(), scope == EditScope.all ? ['10-06 9', '10-13 9', '10-20 9'] : ['10-05 9', '10-12 9', '10-20 9']);
          expect(await until(), startsWith(tuesday));
        });
      }
    }

    for (final scope in [EditScope.following, EditScope.all]) {
      test('${scope.name}: the end stays while no day is after it', () async {
        await rule('FREQ=WEEKLY;UNTIL=20261022T055959Z;BYDAY=MO');
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(date: const LocalDate(2026, 10, 14)), scope: scope);
        expect(await dates(63), scope == EditScope.all ? '10-07 10-14 10-21' : '10-05 10-14 10-21');
        await changeFrom(const LocalDate(2026, 10, 14), (d) => d.copyWith(date: const LocalDate(2026, 10, 13), startMinute: 8 * 60), scope: scope);
        expect(await starts(), scope == EditScope.all ? ['10-06 8', '10-13 8', '10-20 8'] : ['10-05 9', '10-13 8', '10-20 8']);
        expect(await until(), '20261022T055959Z;BYDAY=TU');
      });

      test('${scope.name}: changed before, it comes along', () async {
        await rule('FREQ=WEEKLY;UNTIL=20261019T150000Z;BYDAY=MO');
        await changeFrom(last, (d) => d.copyWith(title: 'Gala', durationMinutes: 90), scope: EditScope.single);
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(date: const LocalDate(2026, 10, 13)), scope: scope);
        expect(await days(63), [if (scope == EditScope.all) '10-06 9 Swim 45' else '10-05 9 Swim 45', '10-13 9 Swim 45', '10-20 9 Gala 90']);
        // From that day itself.
        await changeFrom(const LocalDate(2026, 10, 20), (d) => d.copyWith(date: const LocalDate(2026, 10, 21)), scope: scope);
        expect((await days(63)).last, '10-21 9 Gala 90');
        expect(await days(63), hasLength(3));
      });

      test('${scope.name}: deleted before, it stays deleted', () async {
        await rule('FREQ=WEEKLY;UNTIL=20261019;BYDAY=MO');
        await deleteDay(last);
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(date: const LocalDate(2026, 10, 13)), scope: scope);
        expect(await dates(63), scope == EditScope.all ? '10-06 10-13' : '10-05 10-13');
      });

      test('${scope.name}: in an all-day series', () async {
        const d = EventDraft(title: 'Camp', date: monday, sourceId: 'cal', allDay: true, rrule: 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20261019');
        await m.commit([op()('events', masterId, const {}, kind: OpKind.delete), ...createEventOps(op(), d, time, id: 'camp')]);
        await changeFrom(last, (d) => d.startingOn(last.addDays(7)), scope: scope);
        expect(await dates(63), scope == EditScope.all ? '10-12 10-19 10-26' : '10-05 10-12 10-26');
        expect(await until(), '20261026');
      });

      test('${scope.name}: with several weekdays, only the days it had', () async {
        await rule('FREQ=WEEKLY;UNTIL=20261021;BYDAY=TU,TH', from: const LocalDate(2026, 10, 6));
        await changeFrom(const LocalDate(2026, 10, 13), (d) => d.copyWith(date: const LocalDate(2026, 10, 16)), scope: scope);
        // Not Thursday the 22nd: it was after the end before.
        expect(await dates(63), scope == EditScope.all ? '10-08 10-09 10-15 10-16 10-23' : '10-06 10-08 10-15 10-16 10-23');
      });
    }

    test('all events: a series of years, by the day and by the month', () async {
      await rule('FREQ=DAILY;UNTIL=20301019T150000Z');
      await changeFrom(monday, (d) => d.copyWith(startMinute: 10 * 60), scope: EditScope.all);
      expect(await until(), '20301019T160000Z');
      await rule('FREQ=MONTHLY;UNTIL=20301008;BYDAY=2TU', from: const LocalDate(2026, 10, 13));
      await changeFrom(const LocalDate(2026, 10, 13), (d) => d.copyWith(date: const LocalDate(2026, 10, 14)), scope: EditScope.all);
      expect(await until(), '20301009;BYDAY=2WE');
    });
  });

  group('FR-CAL-13 a series made in another time zone', () {
    /// Tuesdays 8:00 in Tokyo are Mondays 17:00 in Denver, and 16:00 from
    /// November 1 on: only Denver's clocks change.
    Future<void> tokyo(String rrule, {LocalDate from = const LocalDate(2026, 10, 6), int hour = 8, int minute = 0}) {
      final start = HouseholdTime.named('Asia/Tokyo').msAt(from, hour, minute);
      return m.commit([op()('events', masterId, {'tz': 'Asia/Tokyo', 'rrule': rrule, 'start_ms': start, 'end_ms': start + 45 * 60000})]);
    }

    /// The last row that is a series, as "Asia/Tokyo FREQ=WEEKLY;BYDAY=TU".
    Future<String> series() async => [for (final e in await events()) if (!e.deleted && (e.rrule ?? '').isNotEmpty) '${e.tz} ${e.rrule}'].last;

    setUp(() => tokyo('FREQ=WEEKLY;BYDAY=TU'));

    for (final scope in [EditScope.following, EditScope.all]) {
      final all = scope == EditScope.all;

      test('${scope.name}: a new name or length leaves its days and times', () async {
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(title: 'Call'), scope: scope);
        expect(await days(49), ['10-05 17 ${all ? 'Call' : 'Swim'} 45', '10-12 17 Call 45', '10-19 17 Call 45', '10-26 17 Call 45', '11-02 16 Call 45', '11-09 16 Call 45']);
        await changeFrom(const LocalDate(2026, 11, 2), (d) => d.copyWith(durationMinutes: 60), scope: scope);
        expect((await days(49)).skip(3), ['10-26 17 Call ${all ? 60 : 45}', '11-02 16 Call 60', '11-09 16 Call 60']);
        expect(await series(), 'Asia/Tokyo FREQ=WEEKLY;BYDAY=TU');
      });

      test('${scope.name}: with a new time it is the household’s, on the same day', () async {
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(startMinute: 18 * 60), scope: scope);
        expect(await starts(42), ['10-05 ${all ? 18 : 17}', '10-12 18', '10-19 18', '10-26 18', '11-02 18', '11-09 18']);
        expect(await series(), 'America/Denver FREQ=WEEKLY;BYDAY=MO');
      });

      test('${scope.name}: from a day in winter, it gets the time that day is given', () async {
        await changeFrom(const LocalDate(2026, 11, 2), (d) => d.copyWith(startMinute: 16 * 60 + 30, durationMinutes: 30), scope: scope);
        final occ = await week(monday, 42);
        expect(occ.map((o) => time.minuteOfDay(o.startMs)), [for (var i = 0; i < 4; i++) all ? 990 : 1020, 990, 990]);
      });

      test('${scope.name}: a new day moves its rule', () async {
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(date: const LocalDate(2026, 10, 14)), scope: scope);
        expect(await starts(35), ['10-0${all ? 7 : 5} 17', '10-14 17', '10-21 17', '10-28 17', '11-04 17']);
        expect(await series(), 'America/Denver FREQ=WEEKLY;BYDAY=WE');
      });

      test('${scope.name}: a rule picked for it is about the household’s days', () async {
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(rrule: 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO'), scope: scope);
        expect(await starts(42), all ? ['10-05 17', '10-19 17', '11-02 17'] : ['10-05 17', '10-12 17', '10-26 17', '11-09 17']);
      });

      test('${scope.name}: on several weekdays', () async {
        await tokyo('FREQ=WEEKLY;BYDAY=TU,TH');
        await deleteDay(const LocalDate(2026, 10, 21));
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(title: 'Call'), scope: scope);
        expect(await dates(), '10-05 10-07 10-12 10-14 10-19 10-26 10-28');
        await changeFrom(const LocalDate(2026, 10, 14), (d) => d.copyWith(date: const LocalDate(2026, 10, 15)), scope: scope);
        expect(await dates(), all ? '10-05 10-08 10-12 10-15 10-19 10-26 10-29' : '10-05 10-07 10-12 10-15 10-19 10-26 10-29');
        expect(await series(), 'America/Denver FREQ=WEEKLY;BYDAY=MO,TH');
      });

      test('${scope.name}: every two weeks, its days stay in the same weeks', () async {
        // Mondays and Fridays in Tokyo: Sundays and Thursdays in Denver.
        await tokyo('FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,FR', from: const LocalDate(2026, 10, 5));
        Future<String> from(LocalDate first) async => [for (final o in await week(first, 42)) time.dateOfMs(o.startMs).iso.substring(5)].join(' ');
        const sunday = LocalDate(2026, 10, 4);
        expect(await from(sunday), '10-04 10-08 10-18 10-22 11-01 11-05');
        await changeFrom(const LocalDate(2026, 10, 18), (d) => d.copyWith(startMinute: 18 * 60), scope: scope);
        expect(await from(sunday), '10-04 10-08 10-18 10-22 11-01 11-05');
        expect(await series(), 'America/Denver FREQ=WEEKLY;INTERVAL=2;BYDAY=TH,SU;WKST=SU');
        await changeFrom(const LocalDate(2026, 10, 22), (d) => d.copyWith(date: const LocalDate(2026, 10, 25)), scope: scope);
        expect(await from(sunday), all ? '10-04 10-11 10-18 10-25 11-01 11-08' : '10-04 10-08 10-18 10-25 11-01 11-08');
        expect(await series(), 'America/Denver FREQ=WEEKLY;BYDAY=SU');
      });

      test('${scope.name}: changed and deleted days stay so', () async {
        await changeFrom(const LocalDate(2026, 10, 19), (d) => d.copyWith(title: 'Gala', startMinute: 12 * 60), scope: EditScope.single);
        await changeFrom(const LocalDate(2026, 10, 26), (d) => d.copyWith(allDay: true), scope: EditScope.single);
        await changeFrom(const LocalDate(2026, 11, 9), (d) => d.copyWith(title: 'Test'), scope: EditScope.single);
        await deleteDay(const LocalDate(2026, 11, 2));
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(notes: 'Hat'), scope: scope);
        final first = '10-05 17 Swim 45${all ? ' Hat' : ''}';
        expect(await days(56), [first, '10-12 17 Swim 45 Hat', '10-19 12 Gala 45 Hat', '10-26 0 Swim 1440 Hat', '11-09 16 Test 45 Hat', '11-16 16 Swim 45 Hat']);

        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(date: const LocalDate(2026, 10, 13), startMinute: 18 * 60), scope: scope);
        expect(await days(56), [all ? '10-06 18 Swim 45 Hat' : first, '10-13 18 Swim 45 Hat', '10-20 12 Gala 45 Hat', '10-27 0 Swim 1440 Hat', '11-10 18 Test 45 Hat', '11-17 18 Swim 45 Hat']);
      });

      test('${scope.name}: from a changed day', () async {
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(title: 'Gala', startMinute: 12 * 60), scope: EditScope.single);
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(notes: 'Hat'), scope: scope);
        expect(await days(42), [
          '10-05 17 Swim 45${all ? ' Hat' : ''}', '10-12 12 Gala 45 Hat', '10-19 17 Swim 45 Hat', '10-26 17 Swim 45 Hat', '11-02 16 Swim 45 Hat', //
        ]);
        await changeFrom(const LocalDate(2026, 10, 12), (d) => d.copyWith(startMinute: 13 * 60), scope: scope);
        expect((await days(42)).skip(1), ['10-12 13 Gala 45 Hat', '10-19 13 Swim 45 Hat', '10-26 13 Swim 45 Hat', '11-02 13 Swim 45 Hat']);
      });

      test('${scope.name}: it ends on the same day', () async {
        for (final end in ['20261020', '20261020T145959Z', '20261019T230000Z']) {
          for (final minute in [6 * 60, 22 * 60]) {
            await m.commit([for (final e in await events()) if (e.id != masterId && !e.deleted) op()('events', e.id, const {}, kind: OpKind.delete)]);
            await tokyo('FREQ=DAILY;UNTIL=$end', from: const LocalDate(2026, 10, 16));
            expect(await dates(), '10-15 10-16 10-17 10-18 10-19');
            await changeFrom(const LocalDate(2026, 10, 17), (d) => d.copyWith(startMinute: minute), scope: scope);
            expect(await dates(), '10-15 10-16 10-17 10-18 10-19', reason: '$end at $minute');
          }
        }
      });

      test('${scope.name}: with a count', () async {
        await tokyo('FREQ=WEEKLY;COUNT=6;BYDAY=TU');
        await changeFrom(const LocalDate(2026, 10, 19), (d) => d.copyWith(title: 'Call'), scope: scope);
        expect(await dates(70), '10-05 10-12 10-19 10-26 11-02 11-09');
        await changeFrom(const LocalDate(2026, 10, 26), (d) => d.copyWith(date: const LocalDate(2026, 10, 27)), scope: scope);
        expect(await dates(70), all ? '10-06 10-13 10-20 10-27 11-03 11-10' : '10-05 10-12 10-19 10-27 11-03 11-10');
      });

      test('${scope.name}: its day is another one only in winter', () async {
        // Tuesdays 15:30 in Tokyo: 0:30 in Denver, then Mondays 23:30.
        await tokyo('FREQ=WEEKLY;BYDAY=TU', hour: 15, minute: 30);
        const were = ['10-06 0', '10-13 0', '10-20 0', '10-27 0', '11-02 23', '11-09 23', '11-16 23'];
        expect(await starts(49), were);
        await changeFrom(const LocalDate(2026, 11, 9), (d) => d.copyWith(title: 'Call'), scope: scope);
        expect(await starts(49), were);
        await changeFrom(const LocalDate(2026, 11, 9), (d) => d.copyWith(startMinute: 20 * 60), scope: scope);
        expect(await starts(49), all ? ['10-05 20', '10-12 20', '10-19 20', '10-26 20', '11-02 20', '11-09 20', '11-16 20'] : [...were.take(5), '11-09 20', '11-16 20']);
      });
    }

    test('a changed day put back at the series’ time is a plain one again', () async {
      await changeFrom(const LocalDate(2026, 11, 2), (d) => d.copyWith(startMinute: 12 * 60), scope: EditScope.single);
      await changeFrom(const LocalDate(2026, 11, 2), (d) => d.copyWith(startMinute: 16 * 60), scope: EditScope.all);
      expect(await starts(35), ['10-05 17', '10-12 17', '10-19 17', '10-26 17', '11-02 16']);
      expect(await series(), 'Asia/Tokyo FREQ=WEEKLY;BYDAY=TU');
    });

    test('all events: a monthly one', () async {
      await tokyo('FREQ=MONTHLY;BYDAY=2TU', from: const LocalDate(2026, 10, 13));
      await changeFrom(const LocalDate(2026, 11, 9), (d) => d.copyWith(startMinute: 18 * 60), scope: EditScope.all);
      expect(await starts(80), ['10-12 18', '11-09 18', '12-14 18']);
    });

    test('the editor has its rule in the household’s days', () async {
      final d = EventDraft.fromOccurrence((await week(monday)).first, time, master: await master());
      expect((d.date, d.rrule), (monday, buildRrule(RepeatPreset.weekly, monday)));
    });
  });

  test('FR-CAL-13 all events: moving the series shifts every instance', () async {
    final first = (await week(monday)).first;
    final d = EventDraft.fromOccurrence(first, time, master: await master()).copyWith(startMinute: 16 * 60);
    await m.commit(updateEventOps(op(), first, d, EditScope.all, time, master: await master()));
    final occ = await week(monday);
    expect(occ, hasLength(3));
    expect(occ.every((o) => time.minuteOfDay(o.startMs) == 16 * 60), isTrue);
  });

  test('FR-CAL-13 all events: a series given another calendar takes its changed days along', () async {
    final occ = await week(monday);
    await m.commit(updateEventOps(op(), occ[1], EventDraft.fromOccurrence(occ[1], time, master: await master()).copyWith(title: 'Gala'), EditScope.single, time, master: await master()));
    await m.commit(deleteEventOps(op(), occ[2], EditScope.single, time, master: await master()));
    final exceptions = (await events()).where((e) => e.recurringParentId == masterId).toList();
    final d = EventDraft.fromOccurrence(occ[0], time, master: await master()).copyWith(sourceId: 'other');
    await m.commit(updateEventOps(op(), occ[0], d, EditScope.all, time, master: await master(), exceptions: exceptions));
    expect((await events()).map((e) => e.sourceId), ['other', 'other', 'other']);
    expect((await week(monday)).map((o) => o.event.title), ['Swim', 'Gala']);
  });

  test('FR-CAL-13 delete this event hides only that instance', () async {
    final second = (await week(monday))[1];
    await m.commit(deleteEventOps(op(), second, EditScope.single, time, master: await master()));
    final occ = await week(monday);
    expect(occ.map((o) => time.dateOfMs(o.startMs)), [monday, monday.addDays(14)]);
  });

  test('FR-CAL-13 delete this and following ends the series', () async {
    final third = (await week(monday))[2];
    await m.commit(deleteEventOps(op(), third, EditScope.following, time, master: await master()));
    expect((await week(monday, 42)).map((o) => time.dateOfMs(o.startMs)), [monday, monday.addDays(7)]);
  });

  test('FR-CAL-13 delete all removes the series and its exceptions', () async {
    final second = (await week(monday))[1];
    final d = EventDraft.fromOccurrence(second, time, master: await master()).copyWith(title: 'Changed');
    await m.commit(updateEventOps(op(), second, d, EditScope.single, time, master: await master()));
    final exceptions = (await events()).where((e) => e.recurringParentId == masterId).toList();
    await m.commit(deleteEventOps(op(), second, EditScope.all, time, master: await master(), exceptions: exceptions));
    expect(await week(monday), isEmpty);
  });

  test('FR-CAL-13 delete this event hides a day that was changed and put back before', () async {
    const day = LocalDate(2026, 10, 12);
    await changeFrom(day, (d) => d.copyWith(startMinute: 8 * 60), scope: EditScope.single);
    await changeFrom(day, (d) => d.copyWith(startMinute: 9 * 60), scope: EditScope.single);
    // Moved away and back, the series drops the day's own row.
    await changeFrom(monday, (d) => d.copyWith(startMinute: 10 * 60), scope: EditScope.all);
    await changeFrom(monday, (d) => d.copyWith(startMinute: 9 * 60), scope: EditScope.all);
    expect((await events()).singleWhere((e) => e.id == exceptionId(masterId, time.msAt(day, 9))).deleted, isTrue);
    await deleteDay(day);
    expect(await dates(21), '10-05 10-19');
  });

  group('FR-CAL-13 Undo', () {
    const plain = LocalDate(2026, 10, 12), gala = LocalDate(2026, 10, 19);

    /// The rows there are, without their clocks.
    Future<Map<String, Map<String, Object?>>> rows() async => {
          for (final e in await events())
            if (!e.deleted) e.id: {for (final MapEntry(:key, :value) in e.toJson().entries) if (!key.startsWith('sync')) key: value},
        };

    /// Commits what [change] makes of the series' day [on], and returns its Undo.
    Future<Future<void> Function()> commit(LocalDate on, List<Op> Function(Occurrence o, Event series, List<Event> exceptions) change) async {
      final o = (await week(monday, 120)).firstWhere((o) => time.dateOfMs(o.startMs) == on);
      final before = await events();
      final ops = change(o, before.firstWhere((e) => e.id == masterId), [for (final e in before) if (e.recurringParentId == masterId && !e.deleted) e]);
      await m.commit(ops);
      return () => m.commit(undoEventOps(op(), ops, before));
    }

    List<Op> Function(Occurrence, Event, List<Event>) edit(EditScope scope, EventDraft Function(EventDraft d) change) => (o, series, exceptions) =>
        updateEventOps(op(), o, change(EventDraft.fromOccurrence(o, time, master: series)), scope, time, master: series, exceptions: exceptions);
    List<Op> Function(Occurrence, Event, List<Event>) delete(EditScope scope) =>
        (o, series, exceptions) => deleteEventOps(op(), o, scope, time, master: series, exceptions: exceptions);

    // A series with a renamed day, a deleted one and one on another date.
    setUp(() async {
      await changeFrom(gala, (d) => d.copyWith(title: 'Gala', notes: 'Goggles'), scope: EditScope.single);
      await deleteDay(const LocalDate(2026, 10, 26));
      await changeFrom(const LocalDate(2026, 11, 2), (d) => d.copyWith(date: const LocalDate(2026, 11, 3)), scope: EditScope.single);
    });

    for (final scope in EditScope.values) {
      for (final (from, on) in const [('a plain day', plain), ('a changed day', gala), ('the first day', monday)]) {
        for (final (what, change) in <(String, List<Op> Function(Occurrence, Event, List<Event>))>[
          ('a new name', edit(scope, (d) => d.copyWith(title: 'Dive', icon: '🤿', profileIds: ['p-ava']))),
          ('a new time', edit(scope, (d) => d.copyWith(startMinute: 7 * 60))),
          ('another weekday', edit(scope, (d) => d.copyWith(date: d.date.addDays(1)))),
          ('a week later', edit(scope, (d) => d.copyWith(date: d.date.addDays(7)))),
          ('all day', edit(scope, (d) => d.copyWith(allDay: true))),
          ('another calendar', edit(scope, (d) => d.copyWith(sourceId: 'work'))),
          if (scope != EditScope.single) ('no more repeats', edit(scope, (d) => d.copyWith(clearRrule: true))),
          ('deleted', delete(scope)),
        ]) {
          test('${scope.name}, from $from: $what', () async {
            final before = await rows();
            final undo = await commit(on, change);
            expect(await rows(), isNot(before));
            await undo();
            expect(await rows(), before);
          });
        }
      }
    }

    test('a changed day comes back after Google said it was cancelled', () async {
      final shown = await dates(35);
      final undo = await commit(plain, delete(EditScope.following));
      final row = exceptionId(masterId, time.msAt(gala, 9));
      await m.commit([op()('events', row, {'status': 'cancelled', 'deleted': false})]);
      await undo();
      expect(await dates(35), shown);
      expect((await events()).singleWhere((e) => e.id == row).title, 'Gala');
    });

    test('what someone else changed since stays', () async {
      final undo = await commit(plain, edit(EditScope.single, (d) => d.copyWith(title: 'Dive')));
      final cancelled = await commit(gala, delete(EditScope.single));
      await m.commit([op()('events', exceptionId(masterId, time.msAt(gala, 9)), {'location': 'Pool'})]);
      await cancelled();
      await undo();
      final day = (await events()).singleWhere((e) => e.id == exceptionId(masterId, time.msAt(gala, 9)));
      expect((day.status, day.title, day.location), ('confirmed', 'Gala', 'Pool'));
    });
  });

  test('rruleWithUntil replaces COUNT and earlier UNTIL values', () {
    expect(rruleWithUntil('FREQ=WEEKLY;COUNT=10;BYDAY=MO', '20261012T150000Z'), 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20261012T150000Z');
    expect(rruleWithUntil('RRULE:FREQ=DAILY;UNTIL=20270101', '20261231'), 'RRULE:FREQ=DAILY;UNTIL=20261231');
  });

  test('all-day drafts store dates and household-midnight instants', () {
    final f = const EventDraft(title: 'Trip', date: LocalDate(2026, 10, 10), endDate: LocalDate(2026, 10, 13), allDay: true, sourceId: 'cal').fields(time);
    expect(f['start_date'], '2026-10-10');
    expect(f['end_date'], '2026-10-13');
    expect(f['start_ms'], time.startOfDayMs(const LocalDate(2026, 10, 10)));
  });
}
