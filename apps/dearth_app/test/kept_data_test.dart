import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/calendar.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/data/household_data.dart';
import 'package:dearth_app/core/off_thread.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/features/calendar/agenda_row.dart';
import 'package:dearth_app/features/calendar/calendar_screen.dart';
import 'package:dearth_app/features/calendar/kid_day.dart';
import 'package:dearth_app/features/calendar/views/grid_painters.dart';
import 'package:dearth_app/features/toybox/games/paint.dart';
import 'package:dearth_app/features/toybox/toybox_data.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderBase;
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

(int, int) _lengthAndIsolate(String s) => (s.length, Isolate.current.hashCode);
Object? _json(String s) => jsonDecode(s);

/// What the app watches, keeps and decodes (SPEC §12.6, §12.7).
void main() {
  group('SPEC §12.7: JSON is decoded', () {
    test('here when it is short, and at once', () {
      final got = decodeOffThread(_lengthAndIsolate, 'x' * kDecodeHereMax);
      expect(got, (kDecodeHereMax, Isolate.current.hashCode), reason: 'not a Future');
    });

    test('in another isolate when it is long', () async {
      final (length, isolate) = await decodeOffThread(_lengthAndIsolate, 'x' * (kDecodeHereMax + 1));
      expect(length, kDecodeHereMax + 1);
      expect(isolate, isNot(Isolate.current.hashCode));
    });

    test('with the same error for a broken text, short or long', () async {
      await expectLater(() async => decodeOffThread(_json, '{'), throwsFormatException);
      await expectLater(() async => decodeOffThread(_json, '{${' ' * kDecodeHereMax}'), throwsFormatException);
      await expectLater(() async => decodeOffThread(SyncMessage.decode, '[${' ' * kDecodeHereMax}]'), throwsFormatException);
    });

    testWidgets('and a full weather report still arrives', (tester) async {
      final h = await AppHarness.demo(tester);
      final report = WeatherReport(fetchedMs: 7, locationLabel: 'x' * kDecodeHereMax);
      final weather = h.container.listen(weatherProvider, (_, _) {});
      await h.write((w) => [w.op('weather_reports', Ids.weather, {'data': report.encode(), 'fetched_ms': 7})]);
      await h.settle();
      expect(weather.read().value?.fetchedMs, 7);
      weather.close();
      await h.shutdown();
    });
  });

  testWidgets('SPEC §12.6: memory pressure disposes painter caches, the recent branch and keep-alives', (tester) async {
    final h = await AppHarness.demo(tester);
    // Populate GridPainter's hour-label cache on Calendar, then move on so
    // Calendar is the recent offstage branch T2+ keeps.
    h.container.read(routerProvider).go('/calendar');
    await h.settle();
    final labels = GridPainter.debugLabelPainters;
    expect(labels, hasLength(24));
    h.container.read(routerProvider).go('/meals');
    await h.settle();
    expect(find.byType(CalendarScreen, skipOffstage: false), findsOneWidget, reason: 'T2+ keeps the recent branch');

    // Populate Paint's stamp cache as a stamp stroke does.
    final stamp = debugPaintStampPainter('⭐', 44);
    expect(debugPaintStampPainters, contains(stamp));

    // Hold a date-keyed provider through keepFor, then let go of it.
    final day = h.container.read(todayProvider).addDays(30);
    final sub = h.container.listen(kidDayProvider(('p-ava', day)), (_, _) {});
    await h.settle(2);
    sub.close();
    // Riverpod 3.5.0 names a replacement, `provider.exist`, that it doesn't ship.
    // ignore: deprecated_member_use
    bool exists(ProviderBase<Object?> p) => h.container.exists(p);
    expect(exists(kidDayProvider(('p-ava', day))), isTrue, reason: 'keepFor holds it for paging back');

    tester.binding.handleMemoryPressure();

    expect(labels.every((p) => p.debugDisposed), isTrue, reason: 'old hour-label painters disposed');
    expect(GridPainter.debugLabelPainters, isEmpty);
    expect(stamp.debugDisposed, isTrue, reason: 'old stamp painter disposed');
    expect(debugPaintStampPainters, isEmpty);

    await tester.pump();
    expect(exists(kidDayProvider(('p-ava', day))), isFalse, reason: 'keep-alive links dropped');
    expect(find.byType(CalendarScreen, skipOffstage: false), findsNothing, reason: 'recent branch dropped');
    await h.shutdown();
  });

  testWidgets('SPEC §12.6: Paint evicts its stamp cache by disposing the old painters', (tester) async {
    clearPaintStampCache();
    final first = debugPaintStampPainter('⭐', 20);
    for (var i = 1; i <= 65; i++) {
      debugPaintStampPainter('⭐', 20.0 + i);
    }
    expect(first.debugDisposed, isTrue);
    expect(debugPaintStampPainters.every((p) => !p.debugDisposed), isTrue);
    clearPaintStampCache();
  });

  testWidgets('SPEC §12.6: what is kept for a day goes two minutes after nobody shows it', (tester) async {
    final h = await AppHarness.demo(tester);
    final first = h.container.read(todayProvider).addDays(30);
    final days = [for (var i = 0; i < 5; i++) first.addDays(i)];
    final shown = [
      for (final d in days) ...[
        h.container.listen(kidDayProvider(('p-ava', d)), (_, _) {}),
        h.container.listen(choresForDayProvider(d), (_, _) {}),
      ],
    ];
    await h.settle(5);
    // Riverpod 3.5.0 names a replacement, `provider.exist`, that it doesn't ship.
    // ignore: deprecated_member_use
    bool exists(ProviderBase<Object?> p) => h.container.exists(p);
    bool kept(LocalDate d) => exists(kidDayProvider(('p-ava', d))) || exists(choresForDayProvider(d)) || exists(mealsInRangeProvider(DayRange(d, 1)));
    for (final s in shown) {
      s.close();
    }
    await tester.pump(kUnseenCache ~/ 2);
    expect(days.every(kept), isTrue, reason: 'paging straight back finds it');
    // The kid's day goes first, and lets go of its meals two minutes later.
    for (var i = 0; i < 3; i++) {
      await tester.pump(kUnseenCache);
    }
    expect(days.where(kept), isEmpty);
    await h.shutdown();
  });

  testWidgets('SPEC §10.1: a minute moves the now-line and leaves the agenda’s rows alone', (tester) async {
    final minutes = StreamController<DateTime>.broadcast();
    final h = await AppHarness.demo(tester, overrides: [minuteProvider.overrideWith((ref) => minutes.stream)]);
    Finder line(String time) => find.descendant(of: byId('agenda.now'), matching: find.text(time));
    Future<void> at(int minute) async {
      minutes.add(AppHarness.defaultNow.add(Duration(minutes: minute)));
      await h.settle(3);
    }

    List<AgendaRow> rows() => tester.widgetList<AgendaRow>(find.byType(AgendaRow)).toList();
    double y(Finder f) => tester.getTopLeft(f).dy;

    await at(0);
    expect(line('8:30 AM'), findsOneWidget);
    final before = rows();
    expect(before, isNotEmpty);

    await at(1);
    expect(line('8:31 AM'), findsOneWidget);
    final after = rows();
    expect(after, hasLength(before.length));
    for (final (i, row) in after.indexed) {
      expect(row, same(before[i]), reason: '${row.occurrence.event.title} was built again');
    }

    // Swim starts at 9:00: the line goes below it, and it isn't over.
    final swim = find.byWidgetPredicate((w) => w is AgendaRow && w.occurrence.event.id == 'ev-swim');
    expect(y(byId('agenda.now')), lessThan(y(swim)));
    await at(31);
    expect(y(byId('agenda.now')), greaterThan(y(swim)));
    expect(tester.widget<AgendaRow>(swim).past, isFalse);
    final ends = tester.widget<AgendaRow>(swim).occurrence.endMs;
    await at((ends - AppHarness.defaultNow.millisecondsSinceEpoch) ~/ 60000);
    expect(tester.widget<AgendaRow>(swim).past, isTrue);
    await at(15 * 60); // 11:30 at night: nothing left to start
    final today = tester.widgetList<AgendaRow>(find.byType(AgendaRow)).where((r) => r.past);
    expect(y(byId('agenda.now')), greaterThan(y(find.byWidget(today.last))), reason: 'the line closes the day');
    await h.shutdown();
    await minutes.close();
  });

  testWidgets('FR-TOY-04: a level reads a few rounds of each game, not a year of them', (tester) async {
    final h = await AppHarness.demo(tester);
    final now = h.container.read(householdTimeProvider).nowMs();
    Op round(DataWriter w, String id, String game, int level, String result, int minutesAgo) =>
        w.op('game_events', id, {'profile_id': 'p-ava', 'game': game, 'level': level, 'result': result, 'duration_ms': 1000, 'at_ms': now - minutesAgo * 60000}, kind: OpKind.insertOnly);
    final compare = h.container.listen(gameRoundsProvider(('p-ava', 'compare')), (_, _) {});
    final paint = h.container.listen(gameRoundsProvider(('p-ava', 'paint')), (_, _) {});
    await h.write((w) => [
          for (var i = 0; i < 40; i++) round(w, 'c-$i', 'compare', 2, i == 0 ? GameResult.miss : GameResult.win, 1000 + i),
          for (var i = 0; i < 40; i++) round(w, 'peek-$i', 'compare', 2, GameResult.played, i),
          for (var i = 0; i < 100; i++) round(w, 'p-$i', 'paint', 1, GameResult.played, i),
        ]);
    await h.settle();
    expect([for (final r in compare.read()) r.result], [for (var i = 1; i < kClimbWindow; i++) GameResult.win, GameResult.miss], reason: 'the newest scored rounds, oldest first; peeks don’t count');
    expect(paint.read().length, inInclusiveRange(3 * (gameById('paint')!.levels - 1), 3 * 10));
    expect(h.container.read(gameLevelProvider(('p-ava', 'paint'))), gameById('paint')!.levels, reason: 'enough sessions for the top unlock');
    compare.close();
    paint.close();
    await h.shutdown();
  });

  testWidgets('FR-TOY-04: climb binds all games while free-play sessions bind only free-play games (ARCH-9)', (tester) async {
    final h = await AppHarness.demo(tester);
    final now = h.container.read(householdTimeProvider).nowMs();
    Op event(DataWriter w, String id, String game, int level, String result, int minutesAgo) => w.op(
          'game_events',
          id,
          {'profile_id': 'p-ava', 'game': game, 'level': level, 'result': result, 'duration_ms': 1000, 'at_ms': now - minutesAgo * 60000},
          kind: OpKind.insertOnly,
        );
    final compare = h.container.listen(gameRoundsProvider(('p-ava', 'compare')), (_, _) {});
    final paint = h.container.listen(gameRoundsProvider(('p-ava', 'paint')), (_, _) {});
    await h.write((w) => [
          for (var i = 0; i < 3; i++) event(w, 'climb-$i', 'compare', 2, GameResult.win, i + 1),
          for (var i = 0; i < 3; i++) event(w, 'session-$i', 'paint', 1, GameResult.played, i + 1),
        ]);
    await h.settle();
    expect([for (final r in compare.read()) r.result], [GameResult.win, GameResult.win, GameResult.win], reason: 'a non-free-play game keeps its scored ladder history');
    expect(paint.read(), hasLength(3), reason: 'free-play sessions are returned from their own game list');
    expect(h.container.read(gameLevelProvider(('p-ava', 'compare'))), 3);
    compare.close();
    paint.close();
    await h.shutdown();
  });
}
