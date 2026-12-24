import 'dart:math';

import 'package:meta/meta.dart';

import 'games.dart';

// Rounds of the launch-set games (SPEC FR-TOY-02, Appendix B): what each
// level asks for, generated from a Random so a test can replay it. Drawing
// and touch live in the app; the rules live here.

int _step(List<int> ladder, int level) => ladder[(level - 1).clamp(0, ladder.length - 1)];

/// Not the same again: one of [from] at random that isn't in [seen], which it
/// joins. Once all of them have been, they start over, never with the last.
T freshPick<T>(List<T> from, List<T> seen, Random rng) {
  var fresh = [for (final x in from) if (!seen.contains(x)) x];
  if (fresh.isEmpty) {
    final last = seen.last;
    seen.clear();
    fresh = [for (final x in from) if (x != last) x];
    if (fresh.isEmpty) fresh = from;
  }
  final pick = fresh[rng.nextInt(fresh.length)];
  seen.add(pick);
  return pick;
}

/// How a round went, from the help it needed: none or a little is a win, more
/// is "helped" (the level stays), a lot is a miss (three in a row: easier).
String resultFor(int slips, {required int allowed}) => slips <= allowed ? GameResult.win : (slips <= allowed * 3 ? GameResult.helped : GameResult.miss);

// ─────────────────────────────── Memory Match ───────────────────────────────

/// Pairs per level: 2 → 12.
const List<int> kMemoryPairs = [2, 3, 4, 6, 8, 12];

const List<String> kMemoryFaces = ['🐶', '🐱', '🐰', '🦊', '🐻', '🐼', '🐸', '🐵', '🦁', '🐯', '🐮', '🐷', '🐔', '🐧', '🦄', '🐙'];

/// A shuffled deck: every face twice.
List<String> memoryDeck(int level, Random rng, {List<String> faces = kMemoryFaces}) {
  final pairs = _step(kMemoryPairs, level);
  final picks = ([...faces]..shuffle(rng)).take(pairs).toList();
  return [...picks, ...picks]..shuffle(rng);
}

/// A finished board: up to one wrong pair per pair is a win.
String memoryResult(int pairs, int mismatches) => resultFor(mismatches, allowed: pairs);

/// Family boards need a photo for every pair: whose faces (profile ids) make
/// this board, or none, and then it shows the animals. Family and animals take
/// turns, so she learns the animals' names too.
List<String> memoryFamily(int level, List<String> withPhotos, {required bool lastWasFamily}) =>
    !lastWasFamily && withPhotos.length >= _step(kMemoryPairs, level) ? withPhotos : const [];

/// The first two levels show every face for a moment before turning the
/// cards over: the youngest learn what they are looking for.
bool memoryPeek(int level) => level <= 2;

// ─────────────────────────────── Shape Sorter ───────────────────────────────

enum ToyShape { circle, square, triangle, star, heart, hexagon, oval, diamond }

/// Shapes per level: 2 → 8; the last level turns the holes.
const List<int> kShapeCounts = [2, 3, 4, 6, 8];

@immutable
class ShapeRound {
  const ShapeRound(this.shapes, {required this.rotated});

  /// In the order the holes sit on the board.
  final List<ToyShape> shapes;

  /// Holes turned at an angle: the shape has to be recognized, not matched.
  final bool rotated;
}

/// Shapes easy to take for one another: on one board only from level 4 on.
const List<Set<ToyShape>> kLookAlikeShapes = [
  {ToyShape.circle, ToyShape.oval},
  {ToyShape.square, ToyShape.diamond},
];

/// Any of the eight at every level, and not the shapes of the round before
/// ([last]) again, unless the board holds them all.
ShapeRound shapeRound(int level, Random rng, {List<ToyShape>? last}) {
  final n = _step(kShapeCounts, level);
  while (true) {
    final shapes = <ToyShape>[];
    for (final s in [...ToyShape.values]..shuffle(rng)) {
      if (level < 4 && kLookAlikeShapes.any((pair) => pair.contains(s) && shapes.any(pair.contains))) continue;
      if (shapes.length < n) shapes.add(s);
    }
    if (last != null && n < ToyShape.values.length && last.length == n && last.toSet().containsAll(shapes)) continue;
    return ShapeRound(shapes, rotated: level >= kShapeCounts.length);
  }
}

/// A full board: a wrong hole now and then (one per four shapes) is a win.
String shapeResult(int shapes, int slips) => resultFor(slips, allowed: (shapes / 4).ceil());

// ────────────────────────────── Counting Garden ─────────────────────────────

@immutable
class CountingRound {
  const CountingRound(this.count, this.choices, {required this.flash});
  final int count;

  /// The answers to pick from, including [count], in order.
  final List<int> choices;

  /// Subitizing: the flowers show for a moment only, so she sees "how many"
  /// without counting one by one.
  final bool flash;

  /// Eleven and up: a full ten-frame and some more.
  bool get teen => count > 10;
}

/// 1–3 with two answers, 1–5 and 1–10 with three, quick flashes of 1–6, then
/// the teens, 11–15. Never the same number ([last]) twice running.
CountingRound countingRound(int level, Random rng, {int? last}) {
  final (low, top, choices, flash) = switch (level) { 1 => (1, 3, 2, false), 2 => (1, 5, 3, false), 3 => (1, 10, 3, false), 4 => (1, 6, 3, true), _ => (11, 15, 3, false) };
  final counts = [for (var n = low; n <= top; n++) if (n != last) n];
  final count = counts[rng.nextInt(counts.length)];
  final others = [for (var n = low; n <= top; n++) if (n != count) n]
    // Near misses teach more than far ones.
    ..sort((a, b) => (a - count).abs().compareTo((b - count).abs()));
  final picks = [count, ...others.take(choices - 1)]..sort();
  return CountingRound(count, picks, flash: flash);
}

/// The numbers said when [count] flowers are counted together after a slip: one
/// by one, or for the teens "ten" for the full frame and on from there.
List<int> countTogether(int count) => [for (var n = count > 10 ? 10 : 1; n <= count; n++) n];

/// One answer to pick from a few, as in "How many?": right the first time is
/// a win, the second time "helped", later a miss. With only two [choices] a
/// guess is right half the time and the second pick is given away, so one
/// slip is already a miss: as "helped", 99 % of random tappers were off the
/// first level after 20 rounds (57 % now, 53 % with three answers).
String countingResult(int slips, {int choices = 3}) => switch (slips) { 0 => GameResult.win, 1 when choices != 2 => GameResult.helped, _ => GameResult.miss };

// ───────────────────────────── Feed the Monster ─────────────────────────────

@immutable
class Food {
  const Food(this.emoji, this.name, {required this.color, required this.round, required this.kind});
  final String emoji;
  final String name;
  final String color;
  final bool round;

  /// fruit, vegetable or treat
  final String kind;

  @override
  String toString() => emoji;
}

const List<Food> kFoods = [
  Food('🍎', 'apple', color: 'red', round: true, kind: 'fruit'),
  Food('🍓', 'strawberry', color: 'red', round: false, kind: 'fruit'),
  Food('🍒', 'cherries', color: 'red', round: true, kind: 'fruit'),
  Food('🍅', 'tomato', color: 'red', round: true, kind: 'vegetable'),
  Food('🌶️', 'pepper', color: 'red', round: false, kind: 'vegetable'),
  Food('🍌', 'banana', color: 'yellow', round: false, kind: 'fruit'),
  Food('🍋', 'lemon', color: 'yellow', round: true, kind: 'fruit'),
  Food('🌽', 'corn', color: 'yellow', round: false, kind: 'vegetable'),
  Food('🍐', 'pear', color: 'green', round: false, kind: 'fruit'),
  Food('🥝', 'kiwi', color: 'green', round: true, kind: 'fruit'),
  Food('🥦', 'broccoli', color: 'green', round: false, kind: 'vegetable'),
  Food('🥒', 'cucumber', color: 'green', round: false, kind: 'vegetable'),
  Food('🍇', 'grapes', color: 'purple', round: false, kind: 'fruit'),
  Food('🍆', 'eggplant', color: 'purple', round: false, kind: 'vegetable'),
  Food('🍊', 'orange', color: 'orange', round: true, kind: 'fruit'),
  Food('🥕', 'carrot', color: 'orange', round: false, kind: 'vegetable'),
  Food('🍩', 'donut', color: 'pink', round: true, kind: 'treat'),
  Food('🧁', 'cupcake', color: 'pink', round: false, kind: 'treat'),
  Food('🍪', 'cookie', color: 'brown', round: true, kind: 'treat'),
];

/// What the monster eats today: one attribute, or two that must both hold.
@immutable
class MonsterRule {
  const MonsterRule({this.color, this.round, this.kind});
  final String? color;
  final bool? round;
  final String? kind;

  bool accepts(Food f) => (color == null || f.color == color) && (round == null || f.round == round) && (kind == null || f.kind == kind);

  /// "red", "round", "fruit", "red and round".
  String get words => [?color, if (round == true) 'round', ?kind].join(' and ');

  @override
  String toString() => words;
}

@immutable
class MonsterRound {
  const MonsterRound(this.rule, this.tray);
  final MonsterRule rule;

  /// Some it eats, some it doesn't, shuffled.
  final List<Food> tray;
  int get toEat => tray.where(rule.accepts).length;
}

/// Foods some call round and some don't: never on the tray when the monster
/// wants round ones.
const Set<String> kRoundOrNot = {'grapes'};

/// One color among two, then among more, then a shape or a kind, then two
/// attributes at once ("red AND round", with decoys that are only one). Always
/// two foods or more to find, and never the rule of the round before ([last]).
MonsterRound monsterRound(int level, Random rng, {MonsterRule? last}) {
  MonsterRule pick() {
    final f = kFoods[rng.nextInt(kFoods.length)];
    return switch (level) {
      1 || 2 => MonsterRule(color: f.color),
      3 => rng.nextBool() ? MonsterRule(kind: f.kind) : const MonsterRule(round: true),
      _ => rng.nextBool() ? MonsterRule(color: f.color, round: true) : MonsterRule(color: f.color, kind: f.kind),
    };
  }

  var rule = pick();
  while (kFoods.where(rule.accepts).length < 2 || rule.words == last?.words) {
    rule = pick();
  }
  final size = switch (level) { 1 => 4, 2 || 3 => 6, _ => 8 };
  final yes = [...kFoods.where(rule.accepts)]..shuffle(rng);
  // Level 1: just one other color, so the choice is plain.
  final other = level == 1 ? _otherColor(rule.color!, rng.nextInt(1 << 20)) : null;
  final no = [...kFoods.where((f) => !rule.accepts(f) && (other == null || f.color == other) && !(rule.round == true && kRoundOrNot.contains(f.name)))]..shuffle(rng);
  if (level >= 4) {
    // Decoys that match one of the two attributes teach the "and".
    no.sort((a, b) => _partial(rule, b).compareTo(_partial(rule, a)));
  }
  final eat = yes.take(min(yes.length, max(1, size ~/ 2))).toList();
  final tray = [...eat, ...no.take(size - eat.length)]..shuffle(rng);
  return MonsterRound(rule, tray);
}

String _otherColor(String color, int seed) {
  const plain = ['red', 'yellow', 'green', 'orange', 'purple'];
  final others = [for (final c in plain) if (c != color) c];
  return others[seed % others.length];
}

int _partial(MonsterRule r, Food f) =>
    (r.color != null && f.color == r.color ? 1 : 0) + (r.round != null && f.round == r.round ? 1 : 0) + (r.kind != null && f.kind == r.kind ? 1 : 0);

/// Every rule [monsterRound] can pick, in a fixed order: the monster says
/// each one aloud, so each needs a voice line.
final List<MonsterRule> kMonsterRules = () {
  final rules = <String, MonsterRule>{};
  for (final f in kFoods) {
    for (final r in [MonsterRule(color: f.color), MonsterRule(kind: f.kind), const MonsterRule(round: true), MonsterRule(color: f.color, round: true), MonsterRule(color: f.color, kind: f.kind)]) {
      // As in monsterRound: a rule needs two foods that fit.
      if (kFoods.where(r.accepts).length >= 2) rules[r.words] = r;
    }
  }
  return rules.values.toList();
}();

/// A fed monster: one food it wouldn't eat is still a win.
String monsterResult(int slips) => resultFor(slips, allowed: 1);

// ─────────────────────────────────── Jigsaw ─────────────────────────────────

/// Pieces per level: 2 → 24.
const List<int> kJigsawPieces = [2, 4, 6, 9, 12, 16, 24];

/// Rows and columns for a level, the long side along the picture's.
({int rows, int cols}) jigsawGrid(int level, {bool landscape = true}) {
  final (a, b) = switch (_step(kJigsawPieces, level)) { 2 => (1, 2), 4 => (2, 2), 6 => (2, 3), 9 => (3, 3), 12 => (3, 4), 16 => (4, 4), _ => (4, 6) };
  return landscape ? (rows: a, cols: b) : (rows: b, cols: a);
}

/// Which way each inner edge's tab points: +1 out of the left/top piece, −1
/// into it. `right[r][c]` is the edge right of piece (r, c); `down[r][c]` the
/// edge below it.
({List<List<int>> right, List<List<int>> down}) jigsawTabs(int rows, int cols, Random rng) => (
      right: [for (var r = 0; r < rows; r++) [for (var c = 0; c < cols - 1; c++) rng.nextBool() ? 1 : -1]],
      down: [for (var r = 0; r < rows - 1; r++) [for (var c = 0; c < cols; c++) rng.nextBool() ? 1 : -1]],
    );

/// A finished picture: a piece tried in the wrong spot now and then (one in
/// three) is a win.
String jigsawResult(int pieces, int slips) => resultFor(slips, allowed: max(1, pieces ~/ 3));

// ─────────────────────────────── Magic Coloring ─────────────────────────────

/// Regions per picture by level, inclusive: 4 big ones → 30 small ones.
const List<(int, int)> kColoringBands = [(3, 5), (6, 9), (10, 15), (16, 23), (24, 34)];

/// Whether a picture of [regions] suits [level].
bool coloringFits(int regions, int level) {
  final (lo, hi) = kColoringBands[(level - 1).clamp(0, kColoringBands.length - 1)];
  return regions >= lo && regions <= hi;
}

// ──────────────────────────────── Paint Studio ──────────────────────────────

/// What Paint Studio offers at a level (Appendix B: tools unlock with play,
/// stamps → layers → symmetry). Brushes, colors, papers and undo are there
/// from the start.
@immutable
class PaintKit {
  const PaintKit({required this.stamps, required this.scenes, required this.mirror});

  /// Picture stamps, which sit on top of the paint.
  final bool stamps;

  /// Painted backgrounds under the paint (a meadow, the sea, space).
  final bool scenes;

  /// Symmetry: every stroke is mirrored across the middle.
  final bool mirror;
}

PaintKit paintKit(int level) => PaintKit(stamps: level >= 2, scenes: level >= 2, mirror: level >= 3);

// ──────────────────────────────── Bubble Pop ────────────────────────────────

@immutable
class BubbleRound {
  const BubbleRound({required this.riseSeconds, required this.colorCall, required this.targets});

  /// Seconds a bubble takes to cross the screen.
  final double riseSeconds;

  /// "Pop the blue ones!": only bubbles of one color count.
  final bool colorCall;

  /// Pops that finish a round.
  final int targets;
}

/// Which of [colors] to call: any but the one called [last].
int bubbleCall(int colors, Random rng, {int? last}) {
  final others = [for (var i = 0; i < colors; i++) if (i != last) i];
  return others[rng.nextInt(others.length)];
}

BubbleRound bubbleRound(int level) => switch (level) {
      1 => const BubbleRound(riseSeconds: 9, colorCall: false, targets: 12),
      2 => const BubbleRound(riseSeconds: 6, colorCall: false, targets: 15),
      3 => const BubbleRound(riseSeconds: 7, colorCall: true, targets: 8),
      _ => const BubbleRound(riseSeconds: 5, colorCall: true, targets: 10),
    };

// ─────────────────────────────── Animal Farm ────────────────────────────────

@immutable
class FarmAnimal {
  const FarmAnimal(this.id, this.name, this.emoji, this.says);
  final String id;
  final String name;
  final String emoji;

  /// Written the way a book spells it: "Moo!"
  final String says;
}

/// Each [FarmAnimal.id] names its recording (tool/sounds/animals.py). Whole
/// animals where there is an emoji for one: a head beside a sheep looks lost.
const List<FarmAnimal> kFarmAnimals = [
  FarmAnimal('cow', 'Cow', '🐄', 'Moo!'),
  FarmAnimal('pig', 'Pig', '🐖', 'Oink oink!'),
  FarmAnimal('sheep', 'Sheep', '🐑', 'Baa!'),
  FarmAnimal('rooster', 'Rooster', '🐓', 'Cock-a-doodle-doo!'),
  FarmAnimal('chicken', 'Chicken', '🐔', 'Cluck cluck!'),
  FarmAnimal('horse', 'Horse', '🐎', 'Neigh!'),
  FarmAnimal('dog', 'Dog', '🐕', 'Woof woof!'),
  FarmAnimal('cat', 'Cat', '🐈', 'Meow!'),
  FarmAnimal('frog', 'Frog', '🐸', 'Ribbit!'),
  FarmAnimal('owl', 'Owl', '🦉', 'Hoo hoo!'),
];

@immutable
class FarmRound {
  const FarmRound(this.animals, this.find, {this.bySound = false});
  final List<FarmAnimal> animals;

  /// "Where's the cow?" — null in free play.
  final FarmAnimal? find;

  /// "Who says this?": asked by its sound, not its name.
  final bool bySound;
}

/// Free play with six animals, then "where's the cow?" among three, then "who
/// says this?" among six. Never the same animal ([last], its id) twice running.
FarmRound farmRound(int level, Random rng, {String? last}) {
  final animals = ([...kFarmAnimals]..shuffle(rng)).take(level == 2 ? 3 : 6).toList();
  if (level == 1) return FarmRound(animals, null);
  final others = [for (final a in animals) if (a.id != last) a];
  return FarmRound(animals, others[rng.nextInt(others.length)], bySound: level >= 3);
}

// ──────────────────────────── Xylophone & Drums ─────────────────────────────

/// The xylophone's eight bars: C major pentatonic, so any tune sounds good.
const List<int> kXylophoneMidi = [60, 62, 64, 67, 69, 72, 74, 76];

/// "Echo my rhythm": bars to play back, by index. Free play (level 1) has
/// none; then two neighbors, three notes on three neighbors, five on five.
List<int> echoPattern(int level, Random rng) {
  final n = switch (level) { 1 => 0, 2 => 2, 3 => 3, _ => 5 };
  if (n == 0) return const [];
  final low = rng.nextInt(kXylophoneMidi.length - n + 1);
  if (n == 2) return rng.nextBool() ? [low, low + 1] : [low + 1, low];
  final out = <int>[];
  while (out.length < n) {
    final bar = low + rng.nextInt(n);
    // Repeats are fine, three in a row isn't a tune.
    if (out.length >= 2 && out[out.length - 1] == bar && out[out.length - 2] == bar) continue;
    out.add(bar);
  }
  // Nor is one note all the way.
  return out.toSet().length == 1 ? echoPattern(level, rng) : out;
}

/// A song she knows, as bars to follow one by one as they light up.
@immutable
class BarSong {
  const BarSong(this.id, this.title, this.emoji, this.bars);
  final String id;
  final String title;
  final String emoji;
  final List<int> bars;
}

/// Traditional tunes that need no note the eight bars lack.
const List<BarSong> kBarSongs = [
  BarSong('mary', 'Mary Had a Little Lamb', '🐑', [
    2, 1, 0, 1, 2, 2, 2, 1, 1, 1, 2, 3, 3, // Mary had a little lamb, little lamb, little lamb
    2, 1, 0, 1, 2, 2, 2, 2, 1, 1, 2, 1, 0, // …its fleece was white as snow
  ]),
  BarSong('macdonald', 'Old MacDonald', '🐄', [
    5, 5, 5, 3, 4, 4, 3, 7, 7, 6, 6, 5, // Old MacDonald had a farm, E-I-E-I-O
    3, 5, 5, 5, 3, 4, 4, 3, 7, 7, 6, 6, 5, // And on that farm he had a cow, E-I-E-I-O
  ]),
];
