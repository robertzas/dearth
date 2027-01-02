import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show EditableText, Scrollable;

import 'support/app_harness.dart';

/// SPEC §9.3: a PIN-gated sheet opened before an auto-relock must ask for the
/// PIN again before saving, deleting or changing anything.
void main() {
  Future<void> enterPin(WidgetTester tester, AppHarness h, String pin) async {
    for (final d in pin.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await h.settle();
  }

  Future<void> seedPin(AppHarness h) => h.write((w) => [
        w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468')}),
      ]);

  Future<void> openSettings(WidgetTester tester, AppHarness h, String section) async {
    h.container.read(routerProvider).go('/settings/$section');
    await h.settle();
    if (byId('settings.unlock').evaluate().isNotEmpty) {
      await tester.tap(byId('settings.unlock'));
      await h.settle();
      expect(byId('grownup.sheet'), findsOneWidget);
      await enterPin(tester, h, '2468');
      await h.settle();
    }
  }

  Future<Chore> chore(AppHarness h, String id) async => (await h.tester.runAsync(() => (h.db.select(h.db.chores)..where((c) => c.id.equals(id))).getSingle()))!;

  testWidgets('a chore editor save after auto-relock asks for the PIN and writes nothing until it is entered', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await seedPin(h);
    await openSettings(tester, h, 'kids');
    await tester.ensureVisible(byId('chores.ch-toys'));
    await h.settle(2);
    await tester.tap(byId('chores.ch-toys'));
    await h.settle();
    expect(byId('chore.editor'), findsOneWidget);

    await tester.enterText(find.descendant(of: byId('chore.title'), matching: find.byType(EditableText)), 'Toys away');
    await h.settle(2);
    h.container.read(grownUpProvider.notifier).lock();
    await h.settle();
    await tester.ensureVisible(byId('chore.save'));
    await tester.tap(byId('chore.save'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget, reason: 'the relocked gate asks again');
    expect((await chore(h, 'ch-toys')).title, 'Toys in the bin');

    await enterPin(tester, h, '2468');
    expect(byId('chore.editor'), findsNothing);
    expect((await chore(h, 'ch-toys')).title, 'Toys away');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('a routine editor delete after auto-relock asks for the PIN and does not delete', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await seedPin(h);
    await openSettings(tester, h, 'kids');
    await tester.scrollUntilVisible(byId('routines.rt-morning'), 200, scrollable: find.byType(Scrollable).last);
    await h.settle(2);
    await tester.tap(byId('routines.rt-morning'));
    await h.settle();
    expect(byId('routine.editor'), findsOneWidget);

    h.container.read(grownUpProvider.notifier).lock();
    await h.settle();
    await tester.ensureVisible(byId('routine.delete'));
    await tester.tap(byId('routine.delete'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    final rows = (await tester.runAsync(() => h.db.select(h.db.routines).get()))!;
    final row = rows.singleWhere((r) => r.id == 'rt-morning');
    expect(row.deleted, isFalse, reason: 'no delete without the PIN');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('a reward editor save after auto-relock asks for the PIN and writes nothing until it is entered', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await seedPin(h);
    await openSettings(tester, h, 'kids');
    await tester.scrollUntilVisible(byId('rewards.rw-story'), 200, scrollable: find.byType(Scrollable).last);
    await h.settle(2);
    await tester.tap(byId('rewards.rw-story'));
    await h.settle();
    expect(byId('reward.editor'), findsOneWidget);

    await tester.enterText(find.descendant(of: byId('reward.title'), matching: find.byType(EditableText)), 'Two stories');
    await h.settle(2);
    h.container.read(grownUpProvider.notifier).lock();
    await h.settle();
    await tester.ensureVisible(byId('reward.save'));
    await tester.tap(byId('reward.save'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    final before = (await tester.runAsync(() => (h.db.select(h.db.rewards)..where((r) => r.id.equals('rw-story'))).getSingle()))!;
    expect(before.title, 'Extra bedtime story');

    await enterPin(tester, h, '2468');
    expect(byId('reward.editor'), findsNothing);
    final after = (await tester.runAsync(() => (h.db.select(h.db.rewards)..where((r) => r.id.equals('rw-story'))).getSingle()))!;
    expect(after.title, 'Two stories');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('a person editor save after auto-relock asks for the PIN and writes nothing until it is entered', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await seedPin(h);
    await openSettings(tester, h, 'people');
    await tester.ensureVisible(byId('people.p-ava'));
    await h.settle(2);
    await tester.tap(byId('people.p-ava'));
    await h.settle();
    expect(byId('profile.editor'), findsOneWidget);

    await tester.enterText(find.descendant(of: byId('profile.name'), matching: find.byType(EditableText)), 'Ava B');
    await h.settle(2);
    h.container.read(grownUpProvider.notifier).lock();
    await h.settle();
    await tester.ensureVisible(byId('profile.save'));
    await tester.tap(byId('profile.save'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    final before = (await tester.runAsync(() => (h.db.select(h.db.profiles)..where((p) => p.id.equals('p-ava'))).getSingle()))!;
    expect(before.name, 'Ava');

    await enterPin(tester, h, '2468');
    expect(byId('profile.editor'), findsNothing);
    final after = (await tester.runAsync(() => (h.db.select(h.db.profiles)..where((p) => p.id.equals('p-ava'))).getSingle()))!;
    expect(after.name, 'Ava B');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('photo options after auto-relock ask for the PIN before hiding a photo', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await seedPin(h);
    await h.write((w) => [
          w.op('photo_sources', 'src-nas', {'kind': 'folder', 'name': 'Family NAS', 'enabled': true}),
          w.op('photo_items', 'ph-lake', {
            'source_id': 'src-nas',
            'blob_ref': 'a1b2c3d4e5f60718293a4b5c6d7e8f90a1b2c3d4e5f60718293a4b5c6d7e8f90',
            'width': 1600,
            'height': 1000,
          }),
        ]);
    h.container.read(displayProvider.notifier).startScreensaver();
    await h.settle();
    await tester.longPress(byId('screensaver'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    await enterPin(tester, h, '2468');
    expect(byId('ss.options'), findsOneWidget);

    h.container.read(grownUpProvider.notifier).lock();
    await h.settle();
    await tester.tap(byId('ss.hide'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget, reason: 'hiding re-checks the relocked gate');
    var row = (await tester.runAsync(() => (h.db.select(h.db.photoItems)..where((p) => p.id.equals('ph-lake'))).getSingle()))!;
    expect(row.hidden, isFalse, reason: 'no hide without the PIN');

    await enterPin(tester, h, '2468');
    await h.settle(5);
    row = (await tester.runAsync(() => (h.db.select(h.db.photoItems)..where((p) => p.id.equals('ph-lake'))).getSingle()))!;
    expect(row.hidden, isTrue);
    expect(byId('ss.options'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });
}
