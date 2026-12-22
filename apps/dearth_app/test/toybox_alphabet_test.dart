import 'dart:math';

import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/toybox/games/castle.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// Alphabet Castle (SPEC FR-TOY-03, 2026-12-22), played through the Toybox.
void main() {
  final all = kAlphabet.split('');

  for (final size in const [Size(390, 844), Size(844, 390), Size(1080, 1920), Size(1920, 1080)]) {
    final name = '${size.width.toInt()}×${size.height.toInt()}';
    testWidgets('Alphabet Castle lays out on a $name screen', (tester) async {
      await expectGamesLayOut(tester, const [('castle', 1), ('castle', 3), ('castle', 5)], size: size);
    });

    test('on a $name screen all 26 windows are there, big enough to hit, in reading order and clear of the gate', () {
      final plan = CastleLayout(size, EdgeInsets.zero, top: 100);
      expect(plan.windows, hasLength(26));
      final screen = Offset.zero & size;
      for (final (i, w) in plan.windows.indexed) {
        expect(w.shortestSide, greaterThan(54), reason: all[i]);
        expect(screen.contains(w.topLeft) && screen.contains(w.bottomRight), isTrue, reason: '${all[i]} on the screen');
        expect(w.top, greaterThan(100), reason: '${all[i]} under the prompt');
        expect(w.overlaps(plan.gate), isFalse, reason: '${all[i]} beside the gate');
        if (i == 0) continue;
        final before = plan.windows[i - 1];
        expect(w.overlaps(before), isFalse);
        expect(w.top > before.bottom || (w.top == before.top && w.left > before.right), isTrue, reason: '${all[i]} after ${all[i - 1]}');
      }
    });
  }

  CastleGameState game(WidgetTester tester) => tester.state<CastleGameState>(find.byType(CastleGame));

  Future<void> tapWindow(WidgetTester tester, String letter) async {
    await tester.tap(byId('castle.window.$letter'));
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('FR-TOY-03 Alphabet Castle: every window she taps wakes up and says its letter; then A to Z, and morning', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'castle', sound: sound, level: 1);
    await tester.pump(const Duration(milliseconds: 700));
    expect(sound.said, [VoiceLine.castleStart]);
    expect(labelOf(tester, 'castle.ask'), 'Wake the castle: 0 of 26 awake');
    expect(labelOf(tester, 'castle.window.B'), 'Letter B, asleep');
    expectNoFallbackText(byId('screen.game'));

    final order = [...all]..shuffle(Random(4));
    for (final (i, l) in order.indexed) {
      await tapWindow(tester, l);
      expect(sound.said.last, letterClip(l), reason: '"B. Buh, buh, ball."');
      expect(labelOf(tester, 'castle.window.$l'), 'Letter $l, awake: ${letterSound(l).picture.word}');
      // Again is fine: it says it again.
      if (i == 3) {
        await tapWindow(tester, l);
        expect(sound.said.last, letterClip(l));
        expect(labelOf(tester, 'castle.ask'), 'Wake the castle: 4 of 26 awake');
      }
    }
    expect(labelOf(tester, 'castle.ask'), 'Everyone is awake!');

    final from = sound.said.length;
    for (var i = 0; i < 500 && !game(tester).debugMorning; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(sound.said.skip(from), [for (final l in all) letterNameClip(l)], reason: 'the alphabet, in order, once');
    expect(labelOf(tester, 'castle.ask'), 'Good morning, castle!');
    expect(sound.played.last.$1, Sfx.rooster);
    await tester.pump(const Duration(milliseconds: 1600));
    expect(sound.said.last, VoiceLine.castleDone);
    await h.settle();
    expect(await toyboxRounds(h), [('castle', 1, 'win')]);

    // Night again, at a new castle.
    for (var i = 0; i < 100 && game(tester).debugMorning; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(game(tester).debugLit, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(sound.said.last, VoiceLine.castleStart);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('a long pause names the next window still asleep, and it glows', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'castle', sound: sound, level: 1);
    await tapWindow(tester, 'A');
    await tapWindow(tester, 'C');
    await tester.pump(const Duration(seconds: 11));
    await tester.pump(const Duration(milliseconds: 100));
    expect(sound.said.last, findLetterClip('B'));
    expect(labelOf(tester, 'castle.window.B'), 'Letter B, glowing');
    expect(labelOf(tester, 'castle.window.D'), 'Letter D, asleep');
    // She can still take any other.
    await tapWindow(tester, 'Q');
    expect(labelOf(tester, 'castle.window.B'), 'Letter B, asleep');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('level 2: a letter among three glowing windows; another window is no slip, two wrong ones light the answer, and it stays lit', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'castle', sound: sound, level: 2);
    await tester.pump(const Duration(milliseconds: 700));
    final r = game(tester).debugRound;
    final answer = r.answer!;
    expect(sound.said, [findLetterClip(answer)]);
    expect(labelOf(tester, 'castle.ask'), 'Find the letter $answer');
    expect([for (final l in all) if (labelOf(tester, 'castle.window.$l') == 'Letter $l, glowing') l], r.choices);

    final other = all.firstWhere((l) => !r.choices.contains(l));
    await tapWindow(tester, other);
    expect(sound.said.last, letterNameClip(other), reason: 'it says who it is');
    expect(sound.played.where((p) => p.$1 == Sfx.nope), isEmpty, reason: 'and it is no slip');

    for (final l in r.choices.where((l) => l != answer)) {
      await tapWindow(tester, l);
      expect(sound.said.last, letterNameClip(l));
      expect(sound.played.last.$1, Sfx.nope);
      expect(labelOf(tester, 'castle.window.$l'), 'Letter $l, asleep', reason: 'tried: it stops glowing');
    }
    await tapWindow(tester, answer);
    expect(sound.said.last, letterClip(answer));
    expect(labelOf(tester, 'castle.ask'), 'You found it!');
    await h.settle();
    expect(await toyboxRounds(h), [('castle', 2, 'miss')], reason: 'two slips among three windows');
    for (var i = 0; i < 80 && identical(game(tester).debugRound, r); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(labelOf(tester, 'castle.window.$answer'), 'Letter $answer, awake: ${letterSound(answer).picture.word}', reason: 'lit for the rounds after');
    expect(game(tester).debugRound.answer, isNot(answer));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('level 5: a picture\'s first letter, every letter once, and the last one brings the morning', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'castle', sound: sound, level: 5);
    final asked = <String>[];
    for (var i = 0; i < 26; i++) {
      final r = game(tester).debugRound;
      asked.add(r.answer!);
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said.last, r.word == null ? findLetterClip(r.answer!) : firstSoundClip(r.word!));
      expect(labelOf(tester, 'castle.ask'), r.word == null ? 'Find the letter X' : 'Which letter does ${r.word!.word} start with?');
      await tapWindow(tester, r.answer!);
      expect(sound.said.last, r.word == null ? letterClip('X') : firstSoundHintClip(r.word!));
      await h.settle(); // the round is written before the next
      if (r.word case final w?) expect(labelOf(tester, 'castle.window.${r.answer}'), 'Letter ${r.answer}, awake: ${w.word}', reason: 'the picture she was asked about looks out');
      for (var k = 0; k < 80 && identical(game(tester).debugRound, r) && sound.said.last != letterNameClip('A'); k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    expect(asked.toSet(), all.toSet(), reason: 'every letter once');
    expect(labelOf(tester, 'castle.ask'), 'Everyone is awake!');
    for (var i = 0; i < 500 && !game(tester).debugMorning; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(game(tester).debugMorning, isTrue);
    await h.settle();
    expect(await toyboxRounds(h), List.filled(26, ('castle', 5, 'win')));
    await h.shutdown();
    handle.dispose();
  });
}
