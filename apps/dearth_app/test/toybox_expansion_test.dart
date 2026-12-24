import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/toybox/games/differences.dart';
import 'package:dearth_app/features/toybox/games/game_widgets.dart';
import 'package:dearth_app/features/toybox/games/mazes.dart';
import 'package:dearth_app/features/toybox/games/oddone.dart';
import 'package:dearth_app/features/toybox/games/patterns.dart';
import 'package:dearth_app/features/toybox/games/shadows.dart';
import 'package:dearth_app/features/toybox/games/shapes.dart';
import 'package:dearth_app/features/toybox/games/sizes.dart';
import 'package:dearth_app/features/toybox/games/stories.dart';
import 'package:dearth_app/features/toybox/games/sudoku.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// The Toybox's expansion set (SPEC FR-TOY-03), played through the Toybox
/// on the demo household (games for older kids are opened early for Ava).
void main() {
  for (final size in const [Size(390, 844), Size(844, 390), Size(1080, 1920), Size(1920, 1080)]) {
    testWidgets('every first-batch puzzle lays out on a ${size.width.toInt()}×${size.height.toInt()} screen at its busiest level', (tester) async {
      await expectGamesLayOut(tester, const [('patterns', 1), ('patterns', 3), ('patterns', 5), ('oddone', 1), ('oddone', 4), ('shadows', 1), ('shadows', 4), ('shadows', 5), ('sizes', 1), ('sizes', 4), ('sudoku', 1), ('sudoku', 6), ('stories', 1), ('stories', 3), ('differences', 1), ('differences', 5), ('mazes', 1), ('mazes', 4)], size: size);
    });
  }
  group('Patterns', () {
    testWidgets('what comes next: a wrong pick wiggles away; the right one finishes the row', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'patterns', sound: sound);
      final r = tester.state<PatternsGameState>(find.byType(PatternsGame)).debugRound;
      expect(labelOf(tester, 'patterns.slot'), 'What comes next?');
      expectNoFallbackText(byId('screen.game'));
      final wrong = r.choices.indexWhere((c) => c != r.answer);
      await tester.tap(byId('patterns.choice.$wrong'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.played.last.$1, Sfx.nope);
      await tester.tap(byId('patterns.choice.${r.choices.indexOf(r.answer)}'));
      await h.settle();
      expect(labelOf(tester, 'patterns.slot'), r.answer);
      expect(await toyboxRounds(h), [('patterns', 1, 'miss')]);
      await tester.pump(const Duration(seconds: 3));
      final next = tester.state<PatternsGameState>(find.byType(PatternsGame)).debugRound;
      expect(next.set, isNot(r.set), reason: 'other pictures');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('the row is read aloud, then the question; and again after a slip', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'patterns', sound: sound);
      final r = tester.state<PatternsGameState>(find.byType(PatternsGame)).debugRound;
      final row = [for (final p in r.shown) emojiWordClip(p)!, VoiceLine.trainNext];
      Future<void> listen() async {
        for (var i = 0; i < 80; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await listen();
      expect(sound.said, row);
      sound.said.clear();
      await tester.tap(byId('patterns.choice.${r.choices.indexWhere((c) => c != r.answer)}'));
      await listen();
      expect(sound.said, row);
      await h.shutdown();
    });

    testWidgets('level 4 leaves out one from the middle, and its place fills', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'patterns', sound: sound, level: 4);
      final r = tester.state<PatternsGameState>(find.byType(PatternsGame)).debugRound;
      expect(r.gap, isTrue);
      expect(labelOf(tester, 'patterns.slot'), 'Which one is missing?');
      final slot = tester.getCenter(byId('patterns.slot'));
      expect(tester.getCenter(byId('patterns.item.${r.hole - 1}')).dx, lessThan(slot.dx));
      expect(tester.getCenter(byId('patterns.item.${r.hole}')).dx, greaterThan(slot.dx));
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(sound.said, [for (final p in r.shown) emojiWordClip(p)!, VoiceLine.patternsGap]);
      await tester.tap(byId('patterns.choice.${r.choices.indexOf(r.answer)}'));
      await h.settle();
      expect(labelOf(tester, 'patterns.slot'), r.answer);
      expect(await toyboxRounds(h), [('patterns', 4, 'win')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('the top level grows towers, and the next one up is a win', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await openToyboxGame(tester, 'patterns', level: 5);
      final r = tester.state<PatternsGameState>(find.byType(PatternsGame)).debugRound;
      expect(r.towers, isTrue);
      await tester.tap(byId('patterns.choice.${r.choices.indexOf(r.answer)}'));
      await h.settle();
      expect(await toyboxRounds(h), [('patterns', 5, 'win')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });
  });

  group('Odd One Out', () {
    testWidgets('four pictures, one different: the voice asks; found after a slip is “helped” and the voice says why', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'oddone', sound: sound);
      final r = tester.state<OddOneGameState>(find.byType(OddOneGame)).debugRound;
      expect(r.rule, 'color');
      expect(sound.said, [VoiceLine.oddAsk]);
      expectNoFallbackText(byId('screen.game'));
      await tester.tap(byId('oddone.item.${(r.odd + 1) % 4}'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(byId('oddone.ask.again'));
      expect(sound.said.last, VoiceLine.oddAsk, reason: 'the 🔊 asks again');
      await tester.tap(byId('oddone.item.${r.odd}'));
      await h.settle();
      expect(sound.said.last, oddYesClip('color'));
      expect(await toyboxRounds(h), [('oddone', 1, 'helped')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a long pause asks again and lights the odd one; found then is still a win', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'oddone', sound: sound);
      final r = tester.state<OddOneGameState>(find.byType(OddOneGame)).debugRound;
      for (var i = 0; i < 11; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(sound.said, [VoiceLine.oddAsk, VoiceLine.oddAsk]);
      await tester.tap(byId('oddone.item.${r.odd}'));
      await h.settle();
      expect(await toyboxRounds(h), [('oddone', 1, 'win')], reason: 'a pause is not a slip');
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('after a slip the three that go together hop, and the odd one stays put', (tester) async {
      final h = await openToyboxGame(tester, 'oddone');
      final r = tester.state<OddOneGameState>(find.byType(OddOneGame)).debugRound;
      List<int> hops() => [for (var i = 0; i < 4; i++) tester.widget<Hop>(find.descendant(of: byId('oddone.item.$i'), matching: find.byType(Hop))).count];
      await tester.tap(byId('oddone.item.${(r.odd + 1) % 4}'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(hops(), [0, 0, 0, 0], reason: 'the wiggle first');
      await tester.pump(const Duration(milliseconds: 700));
      expect(hops(), [for (var i = 0; i < 4; i++) i == r.odd ? 0 : 1]);
      await h.shutdown();
    });

    testWidgets('level 2 compares painted shapes', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await openToyboxGame(tester, 'oddone', level: 2);
      final r = tester.state<OddOneGameState>(find.byType(OddOneGame)).debugRound;
      expect(r.rule, 'shape');
      expect(find.byType(ToyShapeView), findsNWidgets(4));
      await tester.tap(byId('oddone.item.${r.odd}'));
      await h.settle();
      expect(await toyboxRounds(h), [('oddone', 2, 'win')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });
  });

  group('Shadow Match', () {
    testWidgets('a picture dragged onto its own shadow fills it; onto another, it hops back', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'shadows', sound: sound);
      final r = tester.state<ShadowsGameState>(find.byType(ShadowsGame)).debugRound;
      expect(r.pictures.length, 2);
      expectNoFallbackText(byId('screen.game'));
      Future<void> drag(int picture, int shadow) async {
        final a = tester.getCenter(byId('shadows.picture.$picture')), b = tester.getCenter(byId('shadows.shadow.$shadow'));
        await tester.dragFrom(a, b - a);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      final first = r.pictures[0];
      await drag(0, r.shadows.indexWhere((s) => s != first));
      expect(sound.played.last.$1, Sfx.boing);
      for (var i = 0; i < r.pictures.length; i++) {
        await drag(i, r.shadows.indexOf(r.pictures[i]));
      }
      await h.settle();
      expect(labelOf(tester, 'shadows.shadow.${r.shadows.indexOf(first)}'), first);
      expect(await toyboxRounds(h), [('shadows', 1, 'helped')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('at the top level the shadows are turned, and a picture turns to fit', (tester) async {
      final h = await openToyboxGame(tester, 'shadows', level: 5);
      final r = tester.state<ShadowsGameState>(find.byType(ShadowsGame)).debugRound;
      expect(r.turns.every((t) => t != 0), isTrue);
      final p = r.pictures.first, s = r.shadows.indexOf(p);
      AnimatedRotation turned() => tester.widget<AnimatedRotation>(find.descendant(of: byId('shadows.picture.0'), matching: find.byType(AnimatedRotation)));
      expect(turned().turns, 0, reason: 'upright in the tray');
      await tester.tap(byId('shadows.picture.0'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(byId('shadows.shadow.$s'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(turned().turns, closeTo(r.turns[s] / 6.28319, 1e-4));
      await h.shutdown();
    });
  });

  group('Small to Big', () {
    testWidgets('from level 3 the biggest comes first, down the scale; a wrong one wiggles; the next line starts small', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'sizes', sound: sound, level: 3);
      final r = tester.state<SizesGameState>(find.byType(SizesGame)).debugRound;
      expect(r.scales.length, 5);
      expectNoFallbackText(byId('screen.game'));
      await tester.tap(byId('sizes.item.${r.order.last}'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.played.last.$1, Sfx.nope, reason: 'the smallest isn’t first');
      expect(sound.said, [VoiceLine.sizesBiggest]);
      for (final i in r.order) {
        await tester.tap(byId('sizes.item.$i'));
        await tester.pump(const Duration(milliseconds: 500));
        expect(labelOf(tester, 'sizes.item.$i'), 'In the line');
      }
      final rates = [for (var i = 0; i < sound.played.length; i++) if (sound.played[i].$1 == Sfx.blip) sound.rates[i]];
      expect(rates, orderedEquals(([...rates]..sort()).reversed), reason: 'a falling scale');
      expect(sound.said.last, VoiceLine.sizesBiggestDone);
      await h.settle();
      expect(await toyboxRounds(h), [('sizes', 3, 'win')], reason: 'one slip on five is still a win');
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 1));
      expect(sound.said.last, VoiceLine.sizesAsk);
      expect(tester.state<SizesGameState>(find.byType(SizesGame)).debugRound.biggestFirst, isFalse);
      await h.shutdown();
      handle.dispose();
    });
  });

  group('Picture Sudoku', () {
    testWidgets('a wrong picture lights the square that already has it, until the next touch', (tester) async {
      final h = await openToyboxGame(tester, 'sudoku', level: 1);
      final game = tester.state<SudokuGameState>(find.byType(SudokuGame));
      final r = game.debugRound;
      final cell = r.blanks.single, wrong = (r.solution[cell] + 1) % 4;
      await tester.tap(byId('sudoku.fruit.$wrong'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(r.solution[game.debugClash!], wrong);
      expect(game.debugClash! ~/ 4, cell ~/ 4, reason: 'in the same row');
      await tester.tap(byId('sudoku.fruit.${r.solution[cell]}'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(game.debugClash, isNull);
      await h.settle();
      await tester.pump(const Duration(seconds: 4));
      expect(game.debugRound.set, isNot(r.set), reason: 'other pictures');
      await h.shutdown();
    });

    testWidgets('the first empty place is chosen; the right fruit fills it and the next is chosen', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'sudoku', sound: sound, level: 2);
      final r = tester.state<SudokuGameState>(find.byType(SudokuGame)).debugRound;
      final blanks = r.blanks.toList()..sort();
      expect(blanks.length, 2);
      expect(labelOf(tester, 'sudoku.cell.${blanks.first}'), 'Empty, chosen');
      expectNoFallbackText(byId('screen.game'));
      final right = r.solution[blanks.first];
      await tester.tap(byId('sudoku.fruit.${(right + 1) % 4}'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.played.last.$1, Sfx.nope);
      await tester.tap(byId('sudoku.fruit.$right'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(labelOf(tester, 'sudoku.cell.${blanks.first}'), r.pictures[right]);
      expect(labelOf(tester, 'sudoku.cell.${blanks.last}'), 'Empty, chosen');
      await tester.tap(byId('sudoku.fruit.${r.solution[blanks.last]}'));
      await h.settle();
      expect(await toyboxRounds(h), [('sudoku', 2, 'win')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });
  });

  group('What Happens Next', () {
    testWidgets('the cards go into the line in story order, then the story plays back', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'stories', sound: sound);
      final r = tester.state<StoriesGameState>(find.byType(StoriesGame)).debugRound;
      expect(r.story.length, 3);
      expectNoFallbackText(byId('screen.game'));
      final last = r.cards.indexOf(r.story.last);
      await tester.tap(byId('stories.card.$last'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.played.last.$1, Sfx.nope, reason: 'not first');
      for (final (k, picture) in r.story.indexed) {
        final i = r.cards.indexOf(picture);
        await tester.tap(byId('stories.card.$i'));
        await tester.pump(const Duration(milliseconds: 450));
        expect(labelOf(tester, 'stories.card.$i'), 'Place ${k + 1}: $picture');
      }
      // Each card says what it is as it goes in; the story is told as it plays back.
      final story = kStories.indexWhere((s) => s.join() == r.story.join());
      expect(sound.said, [VoiceLine.storiesFirst, storyCardClip(r.story[0]), storyCardClip(r.story[1]), storyTellingClip(story)]);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      await h.settle();
      expect(sound.played.where((p) => p.$1 == Sfx.blip).length, 3, reason: 'the story plays back');
      expect(await toyboxRounds(h), [('stories', 1, 'helped')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });
  });

  group('Spot the Difference', () {
    testWidgets('a tap on a difference rings it; a tap on nothing just puffs; all found is a win', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'differences', sound: sound);
      final r = tester.state<DifferencesGameState>(find.byType(DifferencesGame)).debugRound;
      expect(r.spots.length, 3);
      expectNoFallbackText(byId('screen.game'));
      // A corner where nothing changed: the round is random, so one clear of
      // every spot's reach (the game counts a tap within 1.2 radii).
      final left = tester.getRect(byId('differences.left'));
      final clear = [const Offset(0.02, 0.02), const Offset(0.98, 0.02), const Offset(0.02, 0.98), const Offset(0.98, 0.98)].firstWhere(
          (c) => r.spots.every((s) => Offset((c.dx - s.$1) * left.width / left.height, c.dy - s.$2).distance > s.$3 * 1.3));
      await tester.tapAt(left.topLeft + Offset(clear.dx * left.width, clear.dy * left.height));
      await tester.pump(const Duration(milliseconds: 100));
      expect(labelOf(tester, 'differences.count'), 'Found 0 of 3');
      expect(sound.played.last.$1, Sfx.tap, reason: 'every touch answers');
      for (var i = 0; i < 3; i++) {
        await tester.tap(byId('differences.spot.$i'));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(labelOf(tester, 'differences.count'), 'Found 3 of 3');
      expect(sound.played.where((p) => p.$1 == Sfx.sparkle).length, 3);
      await h.settle();
      expect(await toyboxRounds(h), [('differences', 1, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });
  });

  group('Finger Mazes', () {
    testWidgets('an upright screen stands the maze up, and fills it', (tester) async {
      for (final (size, shape) in const [(Size(390, 844), (5, 7)), (Size(1080, 1920), (5, 7)), (Size(844, 390), (7, 5))]) {
        final h = await openToyboxGame(tester, 'mazes', level: 4, size: size);
        final m = tester.state<MazesGameState>(find.byType(MazesGame)).debugMaze;
        expect((m.cols, m.rows), shape, reason: '$size');
        final first = tester.getRect(byId('mazes.cell.0')), last = tester.getRect(byId('mazes.cell.34'));
        if (size.height > size.width) expect(last.right - first.left, greaterThan(size.width * 0.85), reason: '$size');
        await h.shutdown();
      }
    });

    testWidgets('the buddy steps home through open squares, counting the treats on the way; a wall says boing', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'mazes', sound: sound);
      final game = tester.state<MazesGameState>(find.byType(MazesGame));
      final m = game.debugMaze;
      expect((m.cols, m.rows), (4, 3));
      expect(labelOf(tester, 'mazes.cell.${m.start}'), contains('buddy here'));
      expectNoFallbackText(byId('screen.game'));
      final blocked = m.neighbours(m.start).where((n) => !m.connected(m.start, n)).firstOrNull;
      if (blocked != null) {
        await tester.tap(byId('mazes.cell.$blocked'));
        await tester.pump(const Duration(milliseconds: 50));
        expect(sound.played.last.$1, Sfx.boing);
        expect(game.debugAt, m.start, reason: 'walls hold');
      }
      for (final cell in m.path(m.start).skip(1)) {
        await tester.tap(byId('mazes.cell.$cell'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(game.debugAt, cell);
      }
      expect(sound.said, [VoiceLine.mazeAsk, numberClip(1), numberClip(2), VoiceLine.mazeDone]);
      await h.settle();
      expect(await toyboxRounds(h), [('mazes', 1, 'win')]);
      await tester.pump(const Duration(seconds: 3));
      expect(game.debugMaze.start, isNot(m.start), reason: 'another corner');
      await h.shutdown();
      handle.dispose();
    });
  });
}
