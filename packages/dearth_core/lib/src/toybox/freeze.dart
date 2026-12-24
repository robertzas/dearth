import 'dart:math';

import 'package:meta/meta.dart';

// Freeze Dance (SPEC FR-TOY-03, Appendix B: movement, self-regulation).
// Music plays and a buddy dances; the music stops and the voice says
// "Freeze!": she freezes, like the buddy in its block of ice, until
// "Dance!". Stopping on a signal and starting again is the self-control
// the game practices; the screen can't see her, so nothing is scored, and
// the game is free play (levels unlock with visits). Every dance has another
// tune than the one before, a slow, a middling or a fast one, so she can't
// feel the stop coming. The ladder: long
// dances and steady three-second freezes → dances and pauses of uneven
// length, so she has to listen → animal moves ("Dance like a frog!").
// Drawing and music live in the app.

/// An animal move for the top level: the buddy becomes it.
enum FreezeAnimal {
  frog('🐸', 'Dance like a frog!', FreezeTune.skip),
  bunny('🐇', 'Hop like a bunny!', FreezeTune.gallop),
  snake('🐍', 'Wiggle like a snake!', FreezeTune.stroll),
  elephant('🐘', 'Stomp like an elephant!', FreezeTune.stroll),
  bird('🐦', 'Flap like a bird!', FreezeTune.gallop),
  fish('🐟', 'Swim like a fish!', FreezeTune.skip);

  const FreezeAnimal(this.emoji, this.line, this.tune);
  final String emoji;

  /// What the voice says when the music starts.
  final String line;

  /// The tune it moves to: an elephant stomps slowly, a bunny is quick.
  final FreezeTune tune;
}

/// One stretch of dancing and the freeze after it.
@immutable
class FreezeTurn {
  const FreezeTurn(this.danceMs, this.freezeMs, this.tune, {this.animal});
  final int danceMs, freezeMs;
  final FreezeTune tune;

  /// Top level: how to dance this time.
  final FreezeAnimal? animal;
}

/// A song at [level]: four long dances with three-second freezes → five
/// uneven dances (4–9 s) and freezes (1.5–5 s) → five dances as animals,
/// each a different one. A dance never has the tune of the one before, but for
/// two animals that share one. The last turn's freeze ends the song.
List<FreezeTurn> freezeSong(int level, Random rng) {
  int between(int lo, int hi) => lo + rng.nextInt(hi - lo + 1);
  FreezeTune? last;
  FreezeTune tune() {
    final others = [for (final t in FreezeTune.values) if (t != last) t];
    return last = others[rng.nextInt(others.length)];
  }

  switch (level) {
    case <= 1:
      return [for (var i = 0; i < 4; i++) FreezeTurn(between(8000, 10000), 3000, tune())];
    case 2:
      return [for (var i = 0; i < 5; i++) FreezeTurn(between(4000, 9000), between(1500, 5000), tune())];
    default:
      final animals = [...FreezeAnimal.values]..shuffle(rng);
      return [for (var i = 0; i < 5; i++) FreezeTurn(between(6000, 9000), 3000, animals[i].tune, animal: animals[i])];
  }
}

/// The dance tunes: two bars of eighth notes in C major pentatonic (MIDI;
/// null rests) that can't sound wrong, looped under the drums.
enum FreezeTune {
  stroll(290, [60, null, 64, null, 67, null, 69, 67, 64, null, 62, null, 60, 62, 64, null]),
  skip(200, [72, null, 76, 79, 81, 79, 76, null, 74, null, 76, 72, 69, 72, 74, null]),
  gallop(150, [72, 72, 76, 72, 79, 79, 76, null, 81, 79, 76, 74, 72, 74, 76, null]);

  const FreezeTune(this.stepMs, this.notes);

  /// An eighth note's length.
  final int stepMs;
  final List<int?> notes;
}
