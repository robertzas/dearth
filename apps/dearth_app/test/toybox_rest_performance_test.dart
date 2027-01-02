import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/toybox_harness.dart';

/// PERF-2: a game's board mounts with no per-item implicit animation
/// controllers or tickers at rest (SPEC §12.1). Only page/ambient motion a
/// game deliberately runs (Word Pop's drifting bubbles) may schedule frames.
void main() {
  testWidgets('PERF-2: Toybox games mount no eager implicit animation controllers at rest', (tester) async {
    final (h, ava) = await openToybox(tester);
    const games = [
      ('paint', 3),
      ('sudoku', 1),
      ('spell', 1),
      ('memory', 3),
      ('biglittle', 1),
      ('sizes', 1),
      ('zoo', 1),
      ('whosthat', 1),
      ('breathe', 1),
      ('wordpop', 1),
    ];
    for (final (id, level) in games) {
      final navigator = await pushToyboxGame(h, ava, gameById(id)!, level, frames: 2);
      // Let the Push route's default 300 ms transition finish, before the
      // games' 600 ms prompt timers.
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      for (final (name, finder) in [
        ('AnimatedContainer', find.byType(AnimatedContainer)),
        ('AnimatedPositioned', find.byType(AnimatedPositioned)),
        ('AnimatedScale', find.byType(AnimatedScale)),
        ('AnimatedRotation', find.byType(AnimatedRotation)),
        ('AnimatedOpacity', find.byType(AnimatedOpacity)),
        ('TweenAnimationBuilder', find.byWidgetPredicate((w) => w is TweenAnimationBuilder)),
      ]) {
        expect(finder, findsNothing, reason: '$id mounts $name at rest');
      }
      // Word Pop's AmbientTicker drifts its bubbles by design; every other
      // game must be completely still after the arrival fade.
      if (id == 'wordpop') {
        expect(tester.binding.transientCallbackCount, lessThanOrEqualTo(1), reason: '$id schedules frames at rest');
      } else {
        expect(tester.binding.transientCallbackCount, 0, reason: '$id schedules frames at rest');
      }
      navigator.pop();
      await h.settle(3);
    }
    await h.shutdown();
  });
}
