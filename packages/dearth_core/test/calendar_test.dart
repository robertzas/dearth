import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

Event ev({
  required String id,
  String title = 'Event',
  int startMs = 0,
  int endMs = 0,
  bool allDay = false,
  String? startDate,
  String? endDate,
  String? rrule,
  String exdates = '[]',
  String? parent,
  int? originalStartMs,
  String status = 'confirmed',
  String? tz,
}) =>
    Event(
      id: id,
      syncClock: '{}',
      syncHlc: '',
      syncSeq: 0,
      deleted: false,
      sourceId: 'local',
      title: title,
      startMs: startMs,
      endMs: endMs,
      allDay: allDay,
      startDate: startDate,
      endDate: endDate,
      tz: tz,
      rrule: rrule,
      exdates: exdates,
      recurringParentId: parent,
      originalStartMs: originalStartMs,
      countdown: false,
      reminders: '[]',
      profileIds: '[]',
      status: status,
    );

void main() {
  final denver = HouseholdTime.named('America/Denver');
  int at(LocalDate d, int h, [int m = 0]) => denver.msAt(d, h, m);

  group('FR-CAL-23: recurrence expansion', () {
    test('weekly 9 am stays 9 am across the DST change', () {
      const first = LocalDate(2026, 10, 20); // Tuesday, MDT
      final master = ev(
        id: 'swim',
        startMs: at(first, 9),
        endMs: at(first, 10),
        rrule: 'RRULE:FREQ=WEEKLY;BYDAY=TU',
        tz: 'America/Denver',
      );
      final occ = RecurrenceExpander(denver).expand(
        [master],
        fromMs: at(const LocalDate(2026, 10, 19), 0),
        toMs: at(const LocalDate(2026, 11, 12), 0),
      );
      expect(occ.map((o) => denver.dateOfMs(o.startMs).iso), ['2026-10-20', '2026-10-27', '2026-11-03', '2026-11-10']);
      for (final o in occ) {
        expect(denver.minuteOfDay(o.startMs), 9 * 60);
        expect(o.durationMs, 3600 * 1000);
        expect(o.recurring, isTrue);
      }
    });

    test('EXDATE, moved and cancelled exceptions', () {
      const d1 = LocalDate(2026, 10, 5); // Monday
      final master = ev(
        id: 'm',
        title: 'Daycare',
        startMs: at(d1, 8),
        endMs: at(d1, 8, 30),
        rrule: 'FREQ=DAILY;COUNT=5',
        exdates: '[${at(d1.addDays(1), 8)}]',
      );
      final moved = ev(
        id: 'x1',
        title: 'Daycare (late)',
        startMs: at(d1.addDays(2), 9),
        endMs: at(d1.addDays(2), 9, 30),
        parent: 'm',
        originalStartMs: at(d1.addDays(2), 8),
      );
      final cancelled = ev(
        id: 'x2',
        parent: 'm',
        originalStartMs: at(d1.addDays(3), 8),
        status: 'cancelled',
      );
      final occ = RecurrenceExpander(denver).expand(
        [master, moved, cancelled],
        fromMs: at(d1, 0),
        toMs: at(d1.addDays(7), 0),
      );
      expect(
        occ.map((o) => '${denver.dateOfMs(o.startMs).day}@${denver.minuteOfDay(o.startMs) ~/ 60} ${o.event.title}'),
        ['5@8 Daycare', '7@9 Daycare (late)', '9@8 Daycare'],
      );
    });

    test('UTC UNTIL includes the last local instance', () {
      const d1 = LocalDate(2026, 6, 1);
      // Last instance June 3 at 18:00 MDT == June 4 00:00Z.
      final master = ev(id: 'u', startMs: at(d1, 18), endMs: at(d1, 19), rrule: 'FREQ=DAILY;UNTIL=20260604T000000Z');
      final occ = RecurrenceExpander(denver).expand([master], fromMs: at(d1, 0), toMs: at(d1.addDays(10), 0));
      expect(occ.length, 3);
    });

    test('yearly all-day birthday and multi-day all-day events', () {
      final bday = ev(id: 'b', title: "Ava's birthday", allDay: true, startDate: '2024-04-12', endDate: '2024-04-13', rrule: 'FREQ=YEARLY');
      final trip = ev(id: 't', title: 'Trip', allDay: true, startDate: '2026-04-10', endDate: '2026-04-14');
      final ex = RecurrenceExpander(denver);
      final occ = ex.expand([bday, trip], fromMs: at(const LocalDate(2026, 4, 1), 0), toMs: at(const LocalDate(2026, 5, 1), 0));
      expect(occ.map((o) => o.startDate!.iso), ['2026-04-10', '2026-04-12']);
      final trip0 = occ.first;
      expect(trip0.isMultiDay, isTrue);
      expect(trip0.daysTouched(denver).map((d) => d.day), [10, 11, 12, 13]);
      expect(ex.forDay([bday, trip], const LocalDate(2026, 4, 13)).map((o) => o.event.id), ['t']);
    });

    test('a window years into a series matches the walk from its first instance', () {
      // The expander seeds its walk near the window (whole periods from the
      // start, a COUNT turned into its last instance); the reference walks
      // every instance from the start and keeps those overlapping the window.
      const rules = [
        'FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH',
        'FREQ=WEEKLY;INTERVAL=3',
        'FREQ=DAILY;INTERVAL=3',
        'FREQ=DAILY;INTERVAL=2;COUNT=500',
        'FREQ=WEEKLY;COUNT=200;BYDAY=MO,WE',
        'FREQ=MONTHLY;INTERVAL=2',
        'FREQ=MONTHLY',
        'FREQ=MONTHLY;INTERVAL=2;BYDAY=-1FR',
        'FREQ=MONTHLY;BYDAY=1TU',
        'FREQ=MONTHLY;BYSETPOS=-1;BYDAY=MO,TU,WE,TH,FR',
        'FREQ=MONTHLY;INTERVAL=4;COUNT=30',
        'FREQ=YEARLY',
        'FREQ=YEARLY;INTERVAL=2;BYMONTH=3',
        'FREQ=WEEKLY;INTERVAL=2;BYDAY=SA;UNTIL=20280101T000000Z',
        'FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=TU,SU',
        'FREQ=WEEKLY;INTERVAL=3;WKST=TH;BYDAY=MO,WE,TH;UNTIL=20270305T000000Z',
        'FREQ=WEEKLY;INTERVAL=2;WKST=SU;COUNT=300;BYDAY=SU,FR',
      ];
      // Jan 31 and Feb 29 starts catch month-day clamping; 23:30 catches
      // the day boundary; the windows cross both DST changes.
      final starts = [(const LocalDate(2019, 1, 31), 9), (const LocalDate(2020, 2, 29), 23), (const LocalDate(2017, 6, 6), 0)];
      final windows = [
        (const LocalDate(2026, 3, 2), 14),
        (const LocalDate(2026, 10, 26), 21),
        (const LocalDate(2027, 2, 22), 42),
        (const LocalDate(2021, 12, 27), 7),
        (const LocalDate(2019, 2, 1), 400),
      ];
      final full = RecurrenceExpander(denver, maxInstancesPerEvent: 100000);
      final ex = RecurrenceExpander(denver);
      for (final rule in rules) {
        for (final (d, h) in starts) {
          for (final allDay in [false, true]) {
            final e = allDay
                ? ev(id: 'r', allDay: true, startDate: d.iso, endDate: d.addDays(2).iso, rrule: rule)
                : ev(id: 'r', startMs: at(d, h, 30), endMs: at(d, h + 1), rrule: rule, tz: 'America/Denver');
            final all = full.expand([e], fromMs: 0, toMs: at(const LocalDate(2030, 1, 1), 0));
            for (final (w, days) in windows) {
              final from = at(w, 0), to = at(w.addDays(days), 0);
              final want = [for (final o in all) if (o.startMs < to && (o.endMs > o.startMs ? o.endMs : o.startMs + 1) > from) o.startMs];
              final got = ex.expand([e], fromMs: from, toMs: to).map((o) => o.startMs).toList();
              expect(got, want, reason: '$rule from ${d.iso} ${allDay ? 'all day' : '$h:30'}, window ${w.iso} +$days');
            }
          }
        }
      }
    });

    test('weeks can start on any day: every second one has other days then', () {
      List<String> dates(String rule, {bool allDay = false, LocalDate from = const LocalDate(2026, 10, 6), int days = 28}) {
        final e = allDay ? ev(id: 'r', allDay: true, startDate: from.iso, rrule: rule) : ev(id: 'r', startMs: at(from, 20), endMs: at(from, 21), rrule: rule);
        return [for (final o in RecurrenceExpander(denver).expand([e], fromMs: at(from, 0), toMs: at(from.addDays(days), 0))) denver.dateOfMs(o.startMs).iso.substring(5)];
      }

      // The example of RFC 5545, in another year. Google writes WKST=SU.
      for (final allDay in [false, true]) {
        expect(dates('FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=MO', allDay: allDay), ['10-06', '10-11', '10-20', '10-25']);
        expect(dates('RRULE:FREQ=WEEKLY;WKST=SU;INTERVAL=2;COUNT=4;BYDAY=TU,SU', allDay: allDay), ['10-06', '10-18', '10-20', '11-01']);
        expect(dates('FREQ=WEEKLY;WKST=SU;UNTIL=20261018;INTERVAL=2;BYDAY=TU,SU', allDay: allDay), ['10-06', '10-18']);
      }
      expect(dates('FREQ=WEEKLY;WKST=SU;UNTIL=20261019T015959Z;INTERVAL=2;BYDAY=TU,SU'), ['10-06'], reason: '19:59:59, a second before it starts');
      expect(parseRrule('FREQ=WEEKLY;WKST=SU;UNTIL=20261018T200000;BYDAY=SU', locationOrUtc('UTC'))!.until, DateTime.utc(2026, 10, 18, 20));
      // Where the weeks don't matter, their start changes nothing.
      for (final rule in ['FREQ=WEEKLY;BYDAY=TU,SU', 'FREQ=WEEKLY;INTERVAL=2', 'FREQ=WEEKLY;BYMONTH=10;BYDAY=SA,SU', 'FREQ=MONTHLY;BYDAY=1TU,3SU', 'FREQ=DAILY;INTERVAL=3']) {
        expect(dates(rule), hasLength(greaterThan(1)), reason: rule);
        for (final day in ['SU', 'MO', 'TH']) {
          expect(dates('$rule;WKST=$day'), dates(rule), reason: '$rule from $day');
        }
      }
      expect(isDueOn('FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=TU,SU', const LocalDate(2026, 10, 6), const LocalDate(2026, 10, 18)), isTrue);
      expect(isDueOn('FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=TU,SU', const LocalDate(2026, 10, 6), const LocalDate(2026, 10, 11)), isFalse);
    });

    test('a window before the series starts is empty; perSeries keeps the next ones', () {
      const d = LocalDate(2027, 1, 5);
      final m = ev(id: 'm', startMs: at(d, 9), endMs: at(d, 10), rrule: 'FREQ=WEEKLY;INTERVAL=2');
      final day = ev(id: 'd', allDay: true, startDate: d.iso, endDate: d.addDays(1).iso, rrule: 'FREQ=DAILY');
      expect(RecurrenceExpander(denver).expand([m, day], fromMs: at(d.addDays(-30), 0), toMs: at(d, 0)), isEmpty);
      final next = RecurrenceExpander(denver).expand([m, day], fromMs: at(d.addDays(-30), 0), toMs: at(d.addDays(400), 0), perSeries: 2);
      expect(next.map((o) => '${o.event.id} ${denver.dateOfMs(o.startMs).iso}'), ['d 2027-01-05', 'm 2027-01-05', 'd 2027-01-06', 'm 2027-01-19']);
    });

    test('presets build RRULEs and descriptions read naturally', () {
      const tue = LocalDate(2026, 10, 6);
      expect(buildRrule(RepeatPreset.weekly, tue, weekdays: {2, 4}), 'FREQ=WEEKLY;BYDAY=TU,TH');
      expect(describeRrule('FREQ=WEEKLY;BYDAY=TU,TH'), 'Every week on Tue, Thu');
      expect(describeRrule(buildRrule(RepeatPreset.weekdays, tue)), 'Every weekday');
      expect(buildRrule(RepeatPreset.monthlyByWeekday, tue), 'FREQ=MONTHLY;BYDAY=1TU');
      expect(describeRrule('FREQ=MONTHLY;BYDAY=1TU'), 'Every month on the first Tue');
      expect(describeRrule('FREQ=DAILY;INTERVAL=2;COUNT=4'), 'Every 2 days, 4 times');
      expect(describeRrule(null), 'Does not repeat');
      expect(parseRrule('garbage', locationOrUtc('UTC')), isNull);
    });
  });

  group('FR-CAL-13: a series’ day moves', () {
    RruleMove move(String? rrule, String from, String to) => RruleMove(rrule, from: LocalDate.parse(from), to: LocalDate.parse(to));

    test('the rule names the new day', () {
      for (final (rule, from, to, now) in const [
        ('FREQ=WEEKLY;BYDAY=MO', '2026-10-05', '2026-10-06', 'FREQ=WEEKLY;BYDAY=TU'),
        ('RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=SU;COUNT=9', '2026-10-04', '2026-10-05', 'RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO;COUNT=9'),
        ('FREQ=WEEKLY;BYDAY=MO,WE,FR', '2026-10-07', '2026-10-08', 'FREQ=WEEKLY;BYDAY=MO,TH,FR'),
        ('FREQ=WEEKLY;BYDAY=MO,WE,FR', '2026-10-05', '2026-10-10', 'FREQ=WEEKLY;BYDAY=WE,FR,SA'),
        // The new day is one of the rule's already.
        ('FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR', '2026-10-07', '2026-10-08', 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR'),
        ('FREQ=WEEKLY;BYDAY=MO', '2026-10-05', '2026-10-12', 'FREQ=WEEKLY;BYDAY=MO'),
        ('FREQ=MONTHLY;BYMONTHDAY=13', '2026-10-13', '2026-11-20', 'FREQ=MONTHLY;BYMONTHDAY=20'),
        ('FREQ=MONTHLY;BYMONTHDAY=1,15', '2026-10-15', '2026-10-16', 'FREQ=MONTHLY;BYMONTHDAY=1,16'),
        ('FREQ=MONTHLY;BYMONTHDAY=-1', '2026-10-31', '2026-10-30', 'FREQ=MONTHLY;BYMONTHDAY=-2'),
        ('FREQ=MONTHLY;BYMONTHDAY=-1', '2026-10-31', '2026-11-01', 'FREQ=MONTHLY;BYMONTHDAY=1'),
        ('FREQ=MONTHLY;BYDAY=2TU', '2026-10-13', '2026-10-15', 'FREQ=MONTHLY;BYDAY=3TH'),
        ('FREQ=MONTHLY;BYDAY=4WE', '2026-10-28', '2026-10-30', 'FREQ=MONTHLY;BYDAY=-1FR'),
        ('FREQ=MONTHLY;BYDAY=-1FR', '2026-10-30', '2026-11-02', 'FREQ=MONTHLY;BYDAY=1MO'),
        ('FREQ=YEARLY;BYMONTH=10;BYMONTHDAY=31', '2026-10-31', '2026-11-01', 'FREQ=YEARLY;BYMONTH=11;BYMONTHDAY=1'),
        ('FREQ=YEARLY;BYMONTH=1;BYMONTHDAY=31', '2027-01-31', '2027-02-01', 'FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=1'),
        // Nothing in the rule names the day: the start of the series does.
        ('FREQ=WEEKLY', '2026-10-05', '2026-10-06', 'FREQ=WEEKLY'),
        ('FREQ=DAILY;INTERVAL=2', '2026-10-05', '2026-10-06', 'FREQ=DAILY;INTERVAL=2'),
        ('FREQ=YEARLY', '2026-10-05', '2026-10-06', 'FREQ=YEARLY'),
        (null, '2026-10-05', '2026-10-06', null),
      ]) {
        final m = move(rule, from, to);
        expect(m.rrule, now, reason: '$rule from $from to $to');
        if (now != rule && rule != null) {
          expect(move(now, to, from).day(m.to), m.from, reason: '$now back from $to to $from');
        }
      }
    });

    test('its other days go along, or stay when they have their own name', () {
      String day(RruleMove m, String d) => m.day(LocalDate.parse(d)).iso;
      final weekly = move('FREQ=WEEKLY;BYDAY=MO', '2026-10-05', '2026-10-13');
      expect([day(weekly, '2026-10-12'), day(weekly, '2026-10-19')], ['2026-10-20', '2026-10-27']);
      final several = move('FREQ=WEEKLY;BYDAY=TU,TH', '2026-10-06', '2026-10-09');
      expect([day(several, '2026-10-13'), day(several, '2026-10-15')], ['2026-10-16', '2026-10-15']);
      expect(several.start(LocalDate.parse('2026-10-06')).iso, '2026-10-08', reason: 'the Thursday is first now');
      // July 2026 starts on a Wednesday: its second one is before its second Tuesday.
      final monthly = move('FREQ=MONTHLY;BYDAY=2TU', '2026-10-13', '2026-10-14');
      expect([day(monthly, '2026-11-10'), day(monthly, '2026-07-14')], ['2026-11-11', '2026-07-08']);
    });

    test('into a week between: the weeks start on the day that keeps the others in theirs', () {
      for (final (rule, from, to, now) in const [
        ('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,FR', '2026-10-09', '2026-10-12', 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TU;WKST=TU'),
        ('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,FR', '2026-10-06', '2026-10-04', 'FREQ=WEEKLY;INTERVAL=2;BYDAY=FR,SU;WKST=SU'),
        ('RRULE:FREQ=WEEKLY;WKST=SU;INTERVAL=2;BYDAY=TU,FR', '2026-10-06', '2026-10-03', 'RRULE:FREQ=WEEKLY;WKST=SA;INTERVAL=2;BYDAY=FR,SA'),
        ('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,FR;UNTIL=20261231', '2026-10-09', '2026-10-16', 'FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,FR;UNTIL=20261231;WKST=WE'),
        // Tuesday to Sunday were in one week already.
        ('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,FR', '2026-10-09', '2026-10-11', 'FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU'),
        ('FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=TU,FR', '2026-10-06', '2026-10-04', 'FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=FR,SU'),
        // Every week, or on one day, no week has to be the right one.
        ('FREQ=WEEKLY;BYDAY=TU,FR', '2026-10-09', '2026-10-12', 'FREQ=WEEKLY;BYDAY=MO,TU'),
        ('FREQ=WEEKLY;INTERVAL=2;BYDAY=FR', '2026-10-09', '2026-10-12', 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO'),
        // The same day of both weeks is that day of every week.
        ('FREQ=WEEKLY;INTERVAL=2;COUNT=8;BYDAY=TU,FR', '2026-10-09', '2026-10-13', 'FREQ=WEEKLY;COUNT=8;BYDAY=TU'),
        ('FREQ=WEEKLY;WKST=SU;BYDAY=TU,FR;INTERVAL=2', '2026-10-06', '2026-10-02', 'FREQ=WEEKLY;BYDAY=FR'),
        ('FREQ=WEEKLY;BYDAY=TU,FR;INTERVAL=4', '2026-10-09', '2026-10-20', 'FREQ=WEEKLY;BYDAY=TU;INTERVAL=2'),
      ]) {
        expect(move(rule, from, to).rrule, now, reason: '$rule from $from to $to');
      }
    });

    test('every two weeks on two days, either can go anywhere and the other stays', () {
      const monday = LocalDate(2026, 10, 5);
      List<LocalDate> dates(String? rule, LocalDate start) => [
            for (final o in RecurrenceExpander(denver).expand(
              [ev(id: 'r', allDay: true, startDate: start.iso, rrule: rule)],
              fromMs: at(monday.addDays(-30), 0),
              toMs: at(monday.addDays(90), 0),
            ))
              denver.dateOfMs(o.startMs),
          ];
      const names = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
      for (var wkst = 0; wkst < 7; wkst++) {
        // Two days of one week, whatever day it starts on.
        final week = monday.addDays(wkst);
        for (var a = 0; a < 7; a++) {
          for (var b = 0; b < 7; b++) {
            if (a == b) continue;
            final (from, other) = (week.addDays(a), week.addDays(b));
            final first = a < b ? from : other;
            final rule = 'FREQ=WEEKLY;INTERVAL=2;WKST=${names[wkst]};BYDAY=${names[from.weekday - 1]},${names[other.weekday - 1]}';
            final before = dates(rule, first);
            for (var by = -13; by <= 13; by++) {
              final to = from.addDays(by);
              if (by == 0 || other.daysUntil(to) % 14 == 0) continue; // a day it has already
              final m = RruleMove(rule, from: from, to: to);
              final want = {for (final d in before) d.weekday == from.weekday ? d.addDays(by) : d};
              final reason = '$rule, $from to $to: ${m.rrule}';
              expect({for (final d in before) m.day(d)}, want, reason: reason);
              expect([for (final d in before) if (m.keeps(d)) d], [for (final d in before) if (d.weekday == other.weekday) d], reason: reason);
              final after = dates(m.rrule, m.start(first));
              expect(after.first, m.start(first), reason: reason);
              expect(want, contains(after.first), reason: reason);
              // At either end of the series the moved day can be there once more or less.
              bool inside(LocalDate d) => d.isAfter(monday.addDays(20)) && d.isBefore(monday.addDays(70));
              expect(after.where(inside), (want.toList()..sort()).where(inside), reason: reason);
            }
          }
        }
      }
    });

    test('three days that no week holds: the moved one goes where it is put, one of the others a week later', () {
      final m = move('FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE,FR', '2026-10-09', '2026-10-13');
      expect(m.rrule, 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TU,WE;WKST=TU');
      expect([for (final d in ['2026-10-05', '2026-10-07', '2026-10-09', '2026-10-19']) m.day(LocalDate.parse(d)).iso], ['2026-10-05', '2026-10-14', '2026-10-13', '2026-10-19']);
      expect([for (final d in ['2026-10-19', '2026-10-21', '2026-10-12']) m.keeps(LocalDate.parse(d))], [true, false, false]);
      // The rule has a Tuesday already, and can't have one in each week.
      expect(move('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH,FR', '2026-10-09', '2026-10-13').rrule, 'FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH,FR');
    });
  });

  test('FR-CAL-13: in another time zone a rule names the days as they are there', () {
    for (final (rule, from, to, now) in const [
      ('FREQ=WEEKLY;BYDAY=TU;UNTIL=20261020', '2026-10-13', '2026-10-12', 'FREQ=WEEKLY;BYDAY=MO;UNTIL=20261020'),
      ('RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=SU', '2026-10-04', '2026-10-05', 'RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO'),
      ('FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR', '2026-10-07', '2026-10-06', 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,SU'),
      ('FREQ=MONTHLY;BYDAY=2TU', '2026-10-13', '2026-10-12', 'FREQ=MONTHLY;BYDAY=2MO'),
      ('FREQ=MONTHLY;BYDAY=1TU,3TU', '2026-10-06', '2026-10-05', 'FREQ=MONTHLY;BYDAY=1MO,3MO'),
      ('FREQ=MONTHLY;BYMONTHDAY=1,15', '2026-10-15', '2026-10-14', 'FREQ=MONTHLY;BYMONTHDAY=-1,14'),
      ('FREQ=MONTHLY;BYMONTHDAY=-1', '2026-10-31', '2026-11-01', 'FREQ=MONTHLY;BYMONTHDAY=1'),
      ('FREQ=YEARLY;BYMONTH=1;BYMONTHDAY=1', '2027-01-01', '2026-12-31', 'FREQ=YEARLY;BYMONTH=12;BYMONTHDAY=-1'),
      ('FREQ=DAILY;COUNT=4', '2026-10-13', '2026-10-12', 'FREQ=DAILY;COUNT=4'),
      ('FREQ=WEEKLY;BYDAY=FR,MO', '2026-10-12', '2026-10-12', 'FREQ=WEEKLY;BYDAY=FR,MO'),
      // Every two weeks, its days stay in one week.
      ('FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,FR', '2026-10-05', '2026-10-04', 'FREQ=WEEKLY;INTERVAL=2;BYDAY=TH,SU;WKST=SU'),
      ('FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,FR', '2026-10-09', '2026-10-08', 'FREQ=WEEKLY;INTERVAL=2;BYDAY=TH,SU;WKST=SU'),
      ('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU', '2026-10-06', '2026-10-07', 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;WKST=TU'),
      ('FREQ=WEEKLY;INTERVAL=2;WKST=SU;BYDAY=SU,SA', '2026-10-04', '2026-10-05', 'FREQ=WEEKLY;INTERVAL=2;WKST=MO;BYDAY=MO,SU'),
      ('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,FR', '2026-10-06', '2026-10-05', 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,TH'),
      (null, '2026-10-13', '2026-10-12', null),
    ]) {
      expect(rruleInZone(rule, from: LocalDate.parse(from), to: LocalDate.parse(to)), now, reason: '$rule');
    }
  });

  group('FR-CAL-05: day layout', () {
    test('overlaps share columns; free space expands', () {
      final placed = layoutDay([
        const TimedItem('a', 540, 600), // 9-10
        const TimedItem('b', 570, 630), // 9:30-10:30
        const TimedItem('c', 600, 660), // 10-11 (fits under a)
        const TimedItem('d', 720, 780), // 12-1 alone
      ]);
      final byId = {for (final p in placed) p.value: p};
      expect(byId['a']!.columns, 2);
      expect(byId['a']!.column, 0);
      expect(byId['b']!.column, 1);
      expect(byId['c']!.column, 0);
      expect(byId['d']!.columns, 1);
      expect(byId['d']!.widthFraction, 1);
    });

    test('short events get a minimum height', () {
      final p = layoutDay([const TimedItem('x', 600, 605)]).single;
      expect(p.endMin, 620);
    });
  });

  group('FR-CAL-12: quick add', () {
    const today = LocalDate(2026, 10, 2); // Friday
    const people = {'ava': 'p-ava', 'mom': 'p-mom', 'dad': 'p-dad'};
    QuickAddResult? q(String s) => parseQuickAdd(s, today: today, peopleByWord: people);

    test('date, time and person', () {
      final r = q('Swim Saturday 9am Ava')!;
      expect(r.title, 'Swim');
      expect(r.date, const LocalDate(2026, 10, 3));
      expect(r.allDay, isFalse);
      expect(r.startMinute, 9 * 60);
      expect(r.profileIds, ['p-ava']);
    });

    test('duration and several people', () {
      final r = q('Dentist tue 3:30pm mom 1.5h')!;
      expect(r.title, 'Dentist');
      expect(r.date, const LocalDate(2026, 10, 6));
      expect(r.startMinute, 15 * 60 + 30);
      expect(r.durationMinutes, 90);
      expect(q('Soccer 5-6:30pm Ava Dad')!.durationMinutes, 90);
      expect(q('Soccer 5-6:30pm Ava Dad')!.profileIds, ['p-ava', 'p-dad']);
    });

    test('no time means all-day; next weekday; month names', () {
      final r = q('Grandma visits next Friday')!;
      expect(r.allDay, isTrue);
      expect(r.date, const LocalDate(2026, 10, 9));
      expect(r.title, 'Grandma visits');
      expect(q('Pumpkin patch Oct 17th')!.date, const LocalDate(2026, 10, 17));
      expect(q('Ski trip jan 5')!.date, const LocalDate(2027, 1, 5));
      expect(q('Pizza night tonight')!.startMinute, 19 * 60);
      expect(q('Party in 3 days')!.date, const LocalDate(2026, 10, 5));
    });

    test('"at 5" means 5 pm; connectors are dropped; ranges for all-day spans', () {
      final r = q('Dinner at Nana on sunday at 5')!;
      expect(r.title, 'Dinner at Nana');
      expect(r.date, const LocalDate(2026, 10, 4));
      expect(r.startMinute, 17 * 60);
      final span = q('Camp mon-wed')!;
      expect(span.date, const LocalDate(2026, 10, 5));
      expect(span.endDate, const LocalDate(2026, 10, 8));
    });

    test('a bare start borrows the other meridiem when the end comes first', () {
      final r = q('Soccer 11-1pm')!;
      expect(r.startMinute, 11 * 60);
      expect(r.durationMinutes, 120);
      expect(q('Camp 9-2pm')!.startMinute, 9 * 60);
      expect(q('Camp 9-2pm')!.durationMinutes, 5 * 60);
      expect(q('Lunch 11-12pm')!.startMinute, 11 * 60);
      expect(q('Lunch 11-12pm')!.durationMinutes, 60);
      expect(q('Nap 1-3pm')!.startMinute, 13 * 60);
      final morning = q('Brunch 10-12am')!;
      expect(morning.startMinute, 10 * 60);
      expect(morning.durationMinutes, 120);
    });

    test('empty or title-less input', () {
      expect(q('   '), isNull);
      expect(q('tomorrow 9am'), isNull);
    });
  });

  group('FR-CAL-15: auto icons', () {
    test('keywords, phrases and learned overrides', () {
      expect(suggestEventIcon('Ava swim lesson'), '🏊');
      expect(suggestEventIcon("Leo's birthday party"), '🎉');
      expect(suggestEventIcon('Dentist'), '🦷');
      expect(suggestEventIcon('Quarterly taxes'), '💵');
      expect(suggestEventIcon('Something else'), isNull);
      expect(suggestEventIcon('Swim', learned: {'swim': '🐬'}), '🐬');
      // Rule results are cached per title; a learned icon still wins after.
      expect(suggestEventIcon('Dentist'), '🦷');
      expect(suggestEventIcon('  DENTIST '), '🦷');
      expect(suggestEventIcon('Dentist', learned: {'dentist': '😬'}), '😬');
      expect(suggestEventIcon('Something else'), isNull);
    });
  });
}
