import 'dart:math';

import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// The Toybox's number and letter games (SPEC FR-TOY-03, Appendix B).
void main() {
  group('Dot-to-Dot', () {
    test('FR-TOY-03: 1→5, 1→10, 1→15, 1→20, then A→M and A→Z', () {
      expect(dotLabels(1), ['1', '2', '3', '4', '5']);
      expect(dotLabels(2), hasLength(10));
      expect(dotLabels(2).last, '10');
      expect(dotLabels(3).length, 15);
      expect(dotLabels(4).last, '20');
      expect(dotLabels(5), hasLength(13));
      expect(dotLabels(5).first, 'A');
      expect(dotLabels(5).last, 'M');
      expect(dotLabels(6), hasLength(26));
      expect(dotLabels(6).last, 'Z');
      // A phone stops at M; the numbers are the same everywhere.
      expect(dotLabels(6, small: true), dotLabels(5));
      for (var l = 1; l <= 5; l++) {
        expect(dotLabels(l, small: true), dotLabels(l));
      }
      expect(dotsRound(6, Random(1), small: true).labels.last, 'M');
      for (final labels in [for (var l = 1; l <= 6; l++) dotLabels(l)]) {
        // In order and without repeats, so "number three" or "letter E" is
        // always findable.
        expect(labels.toSet().length, labels.length);
      }
    });

    test('a round never repeats a recent picture, and every picture has every level', () {
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        var recent = <String>[];
        for (var level = 1; level <= 6; level++) {
          final r = dotsRound(level, rng, recent: recent);
          expect(r.labels, dotLabels(level));
          expect(r.picture.id, isNot(isIn(recent)), reason: 'seed $seed level $level must not reuse a recent picture');
          recent = [r.picture.id, ...recent].take(4).toList();
        }
      }
      // With everything recent it still deals a round.
      final r = dotsRound(1, Random(1), recent: [for (final p in kDotPictures) p.id]);
      expect(kDotPictures, contains(r.picture));
    });

    test('every picture says "It\'s a/an …!", with the right article', () {
      for (final p in kDotPictures) {
        expect(kVoiceLines[dotsDoneClip(p)], "It's ${p.phrase}!");
        final noun = p.phrase.replaceFirst(RegExp('^(an?|the) '), '');
        final article = RegExp('^[aeiou]').hasMatch(noun.toLowerCase()) ? 'an' : 'a';
        expect(p.phrase, anyOf(startsWith('$article '), startsWith('the ')), reason: '${p.id} wants "$article $noun"');
      }
      expect(kDotPictures.map((p) => p.id).toSet(), hasLength(kDotPictures.length), reason: 'no two pictures share an id');
    });

    test('slips: one spare slip and one more per ten dots, then helped, then a miss', () {
      expect(dotsResult(0, 5), GameResult.win);
      expect(dotsResult(1, 5), GameResult.win);
      expect(dotsResult(2, 5), GameResult.helped);
      expect(dotsResult(4, 5), GameResult.miss);
      expect(dotsResult(1, 10), GameResult.win);
      expect(dotsResult(2, 20), GameResult.win);
      expect(dotsResult(5, 20), GameResult.helped);
      expect(dotsResult(8, 26), GameResult.miss);
      expect(dotsResult(0, 26), GameResult.win);
    });
  });

  group('Big & Little Letters', () {
    test('FR-TOY-03: 3 look-alike pairs → 5 pairs that look different → b, d, p and q', () {
      expect({...kLookAlikeLetters, ...kDifferentLetters, ...kMirrorLetters}, hasLength(26), reason: 'every letter, once');
      for (final l in [...kLookAlikeLetters, ...kDifferentLetters, ...kMirrorLetters]) {
        expect(hasGlyph(l) && hasGlyph(l.toUpperCase()), isTrue, reason: l);
      }
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        for (final (level, pool, n) in [(1, kLookAlikeLetters, 3), (2, kDifferentLetters, 5), (3, kMirrorLetters, 4)]) {
          final r = bigLittleRound(level, rng);
          expect(r.letters, hasLength(n), reason: 'seed $seed, level $level');
          expect(r.letters.toSet(), hasLength(n), reason: 'no letter twice');
          expect(pool, containsAll(r.letters));
          expect(r.tray.toSet(), r.letters.toSet(), reason: 'a small letter for every capital');
          for (var i = 0; i < n; i++) {
            expect(r.tray[i], isNot(r.letters[i]), reason: 'seed $seed: ${r.tray[i]} starts under its own capital');
          }
        }
      }
    });

    test('FR-TOY-03: the top level draws from the whole alphabet, two of b, d, p and q always among them', () {
      expect(gameById('biglittle')!.levels, 4);
      final seen = <String>{};
      for (var seed = 0; seed < 300; seed++) {
        final rng = Random(seed);
        final a = bigLittleRound(4, rng), b = bigLittleRound(4, rng, last: a.letters);
        for (final r in [a, b]) {
          expect(r.letters.toSet(), hasLength(5), reason: 'seed $seed');
          final mirrors = r.letters.where(kMirrorLetters.contains).toSet();
          expect(kMirrorPairs.where((p) => mirrors.containsAll([p.$1, p.$2])), hasLength(1), reason: 'seed $seed: $mirrors');
          expect(mirrors, hasLength(2));
          expect(r.tray.toSet(), r.letters.toSet());
          expect([for (var i = 0; i < 5; i++) r.tray[i] == r.letters[i]], everyElement(isFalse), reason: 'seed $seed');
          seen.addAll(r.letters);
        }
        expect(b.letters.toSet(), isNot(a.letters.toSet()), reason: 'seed $seed');
      }
      expect(seen, hasLength(26));
    });

    test('a new round never deals the same letters again', () {
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= 3; level++) {
          final a = bigLittleRound(level, rng);
          final b = bigLittleRound(level, rng, last: a.letters);
          if (level < 3) {
            expect(b.letters.toSet().containsAll(a.letters), isFalse, reason: 'seed $seed, level $level');
          } else {
            expect(b.letters, isNot(a.letters), reason: 'the mirror four come in a new order');
          }
        }
      }
    });

    test('slips: three pairs want none for a win; four or five allow one', () {
      expect(bigLittleResult(0, pairs: 3), GameResult.win);
      expect(bigLittleResult(1, pairs: 3), GameResult.helped);
      expect(bigLittleResult(1, pairs: 5), GameResult.win);
      expect(bigLittleResult(1, pairs: 4), GameResult.win);
      expect(bigLittleResult(3, pairs: 4), GameResult.helped);
      expect(bigLittleResult(4, pairs: 5), GameResult.miss);
    });
  });

  group('Frog Hop', () {
    test('FR-TOY-03: pads 0–5 → 0–10 → one more or one less → adding 1–3 more → pads 10–20', () {
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= gameById('hop')!.levels; level++) {
          final r = hopRound(level, rng);
          final why = 'seed $seed, level $level';
          expect(r.pads, level == 1 ? 6 : 11, reason: why);
          expect((r.first, r.end), switch (level) { 1 => (0, 5), 5 => (10, 20), _ => (0, 10) }, reason: why);
          expect(r.from, inInclusiveRange(r.first, r.end), reason: why);
          expect(r.target, inInclusiveRange(r.first, r.end), reason: why);
          expect(r.target, isNot(r.from), reason: 'the frog never starts on the answer ($why)');
          switch (level) {
            case 1 || 2 || 5:
              expect(r.mode, HopMode.find, reason: why);
            case 3:
              expect(r.mode, isIn([HopMode.oneMore, HopMode.oneLess]), reason: why);
              expect(r.target - r.from, r.mode == HopMode.oneMore ? 1 : -1, reason: why);
            default:
              expect(r.mode, HopMode.add, reason: why);
              expect(r.hops, inInclusiveRange(1, 3), reason: why);
              expect(r.from, greaterThan(0), reason: why);
              expect(r.target, lessThanOrEqualTo(10), reason: why);
          }
        }
      }
    });

    test('every pad, both neighbours and every sum come up; never the same target twice running', () {
      final seen = <String>{};
      for (var seed = 0; seed < 400; seed++) {
        final rng = Random(seed);
        int? last;
        for (var level = 1; level <= 5; level++) {
          for (var i = 0; i < 3; i++) {
            final r = hopRound(level, rng, last: last);
            if (i > 0) expect(r.target, isNot(last), reason: 'seed $seed, level $level');
            last = r.target;
            seen.add(hopAskClip(r));
          }
          last = null;
        }
      }
      expect(seen, hasLength(21 + 10 + 10 + kHopSums.length));
      expect(kHopSums, hasLength(9 + 8 + 7));
    });

    test('slips: right first time is a win, one slip is helped, then a miss', () {
      expect([for (var s = 0; s <= 2; s++) hopResult(s)], [GameResult.win, GameResult.helped, GameResult.miss]);
    });
  });

  group('Word Builder', () {
    test('FR-TOY-03: first letter missing → last or middle → all three → four-letter words', () {
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= 4; level++) {
          final r = spellRound(level, rng);
          final why = 'seed $seed, level $level: ${r.letters} ${r.tiles}';
          expect(r.letters, hasLength(level >= 4 ? 4 : 3), reason: why);
          expect(r.missing, switch (level) { 1 => [0], 2 => anyOf(equals([1]), equals([2])), 3 => [0, 1, 2], _ => [0, 1, 2, 3] }, reason: why);
          expect(r.tiles, hasLength(r.missing.length + (r.missing.length == 1 ? 2 : 1)), reason: why);
          // Every missing letter has its tile (twice for "tent").
          final left = [...r.tiles];
          for (final i in r.missing) {
            expect(left.remove(r.letters[i]), isTrue, reason: why);
          }
          for (final extra in left) {
            expect(kSpellLetters, contains(extra), reason: why);
            expect(r.letters, isNot(contains(extra)), reason: why);
            if (r.missing.length == 1) expect('aeiou'.contains(extra), r.missing.single == 1, reason: 'a vowel among vowels, a consonant among consonants ($why)');
          }
        }
      }
    });

    test('level 2 asks for the middle sound about as often as the last, for every word', () {
      final gaps = <String, Set<int>>{};
      for (var seed = 0; seed < 2000; seed++) {
        final r = spellRound(2, Random(seed));
        gaps.putIfAbsent(r.letters, () => {}).add(r.missing.single);
      }
      expect(gaps, hasLength(kSpellWords.length));
      expect(gaps.values, everyElement({1, 2}));
    });

    test('an extra letter never sounds like one in the word, nor spells another picture', () {
      const alike = ['bp', 'dt', 'cgk', 'fv', 'mn', 'sz', 'ei'];
      for (var seed = 0; seed < 300; seed++) {
        for (var level = 1; level <= 4; level++) {
          final r = spellRound(level, Random(seed));
          final extras = [...r.tiles];
          for (final i in r.missing) {
            extras.remove(r.letters[i]);
          }
          for (final e in extras) {
            for (final l in r.letters.split('')) {
              expect(alike.any((g) => g.contains(e) && g.contains(l)), isFalse, reason: '$e against $l in ${r.letters}');
            }
            if (r.missing.length == 1) {
              final i = r.missing.single;
              final other = r.letters.replaceRange(i, i + 1, e);
              expect([...kSpellWords, ...kSpellLongWords], isNot(contains(other)), reason: '${r.letters}: $e would make $other');
            }
          }
        }
      }
    });

    test('every word comes up, never twice running, and is a picture with a clip', () {
      final seen = <String>{};
      for (var seed = 0; seed < 300; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= 4; level++) {
          String? last;
          for (var i = 0; i < 4; i++) {
            final r = spellRound(level, rng, last: last);
            expect(r.letters, isNot(last));
            last = r.letters;
            seen.add(r.letters);
          }
        }
      }
      expect(seen, {...kSpellWords, ...kSpellLongWords});
      for (final w in [...kSpellWords, ...kSpellLongWords]) {
        expect(kWordsByName, contains(w));
        expect(kVoiceLines, contains(wordNamed(w).clip));
        // One letter per sound: every letter has a sound clip of its own.
        for (final l in w.split('')) {
          expect(kVoiceLines, contains(soundClip(l)), reason: '$w: $l');
        }
      }
      expect(kSpellWords.toSet(), hasLength(kSpellWords.length));
      expect(kSpellLongWords.toSet(), hasLength(kSpellLongWords.length));
    });

    test('slips: one letter is a pick-one round; a four-letter word allows one slip', () {
      expect([for (var s = 0; s <= 2; s++) spellResult(s, missing: 1)], [GameResult.win, GameResult.helped, GameResult.miss]);
      expect([for (var s = 0; s <= 2; s++) spellResult(s, missing: 3)], [GameResult.win, GameResult.helped, GameResult.miss]);
      expect([for (var s = 0; s <= 2; s++) spellResult(s, missing: 4)], [GameResult.win, GameResult.win, GameResult.helped]);
    });
  });

  group('Hear the Sound', () {
    test('FR-TOY-03: easy sounds → more sounds → a sound beside its look-alike → sh, ch and th', () {
      const pairs = [('b', 'p'), ('d', 't'), ('k', 'g'), ('f', 'v'), ('m', 'n')];
      bool paired(String a, String b) => pairs.any((p) => (p.$1 == a && p.$2 == b) || (p.$1 == b && p.$2 == a));
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= 4; level++) {
          final r = hearRound(level, rng);
          final why = 'seed $seed, level $level: ${r.answer} ${r.choices}';
          expect(r.choices, contains(r.answer), reason: why);
          expect(r.choices.toSet(), hasLength(r.choices.length), reason: why);
          if (level < 4) expect(r.choices, everyElement(isNot(anyOf('c', 'q', 'x'))), reason: 'c says k, q and x need others ($why)');
          switch (level) {
            case 1:
              expect(r.choices, hasLength(2), reason: why);
              expect(kEasySounds, containsAll(r.choices), reason: why);
            case 2:
              expect(r.choices, hasLength(3), reason: why);
              expect(kMoreSounds, containsAll(r.choices), reason: why);
            case 3:
              expect(r.choices, hasLength(3), reason: why);
              expect(r.choices.where((c) => paired(c, r.answer)), hasLength(1), reason: 'its look-alike is there ($why)');
            default:
              expect(r.digraph, isTrue, reason: why);
              expect(r.choices, containsAll(['sh', 'ch', 'th']), reason: why);
              expect(r.choices, contains(r.answer[0]), reason: 'the near miss: its first letter alone ($why)');
          }
          if (level <= 2) {
            // Nothing alike to tell apart yet.
            for (final a in r.choices) {
              for (final b in r.choices) {
                expect(paired(a, b), isFalse, reason: why);
              }
            }
          }
        }
      }
    });

    test('the top level mixes the pairs back in, never two running', () {
      var singles = 0, digraphs = 0;
      for (var seed = 0; seed < 100; seed++) {
        final rng = Random(seed);
        HearRound? last;
        for (var i = 0; i < 8; i++) {
          final r = hearRound(4, rng, last: last?.answer);
          if (r.digraph) {
            digraphs++;
          } else {
            singles++;
            expect(last?.digraph, isTrue, reason: 'a pair only after sh, ch or th');
            expect(kSoundPairs.where((p) => r.choices.contains(p.$1) && r.choices.contains(p.$2)), hasLength(1), reason: '${r.choices}');
          }
          last = r;
        }
      }
      expect(singles, greaterThan(150));
      expect(digraphs, greaterThan(singles), reason: 'mostly what is new');
    });

    test('every sound comes up, never twice running, and each has its lines', () {
      final seen = <String>{};
      for (var seed = 0; seed < 300; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= 4; level++) {
          String? last;
          for (var i = 0; i < 3; i++) {
            final r = hearRound(level, rng, last: last);
            expect(r.answer, isNot(last));
            last = r.answer;
            seen.add(r.answer);
          }
        }
      }
      expect(seen, kHearAnswers.toSet());
      for (final a in kHearAnswers) {
        for (final clip in [hearAskClip(a), hearYesClip(a), soundClip(a)]) {
          expect(kVoiceLines, contains(clip));
        }
      }
      for (final d in kDigraphs) {
        expect(kWordsByName, contains(d.word));
      }
    });

    test('slips: right first time is a win, one slip is helped (between two a miss), then a miss', () {
      final two = hearRound(1, Random(0)), three = hearRound(2, Random(0));
      expect([for (var s = 0; s <= 2; s++) hearResult(two, s)], [GameResult.win, GameResult.miss, GameResult.miss]);
      expect([for (var s = 0; s <= 2; s++) hearResult(three, s)], [GameResult.win, GameResult.helped, GameResult.miss]);
    });
  });

  group('Sight Words', () {
    test('FR-TOY-03: two letters → three → four → two-word labels, the decoys getting closer', () {
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= 4; level++) {
          final r = sightRound(level, rng);
          final why = 'seed $seed, level $level: ${r.word} ${r.signs}';
          expect(r.signs, contains(r.word), reason: why);
          expect(r.signs.toSet(), hasLength(r.signs.length), reason: why);
          expect(r.signs, hasLength(level == 1 ? 3 : 4), reason: why);
          final pool = switch (level) { 1 => kSightTwo, 2 => kSightThree, 3 => kSightFour, _ => kSightLabels };
          expect(pool, containsAll(r.signs), reason: why);
          if (level == 1) {
            expect({for (final w in r.signs) w[0].toLowerCase()}, hasLength(3), reason: 'the first letter tells them apart ($why)');
          }
          if (level == 3 && kSightFour.any((w) => w != r.word && w[0] == r.word[0])) {
            expect(r.signs.where((w) => w != r.word && w[0] == r.word[0]), isNotEmpty, reason: 'a look-alike start ($why)');
          }
          if (level == 4) {
            expect(r.signs.where((w) => w != r.word && w.split(' ').any(r.word.split(' ').contains)), isNotEmpty, reason: 'a label sharing a word ($why)');
          }
        }
      }
    });

    test('every word comes up, never twice running; every word has its lines and is drawable', () {
      final seen = <String>{};
      for (var seed = 0; seed < 300; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= 4; level++) {
          String? last;
          for (var i = 0; i < 4; i++) {
            final r = sightRound(level, rng, last: last);
            expect(r.word, isNot(last));
            last = r.word;
            seen.add(r.word);
          }
        }
      }
      expect(seen, kSightWords.toSet());
      for (final w in kSightWords) {
        expect(kVoiceLines, contains(sightAskClip(w)));
        expect(kVoiceLines, contains(sightWordClip(w)));
        // Signs are written in the glyphs she traces.
        for (final c in w.replaceAll(' ', '').split('')) {
          expect(() => glyphFor(c), returnsNormally, reason: '$w: $c');
        }
      }
      expect(kSightWords.toSet(), hasLength(kSightWords.length));
    });

    test('slips: right first time is a win, one slip is helped, then a miss', () {
      expect([for (var s = 0; s <= 2; s++) sightResult(s)], [GameResult.win, GameResult.helped, GameResult.miss]);
    });
  });

  group('Banana Balance', () {
    test('FR-TOY-03: piles far apart → piles a banana apart → a pile against a numeral → two numerals', () {
      final asks = <BalanceAsk>{};
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= 4; level++) {
          final r = balanceRound(level, rng);
          final why = 'seed $seed, level $level: ${r.left.count} ${r.right.count}';
          expect(r.left.count, isNot(r.right.count), reason: 'never a tie ($why)');
          expect(r.fewer, greaterThanOrEqualTo(1), reason: why);
          expect(r.more, lessThanOrEqualTo(level == 1 ? 5 : 10), reason: why);
          if (level == 1) expect(r.more - r.fewer, greaterThanOrEqualTo(2), reason: 'easy to see ($why)');
          final cards = [r.left.numeral, r.right.numeral].where((n) => n).length;
          expect(cards, switch (level) { 1 || 2 => 0, 3 => 1, _ => 2 }, reason: why);
          expect(r.ask, level == 1 ? BalanceAsk.more : isIn([BalanceAsk.more, BalanceAsk.fewer]), reason: why);
          if (level >= 2) asks.add(r.ask);
          expect((r.answerLeft ? r.left : r.right).count, r.ask == BalanceAsk.fewer ? r.fewer : r.more, reason: why);
        }
      }
      expect(asks, {BalanceAsk.more, BalanceAsk.fewer}, reason: 'she has to listen for which');
    });

    test('the top level: her plate is two to five bananas short of a load, and one too many still fits', () {
      final loads = <int>{};
      var cards = 0;
      for (var seed = 0; seed < 300; seed++) {
        final r = balanceRound(gameById('balance')!.levels, Random(seed));
        final why = 'seed $seed: ${r.left.count} ${r.right.count}';
        expect(r.ask, BalanceAsk.build);
        expect(r.left.count, inInclusiveRange(3, kBalanceMax - 1), reason: why);
        expect(r.right.count, greaterThanOrEqualTo(0), reason: why);
        expect(r.left.count - r.right.count, inInclusiveRange(2, 5), reason: why);
        expect(r.right.numeral, isFalse, reason: 'hers is a pile');
        loads.add(r.left.count);
        if (r.left.numeral) cards++;
      }
      expect(loads, {for (var n = 3; n <= 9; n++) n});
      expect(cards, inInclusiveRange(90, 210), reason: 'a number to match about as often as a pile');
      expect([for (final a in BalanceAsk.values) kVoiceLines[balanceAskClip(a)]], ['Which side has more?', 'Which side has fewer?', 'Put on bananas until it balances!']);
      expect(kVoiceLines, contains(VoiceLine.balanceEven));
    });

    test('the bigger side is left or right by chance; one-apart pairs come up; never the same pair twice running', () {
      var left = 0, oneApart = 0;
      for (var seed = 0; seed < 300; seed++) {
        final rng = Random(seed);
        BalanceRound? last;
        for (var i = 0; i < 4; i++) {
          final r = balanceRound(2, rng, last: last);
          if (last != null) expect((r.more, r.fewer), isNot((last.more, last.fewer)));
          last = r;
          if (r.leftMore) left++;
          if (r.more - r.fewer == 1) oneApart++;
        }
      }
      expect(left, inInclusiveRange(480, 720), reason: 'about half of 1200');
      expect(oneApart, greaterThan(100));
      expect(kBalancePairs, hasLength(45));
      for (final (more, fewer) in kBalancePairs) {
        expect(kVoiceLines, contains(balanceMoreClip(more, fewer)));
      }
    });

    test('slips: right first time is a win, and between two sides a slip is a miss', () {
      expect([for (var s = 0; s <= 2; s++) balanceResult(s)], [GameResult.win, GameResult.miss, GameResult.miss]);
      expect([for (var s = 0; s <= 2; s++) balanceResult(s, ask: BalanceAsk.build)], [GameResult.win, GameResult.win, GameResult.helped], reason: 'one banana too many is fine');
    });
  });

  group('Who Has More?', () {
    test('FR-TOY-03: 0–9 → 0–20 with a teen → three buses, more or fewer, mixed → three to line up', () {
      final asks = <CompareAsk>{};
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= gameById('compare')!.levels; level++) {
          final r = compareRound(level, rng);
          final why = 'seed $seed, level $level: ${r.buses}';
          expect(r.buses, hasLength(level >= 3 ? 3 : 2), reason: why);
          expect(r.buses.toSet(), hasLength(r.buses.length), reason: 'never two the same ($why)');
          expect(r.buses.every((n) => n >= 0 && n <= (level == 1 ? 9 : kCompareMax)), isTrue, reason: why);
          expect(r.lineUp, [...r.buses]..sort(), reason: why);
          if (level == 1) expect(r.lineUp.last - r.lineUp.first, greaterThanOrEqualTo(2), reason: 'neighbors are hard at 3½ ($why)');
          if (level >= 2) expect(r.lineUp.last, greaterThanOrEqualTo(10), reason: 'a teen on the bus ($why)');
          expect(r.ask, switch (level) { 1 || 2 => CompareAsk.more, 4 => CompareAsk.order, _ => isIn([CompareAsk.more, CompareAsk.fewer]) }, reason: why);
          if (level == 3) asks.add(r.ask);
          if (r.ask == CompareAsk.more) expect(r.buses[r.answer], r.lineUp.last, reason: why);
          if (r.ask == CompareAsk.fewer) expect(r.buses[r.answer], r.lineUp.first, reason: why);
        }
      }
      expect(asks, {CompareAsk.more, CompareAsk.fewer}, reason: 'level 3 mixes the two questions');
    });

    test('the answer stands left or right by chance; never the same buses twice running', () {
      var first = 0;
      for (var seed = 0; seed < 300; seed++) {
        final rng = Random(seed);
        CompareRound? last;
        for (var i = 0; i < 4; i++) {
          final r = compareRound(2, rng, last: last);
          if (last != null) expect(r.lineUp, isNot(last.lineUp));
          last = r;
          if (r.answer == 0) first++;
        }
      }
      expect(first, inInclusiveRange(480, 720), reason: 'about half of 1200');
    });

    test('slips: between two buses a slip is a miss, among three helped; lining up three allows one slip', () {
      const two = CompareRound(CompareAsk.more, [3, 7]), three = CompareRound(CompareAsk.order, [3, 7, 12]);
      expect([for (var s = 0; s <= 2; s++) compareResult(two, s)], [GameResult.win, GameResult.miss, GameResult.miss]);
      expect([for (var s = 0; s <= 2; s++) compareResult(const CompareRound(CompareAsk.fewer, [3, 7, 12]), s)], [GameResult.win, GameResult.helped, GameResult.miss]);
      expect([for (var s = 0; s <= 4; s++) compareResult(three, s)], [GameResult.win, GameResult.win, GameResult.helped, GameResult.helped, GameResult.miss]);
    });
  });

  group('Name Zoo', () {
    const family = ['Mom', 'Dad', 'Biscuit'];

    test('names print as cards: the first word, a capital first, accents plain, two to eight letters', () {
      expect([for (final n in ['zoë', 'Mary Ann', 'Jo', 'A', 'Bartholomew', ' ava ', 'Ánh']) zooName(n)], ['Zoe', 'Mary', 'Jo', '', '', 'Ava', 'Anh']);
    });

    test('FR-TOY-03: her own name among three → a family name among four → a short name built from tiles', () {
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        final own = zooRound(1, rng, kid: 'Ava', family: family);
        expect((own.mode, own.name, own.cards.length), (ZooMode.own, 'Ava', 3), reason: 'seed $seed');
        expect(own.cards, contains('Ava'));
        expect(own.cards.where((c) => c != 'Ava').every((c) => c[0] != 'A'), isTrue, reason: 'her name stands out: ${own.cards}');
        final fam = zooRound(2, rng, kid: 'Ava', family: family);
        expect(fam.mode, ZooMode.family);
        expect(family, contains(fam.name), reason: 'the family first');
        expect((fam.cards.length, fam.cards.toSet().length), (4, 4));
        expect(fam.cards, contains(fam.name));
        final build = zooRound(3, rng, kid: 'Ava', family: family);
        expect(build.mode, ZooMode.build);
        expect(build.name.length, inInclusiveRange(2, 5));
        expect(build.tiles.length, build.letters.length + 2);
        final left = [...build.tiles];
        for (final l in build.letters) {
          expect(left.remove(l), isTrue, reason: 'every letter has a tile: ${build.tiles} for ${build.name}');
        }
        expect(left.every((x) => !build.name.toLowerCase().contains(x)), isTrue, reason: 'extras are other letters');
        for (final r in [own, fam, build]) {
          expect(kZooAnimals, contains(r.animal));
        }
      }
    });

    test('level 1: every third card is someone else\'s, with her own beside it, told apart by the first letter', () {
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        ZooRound? last;
        for (var turn = 0; turn < 9; turn++) {
          final r = last = zooRound(1, rng, kid: 'Ava', family: family, last: last, turn: turn);
          final why = 'seed $seed, turn $turn: ${r.name} in ${r.cards}';
          expect(r.mode, turn % 3 == 2 ? ZooMode.family : ZooMode.own, reason: why);
          expect(r.cards.toSet(), hasLength(3), reason: why);
          expect(r.cards, containsAll({r.name, 'Ava'}), reason: why);
          expect(r.cards.where((c) => c[0] == r.name[0]), [r.name], reason: why);
          if (r.mode == ZooMode.family) expect(family, contains(r.name), reason: why);
        }
        // A name that starts like hers: her card stays out of it.
        final auntie = zooRound(1, rng, kid: 'Ava', family: const ['Auntie'], turn: 2);
        expect((auntie.name, auntie.cards.contains('Ava'), auntie.cards.length), ('Auntie', false, 3));
      }
    });

    test('a kid whose name won\'t print starts with family names; a small family borrows buddies; no repeats', () {
      expect(zooRound(1, Random(1), kid: 'X', family: family).mode, ZooMode.family);
      final alone = zooRound(2, Random(2), kid: 'Ava');
      expect(kZooBuddies, contains(alone.name));
      expect(alone.cards, hasLength(4));
      final big = ['Mom', 'Dad', 'Biscuit', 'Leo', 'Grandma'];
      for (var seed = 0; seed < 100; seed++) {
        final rng = Random(seed);
        ZooRound? last;
        for (var i = 0; i < 5; i++) {
          final r = zooRound(i.isEven ? 2 : 3, rng, kid: 'Ava', family: big, last: last);
          if (last != null) {
            expect(r.name, isNot(last.name));
            expect(r.animal, isNot(last.animal));
          }
          last = r;
        }
      }
    });

    test('slips: none among three cards, one among four, one over a built name', () {
      const three = ZooRound(ZooMode.own, 'Ava', '🦒', cards: ['Ava', 'Mom', 'Dad']);
      const four = ZooRound(ZooMode.family, 'Mom', '🦒', cards: ['Ava', 'Mom', 'Dad', 'Leo']);
      const build = ZooRound(ZooMode.build, 'Mom', '🦒', tiles: ['M', 'o', 'm', 'a', 't']);
      expect([for (var s = 0; s <= 2; s++) zooResult(three, s)], [GameResult.win, GameResult.helped, GameResult.miss]);
      expect([for (var s = 0; s <= 2; s++) zooResult(four, s)], [GameResult.win, GameResult.win, GameResult.helped]);
      expect([for (var s = 0; s <= 4; s++) zooResult(build, s)], [GameResult.win, GameResult.win, GameResult.helped, GameResult.helped, GameResult.miss]);
    });
  });

  group('Tallies', () {
    test('FR-TOY-03: 1–5 bunnies → five on the board and 1–5 more → a tally of 2–10 to read among three → either to 11–15', () {
      final totals = <int>{}, big = <(TallyMode, int)>{};
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        final mark = tallyRound(1, rng);
        expect((mark.mode, mark.start), (TallyMode.mark, 0));
        expect(mark.bunnies, inInclusiveRange(1, 5));
        final on = tallyRound(2, rng);
        expect((on.mode, on.start), (TallyMode.countOn, 5));
        expect(on.total, inInclusiveRange(6, 10));
        final read = tallyRound(3, rng);
        expect((read.mode, read.bunnies), (TallyMode.read, 0));
        expect(read.total, inInclusiveRange(2, 10));
        expect(read.choices, hasLength(3));
        expect(read.choices.toSet(), hasLength(3));
        expect(read.choices, contains(read.total));
        expect(read.choices.every((c) => c >= 1 && c <= 10 && (c - read.total).abs() <= 2), isTrue, reason: 'near misses: ${read.choices}');
        totals.add(read.total);
        expect([mark.bundles, on.bundles, read.bundles], [2, 2, 2]);
        final top = tallyRound(4, rng);
        expect(top.bundles, 3);
        big.add((top.mode, top.total));
        if (top.mode == TallyMode.countOn) {
          expect(top.start, 5);
        } else {
          expect(top.choices.toSet(), hasLength(3));
          expect(top.choices, contains(top.total));
          expect(top.choices.every((c) => c <= kTallyMax && (c - top.total).abs() <= 2), isTrue, reason: '${top.choices}');
        }
      }
      expect(totals, {for (var n = 2; n <= 10; n++) n});
      expect(big, {for (var n = 11; n <= 15; n++) ...[(TallyMode.countOn, n), (TallyMode.read, n)]});
    });

    test('never the same count twice running', () {
      for (var seed = 0; seed < 100; seed++) {
        final rng = Random(seed);
        TallyRound? last;
        for (var i = 0; i < 6; i++) {
          final r = tallyRound(1 + i % 4, rng, last: last);
          if (last != null) expect(r.total, isNot(last.total));
          last = r;
        }
      }
    });

    test('bundles of five; counting back one by one, or by the bundle and then on', () {
      expect([for (final n in [0, 3, 5, 7, 10]) tallyGroups(n)], [<int>[], [3], [5], [5, 2], [5, 5]]);
      expect(tallyCountBack(4, byFives: false), [1, 2, 3, 4]);
      expect(tallyCountBack(7, byFives: true), [5, 6, 7]);
      expect(tallyCountBack(10, byFives: true), [5, 10]);
      expect(tallyCountBack(13, byFives: true), [5, 10, 11, 12, 13]);
      expect(tallyCountBack(3, byFives: true), [1, 2, 3], reason: 'no bundle yet');
    });

    test('slips: one extra mark is fine; reading among three is a counting round', () {
      const mark = TallyRound(TallyMode.mark, bunnies: 4), read = TallyRound(TallyMode.read, start: 7, choices: [6, 7, 9]);
      expect([for (var s = 0; s <= 4; s++) tallyResult(mark, s)], [GameResult.win, GameResult.win, GameResult.helped, GameResult.helped, GameResult.miss]);
      expect([for (var s = 0; s <= 2; s++) tallyResult(read, s)], [GameResult.win, GameResult.helped, GameResult.miss]);
    });
  });

  group('Hundred Square', () {
    test('FR-TOY-03: one row → two rows → thirty → fifty → the whole square, mostly past twenty → a hidden number\'s place', () {
      var past20 = 0, past20Of50 = 0, past20Of30 = 0;
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        final one = hundredRound(1, rng), two = hundredRound(2, rng), thirty = hundredRound(3, rng), fifty = hundredRound(4, rng), all = hundredRound(5, rng), hide = hundredRound(6, rng);
        expect((one.rows, two.rows, thirty.rows, fifty.rows, all.rows, hide.rows), (1, 2, 3, 5, 10, 10));
        expect(thirty.target, inInclusiveRange(1, 30));
        if (thirty.target > 20) past20Of30++;
        expect(one.target, inInclusiveRange(1, 10));
        expect(two.target, inInclusiveRange(1, 20));
        expect(fifty.target, inInclusiveRange(1, 50));
        if (fifty.target > 20) past20Of50++;
        expect(all.target, inInclusiveRange(1, 100));
        expect(all.hidden, isEmpty);
        if (all.target > 20) past20++;
        expect(hide.hiding, isTrue);
        expect(hide.hidden, hasLength(13));
        // Its neighbors in the row stay, so they say where it goes.
        for (final n in [hide.target - 1, hide.target + 1]) {
          if ((n - 1) ~/ 10 == hide.row && n >= 1 && n <= 100) expect(hide.hidden, isNot(contains(n)), reason: 'seed $seed: ${hide.target}');
        }
      }
      expect(past20, greaterThan(140), reason: 'mostly past twenty');
      expect(past20Of50, greaterThan(140), reason: 'on the square to fifty too');
      expect(past20Of30, greaterThan(140), reason: 'and the one to thirty: the new row');
    });

    test('FR-TOY-03: a small screen shows fifty of the hundred around the number, which can be in any row of them', () {
      final places = <int>{};
      for (var seed = 0; seed < 300; seed++) {
        for (var level = 1; level <= 6; level++) {
          final r = hundredRound(level, Random(seed), small: true);
          final why = 'level $level, seed $seed: ${r.target} on ${r.first}–${r.last}';
          expect(r.rows, lessThanOrEqualTo(5), reason: why);
          expect(r.target, inInclusiveRange(r.first, r.last), reason: why);
          expect((r.first >= 1, r.last <= 100, r.last - r.first + 1), (true, true, r.cells), reason: why);
          if (level < 5) expect(r.from, 0, reason: why);
          if (level < 5) continue;
          places.add(r.row - r.from);
          final twin = r.target % 10 * 10 + r.target ~/ 10;
          if (r.target < 100 && twin > 0 && ((twin - 1) ~/ 10 - r.row).abs() < 5) expect(twin, inInclusiveRange(r.first, r.last), reason: '$why: its twin $twin too');
          if (level < 6) continue;
          expect(r.hiding, isTrue, reason: why);
          expect(r.hidden, hasLength(7), reason: why);
          for (final n in r.hidden) {
            expect(n, inInclusiveRange(r.first, r.last), reason: why);
            if (n != r.target && (n - 1) ~/ 10 == r.row) expect((n - r.target).abs(), greaterThan(1), reason: why);
          }
        }
      }
      expect(places, {0, 1, 2, 3, 4});
    });

    test('the row is the tens; never the same number twice running; every number has its words', () {
      expect([for (final n in [1, 10, 11, 54, 100]) HundredRound(10, n).row], [0, 0, 1, 5, 9]);
      for (var seed = 0; seed < 100; seed++) {
        final rng = Random(seed);
        HundredRound? last;
        for (var i = 0; i < 6; i++) {
          final r = hundredRound(5, rng, last: last);
          if (last != null) expect(r.target, isNot(last.target));
          last = r;
        }
      }
      expect([for (final n in [7, 21, 40, 54, 99, 100]) numberWord(n)], ['seven', 'twenty-one', 'forty', 'fifty-four', 'ninety-nine', 'one hundred']);
      for (var n = 1; n <= 100; n++) {
        expect(kVoiceLines, contains(findNumberClip(n)));
        expect(kVoiceLines, contains(numberClip(n)));
      }
    });

    test('slips: on a short square a slip is helped; from thirty up one is fine', () {
      expect([for (var s = 0; s <= 2; s++) hundredResult(const HundredRound(1, 5), s)], [GameResult.win, GameResult.helped, GameResult.miss]);
      expect([for (var s = 0; s <= 2; s++) hundredResult(const HundredRound(3, 24), s)], [GameResult.win, GameResult.win, GameResult.helped]);
      expect([for (var s = 0; s <= 2; s++) hundredResult(const HundredRound(5, 34), s)], [GameResult.win, GameResult.win, GameResult.helped]);
      expect([for (var s = 0; s <= 4; s++) hundredResult(const HundredRound(10, 54), s)], [GameResult.win, GameResult.win, GameResult.helped, GameResult.helped, GameResult.miss]);
    });
  });
}
