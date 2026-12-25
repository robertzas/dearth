import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/toybox/games/bubbles.dart';
import 'package:dearth_app/features/toybox/toybox_data.dart';
import 'package:dearth_app/features/toybox/toybox_screen.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// The games added in the last month, minus [except], in launcher order:
/// newest first, in age order within a date, as the launcher has them for a
/// kid of 2½.
List<String> _freshLead({String? except}) {
  final dates = {for (final g in kGames) g.added}.whereType<String>().toList()..sort((a, b) => b.compareTo(a));
  return [for (final d in dates) for (final g in gamesFor(30)) if (g.added == d && g.id != except) g.id];
}

/// The Toybox (SPEC §10.8): the launcher, the game host and its rules, on
/// the demo household (Ava is 2½).
void main() {
  Future<List<GameEvent>> rounds(AppHarness h) async => (await h.tester.runAsync(() => h.db.select(h.db.gameEvents).get()))!;

  Future<void> toybox(AppHarness h) async {
    h.container.read(routerProvider).go('/toybox');
    await h.settle();
  }

  /// Scrolls the launcher's lazy grid to [game]'s tile: newer games lead, so
  /// an older one can be so far down that it isn't built yet.
  Future<Finder> showTile(AppHarness h, String game) async {
    final tester = h.tester;
    final tile = byId('toybox.game.$game');
    await tester.dragUntilVisible(tile, find.descendant(of: find.byType(GridView), matching: find.byType(Scrollable)).first, const Offset(0, -180), maxIteration: 60);
    await tester.ensureVisible(tile);
    await h.settle();
    return tile;
  }

  Future<void> openTile(AppHarness h, String game) async {
    await h.tester.tap(await showTile(h, game));
    await h.settle();
  }

  testWidgets('FR-TOY-01: Ava’s Toybox has every game, the new ones first, then hers, “new!” until she opens one', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await toybox(h);
    final shown = [for (final g in h.container.read(kidGamesProvider('p-ava'))) g.id];
    // Who's That? waits for face photos, which the demo family hasn't got.
    expect(shown, unorderedEquals([for (final g in kGames) if (g.id != 'whosthat') g.id]), reason: 'every game is on by default');
    // Games added this month that she hasn't played yet lead, newest first
    // (ties in age order).
    final lead = _freshLead();
    final added = [for (final g in kGames) if (g.added != null) g.id];
    expect(shown.take(lead.length), lead, reason: 'games added this month that she hasn\'t played yet lead, the newest first');
    final hers = [for (final g in kGames) if (g.minMonths <= 30 && g.id != 'whosthat' && !added.contains(g.id)) g.id];
    expect(shown.skip(lead.length).take(hers.length), hers, reason: 'then the games for 2½, in catalog order (no favorites yet)');
    expect(shown.indexOf('counting'), greaterThan(shown.indexOf('memory')), reason: 'counting is for 3+, so it comes after hers');
    expect(byId('toybox.game.${lead.first}'), findsOneWidget, reason: 'first on the screen');

    await showTile(h, 'bubbles');
    expect(byId('toybox.new.bubbles'), findsOneWidget);
    await tester.tap(byId('toybox.game.bubbles'));
    await h.settle();
    expect(byId('game.bubbles'), findsOneWidget);
    expectNoFallbackText(byId('screen.game'));
    await tester.tap(byId('game.home'));
    await h.settle();
    expect(byId('screen.toybox'), findsOneWidget);
    expect(byId('toybox.new.bubbles'), findsNothing, reason: 'opened now');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §12.2: each launcher tile is one image, drawn pixel for pixel, its painted icon too', (tester) async {
    final h = await AppHarness.demo(tester);
    await toybox(h);
    // In launcher order: showTile only scrolls down.
    const checked = {'bubbles', 'farm', 'compare', 'lettermonster', 'wordpop'};
    for (final id in [for (final g in h.container.read(kidGamesProvider('p-ava'))) if (checked.contains(g.id)) g.id]) {
      final tile = await showTile(h, id);
      final images = tester.widgetList<RawImage>(find.descendant(of: tile, matching: find.byType(RawImage))).toList();
      expect(images, hasLength(1), reason: '$id: hue, icon, title, level dots and "New!" in one image');
      expect(images.single.filterQuality, FilterQuality.none, reason: 'unfiltered, so the title stays sharp between device pixels');
      expect(find.descendant(of: tile, matching: find.byType(Text)), findsNothing, reason: 'no live text to draw on every frame of a scroll');
      expect(find.descendant(of: tile, matching: find.byType(GameIcon)), findsNothing, reason: 'nor a live icon');
    }
    await h.shutdown();
  });

  testWidgets('FR-TOY-01: her favorites of the last two weeks come next, most played first; a new game she has played drops into place', (tester) async {
    final h = await AppHarness.demo(tester);
    final games = h.container.listen(kidGamesProvider('p-ava'), (_, _) {});
    final now = h.container.read(householdTimeProvider).nowMs();
    const day = 86400000;
    await h.write((w) => [
          for (final (game, n, ago) in const [('numbers', 6, 1), ('compare', 4, 2), ('monster', 3, 3), ('farm', 2, 1), ('sight', 9, 20), ('cookies', 1, 0)])
            for (var i = 0; i < n; i++) w.op('game_events', 'ge-$game-$i', {'profile_id': 'p-ava', 'game': game, 'level': 1, 'result': 'win', 'duration_ms': 30000, 'at_ms': now - ago * day - i * 60000}, kind: OpKind.insertOnly),
          // Visits she left without finishing (the host writes their time as "played"): neither tried nor a favorite.
          for (var i = 0; i < 5; i++) w.op('game_events', 'ge-peek-$i', {'profile_id': 'p-ava', 'game': i.isEven ? 'rocket' : 'jigsaw', 'level': 1, 'result': 'played', 'duration_ms': 8000, 'at_ms': now - i * 60000}, kind: OpKind.insertOnly),
          // A free-play game's sessions do count.
          for (var i = 0; i < 4; i++) w.op('game_events', 'ge-paint-$i', {'profile_id': 'p-ava', 'game': 'paint', 'level': 1, 'result': 'played', 'duration_ms': 90000, 'at_ms': now - day - i * 60000}, kind: OpKind.insertOnly),
        ]);
    final shown = [for (final g in games.read()) g.id];
    final lead = _freshLead(except: 'cookies');
    expect(shown.take(lead.length), lead, reason: 'Cookie Count has been played, so it\'s no longer new');
    expect(shown.skip(lead.length).take(4), ['numbers', 'paint', 'compare', 'monster'], reason: 'three rounds or sessions or more in two weeks, most first (a tie keeps the age order)');
    expect(shown.indexOf('rocket'), lessThan(lead.length), reason: 'peeked into, not played: still new');
    expect(shown.indexOf('jigsaw'), greaterThan(shown.indexOf('bubbles')), reason: 'visits are not rounds: not a favorite');
    expect(shown.indexOf('farm'), greaterThan(shown.indexOf('bubbles')), reason: 'two rounds is not a favorite');
    expect(shown.indexOf('sight'), greaterThan(shown.indexOf('memory')), reason: 'played three weeks ago: back in its age place');
    games.close();
    await h.shutdown();
  });

  testWidgets('FR-TOY-04: a game left alone for weeks keeps its level while others fill the history', (tester) async {
    final h = await AppHarness.demo(tester);
    final level = h.container.listen(gameLevelProvider(('p-ava', 'compare')), (_, _) {});
    final paint = h.container.listen(gameLevelProvider(('p-ava', 'paint')), (_, _) {});
    final now = h.container.read(householdTimeProvider).nowMs();
    const day = 86400000;
    await h.write((w) => [
          for (var i = 0; i < 3; i++) w.op('game_events', 'ge-old-$i', {'profile_id': 'p-ava', 'game': 'compare', 'level': 2, 'result': 'win', 'duration_ms': 30000, 'at_ms': now - 40 * day - i * 60000}, kind: OpKind.insertOnly),
          for (var i = 0; i < 6; i++) w.op('game_events', 'ge-paint-$i', {'profile_id': 'p-ava', 'game': 'paint', 'level': 1, 'result': 'played', 'duration_ms': 30000, 'at_ms': now - 35 * day - i * 60000}, kind: OpKind.insertOnly),
          for (var i = 0; i < 600; i++) w.op('game_events', 'ge-busy-$i', {'profile_id': 'p-ava', 'game': 'bubbles', 'level': 1, 'result': i.isEven ? 'win' : 'miss', 'duration_ms': 1000, 'at_ms': now - i * 60000}, kind: OpKind.insertOnly),
        ]);
    await h.settle();
    expect(level.read(), 3, reason: 'three wins at level 2, six weeks and 600 rounds ago, still move her up');
    expect(paint.read(), 3, reason: 'six free-play sessions unlock level 3');
    level.close();
    paint.close();
    await h.shutdown();
  });

  testWidgets('FR-TOY-02/04: twelve pops finish a Bubble Pop round: recorded as a win and celebrated', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await AppHarness.demo(tester, sound: sound);
    await toybox(h);
    await openTile(h, 'bubbles');
    final game = tester.state<BubbleGameState>(find.byType(BubbleGame));
    var popped = 0;
    for (var guard = 0; popped < 12 && guard < 200; guard++) {
      await tester.pump(const Duration(milliseconds: 200));
      final bubbles = game.debugBubbles.where((b) => b.$1.dy > 60 && b.$1.dy < 1000).toList();
      if (bubbles.isEmpty) continue;
      await tester.tapAt(bubbles.first.$1 + const Offset(0, -2));
      popped++;
    }
    await h.settle();
    final events = await rounds(h);
    expect(events.map((e) => (e.game, e.level, e.result)), [('bubbles', 1, 'win')]);
    expect(sound.played.where((p) => p.$1 == Sfx.pop).length, greaterThanOrEqualTo(12));
    expect(sound.played.map((p) => p.$1), contains(Sfx.cheer));
    await tester.tap(byId('game.home'));
    await h.settle();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-TOY-05: when the day’s Toybox time is used up, a game says goodnight and the Toybox sleeps', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await AppHarness.demo(tester, sound: sound);
    await h.write((w) => [settingOp(w, SettingKeys.toybox, const ToyboxSettings(budgetMinutes: 15).toJson())]);
    await toybox(h);
    expect(byId('toybox.timeleft'), findsOneWidget);
    await openTile(h, 'farm');
    Future<void> played(String id, int minutes) async {
      final now = h.container.read(householdTimeProvider).nowMs();
      await h.write((w) => [w.op('game_events', id, {'profile_id': 'p-ava', 'game': 'memory', 'duration_ms': minutes * 60000, 'at_ms': now, 'result': 'win'}, kind: OpKind.insertOnly)]);
      await tester.pump(const Duration(seconds: 6));
      await h.settle();
    }

    await played('a', 13);
    expect(byId('game.timeleft'), findsOneWidget, reason: 'two minutes left: a warning');
    expect(sound.said, [VoiceLine.twoMinutes], reason: 'she can\'t read it');
    expect(byId('game.sleeping'), findsNothing);
    await played('b', 2);
    expect(byId('game.sleeping'), findsOneWidget);
    expect(sound.said, [VoiceLine.twoMinutes, VoiceLine.sleeping]);
    await tester.pump(const Duration(seconds: 9));
    await h.settle();
    expect(byId('screen.toybox'), findsOneWidget);
    expect(byId('toybox.sleeping'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  test('FR-TOY-01: every game has its own tile hue — kids find games by color', () {
    for (final g in kGames) {
      expect(kGameHues[g.id], isNotNull, reason: '${g.id} has no tile hue and would fall back to the accent');
    }
    expect(
      {for (final g in kGames) kGameHues[g.id]!.toARGB32()}.length,
      kGames.length,
      reason: 'two games share a tile color; the launcher is read by picture and color',
    );
  });
}
