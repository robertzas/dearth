import 'dart:math';

import 'package:dearth_core/dearth_core.dart';
import 'package:test/test.dart';

/// The Toybox's voice games (SPEC FR-TOY-03, Appendix B): Letter Sounds,
/// Rhyme Time, I Spy, letter, name and number tracing, Breathing Buddy, and
/// the voice lines they say.
void main() {
  /// Moves a finger through [points]; how the stroke ended, if it did.
  TraceEvent follow(Tracer t, Iterable<Point<double>> points) {
    for (final p in points) {
      final e = t.move(p);
      if (e == TraceEvent.strokeDone || e == TraceEvent.glyphDone) return e;
    }
    return TraceEvent.none;
  }

  group('words and letter sounds', () {
    test('every letter, rhyme and picture word is a picture with a word', () {
      for (final l in kLetterSounds) {
        expect(l.words, isNotEmpty);
        for (final w in l.words) {
          expect(kWordsByName, contains(w), reason: '${l.letter}: $w');
          if (l.starts) expect(w[0].toUpperCase(), l.letter, reason: '$w starts with ${l.letter}');
        }
      }
      for (final f in kRhymes) {
        for (final w in f.words) {
          expect(kWordsByName, contains(w));
        }
      }
      expect(kLetterSounds.map((l) => l.letter).join(), 'ABCDEFGHIJKLMNOPQRSTUVWXYZ');
      expect({for (final w in kWords) w.word}.length, kWords.length, reason: 'no word twice');
      for (final w in kWords) {
        if (w.color != null) expect(kSpyColors, contains(w.color));
        if (w.shape != null) expect(kSpyShapes, contains(w.shape));
      }
    });

    test('FR-TOY-03 Letter Sounds: hear four, then find a letter, then a picture\'s first sound', () {
      for (var seed = 0; seed < 80; seed++) {
        final hear = letterRound(1, Random(seed), favorite: 'a');
        expect(hear.mode, LetterMode.hear);
        expect(hear.letters.toSet().length, 4);
        for (final (level, mode, n) in [(2, LetterMode.find, 2), (3, LetterMode.find, 3), (4, LetterMode.firstSound, 3), (5, LetterMode.firstSound, 4)]) {
          final r = letterRound(level, Random(seed), last: 'B');
          expect(r.mode, mode);
          expect(r.letters.length, n);
          expect(r.letters, contains(r.answer));
          expect(r.answer!.letter, isNot('B'), reason: 'not the same letter twice in a row');
          final others = [for (final l in r.letters) if (l != r.answer) l.letter];
          expect(others.where((o) => soundsClash(o, r.answer!.letter)), isEmpty, reason: 'C never next to K for a sound');
          if (level == 2) expect(others.where((o) => lookAlike(o, r.answer!.letter)), isEmpty, reason: 'B never next to D at first: $others');
          if (mode == LetterMode.firstSound) {
            expect(r.answer!.words, contains(r.word!.word));
            expect(r.answer!.starts, isTrue, reason: 'X only ends words');
            expect(others, isNot(contains('X')));
          }
        }
      }
      // Her own initial turns up in the rounds she listens to.
      expect([for (var s = 0; s < 40; s++) letterRound(1, Random(s), favorite: 'z').letters.any((l) => l.letter == 'Z')].where((x) => x).length, greaterThan(15));
    });

    test('FR-TOY-03 Rhyme Time: one rhyme among words that rhyme with nothing there, 2 → 4 choices', () {
      for (var seed = 0; seed < 120; seed++) {
        for (var level = 1; level <= 3; level++) {
          final r = rhymeRound(level, Random(seed));
          expect(r.choices.length, level + 1);
          expect(r.choices, contains(r.match));
          final family = kRhymes.firstWhere((f) => f.words.first == r.anchor.word);
          expect(family.words, contains(r.match.word));
          final vowels = <String>{};
          for (final c in r.choices.where((c) => c != r.match)) {
            final f = kRhymes.firstWhere((f) => f.words.contains(c.word));
            expect(f.vowel, isNot(family.vowel), reason: '${c.word} vs ${r.anchor.word}');
            expect(vowels.add(f.words.first), isTrue, reason: 'two wrong choices rhyme with each other');
          }
        }
      }
    });

    test('FR-TOY-03 I Spy: colors, then shapes, then letters, and only one thing fits the clue', () {
      for (var seed = 0; seed < 120; seed++) {
        for (var level = 1; level <= 5; level++) {
          final r = spyRound(level, Random(seed));
          final (clue, count, hidden) = kSpyLevels[level - 1];
          expect(r.clue, clue);
          expect(r.things.length, count);
          expect(r.things, contains(r.answer));
          final fits = switch (clue) {
            SpyClue.color => r.things.where((t) => t.color == r.value),
            SpyClue.shape => r.things.where((t) => t.shape == r.value),
            SpyClue.letter => r.things.where((t) => soundsClash(t.word[0].toUpperCase(), r.value)),
          };
          expect(fits, [r.answer], reason: 'seed $seed level $level: ${r.things}');
          if (clue == SpyClue.color) expect(r.things.every((t) => t.color != null), isTrue, reason: 'a thing of no set color could be any');
          if (clue == SpyClue.shape) expect(r.things.every((t) => t.shape != null), isTrue);
          expect(r.things.toSet(), hasLength(count));
          expect(r.hidden, hasLength(hidden));
          expect(r.things, containsAll(r.hidden));
        }
      }
    });

    test('FR-TOY-03 I Spy: the scene never has what is asked for, and is never the same twice running', () {
      final seen = <StoryScene>{}, hid = <bool>{};
      for (var seed = 0; seed < 60; seed++) {
        for (var level = 1; level <= 5; level++) {
          final rng = Random(seed);
          SpyRound? last;
          for (var i = 0; i < 4; i++) {
            final r = spyRound(level, rng, last: last?.answer.word, lastScene: last?.scene);
            expect(kSpyScenes[r.scene], isNot(contains(r.value)), reason: 'something ${r.value} in ${r.scene}');
            expect(r.scene, isNot(last?.scene));
            expect(r.answer, isNot(last?.answer));
            seen.add(r.scene);
            hid.add(r.hidden.contains(r.answer));
            last = r;
          }
        }
      }
      expect(seen, kSpyScenes.keys.toSet());
      expect(hid, {true, false}, reason: 'being hidden gives nothing away');
      for (final v in [...kSpyColors, ...kSpyShapes]) {
        expect(kSpyScenes.values.where((has) => !has.contains(v)).length, greaterThan(1), reason: 'two scenes or more for $v');
      }
    });

    test('I Spy says why: the color, the shape or the first sound', () {
      String why(SpyClue clue, String word) => kVoiceLines[spyYesClip(clue, wordNamed(word))]!;
      expect(why(SpyClue.color, 'corn'), 'The corn is yellow!');
      expect(why(SpyClue.color, 'grapes'), 'The grapes are purple!');
      expect(why(SpyClue.shape, 'cookie'), 'The cookie is round!');
      expect(why(SpyClue.shape, 'tent'), 'The tent is a triangle!');
      expect(why(SpyClue.shape, 'star'), "It's a star!");
      expect(spyYesClip(SpyClue.letter, wordNamed('ball')), firstSoundHintClip(wordNamed('ball')));
    });
  });

  group('tracing', () {
    test('every letter, digit and pre-writing stroke has a glyph in its box, its points a step apart', () {
      final chars = [for (var c = 65; c <= 90; c++) String.fromCharCode(c), for (var c = 97; c <= 122; c++) String.fromCharCode(c), for (var d = 0; d <= 9; d++) '$d', ...kTraceLines, ...kTraceCurves];
      for (final c in chars) {
        final g = glyphFor(c);
        expect(g.strokes, isNotEmpty, reason: c);
        final capital = RegExp('^[A-Z0-9]\$').hasMatch(c);
        expect(g.top, greaterThanOrEqualTo(capital ? -0.01 : -0.01), reason: c);
        expect(g.bottom, lessThanOrEqualTo(capital ? 10.6 : 14.01), reason: c);
        expect(g.width, inInclusiveRange(0, 15.01), reason: c);
        for (final s in g.strokes) {
          for (var i = 1; i < s.length; i++) {
            expect(s[i].distanceTo(s[i - 1]), lessThanOrEqualTo(kTraceStep * 1.05), reason: '$c: a gap at point $i');
          }
        }
      }
      // Ball-and-stick, in writing order: A starts at its top, O goes
      // round from the top, i ends with its dot.
      expect(glyphFor('A').strokes.first.first, const Point(4.0, 0.0));
      expect(glyphFor('O').strokes.single.first.y, closeTo(0, 0.01));
      expect(glyphFor('i').strokes.last.length, 1);
      expect(glyphFor('g').bottom, greaterThan(13));
    });

    test('FR-TOY-03 tracing: the ink follows a finger along the path, never a scribble', () {
      final o = glyphFor('O');
      // Straight from the start to the end point (the same place): nothing.
      final t = Tracer(o);
      expect(t.down(o.strokes[0].first), TraceEvent.started);
      expect(t.move(o.strokes[0][o.strokes[0].length - 3]), anyOf(TraceEvent.moved, TraceEvent.none));
      expect(t.reached, lessThan(13), reason: 'no jumping the loop');
      // A touch away from the green dot doesn't start anything.
      final far = Tracer(o);
      expect(far.down(const Point(4.5, 5)), TraceEvent.none);
      // Following it all the way round finishes it.
      final round = Tracer(o);
      round.down(o.strokes[0].first);
      expect(follow(round, o.strokes[0].skip(1)), TraceEvent.glyphDone);
      expect(round.slips, 0);
    });

    test('wandering off pauses the ink and counts once; back on the path it carries on', () {
      final a = glyphFor('A');
      final t = Tracer(a);
      final s = a.strokes[0];
      t.down(s.first);
      for (final p in s.take(10)) {
        t.move(p);
      }
      final reached = t.reached;
      expect(t.move(const Point(8, 1)), TraceEvent.strayed);
      expect(t.move(const Point(8, 2)), TraceEvent.none);
      expect(t.slips, 1);
      expect(t.reached, reached);
      expect(t.move(s[reached]), anyOf(TraceEvent.moved, TraceEvent.none));
      expect(follow(t, s.skip(reached)), TraceEvent.strokeDone);
      expect(t.stroke, 1);
      // A's second stroke starts back at the top: lift and start again.
      t.up();
      expect(t.down(a.strokes[1].first), TraceEvent.started);
    });

    test('a dot is a tap; a stroke that starts where the last ended carries on', () {
      final i = glyphFor('i');
      final t = Tracer(i);
      t.down(i.strokes[0].first);
      for (final p in i.strokes[0].skip(1)) {
        t.move(p);
      }
      expect(t.stroke, 1);
      t.up();
      expect(t.down(i.strokes[1].single), TraceEvent.glyphDone);
      final b = glyphFor('B');
      final tb = Tracer(b);
      for (var s = 0; s < 2; s++) {
        tb.down(b.strokes[s].first);
        for (final p in b.strokes[s].skip(1)) {
          tb.move(p);
        }
      }
      expect(tb.stroke, 2);
      expect(tb.tracing, isTrue, reason: 'the second bump starts where the first ended');
    });

    test('a number of two digits is its digits side by side, traced left to right', () {
      for (var n = 10; n <= 20; n++) {
        final g = glyphFor('$n');
        final (tens, ones) = (glyphFor('${n ~/ 10}'), glyphFor('${n % 10}'));
        expect(g.isStroke, isFalse, reason: '$n');
        expect(g.strokes, hasLength(tens.strokes.length + ones.strokes.length), reason: '$n');
        expect(g.strokes.first.first, tens.strokes.first.first, reason: '$n: the tens digit first');
        final tensRight = [for (final s in g.strokes.take(tens.strokes.length)) for (final p in s) p.x].reduce(max);
        final onesLeft = [for (final s in g.strokes.skip(tens.strokes.length)) for (final p in s) p.x].reduce(min);
        expect(onesLeft - tensRight, greaterThan(2.0), reason: "$n: the paths' soft bands (2 wide) never touch");
        expect(g.width, closeTo(onesLeft + ones.width, 0.01), reason: '$n');
        expect(g.top, closeTo(0, 0.6), reason: '$n');
        expect(g.bottom, lessThanOrEqualTo(10.6), reason: '$n');
      }
      // Traced like any glyph, stroke by stroke: the 1, then the 4's two.
      final g = glyphFor('14');
      final t = Tracer(g);
      for (var s = 0; s < g.strokes.length; s++) {
        t.up();
        expect(t.down(g.strokes[s].first), TraceEvent.started);
        expect(follow(t, g.strokes[s].skip(1)), s == g.strokes.length - 1 ? TraceEvent.glyphDone : TraceEvent.strokeDone);
      }
      expect(t.slips, 0);
      expect(glyphFor('a').isStroke, isFalse);
      expect(glyphFor('zigzag').isStroke, isTrue);
    });

    test('FR-TOY-03 Letter & Name Tracing: lines and curves → straight capitals → every capital → small letters → every letter', () {
      final capitals = [for (var c = 65; c <= 90; c++) String.fromCharCode(c)];
      final small = [for (final c in capitals) c.toLowerCase()];
      expect(letterTracePool(1), [...kTraceLines, ...kTraceCurves]);
      expect(letterTracePool(2), kStraightCapitals.split(''));
      expect(letterTracePool(3), capitals);
      expect(letterTracePool(4), small);
      expect(letterTracePool(5), [...capitals, ...small]);
      for (var seed = 0; seed < 40; seed++) {
        final rng = Random(seed);
        for (var level = 1; level <= 5; level++) {
          // A visit deals the whole level before anything comes round
          // again, and never the same glyph twice in a row.
          final pool = letterTracePool(level);
          final done = <List<String>>[];
          for (var i = 0; i < pool.length * 2 + 3; i++) {
            done.add(letterTraceRound(level, rng, done: done));
          }
          final dealt = [for (final r in done) r.single];
          expect(dealt.take(pool.length).toSet(), pool.toSet(), reason: 'seed $seed level $level: all of it in the first pass');
          expect(dealt.skip(pool.length).take(pool.length).toSet(), pool.toSet(), reason: 'seed $seed level $level: and again in the second');
          for (var i = 1; i < dealt.length; i++) {
            expect(dealt[i], isNot(dealt[i - 1]), reason: 'seed $seed level $level: $dealt');
          }
        }
      }
      // Moving up mid-visit: what the last level dealt counts, so the new
      // letters come first.
      final done = [for (final c in kStraightCapitals.split('')) [c]];
      expect(kStraightCapitals.split(''), isNot(contains(letterTraceRound(3, Random(1), done: done).single)));
    });

    test('at the top her name comes first and then every fourth round; a name with no letters to trace leaves the alphabet', () {
      for (var seed = 0; seed < 40; seed++) {
        final rng = Random(seed);
        final done = <List<String>>[];
        for (var i = 0; i < 13; i++) {
          done.add(letterTraceRound(5, rng, name: 'Ava', done: done));
        }
        for (var i = 0; i < done.length; i++) {
          expect(done[i], i % kNameEvery == 0 ? ['A', 'v', 'a'] : hasLength(1), reason: 'seed $seed round $i: $done');
        }
        expect(letterTraceRound(5, Random(seed), name: '李').single, isIn(letterTracePool(5)), reason: 'no letters to trace: the alphabet');
        expect(letterTraceRound(5, Random(seed), name: 'Ava', done: const [['b'], ['Q'], ['k']]), ['A', 'v', 'a'], reason: 'arriving at the top mid-visit');
        expect(letterTraceRound(4, Random(seed), name: 'Ava'), hasLength(1), reason: 'her name belongs to the top level');
      }
      expect(nameGlyphs('zoë-Lou'), ['Z', 'o', 'e', 'L', 'o', 'u']);
      expect(nameGlyphs('Maximilianus Jr'), hasLength(10));
    });

    test('FR-TOY-03 Number Tracing: 1–5 → 0–9 → 10–15 → 11–20, never the same number twice', () {
      for (var seed = 0; seed < 200; seed++) {
        final rng = Random(seed);
        expect(numberTraceRound(1, rng, last: 2), allOf(inInclusiveRange(1, 5), isNot(2)));
        expect(numberTraceRound(2, rng), inInclusiveRange(0, 9));
        expect(numberTraceRound(3, rng, last: 12), allOf(inInclusiveRange(10, 15), isNot(12)));
        expect(numberTraceRound(4, rng), inInclusiveRange(11, 20));
      }
      expect({for (var seed = 0; seed < 200; seed++) numberTraceRound(4, Random(seed))}, {for (var n = 11; n <= 20; n++) n}, reason: 'every one comes up');
      for (var n = 0; n <= 20; n++) {
        expect(glyphFor('$n').strokes, isNotEmpty, reason: '$n');
        expect(kVoiceLines, contains(numberClip(n)), reason: 'the voice names and counts $n');
      }
    });
  });

  group('voice', () {
    test('every clip a game asks for has a line, and every id is a file name', () {
      final ids = kVoiceLines.keys.toSet();
      for (final id in ids) {
        expect(id, matches(RegExp(r'^[a-z0-9_]+$')));
        expect(kVoiceLines[id]!.trim(), isNotEmpty);
      }
      final asked = <String>[
        for (final w in kWords) w.clip,
        for (final l in kLetterSounds) ...[letterClip(l.letter), findLetterClip(l.letter), letterNameClip(l.letter)],
        for (final l in kLetterSounds.where((l) => l.starts))
          for (final w in l.words) ...[firstSoundClip(wordNamed(w)), firstSoundHintClip(wordNamed(w)), spyClip(SpyClue.letter, l.letter)],
        for (final f in kRhymes) ...[rhymeAskClip(f.anchor), for (final m in f.words.skip(1)) rhymeYesClip(f.anchor, wordNamed(m))],
        for (final c in kSpyColors) spyClip(SpyClue.color, c),
        for (final s in kSpyShapes) spyClip(SpyClue.shape, s),
        for (final w in kWords) ...[if (w.color != null) spyYesClip(SpyClue.color, w), if (w.shape != null) spyYesClip(SpyClue.shape, w)],
        for (var n = 0; n <= 100; n++) numberClip(n),
        for (var n = 0; n <= 10; n++) countClip(n),
        for (var n = 1; n <= 100; n++) findNumberClip(n),
        VoiceLine.hundredHiding,
        VoiceLine.freezeStart, VoiceLine.freezeStop, VoiceLine.freezeGo, VoiceLine.freezeDone,
        for (final a in FreezeAnimal.values) freezeAnimalClip(a),
        VoiceLine.seqStart,
        for (final w in DressWeather.values) ...[dressDayClip(w, pretend: false), dressDayClip(w, pretend: true)],
        for (final s in DressSlot.values) dressSlotClip(s),
        for (final i in DressItem.values) dressItemClip(i),
        VoiceLine.dressDone,
        // Made in one batch for ROADMAP TOY-3 (done) to TOY-7, which put them in their games.
        VoiceLine.balanceFewer, VoiceLine.balanceBuild, VoiceLine.balanceEven, VoiceLine.sizesBiggest, VoiceLine.sizesBiggestDone,
        VoiceLine.sudokuAskAny, VoiceLine.sudokuRuleAny, VoiceLine.musicLights,
        for (final a in kFarmAnimals) farmAskClip(a),
        for (final ask in [for (final key in kWhoWords.keys) 'who_$key', 'who_doggy', 'who_kitty']) whoThatsClip(ask),
        VoiceLine.twoMinutes, VoiceLine.sleeping, VoiceLine.lettersHear, VoiceLine.traceLines, VoiceLine.breatheTap, VoiceLine.musicStart,
        for (final key in kWhoWords.keys) 'who_$key',
        'who_you', 'who_doggy', 'who_kitty', VoiceLine.whoYes, VoiceLine.whoYesYou,
        for (final b in kStoryBooks) ...[b.titleClip, for (var i = 0; i < b.pages.length; i++) b.pageClip(i)],
        VoiceLine.storyPick, VoiceLine.storyEnd,
        VoiceLine.traceName, VoiceLine.traceNameDone, VoiceLine.breatheStart, VoiceLine.breatheIn, VoiceLine.breatheOut, VoiceLine.breatheDone,
        VoiceLine.makeCreature, VoiceLine.dotsNumbers, VoiceLine.dotsLetters,
        for (final p in kDotPictures) dotsDoneClip(p),
        for (final n in kCreatureNames) creatureNameClip(n),
        for (final p in CreaturePart.values)
          for (var i = 0; i < kCreatureOptions[p]!; i++) creaturePartClip(p, i),
        for (final c in kCreaturePaints) colorClip(c),
        VoiceLine.bigLittleStart, VoiceLine.bigLittleDone,
        for (final l in [...kLookAlikeLetters, ...kDifferentLetters, ...kMirrorLetters]) bigLittleClip(l),
        for (var level = 1; level <= 4; level++)
          for (var seed = 0; seed < 300; seed++) hopAskClip(hopRound(level, Random(seed))),
        for (var n = 0; n <= 20; n++) hopAskClip(HopRound(HopMode.find, 11, n == 0 ? 1 : 0, n)),
        for (var n = 0; n <= 9; n++) hopAskClip(HopRound(HopMode.oneMore, 11, n, n + 1)),
        for (var n = 1; n <= 10; n++) hopAskClip(HopRound(HopMode.oneLess, 11, n, n - 1)),
        for (final (from, more) in kHopSums) hopAskClip(HopRound(HopMode.add, 11, from, from + more)),
        for (final l in kSpellLetters.split('')) soundClip(l),
        VoiceLine.spellMissing, VoiceLine.spellBuild,
        for (final a in kHearAnswers) ...[hearAskClip(a), hearYesClip(a), soundClip(a)],
        for (final w in kSightWords) ...[sightAskClip(w), sightWordClip(w)],
        VoiceLine.balanceAsk,
        for (final (more, fewer) in kBalancePairs) balanceMoreClip(more, fewer),
        for (final a in CompareAsk.values) ...[compareAskClip(a), compareYesClip(a)],
        for (final m in ZooMode.values) ...[zooAskClip(m), zooYesClip(m)],
        VoiceLine.tallyStart, VoiceLine.tallyFive, VoiceLine.tallyTap, VoiceLine.tallyAsk,
        for (var n = 1; n <= 15; n++) tallyBunniesClip(n),
        for (var n = 1; n <= kCookiePlate; n++) ...[cookieAskClip(n), cookieYumClip(n), cookieMoreClip(n), cookieFewerClip(n)],
        VoiceLine.cookiesBell,
        for (final p in CountPart.values) ...[
          for (var n = 1; n <= kCountPartMax[p]!; n++) ...[ccountAskClip(p, n), ccountYayClip(p, n)],
          for (var n = 1; n <= 4; n++) ccountAndClip(p, n),
          ccountManyClip(p), ccountMoreClip(p), ccountFewerClip(p),
        ],
        VoiceLine.ccountDance,
        for (var n = 1; n <= 10; n++) ...[snackWantClip(n), snackThatsClip(n), snackYumClip(n)],
        VoiceLine.snackLook,
        for (var n = 1; n <= 10; n++) ...[fingersShowClip(n), fingersYayClip(n)],
        for (var n = 6; n <= 10; n++) fingersMakeClip(n),
        VoiceLine.fingersMore,
        VoiceLine.fingersFewer,
        VoiceLine.fingersFive,
        VoiceLine.fingersWhich,
        VoiceLine.fingersHighFive,
        for (var place = 1; place <= 5; place++) ...[raceAskClip(place), raceCameClip(place), racePlaceClip(place)],
        raceAskClip(0),
        VoiceLine.raceGo,
        for (var n = 1; n <= 20; n++) ...[beadsShowClip(n), beadsYayClip(n)],
        VoiceLine.beadsMore,
        VoiceLine.beadsFewer,
        VoiceLine.beadsWhich,
        for (var n = 1; n <= 6; n++) shareEachClip(n),
        VoiceLine.shareAsk,
        VoiceLine.shareFewer,
        VoiceLine.shareMore,
        VoiceLine.shareLeft,
        for (var n = 1; n <= kBusStopMax; n++) ...[busStartClip(n), busNowClip(n)],
        for (var n = 1; n <= 4; n++) busOnClip(n),
        for (var n = 1; n <= 3; n++) busOffClip(n),
        VoiceLine.busStopAsk,
        for (final n in kRocketStarts) rocketStartClip(n),
        VoiceLine.rocketBlastOff,
        VoiceLine.trainNext, VoiceLine.trainMissing, VoiceLine.trainGo,
        VoiceLine.castleStart, VoiceLine.castleDone,
        VoiceLine.caterpillarStart, VoiceLine.caterpillarNext, VoiceLine.caterpillarMissing, VoiceLine.caterpillarTens, VoiceLine.caterpillarDone,
        VoiceLine.mixerStart, VoiceLine.mixerDone,
        for (final c in MixColor.values) mixMakesClip(c),
        for (final c in mixGoals(5)) ...[mixAskClip(c), mixGuessClip(c), colorClip(c.name)],
        fishAskClip(const FishRound(FishAsk.biggest, [1, 2, 3])), fishAskClip(const FishRound(FishAsk.makeFive, [2, 3, 1, 5])),
        for (final (a, b) in kFivePairs) fishPairClip(a, b),
        for (final MapEntry(key: part, value: keys) in kCreatureSounds.entries)
          for (final (option, _, _) in keys) ...[letterCreatureAskClip(LetterCreatureStep(part, option, [option])), letterCreatureYesClip(part, option)],
        for (final l in kLetterSounds) ...[
          letterMonsterAskClip(LetterMonsterRound(LetterMonsterAsk.name, l.letter, [l.letter])),
          if (l.starts) letterMonsterAskClip(LetterMonsterRound(LetterMonsterAsk.sound, l.letter, [l.letter])),
        ],
        // The first games' voices (2026-10-13).
        VoiceLine.countingStart, VoiceLine.countingAsk,
        for (var n = 1; n <= 15; n++) countingYesClip(n),
        for (final r in kMonsterRules) monsterRuleClip(r),
        VoiceLine.monsterYum, VoiceLine.monsterNo, VoiceLine.monsterFull,
        VoiceLine.oddAsk,
        for (final rule in const ['color', 'shape', 'kind', 'use']) oddYesClip(rule),
        VoiceLine.patternsGap, VoiceLine.patternsTower, VoiceLine.patternsYes, VoiceLine.shadowsAsk, VoiceLine.sizesAsk, VoiceLine.sizesDone,
        VoiceLine.sudokuAsk, VoiceLine.sudokuRule, VoiceLine.sudokuDone, VoiceLine.storiesFirst,
        for (var i = 0; i < kStories.length; i++) storyTellingClip(i),
        for (final s in kStories) for (final p in s) storyCardClip(p),
        VoiceLine.diffAsk, VoiceLine.mazeAsk, VoiceLine.mazeDone, VoiceLine.coloringAsk, VoiceLine.coloringDone,
        VoiceLine.jigsawAsk, VoiceLine.jigsawDone, VoiceLine.paintStart,
        for (final c in kCrayonWords.keys) colorClip(c),
        VoiceLine.farmWho,
        for (final a in kFarmAnimals) ...[farmNameClip(a), farmYesClip(a)],
        VoiceLine.memoryAsk, VoiceLine.memoryMatch, VoiceLine.shapesAsk,
        for (final shape in ToyShape.values) shapeNameClip(shape),
        VoiceLine.bubblesStart,
        for (final c in const ['blue', 'red', 'yellow', 'green', 'purple']) bubblesCallClip(c),
        VoiceLine.musicEcho, VoiceLine.musicTurn, VoiceLine.musicYes,
        // The fourth set (2026-10-13).
        VoiceLine.diceRoll, VoiceLine.diceAgain, VoiceLine.diceLadder, VoiceLine.diceSlide, VoiceLine.diceCake,
        for (var n = 1; n <= 6; n++) ...[diceHopClip(n), diceLandClip(n)],
        for (var a = 1; a <= 3; a++)
          for (var b = 1; b <= 3; b++) diceTwoClip(a, b),
        for (var n = 1; n <= kTowerMax; n++) ...[towerBuildClip(n), towerYesClip(n)],
        VoiceLine.towerMatch, VoiceLine.towerMore, VoiceLine.towerLess, VoiceLine.towerShort, VoiceLine.towerTall, VoiceLine.towerCrash,
        VoiceLine.drumAlong, VoiceLine.drumWatch, VoiceLine.drumHidden, VoiceLine.drumAsk,
        for (var n = 1; n <= 5; n++) drumPlayClip(n),
        for (var n = 1; n <= 6; n++) drumYesClip(n),
        for (var n = 1; n <= 9; n++) drumWasClip(n),
        VoiceLine.peekHide, VoiceLine.peekAsk, VoiceLine.peekBoo,
        for (var n = 2; n <= 10; n++) peekPlayClip(n),
        for (var n = 3; n <= 8; n++) peekSignClip(n),
        for (var n = 1; n <= 10; n++) peekYesClip(n),
        // The Kids screen's boards (boards_test.dart).
        ...boardVoiceLines().keys,
      ];
      expect(asked.where((a) => !ids.contains(a)), isEmpty);
      expect(ids.difference(asked.toSet()), isEmpty, reason: 'no line nothing says');
      // Letter sounds are phonemes the voice reads as such.
      expect(kVoiceLines[letterClip('B')], 'B. [[bˈʌ]], [[bˈʌ]], ball.');
      expect(kVoiceLines[letterClip('X')], 'X. Fox, box.');
      // "One" in American phonemes (espeak's rhymes with "on").
      expect(kVoiceLines[countClip(3)], '[[wˈʌn]], two, three.');
      // Z is "zee", capital or small (espeak's English says "zed").
      expect(kVoiceLines[bigLittleClip('z')], 'Big [[zˈiː]], little [[zˈiː]].');
      expect(kVoiceLines[hopAskClip(const HopRound(HopMode.add, 11, 3, 5))], 'Three and two more!');
      expect(kVoiceLines[hopAskClip(const HopRound(HopMode.oneLess, 11, 4, 3))], '[[wˈʌn]] less than four!');
      // A tile says its sound alone, the way Letter Sounds says it.
      expect(kVoiceLines[soundClip('m')], '[[mˈʌ]].');
      expect(kVoiceLines[hearAskClip('m')], 'Which letter says [[mˈʌ]]?');
      expect(kVoiceLines[hearAskClip('sh')], 'Which letters say [[ʃˈʌ]]?');
      expect(kVoiceLines[hearYesClip('sh')], 'S, H. [[ʃˈʌ]], [[ʃˈʌ]], shell.');
      // A little word read alone is stressed, with its American vowel.
      expect(kVoiceLines[sightAskClip('was')], 'Find the word: [[wˈʌz]].');
      expect(kVoiceLines[sightWordClip('the bus')], 'The bus.');
      expect(kVoiceLines[balanceMoreClip(3, 1)], 'Three is more than [[wˈʌn]].');
      expect(kVoiceLines[sightAskClip('the bus')], 'Find the words: the bus.');
    });

    test('every line has a measured clip, so a game can let it finish', () {
      // A new or renamed line needs tool/sounds/voice.py, which measures it.
      expect(kVoiceMs.keys.toSet(), kVoiceLines.keys.toSet());
      // Ceiling = runaway-generation guard, not a pace limit: the counting
      // lines (count_10) run ~11 s at the teacher's unhurried pace.
      expect(kVoiceMs.values.every((ms) => ms > 150 && ms < 15000), isTrue);
      expect(afterVoice(letterClip('V')), greaterThan(Duration(milliseconds: kVoiceMs[letterClip('V')]!)));
      expect(afterVoice(numberClip(1), atLeast: const Duration(seconds: 2)), const Duration(seconds: 2));
    });

    test('Breathing Buddy: 3 → 5 breaths', () {
      expect([for (var l = 1; l <= 4; l++) breathsFor(l)], [3, 4, 5, 5]);
    });
  });
}
