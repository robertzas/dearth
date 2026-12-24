import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'game_widgets.dart';
import 'voice_widgets.dart';

/// Letter Sounds (SPEC FR-TOY-03, Appendix B: phonics). First she just
/// listens: each letter she taps says its name, its sound and its picture
/// ("B. Buh, buh, ball.") and shows the picture. Then the voice asks her to
/// find a letter, then which letter a picture starts with. A wrong letter
/// says its own name (or the sound again); after two, the right one glows.
class LettersGame extends StatefulWidget {
  const LettersGame(this.c, {super.key});
  final GameController c;

  @override
  State<LettersGame> createState() => LettersGameState();
}

@visibleForTesting
class LettersGameState extends State<LettersGame> with RoundVoice {
  LetterRound? _round;
  final _heard = <String>{};
  final _tried = <String>{};
  final _wiggles = <String, int>{};
  final _hops = <String, int>{};
  int _slips = 0, _deal = 0;
  bool _solved = false;
  Timer? _next;

  @visibleForTesting
  LetterRound get debugRound => _round!;

  @override
  GameController get voiceOf => widget.c;

  @override
  String? get promptClip {
    final r = _round!;
    return switch (r.mode) {
      LetterMode.hear => VoiceLine.lettersHear,
      LetterMode.find => findLetterClip(r.answer!.letter),
      LetterMode.firstSound => firstSoundClip(r.word!),
    };
  }

  @override
  void initState() {
    super.initState();
    _newRound();
  }

  @override
  void dispose() {
    _next?.cancel();
    super.dispose();
  }

  void _newRound() {
    final name = widget.c.kid.name.trim();
    _round = letterRound(widget.c.level, widget.c.random, favorite: name.isEmpty ? null : name[0], last: _round?.answer?.letter);
    _heard.clear();
    _tried.clear();
    _slips = 0;
    _solved = false;
    _deal++;
    askSoon();
    // How it goes is said once; after that only into a long pause.
    if (_round!.mode == LetterMode.hear && _deal > 1) skipAsk();
    if (mounted) setState(() {});
  }

  /// What glows: the answer, or while she only listens the next letter she
  /// hasn't heard.
  LetterSound? get _hinted {
    final r = _round!;
    if (_solved) return null;
    if (r.mode == LetterMode.hear) return idleHint ? r.letters.where((l) => !_heard.contains(l.letter)).firstOrNull : null;
    return _slips >= 2 || idleHint ? r.answer : null;
  }

  void _tap(LetterSound l) {
    final r = _round!;
    if (r.mode == LetterMode.hear) {
      skipAsk();
      if (!_solved) stillHere();
      widget.c.say(letterClip(l.letter));
      setState(() {
        _heard.add(l.letter);
        _hops[l.letter] = (_hops[l.letter] ?? 0) + 1;
      });
      if (_heard.length == r.letters.length && !_solved) {
        _solved = true;
        quiet();
        // After the last letter has had its say.
        _next = Timer(afterVoice(letterClip(l.letter), atLeast: const Duration(milliseconds: 1800)), () {
          unawaited(widget.c.finishRound(GameResult.win, emoji: l.picture.emoji));
          _next = Timer(const Duration(milliseconds: 2400), _newRound);
        });
      }
      return;
    }
    if (_solved || _tried.contains(l.letter)) return;
    stillHere();
    if (l != r.answer) {
      _slips++;
      widget.c.cue();
      widget.c.say(r.mode == LetterMode.find ? letterNameClip(l.letter) : firstSoundHintClip(r.word!));
      setState(() {
        _tried.add(l.letter);
        _wiggles[l.letter] = (_wiggles[l.letter] ?? 0) + 1;
      });
      return;
    }
    quiet();
    widget.c.sound(Sfx.sparkle);
    final yes = r.mode == LetterMode.find ? letterClip(l.letter) : firstSoundHintClip(r.word!);
    widget.c.say(yes);
    setState(() {
      _solved = true;
      _hops[l.letter] = (_hops[l.letter] ?? 0) + 1;
    });
    unawaited(widget.c.finishRound(countingResult(_slips, choices: r.letters.length), emoji: (r.word ?? l.picture).emoji));
    _next = Timer(afterVoice(yes, atLeast: const Duration(milliseconds: 3200)), _newRound);
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final r = _round!;
    final (label, pill) = switch (r.mode) {
      LetterMode.hear => ('Tap a letter to hear it', [DEmoji('👂', size: 44 * t.scale), SizedBox(width: t.space.xs), DEmoji('🔤', size: 44 * t.scale)]),
      LetterMode.find => (_solved ? 'You found it!' : 'Find the letter ${r.answer!.letter}', [DEmoji('🔍', size: 44 * t.scale), SizedBox(width: t.space.xs), DEmoji('❓', size: 44 * t.scale)]),
      LetterMode.firstSound => (
          _solved ? 'You found it!' : 'Which letter does ${r.word!.word} start with?',
          [DEmoji('👂', size: 44 * t.scale), SizedBox(width: t.space.xs), DEmoji('🔤', size: 44 * t.scale), DEmoji('❓', size: 44 * t.scale)],
        ),
    };
    return Backdrop(
      top: const Color(0xFFFFF4E0),
      bottom: const Color(0xFFE8F4FF),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PlayArea(
            top: 140,
            child: LayoutBuilder(builder: (context, box) {
              final n = r.letters.length;
              // One row on a wide screen; rows of two on a tall one. The
              // picture a first sound is asked about goes above, big.
              final per = box.maxWidth > box.maxHeight ? n : math.min(n, 2);
              final rows = (n / per).ceil();
              final subject = r.mode == LetterMode.firstSound ? r.word : null;
              final bands = rows + (subject == null ? 0 : 1.3);
              final size = math.min(math.min(box.maxWidth / per * 0.84, box.maxHeight / bands * 0.72), 300 * t.scale);
              return Center(
                key: ValueKey(_deal),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (subject != null) ...[
                      SubjectCard(id: 'letters.picture', word: subject, size: size * 1.15, hops: _solved ? 1 : 0, onTap: sayPrompt),
                      SizedBox(height: size * 0.12),
                    ],
                    TileRows(
                      per: per,
                      children: [
                        for (final l in r.letters)
                          Padding(
                            padding: EdgeInsets.all(size * 0.06),
                            child: PictureTile(
                              id: 'letters.letter.${l.letter}',
                              label: 'Letter ${l.letter}${_heard.contains(l.letter) ? ', heard' : ''}',
                              size: size,
                              tried: _tried.contains(l.letter),
                              hint: l == _hinted,
                              wiggles: _wiggles[l.letter] ?? 0,
                              hops: _hops[l.letter] ?? 0,
                              onTap: () => _tap(l),
                              // Her picture word comes once she has heard the letter.
                              child: LettersOverPicture(
                                size: size,
                                letters: LetterPair(l.letter, height: size * (r.mode == LetterMode.hear ? 0.54 : 0.62)),
                                emoji: _heard.contains(l.letter) ? l.picture.emoji : null,
                              ),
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
            child: PromptPill(id: 'letters.ask', label: label, onSayAgain: sayPrompt, children: pill),
          ),
        ],
      ),
    );
  }
}
