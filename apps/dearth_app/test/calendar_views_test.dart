import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/calendar.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/features/calendar/calendar_screen.dart';
import 'package:dearth_app/features/calendar/calendar_state.dart';
import 'package:dearth_app/features/calendar/event_sheet.dart';
import 'package:dearth_app/features/calendar/event_visuals.dart';
import 'package:dearth_app/features/calendar/quick_add.dart';
import 'package:dearth_app/features/calendar/views/agenda_view.dart';
import 'package:dearth_app/features/calendar/views/all_day_lane.dart';
import 'package:dearth_app/features/calendar/views/event_blocks.dart';
import 'package:dearth_app/features/calendar/views/grid_headers.dart';
import 'package:dearth_app/features/calendar/views/grid_model.dart';
import 'package:dearth_app/features/calendar/views/month_view.dart';
import 'package:dearth_app/features/calendar/views/time_grid.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// The calendar's views on their own terms (SPEC FR-CAL-05…09, FR-CAL-14):
/// how the time grid splits People lanes and where a drag lands, which
/// days the month and the agenda show. The demo household's today is
/// Saturday Oct 3, 2026 (weeks start on Sunday): swim 9:00, story time
/// 10:30 (Ava, Dad), the farmers market 10:30 and Pizza night 18:00
/// (nobody: the family); the dentist (Mom) is on Tuesday Oct 6 and the vet
/// (Dad and Biscuit the dog) on Monday Oct 12.
void main() {
  const sat = LocalDate(2026, 10, 3);
  const sun = LocalDate(2026, 10, 4);
  const fri = LocalDate(2026, 10, 2);

  Future<AppHarness> calendar(WidgetTester tester, String view) async {
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/calendar');
    await h.settle();
    await tester.tap(byId('cal.view.$view'));
    await h.settle();
    return h;
  }

  int at(AppHarness h, LocalDate date, int hour, int minute) => h.container.read(householdTimeProvider).msAt(date, hour, minute);

  Future<Event> event(AppHarness h, String id) async =>
      (await h.tester.runAsync(() => (h.db.select(h.db.events)..where((e) => e.id.equals(id))).getSingle()))!;

  /// Writes a timed event on the family calendar.
  Future<void> addEvent(AppHarness h, String id, String title, int startMs, int endMs, {List<String> who = const []}) => h.write(
        (w) => [
          w.op('events', id, {
            'source_id': Ids.familyCalendar,
            'title': title,
            'start_ms': startMs,
            'end_ms': endMs,
            'tz': h.container.read(householdTimeProvider).zoneName,
            'profile_ids': who,
          }),
        ],
      );

  /// Writes a one-day all-day event on [d].
  Future<void> addAllDay(AppHarness h, String id, String title, LocalDate d) {
    final time = h.container.read(householdTimeProvider);
    return h.write(
      (w) => [
        w.op('events', id, {
          'source_id': Ids.familyCalendar,
          'title': title,
          'all_day': true,
          'start_date': d.iso,
          'end_date': d.addDays(1).iso,
          'start_ms': time.startOfDayMs(d),
          'end_ms': time.startOfDayMs(d.addDays(1)),
          'profile_ids': const <String>[],
        }),
      ],
    );
  }

  /// Everything on [d], once the data has loaded.
  Future<List<Occurrence>> occurrencesOn(AppHarness h, LocalDate d) async {
    final sub = h.container.listen(occurrencesProvider(DayRange.single(d)), (_, _) {});
    await h.settle(5);
    final list = sub.read().value ?? const <Occurrence>[];
    sub.close();
    return list;
  }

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

  Finder idsStartingWith(String prefix) => find.byWidgetPredicate((w) => w is Semantics && (w.properties.identifier ?? '').startsWith(prefix));

  int widgetsIn(WidgetTester tester, Type type) {
    var n = 0;
    void visit(Element e) {
      n++;
      e.visitChildren(visit);
    }

    visit(tester.element(find.byType(type)));
    return n;
  }

  /// The time grid's painted blocks, a list per column that has any.
  List<List<BlockFace>> faces(WidgetTester tester) =>
      [for (final w in tester.widgetList<DStillPaint>(find.byType(DStillPaint))) if (w.painter case final BlocksFace f) f.blocks];

  /// The event count a month cell reads out ("Tuesday, October 6, 3 events").
  int monthCount(LocalDate d) => int.parse(RegExp(r', (\d+) events$').firstMatch(paintedSpot('cal.month.${d.iso}').label)!.group(1)!);

  test('FR-CAL-14: drags snap to 15 minutes, and minutes past either midnight land on the neighboring day', () {
    expect([for (final m in [0, 7, 8, 22, 23, 52.5, -7, -8]) snap15(m)], [0, 0, 15, 15, 30, 60, 0, -15]);
    expect(wallAt(sat, 630), (sat, 630));
    expect(wallAt(sat, -60), (fri, 23 * 60), reason: 'an hour before midnight is the evening before');
    expect(wallAt(sat, -1440), (fri, 0));
    expect(wallAt(sat, 1440), (sun, 0));
    expect(wallAt(sat, 1470), (sun, 30));
  });

  testWidgets('FR-CAL-09: People lanes follow the filter, add Family only when something has nobody, and pets only when busy', (tester) async {
    final h = await AppHarness.demo(tester);
    final family = h.container.read(familyProvider);
    final people = [for (final p in family) if (p.role != ProfileRole.pet) p.id];
    expect(family.map((p) => p.id), contains('p-biscuit'));
    final onSat = await occurrencesOn(h, sat);
    List<String> lanes(List<GridColumn> c) => [for (final x in c) x.id];

    expect(lanes(peopleColumns([sat], family, const {}, onSat)), ['2026-10-03.family', for (final p in people) '2026-10-03.$p'],
        reason: 'Pizza night has nobody: a Family lane; Biscuit has nothing on');
    expect(lanes(peopleColumns([sat], family, const {'p-ava'}, onSat)), ['2026-10-03.family', '2026-10-03.p-ava'], reason: 'the filter picks the lanes');
    expect(lanes(peopleColumns([sat], family, const {'p-biscuit'}, onSat)), ['2026-10-03.family'], reason: 'a pet with nothing on gets no lane, even when chosen');
    final withPeople = [for (final o in onSat) if (o.profileIds.isNotEmpty) o];
    expect(lanes(peopleColumns([sat], family, const {}, withPeople)), [for (final p in people) '2026-10-03.$p'], reason: 'no Family lane when everything has someone');
    expect(lanes(peopleColumns([sat, sun], family, const {}, onSat)), [
      for (final d in [sat, sun]) ...['${d.iso}.family', for (final p in people) '${d.iso}.$p'],
    ], reason: 'day by day, the same lanes in the same order');

    final vetDay = await occurrencesOn(h, const LocalDate(2026, 10, 12));
    expect(lanes(peopleColumns([const LocalDate(2026, 10, 12)], family, const {}, vetDay)), contains('2026-10-12.p-biscuit'), reason: 'the vet checkup is Biscuit’s');

    final columns = peopleColumns([sat, sun], family, const {}, onSat);
    GridColumn lane(LocalDate d, String id) => columns.firstWhere((c) => c.day == d && (id == 'family' ? c.family : c.person?.id == id));
    final pizza = onSat.firstWhere((o) => o.event.id == 'ev-pizza');
    final story = onSat.firstWhere((o) => o.event.id == 'ev-story');
    expect([lane(sat, 'family').accepts(pizza), lane(sat, 'p-ava').accepts(pizza)], [true, false]);
    expect([lane(sat, 'family').accepts(story), lane(sat, 'p-ava').accepts(story), lane(sat, 'p-dad').accepts(story), lane(sat, 'p-mom').accepts(story)], [false, true, true, false]);
    expect(lane(sat, 'p-ava').sameLane(lane(sun, 'p-ava')), isTrue);
    expect(lane(sat, 'family').sameLane(lane(sun, 'family')), isTrue);
    expect(lane(sat, 'p-ava').sameLane(lane(sat, 'p-dad')), isFalse);
    expect(lane(sat, 'p-ava').sameLane(lane(sun, 'family')), isFalse);
    await h.shutdown();
  });

  testWidgets('FR-CAL-14: in the week, an event dragged one column over moves to that day', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'week');
    expect(paintedSpots('cal.dayhead.').first.id, 'cal.dayhead.2026-09-27', reason: 'the week starts on Sunday');
    final column = paintedSpot('cal.dayhead.2026-10-03').rect.width;
    await drag(h, paintedSpot('event.block.ev-story').rect.center, Offset(-column, 0));
    final e = await event(h, 'ev-story');
    expect((e.startMs, e.endMs), (at(h, fri, 10, 30), at(h, fri, 11, 15)));
    expect(find.textContaining('Moved “Library story time” · Fri'), findsOneWidget, reason: 'the toast names the new day');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-14: in People, a dragged event keeps its person: it changes day only onto the same person’s lane', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'people');
    await tester.tap(byId('cal.people.3-days'));
    await h.settle();
    final perDay = idsStartingWith('cal.lane.2026-10-03.').evaluate().length;
    final avaLane = tester.getRect(byId('cal.lane.2026-10-03.p-ava'));
    final block = paintedSpots('event.block.ev-story').map((s) => s.rect.center).firstWhere((c) => c.dx > avaLane.left && c.dx < avaLane.right);

    // One lane to the right is not Ava's (someone else's, or the next day's
    // Family lane), so the event stays where it was.
    await drag(h, block, Offset(avaLane.width, 0));
    var e = await event(h, 'ev-story');
    expect((e.startMs, e.endMs), (at(h, sat, 10, 30), at(h, sat, 11, 15)));
    expect(find.textContaining('Moved “Library story time”'), findsNothing);

    await drag(h, block, Offset(avaLane.width * perDay, 0));
    e = await event(h, 'ev-story');
    expect((e.startMs, e.endMs), (at(h, sun, 10, 30), at(h, sun, 11, 15)), reason: 'Ava’s lane on Sunday');
    expect(decodeStringList(e.profileIds)..sort(), ['p-ava', 'p-dad']);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-14: an event that began the evening before moves with its start on that evening', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'day');
    final hour = hourOf();
    await addEvent(h, 'ev-late', 'Late movie', at(h, fri, 22, 0), at(h, sat, 2, 0));
    // Saturday shows its last two hours, from midnight.
    tester.state<ScrollableState>(find.descendant(of: find.byType(TimeGrid), matching: find.byType(Scrollable)).first).position.jumpTo(0);
    await h.settle(5);
    await drag(h, paintedSpot('event.block.ev-late').rect.center, Offset(0, hour));
    final e = await event(h, 'ev-late');
    expect((e.startMs, e.endMs), (at(h, fri, 23, 0), at(h, sat, 3, 0)));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §12.3: the time grid scrolls without a rounded clip over it', (tester) async {
    final h = await calendar(tester, 'week');
    final scrollable = find.descendant(of: find.byType(TimeGrid), matching: find.byType(Scrollable)).first;
    expect(find.ancestor(of: scrollable, matching: find.byType(ClipRRect)), findsNothing, reason: 'rounded clip over scrolling content');
    expect(find.ancestor(of: scrollable, matching: find.byType(ClipPath)), findsNothing);
    await h.shutdown();
  });

  testWidgets('FR-CAL-14: resizing past an event’s start leaves it 15 minutes long', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'day');
    final hour = hourOf();
    final block = paintedSpot('event.block.ev-story').rect;
    await drag(h, Offset(block.center.dx, block.bottom - 4), Offset(0, -2 * hour));
    final e = await event(h, 'ev-story');
    expect((e.startMs, e.endMs), (at(h, sat, 10, 30), at(h, sat, 10, 45)));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §12.1: the week’s events are painted: one more adds no widget, and a lifted one leaves a ghost', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'week');
    final quiet = widgetsIn(tester, TimeGrid);
    await addEvent(h, 'ev-long', 'A title far too long for the half hour it has, whatever the lane', at(h, sat, 13, 0), at(h, sat, 13, 30), who: ['p-ava', 'p-dad']);
    expect(widgetsIn(tester, TimeGrid), quiet);
    BlockFace block(String title) => faces(tester).expand((c) => c).singleWhere((b) => b.title.startsWith(title));
    final long = block('A title');
    expect((long.times, long.stripes.length, long.ghost), ('1–1:30 PM', 2, false));
    expect(paintedSpot('event.block.ev-long').label, '${long.title}, 1–1:30 PM');

    final g = await tester.startGesture(paintedSpot('event.block.ev-long').rect.center);
    await tester.pump(const Duration(milliseconds: 700));
    expect([for (final b in faces(tester).expand((c) => c)) if (b.ghost) b.title], [long.title]);
    expect(byId('cal.drag'), findsOneWidget);
    final stripes = find.descendant(of: find.descendant(of: byId('cal.drag'), matching: find.byType(StripedEdge)), matching: find.byType(ColoredBox));
    expect([for (final e in stripes.evaluate()) e.size!.width > 0], [true, true], reason: 'FR-CAL-11: a color per person');
    await g.up();
    await h.settle(5);
    expect(block('A title').ghost, isFalse);
    expect(byId('cal.drag'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-05: a tap opens the event under it, a tap on an empty slot adds one there however long it takes; the forecast is painted and read out', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'day');
    final market = faces(tester).single.firstWhere((b) => b.title.contains('market'));
    expect(market.forecast, isNotNull, reason: 'outdoors, this morning (FR-CAL-19)');
    expect(paintedSpot('event.weather.ev-market').label, allOf(startsWith('Forecast: '), contains(market.forecast!.temp)));
    expect(paintedSpots('event.weather.ev-story'), isEmpty);

    final story = paintedSpot('event.block.ev-story').rect;
    await tester.tapAt(story.center);
    await h.settle();
    expect(byId('event.sheet'), findsOneWidget);
    h.container.read(routerProvider).pop();
    await h.settle();
    expect(byId('event.sheet'), findsNothing);

    // Two hours under story time nothing is on (12:30).
    final g = await tester.startGesture(story.topCenter + Offset(0, hourOf() * 2 + 4));
    await tester.pump(const Duration(seconds: 1));
    await g.up();
    await h.settle();
    expect(byId('event.editor'), findsOneWidget);
    expect(labelOf(tester, 'editor.time'), contains('12:30'));
    await h.shutdown();
    handle.dispose();
  });

  test('SPEC §12.2: a block stays in its box however long its title, and only a change paints a column again', () async {
    BlocksFace face({String title = 'A title that would run on well past the end of its lane', String temp = '52°'}) => BlocksFace(
          blocks: [
            BlockFace(
              box: const Rect.fromLTWH(10, 110, 120, 40),
              emoji: '⚽',
              title: title,
              times: '10:30–11:15 AM',
              forecast: (emoji: '☀️', temp: temp),
              tint: const Color(0xFFE0E0FF),
              ink: const Color(0xFF202060),
              stripes: const [Color(0xFFFF0000), Color(0xFF00FF00)],
              ghost: false,
            ),
          ],
          top: 100,
          look: (
            scale: 1,
            border: const Color(0xFFFFFFFF),
            title: const TextStyle(fontSize: 18, height: 1.25),
            times: const TextStyle(fontSize: 13, height: 1.3),
            temp: const TextStyle(fontSize: 10, height: 1.3),
            textScaler: TextScaler.noScaling,
            ratio: 1,
          ),
        );
    expect(face(), face());
    expect(face().hashCode, face().hashCode);
    expect(face().shouldRepaint(face()), isFalse);
    expect(face().shouldRepaint(face(temp: '53°')), isTrue);

    final recorder = ui.PictureRecorder();
    face().paint(Canvas(recorder), const Size(200, 100));
    final image = await recorder.endRecording().toImage(200, 100);
    final px = (await image.toByteData())!;
    int alpha(int x, int y) => px.getUint8((y * 200 + x) * 4 + 3);
    int red(int x, int y) => px.getUint8((y * 200 + x) * 4);
    int green(int x, int y) => px.getUint8((y * 200 + x) * 4 + 1);
    var outside = 0;
    for (var y = 0; y < 100; y++) {
      for (var x = 0; x < 200; x++) {
        if (!const Rect.fromLTWH(10, 10, 120, 40).contains(Offset(x + 0.5, y + 0.5))) outside += alpha(x, y);
      }
    }
    expect(outside, 0);
    expect((red(13, 22), green(13, 22)), (255, 0), reason: 'the first person’s half of the stripe');
    expect((red(13, 38), green(13, 38)), (0, 255), reason: 'the second’s');
    expect(alpha(100, 30), 255);
    image.dispose();
  });

  testWidgets('FR-CAL-05: the all-day lane holds all-day events and timed ones covering the whole day; past three rows, “+N more” opens the day', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'week');
    await addEvent(h, 'ev-span', 'Camping trip', at(h, fri, 20, 0), at(h, sun, 8, 0));
    await addAllDay(h, 'ev-fair', 'School fair', sat);
    LaneFace lane() => tester.widgetList<DStillPaint>(find.byType(DStillPaint)).map((w) => w.painter).whereType<LaneFace>().single;
    List<String> onSaturday() => [for (final c in lane().chips) if (c.column == 6) c.text];
    expect(paintedSpots('event.allday.ev-span'), hasLength(1), reason: 'it covers all of Saturday');
    expect(paintedSpots('event.block.ev-span'), hasLength(1), reason: 'Friday evening, as a block (Sunday is next week)');
    expect(onSaturday(), unorderedEquals(['Camping trip', 'School fair']));
    final two = widgetsIn(tester, TimeGrid);

    await addAllDay(h, 'ev-garage', 'Garage sale', sat);
    await addAllDay(h, 'ev-cleanup', 'Park cleanup', sat);
    expect(onSaturday(), [anything, anything, '+2 more'], reason: 'four on Saturday: two chips and the rest');
    expect(widgetsIn(tester, TimeGrid), two, reason: 'chips are painted: an event adds no widget (SPEC §12.1)');
    final chip = paintedSpots('event.allday.').first;
    await tester.tapAt(chip.rect.center);
    await h.settle();
    expect(byId('event.sheet'), findsOneWidget);
    h.container.read(routerProvider).pop();
    await h.settle();

    await tester.tapAt(paintedSpots().singleWhere((s) => s.label == '2 more on Sat').rect.center);
    await h.settle();
    final nav = h.container.read(calNavProvider);
    expect((nav.view, nav.anchor), (CalView.day, sat));
    expect([for (final s in paintedSpots('cal.dayhead.')) s.id], ['cal.dayhead.2026-10-03'], reason: 'Saturday alone');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-06, SPEC §12.1: the week’s headers are painted, read out and tapped; paging rebuilds the title and the days, not the controls', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'week');
    DaysFace face() => tester.widgetList<DStillPaint>(find.byType(DStillPaint)).map((w) => w.painter).whereType<DaysFace>().single;
    final first = face();
    expect([for (final d in first.days) '${d.weekday} ${d.day}'], ['SUN 27', 'MON 28', 'TUE 29', 'WED 30', 'THU 1', 'FRI 2', 'SAT 3']);
    expect([for (final d in first.days) if (d.isToday) d.day], [3]);
    final sky = first.days.last.sky!;
    expect(sky.temps, matches(RegExp(r'^\d+°/\d+°$')));

    final built = <Type, int>{};
    debugOnRebuildDirtyWidget = (e, _) => built.update(e.widget.runtimeType, (n) => n + 1, ifAbsent: () => 1);
    await tester.tap(byId('cal.next'));
    await h.settle();
    debugOnRebuildDirtyWidget = null;
    expect(labelOf(tester, 'cal.title'), 'Oct 4 – 10, 2026');
    expect(face().days.first.day, 4);
    expect(built[TimeGrid], greaterThan(0));
    expect([for (final t in [CalendarScreen, DSegmented<CalView>, DChip, QuickAddField]) built[t]], everyElement(isNull), reason: 'they show no date');
    await tester.tap(byId('cal.prev'));
    await h.settle();
    expect(face(), first, reason: 'equal by value: coming back finds its picture');

    // A screen reader finds the same spots a finger does.
    final saturday = find.semantics.byPredicate((n) => n.identifier == 'cal.dayhead.2026-10-03');
    expect(saturday.evaluate().single.label, 'SAT\n3\n${sky.temps}');
    tester.semantics.tap(saturday);
    await h.settle();
    CalNav nav() => h.container.read(calNavProvider);
    expect((nav().view, nav().anchor), (CalView.day, sat));

    await tester.tap(byId('cal.view.week'));
    await h.settle();
    await tester.tapAt(paintedSpot('cal.dayhead.2026-10-01').rect.center);
    await h.settle();
    expect((nav().view, nav().anchor), (CalView.day, const LocalDate(2026, 10, 1)));
    await h.shutdown();
    handle.dispose();
  });

  /// The days over the grid, and the events under them: what a glance reads.
  ({String days, String events}) onScreen(WidgetTester tester) => (
        days: [for (final d in tester.widgetList<DStillPaint>(find.byType(DStillPaint)).map((w) => w.painter).whereType<DaysFace>().single.days) d.day].join(' '),
        events: ([for (final s in paintedSpots('event.')) s.id!]..sort()).join(' '),
      );

  testWidgets('SPEC §12.1: a week opens with its hours and days, then fills in a column a frame, and nothing moves', (tester) async {
    final h = await calendar(tester, 'week');
    await addAllDay(h, 'ev-fair', 'School fair', fri);
    final whole = onScreen(tester);
    expect(whole.events, allOf(contains('event.allday.ev-fair'), contains('event.block.ev-story')));
    final count = paintedSpots('event.').length;
    Rect hours() => tester.getRect(find.descendant(of: find.byType(TimeGrid), matching: find.byType(SingleChildScrollView)));
    final settled = hours();
    await tester.tap(byId('cal.view.month'));
    await h.settle();

    await tester.tap(byId('cal.view.week'));
    await tester.pump();
    expect(onScreen(tester), (days: whole.days, events: ''));
    expect(hours(), settled, reason: 'the all-day lane has its room from the start');
    final columns = <int>[];
    for (var i = 0; i < 8; i++) {
      await tester.pump();
      expect(hours(), settled);
      columns.add(find.byType(DayColumn).evaluate().length);
    }
    expect(columns, [0, 1, 2, 3, 4, 5, 6, 7], reason: 'the lane first, then a column a frame');
    expect(onScreen(tester), whole);

    // An event that is in opens while the rest still come, and once.
    await tester.tap(byId('cal.view.month'));
    await h.settle();
    await tester.tap(byId('cal.view.week'));
    while (paintedSpots('event.block.').isEmpty) {
      await tester.pump();
    }
    expect(find.byType(DayColumn).evaluate().length, lessThan(7));
    final first = paintedSpots('event.block.').first;
    await tester.tapAt(first.rect.center);
    await h.settle();
    expect(find.byType(EventDetails), findsOneWidget);
    expect(paintedSpots('event.').length, count);
    await h.shutdown();
  });

  for (final live in [false, true]) {
    testWidgets('FR-CAL-06, SPEC §12.1: paging keeps the week on screen until the next one is ready, so nothing flashes${live ? ' (painted live, as on the web)' : ''}', (tester) async {
      DStillPaint.rasterize = !live;
      addTearDown(() => DStillPaint.rasterize = true);
      final h = await calendar(tester, 'week');
      final before = onScreen(tester);
      await tester.tap(byId('cal.next'));
      final seen = <({String days, String events})>[];
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 16));
        seen.add(onScreen(tester));
      }
      expect(labelOf(tester, 'cal.title'), 'Oct 4 – 10, 2026');
      final after = seen.last;
      expect(after.days, '4 5 6 7 8 9 10');
      expect(after.events, allOf(isNot(before.events), contains('event.block.ev-dentist')));
      final change = seen.indexOf(after);
      expect(change, live ? greaterThan(0) : greaterThan(3), reason: 'images are made over several frames');
      expect(seen, [for (var i = 0; i < seen.length; i++) i < change ? before : after], reason: 'the days and their events change together');
      expect(find.byType(DayColumn, skipOffstage: false), findsNWidgets(7), reason: 'the old week is gone');

      // Back before the next week is ready: the one on screen just stays.
      await tester.tap(byId('cal.next'));
      await tester.pump();
      await tester.pump();
      await tester.tap(byId('cal.prev'));
      await h.settle();
      expect(onScreen(tester), after);
      expect(find.byType(DayColumn, skipOffstage: false), findsNWidgets(7));

      // Sent to another week from another screen: this one must not show first.
      h.container.read(routerProvider).go('/');
      await h.settle();
      h.container.read(calNavProvider.notifier).show(sat);
      h.container.read(routerProvider).go('/calendar');
      await tester.pump();
      await tester.pump();
      expect(onScreen(tester).days, before.days);
      await h.settle();
      expect(onScreen(tester), before);
      await h.shutdown();
    });
  }

  testWidgets('FR-CAL-07: the month shows six weeks from the week of the 1st; a busy day shows what fits and “+N”; the filter applies; a tap opens the day', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'month');
    final cells = paintedSpots('cal.month.');
    expect(cells, hasLength(42));
    expect(cells.first.id, 'cal.month.2026-09-27', reason: 'Oct 1 is a Thursday; weeks start on Sunday');
    expect(cells.last.id, 'cal.month.2026-11-07');

    const busy = LocalDate(2026, 10, 14);
    final before = monthCount(busy);
    final quiet = widgetsIn(tester, MonthView);
    for (var i = 0; i < 8; i++) {
      await addEvent(h, 'ev-busy-$i', 'Busy ${String.fromCharCode(65 + i)}', at(h, busy, 7 + i, 0), at(h, busy, 7 + i, 30));
    }
    final count = monthCount(busy);
    expect(count, before + 8);
    final titles = [for (final o in await occurrencesOn(h, busy)) o.event.title];
    expect(titles, hasLength(count));
    // The words are painted: read them off the painter.
    MonthFace face() => tester.widget<DStillPaint>(find.byWidgetPredicate((w) => w is DStillPaint && w.painter is MonthFace)).painter as MonthFace;
    int cellOf(LocalDate d) => const LocalDate(2026, 9, 27).daysUntil(d);
    final chips = [for (final c in face().chips) if (c.cell == cellOf(busy)) c.text];
    expect(chips, isNotEmpty);
    expect(chips.every((s) => titles.any(s.endsWith)), isTrue);
    expect(chips, contains('7a Busy A'), reason: 'timed events start with their time');
    expect(face().cells[cellOf(busy)].more, count - chips.length, reason: 'every event is a chip or counted in “+N”');
    expect([for (final c in face().cells) if (c.isToday) c.day], [3]);
    expect([for (final c in face().cells) c.inMonth].where((m) => m), hasLength(31));
    expect(widgetsIn(tester, MonthView), quiet, reason: 'chips are painted: an event adds no widget to the frame that opens the month (SPEC §12.1)');

    const tue = LocalDate(2026, 10, 6);
    final everyone = monthCount(tue);
    await tester.runAsync(() => setCalendarFilter(h.db, const {'p-ava'}));
    await h.settle();
    expect(monthCount(tue), everyone - 1, reason: 'the dentist is Mom’s');
    await tester.runAsync(() => setCalendarFilter(h.db, const {}));
    await h.settle();

    await tester.tapAt(paintedSpot('cal.month.${tue.iso}').rect.center);
    await h.settle();
    expect(byId('cal.daysheet'), findsOneWidget);
    expect(byId('event.ev-dentist'), findsOneWidget);
    await tester.tap(byId('cal.daysheet.open'));
    await h.settle();
    final nav = h.container.read(calNavProvider);
    expect((nav.view, nav.anchor), (CalView.day, tue));
    expect(paintedSpots('event.block.ev-dentist'), hasLength(1));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-08: the agenda lists only days with something on, and always today', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'agenda');
    expect(byId('agenda.day.2026-10-03'), findsOneWidget);
    // Biscuit's view: what has nobody (Pizza night, Tuesday's trash) and the vet.
    await tester.runAsync(() => setCalendarFilter(h.db, const {'p-biscuit'}));
    await h.settle();
    expect(byId('event.ev-pizza'), findsOneWidget);
    expect(byId('event.ev-story'), findsNothing);
    expect(byId('agenda.day.2026-10-06'), findsOneWidget, reason: 'trash day');
    expect(byId('agenda.day.2026-10-04'), findsNothing, reason: 'nothing of Biscuit’s on Sunday');
    expect(byId('agenda.day.2026-10-05'), findsNothing, reason: 'Monday’s daycare is Ava’s and Dad’s');

    await h.write((w) => [w.op('events', 'ev-pizza', const {}, kind: OpKind.delete)]);
    expect(byId('agenda.day.2026-10-03'), findsOneWidget, reason: 'today stays, empty');
    expect(find.text('Nothing planned today'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-08: scrolled to its end, the agenda reaches past its first 60 days', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await calendar(tester, 'agenda');
    // 78 days out: past the first window (Oct 3 + 60 days).
    const far = LocalDate(2026, 12, 20);
    await addEvent(h, 'ev-far', 'Winter concert', at(h, far, 17, 0), at(h, far, 18, 0));
    // Steps shorter than the viewport, so no day goes by unbuilt (a fling
    // could jump past it). Each step ends a scroll, which grows the window.
    final list = find.descendant(of: find.byType(AgendaView), matching: find.byType(Scrollable)).first;
    for (var i = 0; i < 150 && byId('event.ev-far').evaluate().isEmpty; i++) {
      final position = tester.state<ScrollableState>(list).position;
      position.jumpTo(math.min(position.pixels + 600, position.maxScrollExtent));
      await h.settle(2);
    }
    expect(byId('event.ev-far'), findsOneWidget);
    expect(byId('agenda.day.${far.iso}'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
}
