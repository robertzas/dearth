import 'dart:math' as math;

import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/toybox/games/counting.dart';
import 'package:dearth_app/features/toybox/games/monster.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// The Toybox's thinking games (SPEC FR-TOY-02): Counting Garden and Feed
/// the Monster, played through the Toybox on the demo household.
void main() {
  for (final size in const [Size(390, 844), Size(844, 390), Size(1080, 1920), Size(1920, 1080)]) {
    testWidgets('every thinking game lays out on a ${size.width.toInt()}×${size.height.toInt()} screen at its busiest level', (tester) async {
      await expectGamesLayOut(tester, const [('counting', 1), ('counting', 3), ('counting', 4), ('counting', 5), ('monster', 1), ('monster', 4)], size: size);
    });
  }
  group('Counting Garden', () {
    testWidgets('each bud blooms with its number on a rising note; a wrong “how many?” first makes the round “helped”', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'counting', sound: sound);
      final game = tester.state<CountingGameState>(find.byType(CountingGame));
      final n = game.debugCount;
      expect(n, inInclusiveRange(1, 3), reason: 'level 1 counts to three');
      expect(byId('counting.ask'), findsNothing, reason: 'count first');
      expectNoFallbackText(byId('screen.game'));
      for (var i = 0; i < n; i++) {
        await tester.tap(byId('counting.bud.$i'));
        await tester.pump(const Duration(milliseconds: 100));
        expect(labelOf(tester, 'counting.bud.$i'), 'Flower ${i + 1}');
      }
      final rates = [for (var i = 0; i < sound.played.length; i++) if (sound.played[i].$1 == Sfx.blip) sound.rates[i]];
      expect(rates.length, n);
      for (var i = 1; i < rates.length; i++) {
        expect(rates[i], greaterThan(rates[i - 1]), reason: 'each count sounds higher');
      }
      // Each bloom said its number; the question waits for the last one.
      expect(sound.said, [VoiceLine.countingStart, for (var i = 1; i <= n; i++) numberClip(i)]);
      await tester.pump(afterVoice(numberClip(n)));
      await h.settle(2);
      expect(byId('counting.ask'), findsOneWidget);
      expect(sound.said.last, VoiceLine.countingAsk);
      final wrong = n == 1 ? 2 : n - 1;
      await tester.tap(byId('counting.choice.$wrong'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.played.last.$1, Sfx.nope, reason: 'a gentle “uh-uh”');
      expect(sound.said.last, numberClip(wrong), reason: 'and the number she picked');
      await tester.tap(byId('counting.choice.$n'));
      await h.settle();
      expect(sound.said.last, countingYesClip(n), reason: '"Three flowers!"');
      expect(await toyboxRounds(h), [('counting', 1, 'miss')], reason: 'the second of two answers is given away');
      await tester.pump(const Duration(seconds: 3));
      await h.settle(2);
      expect(byId('counting.ask'), findsNothing, reason: 'a new bed of buds');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a flash round shows the flowers for a moment, then asks; right the first time is a win', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await openToyboxGame(tester, 'counting', level: 4);
      final game = tester.state<CountingGameState>(find.byType(CountingGame));
      expect(game.debugShowing, isTrue);
      expect(labelOf(tester, 'counting.bud.0'), 'Flower');
      await tester.pump(const Duration(milliseconds: 1800));
      await h.settle(2);
      expect(game.debugShowing, isFalse);
      expect(labelOf(tester, 'counting.bud.0'), 'Bud', reason: 'hidden under leaves');
      await tester.tap(byId('counting.choice.${game.debugCount}'));
      await h.settle();
      expect(await toyboxRounds(h), [('counting', 4, 'win')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('after a slip the garden counts with her, then asks again; the flash shows its flowers for it', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'counting', level: 4, sound: sound);
      final game = tester.state<CountingGameState>(find.byType(CountingGame));
      await tester.pump(const Duration(milliseconds: 1800));
      await h.settle(2);
      final n = game.debugCount;
      final wrong = [for (var i = 1; i <= 6; i++) if (i != n && byId('counting.choice.$i').evaluate().isNotEmpty) i].first;
      sound.said.clear();
      await tester.tap(byId('counting.choice.$wrong'));
      for (var i = 0; i < 100 && sound.said.lastOrNull != VoiceLine.countingAsk; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (sound.said.length == 2) expect((game.debugShowing, labelOf(tester, 'counting.bud.0')), (true, 'Flower 1'));
      }
      expect(sound.said, [numberClip(wrong), for (var i = 1; i <= n; i++) numberClip(i), VoiceLine.countingAsk]);
      expect(game.debugShowing, isFalse, reason: 'asked again as before');
      await tester.tap(byId('counting.choice.$n'));
      await h.settle();
      expect(await toyboxRounds(h), [('counting', 4, 'helped')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('the teens: a full ten-frame and some more, counted on from ten; she may answer before the count is through', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'counting', level: 5, sound: sound);
      final n = tester.state<CountingGameState>(find.byType(CountingGame)).debugCount;
      expect(n, inInclusiveRange(11, 15));
      for (var i = n - 1; i >= 0; i--) {
        await tester.tap(byId('counting.bud.$i'));
        await tester.pump(const Duration(milliseconds: 50));
      }
      final frame = {for (var i = 0; i < 10; i++) tester.getCenter(byId('counting.bud.$i')).dy.round()};
      expect(frame, hasLength(2), reason: 'two rows of five');
      for (var i = 10; i < n; i++) {
        expect(tester.getCenter(byId('counting.bud.$i')).dy, greaterThan(frame.reduce(math.max)), reason: 'some more, under it');
      }
      await tester.pump(afterVoice(numberClip(n)));
      await h.settle(2);
      final wrong = [for (var i = 11; i <= 15; i++) if (i != n && byId('counting.choice.$i').evaluate().isNotEmpty) i].first;
      sound.said.clear();
      await tester.tap(byId('counting.choice.$wrong'));
      await tester.pump(afterVoice(numberClip(wrong)) + const Duration(milliseconds: 100));
      expect(sound.said, [numberClip(wrong), numberClip(10)]);
      expect(labelOf(tester, 'counting.bud.0'), 'Flower 1', reason: 'numbered in order now');
      await tester.tap(byId('counting.choice.$n'));
      await tester.pump(const Duration(seconds: 2));
      expect(sound.said.last, countingYesClip(n), reason: 'the count stops there');
      await h.settle();
      expect(await toyboxRounds(h), [('counting', 5, 'helped')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('ten flowers fit a portrait display in two rows', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await openToyboxGame(tester, 'counting', level: 3, size: const Size(1080, 1920));
      final n = tester.state<CountingGameState>(find.byType(CountingGame)).debugCount;
      for (var i = 0; i < n; i++) {
        final r = tester.getRect(byId('counting.bud.$i'));
        expect(const Rect.fromLTWH(0, 0, 1080, 1920).contains(r.center), isTrue, reason: 'bud $i at $r');
      }
      final rows = {for (var i = 0; i < n; i++) tester.getCenter(byId('counting.bud.$i')).dy.round()};
      expect(rows.length, math.min(2, (n / 5).ceil()));
      await h.shutdown();
      handle.dispose();
    });
  });

  group('Feed the Monster', () {
    testWidgets('the monster munches what its sign shows and shakes its head at the rest; one refusal is still a win', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'monster', sound: sound);
      final round = tester.state<MonsterGameState>(find.byType(MonsterGame)).debugRound;
      expect(labelOf(tester, 'monster.sign'), 'Only ${round.rule.color} food', reason: 'level 1: one color');
      await tester.pump(const Duration(milliseconds: 300));
      expect(sound.said, [monsterRuleClip(round.rule)], reason: '"I only eat red food!"');
      expectNoFallbackText(byId('screen.game'));
      final wants = [for (var i = 0; i < round.tray.length; i++) if (round.rule.accepts(round.tray[i])) i];
      final refuses = [for (var i = 0; i < round.tray.length; i++) if (!round.rule.accepts(round.tray[i])) i];
      final plate = tester.getCenter(byId('monster.food.${refuses.first}'));

      await tester.tap(byId('monster.food.${refuses.first}'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(sound.played.last.$1, Sfx.nope);
      final named = emojiWordClip(round.tray[refuses.first].emoji)!;
      expect(sound.said.last, named, reason: 'what it is');
      await tester.pump(afterVoice(named));
      expect(sound.said.last, VoiceLine.monsterNo, reason: 'then no thanks');
      expect((tester.getCenter(byId('monster.food.${refuses.first}')) - plate).distance, lessThan(2), reason: 'back on its plate');

      for (final i in wants) {
        final before = sound.played.length;
        await tester.tap(byId('monster.food.$i'));
        await tester.pump(const Duration(milliseconds: 500));
        expect(sound.played.skip(before).map((p) => p.$1), contains(Sfx.munch), reason: round.tray[i].name);
        expect(labelOf(tester, 'monster.food.$i'), 'Eaten');
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(sound.said.last, VoiceLine.monsterFull, reason: 'the last one: "I\'m full!"');
      await h.settle();
      expect(await toyboxRounds(h), [('monster', 1, 'win')]);
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a second food it won\'t eat is named, and the monster says its rule again', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'monster', sound: sound, level: 2);
      final round = tester.state<MonsterGameState>(find.byType(MonsterGame)).debugRound;
      final refuses = [for (var i = 0; i < round.tray.length; i++) if (!round.rule.accepts(round.tray[i])) i];
      for (final (k, i) in refuses.take(2).indexed) {
        final named = emojiWordClip(round.tray[i].emoji)!;
        await tester.tap(byId('monster.food.$i'));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(afterVoice(named));
        expect(sound.said.sublist(sound.said.length - 2), [named, k == 0 ? VoiceLine.monsterNo : monsterRuleClip(round.rule)]);
      }
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a food dragged to the mouth is eaten; at the top level the sign asks for two things at once', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'monster', sound: sound, level: 4);
      final round = tester.state<MonsterGameState>(find.byType(MonsterGame)).debugRound;
      expect(labelOf(tester, 'monster.sign'), monsterSignLabel(round.rule));
      expect(monsterSignLabel(round.rule), anyOf(contains(' and '), matches(RegExp(r'^Only \w+ (fruit|vegetables|treats)$'))));
      final i = [for (var i = 0; i < round.tray.length; i++) if (round.rule.accepts(round.tray[i])) i].first;
      final from = tester.getCenter(byId('monster.food.$i')), to = tester.getCenter(byId('monster.mouth'));
      await tester.dragFrom(from, to - from);
      await tester.pump(const Duration(milliseconds: 300));
      expect(sound.played.map((p) => p.$1), contains(Sfx.munch));
      expect(labelOf(tester, 'monster.food.$i'), 'Eaten');
      await h.shutdown();
      handle.dispose();
    });

    test('the sign reads the rule the way a grown-up would say it', () {
      expect(monsterSignLabel(const MonsterRule(color: 'red')), 'Only red food');
      expect(monsterSignLabel(const MonsterRule(round: true)), 'Only round food');
      expect(monsterSignLabel(const MonsterRule(kind: 'vegetable')), 'Only vegetables');
      expect(monsterSignLabel(const MonsterRule(color: 'red', round: true)), 'Only red and round food');
      expect(monsterSignLabel(const MonsterRule(color: 'green', kind: 'fruit')), 'Only green fruit');
    });
  });
}
