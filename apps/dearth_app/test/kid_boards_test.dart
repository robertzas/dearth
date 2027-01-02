import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/features/kids/kids_data.dart';
import 'package:dearth_app/features/kids/kids_ops.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// First–Then and choice boards (SPEC FR-KID-09/10) on the demo household.
void main() {
  const kid = 'p-ava';

  Future<void> tap(WidgetTester tester, AppHarness h, String id) async {
    await tester.ensureVisible(byId(id));
    await tester.pump();
    await tester.tap(byId(id));
    await h.settle();
  }

  Future<void> hold(WidgetTester tester, AppHarness h, String id) async {
    await tester.ensureVisible(byId(id));
    await tester.pump();
    final g = await tester.startGesture(tester.getCenter(byId(id)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle(30);
  }

  Future<AppHarness> kids(WidgetTester tester, {Size size = const Size(1920, 1080), RecordingSound? sound}) async {
    final h = await AppHarness.demo(tester, size: size, sound: sound ?? RecordingSound());
    h.container.read(routerProvider).go('/kids');
    await h.settle();
    return h;
  }

  Future<void> show(AppHarness h, BoardKind kind, List<(String, String)> items, {String title = 'Which one?'}) => h.write((w) => showBoardOps(
        w.op,
        kidId: kid,
        kind: kind,
        title: title,
        items: [for (final (i, it) in items.indexed) RoutineStep(id: 'item-$i', title: it.$1, emoji: it.$2)],
        date: h.container.read(todayProvider),
      ));

  testWidgets('FR-KID-09: brush teeth, then a story: made in four taps, spoken, done in two', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await kids(tester, sound: sound);
    expect(byId('kids.board'), findsNothing);

    await tap(tester, h, 'kids.board.new.first_then');
    await tap(tester, h, 'board.picture.brush_teeth');
    await tap(tester, h, 'board.show');
    expect(byId('screen.board'), findsNothing, reason: 'one picture is no board yet');
    expect(byId('toast'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5)); // it goes, off the pictures
    await tap(tester, h, 'board.picture.story');
    expect(labelOf(tester, 'board.slot.1'), startsWith('Then: Story'));
    await tap(tester, h, 'board.show');
    expect(byId('screen.board'), findsOneWidget);
    expectNoFallbackText(byId('screen.board'));
    expect(labelOf(tester, 'board.card.0'), 'First: Brush teeth, now');
    expect(labelOf(tester, 'board.card.1'), 'Then: Story');
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));
    expect(sound.said, [kBoardFirstClip, 'board_do_brush_teeth', kBoardThenClip, 'board_do_story']);

    // The story waits for the teeth.
    await tap(tester, h, 'board.card.1');
    expect(labelOf(tester, 'board.card.1'), 'Then: Story');

    sound.said.clear();
    await tap(tester, h, 'board.card.0');
    expect(labelOf(tester, 'board.card.0'), 'First: Brush teeth, done');
    expect(labelOf(tester, 'board.card.1'), 'Then: Story, now');
    expect(sound.said.first, kBoardThenClip);
    await tester.pump(const Duration(seconds: 1));
    await tap(tester, h, 'board.card.1');
    expect(labelOf(tester, 'board.title'), 'All done!');
    expect(sound.said.last, kBoardDoneClip);
    await tester.pump(const Duration(seconds: 4));

    // It has served: her page shows it no more, and it earned nothing.
    await hold(tester, h, 'board.close');
    expect(byId('kids.board'), findsNothing);
    final earned = await tester.runAsync(() => ledgerFor(h.db, 'routine_runs', routineRunId(kidBoardId(kid), h.container.read(todayProvider), kid)));
    expect(earned, isEmpty);
    // Nor is it a routine anywhere.
    expect(h.container.read(kidRoutinesTodayProvider(kid)).map((r) => r.routine.id), isNot(contains(kidBoardId(kid))));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-KID-10: a choice of three; the pick shows on her page and she may change her mind', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await kids(tester, sound: sound);
    await tap(tester, h, 'kids.board.new.choice');
    await tap(tester, h, 'board.question.snack');
    await tap(tester, h, 'board.picture.apple');
    await tap(tester, h, 'board.picture.banana');
    // One of our own words, without a clip.
    await tester.ensureVisible(byId('board.own'));
    await tester.enterText(find.descendant(of: byId('board.own'), matching: find.byType(EditableText)), 'Grandma’s soup');
    await tap(tester, h, 'board.own.add');
    await tap(tester, h, 'board.show');
    await tester.pump(const Duration(seconds: 1));
    expect(sound.said, ['board_ask_snack']);
    expect(labelOf(tester, 'board.title'), 'Which snack?');

    await tap(tester, h, 'board.card.1');
    expect(labelOf(tester, 'board.card.1'), 'Banana, picked');
    expect(sound.said.last, wordNamed('banana').clip);
    await tester.pump(const Duration(seconds: 1));
    await tap(tester, h, 'board.card.2');
    expect(labelOf(tester, 'board.card.1'), 'Banana');
    expect(labelOf(tester, 'board.card.2'), 'Grandma’s soup, picked');
    await tester.pump(const Duration(seconds: 4));
    await hold(tester, h, 'board.close');
    expect(labelOf(tester, 'kids.board'), 'Which snack? Picked: Grandma’s soup');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('putting a board away closes it, and Undo brings it back', (tester) async {
    final h = await kids(tester);
    await show(h, BoardKind.firstThen, const [('Bath', '🛁'), ('Story', '📖')]);
    await tap(tester, h, 'kids.board');
    await tap(tester, h, 'board.clear');
    expect(byId('screen.board'), findsNothing);
    expect(byId('kids.board'), findsNothing);
    await tester.tap(byId('toast.action'));
    await h.settle();
    expect(byId('kids.board'), findsOneWidget);
    await h.shutdown();
  });

  testWidgets('a kid’s-room display shows the board and takes her taps, but makes none', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await kids(tester);
    await h.write((w) => [w.op('devices', h.container.read(sessionProvider).effectiveDeviceId, {'role': DeviceRole.kidRoom})]);
    await show(h, BoardKind.choice, const [('Dinosaur', '🦕'), ('Star', '⭐')], title: 'Which pajamas?');
    expect(byId('kids.board.new.first_then'), findsNothing);
    expect(byId('kids.board.new.choice'), findsNothing);
    await tap(tester, h, 'kids.board');
    expect(byId('board.clear'), findsNothing);
    await tap(tester, h, 'board.card.0');
    expect(labelOf(tester, 'board.card.0'), 'Dinosaur, picked');
    await tester.pump(const Duration(seconds: 4));
    await h.shutdown();
    handle.dispose();
  });

  for (final size in const [Size(390, 844), Size(844, 390), Size(1080, 1920), Size(1920, 1080)]) {
    testWidgets('both boards lay out on a ${size.width.toInt()}×${size.height.toInt()} screen, long words and all', (tester) async {
      final h = await kids(tester, size: size);
      await show(h, BoardKind.choice, const [('Grandma and Grandpa’s house', '🏡'), ('The very big playground', '🛝'), ('Movie', '🍿')], title: 'Where should we go after breakfast today?');
      await tap(tester, h, 'kids.board');
      for (var i = 0; i < 3; i++) {
        expect(tester.getSize(byId('board.card.$i')).shortestSide, greaterThan(100));
      }
      await show(h, BoardKind.firstThen, const [('Brush teeth', '🪥'), ('Grandma and Grandpa’s house', '🏡')]);
      expect(byId('board.card.1'), findsOneWidget);
      expect(byId('board.card.2'), findsNothing);
      await h.shutdown();
    });
  }
}
