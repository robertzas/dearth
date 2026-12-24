import 'dart:math';

import 'package:meta/meta.dart';

import 'games.dart';
import 'rounds.dart';
import 'words.dart';

// Rounds of the Toybox expansion set (SPEC FR-TOY-03, Appendix B, M4), made
// from a Random so a test can replay them. Drawing and touch live in the
// app; the rules live here. Every picture is an Emoji 12 glyph: the kitchen
// frame (Android 10) draws nothing newer.

T _pick<T>(List<T> xs, Random rng) => xs[rng.nextInt(xs.length)];

// ─────────────────────────────────── Patterns ───────────────────────────────

/// Pictures a pattern is made of: each round draws one set. The row is read
/// aloud, so each has a word clip.
const List<List<String>> kPatternSets = [
  ['🍎', '🍌', '🍇'],
  ['🐶', '🐱', '🐰'],
  ['⭐', '❤️', '🌙'],
  ['🌸', '🍃', '🌞'],
  ['🚗', '🚂', '✈️'],
  ['🐟', '🐙', '🐢'],
];

@immutable
class PatternRound {
  const PatternRound(this.shown, this.answer, this.choices, {required this.set, required this.hole, this.towers = false});

  /// The pattern without the one asked for. For [towers], each entry is a
  /// stack: its picture repeated.
  final List<String> shown;
  final String answer;
  final List<String> choices;

  /// Which of [kPatternSets] it is made of.
  final int set;

  /// Where in the row the answer goes: at its end, or in a [gap].
  final int hole;

  /// Growing patterns: stacks of one picture, one taller each step.
  final bool towers;

  /// The empty place is in the middle of the row.
  bool get gap => hole < shown.length;
}

/// AB, then AAB, then ABC, then one missing from the middle, then a growing
/// tower (1, 2, 3, … what's next?). Never the pictures of [lastSet] again.
PatternRound patternRound(int level, Random rng, {int? lastSet}) {
  final s = _pick([for (var i = 0; i < kPatternSets.length; i++) if (i != lastSet) i], rng);
  final set = [...kPatternSets[s]]..shuffle(rng);
  if (level >= 5) {
    final p = set.first;
    final start = 1 + rng.nextInt(2);
    final shown = [for (var n = start; n < start + 3; n++) p * n];
    final answer = p * (start + 3);
    final choices = [p * (start + 2), answer, p * (start + 4)]..shuffle(rng);
    return PatternRound(shown, answer, choices, set: s, hole: shown.length, towers: true);
  }
  final [a, b, c] = set;
  final unit = switch (level) {
    1 => [a, b],
    2 => rng.nextBool() ? [a, a, b] : [a, b, b],
    3 => [a, b, c],
    _ => _pick([[a, a, b], [a, b, b], [a, b, c]], rng),
  };
  // Two whole repeats and a bit, so the rule shows.
  final length = unit.length * 2 + rng.nextInt(unit.length);
  final row = [for (var i = 0; i <= length; i++) unit[i % unit.length]];
  // A gap comes after one whole repeat, with something to its right.
  final hole = level >= 4 ? unit.length + rng.nextInt(length - unit.length) : length;
  final choices = {...unit}.toList()..shuffle(rng);
  return PatternRound([...row]..removeAt(hole), row[hole], choices, set: s, hole: hole);
}

// ──────────────────────────────── Odd One Out ───────────────────────────────

/// Groups for the category and "what it's for" levels. No picture is in two
/// groups of the same level.
const Map<String, List<String>> kKinds = {
  'animals': ['🐶', '🐱', '🐰', '🐮', '🐷', '🐸', '🦁', '🐵'],
  'fruit': ['🍎', '🍌', '🍇', '🍓', '🍊', '🍐'],
  'vehicles': ['🚗', '🚌', '🚂', '🚲', '🚜', '🚒'],
  'clothes': ['👕', '👖', '👗', '🧦', '👟', '🧥'],
};

const Map<String, List<String>> kUses = {
  'flies': ['🐦', '✈️', '🦋', '🚁', '🎈'],
  'hats': ['🧢', '👒', '🎩', '👑', '⛑️'],
  'music': ['🥁', '🎺', '🎸', '🎻', '🎹'],
  'water': ['🐟', '🐳', '⛵', '🐙', '🦀'],
  'warm': ['🧤', '🧣', '🔥', '🧥', '☕'],
};

/// What the pictures of [kUses] are, where that could be another answer: "a
/// plane isn't an animal" is as good as "a fish doesn't fly".
const Map<String, String> kUseKinds = {
  '🐦': 'animal', '🦋': 'animal', '🐟': 'animal', '🐳': 'animal', '🐙': 'animal', '🦀': 'animal',
  '✈️': 'vehicle', '🚁': 'vehicle', '⛵': 'vehicle',
  '🧢': 'clothes', '👒': 'clothes', '🎩': 'clothes', '👑': 'clothes', '⛑️': 'clothes', '🧤': 'clothes', '🧣': 'clothes', '🧥': 'clothes',
  '🥁': 'instrument', '🎺': 'instrument', '🎸': 'instrument', '🎻': 'instrument', '🎹': 'instrument',
};

final Map<String, String> _kindOf = {for (final f in kFoods) f.emoji: f.kind, ...kUseKinds};

/// Whether one of [three] is odd too, by what it is: the other two and [other]
/// are of one kind and it isn't. A child who picks it is right, so such a
/// round is never dealt.
bool _secondOdd(List<OddItem> three, OddItem other) {
  for (final x in three) {
    final rest = {for (final i in [...three, other]) if (!identical(i, x)) _kindOf[i.emoji]};
    if (rest.length == 1 && rest.single != null && _kindOf[x.emoji] != rest.single) return true;
  }
  return false;
}

/// One picture in an odd-one-out row: an emoji, or a painted [shape].
@immutable
class OddItem {
  const OddItem({this.emoji, this.shape, this.color = 0});
  final String? emoji;
  final ToyShape? shape;

  /// For shapes: an index into the app's shape colors.
  final int color;
}

@immutable
class OddRound {
  const OddRound(this.items, this.odd, this.rule);
  final List<OddItem> items;

  /// The index of the one that doesn't belong.
  final int odd;

  /// color, shape, kind or use.
  final String rule;
}

/// Four in a row, one different: by color, then shape, then kind (an apple
/// among animals), then what things are for (a drum among things that fly).
/// Only ever one answer: a row where another picture is the only one of its
/// kind is drawn again.
OddRound oddOneOut(int level, Random rng) {
  while (true) {
    final (three, other, rule) = _oddRow(level, rng);
    if (_secondOdd(three, other)) continue;
    final odd = rng.nextInt(4);
    return OddRound([...three.take(odd), other, ...three.skip(odd)], odd, rule);
  }
}

(List<OddItem>, OddItem, String) _oddRow(int level, Random rng) {
  List<OddItem> three;
  OddItem other;
  final String rule;
  switch (level) {
    case 1:
      rule = 'color';
      final byColor = <String, List<Food>>{};
      for (final f in kFoods) {
        (byColor[f.color] ??= []).add(f);
      }
      final colors = [for (final e in byColor.entries) if (e.value.length >= 3) e.key];
      final c = _pick(colors, rng);
      three = [for (final f in ([...byColor[c]!]..shuffle(rng)).take(3)) OddItem(emoji: f.emoji)];
      other = OddItem(emoji: _pick([for (final f in kFoods) if (f.color != c) f], rng).emoji);
    case 2:
      rule = 'shape';
      final shapes = [...ToyShape.values.take(6)]..shuffle(rng);
      final colors = [0, 1, 2, 3, 4, 5]..shuffle(rng);
      three = [for (var i = 0; i < 3; i++) OddItem(shape: shapes[0], color: colors[i])];
      other = OddItem(shape: shapes[1], color: colors[3]);
    default:
      rule = level == 3 ? 'kind' : 'use';
      final groups = level == 3 ? kKinds : kUses;
      final keys = groups.keys.toList()..shuffle(rng);
      three = [for (final e in ([...groups[keys[0]]!]..shuffle(rng)).take(3)) OddItem(emoji: e)];
      other = OddItem(emoji: _pick(groups[keys[1]]!, rng));
  }
  return (three, other, rule);
}

// ──────────────────────────────── Shadow Match ──────────────────────────────

/// Pictures with outlines worth recognizing, by family: the later levels
/// draw all of a round's pictures from one family, so the shadows look
/// alike.
const Map<String, List<String>> kShadowFamilies = {
  'animals': ['🐘', '🦒', '🐢', '🐇', '🦆', '🐌', '🐎', '🐓', '🦕', '🐿️'],
  'things': ['🚲', '🎸', '☂️', '🔑', '✂️', '🏠', '⏰', '🎈'],
  'food': ['🍌', '🍐', '🍕', '🥕', '🍉', '🥨', '🍦', '🥦'],
};

/// Shadows per level: 2 → 6, then four that are turned.
const List<int> kShadowCounts = [2, 3, 4, 6, 4];

@immutable
class ShadowRound {
  const ShadowRound(this.pictures, this.shadows, this.turns);

  /// To drag, in the tray's order.
  final List<String> pictures;

  /// The same pictures as shadows, in the board's order.
  final List<String> shadows;

  /// How far each of [shadows] is turned, in radians: 0 until the top level.
  final List<double> turns;
}

ShadowRound shadowRound(int level, Random rng) {
  final n = kShadowCounts[(level - 1).clamp(0, kShadowCounts.length - 1)];
  final List<String> pool;
  if (level <= 2) {
    // Mixed families: shadows that differ a lot.
    pool = [for (final f in kShadowFamilies.values) ...f]..shuffle(rng);
  } else {
    pool = [..._pick(kShadowFamilies.values.toList(), rng)]..shuffle(rng);
  }
  final pictures = pool.take(n).toList();
  // An eighth to a quarter of a turn, either way: clearly turned, and never
  // quite upside down.
  double turn() => (rng.nextBool() ? 1 : -1) * pi / 4 * (1 + rng.nextDouble());
  return ShadowRound(pictures, [...pictures]..shuffle(rng), [for (var i = 0; i < n; i++) level >= 5 ? turn() : 0]);
}

// ───────────────────────────────── Size Order ───────────────────────────────

/// Sizes in a row per level: 3 → 6.
const List<int> kSizeCounts = [3, 4, 5, 6];

const List<String> kSizePictures = ['🐻', '🐟', '🌳', '🍎', '🚂', '🏠', '⭐', '🐘', '🎁', '🌷'];

@immutable
class SizeRound {
  const SizeRound(this.emoji, this.scales, {this.biggestFirst = false});
  final String emoji;

  /// Each one's size (0…1 of the biggest), in the order they're laid out.
  final List<double> scales;

  /// From big to small, instead of small to big.
  final bool biggestFirst;

  /// Their indices in the order to tap them in.
  List<int> get order => [for (var i = 0; i < scales.length; i++) i]..sort((a, b) => biggestFirst ? scales[b].compareTo(scales[a]) : scales[a].compareTo(scales[b]));
}

/// The same picture in [n] sizes, shuffled. Sizes step evenly from 35% to
/// 100%, so neighbours always differ enough to see. From level 3 the way
/// round changes each time: biggest first, unless [last] was. Never the
/// picture of [last] again.
SizeRound sizeRound(int level, Random rng, {SizeRound? last}) {
  final n = kSizeCounts[(level - 1).clamp(0, kSizeCounts.length - 1)];
  final sorted = [for (var i = 0; i < n; i++) 0.35 + 0.65 * i / (n - 1)];
  var scales = [...sorted]..shuffle(rng);
  // Already in order (or backwards) would be no puzzle at all.
  while (scales.join() == sorted.join() || scales.join() == sorted.reversed.join()) {
    scales = [...sorted]..shuffle(rng);
  }
  final picture = _pick([for (final p in kSizePictures) if (p != last?.emoji) p], rng);
  return SizeRound(picture, scales, biggestFirst: level >= 3 && !(last?.biggestFirst ?? false));
}

// ─────────────────────────────── Picture Sudoku ─────────────────────────────

const List<String> kSudokuFruit = ['🍎', '🍌', '🍇', '🍊'];

/// What the boards are made of, a different set each round: four pictures
/// told apart by color as well as shape, each with a word clip.
const List<List<String>> kSudokuSets = [
  kSudokuFruit,
  ['🐶', '🐷', '🐸', '🐥'],
  ['🚗', '🚂', '✈️', '🚌'],
];

/// Empty squares per level: 1 → 6.
const List<int> kSudokuBlanks = [1, 2, 3, 4, 5, 6];

@immutable
class SudokuRound {
  const SudokuRound(this.solution, this.blanks, this.set);

  /// Which of [kSudokuSets] the board is made of.
  final int set;
  List<String> get pictures => kSudokuSets[set];

  /// 4 × 4, row by row: an index into [pictures]. Every row, column and
  /// 2 × 2 box holds each picture once.
  final List<int> solution;

  /// The squares to fill (indices into [solution]).
  final Set<int> blanks;

  /// Why [picture] can't go in [cell]: the square in its row, else its 2 × 2
  /// box, else its column, that has it already. Null when it is under a
  /// square still [open], where she can't see it.
  int? clash(int cell, int picture, Set<int> open) {
    final r = cell ~/ 4, c = cell % 4;
    for (final i in [
      for (var k = 0; k < 4; k++) r * 4 + k,
      for (var k = 0; k < 4; k++) ((r ~/ 2) * 2 + k ~/ 2) * 4 + (c ~/ 2) * 2 + k % 2,
      for (var k = 0; k < 4; k++) k * 4 + c,
    ]) {
      if (i != cell && solution[i] == picture && !open.contains(i)) return i;
    }
    return null;
  }
}

bool sudokuValid(List<int> g) {
  bool distinct(Iterable<int> cells) => cells.map((i) => g[i]).toSet().length == 4;
  for (var k = 0; k < 4; k++) {
    if (!distinct([for (var c = 0; c < 4; c++) k * 4 + c])) return false;
    if (!distinct([for (var r = 0; r < 4; r++) r * 4 + k])) return false;
    final r0 = (k ~/ 2) * 2, c0 = (k % 2) * 2;
    if (!distinct([r0 * 4 + c0, r0 * 4 + c0 + 1, (r0 + 1) * 4 + c0, (r0 + 1) * 4 + c0 + 1])) return false;
  }
  return true;
}

/// How many ways [g] (−1 for empty) can be finished, stopping at [limit].
int sudokuSolutions(List<int> g, {int limit = 2}) {
  final i = g.indexOf(-1);
  if (i < 0) return sudokuValid(g) ? 1 : 0;
  final r = i ~/ 4, c = i % 4;
  var count = 0;
  for (var v = 0; v < 4 && count < limit; v++) {
    final clash = [
      for (var k = 0; k < 4; k++) g[r * 4 + k],
      for (var k = 0; k < 4; k++) g[k * 4 + c],
      for (final (dr, dc) in const [(0, 0), (0, 1), (1, 0), (1, 1)]) g[((r ~/ 2) * 2 + dr) * 4 + (c ~/ 2) * 2 + dc],
    ].contains(v);
    if (clash) continue;
    g[i] = v;
    count += sudokuSolutions(g, limit: limit - count);
    g[i] = -1;
  }
  return count;
}

/// A shuffled valid grid with blanks that leave exactly one answer, never of
/// the pictures of [lastSet] again.
SudokuRound sudokuRound(int level, Random rng, {int? lastSet}) {
  // A valid grid, then shuffles that keep it valid: fruit, rows in a band,
  // bands, columns in a stack, stacks, and a turn across the diagonal.
  var g = [0, 1, 2, 3, 2, 3, 0, 1, 1, 0, 3, 2, 3, 2, 1, 0];
  final fruit = [0, 1, 2, 3]..shuffle(rng);
  g = [for (final v in g) fruit[v]];
  List<int> rows(List<int> order) => [for (final r in order) ...g.sublist(r * 4, r * 4 + 4)];
  List<int> cols(List<int> order) => [for (var r = 0; r < 4; r++) for (final c in order) g[r * 4 + c]];
  List<int> perm() {
    final a = rng.nextBool() ? [0, 1] : [1, 0], b = rng.nextBool() ? [2, 3] : [3, 2];
    return rng.nextBool() ? [...a, ...b] : [...b, ...a];
  }

  g = rows(perm());
  g = cols(perm());
  if (rng.nextBool()) g = [for (var r = 0; r < 4; r++) for (var c = 0; c < 4; c++) g[c * 4 + r]];
  final want = kSudokuBlanks[(level - 1).clamp(0, kSudokuBlanks.length - 1)];
  final cells = [for (var i = 0; i < 16; i++) i]..shuffle(rng);
  final blanks = <int>{};
  final work = [...g];
  for (final i in cells) {
    if (blanks.length == want) break;
    work[i] = -1;
    if (sudokuSolutions([...work]) == 1) {
      blanks.add(i);
    } else {
      work[i] = g[i];
    }
  }
  return SudokuRound(g, blanks, _pick([for (var i = 0; i < kSudokuSets.length; i++) if (i != lastSet) i], rng));
}

// ───────────────────────────── Spot the Difference ──────────────────────────

/// One picture in a scene, at fractions of the picture (0…1).
@immutable
class ScenePart {
  const ScenePart(this.emoji, this.x, this.y, this.size, {this.flipped = false});
  final String emoji;
  final double x, y;

  /// Fraction of the picture's height.
  final double size;
  final bool flipped;

  ScenePart copyWith({String? emoji, double? x, double? y, double? size, bool? flipped}) =>
      ScenePart(emoji ?? this.emoji, x ?? this.x, y ?? this.y, size ?? this.size, flipped: flipped ?? this.flipped);
}

/// Scenes to play with: a backdrop and what can stand in it.
const Map<String, List<String>> kSceneKits = {
  'park': ['🌳', '🌷', '🐿️', '🦆', '⚽', '🪁', '🐕', '🌻', '🍄', '🐦', '🦋', '🌲'],
  'sea': ['🐟', '🐠', '🐙', '🦀', '🐚', '⭐', '🐳', '⛵', '🦈', '🐬', '🦑', '🌊'],
  'farm': ['🐄', '🐖', '🐑', '🐓', '🚜', '🌾', '🐴', '🥕', '🐐', '🐔', '🌽', '🐶'],
  'space': ['🚀', '🌙', '⭐', '🪐', '👽', '🛸', '☄️', '🌍', '🛰️', '🌟', '🌕', '🔭'],
};

/// Scene pictures with a clear left and right: only these may differ by being
/// turned around. Mirrored, a star or the moon looks the same (3–7 % of its
/// pixels change), a tree, a crab or a flower nearly so.
const Set<String> kTurnable = {
  '🐿️', '🦆', '🪁', '🐕', '🐦', //
  '🐟', '🐠', '🐚', '🐳', '🦈', '🐬', '🦑', '🌊',
  '🐄', '🐖', '🐑', '🐓', '🚜', '🌾', '🐴', '🥕', '🐐', '🐔', '🌽',
  '🚀', '🌙', '🪐', '🛸', '☄️', '🛰️', '🔭',
};

/// Differences per level: 3 → 7; later ones get subtle (a turned picture,
/// a smaller one, one moved a little).
const List<int> kDifferenceCounts = [3, 4, 5, 6, 7];

@immutable
class DifferenceRound {
  const DifferenceRound(this.kit, this.left, this.right, this.spots);
  final String kit;
  final List<ScenePart> left, right;

  /// Where the differences are (fractions), as (x, y, radius).
  final List<(double, double, double)> spots;
}

DifferenceRound differenceRound(int level, Random rng) {
  final kitName = _pick(kSceneKits.keys.toList(), rng);
  final kit = [...kSceneKits[kitName]!]..shuffle(rng);
  final n = kDifferenceCounts[(level - 1).clamp(0, kDifferenceCounts.length - 1)];
  // A loose grid with jitter keeps parts apart: no difference hides another.
  const cols = 4, rows = 3;
  final cells = [for (var i = 0; i < cols * rows; i++) i]..shuffle(rng);
  final count = min(kit.length, 7 + n);
  final left = [
    for (var k = 0; k < count; k++)
      ScenePart(
        kit[k],
        (cells[k] % cols + 0.5 + (rng.nextDouble() - 0.5) * 0.35) / cols,
        (cells[k] ~/ cols + 0.5 + (rng.nextDouble() - 0.5) * 0.3) / rows,
        0.14 + rng.nextDouble() * 0.06,
        flipped: rng.nextBool(),
      ),
  ];
  final right = [...left];
  final spots = <(double, double, double)>[];
  final changed = ([for (var k = 0; k < count; k++) k]..shuffle(rng)).take(n).toList();
  final spare = kit.skip(count).toList();
  final subtle = level >= 4;
  for (final (j, k) in changed.indexed) {
    final p = left[k];
    // Early levels: things missing or swapped. Later: subtler changes too.
    final kinds = subtle ? ['missing', 'swap', if (kTurnable.contains(p.emoji)) 'flip', 'size', 'move'] : const ['missing', 'swap', 'missing'];
    final kind = kinds[(j + rng.nextInt(kinds.length)) % kinds.length];
    switch (kind) {
      case 'missing':
        right[k] = p.copyWith(size: 0);
      case 'swap':
        right[k] = p.copyWith(emoji: spare.isNotEmpty ? spare.removeAt(0) : kit[(kit.indexOf(p.emoji) + 1) % kit.length]);
      case 'flip':
        right[k] = p.copyWith(flipped: !p.flipped);
      case 'size':
        right[k] = p.copyWith(size: p.size * 0.6);
      default:
        right[k] = p.copyWith(y: (p.y + (p.y < 0.5 ? 0.12 : -0.12)).clamp(0.08, 0.92));
    }
    spots.add((p.x, (p.y + right[k].y) / 2, max(p.size, 0.12) * 0.75 + (p.y - right[k].y).abs() / 2));
  }
  return DifferenceRound(kitName, left, right, spots);
}

// ───────────────────────────── Sequencing Stories ───────────────────────────

/// Little stories in pictures, first to last.
const List<List<String>> kStories = [
  ['🥚', '🐣', '🐥'],
  ['🌱', '🌿', '🌷'],
  ['☁️', '🌧️', '🌈'],
  ['❄️', '⛄', '💧'],
  ['🌅', '☀️', '🌙'],
  ['🥚', '🐣', '🐥', '🐔'],
  ['🌱', '🌿', '🌳', '🍎'],
  ['👶', '🧒', '🧑', '👴'],
  ['🌑', '🌓', '🌕'],
  ['🍞', '🥪', '😋'],
  ['🎂', '🕯️', '🎉'],
  ['🌱', '🌿', '🌷', '🐝', '🍯'],
  ['👶', '🧒', '🧑', '👨', '👴'],
  ['🌅', '🌞', '🌇', '🌙', '🌟'],
  ['🌱', '🌽', '🔥', '🍿'],
  ['🥚', '🐛', '🍃', '🦋'],
  ['🐄', '🥛', '🍦', '😋'],
  ['🍽️', '🛁', '📖', '😴'],
  ['😴', '⏰', '🧦', '👟', '🚌'],
  ['🧳', '🚗', '✈️', '🏖️', '🐚'],
  ['☁️', '❄️', '⛄', '☀️', '💧'],
  ['🥚', '🥣', '🎂', '🕯️', '🎉'],
];

/// Each of [kStories] told in one breath, said as the finished story plays
/// back (same order).
const List<String> kStoryTellings = [
  'First an egg. It cracks open, and out comes a little chick!',
  'A little seed grows, and grows, into a flower!',
  'Clouds, then rain, and then a rainbow!',
  'Snow falls. We make a snowman. Then the sun melts it!',
  'The sun comes up. It shines all day. Then the moon comes out.',
  'An egg, a chick, a bigger chick, and then a hen!',
  'A sprout, a little plant, a big tree, and an apple!',
  'A baby grows up, and up, and up!',
  'The moon grows, from dark, to half, to full!',
  'Bread, then a sandwich, then yum!',
  'A cake, the candles, and then a party!',
  'A flower grows. A bee visits. And the bee makes honey!',
  'A baby grows up, and up, all the way to grandpa!',
  'Morning, noon, evening, night, and then the stars!',
  'Corn grows tall. It gets hot, hot, hot. Pop! Popcorn!',
  'A tiny egg. A caterpillar! It munches a leaf, and turns into a butterfly!',
  'A cow gives us milk. The milk makes ice cream. Yum!',
  'First dinner, then a bath, then a story, and then good night!',
  'Sound asleep. Ring, ring, wake up! Socks on, shoes on, and onto the bus!',
  'Pack the bag. Drive the car. Fly in a plane, to the beach, and find a shell!',
  'Clouds come, and snow falls. We make a snowman. Out comes the sun, and he melts!',
  'Crack the egg. Mix, mix, mix. Bake a cake, light the candles, and have a party!',
];

/// What the voice calls a story's picture as its card goes in, where that isn't
/// the picture's own word ([kWords]): it has none, or the story means
/// something else by it (the bug is a caterpillar).
const Map<String, String> kStoryWords = {
  '🐣': 'hatching', '🐔': 'hen', '🐛': 'caterpillar', '🐄': 'cow', '🍯': 'honey', //
  '🌱': 'sprout', '🌿': 'plant', '🌷': 'flower',
  '❄️': 'snow', '💧': 'water', '☀️': 'sun', '🌅': 'morning', '🌇': 'evening', '🌟': 'star',
  '🌑': 'dark moon', '🌓': 'half moon', '🌕': 'full moon',
  '👶': 'baby', '🧒': 'child', '🧑': 'grown-up', '👴': 'grandpa',
  '🍞': 'bread', '🥪': 'sandwich', '😋': 'yum', '🥣': 'mix', '🎂': 'cake', '🕯️': 'candles', '🎉': 'party', '🍿': 'popcorn', '🍦': 'ice cream',
  '🍽️': 'dinner', '🛁': 'bath', '📖': 'story', '😴': 'asleep', '👟': 'shoes', '🧳': 'suitcase', '🏖️': 'beach',
};

/// Cards per level: 3 → 5.
const List<int> kStoryLengths = [3, 4, 5];

@immutable
class StoryRound {
  const StoryRound(this.story, this.cards);

  /// First to last.
  final List<String> story;

  /// The same pictures, shuffled (never already in order).
  final List<String> cards;
}

/// A story of the level's length, never [last] again.
StoryRound storyRound(int level, Random rng, {List<String>? last}) {
  final n = kStoryLengths[(level - 1).clamp(0, kStoryLengths.length - 1)];
  final fits = [for (final s in kStories) if (s.length == n && s.join() != last?.join()) s];
  final story = _pick(fits, rng);
  var cards = [...story];
  while (cards.join() == story.join()) {
    cards = [...story]..shuffle(rng);
  }
  return StoryRound(story, cards);
}

// ──────────────────────────────── Finger Mazes ──────────────────────────────

/// Maze sizes per level (columns × rows): wide paths first, then more
/// turns, branches and dead ends.
const List<(int, int)> kMazeSizes = [(4, 3), (5, 4), (6, 5), (7, 5)];

/// Things to pick up on the way home, per level.
const List<int> kMazeTreatCounts = [2, 2, 3, 3];

/// What they can be: one kind a maze.
const List<String> kMazeTreats = ['🍓', '⭐', '🍪', '🎈', '🌸', '🍎'];

@immutable
class MazeRound {
  const MazeRound(this.cols, this.rows, this.open, {required this.start, this.treat = '⭐', this.treats = const {}});
  final int cols, rows;

  /// Open passages, each as the two cell indices (lower first).
  final Set<(int, int)> open;

  /// The corner the buddy starts in; home is in the opposite one.
  final int start;
  int get home => cols * rows - 1 - start;

  /// The squares with a [treat] to pick up, all of them on the way home.
  final Set<int> treats;
  final String treat;

  bool connected(int a, int b) => open.contains(a < b ? (a, b) : (b, a));

  /// The way home from [from], cell by cell (breadth-first).
  List<int> path(int from) {
    final prev = <int, int>{from: from};
    final queue = [from];
    while (queue.isNotEmpty) {
      final c = queue.removeAt(0);
      if (c == home) break;
      for (final n in neighbours(c)) {
        if (connected(c, n) && !prev.containsKey(n)) {
          prev[n] = c;
          queue.add(n);
        }
      }
    }
    final out = [home];
    while (out.last != from) {
      out.add(prev[out.last]!);
    }
    return out.reversed.toList();
  }

  List<int> neighbours(int c) => [
        if (c % cols > 0) c - 1,
        if (c % cols < cols - 1) c + 1,
        if (c >= cols) c - cols,
        if (c < (rows - 1) * cols) c + cols,
      ];
}

/// A perfect maze (one way between any two cells) by a randomized
/// depth-first carve. It starts in any corner but the one [last] did. On an
/// [upright] screen the maze stands on its short side, to fill it.
MazeRound mazeRound(int level, Random rng, {MazeRound? last, bool upright = false}) {
  final (long, short) = kMazeSizes[(level - 1).clamp(0, kMazeSizes.length - 1)];
  final (cols, rows) = upright ? (short, long) : (long, short);
  List<int> corners(int cols, int rows) => [0, cols - 1, (rows - 1) * cols, cols * rows - 1];
  final from = last == null ? -1 : corners(last.cols, last.rows).indexOf(last.start);
  final start = _pick([for (final (i, c) in corners(cols, rows).indexed) if (i != from) c], rng);
  final open = <(int, int)>{};
  final m = MazeRound(cols, rows, open, start: start);
  final seen = {start};
  final stack = [start];
  while (stack.isNotEmpty) {
    final c = stack.last;
    final next = [for (final n in m.neighbours(c)) if (!seen.contains(n)) n];
    if (next.isEmpty) {
      stack.removeLast();
      continue;
    }
    final n = _pick(next, rng);
    open.add(c < n ? (c, n) : (n, c));
    seen.add(n);
    stack.add(n);
  }
  // Spread along the way, never at either end: the shortest way through the
  // smallest maze has four squares between them.
  final path = m.path(start);
  final count = kMazeTreatCounts[(level - 1).clamp(0, kMazeTreatCounts.length - 1)];
  final treats = {for (var k = 1; k <= count; k++) path[(path.length - 1) * k ~/ (count + 1)]};
  return MazeRound(cols, rows, open, start: start, treat: _pick([for (final t in kMazeTreats) if (t != last?.treat) t], rng), treats: treats);
}

// ──────────────────────────── Breathing Buddy ───────────────────────────────

/// Breaths per session, by level (Appendix B: 3 → 5).
const List<int> kBreaths = [3, 4, 5];

int breathsFor(int level) => kBreaths[(level - 1).clamp(0, kBreaths.length - 1)];

// ──────────────────────────────── Results ───────────────────────────────────

/// Sequencing, size order, sudoku and the like: on a small board, right
/// the first time is a win and one slip "helped"; on a bigger one a slip
/// per four is still a win.
String expansionResult(int slips, {int size = 3}) => size <= 3 ? countingResult(slips) : resultFor(slips, allowed: size ~/ 4);

/// All the pictures the expansion set draws, for the frame's Emoji 12 check.
List<String> get kExpansionPictures => [
      for (final s in kPatternSets) ...s,
      for (final g in kKinds.values) ...g,
      for (final g in kUses.values) ...g,
      for (final g in kShadowFamilies.values) ...g,
      ...kSizePictures,
      for (final s in kSudokuSets) ...s,
      ...kMazeTreats,
      for (final k in kSceneKits.values) ...k,
      ...kWordPictures,
      for (final s in kStories) ...s,
      for (final g in kExpansionGames) g.emoji,
    ];
