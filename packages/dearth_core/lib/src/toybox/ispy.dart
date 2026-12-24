import 'dart:math';

import 'package:meta/meta.dart';

import 'storytime.dart';
import 'words.dart';

// I Spy (SPEC FR-TOY-03, Appendix B: vocabulary, attention). Things stand
// about in one of Story Time's painted scenes, some of them half behind a
// bush or a rock, and the voice spies one: something yellow, something round,
// something that starts with B. The scene never has in itself what is asked
// for (nothing green on a meadow), so a finger on the grass is never right.
// Drawing lives in the app.

T _pick<T>(List<T> xs, Random rng) => xs[rng.nextInt(xs.length)];

/// What an I Spy clue is about (Appendix B: colors → shapes → letters).
enum SpyClue { color, shape, letter }

/// The clue, how many things are in the scene and how many of them are
/// partly hidden, per level.
const List<(SpyClue, int, int)> kSpyLevels = [(SpyClue.color, 6, 2), (SpyClue.color, 8, 4), (SpyClue.shape, 7, 3), (SpyClue.shape, 8, 4), (SpyClue.letter, 8, 4)];

/// The scenes I Spy is played in, with the colors and shapes each one has
/// itself, or that would be hard to see on it.
const Map<StoryScene, Set<String>> kSpyScenes = {
  StoryScene.day: {'green', 'blue'},
  StoryScene.sunset: {'green', 'orange', 'yellow'},
  StoryScene.night: {'green', 'blue', 'purple', 'black', 'white', 'star'},
  StoryScene.rain: {'green', 'blue'},
  StoryScene.beach: {'blue', 'yellow', 'brown'},
  StoryScene.sea: {'green', 'blue', 'yellow', 'brown', 'white', 'round'},
  StoryScene.snow: {'white'},
};

@immutable
class SpyRound {
  const SpyRound(this.clue, this.value, this.answer, this.things, {required this.scene, required this.hidden});
  final SpyClue clue;

  /// The color, shape or letter asked for.
  final String value;
  final PictureWord answer;

  /// Everything in the scene, [answer] among them; nothing else fits the clue.
  final List<PictureWord> things;
  final StoryScene scene;

  /// The [things] that are half behind something.
  final Set<PictureWord> hidden;
}

/// A round at [level]: never the thing or the scene of the round before.
SpyRound spyRound(int level, Random rng, {String? last, StoryScene? lastScene}) {
  final (clue, count, hidden) = kSpyLevels[(level - 1).clamp(0, kSpyLevels.length - 1)];
  final (value, answer, rest) = switch (clue) {
    SpyClue.color => _byColor(count, rng, last),
    SpyClue.shape => _byShape(count, rng, last),
    SpyClue.letter => _byLetter(count, rng, last),
  };
  final things = [answer, ...rest]..shuffle(rng);
  return SpyRound(
    clue,
    value,
    answer,
    things,
    scene: _pick([for (final MapEntry(key: scene, value: has) in kSpyScenes.entries) if (scene != lastScene && !has.contains(value)) scene], rng),
    hidden: ([...things]..shuffle(rng)).take(hidden).toSet(),
  );
}

(String, PictureWord, List<PictureWord>) _byColor(int count, Random rng, String? last) {
  final colored = [for (final w in kWords) if (w.color != null) w];
  final answer = _pick([for (final w in colored) if (w.word != last) w], rng);
  // One of each other color, so the scene is a rainbow.
  final colors = [for (final c in kSpyColors) if (c != answer.color) c]..shuffle(rng);
  return (answer.color!, answer, [for (final c in colors.take(count - 1)) _pick([for (final w in colored) if (w.color == c) w], rng)]);
}

(String, PictureWord, List<PictureWord>) _byShape(int count, Random rng, String? last) {
  final shaped = [for (final w in kWords) if (w.shape != null) w];
  final answer = _pick([for (final w in shaped) if (w.word != last) w], rng);
  final rest = [for (final w in shaped) if (w.shape != answer.shape) w]..shuffle(rng);
  return (answer.shape!, answer, rest.take(count - 1).toList());
}

(String, PictureWord, List<PictureWord>) _byLetter(int count, Random rng, String? last) {
  final (letter, answer) = _pick([for (final l in kLetterSounds) if (l.starts) for (final w in l.words) if (w != last) (l, wordNamed(w))], rng);
  // Words of other letters, one per letter, none that starts with this
  // one's letter or sound.
  final others = [for (final l in kLetterSounds) if (l.starts && !soundsClash(l.letter, letter.letter)) l]..shuffle(rng);
  final rest = <PictureWord>[];
  for (final l in others) {
    if (rest.length == count - 1) break;
    final w = wordNamed(_pick(l.words, rng));
    if (w.word[0].toUpperCase() != letter.letter) rest.add(w);
  }
  return (letter.letter, answer, rest);
}
