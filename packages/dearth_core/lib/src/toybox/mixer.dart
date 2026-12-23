import 'dart:math';

import 'package:meta/meta.dart';

import 'games.dart';

// Color Mixer (SPEC FR-TOY-03, Appendix B: mixing colors). She pours two
// paints into a bowl and sees what they make. A rainbow has red, yellow and
// blue already; orange, green and purple are missing until she mixes them, so
// every few mixes finish a picture. The ladder: pour any two, nothing to get
// wrong → a color to make with one paint in the bowl already → from both
// paints → with white, for pink and light blue → guess what two paints will
// make before they pour. Drawing lives in the app.

/// The paints on the shelf. The names are crayon names, so `colorClip` says
/// them.
enum MixPaint { red, yellow, blue, white }

/// What two of them make.
enum MixColor {
  orange(MixPaint.red, MixPaint.yellow),
  green(MixPaint.yellow, MixPaint.blue),
  purple(MixPaint.red, MixPaint.blue),
  pink(MixPaint.red, MixPaint.white),
  sky(MixPaint.blue, MixPaint.white, 'light blue'),

  /// Never asked for: it's too close to yellow to be worth a round, but she
  /// can pour it.
  cream(MixPaint.yellow, MixPaint.white, 'light yellow');

  const MixColor(this.a, this.b, [this._words]);
  final MixPaint a, b;
  final String? _words;

  /// What the voice calls it.
  String get words => _words ?? name;

  Set<MixPaint> get parts => {a, b};

  /// The paint that goes with [paint] to make this, or null if [paint] isn't
  /// in it.
  MixPaint? partner(MixPaint paint) => paint == a ? b : (paint == b ? a : null);
}

/// The stripes missing from the rainbow, outside in.
const List<MixColor> kMixStripes = [MixColor.orange, MixColor.green, MixColor.purple];

/// The clouds at the rainbow's feet, painted at the levels with white.
const List<MixColor> kMixClouds = [MixColor.pink, MixColor.sky];

/// What [x] and [y] make: two different paints always make something.
MixColor mixOf(MixPaint x, MixPaint y) => MixColor.values.firstWhere((c) => c.parts.contains(x) && c.partner(x) == y);

enum MixAsk { free, add, make, guess }

/// What there is to paint in the picture at [level].
List<MixColor> mixGoals(int level) => level >= 4 ? const [...kMixStripes, ...kMixClouds] : kMixStripes;

@immutable
class MixRound {
  const MixRound(this.ask, this.paints, {this.target, this.poured, this.choices = const []});
  final MixAsk ask;

  /// The jars on the shelf, in a fixed order: she learns where red is.
  final List<MixPaint> paints;

  /// The color to make; null at [MixAsk.free], where she mixes until the
  /// rainbow is whole.
  final MixColor? target;

  /// The paint that's in the bowl from the start, at [MixAsk.add].
  final MixPaint? poured;

  /// What to choose from at [MixAsk.guess].
  final List<MixColor> choices;
}

/// A round at [level] (Appendix B ladder) for a picture with [made] painted
/// already: what's missing is asked for, so every color comes once before any
/// comes again. The colors with white come first once there is white: they are
/// what's new.
MixRound mixRound(int level, Random rng, {Set<MixColor> made = const {}, MixColor? last}) {
  const three = [MixPaint.red, MixPaint.yellow, MixPaint.blue];
  if (level <= 1) return const MixRound(MixAsk.free, three);
  final missing = [for (final c in mixGoals(level)) if (!made.contains(c)) c];
  assert(missing.isNotEmpty, 'nothing left to paint at level $level');
  var pool = level == 4 && missing.any(kMixClouds.contains) ? missing.where(kMixClouds.contains).toList() : missing;
  // A new picture doesn't start with the color the old one ended on.
  if (pool.length > 1) pool = [for (final c in pool) if (c != last) c];
  final target = pool[rng.nextInt(pool.length)];
  switch (level) {
    case 2:
      return MixRound(MixAsk.add, three, target: target, poured: rng.nextBool() ? target.a : target.b);
    case 3:
      return MixRound(MixAsk.make, three, target: target);
    case 4:
      return MixRound(MixAsk.make, MixPaint.values, target: target);
    default:
      // A neighbor first: a color that has one of the same paints in it.
      final others = [for (final c in mixGoals(level)) if (c != target) c]..shuffle(rng);
      others.sort((x, y) => (x.parts.intersection(target.parts).isEmpty ? 1 : 0) - (y.parts.intersection(target.parts).isEmpty ? 1 : 0));
      return MixRound(MixAsk.guess, MixPaint.values, target: target, choices: [target, ...others.take(2)]..shuffle(rng));
  }
}

/// Mixing freely is always a win. A slip is a bowl of another color, or a
/// wrong guess: with only a few to choose from, a win is the first try.
String mixResult(MixAsk ask, int slips) => ask == MixAsk.free || slips == 0 ? GameResult.win : (slips <= (ask == MixAsk.guess ? 1 : 2) ? GameResult.helped : GameResult.miss);
