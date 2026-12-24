import 'dart:async';

import 'package:dearth_app/core/sound.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the web player keeps of the sounds it has loaded (SPEC §11.5).
void main() {
  test('a sound is loaded once', () async {
    final kept = KeptSounds<Sfx, String>();
    var loads = 0;
    Future<String> load() async => 'moo ${++loads}';
    expect(await kept.get(Sfx.cow, load), 'moo 1');
    expect(await kept.get(Sfx.cow, load), 'moo 1');
  });

  test('a sound that failed to load is tried again the next time', () async {
    final kept = KeptSounds<Sfx, String>();
    await expectLater(kept.get(Sfx.cow, () async => throw StateError('offline')), throwsStateError);
    expect(await kept.get(Sfx.cow, () async => 'moo'), 'moo');
  });

  test('two taps on a load that fails leave the next one alone', () async {
    final kept = KeptSounds<Sfx, String>();
    final first = Completer<String>();
    var loads = 0;
    Future<String> again() async => 'moo ${++loads}';
    // The first tap to hear of the failure starts a new load at once, before
    // the second one hears of it.
    final one = kept.get(Sfx.cow, () => first.future).then((s) => s, onError: (Object _) => kept.get(Sfx.cow, again));
    final two = kept.get(Sfx.cow, again).then((s) => s, onError: (Object _) => 'silent');
    first.completeError(StateError('offline'));
    expect(await one, 'moo 1');
    expect(await two, 'silent');
    expect(await kept.get(Sfx.cow, again), 'moo 1');
  });

  test('past the limit, the clip played longest ago goes', () async {
    final kept = KeptSounds<String, String>(most: 2);
    final loaded = <String>[];
    Future<void> say(String clip) => kept.get(clip, () async {
          loaded.add(clip);
          return clip;
        });
    for (final clip in ['a', 'b', 'a', 'c', 'a', 'b']) {
      await say(clip);
    }
    expect(loaded, ['a', 'b', 'c', 'b']);
  });
}
