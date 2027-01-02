import 'dart:async';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household_data.dart';
import 'package:dearth_app/features/photos/photos_data.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

void main() {
  testWidgets('UX-10: the Photos empty state sends families to Settings → Photos', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/photos');
    await h.settle();
    expect(byId('photos.add'), findsOneWidget);
    await tester.ensureVisible(byId('photos.add'));
    await tester.tap(byId('photos.add'));
    await h.settle();
    expect(byId('screen.settings'), findsOneWidget);
    expect(byId('photos.add.amazon'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('UX-10: Photos shows a skeleton while loading and an error with retry', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, overrides: [photoItemsProvider.overrideWithValue(const AsyncValue<List<PhotoItem>>.loading())]);
    h.container.read(routerProvider).go('/photos');
    await h.settle();
    expect(find.byType(DSkeleton), findsWidgets);
    expect(byId('photos.add'), findsNothing);
    await h.shutdown();
    handle.dispose();

    final h2 = await AppHarness.demo(tester, overrides: [photoItemsProvider.overrideWithValue(const AsyncValue<List<PhotoItem>>.error('boom', StackTrace.empty))]);
    h2.container.read(routerProvider).go('/photos');
    await h2.settle();
    expect(byId('photos.retry'), findsOneWidget);
    expect(find.text('Couldn’t load the photos'), findsOneWidget);
    await h2.shutdown();
  });

  testWidgets('UX-11: a deep-linked list waits for its data instead of flashing “List not found”', (tester) async {
    final handle = tester.ensureSemantics();
    final controller = StreamController<List<DList>>();
    addTearDown(controller.close);
    final h = await AppHarness.demo(tester, size: const Size(390, 844), overrides: [listsProvider.overrideWith((ref) => controller.stream)]);
    h.container.read(routerProvider).go('/lists/list-shopping');
    await h.settle();
    expect(find.text('List not found'), findsNothing);
    expect(find.byType(DSkeleton), findsWidgets);
    controller.add(const []);
    await h.settle();
    expect(find.text('List not found'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('UX-18/L6: wide Lists shows a skeleton, not “No lists yet”, while lists load', (tester) async {
    final handle = tester.ensureSemantics();
    final controller = StreamController<List<DList>>();
    addTearDown(controller.close);
    final h = await AppHarness.demo(tester, overrides: [listsProvider.overrideWith((ref) => controller.stream)]);
    h.container.read(routerProvider).go('/lists');
    await h.settle();
    expect(find.text('No lists yet'), findsNothing);
    expect(find.byType(DSkeleton), findsWidgets);
    expect(byId('lists.detail.retry'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('UX-18/L6: wide Lists offers retry, not “No lists yet”, when lists fail to load', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, overrides: [listsProvider.overrideWithValue(const AsyncValue<List<DList>>.error('boom', StackTrace.empty))]);
    h.container.read(routerProvider).go('/lists');
    await h.settle();
    expect(find.text('No lists yet'), findsNothing);
    expect(byId('lists.retry'), findsOneWidget);
    expect(byId('lists.detail.retry'), findsOneWidget);
    expect(find.text('Couldn’t load the lists'), findsNWidgets(2));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('UX-11: list items have a visible, labelled remove action that keeps undo', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    final item = (await tester.runAsync(() => h.db.select(h.db.listItems).get()))!.firstWhere((i) => !i.deleted);
    h.container.read(routerProvider).go('/lists/${item.listId}');
    await h.settle();
    expect(byId('list.item.remove.${item.id}'), findsOneWidget);
    expect(labelOf(tester, 'list.item.remove.${item.id}'), contains('Remove'));
    await tester.ensureVisible(byId('list.item.remove.${item.id}'));
    await tester.tap(byId('list.item.remove.${item.id}'));
    await h.settle();
    expect(byId('list.item.${item.id}'), findsNothing);
    expect(byId('toast.action'), findsOneWidget, reason: 'undo stays available');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('UX-12: phone navigation has Approvals and an Add chooser for events, list items and notes', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, size: const Size(390, 844));
    expect(byId('nav.approvals'), findsOneWidget);
    expect(byId('nav.calendar'), findsNothing);
    expect(byId('nav.more'), findsOneWidget);

    await tester.tap(byId('nav.approvals'));
    await h.settle();
    expect(byId('screen.kids'), findsOneWidget);
    expect(find.text('HOUSEHOLD CHORES TODAY'), findsOneWidget, reason: 'Approvals opens the grown-ups tab');

    // Note path.
    await tester.tap(byId('nav.add'));
    await h.settle();
    expect(byId('add.event'), findsOneWidget);
    expect(byId('add.listitem'), findsOneWidget);
    expect(byId('add.note'), findsOneWidget);
    await tester.tap(byId('add.note'));
    await h.settle();
    await tester.enterText(find.descendant(of: byId('add.note.input'), matching: find.byType(EditableText)), 'Bins go out tonight');
    await tester.tap(byId('add.note.add'));
    await h.settle();
    final notes = (await tester.runAsync(() => h.db.select(h.db.notes).get()))!;
    expect(notes.any((n) => n.body == 'Bins go out tonight'), isTrue);
    await tester.tap(byId('toast.dismiss'));
    await h.settle();

    // List item path.
    await tester.tap(byId('nav.add'));
    await h.settle();
    await tester.tap(byId('add.listitem'));
    await h.settle();
    await tester.enterText(find.descendant(of: byId('add.listitem.input'), matching: find.byType(EditableText)), 'Library books');
    await tester.tap(byId('add.listitem.add'));
    await h.settle();
    final items = (await tester.runAsync(() => h.db.select(h.db.listItems).get()))!;
    expect(items.any((i) => i.itemText == 'Library books'), isTrue);
    await tester.tap(byId('toast.dismiss'));
    await h.settle();

    // Event path opens the existing quick add.
    await tester.tap(byId('nav.add'));
    await h.settle();
    await tester.tap(byId('add.event'));
    await h.settle();
    expect(byId('quickadd.input'), findsOneWidget);
    await tester.tap(byId('sheet.close'));
    await h.settle();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('UX-16: the role selector only offers roles whose layouts exist', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/settings/device');
    await h.settle();
    await tester.ensureVisible(byId('device.role.kitchen'));
    await h.settle();
    expect(byId('device.role.entry'), findsNothing);
    expect(byId('device.role.personal'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
}
