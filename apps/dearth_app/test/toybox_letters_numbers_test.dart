import 'package:dearth_app/core/sound.dart';
import 'package:dearth_app/features/toybox/games/balance.dart';
import 'package:dearth_app/features/toybox/games/biglittle.dart';
import 'package:dearth_app/features/toybox/games/compare.dart';
import 'package:dearth_app/features/toybox/games/dots.dart';
import 'package:dearth_app/features/toybox/games/dots_pictures.dart';
import 'package:dearth_app/features/toybox/games/hear.dart';
import 'package:dearth_app/features/toybox/games/hop.dart';
import 'package:dearth_app/features/toybox/games/hundred.dart';
import 'package:dearth_app/features/toybox/games/sight.dart';
import 'package:dearth_app/features/toybox/games/spell.dart';
import 'package:dearth_app/features/toybox/games/tally.dart';
import 'package:dearth_app/features/toybox/games/zoo.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// The Toybox's number and letter games (SPEC FR-TOY-03, Appendix B),
/// played through the Toybox on the demo household. What they say is
/// checked by clip id.
void main() {
  for (final size in const [Size(390, 844), Size(844, 390), Size(1080, 1920), Size(1920, 1080)]) {
    testWidgets('every number and letter game lays out on a ${size.width.toInt()}×${size.height.toInt()} screen at its busiest level', (tester) async {
      await expectGamesLayOut(tester, const [('dots', 1), ('dots', 4), ('dots', 6), ('biglittle', 1), ('biglittle', 2), ('biglittle', 3), ('biglittle', 4), ('hop', 1), ('hop', 2), ('hop', 4), ('hop', 5), ('spell', 1), ('spell', 2), ('spell', 3), ('spell', 4), ('hear', 1), ('hear', 3), ('hear', 4), ('sight', 1), ('sight', 3), ('sight', 4), ('balance', 2), ('balance', 3), ('balance', 4), ('balance', 5), ('compare', 1), ('compare', 3), ('compare', 4), ('zoo', 1), ('zoo', 2), ('zoo', 3), ('tally', 1), ('tally', 2), ('tally', 3), ('tally', 4), ('hundred', 1), ('hundred', 3), ('hundred', 4), ('hundred', 5), ('hundred', 6)], size: size);
    });
  }

  group('Dot-to-Dot', () {
    DotsGameState game(WidgetTester tester) => tester.state<DotsGameState>(find.byType(DotsGame));

    /// The dots not yet joined, farthest from the next one first: wrong
    /// taps that can't be mistaken for the right one.
    List<String> wrongDots(DotsGameState s) {
      final r = s.debugRound;
      final g = DotGeometry.of(dotArtOf(r.picture.id), r.labels.length);
      final next = g.points[s.debugJoined];
      final away = [for (var i = s.debugJoined + 1; i < r.labels.length; i++) i]..sort((a, b) => (g.points[b] - next).distance.compareTo((g.points[a] - next).distance));
      return [for (final i in away) r.labels[i]];
    }

    test('FR-TOY-03: every picture, at every level, has its dots apart, in order and on the paper', () {
      expect(dotArts.keys.toSet(), {for (final p in kDotPictures) p.id}, reason: 'an outline for every picture');
      for (final id in dotArts.keys) {
        for (var level = 1; level <= 6; level++) {
          final n = dotLabels(level).length;
          final g = DotGeometry.of(dotArtOf(id), n);
          final why = '$id with $n dots';
          expect(g.points, hasLength(n), reason: why);
          expect(g.dots.first, 0, reason: '$why: dot 1 sits where the outline starts');
          for (var i = 1; i < n; i++) {
            expect(g.dots[i], greaterThan(g.dots[i - 1]), reason: '$why: the dots go round in order');
          }
          expect(g.minGap, greaterThanOrEqualTo(55), reason: why);
          // On the paper of a phone (either way up) and of both walls.
          for (final paper in const [Size(356, 690), Size(806, 270), Size(1016, 1740), Size(1856, 910)]) {
            final small = paper.shortestSide < 600;
            if (small && n > dotLabels(level, small: true).length) continue;
            final at = DotLayout.of(paper, g);
            expect(at.dot, lessThan(g.minGap * at.px), reason: '$why on $paper: the dots never touch');
            expect(at.dot, greaterThanOrEqualTo(small ? 18 : 48), reason: '$why on $paper');
            final sheet = Offset.zero & paper;
            for (final p in g.points) {
              final dot = Rect.fromCircle(center: at.at(p), radius: at.dot / 2);
              expect(sheet.contains(dot.topLeft) && sheet.contains(dot.bottomRight), isTrue, reason: '$why: $p is on the $paper paper');
            }
            final frame = Rect.fromPoints(at.at(g.art.frame.topLeft), at.at(g.art.frame.bottomRight));
            expect(sheet.contains(frame.topLeft) && sheet.contains(frame.bottomRight), isTrue, reason: '$why: the finished picture is on the $paper paper');
          }
        }
      }
      // The youngest get big dots: a tenth of the board.
      expect(dotDiameter(1, DotGeometry.of(dotArtOf('star'), 5)), greaterThanOrEqualTo(100));
      // Five dots on a star are its five points.
      final star = DotGeometry.of(dotArtOf('star'), 5);
      expect([for (final p in star.points) (p.dx.round(), p.dy.round())], [(500, 120), (890, 403), (741, 862), (259, 862), (110, 403)]);
    });

    testWidgets('FR-TOY-03: she joins the dots in order; each says its number, and the picture says what it is', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'dots', sound: sound, level: 1);
      final r = game(tester).debugRound;
      expect(r.labels, ['1', '2', '3', '4', '5']);
      expectNoFallbackText(byId('screen.game'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [VoiceLine.dotsNumbers]);
      expect(labelOf(tester, 'dots.ask'), 'Start at 1');
      expect(labelOf(tester, 'dots.board'), 'Join the dots: 0 of 5');
      for (final l in r.labels) {
        await tester.tap(byId('dots.dot.$l'));
        await tester.pump(const Duration(milliseconds: 100));
        expect(sound.said.last, numberClip(int.parse(l)));
        expect(labelOf(tester, 'dots.dot.$l'), '$l, joined');
      }
      expect(labelOf(tester, 'dots.board'), 'Join the dots: 5 of 5');
      // A note per dot, climbing.
      final notes = [
        for (var i = 0; i < sound.played.length; i++)
          if (sound.played[i].$1 == Sfx.xylophone) sound.rates[i],
      ];
      expect(notes, hasLength(5));
      for (var i = 1; i < notes.length; i++) {
        expect(notes[i], greaterThan(notes[i - 1]));
      }
      // The line closes the shape, and the picture says what it is.
      await tester.pump(const Duration(milliseconds: 900));
      expect(sound.said.last, dotsDoneClip(r.picture));
      expect(labelOf(tester, 'dots.ask'), "It's ${r.picture.phrase}!");
      expect(labelOf(tester, 'dots.board'), "It's ${r.picture.phrase}!");
      expect(sound.played.where((p) => p.$1 == Sfx.xylophone), hasLength(9), reason: 'and a run up the scale as it closes');
      await tester.pump(const Duration(milliseconds: 1600));
      await h.settle();
      expect(await toyboxRounds(h), [('dots', 1, 'win')]);
      // Then a new picture, not the same one.
      await tester.pump(const Duration(seconds: 4));
      expect(game(tester).debugJoined, 0);
      expect(game(tester).debugRound.picture, isNot(r.picture));
      expect(labelOf(tester, 'dots.board'), 'Join the dots: 0 of 5');
      await tester.pump(const Duration(seconds: 3));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a wrong dot wiggles and the voice says which to find; after two, the next dot glows', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'dots', sound: sound, level: 2);
      final r = game(tester).debugRound;
      expect(r.labels, hasLength(10));
      await tester.pump(const Duration(milliseconds: 700));
      final wrong = wrongDots(game(tester));
      await tester.tap(byId('dots.dot.${wrong[0]}'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.played.last.$1, Sfx.nope);
      expect(sound.said.last, findNumberClip(1));
      expect(labelOf(tester, 'dots.dot.1'), '1');
      await tester.tap(byId('dots.dot.${wrong[1]}'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(labelOf(tester, 'dots.dot.1'), '1, next');
      await tester.tap(byId('dots.dot.1'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(labelOf(tester, 'dots.dot.1'), '1, joined');
      expect(game(tester).debugHint, isFalse);
      expect(labelOf(tester, 'dots.ask'), 'What comes after 1?');
      // The speaker says which dot is next; that isn't a slip.
      await tester.tap(byId('dots.ask.again'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.said.last, findNumberClip(2));
      await tester.tap(byId('dots.dot.${wrongDots(game(tester)).first}'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(game(tester).debugSlips, 3);
      for (final l in r.labels.skip(1)) {
        await tester.tap(byId('dots.dot.$l'));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(milliseconds: 2600));
      await h.settle();
      // Three slips in ten dots: helped (a win allows two).
      expect(await toyboxRounds(h), [('dots', 2, 'helped')]);
      await tester.pump(const Duration(seconds: 6));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('she can draw through the dots in one stroke', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'dots', sound: sound, level: 1);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(milliseconds: 700));
      final at = [for (final l in r.labels) tester.getCenter(byId('dots.dot.$l'))];
      final finger = await tester.startGesture(at.first);
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 1; i < at.length; i++) {
        for (var k = 1; k <= 6; k++) {
          await finger.moveTo(Offset.lerp(at[i - 1], at[i], k / 6)!);
          await tester.pump(const Duration(milliseconds: 16));
        }
      }
      await finger.up();
      expect(game(tester).debugJoined, 5);
      expect(game(tester).debugSlips, 0);
      expect(sound.said.where((c) => c.startsWith('num_')), [for (final l in r.labels) numberClip(int.parse(l))]);
      await tester.pump(const Duration(milliseconds: 2600));
      await h.settle();
      expect(await toyboxRounds(h), [('dots', 1, 'win')]);
      await tester.pump(const Duration(seconds: 6));
      await h.shutdown();
    });

    testWidgets('touching a dot she has already joined is never a slip', (tester) async {
      final h = await openToyboxGame(tester, 'dots', level: 1);
      await tester.pump(const Duration(milliseconds: 700));
      for (final l in ['1', '1', '2', '1', '2']) {
        await tester.tap(byId('dots.dot.$l'));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(game(tester).debugJoined, 2);
      expect(game(tester).debugSlips, 0);
      await tester.pump(const Duration(seconds: 2));
      await h.shutdown();
    });

    testWidgets('letters: A to M, each joined letter says its name, and a wrong one asks for the next', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'dots', sound: sound, level: 5);
      final r = game(tester).debugRound;
      expect(r.letters, isTrue);
      expect(r.labels.first, 'A');
      expect(r.labels.last, 'M');
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [VoiceLine.dotsLetters]);
      expect(labelOf(tester, 'dots.ask'), 'Start at A');
      await tester.tap(byId('dots.dot.A'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.said.last, letterNameClip('A'));
      await tester.tap(byId('dots.dot.${wrongDots(game(tester)).first}'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.said.last, findLetterClip('B'));
      expect(labelOf(tester, 'dots.ask'), 'What comes after A?');
      await tester.pump(const Duration(seconds: 2));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('A to Z on a wall; a phone stops at M, its dots big enough to read and to hit', (tester) async {
      final handle = tester.ensureSemantics();
      for (final (size, last, dot) in const [(Size(1920, 1080), 'Z', 48), (Size(390, 844), 'M', 28), (Size(844, 390), 'M', 20)]) {
        final h = await openToyboxGame(tester, 'dots', level: 6, size: size);
        expect(game(tester).debugRound.labels.last, last, reason: '$size');
        expect(tester.getSize(byId('dots.dot.A')).width, greaterThanOrEqualTo(dot), reason: '$size');
        await h.shutdown();
      }
      handle.dispose();
    });

    testWidgets('a long pause shows the next dot and says it again, without counting a slip', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'dots', sound: sound, level: 1);
      await tester.pump(const Duration(milliseconds: 700));
      expect(labelOf(tester, 'dots.dot.1'), '1');
      await tester.pump(const Duration(seconds: 9));
      expect(sound.said, [VoiceLine.dotsNumbers, VoiceLine.dotsNumbers]);
      expect(labelOf(tester, 'dots.dot.1'), '1, next');
      await tester.tap(byId('dots.dot.1'));
      await tester.pump(const Duration(seconds: 10));
      expect(sound.said.last, findNumberClip(2));
      expect(labelOf(tester, 'dots.dot.2'), '2, next');
      expect(game(tester).debugSlips, 0);
      await h.shutdown();
      handle.dispose();
    });
  });

  group('Big & Little Letters', () {
    BigLittleGameState game(WidgetTester tester) => tester.state<BigLittleGameState>(find.byType(BigLittleGame));

    /// Taps small [letter], then the card of [capital].
    Future<void> pair(WidgetTester tester, String letter, String capital) async {
      final r = game(tester).debugRound;
      await tester.tap(byId('biglittle.little.${r.tray.indexOf(letter)}'));
      await tester.pump();
      await tester.tap(byId('biglittle.big.${r.letters.indexOf(capital)}'));
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('FR-TOY-03: each small letter finds its capital and the voice names the pair', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'biglittle', sound: sound, level: 1);
      final r = game(tester).debugRound;
      expect(r.letters, hasLength(3));
      expectNoFallbackText(byId('screen.game'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [VoiceLine.bigLittleStart]);
      expect(labelOf(tester, 'biglittle.ask'), 'Little letters find big letters');
      expect(labelOf(tester, 'biglittle.big.0'), 'Big ${r.letters[0].toUpperCase()}');
      expect(labelOf(tester, 'biglittle.little.0'), 'Little ${r.tray[0]}');
      for (final l in r.letters) {
        await pair(tester, l, l);
        expect(labelOf(tester, 'biglittle.big.${r.letters.indexOf(l)}'), 'Big ${l.toUpperCase()}, little $l');
        expect(labelOf(tester, 'biglittle.little.${r.tray.indexOf(l)}'), 'Little $l, home');
      }
      expect(labelOf(tester, 'biglittle.ask'), 'All found!');
      // Tapping a small letter says its name; a pair names both letters.
      expect(sound.said, [VoiceLine.bigLittleStart, for (final l in r.letters) ...[letterNameClip(l), bigLittleClip(l)]]);
      // The last pair is said in full before the cheer.
      await tester.pump(afterVoice(bigLittleClip(r.letters.last)));
      await h.settle();
      expect(sound.said.last, VoiceLine.bigLittleDone);
      expect(await toyboxRounds(h), [('biglittle', 1, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      expect(game(tester).debugRound.letters.toSet(), isNot(r.letters.toSet()), reason: 'new letters next round');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('she can drag a small letter onto its capital; dropped short, it floats back', (tester) async {
      final h = await openToyboxGame(tester, 'biglittle', level: 1);
      final r = game(tester).debugRound;
      final l = r.letters.first;
      final token = byId('biglittle.little.${r.tray.indexOf(l)}');
      final from = tester.getCenter(token);
      final card = tester.getCenter(byId('biglittle.big.0'));
      await tester.dragFrom(from, (card - from) * 0.3);
      await tester.pump(const Duration(milliseconds: 500));
      expect(labelOf(tester, 'biglittle.little.${r.tray.indexOf(l)}'), 'Little $l');
      expect(tester.getCenter(token), offsetMoreOrLessEquals(from, epsilon: 1));
      await tester.dragFrom(from, card - from);
      await tester.pump(const Duration(milliseconds: 500));
      expect(labelOf(tester, 'biglittle.big.0'), 'Big ${l.toUpperCase()}, little $l');
      await tester.pump(const Duration(seconds: 1));
      await h.shutdown();
    });

    testWidgets('b, d, p and q: a wrong card wiggles and names the letter she holds; two slips are helped', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'biglittle', sound: sound, level: 3);
      final r = game(tester).debugRound;
      expect(r.letters.toSet(), {'b', 'd', 'p', 'q'});
      await tester.pump(const Duration(milliseconds: 700));
      final l = r.letters.first, wrong = r.letters[1];
      await pair(tester, l, wrong);
      expect(sound.played.map((p) => p.$1), contains(Sfx.nope));
      expect(sound.said.last, letterNameClip(l));
      expect(labelOf(tester, 'biglittle.big.1'), 'Big ${wrong.toUpperCase()}', reason: 'nothing paired');
      await pair(tester, l, wrong);
      for (final x in r.letters) {
        await pair(tester, x, x);
      }
      await tester.pump(afterVoice(bigLittleClip(r.letters.last)));
      await h.settle();
      expect(await toyboxRounds(h), [('biglittle', 3, 'helped')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
    });

    testWidgets('a long pause nudges the next small letter and says its name, without a slip', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'biglittle', sound: sound, level: 2);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(seconds: 13));
      expect(sound.said.last, letterNameClip(r.tray.first));
      await pair(tester, r.tray.first, r.tray.first);
      expect(sound.said.last, bigLittleClip(r.tray.first));
      await h.shutdown();
    });
  });

  group('Frog Hop', () {
    HopGameState game(WidgetTester tester) => tester.state<HopGameState>(find.byType(HopGame));

    /// Plays out every hop frame by frame, as a screen would: the hop starts
    /// on the frame after the tap, and each pad's note plays as it lands.
    Future<void> fly(WidgetTester tester, HopRound r) async {
      await tester.pump();
      for (var i = 0; i < r.hops; i++) {
        await tester.pump(HopGameState.hopTime);
      }
      await tester.pump(const Duration(milliseconds: 200));
    }

    testWidgets('FR-TOY-03: "Hop to …": the right pad sends the frog there a pad at a time, and it says where it landed', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hop', sound: sound, level: 1);
      final r = game(tester).debugRound;
      expect(r.mode, HopMode.find);
      expectNoFallbackText(byId('screen.game'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [hopAskClip(r)]);
      expect(labelOf(tester, 'hop.ask'), 'Hop to ${r.target}');
      expect(labelOf(tester, 'hop.pad.${r.from}'), '${r.from}, frog');
      expect(labelOf(tester, 'hop.frog'), 'Frog on ${r.from}');
      await tester.tap(byId('hop.pad.${r.target}'));
      await fly(tester, r);
      // A note for every pad it lands on, rising as the numbers grow.
      // Only the notes: the landing cheer has a rate too.
      final rates = [for (var i = 0; i < sound.played.length; i++) if (sound.played[i].$1 == Sfx.xylophone) sound.rates[i]];
      expect(rates, hasLength(r.hops));
      final rising = <double>[...rates]..sort();
      expect(rates, r.target > r.from ? rising : rising.reversed.toList());
      expect(sound.said.last, numberClip(r.target));
      expect(labelOf(tester, 'hop.ask'), 'Landed on ${r.target}!');
      expect(labelOf(tester, 'hop.pad.${r.target}'), '${r.target}, frog');
      await h.settle();
      expect(await toyboxRounds(h), [('hop', 1, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      expect(labelOf(tester, 'hop.ask'), isNot('Landed on ${r.target}!'), reason: 'a new round');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a wrong pad wiggles and says its number; after two, the right pad glows and the round is a miss', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hop', sound: sound, level: 3);
      final r = game(tester).debugRound;
      expect(r.mode, isIn([HopMode.oneMore, HopMode.oneLess]));
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [hopAskClip(r)]);
      final wrong = [for (var n = 0; n < r.pads; n++) n].firstWhere((n) => n != r.target && n != r.from);
      for (var i = 0; i < 2; i++) {
        await tester.tap(byId('hop.pad.$wrong'));
        await tester.pump(const Duration(milliseconds: 400));
        expect(sound.said.last, numberClip(wrong));
      }
      expect(sound.played.where((p) => p.$1 == Sfx.nope), hasLength(2));
      expect(labelOf(tester, 'hop.frog'), 'Frog on ${r.from}', reason: 'a wrong pad never moves the frog');
      await tester.tap(byId('hop.pad.${r.target}'));
      await fly(tester, r);
      await h.settle();
      expect(await toyboxRounds(h), [('hop', 3, 'miss')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
    });

    testWidgets('adding: "3 and 2 more" hops the frog the extra pads from where it sits, counting the hops aloud', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hop', sound: sound, level: 4);
      final r = game(tester).debugRound;
      expect(r.mode, HopMode.add);
      await tester.pump(const Duration(milliseconds: 700));
      expect(labelOf(tester, 'hop.ask'), '${r.from} and ${r.hops} more');
      expect(sound.said, [hopAskClip(r)]);
      await tester.tap(byId('hop.pad.${r.target}'));
      for (var i = 0; i < r.hops * 10 + 15; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(sound.said.skip(1), [for (var k = 1; k <= r.hops; k++) numberClip(k), numberClip(r.target)], reason: 'one, two, then where it landed');
      expect(sound.played.where((p) => p.$1 == Sfx.xylophone), hasLength(r.hops));
      expect(labelOf(tester, 'hop.frog'), 'Frog on ${r.target}');
      await h.settle();
      expect(await toyboxRounds(h), [('hop', 4, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
    });

    testWidgets('the top level is a line from ten to twenty', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hop', sound: sound, level: 5);
      final r = game(tester).debugRound;
      expect((byId('hop.pad.9').evaluate().length, byId('hop.pad.21').evaluate().length), (0, 0));
      for (var n = 10; n <= 20; n++) {
        expect(labelOf(tester, 'hop.pad.$n'), n == r.from ? '$n, frog' : '$n');
      }
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [hopAskClip(r)]);
      await tester.tap(byId('hop.pad.${r.target}'));
      await fly(tester, r);
      expect(sound.said.last, numberClip(r.target));
      expect(labelOf(tester, 'hop.ask'), 'Landed on ${r.target}!');
      await h.settle();
      expect(await toyboxRounds(h), [('hop', 5, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a long pause asks again without counting a slip', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hop', sound: sound, level: 2);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(seconds: 13));
      expect(sound.said, [hopAskClip(r), hopAskClip(r)]);
      await tester.tap(byId('hop.pad.${r.target}'));
      await fly(tester, r);
      await h.settle();
      expect(await toyboxRounds(h), [('hop', 2, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
    });
  });

  group('Word Builder', () {
    SpellGameState game(WidgetTester tester) => tester.state<SpellGameState>(find.byType(SpellGame));

    /// Fills every open slot with its tile, left to right.
    Future<void> build(WidgetTester tester) async {
      while (game(tester).debugActive != null) {
        await tester.tap(byId('spell.tile.${game(tester).debugTile()}'));
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    /// The word read back sound by sound, then the word, then the round.
    Future<void> blend(WidgetTester tester) async {
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    testWidgets('FR-TOY-03: the first sound is missing; its tile fills the slot, then the word is read back sound by sound', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'spell', sound: sound, level: 1);
      final r = game(tester).debugRound;
      final word = r.letters;
      expect(r.missing, [0]);
      expectNoFallbackText(byId('screen.game'));
      // The word, then once it has finished, what to do.
      await tester.pump(const Duration(seconds: 3));
      expect(sound.said, [r.word.clip, VoiceLine.spellMissing]);
      expect(labelOf(tester, 'spell.ask'), 'Which sound is missing in $word?');
      expect(labelOf(tester, 'spell.picture'), word);
      expect(labelOf(tester, 'spell.slot.0'), 'Slot 1: empty, next');
      expect(labelOf(tester, 'spell.slot.1'), 'Slot 2: ${word[1]}');
      final right = game(tester).debugTile();
      expect(labelOf(tester, 'spell.tile.$right'), 'Letter ${word[0]}');
      sound.said.clear();
      await tester.tap(byId('spell.tile.$right'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(sound.said, [soundClip(word[0])], reason: 'every tile says its sound');
      expect(labelOf(tester, 'spell.slot.0'), 'Slot 1: ${word[0]}');
      expect(labelOf(tester, 'spell.tile.$right'), 'Letter ${word[0]}, placed');
      expect(labelOf(tester, 'spell.ask'), 'You built $word!');
      await blend(tester);
      expect(sound.said.take(word.length + 2), [soundClip(word[0]), for (final l in word.split('')) soundClip(l), r.word.clip]);
      await h.settle();
      expect(await toyboxRounds(h), [('spell', 1, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      expect(labelOf(tester, 'spell.ask'), isNot('You built $word!'), reason: 'a new round');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a wrong tile says its sound and wiggles back; slips make the round "helped", then a miss', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'spell', sound: sound, level: 3);
      final r = game(tester).debugRound;
      expect(r.missing, [0, 1, 2]);
      expect(labelOf(tester, 'spell.ask'), 'Build ${r.letters}');
      await tester.pump(const Duration(seconds: 3));
      expect(sound.said.last, VoiceLine.spellBuild);
      final wrong = game(tester).debugTile(right: false);
      await tester.tap(byId('spell.tile.$wrong'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(sound.said.last, soundClip(r.tiles[wrong]));
      expect(sound.played.where((p) => p.$1 == Sfx.nope), hasLength(1));
      expect(labelOf(tester, 'spell.tile.$wrong'), 'Letter ${r.tiles[wrong]}', reason: 'back in the tray');
      expect(labelOf(tester, 'spell.slot.0'), 'Slot 1: empty, next');
      await build(tester);
      expect(labelOf(tester, 'spell.slot.2'), 'Slot 3: ${r.letters[2]}');
      await blend(tester);
      await h.settle();
      expect(await toyboxRounds(h), [('spell', 3, 'helped')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('four-letter words: a slip per word is still a win', (tester) async {
      final h = await openToyboxGame(tester, 'spell', level: 4);
      final r = game(tester).debugRound;
      expect(r.letters, hasLength(4));
      expect(r.tiles, hasLength(5));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tap(byId('spell.tile.${game(tester).debugTile(right: false)}'));
      await tester.pump(const Duration(milliseconds: 600));
      await build(tester);
      await blend(tester);
      await h.settle();
      expect(await toyboxRounds(h), [('spell', 4, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
    });

    testWidgets('a tile dragged onto the open slot goes in; dropped far away, it floats back', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'spell', sound: sound, level: 2);
      final r = game(tester).debugRound;
      // The last sound or the middle one, by chance.
      final slot = r.missing.single;
      final right = game(tester).debugTile();
      final tile = byId('spell.tile.$right');
      // Nowhere near a slot: back to the tray. (A short slide is a tap she
      // meant, and would put it in: this one goes a tile's width away.)
      await tester.drag(tile, Offset(0, tester.getSize(byId('spell.slot.$slot')).height * 0.8));
      await tester.pump(const Duration(milliseconds: 500));
      expect(labelOf(tester, 'spell.tile.$right'), 'Letter ${r.letters[slot]}');
      expect(sound.said, contains(soundClip(r.letters[slot])), reason: 'picking it up says its sound');
      final to = tester.getCenter(byId('spell.slot.$slot'));
      await tester.dragFrom(tester.getCenter(tile), to - tester.getCenter(tile));
      await tester.pump(const Duration(milliseconds: 500));
      expect(labelOf(tester, 'spell.slot.$slot'), 'Slot ${slot + 1}: ${r.letters[slot]}');
      await blend(tester);
      await h.settle();
      expect(await toyboxRounds(h), [('spell', 2, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a long pause says the sound she needs, without counting a slip', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'spell', sound: sound, level: 1);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(seconds: 13));
      expect(sound.said.last, soundClip(r.letters[0]));
      await build(tester);
      await blend(tester);
      await h.settle();
      expect(await toyboxRounds(h), [('spell', 1, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
    });
  });

  group('Hear the Sound', () {
    HearGameState game(WidgetTester tester) => tester.state<HearGameState>(find.byType(HearGame));

    testWidgets('FR-TOY-03: the parrot says a sound; the letter that makes it says its name, sound and picture', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hear', sound: sound, level: 1);
      final r = game(tester).debugRound;
      expect(r.choices, hasLength(2));
      expectNoFallbackText(byId('screen.game'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [hearAskClip(r.answer)]);
      expect(labelOf(tester, 'hear.ask'), 'Which letter says ${r.answer}?');
      // The parrot says just the sound.
      await tester.tap(byId('hear.parrot'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(sound.said.last, soundClip(r.answer));
      await tester.tap(byId('hear.letter.${r.answer}'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(sound.said.last, letterClip(r.answer));
      expect(labelOf(tester, 'hear.ask'), 'You found ${r.answer}!');
      expect(labelOf(tester, 'hear.letter.${r.answer}'), 'Letter ${r.answer}, found');
      await h.settle();
      expect(await toyboxRounds(h), [('hear', 1, 'win')]);
      await tester.pump(const Duration(seconds: 5));
      expect(labelOf(tester, 'hear.ask'), isNot('You found ${r.answer}!'), reason: 'a new round');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a wrong letter says its own sound and wiggles; two slips light the answer and make a miss', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hear', sound: sound, level: 3);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(milliseconds: 700));
      final wrong = r.choices.where((c) => c != r.answer).toList();
      expect(wrong, hasLength(2));
      for (final w in wrong) {
        await tester.tap(byId('hear.letter.$w'));
        await tester.pump(const Duration(milliseconds: 400));
        expect(sound.said.last, soundClip(w), reason: 'she hears how it differs');
      }
      expect(sound.played.where((p) => p.$1 == Sfx.nope), hasLength(2));
      await tester.tap(byId('hear.letter.${r.answer}'));
      await tester.pump(const Duration(milliseconds: 300));
      await h.settle();
      expect(await toyboxRounds(h), [('hear', 3, 'miss')]);
      await tester.pump(const Duration(seconds: 5));
      await h.shutdown();
    });

    testWidgets('sh, ch and th: two letters on one tile, and the reward names both', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hear', sound: sound, level: 4);
      final r = game(tester).debugRound;
      expect(r.digraph, isTrue);
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [hearAskClip(r.answer)]);
      // The near miss: its first letter alone.
      await tester.tap(byId('hear.letter.${r.answer[0]}'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(sound.said.last, soundClip(r.answer[0]));
      await tester.tap(byId('hear.letter.${r.answer}'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(sound.said.last, hearYesClip(r.answer));
      await h.settle();
      expect(await toyboxRounds(h), [('hear', 4, 'helped')]);
      await tester.pump(const Duration(seconds: 5));
      await h.shutdown();
    });

    testWidgets('a long pause has the parrot ask again, without counting a slip', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hear', sound: sound, level: 2);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(seconds: 13));
      expect(sound.said, [hearAskClip(r.answer), hearAskClip(r.answer)]);
      await tester.tap(byId('hear.letter.${r.answer}'));
      await tester.pump(const Duration(milliseconds: 300));
      await h.settle();
      expect(await toyboxRounds(h), [('hear', 2, 'win')]);
      await tester.pump(const Duration(seconds: 5));
      await h.shutdown();
    });
  });

  group('Sight Words', () {
    SightGameState game(WidgetTester tester) => tester.state<SightGameState>(find.byType(SightGame));

    testWidgets('FR-TOY-03: "Find the word …": the right sign brings the bus, and the word is read', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'sight', sound: sound, level: 1);
      final r = game(tester).debugRound;
      final i = r.signs.indexOf(r.word);
      expectNoFallbackText(byId('screen.game'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [sightAskClip(r.word)]);
      expect(labelOf(tester, 'sight.ask'), 'Find the word ${r.word}');
      expect(labelOf(tester, 'sight.sign.$i'), 'Sign: ${r.word}');
      expect(labelOf(tester, 'sight.bus'), 'Bus waiting');
      await tester.tap(byId('sight.sign.$i'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(labelOf(tester, 'sight.ask'), 'You found ${r.word}!');
      // The bus drives to the sign, then the word is read.
      await tester.pump(const Duration(milliseconds: 1200));
      expect(labelOf(tester, 'sight.bus'), 'Bus at ${r.word}');
      expect(tester.getCenter(byId('sight.bus')).dx, moreOrLessEquals(tester.getCenter(byId('sight.sign.$i')).dx, epsilon: 2));
      expect(sound.said.last, sightWordClip(r.word));
      expect(labelOf(tester, 'sight.sign.$i'), 'Sign: ${r.word}, found');
      await h.settle();
      expect(await toyboxRounds(h), [('sight', 1, 'win')]);
      await tester.pump(const Duration(milliseconds: 1500));
      expect(sound.said.where((c) => c == sightWordClip(r.word)), hasLength(2), reason: 'once more, with the sign in sight');
      await tester.pump(const Duration(milliseconds: 2500));
      expect(labelOf(tester, 'sight.ask'), isNot('You found ${r.word}!'), reason: 'a new round');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a wrong sign reads itself out and wiggles; the bus stays put; two slips make a miss', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'sight', sound: sound, level: 3);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(milliseconds: 700));
      final wrong = [for (var i = 0; i < r.signs.length; i++) if (r.signs[i] != r.word) i].take(2);
      for (final w in wrong) {
        await tester.tap(byId('sight.sign.$w'));
        await tester.pump(const Duration(milliseconds: 600));
        expect(sound.said.last, sightWordClip(r.signs[w]), reason: 'a slip is still reading');
      }
      expect(sound.played.where((p) => p.$1 == Sfx.nope), hasLength(2));
      expect(labelOf(tester, 'sight.bus'), 'Bus waiting');
      await tester.tap(byId('sight.sign.${r.signs.indexOf(r.word)}'));
      await tester.pump(const Duration(milliseconds: 1300));
      await h.settle();
      expect(await toyboxRounds(h), [('sight', 3, 'miss')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a sign she taps while the bus stands there has the voice: the word is not said over it', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'sight', sound: sound, level: 1);
      final r = game(tester).debugRound;
      final other = r.signs.indexWhere((s) => s != r.word);
      await tester.pump(const Duration(milliseconds: 700));
      await tester.tap(byId('sight.sign.${r.signs.indexOf(r.word)}'));
      await tester.pump(const Duration(milliseconds: 1200));
      await tester.tap(byId('sight.sign.$other'));
      await tester.pump(const Duration(milliseconds: 1500));
      expect(sound.said, [sightAskClip(r.word), sightWordClip(r.word), sightWordClip(r.signs[other])]);
      await h.settle();
      await tester.pump(const Duration(seconds: 4));
      expect(game(tester).debugRound.word, isNot(r.word), reason: 'and the next round still comes');
      await h.shutdown();
    });

    testWidgets('labels: two words on a sign, asked for as words', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'sight', sound: sound, level: 4);
      final r = game(tester).debugRound;
      expect(r.word, contains(' '));
      await tester.pump(const Duration(milliseconds: 700));
      expect(labelOf(tester, 'sight.ask'), 'Find the words ${r.word}');
      expect(sound.said, [sightAskClip(r.word)]);
      await tester.tap(byId('sight.sign.${r.signs.indexOf(r.word)}'));
      await tester.pump(const Duration(milliseconds: 1300));
      expect(sound.said.last, sightWordClip(r.word));
      await h.settle();
      expect(await toyboxRounds(h), [('sight', 4, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a long pause asks again without counting a slip', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'sight', sound: sound, level: 2);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(seconds: 13));
      expect(sound.said, [sightAskClip(r.word), sightAskClip(r.word)]);
      await tester.tap(byId('sight.sign.${r.signs.indexOf(r.word)}'));
      await tester.pump(const Duration(milliseconds: 1300));
      await h.settle();
      expect(await toyboxRounds(h), [('sight', 2, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
    });
  });

  group('Banana Balance', () {
    BalanceGameState game(WidgetTester tester) => tester.state<BalanceGameState>(find.byType(BalanceGame));
    String sideOf(bool left) => 'balance.side.${left ? 'left' : 'right'}';

    testWidgets('FR-TOY-03: the side with more goes down, the monkey hops, and the voice says why', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'balance', sound: sound, level: 1);
      final r = game(tester).debugRound;
      expectNoFallbackText(byId('screen.game'));
      await tester.pump(const Duration(milliseconds: 800));
      expect(sound.said, [VoiceLine.balanceAsk]);
      expect(labelOf(tester, 'balance.ask'), 'Which side has more?');
      expect(labelOf(tester, 'balance.side.left'), 'Left: ${r.left.count} banana${r.left.count == 1 ? '' : 's'}');
      expect(game(tester).debugTilt, 0);
      await tester.tap(byId(sideOf(r.leftMore)));
      await tester.pump(const Duration(milliseconds: 600));
      expect(game(tester).debugTilt, r.leftMore ? lessThan(0) : greaterThan(0), reason: 'the heavier side goes down');
      expect(sound.said.last, balanceMoreClip(r.more, r.fewer));
      expect(labelOf(tester, 'balance.ask'), '${r.more} is more than ${r.fewer}');
      expect(labelOf(tester, sideOf(r.leftMore)), endsWith(', more'));
      await h.settle();
      expect(await toyboxRounds(h), [('balance', 1, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      expect(game(tester).debugTilt, 0, reason: 'level again for the next round');
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('the wrong side wiggles, says how many it has, and the plank stays level; the round is a miss', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'balance', sound: sound, level: 2);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(milliseconds: 800));
      await tester.tap(byId(sideOf(!r.answerLeft)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(sound.said.last, numberClip((r.answerLeft ? r.right : r.left).count));
      expect(sound.played.where((p) => p.$1 == Sfx.nope), hasLength(1));
      expect(game(tester).debugTilt, 0);
      await tester.tap(byId(sideOf(r.answerLeft)));
      await tester.pump(const Duration(milliseconds: 600));
      await h.settle();
      expect(await toyboxRounds(h), [('balance', 2, 'miss')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('"Which side has fewer?": the lighter side is right, and the heavier one still goes down', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'balance', sound: sound, level: 2);
      // Asked by chance: play until it comes up, right and wrong by turns, so
      // the level stays where it is.
      var played = 0;
      for (; played < 30 && game(tester).debugRound.ask != BalanceAsk.fewer; played++) {
        await tester.pump(const Duration(milliseconds: 800));
        if (played.isOdd) await tester.tap(byId(sideOf(!game(tester).debugRound.answerLeft)));
        await tester.tap(byId(sideOf(game(tester).debugRound.answerLeft)));
        await tester.pump(const Duration(milliseconds: 600));
        await h.settle();
        await tester.pump(const Duration(seconds: 4));
      }
      final r = game(tester).debugRound;
      expect(r.ask, BalanceAsk.fewer);
      await tester.pump(const Duration(milliseconds: 800));
      expect(sound.said.last, VoiceLine.balanceFewer);
      expect(labelOf(tester, 'balance.ask'), 'Which side has fewer?');
      await tester.tap(byId(sideOf(!r.leftMore)));
      await tester.pump(const Duration(milliseconds: 600));
      expect(game(tester).debugTilt, r.leftMore ? lessThan(0) : greaterThan(0));
      expect(labelOf(tester, sideOf(!r.leftMore)), endsWith(', fewer'));
      expect(sound.said.last, balanceMoreClip(r.more, r.fewer));
      await h.settle();
      expect((await toyboxRounds(h)).where((e) => e == ('balance', 2, 'win')), hasLength((played + 1) ~/ 2 + 1));
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('the top level: each tap on the basket counts a banana on until it balances; one too many tips it, and comes off again', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'balance', sound: sound, level: 5);
      final r = game(tester).debugRound;
      expectNoFallbackText(byId('screen.game'));
      await tester.pump(const Duration(milliseconds: 800));
      expect(sound.said, [VoiceLine.balanceBuild]);
      expect(labelOf(tester, 'balance.ask'), 'Put on bananas until it balances');
      expect(game(tester).debugTilt, lessThan(0), reason: 'the load is heavier');
      var tilt = game(tester).debugTilt;
      for (var n = r.right.count + 1; n <= r.left.count + 1; n++) {
        await tester.tap(byId('balance.basket'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(byId('balance.basket'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(game(tester).debugMine, n, reason: 'a quick second tap puts on no other');
        expect(sound.said.last, numberClip(n));
        expect(game(tester).debugTilt, greaterThan(tilt), reason: 'each one brings it down');
        tilt = game(tester).debugTilt;
      }
      expect(tilt, greaterThan(0), reason: 'one too many');
      expect(await toyboxRounds(h), isEmpty);
      await tester.tap(byId('balance.side.right'));
      await tester.pump(const Duration(milliseconds: 400));
      expect((game(tester).debugMine, game(tester).debugTilt), (r.left.count, 0));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 1000));
      expect(sound.said.last, VoiceLine.balanceEven);
      expect(labelOf(tester, 'balance.ask'), 'It balances: ${r.left.count} and ${r.left.count}');
      await tester.tap(byId('balance.basket'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(game(tester).debugMine, r.left.count, reason: 'nothing more goes on');
      await h.settle();
      expect(await toyboxRounds(h), [('balance', 5, 'win')], reason: 'one too many is fine');
      await tester.pump(const Duration(seconds: 4));
      expect(game(tester).debugRound, isNot(same(r)));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('numerals: a card weighs what it says', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await openToyboxGame(tester, 'balance', level: 4);
      final r = game(tester).debugRound;
      expect(r.left.numeral && r.right.numeral, isTrue);
      expect(labelOf(tester, 'balance.side.right'), 'Right: card ${r.right.count}');
      await tester.pump(const Duration(milliseconds: 800));
      await tester.tap(byId(sideOf(r.answerLeft)));
      await tester.pump(const Duration(milliseconds: 600));
      await h.settle();
      expect(await toyboxRounds(h), [('balance', 4, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a long pause asks again without counting a slip', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'balance', sound: sound, level: 3);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(seconds: 13));
      expect(sound.said, [balanceAskClip(r.ask), balanceAskClip(r.ask)]);
      await tester.tap(byId(sideOf(r.answerLeft)));
      await tester.pump(const Duration(milliseconds: 600));
      await h.settle();
      expect(await toyboxRounds(h), [('balance', 3, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
    });
  });

  group('Who Has More?', () {
    CompareGameState game(WidgetTester tester) => tester.state<CompareGameState>(find.byType(CompareGame));
    String bus(int i) => 'compare.bus.$i';

    /// Lets the buses pull in, one number each, until the question is asked.
    Future<void> untilAsked(WidgetTester tester) async {
      for (var i = 0; i < 120 && !game(tester).debugAsked; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(game(tester).debugAsked, isTrue);
      await tester.pump(const Duration(milliseconds: 900)); // the last bus has parked
    }

    testWidgets('FR-TOY-03: each bus says its number as it stops; the bus with more honks, fills with kids and the voice says so', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'compare', sound: sound, level: 1);
      final r = game(tester).debugRound;
      expectNoFallbackText(byId('screen.game'));
      expect(labelOf(tester, 'compare.ask'), 'Here come the buses');
      await untilAsked(tester);
      expect(sound.said, [numberClip(r.buses[0]), numberClip(r.buses[1]), compareAskClip(CompareAsk.more)]);
      expect(sound.played.where((p) => p.$1 == Sfx.honk), hasLength(2), reason: 'a toot as each bus pulls in');
      expect(labelOf(tester, 'compare.ask'), 'Which bus has more kids?');
      expect(labelOf(tester, bus(0)), 'Bus ${r.buses[0]}');
      expect(game(tester).debugKidsShown, isFalse, reason: 'the numbers first; the kids are the answer');
      final n = r.buses[r.answer];
      await tester.tap(byId(bus(r.answer)));
      await tester.pump();
      expect(sound.said.last, numberClip(n));
      expect(labelOf(tester, 'compare.ask'), '$n has more');
      expect(labelOf(tester, bus(r.answer)), 'Bus $n, $n kid${n == 1 ? '' : 's'}');
      await tester.pump(const Duration(seconds: 2));
      expect(sound.said.last, compareYesClip(CompareAsk.more));
      await h.settle();
      expect(await toyboxRounds(h), [('compare', 1, 'win')]);
      await tester.pump(const Duration(seconds: 6));
      expect(game(tester).debugRound, isNot(same(r)), reason: 'the buses drive off and new ones come');
      await tester.pump(const Duration(seconds: 8));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a wrong bus wiggles and says its number, and the kids show; among three the round is helped', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'compare', sound: sound, level: 3);
      final r = game(tester).debugRound;
      await untilAsked(tester);
      expect(sound.said.last, compareAskClip(r.ask));
      expect(r.buses, hasLength(3), reason: 'between two a guess is right half the time');
      final wrong = (r.answer + 1) % 3;
      await tester.tap(byId(bus(wrong)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(sound.said.last, numberClip(r.buses[wrong]));
      expect(sound.played.where((p) => p.$1 == Sfx.nope), hasLength(1));
      expect(game(tester).debugKidsShown, isTrue, reason: 'now she can see who has more');
      expect(labelOf(tester, 'compare.ask'), r.ask == CompareAsk.more ? 'Which bus has more kids?' : 'Which bus has fewer kids?');
      await tester.tap(byId(bus(r.answer)));
      await tester.pump(const Duration(seconds: 2));
      expect(labelOf(tester, 'compare.ask'), '${r.buses[r.answer]} has ${r.ask == CompareAsk.more ? 'more' : 'fewer'}');
      expect(sound.said.last, compareYesClip(r.ask));
      await h.settle();
      expect(await toyboxRounds(h), [('compare', 3, 'helped')]);
      await tester.pump(const Duration(seconds: 8));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('three buses line up at the stop, fewest first; a bus already in line only says its number', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'compare', sound: sound, level: 4);
      final r = game(tester).debugRound;
      expect(r.ask, CompareAsk.order);
      await untilAsked(tester);
      expect(sound.said.last, compareAskClip(CompareAsk.order));
      final first = r.buses.indexOf(r.lineUp.first);
      await tester.tap(byId(bus(first)));
      await tester.pump(const Duration(seconds: 1));
      expect(game(tester).debugLined, [first]);
      expect(labelOf(tester, bus(first)), contains('in line'));
      await tester.tap(byId(bus(first)));
      await tester.pump(const Duration(seconds: 1));
      expect(sound.played.where((p) => p.$1 == Sfx.nope), isEmpty, reason: 'not a slip');
      for (final n in r.lineUp.skip(1)) {
        await tester.tap(byId(bus(r.buses.indexOf(n))));
        await tester.pump(const Duration(seconds: 1));
      }
      expect(game(tester).debugLined, [for (final n in r.lineUp) r.buses.indexOf(n)]);
      expect(labelOf(tester, 'compare.ask'), 'In order: ${r.lineUp.join(', ')}');
      await tester.pump(const Duration(seconds: 1));
      expect(sound.said.last, compareYesClip(CompareAsk.order));
      await h.settle();
      expect(await toyboxRounds(h), [('compare', 4, 'win')]);
      await tester.pump(const Duration(seconds: 8));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a tap before the question says the number and counts for nothing; a long pause asks again and shows the kids', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'compare', sound: sound, level: 2);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(milliseconds: 1500)); // the first bus has stopped
      await tester.tap(byId(bus(0)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(sound.said.last, numberClip(r.buses[0]));
      await untilAsked(tester);
      expect(game(tester).debugKidsShown, isFalse);
      await tester.pump(const Duration(seconds: 12));
      expect(game(tester).debugKidsShown, isTrue);
      expect(sound.said.where((c) => c == compareAskClip(CompareAsk.more)), hasLength(2));
      await tester.tap(byId(bus(r.answer)));
      await tester.pump(const Duration(seconds: 2));
      await h.settle();
      expect(await toyboxRounds(h), [('compare', 2, 'win')]);
      await tester.pump(const Duration(seconds: 8));
      await h.shutdown();
    });
  });

  group('Name Zoo', () {
    ZooGameState game(WidgetTester tester) => tester.state<ZooGameState>(find.byType(ZooGame));

    testWidgets('FR-TOY-03: "Find your name!", spelled; her card fills the animal\'s bubble and it says thank you', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'zoo', sound: sound, level: 1);
      final r = game(tester).debugRound;
      expect((r.mode, r.name), (ZooMode.own, 'Ava'), reason: 'the demo kid');
      expect(r.cards, hasLength(3));
      expectNoFallbackText(byId('screen.game'));
      expect(labelOf(tester, 'zoo.ask'), 'Find your name: Ava');
      expect(labelOf(tester, 'zoo.board'), 'An empty card');
      await tester.pump(const Duration(seconds: 6));
      expect(sound.said, [zooAskClip(ZooMode.own), ...zooSpellClips('Ava')], reason: 'asked, then spelled a letter at a time');
      expect(zooSpellClips('Ava'), ['name_a', 'name_v', 'name_a']);
      await tester.tap(byId('zoo.card.${r.cards.indexOf('Ava')}'));
      await tester.pump();
      expect(sound.said.last, zooYesClip(ZooMode.own));
      expect(labelOf(tester, 'zoo.ask'), 'Ava, thank you!');
      expect(labelOf(tester, 'zoo.board'), 'Card: Ava');
      await h.settle();
      expect(await toyboxRounds(h), [('zoo', 1, 'win')]);
      await tester.pump(const Duration(seconds: 5));
      expect(game(tester).debugRound, isNot(same(r)), reason: 'the animal walked in; the next one steps up');
      await tester.pump(const Duration(seconds: 8));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('level 1: the third animal wants someone else\'s name', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'zoo', sound: sound, level: 1);
      for (var turn = 0; turn < 3; turn++) {
        final r = game(tester).debugRound;
        expect(r.mode, turn < 2 ? ZooMode.own : ZooMode.family, reason: 'turn $turn');
        await tester.pump(const Duration(milliseconds: 700));
        expect(sound.said.last, zooAskClip(r.mode));
        if (turn == 2) {
          expect(labelOf(tester, 'zoo.ask'), 'Find the name: ${r.name}');
          expect(r.name, isNot('Ava'));
        }
        await tester.tap(byId('zoo.card.${r.cards.indexOf(r.name)}'));
        await tester.pump();
        await h.settle();
        for (var i = 0; i < 80 && identical(game(tester).debugRound, r); i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      expect(await toyboxRounds(h), List.filled(3, ('zoo', 1, 'win')));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('family names: a wrong card fades and the bubble shows the first letter; two slips light the card; helped', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'zoo', sound: sound, level: 2);
      final r = game(tester).debugRound;
      expect(r.mode, ZooMode.family);
      expect(['Mom', 'Dad', 'Biscuit'], contains(r.name), reason: 'the demo family');
      await tester.pump(const Duration(seconds: 1));
      final wrong = [for (var i = 0; i < r.cards.length; i++) if (r.cards[i] != r.name) i];
      await tester.tap(byId('zoo.card.${wrong[0]}'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(sound.played.where((p) => p.$1 == Sfx.nope), hasLength(1));
      expect(labelOf(tester, 'zoo.card.${wrong[0]}'), '${r.cards[wrong[0]]}, tried');
      expect(labelOf(tester, 'zoo.board'), 'Card starting with ${r.name[0]}');
      await tester.pump(const Duration(seconds: 9)); // Biscuit takes a while to spell
      expect(sound.said.reversed.take(r.name.length).toList().reversed, zooSpellClips(r.name), reason: 'spelled again');
      await tester.tap(byId('zoo.card.${wrong[1]}'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(byId('zoo.card.${r.cards.indexOf(r.name)}'));
      await tester.pump();
      expect(sound.said.last, zooYesClip(ZooMode.family));
      await h.settle();
      expect(await toyboxRounds(h), [('zoo', 2, 'helped')]);
      await tester.pump(const Duration(seconds: 13));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('building: tiles go into the slots in order, each saying its letter; a wrong one says the letter it needs', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'zoo', sound: sound, level: 3);
      final r = game(tester).debugRound;
      expect(r.mode, ZooMode.build);
      expect(labelOf(tester, 'zoo.board'), 'Spelling ${r.name}: 0 of ${r.letters.length}');
      await tester.pump(const Duration(seconds: 1));
      final wrong = r.tiles.indexWhere((l) => l != r.letters.first);
      await tester.tap(byId('zoo.tile.$wrong'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(sound.said.last, letterNameClip(r.letters.first));
      expect(game(tester).debugPlaced, 0);
      for (var k = 0; k < r.letters.length; k++) {
        final i = [for (var j = 0; j < r.tiles.length; j++) j].firstWhere((j) => r.tiles[j] == r.letters[k] && !game(tester).debugUsed.contains(j));
        await tester.tap(byId('zoo.tile.$i'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(sound.said.last, letterNameClip(r.letters[k]));
        expect(labelOf(tester, 'zoo.tile.$i'), endsWith(', used'));
      }
      expect(labelOf(tester, 'zoo.board'), '${r.name} spelled');
      await tester.pump(const Duration(seconds: 1));
      expect(sound.said.last, zooYesClip(ZooMode.build));
      await h.settle();
      expect(await toyboxRounds(h), [('zoo', 3, 'win')]);
      await tester.pump(const Duration(seconds: 13));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a long pause asks and spells again without counting a slip', (tester) async {
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'zoo', sound: sound, level: 1);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(seconds: 13));
      expect(sound.said.where((c) => c == zooAskClip(ZooMode.own)), hasLength(2));
      await tester.pump(const Duration(seconds: 4));
      await tester.tap(byId('zoo.card.${r.cards.indexOf(r.name)}'));
      await tester.pump();
      await h.settle();
      expect(await toyboxRounds(h), [('zoo', 1, 'win')]);
      await tester.pump(const Duration(seconds: 13));
      await h.shutdown();
    });
  });

  group('Tallies', () {
    TallyGameState game(WidgetTester tester) => tester.state<TallyGameState>(find.byType(TallyGame));

    /// Waits for the next bunny to stop at the board.
    Future<void> untilWaiting(WidgetTester tester) async {
      for (var i = 0; i < 80 && !game(tester).debugWaiting; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(game(tester).debugWaiting, isTrue);
      await tester.pump(const Duration(milliseconds: 1000)); // it has hopped all the way in
    }

    testWidgets('FR-TOY-03: one tap, one bunny, one mark; the count is said; then counted back and "n bunnies!"', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'tally', sound: sound, level: 1);
      final r = game(tester).debugRound;
      expect(r.mode, TallyMode.mark);
      expectNoFallbackText(byId('screen.game'));
      expect(labelOf(tester, 'tally.ask'), 'Make a mark for each bunny');
      await untilWaiting(tester);
      expect(sound.said.first, VoiceLine.tallyStart);
      expect(labelOf(tester, 'tally.bunny'), 'Bunny 1 of ${r.bunnies}, waiting');
      for (var k = 1; k <= r.bunnies; k++) {
        if (k > 1) await untilWaiting(tester);
        await tester.tap(byId('tally.board'));
        await tester.pump(const Duration(milliseconds: 100));
        expect(sound.said.last, numberClip(k));
        expect(labelOf(tester, 'tally.board'), 'Tally: $k mark${k == 1 ? '' : 's'}');
      }
      for (var i = 0; i < 30 && sound.said.last != tallyBunniesClip(r.bunnies); i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(sound.said.last, tallyBunniesClip(r.bunnies));
      expect(sound.said.reversed.skip(1).take(r.bunnies).toList().reversed, [for (var k = 1; k <= r.bunnies; k++) numberClip(k)], reason: 'counted back one by one');
      expect(labelOf(tester, 'tally.ask'), '${r.bunnies} bunn${r.bunnies == 1 ? 'y' : 'ies'}');
      await h.settle();
      expect(await toyboxRounds(h), [('tally', 1, 'win')]);
      await tester.pump(const Duration(seconds: 5));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a tap with no bunny makes no mark: the board shakes, it counts as a slip, and a quick double tap doesn\'t', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'tally', sound: sound, level: 2);
      final r = game(tester).debugRound;
      expect((r.mode, r.start), (TallyMode.countOn, 5));
      expect(labelOf(tester, 'tally.board'), 'Tally: 5 marks', reason: 'five already');
      await tester.tap(byId('tally.board'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(game(tester).debugMarks, 5);
      expect(sound.played.where((p) => p.$1 == Sfx.nope), hasLength(1));
      await untilWaiting(tester);
      expect(sound.said.where((c) => c == VoiceLine.tallyFive), hasLength(1));
      await tester.tap(byId('tally.bunny'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(byId('tally.board'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(game(tester).debugMarks, 6, reason: 'the second tap came too quickly to count');
      expect(sound.said.last, numberClip(6), reason: 'counting on from five');
      for (var k = 7; k <= r.total; k++) {
        await untilWaiting(tester);
        await tester.tap(byId('tally.board'));
        await tester.pump(const Duration(milliseconds: 100));
      }
      for (var i = 0; i < 40 && sound.said.last != tallyBunniesClip(r.total); i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(sound.said.contains(numberClip(5)), isTrue, reason: 'counted back by the bundle');
      await h.settle();
      expect(await toyboxRounds(h), [('tally', 2, 'win')], reason: 'one slip is fine');
      await tester.pump(const Duration(seconds: 5));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a tap while the last bunny hops away is neither a mark nor a slip', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'tally', sound: sound, level: 2);
      final r = game(tester).debugRound;
      for (var k = 1; k <= r.bunnies; k++) {
        await untilWaiting(tester);
        await tester.tap(byId('tally.board'));
        await tester.pump(const Duration(milliseconds: 600)); // hopping off, no longer settling
        expect(labelOf(tester, 'tally.bunny'), endsWith('hopping away'));
        await tester.tap(byId('tally.board'));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(byId('tally.board'));
        await tester.pump(const Duration(milliseconds: 100));
        expect(game(tester).debugMarks, 5 + k);
      }
      expect(sound.played.where((p) => p.$1 == Sfx.nope), isEmpty);
      for (var i = 0; i < 40 && sound.said.last != tallyBunniesClip(r.total); i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      await h.settle();
      expect(await toyboxRounds(h), [('tally', 2, 'win')]);
      await tester.pump(const Duration(seconds: 5));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('reading a tally: a wrong numeral fades and the marks are counted together; the right one is said', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'tally', sound: sound, level: 3);
      final r = game(tester).debugRound;
      expect(r.mode, TallyMode.read);
      expect(labelOf(tester, 'tally.board'), 'Tally: ${r.total} marks');
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [VoiceLine.tallyAsk]);
      final wrong = r.choices.firstWhere((c) => c != r.total);
      await tester.tap(byId('tally.card.$wrong'));
      await tester.pump(const Duration(seconds: 6));
      expect(labelOf(tester, 'tally.card.$wrong'), '$wrong, tried');
      expect(sound.said.last, numberClip(r.total), reason: 'counted up to it together');
      await tester.tap(byId('tally.card.${r.total}'));
      await tester.pump();
      expect(labelOf(tester, 'tally.ask'), '${r.total} marks');
      await h.settle();
      expect(await toyboxRounds(h), [('tally', 3, 'helped')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });
  });

  group('Hundred Square', () {
    HundredGameState game(WidgetTester tester) => tester.state<HundredGameState>(find.byType(HundredGame));

    testWidgets('FR-TOY-03: "Find the number…", the right square brings the ladybug and lights its row', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hundred', sound: sound, level: 5);
      final r = game(tester).debugRound;
      expectNoFallbackText(byId('screen.game'));
      expect(labelOf(tester, 'hundred.ask'), 'Find ${r.target}');
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said, [findNumberClip(r.target)]);
      await tester.tap(byId('hundred.cell.${r.target}'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(sound.said.last, numberClip(r.target));
      expect(labelOf(tester, 'hundred.ask'), '${r.target} found');
      expect(labelOf(tester, 'hundred.cell.${r.target}'), '${r.target}, found');
      await h.settle();
      expect(await toyboxRounds(h), [('hundred', 5, 'win')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    for (final (size, cols) in const [(Size(390, 844), 5), (Size(1080, 1920), 10)]) {
      testWidgets('to fifty in rows of $cols on an upright ${size.width.toInt()}×${size.height.toInt()} screen, squares a finger can hit', (tester) async {
        final handle = tester.ensureSemantics();
        final h = await openToyboxGame(tester, 'hundred', level: 4, size: size);
        Rect cell(int n) => tester.getRect(byId('hundred.cell.$n'));
        expect(cell(cols).top, cell(1).top);
        expect(cell(cols + 1).left, cell(1).left);
        expect(cell(50).bottom, lessThanOrEqualTo(size.height));
        expect(cell(1).width, greaterThanOrEqualTo(48));
        await h.shutdown();
        handle.dispose();
      });
    }

    testWidgets('a phone shows fifty of the hundred, the number among them, in squares a finger can hit', (tester) async {
      final handle = tester.ensureSemantics();
      for (final (size, least) in const [(Size(390, 844), 48), (Size(844, 390), 40)]) {
        final h = await openToyboxGame(tester, 'hundred', level: 5, size: size);
        final r = game(tester).debugRound;
        expect(r.cells, 50);
        expect(byId('hundred.cell.${r.first}'), findsOneWidget);
        expect(byId('hundred.cell.${r.last}'), findsOneWidget);
        expect(byId('hundred.cell.${r.last + 1}'), findsNothing);
        expect(tester.getSize(byId('hundred.cell.${r.target}')).width, greaterThanOrEqualTo(least), reason: '$size');
        await tester.tap(byId('hundred.cell.${r.target}'));
        await tester.pump(const Duration(milliseconds: 700));
        expect(labelOf(tester, 'hundred.ask'), '${r.target} found');
        await h.settle();
        await tester.pump(const Duration(seconds: 4));
        await h.shutdown();
      }
      handle.dispose();
    });

    testWidgets('a wrong square says its own number; slips light the row, then the square', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hundred', sound: sound, level: 1);
      final r = game(tester).debugRound;
      await tester.pump(const Duration(milliseconds: 700));
      final wrong = [for (var n = 1; n <= 10; n++) if (n != r.target) n];
      for (final w in wrong.take(3)) {
        await tester.tap(byId('hundred.cell.$w'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(sound.said.last, numberClip(w));
      }
      expect(sound.played.where((p) => p.$1 == Sfx.nope), hasLength(3));
      await tester.tap(byId('hundred.cell.${r.target}'));
      await tester.pump(const Duration(milliseconds: 700));
      await h.settle();
      expect(await toyboxRounds(h), [('hundred', 1, 'miss')]);
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });

    testWidgets('a hidden number: "It\'s hiding!"; a blank square she tries shows what it hid', (tester) async {
      final handle = tester.ensureSemantics();
      final sound = RecordingSound();
      final h = await openToyboxGame(tester, 'hundred', sound: sound, level: 6);
      final r = game(tester).debugRound;
      expect(labelOf(tester, 'hundred.ask'), 'Find where ${r.target} goes');
      expect(labelOf(tester, 'hundred.cell.${r.target}'), 'Hidden square');
      // "Ninety-three" takes longer to ask for than "six".
      await tester.pump(afterVoice(findNumberClip(r.target)) + const Duration(seconds: 1));
      expect(sound.said, [findNumberClip(r.target), VoiceLine.hundredHiding]);
      final other = r.hidden.firstWhere((n) => n != r.target);
      await tester.tap(byId('hundred.cell.$other'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(labelOf(tester, 'hundred.cell.$other'), '$other');
      await tester.tap(byId('hundred.cell.${r.target}'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(labelOf(tester, 'hundred.cell.${r.target}'), '${r.target}, found');
      await h.settle();
      expect(await toyboxRounds(h), [('hundred', 6, 'win')], reason: 'one slip is fine on the whole square');
      await tester.pump(const Duration(seconds: 4));
      await h.shutdown();
      handle.dispose();
    });
  });
}
