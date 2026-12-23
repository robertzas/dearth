import 'dart:math';

import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// Caterpillar Count (SPEC FR-TOY-03, 2026-12-22): counting to fifty.
void main() {
  const tens = [0, 10, 20, 30, 40];

  test('FR-TOY-03 Caterpillar Count: tap the next number → one of three apples → missing from a row → by tens', () {
    expect(gameById('caterpillar')!.levels, 4);
    for (var seed = 0; seed < 200; seed++) {
      final rng = Random(seed);
      for (final from in tens) {
        final row = [for (var n = from + 1; n <= from + 10; n++) n];
        for (var level = 1; level <= 4; level++) {
          final why = 'seed $seed, level $level, from $from';
          final r = caterpillarRound(level, rng, from: from);
          final numbers = [for (final p in r.picks) p.number];
          expect(r.from, from, reason: why);
          expect(numbers, [...numbers]..sort(), reason: '$why: in counting order');
          expect(numbers.toSet(), hasLength(numbers.length), reason: why);
          expect(r.pickFor(numbers.first), same(r.picks.first), reason: why);
          expect(r.pickFor(from), isNull, reason: '$why: already eaten');
          for (final p in r.picks) {
            if (level == 1) {
              expect(p.apples, isEmpty, reason: '$why: she taps the board');
              continue;
            }
            expect(p.apples.toSet(), hasLength(3), reason: '$why: three different apples for ${p.number}');
            expect(p.apples, contains(p.number), reason: why);
            expect(p.apples.every((a) => a >= 1 && a <= 60), isTrue, reason: '$why: ${p.apples}');
          }
          switch (level) {
            case 1:
              expect((r.ask, r.to, r.step), (CaterpillarAsk.tap, from + 10, 1), reason: why);
              expect(numbers, row, reason: why);
            case 2:
              expect((r.ask, r.to, r.step), (CaterpillarAsk.next, from + 10, 1), reason: why);
              expect(numbers, from == 0 ? row.skip(1) : row, reason: '$why: it eats the one by itself');
            case 3:
              expect((r.ask, r.to, r.step), (CaterpillarAsk.missing, from + 10, 1), reason: why);
              expect(numbers, hasLength(3), reason: why);
              expect(row, containsAll(numbers), reason: why);
              expect(numbers, isNot(contains(from + 1)), reason: '$why: the row starts with a number to count from');
              for (var i = 1; i < numbers.length; i++) {
                expect(numbers[i] - numbers[i - 1], greaterThan(1), reason: '$why: never two missing side by side');
              }
              for (final p in r.picks) {
                expect(p.apples.where((a) => row.contains(a) && !numbers.contains(a)), isEmpty, reason: '$why: no apple with a number that stands in the row');
                expect(p.apples.where((a) => row.contains(a) && a < p.number), isEmpty, reason: '$why: nor one she has filled in');
              }
            default:
              expect((r.ask, r.to, r.step), (CaterpillarAsk.tens, 50, 10), reason: why);
              expect(numbers, [for (var n = from + 10; n <= 50; n += 10) n], reason: why);
              for (final p in r.picks) {
                expect(p.apples.contains(p.number - 9), p.number > 10, reason: '$why: twenty-one after twenty is counting by ones');
              }
          }
        }
      }
    }
  });

  test('FR-TOY-03 Caterpillar Count: five rounds count from one to fifty, and every number has a voice', () {
    for (var level = 1; level <= 3; level++) {
      var from = 0, rounds = 0;
      while (from < kCaterpillarEnd) {
        from = caterpillarRound(level, Random(from), from: from).to;
        rounds++;
      }
      expect((from, rounds), (50, 5), reason: 'level $level');
    }
    expect(caterpillarRound(4, Random(1)).to, 50, reason: 'by tens it is one round');
    for (var n = 1; n <= 60; n++) {
      expect(kVoiceLines, contains(numberClip(n)));
    }
  });

  test('Caterpillar Count: tapping along is always a win; ten picks from three allow two slips, three or five allow one', () {
    List<String> results(int level) => [for (var s = 0; s <= 7; s++) caterpillarResult(caterpillarRound(level, Random(1)), s)];
    const win = GameResult.win, helped = GameResult.helped, miss = GameResult.miss;
    expect(results(1), List.filled(8, win));
    expect(results(2), [win, win, win, helped, helped, helped, helped, miss]);
    expect(results(3), [win, win, helped, helped, miss, miss, miss, miss]);
    expect(results(4), [win, win, helped, helped, miss, miss, miss, miss]);
  });
}
