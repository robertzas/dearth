import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// Regression tests for calendar interactions after the grown-up PIN gate:
/// the first long press after unlocking gives guidance and a second works, and
/// editing a repeating occurrence opens the editor.
void main() {
  const sat = LocalDate(2026, 10, 3);

  Future<void> enterPin(WidgetTester tester, AppHarness h, String pin) async {
    for (final d in pin.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await h.settle(15);
  }

  Future<Event> event(AppHarness h, String id) async => (await h.tester.runAsync(() => (h.db.select(h.db.events)..where((e) => e.id.equals(id))).getSingle()))!;

  Future<void> openCalendar(WidgetTester tester, AppHarness h, String view) async {
    h.container.read(routerProvider).go('/calendar');
    await h.settle();
    await tester.tap(byId('cal.view.$view'));
    await h.settle();
  }

  testWidgets('FR-CAL-14: after a PIN unlock the first long press says to press again, and a second drag moves the event', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await openCalendar(tester, h, 'day');
    final hour = (paintedSpot('event.block.ev-story').rect.height + 2) * 60 / 45;
    final start = paintedSpot('event.block.ev-story').rect.center;
    final g = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 700));
    await g.up();
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);

    await enterPin(tester, h, '2468');
    expect(byId('toast'), findsOneWidget);
    expect(find.textContaining('Long-press the event again to move it'), findsOneWidget);
    final unchanged = await event(h, 'ev-story');
    final time = h.container.read(householdTimeProvider);
    expect(unchanged.startMs, time.msAt(sat, 10, 30));

    final g2 = await tester.startGesture(paintedSpot('event.block.ev-story').rect.center);
    await tester.pump(const Duration(milliseconds: 700));
    await g2.moveBy(Offset(0, hour / 2));
    await tester.pump();
    await g2.moveBy(Offset(0, hour / 2));
    await tester.pump();
    await g2.up();
    await h.settle();
    final moved = await event(h, 'ev-story');
    expect(moved.startMs, time.msAt(sat, 11, 30));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-CAL-13: editing a repeating occurrence after entering the PIN opens the editor', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    h.container.read(routerProvider).go('/calendar');
    await h.settle();
    await tester.tap(byId('cal.view.agenda'));
    await h.settle();
    await tester.tap(byId('event.ev-swim').first);
    await h.settle();
    expect(byId('event.sheet'), findsOneWidget);
    await tester.ensureVisible(byId('event.sheet.edit'));
    await tester.tap(byId('event.sheet.edit'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    await enterPin(tester, h, '2468');
    await h.settle(10);
    expect(byId('event.editor'), findsOneWidget, reason: 'the editor opens after the PIN sheet closes');
    expect(byId('event.sheet'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });
}
