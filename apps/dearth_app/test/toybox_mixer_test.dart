import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/toybox/games/mixer.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// Color Mixer (SPEC FR-TOY-03, 2026-12-22), played through the Toybox.
void main() {
  for (final size in const [Size(390, 844), Size(844, 390), Size(1080, 1920), Size(1920, 1080)]) {
    final name = '${size.width.toInt()}×${size.height.toInt()}';
    testWidgets('Color Mixer lays out on a $name screen', (tester) async {
      await expectGamesLayOut(tester, const [('mixer', 1), ('mixer', 4), ('mixer', 5)], size: size);
    });

    test('on a $name screen the jars are big enough to hit, apart, and clear of the bowl and the chameleon', () {
      for (final places in const [3, 4]) {
        final plan = MixerLayout(size, EdgeInsets.zero, top: 90, places: places);
        final screen = Offset.zero & size;
        bool inside(Rect r) => r.left >= -1 && r.right <= size.width + 1 && r.top >= 90 && r.bottom <= size.height + 1;
        expect(plan.places, hasLength(places));
        for (final (i, p) in plan.places.indexed) {
          expect(p.shortestSide, greaterThan(64), reason: 'jar $i');
          expect(inside(p), isTrue, reason: 'jar $i on the screen: $p in $screen');
          for (final other in [...plan.places.skip(i + 1), plan.bowl, plan.buddy]) {
            expect(p.overlaps(other), isFalse, reason: 'jar $i clear of $other');
          }
        }
        for (final (what, r) in [('bowl', plan.bowl), ('buddy', plan.buddy), ('rainbow', plan.rainbow)]) {
          expect(inside(r), isTrue, reason: '$what on the screen: $r');
        }
        expect(plan.bowl.overlaps(plan.buddy.deflate(plan.buddy.width * 0.05)), isFalse);
      }
    });
  }

  MixerGameState game(WidgetTester tester) => tester.state<MixerGameState>(find.byType(MixerGame));

  /// Pumps until [done], up to [seconds].
  Future<void> pumpUntil(WidgetTester tester, bool Function() done, {int seconds = 15}) async {
    for (var i = 0; i < seconds * 10 && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue, reason: 'within $seconds s');
  }

  Future<void> tapId(WidgetTester tester, String id) async {
    await tester.tap(byId(id));
    await tester.pump(const Duration(milliseconds: 60));
  }

  Future<void> ready(WidgetTester tester) => pumpUntil(tester, () => game(tester).debugReady);

  /// Pours [a] and [b], one after the other, and waits for what they make.
  Future<void> mixUp(WidgetTester tester, MixPaint a, MixPaint b) async {
    await ready(tester);
    await tapId(tester, 'mixer.jar.${a.name}');
    await tapId(tester, 'mixer.jar.${b.name}');
    await pumpUntil(tester, () => labelOf(tester, 'mixer.ask').contains(' made '));
  }

  testWidgets('FR-TOY-03 Color Mixer: any two paints make a color, and three colors make the rainbow whole', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'mixer', sound: sound, level: 1);
    await tester.pump(const Duration(milliseconds: 700));
    expect(sound.said, [VoiceLine.mixerStart]);
    expect(labelOf(tester, 'mixer.ask'), 'Mix two paints');
    expect(labelOf(tester, 'mixer.buddy'), 'Chameleon, no color yet');
    expect(labelOf(tester, 'mixer.rainbow'), 'Nothing painted yet');
    expectNoFallbackText(byId('screen.game'));

    // One paint, then the other.
    await tapId(tester, 'mixer.jar.red');
    expect(sound.said.last, colorClip('red'));
    await pumpUntil(tester, () => labelOf(tester, 'mixer.bowl') == 'In the bowl: red', seconds: 2);
    expect(sound.played.map((p) => p.$1), contains(Sfx.pour));
    await tester.pump(const Duration(seconds: 1));
    expect(labelOf(tester, 'mixer.jar.red'), 'red paint, in the bowl');
    await tapId(tester, 'mixer.jar.red');
    expect(game(tester).debugIn, [MixPaint.red], reason: 'the same paint twice is still one');
    await tapId(tester, 'mixer.jar.yellow');
    await pumpUntil(tester, () => labelOf(tester, 'mixer.ask') == 'Mixing red and yellow', seconds: 3);
    expect(sound.said.last, mixMakesClip(MixColor.orange));
    await pumpUntil(tester, () => labelOf(tester, 'mixer.ask') == 'Red and yellow made orange', seconds: 6);
    expect(labelOf(tester, 'mixer.bowl'), 'In the bowl: orange');
    expect(labelOf(tester, 'mixer.buddy'), 'Chameleon, orange');
    await ready(tester);
    expect(labelOf(tester, 'mixer.rainbow'), 'Painted: orange');
    expect(labelOf(tester, 'mixer.bowl'), 'The bowl is empty');

    // The same color again is a mix like any other, and paints nothing new.
    await mixUp(tester, MixPaint.yellow, MixPaint.red);
    await ready(tester);
    expect(labelOf(tester, 'mixer.rainbow'), 'Painted: orange');
    expect(await toyboxRounds(h), isEmpty, reason: 'the round is the rainbow');

    await mixUp(tester, MixPaint.blue, MixPaint.yellow);
    expect(sound.said.last, mixMakesClip(MixColor.green), reason: 'whichever goes in first');
    await mixUp(tester, MixPaint.red, MixPaint.blue);
    await h.settle();
    expect(await toyboxRounds(h), [('mixer', 1, 'win')]);
    await pumpUntil(tester, () => game(tester).debugRainbow, seconds: 4);
    expect(labelOf(tester, 'mixer.ask'), 'You painted a rainbow!');
    expect(labelOf(tester, 'mixer.rainbow'), 'Painted: orange, green, purple');
    expect(sound.said.last, VoiceLine.mixerDone);
    sound.played.clear();
    // A new picture.
    await ready(tester);
    expect(sound.played.where((p) => p.$1 == Sfx.xylophone), hasLength(6), reason: 'a note a stripe');
    expect(labelOf(tester, 'mixer.rainbow'), 'Nothing painted yet');
    expect(labelOf(tester, 'mixer.buddy'), 'Chameleon, no color yet');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('a jar dragged over pours too, and a second tap while one pours waits its turn', (tester) async {
    final h = await openToyboxGame(tester, 'mixer', level: 1);
    await ready(tester);
    final finger = await tester.startGesture(tester.getCenter(byId('mixer.jar.blue')));
    await tester.pump(const Duration(milliseconds: 50));
    final bowl = tester.getCenter(byId('mixer.bowl'));
    for (var i = 0; i < 5; i++) {
      await finger.moveTo(Offset.lerp(tester.getCenter(byId('mixer.jar.blue')), bowl, 0.4)!);
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect((tester.getCenter(byId('mixer.jar.blue')) - bowl).distance, lessThan(120), reason: 'the jar goes with her finger');
    await finger.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(game(tester).debugIn, isEmpty, reason: 'still on its way');
    await tapId(tester, 'mixer.jar.red');
    await pumpUntil(tester, () => game(tester).debugIn.length == 2, seconds: 4);
    expect(game(tester).debugIn, [MixPaint.blue, MixPaint.red]);
    await pumpUntil(tester, () => game(tester).debugMade.contains(MixColor.purple));
    await h.shutdown();
  });

  testWidgets('a long pause asks again and lights two jars for a color that is missing', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'mixer', sound: sound, level: 1);
    await ready(tester);
    await tester.pump(const Duration(seconds: 11));
    expect(sound.said, [VoiceLine.mixerStart, VoiceLine.mixerStart]);
    expect([for (final p in game(tester).debugRound.paints) labelOf(tester, 'mixer.jar.${p.name}')], ['red paint, glowing', 'yellow paint, glowing', 'blue paint']);
    await tapId(tester, 'mixer.jar.blue');
    expect(game(tester).idleHint, isFalse);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('level 2: one paint is in already; the wrong other makes its color, and she tries again', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'mixer', sound: sound, level: 2);
    await ready(tester);
    final r = game(tester).debugRound;
    final target = r.target!, poured = r.poured!;
    expect(game(tester).debugIn, [poured]);
    expect(sound.said, [colorClip(poured.name)]);
    await tester.pump(const Duration(milliseconds: 700));
    expect(sound.said.last, mixAskClip(target));
    expect(labelOf(tester, 'mixer.ask'), 'Make ${target.words}: ${poured.name} is in');

    final right = target.partner(poured)!;
    final wrong = r.paints.firstWhere((p) => p != poured && p != right);
    final other = mixOf(poured, wrong);
    await tapId(tester, 'mixer.jar.${wrong.name}');
    await pumpUntil(tester, () => labelOf(tester, 'mixer.ask').endsWith('made ${other.words}'));
    expect(sound.said.last, mixMakesClip(other), reason: 'it says what it made instead');
    expect(sound.played.last.$1, Sfx.nope);
    expect(labelOf(tester, 'mixer.buddy'), 'Chameleon, no color yet');
    await tester.pump(const Duration(milliseconds: 1200));
    await ready(tester);
    expect(game(tester).debugIn, [poured], reason: 'its paint goes in again');
    expect(game(tester).debugMade, isEmpty);
    await tester.pump(const Duration(milliseconds: 700));
    expect(sound.said.last, mixAskClip(target));

    await tapId(tester, 'mixer.jar.${right.name}');
    await pumpUntil(tester, () => labelOf(tester, 'mixer.buddy') == 'Chameleon, ${target.words}');
    await h.settle();
    expect(await toyboxRounds(h), [('mixer', 2, 'helped')]);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(labelOf(tester, 'mixer.rainbow'), 'Painted: ${target.words}');
    await tester.pump(const Duration(milliseconds: 1500));
    await ready(tester);
    expect(game(tester).debugRound.target, isNot(target), reason: 'each color once a rainbow');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('level 4: with white on the shelf; a tap empties the bowl, and two slips light the jars', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await openToyboxGame(tester, 'mixer', level: 4);
    await ready(tester);
    final target = game(tester).debugRound.target!;
    expect(kMixClouds, contains(target), reason: 'pink and light blue first');

    // She thinks better of it: the bowl empties, and it's no slip.
    await tapId(tester, 'mixer.jar.yellow');
    await tester.pump(const Duration(milliseconds: 1500));
    expect(game(tester).debugIn, [MixPaint.yellow]);
    await tapId(tester, 'mixer.bowl');
    expect(game(tester).debugIn, isEmpty);

    for (var slip = 0; slip < 2; slip++) {
      expect(labelOf(tester, 'mixer.jar.white'), 'white paint', reason: 'no light after $slip');
      await mixUp(tester, MixPaint.yellow, target.a);
      await tester.pump(const Duration(milliseconds: 1200));
      await ready(tester);
    }
    expect({for (final p in MixPaint.values) if (labelOf(tester, 'mixer.jar.${p.name}').endsWith('glowing')) p}, target.parts);
    await mixUp(tester, target.a, target.b);
    await h.settle();
    expect(await toyboxRounds(h), [('mixer', 4, 'helped')]);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(labelOf(tester, 'mixer.rainbow'), 'Painted: ${target.words}');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('level 5: she guesses what two paints will make, then the spoon stirs', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'mixer', sound: sound, level: 5);
    await ready(tester);
    final r = game(tester).debugRound;
    final target = r.target!;
    expect(game(tester).debugIn, [target.a, target.b], reason: 'both in, not mixed');
    await tester.pump(const Duration(milliseconds: 700));
    expect(sound.said, [mixGuessClip(target)]);
    expect(labelOf(tester, 'mixer.ask'), 'What do ${target.a.name} and ${target.b.name} make?');

    final wrong = r.choices.firstWhere((c) => c != target);
    await tapId(tester, 'mixer.guess.${wrong.name}');
    expect(sound.said.last, colorClip(wrong.name), reason: 'it says who it is');
    expect(sound.played.last.$1, Sfx.nope);
    expect(labelOf(tester, 'mixer.guess.${wrong.name}'), '${wrong.words}, tried');
    await tapId(tester, 'mixer.guess.${target.name}');
    expect(sound.said.last, mixMakesClip(target));
    await pumpUntil(tester, () => labelOf(tester, 'mixer.buddy') == 'Chameleon, ${target.words}');
    await h.settle();
    expect(await toyboxRounds(h), [('mixer', 5, 'helped')]);
    await h.shutdown();
    handle.dispose();
  });
}
