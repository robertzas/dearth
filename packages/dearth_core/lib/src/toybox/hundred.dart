import 'dart:math';

import 'package:meta/meta.dart';

import 'rounds.dart';

// Hundred Square (SPEC FR-TOY-03, Appendix B: counting past twenty, place
// value). A ladybug sits on a number square; the voice asks for a number
// and she finds it. The right square lights its whole row, so each find
// shows the tens; a wrong one says its own number (45 for 54 is the
// mistake the square teaches past). The ladder grows the square, a row,
// two rows, three (to thirty), five (to fifty), then all hundred, and at the top some numbers
// hide: she finds where the missing one goes from its row and column.
// Drawing lives in the app.

@immutable
class HundredRound {
  const HundredRound(this.rows, this.target, {this.from = 0, this.hidden = const {}});

  /// Rows of ten on the square (1–10 is one row).
  final int rows;

  /// Rows left out before the first one shown: 2 starts at 21.
  final int from;

  /// The number she finds.
  final int target;

  /// Numbers whose squares are blank (the target among them at the top level).
  final Set<int> hidden;

  int get cells => rows * 10;

  /// The first and last number on the square.
  int get first => from * 10 + 1;
  int get last => from * 10 + cells;

  /// The target's row among the hundred, from 0 (1–10).
  int get row => (target - 1) ~/ 10;

  bool get hiding => hidden.contains(target);
}

/// A round at [level] (Appendix B ladder): find 1–10 on one row → 1–20 on
/// two → 1–30 on three → 1–50 on five → anything up to 100 on the whole square (from there
/// more often past 20, where the reversed twin is on the board too) → a
/// hidden number's place, with a dozen others blank around the square. Not
/// the same number as [last]. A [small] screen (a phone) shows five rows of
/// the hundred, the target's among them: ten rows there are smaller than a
/// finger.
HundredRound hundredRound(int level, Random rng, {HundredRound? last, bool small = false}) {
  for (var i = 0;; i++) {
    final r = _round(level, rng, small);
    if (last == null || r.target != last.target || i >= 20) return r;
  }
}

HundredRound _round(int level, Random rng, bool small) {
  final rows = switch (level) { <= 1 => 1, 2 => 2, 3 => 3, 4 => 5, _ => 10 };
  if (level <= 2) return HundredRound(rows, 1 + rng.nextInt(rows * 10));
  // Past twenty mostly: the first rows were the levels before.
  final target = rng.nextDouble() < 0.8 ? 21 + rng.nextInt(rows * 10 - 20) : 1 + rng.nextInt(20);
  final part = small && rows > _kSmallRows;
  final from = part ? _firstRow(target, rng) : 0;
  final shown = part ? _kSmallRows : rows;
  if (level <= 5) return HundredRound(shown, target, from: from);
  // Hide the target and a dozen others (six on half the square), but never
  // its neighbors in the row: they say where it goes.
  final hidden = <int>{target};
  while (hidden.length < (part ? 7 : 13)) {
    final n = from * 10 + 1 + rng.nextInt(shown * 10);
    final sameRow = (n - 1) ~/ 10 == (target - 1) ~/ 10;
    if (!sameRow || (n - target).abs() > 1) hidden.add(n);
  }
  return HundredRound(shown, target, from: from, hidden: hidden);
}

/// Rows of ten that a small screen has room for.
const int _kSmallRows = 5;

/// Where a small screen's five rows start: the target's row is anywhere among
/// them, so its place gives nothing away, and the reversed twin's row (45 for
/// 54) is there too when five rows hold both.
int _firstRow(int target, Random rng) {
  final row = (target - 1) ~/ 10;
  final twin = target % 10 * 10 + target ~/ 10;
  final twinRow = target < 100 && twin > 0 ? (twin - 1) ~/ 10 : row;
  final starts = [for (var k = max(0, row - _kSmallRows + 1); k <= min(10 - _kSmallRows, row); k++) k];
  final both = [for (final k in starts) if (twinRow >= k && twinRow < k + _kSmallRows) k];
  final from = both.isEmpty ? starts : both;
  return from[rng.nextInt(from.length)];
}

/// A slip on a square of ten or twenty is "helped"; on a bigger one, one is
/// fine (there are thirty to a hundred to choose from).
String hundredResult(HundredRound r, int slips) => r.rows < 3 ? countingResult(slips) : resultFor(slips, allowed: 1);
