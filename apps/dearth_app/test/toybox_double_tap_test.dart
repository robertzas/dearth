import 'dart:math' as math;

import 'package:dearth_app/features/toybox/game_host.dart';
import 'package:dearth_app/features/toybox/games/bubbles.dart';
import 'package:dearth_app/features/toybox/games/dressup.dart';
import 'package:dearth_app/features/toybox/games/farm.dart';
import 'package:dearth_app/features/toybox/games/game_widgets.dart';
import 'package:dearth_app/features/toybox/games/lettercreature.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// Little hands tap twice, and with several fingers: nothing may count
/// between an answer and the next question.
void main() {
  const parts = 8;
  for (var k = 0; k < parts; k++) {
    testWidgets('FR-TOY-04: tapping two or three times never ends two rounds at once, in any game (${k + 1} of $parts)', (tester) async {
      final (h, kid) = await openToybox(tester);
      for (final game in toyboxPart(k, parts)) {
        for (var level = 1; level <= game.levels; level++) {
          final why = '${game.id}, level $level';
          final navigator = await pushToyboxGame(h, kid, game, level);
          final host = tester.state<GameScreenState>(find.byType(GameScreen));
          final rng = math.Random(level);
          var now = 0, rounds = 0, lastRound = -10000;
          Future<void> pass(int ms) async {
            await tester.pump(Duration(milliseconds: ms));
            now += ms;
            expect(tester.takeException(), isNull, reason: why);
            if (host.debugRounds == rounds) return;
            expect(host.debugRounds, rounds + 1, reason: '$why: two rounds in one tap');
            expect(now - lastRound, greaterThan(1500), reason: '$why: a second tap ended another round');
            (rounds, lastRound) = (host.debugRounds, now);
          }

          await pass(1000);
          for (var burst = 0; burst < 25; burst++) {
            final spots = [
              for (final e in find.descendant(of: byId('game.${game.id}'), matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.identifier != null)).evaluate())
                if (e.renderObject case final RenderBox box when box.hasSize && box.size.shortestSide > 8) box.localToGlobal(box.size.center(Offset.zero)),
            ];
            if (spots.isEmpty) break;
            final spot = spots[rng.nextInt(spots.length)];
            for (var tap = 2 + rng.nextInt(2); tap > 0; tap--) {
              await tester.tapAt(spot);
              await pass(130);
            }
            await pass(400);
            // Rounds are written to the real database.
            if (burst % 5 == 0) await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
          }
          navigator.pop();
          await h.settle(3);
        }
      }
      await h.shutdown();
    });
  }

  testWidgets('Weather Dress-Up: the right thing tapped three times dresses one part, and the round still ends', (tester) async {
    final h = await openToyboxGame(tester, 'dressup', level: 3);
    await tester.pump(const Duration(milliseconds: 1200));
    final game = tester.state<DressGameState>(find.byType(DressGame));
    final r = game.debugRound;
    for (final (k, p) in r.picks.indexed) {
      final right = byId('dress.item.${p.choices.firstWhere(p.suits.contains).name}');
      final spot = tester.getCenter(right);
      for (var tap = 0; tap < 3; tap++) {
        await tester.tapAt(spot);
        await tester.pump(const Duration(milliseconds: 130));
      }
      expect(game.debugWorn, hasLength(k + 1));
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
    }
    await h.settle();
    expect(await toyboxRounds(h), [('dressup', 3, 'win')]);
    await tester.pump(const Duration(seconds: 5));
    await h.shutdown();
  });

  testWidgets('Animal Farm: the right animal tapped again calls again, but is one win', (tester) async {
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'farm', sound: sound, level: 2);
    await h.settle(80);
    final target = tester.state<FarmGameState>(find.byType(FarmGame)).debugFind!;
    final spot = tester.getCenter(byId('farm.animal.$target'));
    for (var tap = 0; tap < 5; tap++) {
      final before = sound.played.length;
      await tester.tapAt(spot);
      await tester.pump(const Duration(milliseconds: 130));
      expect(sound.played.length, greaterThan(before), reason: 'every tap answers');
    }
    await tester.pump(const Duration(milliseconds: 1400));
    expect(sound.said.last, farmYesClip(kFarmAnimals.firstWhere((a) => a.id == target)), reason: 'the taps don\'t cut off "Yes!"');
    await h.settle();
    expect(await toyboxRounds(h), [('farm', 2, 'win')]);
    await tester.pump(const Duration(seconds: 6));
    await h.shutdown();
  });

  testWidgets('Bubble Pop: three fingers on the last bubbles are one win, and nothing counts until the next round is called', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'bubbles', sound: sound, level: 1);
    final game = tester.state<BubbleGameState>(find.byType(BubbleGame));
    final targets = bubbleRound(1).targets;
    final sky = tester.getRect(byId('game.bubbles'));
    final fingers = <TestGesture>[];
    // Pops up to [most] bubbles in view, a finger each, all at once.
    Future<void> popAll(int most) async {
      for (final (spot, _) in game.debugBubbles.where((b) => sky.contains(b.$1)).take(most).toList()) {
        fingers.add(await tester.startGesture(spot));
      }
    }

    int popped() => int.parse(labelOf(tester, 'bubbles.popped').split(' ').last);
    for (var i = 0; i < 200 && popped() < targets - 1; i++) {
      await popAll(1);
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(popped(), targets - 1);
    for (var i = 0; i < 100 && game.debugBubbles.where((b) => sky.contains(b.$1)).length < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await popAll(3);
    expect(sound.said.last, numberClip(targets), reason: 'not one more');
    await h.settle(4);
    // The next round is up but not called yet.
    await popAll(2);
    await tester.pump(const Duration(milliseconds: 50));
    expect(popped(), 0);
    await h.settle();
    expect(await toyboxRounds(h), [('bubbles', 1, 'win')]);
    await tester.pump(const Duration(seconds: 1));
    await popAll(1);
    await tester.pump(const Duration(milliseconds: 50));
    expect(popped(), 1, reason: 'called: now they count');
    for (final f in fingers) {
      await f.up();
    }
    await tester.pump(const Duration(seconds: 3));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('Letter Creatures: a double tap answers one question; the next choices come with theirs', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'lettercreature', sound: sound, level: 3);
    await tester.pump(const Duration(seconds: 4));
    final game = tester.state<LetterCreatureGameState>(find.byType(LetterCreatureGame));
    final r = game.debugRound;
    for (final (k, s) in r.steps.indexed) {
      for (var tap = 0; tap < 3; tap++) {
        await tester.tap(byId('lettercreature.option.${s.choices.indexOf(s.answer)}'));
        await tester.pump(const Duration(milliseconds: 130));
      }
      expect(game.debugStep, k, reason: 'still on this part');
      expect(sound.said.last, letterCreatureYesClip(s.part, s.answer));
      if (k == r.steps.length - 1) break;
      expect(labelOf(tester, 'lettercreature.creature'), 'Parts: ${k + 1} of ${r.steps.length}');
      await tester.pump(afterVoice(letterCreatureYesClip(s.part, s.answer), atLeast: const Duration(milliseconds: 1200)));
      expect(game.debugStep, k + 1);
      expect(sound.said.last, letterCreatureAskClip(r.steps[k + 1]));
    }
    expect(game.debugDone, isTrue);
    expect(sound.played.where((p) => p.$1.name == 'nope'), isEmpty, reason: 'no slips');
    await h.settle();
    expect(await toyboxRounds(h), [('lettercreature', 3, 'win')]);
    // The next creature's choices are bright again once it's asked for.
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 5));
    expect(game.debugDone, isFalse);
    expect(tester.widget<PictureTile>(find.byType(PictureTile).first).tried, isFalse);
    await h.shutdown();
    handle.dispose();
  });
}
