import 'dart:math';

import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// Alphabet Castle (SPEC FR-TOY-03, 2026-12-22): every letter on one screen.
void main() {
  final all = kAlphabet.split('');

  test('FR-TOY-03 Alphabet Castle: wake every window → one of three → small letters among six → anywhere → a first letter', () {
    expect(gameById('castle')!.levels, 5);
    for (var seed = 0; seed < 200; seed++) {
      final rng = Random(seed);
      // A castle anywhere from dark to one window short of done.
      final lit = ([...all]..shuffle(rng)).take(seed % 26).toSet();
      final dark = [for (final l in all) if (!lit.contains(l)) l];
      for (var level = 1; level <= 5; level++) {
        final why = 'seed $seed, level $level';
        final r = castleRound(level, rng, lit: lit);
        expect(r.choices, [for (final l in all) if (r.choices.contains(l)) l], reason: '$why: in ABC order, none twice');
        expect(r.choices.toSet().intersection(lit), isEmpty, reason: '$why: a lit window is never a choice');
        expect(r.small, level == 3, reason: why);
        if (level == 1) {
          expect((r.ask, r.answer, r.word), (CastleAsk.wake, null, null));
          expect(r.choices, dark);
          continue;
        }
        expect(r.choices, contains(r.answer), reason: why);
        switch (level) {
          case 2:
            expect(r.choices.length, inInclusiveRange(1, 3), reason: why);
            for (final a in r.choices) {
              expect(r.choices.where((b) => b != a && lookAlike(a, b)), isEmpty, reason: '$why: nothing that looks like another');
            }
          case 3:
            expect(r.choices.length, min(6, dark.length), reason: why);
          case 4:
            expect(r.choices, dark, reason: why);
          default:
            expect(r.choices.length, inInclusiveRange(1, 6), reason: why);
        }
        if (level < 5 || r.answer == 'X') {
          expect((r.ask, r.word), (CastleAsk.find, null), reason: '$why: X only ends words, so it is asked by name');
        } else {
          expect(r.ask, CastleAsk.firstSound, reason: why);
          expect(letterSound(r.answer!).words, contains(r.word!.word), reason: why);
          expect(r.choices.where((c) => c != r.answer && soundsClash(c, r.answer!)), isEmpty, reason: '$why: C never next to K');
          expect(r.choices, isNot(contains('X')), reason: why);
        }
      }
      // A dark castle always has a full set to choose from.
      expect(castleRound(2, rng).choices, hasLength(3), reason: 'seed $seed');
      final five = castleRound(5, rng);
      if (five.ask == CastleAsk.firstSound) expect(five.choices, hasLength(6), reason: 'seed $seed');
    }
  });

  test('FR-TOY-03 Alphabet Castle: every letter comes once before the castle is done, whatever the level', () {
    for (var level = 2; level <= 5; level++) {
      final rng = Random(level);
      final lit = <String>{};
      for (var i = 0; i < 26; i++) {
        final r = castleRound(level, rng, lit: lit);
        expect(lit.add(r.answer!), isTrue, reason: 'level $level asked for ${r.answer} twice');
      }
      expect(lit, all.toSet());
    }
  });

  test('Alphabet Castle: waking them is always a win; among a few windows a slip is helped, anywhere on the castle one is fine', () {
    List<String> results(CastleRound r, int upTo) => [for (var s = 0; s <= upTo; s++) castleResult(r, s)];
    expect(castleResult(castleRound(1, Random(1)), 0), GameResult.win);
    expect(results(castleRound(2, Random(1)), 2), [GameResult.win, GameResult.helped, GameResult.miss]);
    expect(results(castleRound(3, Random(1)), 2), [GameResult.win, GameResult.helped, GameResult.miss]);
    expect(results(castleRound(4, Random(1)), 4), [GameResult.win, GameResult.win, GameResult.helped, GameResult.helped, GameResult.miss]);
  });
}
