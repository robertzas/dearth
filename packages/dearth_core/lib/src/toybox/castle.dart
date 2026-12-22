import 'dart:math';

import 'package:meta/meta.dart';

import 'rounds.dart';
import 'words.dart';

// Alphabet Castle (SPEC FR-TOY-03, Appendix B: the whole alphabet). A
// castle at dusk with a dark window for every letter, A to Z in order. First
// she wakes them in any order, each saying its name, sound and picture; then
// the voice asks for a letter among a few glowing windows, and each one she
// finds stays lit, so whatever the level she ends with all twenty-six. The
// other letter games show a few letters at a time; this one never hides any.
// The ladder: light every window → a letter among three → small letters
// among six → anywhere on the castle → a picture's first letter among six.
// Drawing lives in the app.

enum CastleAsk { wake, find, firstSound }

@immutable
class CastleRound {
  const CastleRound(this.ask, this.choices, {this.answer, this.word, this.small = false});
  final CastleAsk ask;

  /// The windows that count, upper case, in ABC order: all still dark. At
  /// [CastleAsk.wake] that's every dark one.
  final List<String> choices;

  /// The letter asked for, upper case; null at [CastleAsk.wake].
  final String? answer;

  /// The picture whose first letter is asked ([CastleAsk.firstSound]).
  final PictureWord? word;

  /// Whether the castle shows small letters.
  final bool small;
}

/// A round at [level] (Appendix B ladder) on a castle whose [lit] windows are
/// awake: only a dark letter is asked for, so every letter comes once before
/// any comes again. The last few rounds of a castle have fewer windows to
/// choose from. [lit] must leave a dark one.
CastleRound castleRound(int level, Random rng, {Set<String> lit = const {}}) {
  final dark = [for (final l in kLetterSounds) if (!lit.contains(l.letter)) l];
  assert(dark.isNotEmpty, 'a castle with every window lit has no round');
  if (level <= 1) return CastleRound(CastleAsk.wake, [for (final l in dark) l.letter]);
  final answer = dark[rng.nextInt(dark.length)];
  // X ends its words instead of starting them, so it's always asked by name.
  final sound = level >= 5 && answer.starts;
  final small = level == 3;
  if (level == 4) return CastleRound(CastleAsk.find, [for (final l in dark) l.letter], answer: answer.letter);
  final n = level == 2 ? 3 : 6;
  bool clash(LetterSound a, LetterSound b) => sound
      // Cat could start with C or K, and X starts nothing.
      ? soundsClash(a.letter, b.letter) || !a.starts || !b.starts
      : level == 2 && lookAlike(a.letter, b.letter);
  final picks = <LetterSound>[answer];
  for (final l in [...dark]..shuffle(rng)) {
    if (picks.length >= n) break;
    if (!picks.contains(l) && !picks.any((p) => clash(p, l))) picks.add(l);
  }
  final choices = [for (final l in picks) l.letter]..sort();
  if (!sound) return CastleRound(CastleAsk.find, choices, answer: answer.letter, small: small);
  return CastleRound(CastleAsk.firstSound, choices, answer: answer.letter, word: wordNamed(answer.words[rng.nextInt(answer.words.length)]));
}

/// Waking windows can't go wrong. Among a few windows one slip is "helped";
/// among more than six, one is fine.
String castleResult(CastleRound r, int slips) => r.choices.length > 6 ? resultFor(slips, allowed: 1) : countingResult(slips);
