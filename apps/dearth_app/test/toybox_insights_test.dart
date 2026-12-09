import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/features/toybox/toybox_data.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// The grown-ups' view of a kid's Toybox (SPEC FR-TOY-06) in Settings →
/// Toybox, on the demo household (Ava is 2½; the clock is a Saturday).
void main() {
  testWidgets('FR-TOY-06: Ava’s week, the skills behind it and the games she hasn’t tried, from rounds on any display', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/settings/toybox');
    await h.settle();
    // The section is one long column: bring a row on screen before reading it.
    Future<String> read(String id) async {
      await tester.ensureVisible(byId(id));
      await h.settle(2);
      return labelOf(tester, id);
    }

    expect(await read('toybox.week.summary'), startsWith('No games in the last seven days'));

    final now = h.container.read(householdTimeProvider).nowMs();
    const day = 86400000, minute = 60000;
    var n = 0;
    Op round(DataWriter w, String game, String result, {int level = 1, int ms = minute, int at = 0}) =>
        w.op('game_events', 'ge-${n++}', {'profile_id': 'p-ava', 'game': game, 'level': level, 'result': result, 'duration_ms': ms, 'at_ms': at}, kind: OpKind.insertOnly);
    await h.write((w) => [
          // Today: three wins at Bubble Pop's top level (4): mastered.
          for (var i = 0; i < 3; i++) round(w, 'bubbles', GameResult.win, level: 4, at: now - (i + 1) * minute),
          // A peek at the farm, left before a round finished: time, not a play.
          round(w, 'farm', GameResult.played, at: now - 10 * minute),
          // Yesterday: Counting Garden.
          round(w, 'counting', GameResult.win, at: now - day),
          round(w, 'counting', GameResult.win, at: now - day + minute),
          round(w, 'counting', GameResult.miss, at: now - day + 2 * minute),
          // Three days ago: two painting sessions.
          for (var i = 0; i < 2; i++) round(w, 'paint', GameResult.played, ms: 5 * minute, at: now - 3 * day + i * 10 * minute),
          // A month ago, out of the week: Memory Match mastered.
          for (var i = 0; i < 3; i++) round(w, 'memory', GameResult.win, level: 6, at: now - 30 * day + i * minute),
          // Another kid's rounds don't count.
          w.op('game_events', 'ge-other', {'profile_id': 'p-other', 'game': 'jigsaw', 'level': 1, 'result': GameResult.win, 'duration_ms': 9 * minute, 'at_ms': now}, kind: OpKind.insertOnly),
        ]);
    await h.settle();

    expect(await read('toybox.week.summary'), '17 min · 8 rounds, Played on 3 of the last 7 days · 4 games');
    expect(await read('toybox.week.game.paint'), 'Paint Studio, 10 min · 2 sessions · level 1 of 3');
    expect(await read('toybox.week.game.bubbles'), 'Bubble Pop, 3 min · 3 rounds · mastered');
    expect(await read('toybox.week.game.counting'), 'Counting Garden, 3 min · 3 rounds · level 1 of 4');
    expect(await read('toybox.week.game.farm'), 'Animal Farm, 1 min · opened, no round finished · level 1 of 3');
    expect(byId('toybox.week.game.memory'), findsNothing, reason: 'played a month ago');

    expect(await read('toybox.skill.cause-and-effect'), 'Cause and effect, 3 rounds in Bubble Pop · mastered in Bubble Pop');
    expect(await read('toybox.skill.number-sense'), 'Number sense, 3 rounds in Counting Garden');
    expect(await read('toybox.skill.working-memory'), 'Working memory, mastered in Memory Match', reason: 'mastered before this week');

    final untried = [for (final g in h.container.read(kidGamesProvider('p-ava'))) if (!const {'bubbles', 'counting', 'paint', 'memory'}.contains(g.id)) g.title];
    expect(await read('toybox.untried'), '${untried.length} games Ava hasn’t played, ${untried.join(', ')}');
    expect(untried, contains('Animal Farm'), reason: 'a peek is not a try');
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });
}
