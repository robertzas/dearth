import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/features/toybox/game_host.dart';
import 'package:dearth_app/features/toybox/games/letters.dart';
import 'package:dearth_app/features/toybox/games/memory.dart';
import 'package:dearth_app/features/toybox/toybox_data.dart';
import 'package:dearth_app/features/toybox/toybox_screen.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// What has no question to repeat, as "game level": free play.
const _asksNothing = {
  'creature 1', 'creature 3', 'sequencer 1', 'sequencer 4', 'paint 1', 'paint 3', 'music 1', 'music 4', 'farm 1', //
};

/// She walks off and leaves a game open: a wall that keeps talking is a
/// nuisance, and her Toybox minutes run on.
void main() {
  const parts = 8;
  for (var k = 0; k < parts; k++) {
    testWidgets('FR-TOY-09: a game left alone asks, reminds twice, and goes quiet (${k + 1} of $parts)', (tester) async {
      final sound = RecordingSound();
      final (h, kid) = await openToybox(tester, sound: sound);
      final silent = <String>[];
      for (final game in toyboxPart(k, parts)) {
        // Freeze Dance is played without a touch: three songs, then it waits.
        // Music Sequencer's beat rests after a minute.
        final quietBy = switch (game.id) { 'freeze' => 240, 'sequencer' => 70, _ => 50 };
        for (final level in {1, game.levels}) {
          final navigator = await pushToyboxGame(h, kid, game, level);
          sound.said.clear();
          for (var s = 0; s < quietBy; s += 2) {
            await tester.pump(const Duration(seconds: 2));
          }
          final times = <String, int>{};
          for (final clip in sound.said) {
            times[clip] = (times[clip] ?? 0) + 1;
          }
          // Name Zoo spells a name, so a letter can come twice in one question.
          if (!const {'freeze', 'zoo'}.contains(game.id)) {
            expect(times.values.fold(0, math.max), lessThanOrEqualTo(3), reason: '${game.id}, level $level: $times');
          }
          // The reminder comes twice, in the question's words or its own.
          if (times.values.fold(0, math.max) < 2) silent.add('${game.id} $level');
          final said = sound.said.length, played = sound.played.length;
          for (var s = 0; s < 40; s += 2) {
            await tester.pump(const Duration(seconds: 2));
          }
          expect(sound.said.skip(said), isEmpty, reason: '${game.id}, level $level still talks after $quietBy s');
          expect(sound.played.skip(played), isEmpty, reason: '${game.id}, level $level still plays after $quietBy s');
          navigator.pop();
          await h.settle(3);
        }
      }
      expect(silent.where((g) => !_asksNothing.contains(g)), isEmpty, reason: 'these ask once, then wait in silence');
      await h.shutdown();
    });
  }

  testWidgets('FR-TOY-09: a touch brings the reminders back', (tester) async {
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'hundred', sound: sound, level: 1);
    await tester.pump(const Duration(seconds: 60));
    final quiet = sound.said.length;
    await tester.pump(const Duration(seconds: 60));
    expect(sound.said.length, quiet);
    await tester.tap(byId('hundred.ask.again'));
    for (var s = 0; s < 60; s++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(sound.said.length, quiet + 3, reason: 'asked again, and reminded twice');
    await h.shutdown();
  });

  testWidgets('FR-TOY-09: a touch anywhere brings the reminders back, and a pause lights up a pair', (tester) async {
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'memory', sound: sound, level: 1);
    final game = tester.state<MemoryGameState>(find.byType(MemoryGame));
    Future<void> wait() async {
      for (var s = 0; s < 60; s++) {
        await tester.pump(const Duration(seconds: 1));
      }
    }

    await wait();
    expect(sound.said, List.filled(3, VoiceLine.memoryAsk));
    expect({for (final i in game.debugHinted) game.debugDeck[i]}, hasLength(1));
    expect(game.debugHinted, hasLength(2));
    // The corner of the table: no card, no button.
    await tester.tapAt(const Offset(1900, 1060));
    await wait();
    expect(sound.said, hasLength(5), reason: 'reminded twice more');
    // The glowing pair found, the next one is hers to find.
    for (final i in game.debugHinted.toList()) {
      await tester.tap(byId('memory.card.$i'));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(seconds: 1));
    expect(game.debugHinted, isEmpty);
    await h.shutdown();
  });

  testWidgets('FR-TOY-09: Freeze Dance plays three songs by itself, then the buddy waits for a tap', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'freeze', sound: sound, level: 1);
    for (var s = 0; s < 240; s++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(sound.said.where((c) => c == VoiceLine.freezeDone), hasLength(3));
    expect(labelOf(tester, 'freeze.state'), 'Tap to dance again');
    await tester.tap(byId('freeze.buddy'));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(afterVoice(VoiceLine.freezeStart) + const Duration(milliseconds: 300));
    expect(labelOf(tester, 'freeze.state'), 'Dancing');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-TOY-09: Music Sequencer\'s beat rests after a minute alone, and her next touch brings it back', (tester) async {
    final handle = tester.ensureSemantics();
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'sequencer', sound: sound, level: 1);
    for (var s = 0; s < 70; s++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(labelOf(tester, 'seq.board'), 'Ready');
    final rested = sound.played.length;
    await tester.pump(const Duration(seconds: 5));
    expect(sound.played.length, rested);
    await tester.tap(byId('seq.track.dog'));
    await tester.pump(const Duration(seconds: 2));
    expect(labelOf(tester, 'seq.board'), startsWith('Step '));
    expect(sound.played.length, greaterThan(rested + 2));
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-TOY-09: when the display goes to its photos the game closes, silent, and only the time up to her last touch counts', (tester) async {
    var now = AppHarness.defaultNow.toUtc() as DateTime;
    final sound = RecordingSound();
    final h = await openToyboxGame(tester, 'sequencer', sound: sound, level: 1, overrides: [
      householdTimeProvider.overrideWithValue(HouseholdTime.named('America/Denver', clock: () => now)),
    ]);
    await tester.pump(const Duration(seconds: 5));
    now = now.add(const Duration(seconds: 90));
    await tester.tap(byId('seq.track.dog'));
    await tester.pump(const Duration(seconds: 1));
    now = now.add(const Duration(minutes: 5));
    h.container.read(displayProvider.notifier).startScreensaver();
    final before = sound.played.length + sound.said.length;
    await h.settle();
    expect(find.byType(GameScreen, skipOffstage: false), findsNothing);
    await tester.pump(const Duration(seconds: 30));
    expect(sound.played.length + sound.said.length, before, reason: 'nothing under the photos');
    final events = (await tester.runAsync(() => h.db.select(h.db.gameEvents).get()))!;
    expect([for (final e in events) (e.game, e.result, e.durationMs)], [('sequencer', 'played', 90000)]);
    h.container.read(displayProvider.notifier).wake();
    await h.settle();
    expect(byId('screen.toybox'), findsOneWidget, reason: 'the next touch finds the Toybox');
    await h.shutdown();
  });

  testWidgets('FR-TOY-05: "Two more minutes!" and the game take turns, and nothing talks over the goodnight', (tester) async {
    final sound = RecordingSound();
    final (h, kid) = await openToybox(tester, sound: sound);
    Future<void> played(String id, int minutes) async {
      final now = h.container.read(householdTimeProvider).nowMs();
      await h.write((w) => [w.op('game_events', id, {'profile_id': kid.id, 'game': 'memory', 'duration_ms': minutes * 60000, 'at_ms': now, 'result': 'win'}, kind: OpKind.insertOnly)]);
    }

    Future<NavigatorState> open() async {
      final navigator = Navigator.of(tester.element(find.byType(ToyboxScreen)), rootNavigator: true);
      unawaited(navigator.push<void>(PageRouteBuilder<void>(pageBuilder: (_, _, _) => GameScreen(game: gameById('letters')!, kid: kid))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      return navigator;
    }

    await h.write((w) => [settingOp(w, SettingKeys.toybox, ToyboxSettings(budgetMinutes: 15, pins: {'${kid.id}.letters': 1}).toJson())]);
    final navigator = await open();
    expect(sound.said, [VoiceLine.lettersHear]);
    final letter = tester.state<LettersGameState>(find.byType(LettersGame)).debugRound.letters.first.letter;
    await played('a', 13);
    // She goes on tapping while the time comes up: each letter is still heard.
    for (var s = 0; s < 6; s++) {
      await tester.tap(byId('letters.letter.$letter'));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(byId('game.timeleft'), findsOneWidget);
    expect(sound.said.toSet(), {VoiceLine.lettersHear, letterClip(letter)});
    await tester.pump(afterVoice(letterClip(letter)));
    expect(sound.said.last, VoiceLine.twoMinutes);
    navigator.pop();
    await h.settle();

    // Opened with two minutes left: the question waits for the warning.
    sound.said.clear();
    await open();
    expect(sound.said, [VoiceLine.twoMinutes]);
    await tester.pump(afterVoice(VoiceLine.twoMinutes));
    expect(sound.said, [VoiceLine.twoMinutes, VoiceLine.lettersHear]);

    await played('b', 2);
    for (var s = 0; s < 12 && sound.said.last != VoiceLine.sleeping; s++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(sound.said.last, VoiceLine.sleeping);
    for (var s = 0; s < 12; s++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(sound.said.last, VoiceLine.sleeping);
    await h.shutdown();
  });
}
