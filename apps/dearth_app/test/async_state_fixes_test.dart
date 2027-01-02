import 'dart:async';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/calendar.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/data/household_data.dart';
import 'package:dearth_app/features/calendar/views/grid_model.dart';
import 'package:dearth_app/features/meals/meals_data.dart';
import 'package:dearth_app/features/meals/meals_screen.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// UX states for Meals and Calendar: loading shows skeletons, errors show a
/// retry, and neither pretends the data is empty or free.
void main() {
  Finder addTargets() => find.byWidgetPredicate((w) => w is DPressable && (w.id ?? '').startsWith('meals.add.'));

  group('meals', () {
    testWidgets('UX-10: the planner shows skeletons, not free slots, while the week loads', (tester) async {
      final handle = tester.ensureSemantics();
      final controller = StreamController<List<PlannedMeal>>.broadcast();
      final h = await AppHarness.demo(tester, overrides: [mealsInRangeProvider.overrideWith((ref, range) => controller.stream)]);
      h.container.read(routerProvider).go('/meals');
      await h.settle();
      expect(byId('screen.meals'), findsOneWidget);
      expect(find.byType(DSkeleton), findsWidgets);
      expect(addTargets(), findsNothing, reason: 'no add targets before the plan is known');
      expect(find.textContaining('Nothing planned this week'), findsNothing);
      await h.shutdown();
      await controller.close();
      handle.dispose();
    });

    testWidgets('UX-10: a planner error shows a retry instead of an empty week', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await AppHarness.demo(tester, overrides: [
        mealsInRangeProvider.overrideWith((ref, range) => Stream<List<PlannedMeal>>.error(StateError('boom'))),
      ]);
      h.container.read(routerProvider).go('/meals');
      await h.settle();
      expect(byId('meals.error'), findsOneWidget);
      expect(byId('meals.retry'), findsOneWidget);
      expect(byId('meals.summary.retry'), findsOneWidget);
      expect(addTargets(), findsNothing, reason: 'no free slots on error');
      expect(find.textContaining('Nothing planned this week'), findsNothing);
      await tester.tap(byId('meals.retry'));
      await h.settle();
      expect(byId('meals.error'), findsOneWidget, reason: 'still failing: retry did not crash');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('UX-10: the recipe box shows skeletons while loading and a retry on error', (tester) async {
      final handle = tester.ensureSemantics();
      final controller = StreamController<Map<String, Recipe>>.broadcast();
      final h = await AppHarness.demo(tester, overrides: [localRecipesProvider.overrideWith((ref) => controller.stream)]);
      h.container.read(routerProvider).go('/meals');
      await h.settle();
      h.container.read(mealsTabProvider.notifier).show(MealsTab.box);
      await h.settle();
      expect(find.byType(DSkeleton), findsWidgets);
      expect(byId('box.empty'), findsNothing);
      expect(byId('box.error'), findsNothing);
      await h.shutdown();
      await controller.close();

      final h2 = await AppHarness.demo(tester, overrides: [
        localRecipesProvider.overrideWith((ref) => Stream<Map<String, Recipe>>.error(StateError('boom'))),
      ]);
      h2.container.read(routerProvider).go('/meals');
      await h2.settle();
      h2.container.read(mealsTabProvider.notifier).show(MealsTab.box);
      await h2.settle();
      expect(byId('box.error'), findsOneWidget);
      expect(byId('box.retry'), findsOneWidget);
      expect(byId('box.empty'), findsNothing, reason: 'an error is not an empty recipe box');
      await h2.shutdown();
      handle.dispose();
    });
  });

  group('calendar', () {
    Future<AppHarness> calendarWith(WidgetTester tester, List<Override> overrides) async {
      final h = await AppHarness.demo(tester, overrides: [
        ...overrides,
      ]);
      return h;
    }

    testWidgets('UX-10: the month view shows skeletons while loading and a retry on error', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await calendarWith(tester, [
        occurrencesProvider.overrideWith((ref, range) => const AsyncValue<List<Occurrence>>.loading()),
      ]);
      h.container.read(routerProvider).go('/calendar');
      await h.settle();
      await tester.tap(byId('cal.view.month'));
      await h.settle();
      expect(find.byType(DSkeleton), findsWidgets);
      expect(paintedSpots('cal.month.'), isEmpty);
      await h.shutdown();

      var failing = true;
      final h2 = await calendarWith(tester, [
        occurrencesProvider.overrideWith((ref, range) => failing
            ? const AsyncValue<List<Occurrence>>.error('boom', StackTrace.empty)
            : const AsyncValue<List<Occurrence>>.data(<Occurrence>[])),
      ]);
      h2.container.read(routerProvider).go('/calendar');
      await h2.settle();
      await tester.tap(byId('cal.view.month'));
      await h2.settle();
      expect(byId('cal.month.error'), findsOneWidget);
      expect(byId('cal.month.retry'), findsOneWidget);
      expect(paintedSpots('cal.month.'), isEmpty);
      failing = false;
      await tester.tap(byId('cal.month.retry'));
      await h2.settle();
      expect(byId('cal.month.error'), findsNothing);
      expect(paintedSpots('cal.month.'), isNotEmpty);
      await h2.shutdown();
      handle.dispose();
    });

    testWidgets('UX-10: a day sheet error shows retry, not “A free day”', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await calendarWith(tester, [
        occurrencesProvider.overrideWith((ref, range) => range.days == 1
            ? const AsyncValue<List<Occurrence>>.error('boom', StackTrace.empty)
            : const AsyncValue<List<Occurrence>>.data(<Occurrence>[])),
      ]);
      h.container.read(routerProvider).go('/calendar');
      await h.settle();
      await tester.tap(byId('cal.view.month'));
      await h.settle();
      await tester.tapAt(paintedSpot('cal.month.2026-10-03').rect.center);
      await h.settle();
      expect(byId('cal.daysheet'), findsOneWidget);
      expect(byId('cal.daysheet.error'), findsOneWidget);
      expect(byId('cal.daysheet.retry'), findsOneWidget);
      expect(find.text('A free day'), findsNothing);
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('UX-10: the agenda shows skeletons while loading and a retry on error', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await calendarWith(tester, [
        occurrencesProvider.overrideWith((ref, range) => const AsyncValue<List<Occurrence>>.loading()),
      ]);
      h.container.read(routerProvider).go('/calendar');
      await h.settle();
      await tester.tap(byId('cal.view.agenda'));
      await h.settle();
      expect(find.byType(DSkeleton), findsWidgets);
      expect(find.text('Nothing planned today'), findsNothing);
      await h.shutdown();

      final h2 = await calendarWith(tester, [
        occurrencesProvider.overrideWith((ref, range) => const AsyncValue<List<Occurrence>>.error('boom', StackTrace.empty)),
      ]);
      h2.container.read(routerProvider).go('/calendar');
      await h2.settle();
      await tester.tap(byId('cal.view.agenda'));
      await h2.settle();
      expect(byId('agenda.error'), findsOneWidget);
      expect(byId('agenda.retry'), findsOneWidget);
      expect(find.text('Nothing planned today'), findsNothing);
      expect(find.text('Nothing coming up'), findsNothing);
      await h2.shutdown();
      handle.dispose();
    });

    testWidgets('UX-10: the time grid shows skeletons while loading and a retry on error; error is not loaded', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await calendarWith(tester, [
        occurrencesProvider.overrideWith((ref, range) => const AsyncValue<List<Occurrence>>.loading()),
      ]);
      h.container.read(routerProvider).go('/calendar');
      await h.settle();
      await tester.tap(byId('cal.view.week'));
      await h.settle();
      expect(find.byType(DSkeleton), findsWidgets);
      expect(find.text('Nobody to show yet'), findsNothing);
      await h.shutdown();

      final h2 = await calendarWith(tester, [
        occurrencesProvider.overrideWith((ref, range) => const AsyncValue<List<Occurrence>>.error('boom', StackTrace.empty)),
      ]);
      h2.container.read(routerProvider).go('/calendar');
      await h2.settle();
      await tester.tap(byId('cal.view.week'));
      await h2.settle();
      expect(byId('cal.grid.error'), findsOneWidget);
      expect(byId('cal.grid.retry'), findsOneWidget);
      expect(find.text('Nobody to show yet'), findsNothing);
      final today = h2.container.read(todayProvider);
      final sub = h2.container.listen(gridDaysProvider((range: DayRange(today, 7), people: false)), (_, _) {});
      await h2.settle(2);
      expect(sub.read().loaded, isFalse, reason: 'an error is not loaded/free');
      sub.close();
      await h2.shutdown();
      handle.dispose();
    });
  });
}
