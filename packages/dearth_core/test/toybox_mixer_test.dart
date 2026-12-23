import 'dart:math';

import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// Color Mixer (SPEC FR-TOY-03, 2026-12-22): what two colors make.
void main() {
  test('any two different paints make one color, whichever goes in first', () {
    for (final x in MixPaint.values) {
      for (final y in MixPaint.values) {
        if (x == y) continue;
        final c = mixOf(x, y);
        expect(mixOf(y, x), c);
        expect(c.parts, {x, y});
        expect((c.partner(x), c.partner(y)), (y, x));
      }
    }
    expect(MixColor.values.map((c) => c.parts.map((p) => p.index).toList()..sort()).map((p) => p.join()).toSet(), hasLength(6), reason: 'every pair once');
    expect(MixColor.orange.partner(MixPaint.blue), isNull);
  });

  test('FR-TOY-03 Color Mixer: mix freely → add the missing paint → both paints → with white → guess first', () {
    expect(gameById('mixer')!.levels, 5);
    for (var seed = 0; seed < 200; seed++) {
      final rng = Random(seed);
      for (var level = 1; level <= 5; level++) {
        final why = 'seed $seed, level $level';
        // A whole picture, one color at a time.
        final made = <MixColor>{};
        while (made.length < mixGoals(level).length) {
          final r = mixRound(level, rng, made: made);
          if (level == 1) {
            expect((r.ask, r.target, r.paints.length), (MixAsk.free, null, 3), reason: why);
            break;
          }
          final target = r.target!;
          expect(made, isNot(contains(target)), reason: '$why: each color once a picture');
          expect(r.paints, containsAll(target.parts), reason: '$why: it can be made');
          expect(r.paints.contains(MixPaint.white), level >= 4, reason: why);
          expect(r.poured != null, level == 2, reason: why);
          if (r.poured case final p?) expect(target.parts, contains(p), reason: why);
          if (level == 4 && made.length < 2) expect(kMixClouds, contains(target), reason: '$why: the new colors first');
          if (level == 5) {
            expect(r.choices.toSet(), hasLength(3), reason: why);
            expect(r.choices, contains(target), reason: why);
            expect(r.choices.where((c) => c != target && c.parts.intersection(target.parts).isNotEmpty), isNotEmpty, reason: '$why: one shares a paint, so a guess takes both');
          } else {
            expect(r.choices, isEmpty, reason: why);
          }
          made.add(target);
        }
      }
    }
  });

  test('a new picture never starts with the color the old one ended on', () {
    for (var seed = 0; seed < 200; seed++) {
      for (var level = 2; level <= 5; level++) {
        for (final last in mixGoals(level)) {
          expect(mixRound(level, Random(seed), last: last).target, isNot(last), reason: 'seed $seed, level $level');
        }
      }
    }
  });

  test('results: mixing freely always wins, a color asked for wins at the first try', () {
    expect(mixResult(MixAsk.free, 9), GameResult.win);
    expect([for (var s = 0; s <= 3; s++) mixResult(MixAsk.make, s)], [GameResult.win, GameResult.helped, GameResult.helped, GameResult.miss]);
    expect([for (var s = 0; s <= 2; s++) mixResult(MixAsk.guess, s)], [GameResult.win, GameResult.helped, GameResult.miss]);
  });

  test('the voice names both paints and the color', () {
    expect(kVoiceLines[mixMakesClip(MixColor.orange)], 'Red and yellow make... orange!');
    expect(kVoiceLines[mixAskClip(MixColor.sky)], 'Can you make... light blue?');
    expect(kVoiceLines[mixGuessClip(MixColor.green)], 'What do yellow and blue make?');
    for (final p in MixPaint.values) {
      expect(kVoiceLines, contains(colorClip(p.name)));
    }
  });
}
