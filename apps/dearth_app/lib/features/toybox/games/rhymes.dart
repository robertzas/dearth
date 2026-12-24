import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'game_widgets.dart';
import 'voice_widgets.dart';

/// Rhyme Time (SPEC FR-TOY-03, Appendix B: hearing sounds). The voice names
/// the 2 → 4 pictures to choose from, each one hopping at its word, then asks
/// ("Cat. What rhymes with cat?"), so she has heard every word before she
/// answers. A wrong one says its word and the question comes again; the right
/// one is cheered with both words ("Cat, hat. They rhyme!"). After two misses
/// the rhyme glows.
class RhymesGame extends StatefulWidget {
  const RhymesGame(this.c, {super.key});
  final GameController c;

  @override
  State<RhymesGame> createState() => RhymesGameState();
}

@visibleForTesting
class RhymesGameState extends State<RhymesGame> with RoundVoice {
  RhymeRound? _round;
  final _tried = <String>{};
  final _wiggles = <String, int>{};

  /// Hops of each choice: one each time it's named, one when it's found.
  final _hops = <String, int>{};
  int _slips = 0, _deal = 0, _cheers = 0;
  bool _solved = false;

  /// The choices have been named this round: a reminder is only the question.
  bool _named = false;
  Timer? _next, _reader;

  @visibleForTesting
  RhymeRound get debugRound => _round!;

  @override
  GameController get voiceOf => widget.c;

  @override
  String? get promptClip => rhymeAskClip(_round!.anchor);

  static const _breath = Duration(milliseconds: 200);

  /// The pause starts when the choices have been named.
  @override
  Duration get idleAfter => super.idleAfter + (_named && !(_reader?.isActive ?? false) ? Duration.zero : _round!.choices.fold(Duration.zero, (d, w) => d + afterVoice(w.clip, breath: _breath)));

  @override
  void sayPrompt() => _named ? super.sayPrompt() : _nameAll();

  /// "Hat. Cake. Cat: what rhymes with cat?"
  void _nameAll() {
    _reader?.cancel();
    if (!mounted || _solved) return;
    _named = true;
    final choices = _round!.choices;
    var k = 0;
    void step() {
      if (!mounted) return;
      if (k == choices.length) {
        super.sayPrompt();
        return;
      }
      final w = choices[k++];
      widget.c.say(w.clip);
      setState(() => _hops[w.word] = (_hops[w.word] ?? 0) + 1);
      _reader = Timer(afterVoice(w.clip, breath: _breath), step);
    }

    step();
    stillHere();
  }

  @override
  void initState() {
    super.initState();
    _newRound();
  }

  @override
  void dispose() {
    _next?.cancel();
    _reader?.cancel();
    super.dispose();
  }

  void _newRound() {
    _round = rhymeRound(widget.c.level, widget.c.random, last: _round?.anchor.word);
    _tried.clear();
    _hops.clear();
    _named = false;
    _slips = 0;
    _solved = false;
    _deal++;
    askSoon();
    if (mounted) setState(() {});
  }

  void _pick(PictureWord w) {
    final r = _round!;
    if (_solved || _tried.contains(w.word)) return;
    skipAsk();
    _reader?.cancel();
    if (w != r.match) {
      _slips++;
      widget.c.cue();
      // Its word and the question again, so she hears that it doesn't rhyme.
      widget.c.say(w.clip);
      _named = true;
      _reader = Timer(afterVoice(w.clip), super.sayPrompt);
      stillHere();
      setState(() {
        _tried.add(w.word);
        _wiggles[w.word] = (_wiggles[w.word] ?? 0) + 1;
      });
      return;
    }
    quiet();
    widget.c.sound(Sfx.sparkle);
    widget.c.say(rhymeYesClip(r.anchor, r.match));
    setState(() {
      _solved = true;
      _cheers++;
      _hops[w.word] = (_hops[w.word] ?? 0) + 1;
    });
    unawaited(widget.c.finishRound(countingResult(_slips, choices: r.choices.length), emoji: r.match.emoji));
    _next = Timer(afterVoice(rhymeYesClip(r.anchor, r.match), atLeast: const Duration(milliseconds: 3400)), _newRound);
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final r = _round!;
    return Backdrop(
      top: const Color(0xFFF3EBFF),
      bottom: const Color(0xFFFFF3E6),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PlayArea(
            top: 130,
            child: LayoutBuilder(builder: (context, box) {
              final n = r.choices.length;
              // The word to rhyme with, big, above the choices: one row of
              // them on a wide screen, rows of two on a tall one.
              final per = box.maxWidth > box.maxHeight ? n : math.min(n, 2);
              final rows = (n / per).ceil();
              final size = math.min(math.min(box.maxWidth / per * 0.82, box.maxHeight / (rows + 1.3) * 0.72), 260 * t.scale);
              return Center(
                key: ValueKey(_deal),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SubjectCard(id: 'rhymes.word', word: r.anchor, size: size * 1.15, hops: _cheers, onTap: sayPrompt),
                    SizedBox(height: size * 0.12),
                    TileRows(
                      per: per,
                      children: [
                        for (final w in r.choices)
                          Padding(
                            padding: EdgeInsets.all(size * 0.06),
                            child: PictureTile(
                              id: 'rhymes.choice.${w.word}',
                              label: w.word,
                              size: size,
                              tried: _tried.contains(w.word),
                              hint: (_slips >= 2 || idleHint) && w == r.match && !_solved,
                              wiggles: _wiggles[w.word] ?? 0,
                              hops: _hops[w.word] ?? 0,
                              onTap: () => _pick(w),
                              child: DEmoji(w.emoji, size: size * 0.62),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              );
            }),
          ),
          TopPrompt(
            child: PromptPill(
              id: 'rhymes.ask',
              label: _solved ? '${r.anchor.word}, ${r.match.word}: they rhyme!' : 'What rhymes with ${r.anchor.word}?',
              onSayAgain: _nameAll,
              children: [DEmoji('👂', size: 44 * t.scale), SizedBox(width: t.space.xs), DEmoji('🎶', size: 44 * t.scale), DEmoji(_solved ? '💜' : '❓', size: 44 * t.scale)],
            ),
          ),
        ],
      ),
    );
  }
}
