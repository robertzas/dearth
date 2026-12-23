import 'dart:math';

import 'package:meta/meta.dart';

import 'games.dart';
import 'rounds.dart';

// Caterpillar Count (SPEC FR-TOY-03, Appendix B: counting to fifty). A
// hungry caterpillar eats the numbers in order and grows a segment for each,
// colored by its ten, so fifty looks like five tens. A round is ten numbers
// and the next goes on from there: five rounds reach fifty and it turns into
// a butterfly. Hundred Square asks her to find a number; this one counts.
// The ladder: tap the next number, which glows → pick the next number from
// three apples → numbers missing from a row it walks along → by tens to
// fifty. Drawing lives in the app.

/// The last number on the board: a full-grown caterpillar.
const int kCaterpillarEnd = 50;

enum CaterpillarAsk { tap, next, missing, tens }

/// A number she feeds it.
@immutable
class CaterpillarPick {
  const CaterpillarPick(this.number, this.apples);
  final int number;

  /// The numbers to choose from, in the order they lie in the basket; empty
  /// at [CaterpillarAsk.tap], where she taps the number on the board.
  final List<int> apples;
}

@immutable
class CaterpillarRound {
  const CaterpillarRound(this.ask, this.from, this.picks);
  final CaterpillarAsk ask;

  /// What it has eaten before the round: a multiple of ten.
  final int from;

  /// The numbers she feeds it, in order. It eats the rest by itself as the
  /// voice counts.
  final List<CaterpillarPick> picks;

  /// What it has eaten after the round.
  int get to => ask == CaterpillarAsk.tens ? kCaterpillarEnd : from + 10;

  /// How far one bite goes.
  int get step => ask == CaterpillarAsk.tens ? 10 : 1;

  /// The pick for [number], if it's hers to feed.
  CaterpillarPick? pickFor(int number) => picks.where((p) => p.number == number).firstOrNull;
}

/// A round at [level] (Appendix B ladder) for a caterpillar that has eaten
/// up to [from]: the next ten numbers on the board → the same, each from
/// three apples (it eats the one by itself, to show how) → three of the ten
/// missing, never the first of the row or two together, so the numbers
/// around each say what it is → the tens up to fifty.
CaterpillarRound caterpillarRound(int level, Random rng, {int from = 0}) {
  assert(from % 10 == 0 && from >= 0 && from < kCaterpillarEnd, 'a caterpillar that ate $from has no round');
  switch (level) {
    case <= 1:
      return CaterpillarRound(CaterpillarAsk.tap, from, [for (var n = from + 1; n <= from + 10; n++) CaterpillarPick(n, const [])]);
    case 2:
      return CaterpillarRound(CaterpillarAsk.next, from, [for (var n = max(from + 1, 2); n <= from + 10; n++) CaterpillarPick(n, _apples(rng, n, near: [n + 1, n + 2], far: _mixUps(n)))]);
    case 3:
      // Three spots of nine, none side by side: pick from seven, then spread.
      final spots = ([for (var i = 0; i < 7; i++) i]..shuffle(rng)).take(3).toList()..sort();
      final gaps = [for (final (i, s) in spots.indexed) from + 2 + s + i];
      return CaterpillarRound(CaterpillarAsk.missing, from, [
        for (final n in gaps)
          CaterpillarPick(
            n,
            // Not a number that stands in the row already, unless it's
            // another that's missing.
            _apples(rng, n, near: [for (final m in _mixUps(n)) if (m <= from || m > from + 10) m], far: [for (final m in gaps) if (m > n) m, n + 10, n + 20, n - 10]),
          ),
      ]);
    default:
      return CaterpillarRound(CaterpillarAsk.tens, from, [
        for (var n = from + 10; n <= kCaterpillarEnd; n += 10)
          // Twenty-one after twenty is counting by ones: the mistake to get past.
          CaterpillarPick(n, _apples(rng, n, near: n == 10 ? const [30, 40] : [n - 9], far: n == 10 ? const [20, 50] : [n + 10, if (n < kCaterpillarEnd) n + 20])),
      ]);
  }
}

/// Numbers that look or sound like [n]: its digits turned round (12 and 21),
/// the same ones in the next ten or the one before (14 and 24).
List<int> _mixUps(int n) => [
      if (n > 10 && n % 10 != 0 && n % 10 != n ~/ 10) (n % 10) * 10 + n ~/ 10,
      n + 10,
      n - 10,
    ];

/// [n] and two others, shuffled: one from [near] and one from [far] (or
/// from either, when one has none left). Up to sixty: past the board's end
/// by one ten.
List<int> _apples(Random rng, int n, {required List<int> near, required List<int> far}) {
  bool fits(int m) => m >= 1 && m <= kCaterpillarEnd + 10 && m != n;
  final a = near.where(fits).toList()..shuffle(rng), b = far.where(fits).toList()..shuffle(rng);
  final picks = <int>{n, ...a.take(1)};
  for (final m in [...b, ...a]) {
    if (picks.length == 3) break;
    picks.add(m);
  }
  return picks.toList()..shuffle(rng);
}

/// On the board the next number glows and any other just says its name, so
/// it's always a win. Ten picks from three allow two slips, the shorter
/// rounds one.
String caterpillarResult(CaterpillarRound r, int slips) => switch (r.ask) {
      CaterpillarAsk.tap => GameResult.win,
      CaterpillarAsk.next => resultFor(slips, allowed: 2),
      _ => resultFor(slips, allowed: 1),
    };
