import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/toybox/games/caterpillar.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// Caterpillar Count (SPEC FR-TOY-03, 2026-12-22), played through the Toybox.
void main() {
  for (final size in const [Size(390, 844), Size(844, 390), Size(1080, 1920), Size(1920, 1080)]) {
    final name = '${size.width.toInt()}×${size.height.toInt()}';
    testWidgets('Caterpillar Count lays out on a $name screen', (tester) async {
      await expectGamesLayOut(tester, const [('caterpillar', 1), ('caterpillar', 3), ('caterpillar', 4)], size: size);
    });

    test('on a $name screen one to fifty are there, big enough to hit, in counting order and clear of the basket', () {
      for (final basket in const [false, true]) {
        final plan = CaterpillarLayout(size, EdgeInsets.zero, top: 100, basket: basket);
        final screen = Offset.zero & size;
        expect(plan.face.left, greaterThanOrEqualTo(0), reason: 'the whole face looks in before the first apple');
        expect(plan.cols, size.width > size.height ? 10 : 5, reason: 'tens on a wide screen, two fives a ten on a tall one');
        for (var n = 1; n <= kCaterpillarEnd; n++) {
          final c = plan.cell(n);
          expect(c.shortestSide, greaterThan(48), reason: '$n');
          expect(screen.contains(c.topLeft) && screen.contains(c.bottomRight), isTrue, reason: '$n on the screen');
          expect(c.top, greaterThan(100), reason: '$n under the prompt');
          if (n == 1) continue;
          final before = plan.cell(n - 1);
          final sameRow = (n - 1) % plan.cols != 0;
          expect(sameRow ? (c.top == before.top && c.left > before.left) : c.top >= before.bottom - 0.01, isTrue, reason: '$n after ${n - 1}');
        }
        expect(plan.apples, hasLength(basket ? 3 : 0));
        for (final (i, a) in plan.apples.indexed) {
          expect(a.shortestSide, greaterThan(64), reason: 'an apple to choose');
          expect(screen.contains(a.topLeft) && screen.contains(a.bottomRight), isTrue, reason: 'apple $i on the screen');
          for (var n = 1; n <= kCaterpillarEnd; n++) {
            expect(a.overlaps(plan.cell(n)), isFalse, reason: 'apple $i clear of $n');
          }
          if (i > 0) expect(a.overlaps(plan.apples[i - 1]), isFalse, reason: 'apple $i clear of the one before');
        }
      }
    });
  }

  CaterpillarGameState game(WidgetTester tester) => tester.state<CaterpillarGameState>(find.byType(CaterpillarGame));

  /// Pumps until [done], up to [seconds].
  Future<void> pumpUntil(WidgetTester tester, bool Function() done, {int seconds = 30}) async {
    for (var i = 0; i < seconds * 10 && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue, reason: 'within $seconds s');
  }

  Future<void> tapId(WidgetTester tester, String id) async {
    await tester.tap(byId(id));
    await tester.pump(const Duration(milliseconds: 60));
  }

  /// The basket's place of the apple with [number].
  String appleOf(WidgetTester tester, int number) => 'caterpillar.apple.${game(tester).debugPick!.apples.indexOf(number)}';

  testWidgets('FR-TOY-03 Caterpillar Count: she taps one to fifty as the voice counts, ten a round, and it turns into a butterfly', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'caterpillar', sound: sound, level: 1);
    await tester.pump(const Duration(milliseconds: 700));
    expect(sound.said, [VoiceLine.caterpillarStart]);
    expect(labelOf(tester, 'caterpillar.ask'), 'Feed the caterpillar 1');
    expect(labelOf(tester, 'caterpillar.cell.1'), '1, ripe');
    expectNoFallbackText(byId('screen.game'));

    // Another number says its name, and nothing else happens.
    await tapId(tester, 'caterpillar.cell.37');
    expect(sound.said.last, numberClip(37));
    expect(sound.played.where((p) => p.$1 == Sfx.nope), isEmpty);
    expect(game(tester).debugEaten, 0);

    sound.said.clear();
    for (var ten = 10; ten <= 50; ten += 10) {
      await pumpUntil(tester, () => game(tester).debugPick != null);
      for (var n = ten - 9; n <= ten; n++) {
        await tapId(tester, 'caterpillar.cell.$n');
        expect(sound.said.last, numberClip(n));
        expect(labelOf(tester, 'caterpillar.cell.$n'), '$n, eaten');
        if (n < ten) expect(labelOf(tester, 'caterpillar.ask'), 'Feed the caterpillar ${n + 1}', reason: 'the next is ripe at once');
      }
      await pumpUntil(tester, () => labelOf(tester, 'caterpillar.ask') == 'The caterpillar ate $ten', seconds: 3);
      await h.settle();
      expect(await toyboxRounds(h), List.filled(ten ~/ 10, ('caterpillar', 1, 'win')));
    }
    expect([for (final s in sound.said) if (s.startsWith('num_')) s], [for (var n = 1; n <= 50; n++) numberClip(n)], reason: 'one to fifty, each once');

    await pumpUntil(tester, () => game(tester).debugTurning, seconds: 5);
    expect(labelOf(tester, 'caterpillar.ask'), 'You made a butterfly!');
    await tester.pump(const Duration(milliseconds: 2500));
    expect(sound.said.last, VoiceLine.caterpillarDone);
    // A new caterpillar, from one.
    await pumpUntil(tester, () => !game(tester).debugTurning, seconds: 8);
    expect(game(tester).debugEaten, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(sound.said.last, VoiceLine.caterpillarStart);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('a long pause names the next number, and it glows', (tester) async {
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'caterpillar', sound: sound, level: 1);
    await tapId(tester, 'caterpillar.cell.1');
    await tapId(tester, 'caterpillar.cell.2');
    await tester.pump(const Duration(seconds: 11));
    expect(sound.said.last, findNumberClip(3));
    expect(game(tester).idleHint, isTrue);
    await tapId(tester, 'caterpillar.cell.3');
    expect(game(tester).idleHint, isFalse);
    await h.shutdown();
  });

  testWidgets('level 2: it eats one by itself, then the next number is one of three apples; two wrong ones light it', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'caterpillar', sound: sound, level: 2);
    await pumpUntil(tester, () => game(tester).debugPick != null);
    expect(sound.said, [numberClip(1)]);
    await tester.pump(const Duration(milliseconds: 700));
    expect(sound.said.last, VoiceLine.caterpillarNext);
    expect(labelOf(tester, 'caterpillar.ask'), 'What comes after 1?');
    expect(byId('caterpillar.cell.2'), findsNothing, reason: 'the board ahead is in blossom: it gives nothing away');

    final wrong = [for (final a in game(tester).debugPick!.apples) if (a != 2) a];
    for (final a in wrong) {
      await tapId(tester, appleOf(tester, a));
      expect(sound.said.last, numberClip(a), reason: 'it says who it is');
      expect(sound.played.last.$1, Sfx.nope);
      expect(labelOf(tester, appleOf(tester, a)), 'Apple $a, tried');
      // Again is the same slip.
      await tapId(tester, appleOf(tester, a));
    }
    expect(labelOf(tester, appleOf(tester, 2)), 'Apple 2, glowing');

    for (var n = 2; n <= 10; n++) {
      await pumpUntil(tester, () => game(tester).debugPick?.number == n);
      expect(labelOf(tester, 'caterpillar.ask'), 'What comes after ${n - 1}?');
      await tester.pump(const Duration(milliseconds: 400)); // the apples land in the basket
      await tapId(tester, appleOf(tester, n));
      await pumpUntil(tester, () => game(tester).debugEaten == n, seconds: 2);
      expect(sound.said.last, numberClip(n));
      expect(labelOf(tester, 'caterpillar.cell.$n'), '$n, eaten');
    }
    expect(sound.said.where((s) => s == VoiceLine.caterpillarNext), hasLength(1), reason: 'asked once a round, not before every number');
    await pumpUntil(tester, () => labelOf(tester, 'caterpillar.ask') == 'The caterpillar ate 10', seconds: 3);
    await h.settle();
    expect(await toyboxRounds(h), [('caterpillar', 2, 'win')], reason: 'two slips in nine picks');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('level 3: it counts along the row and stops where a number is missing', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'caterpillar', sound: sound, level: 3);
    final gaps = [for (final p in game(tester).debugRound.picks) p.number];
    for (var n = 1; n <= 10; n++) {
      expect(byId('caterpillar.cell.$n'), gaps.contains(n) ? findsNothing : findsOneWidget, reason: 'the row shows all but the missing');
    }
    for (final g in gaps) {
      await pumpUntil(tester, () => game(tester).debugPick?.number == g);
      expect(game(tester).debugEaten, g - 1);
      expect(labelOf(tester, 'caterpillar.ask'), 'Which number is missing after ${g - 1}?');
      await tester.pump(const Duration(milliseconds: 500));
      expect(sound.said.last, VoiceLine.caterpillarMissing, reason: 'asked at each gap');
      await tapId(tester, appleOf(tester, g));
    }
    await pumpUntil(tester, () => labelOf(tester, 'caterpillar.ask') == 'The caterpillar ate 10');
    expect([for (final s in sound.said) if (s.startsWith('num_')) s], [for (var n = 1; n <= 10; n++) numberClip(n)], reason: 'one to ten, hers and its own');
    await h.settle();
    expect(await toyboxRounds(h), [('caterpillar', 3, 'win')]);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('level 4: by tens, a whole row a bite, to fifty and the butterfly in one round', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'caterpillar', sound: sound, level: 4);
    await tester.pump(const Duration(milliseconds: 700));
    expect(sound.said, [VoiceLine.caterpillarTens]);
    for (var n = 10; n <= 50; n += 10) {
      await pumpUntil(tester, () => game(tester).debugPick?.number == n);
      expect(labelOf(tester, 'caterpillar.ask'), 'Count by tens: what comes after ${n - 10}?');
      await tester.pump(const Duration(milliseconds: 400));
      await tapId(tester, appleOf(tester, n));
      await pumpUntil(tester, () => game(tester).debugEaten == n, seconds: 3);
      expect(sound.said.last, numberClip(n));
    }
    await pumpUntil(tester, () => game(tester).debugTurning, seconds: 8);
    await h.settle();
    expect(await toyboxRounds(h), [('caterpillar', 4, 'win')]);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-TOY-04: a level up waits for the next caterpillar, so each level counts from one', (tester) async {
    final h = await openToyboxGame(tester, 'caterpillar');
    for (var n = 1; n <= 50; n++) {
      await pumpUntil(tester, () => game(tester).debugPick?.number == n);
      expect(game(tester).debugRound.ask, CaterpillarAsk.tap, reason: 'at $n');
      await tapId(tester, 'caterpillar.cell.$n');
      if (n % 10 == 0) {
        await pumpUntil(tester, () => game(tester).debugPick == null, seconds: 1);
        await tester.pump(const Duration(milliseconds: 1500));
        await h.settle(); // the round is written before the next
      }
    }
    expect(await toyboxRounds(h), List.filled(5, ('caterpillar', 1, 'win')));
    await pumpUntil(tester, () => game(tester).debugRound.ask != CaterpillarAsk.tap);
    expect((game(tester).debugRound.ask, game(tester).debugRound.from), (CaterpillarAsk.next, 0));
    await h.shutdown();
  });
}
