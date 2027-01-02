import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/features/kids/kids_ops.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// Full-screen kid surfaces exit only through the grown-up corner:
/// a 3-second hold, then a fresh PIN (SPEC §11.10.6, §9.3).
void main() {
  const kid = 'p-ava';

  Future<void> enterPin(WidgetTester tester, AppHarness h, String pin) async {
    for (final d in pin.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await h.settle(10);
  }

  Future<void> systemBackMustNotExit(WidgetTester tester, AppHarness h, String screenId) async {
    await tester.binding.handlePopRoute();
    await h.settle();
    expect(byId(screenId), findsOneWidget, reason: 'system Back must not leave a kid surface');
  }

  Future<void> tapMustNotExit(WidgetTester tester, AppHarness h, String closeId, String screenId) async {
    await tester.tap(byId(closeId));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await h.settle();
    expect(byId(screenId), findsOneWidget, reason: 'a tap must not leave a kid surface');
    expect(byId('grownup.sheet'), findsNothing);
  }

  Future<void> holdAndPin(WidgetTester tester, AppHarness h, String closeId) async {
    final g = await tester.startGesture(tester.getCenter(byId(closeId)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget, reason: 'the hold asks for a fresh PIN');
    expect(byId('pin.dots'), findsOneWidget);
    await enterPin(tester, h, '2468');
    expect(byId('grownup.sheet'), findsNothing);
  }

  testWidgets('SPEC §11.10.6: board, routine and sticker book exits need a 3 s hold and a fresh PIN', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    await h.settle();
    // A cached unlock must not let a kid leave: a fresh PIN is still required.
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();
    h.container.read(routerProvider).go('/kids');
    await h.settle();

    await h.write((w) => showBoardOps(
          w.op,
          kidId: kid,
          kind: BoardKind.choice,
          title: 'Which snack?',
          items: const [RoutineStep(id: 'item-0', title: 'Apple', emoji: '🍎'), RoutineStep(id: 'item-1', title: 'Banana', emoji: '🍌')],
          date: h.container.read(todayProvider),
        ));
    await tester.ensureVisible(byId('kids.board'));
    await tester.tap(byId('kids.board'));
    await h.settle();
    expect(byId('screen.board'), findsOneWidget);
    await systemBackMustNotExit(tester, h, 'screen.board');
    await tapMustNotExit(tester, h, 'board.close', 'screen.board');
    await holdAndPin(tester, h, 'board.close');
    expect(byId('screen.board'), findsNothing);

    await tester.ensureVisible(byId('kids.routine.rt-morning'));
    await tester.pump();
    await tester.tap(byId('kids.routine.rt-morning'));
    await h.settle();
    expect(byId('screen.routine'), findsOneWidget);
    await systemBackMustNotExit(tester, h, 'screen.routine');
    await tapMustNotExit(tester, h, 'routine.close', 'screen.routine');
    await holdAndPin(tester, h, 'routine.close');
    expect(byId('screen.routine'), findsNothing);

    await tester.ensureVisible(byId('kids.stickers'));
    await tester.pump();
    await tester.tap(byId('kids.stickers'));
    await h.settle();
    expect(byId('screen.stickers'), findsOneWidget);
    await systemBackMustNotExit(tester, h, 'screen.stickers');
    await tapMustNotExit(tester, h, 'stickers.close', 'screen.stickers');
    await holdAndPin(tester, h, 'stickers.close');
    expect(byId('screen.stickers'), findsNothing);

    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §11.10.6: system Back cannot leave a Toybox game; the home button does', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await openToyboxGame(tester, 'bubbles');
    await tester.binding.handlePopRoute();
    await h.settle();
    expect(byId('screen.game'), findsOneWidget, reason: 'system Back must not leave a game');
    expect(byId('game.bubbles'), findsOneWidget);
    await tester.tap(byId('game.home'));
    await h.settle();
    expect(byId('screen.game'), findsNothing);
    expect(byId('screen.toybox'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
}
