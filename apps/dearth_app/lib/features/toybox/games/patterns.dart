import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'game_widgets.dart';
import 'voice_widgets.dart';

/// Patterns (SPEC FR-TOY-03, Appendix B: logic). "What comes next?": a row
/// of pictures that repeat (AB, then AAB, then ABC) ends in a question
/// mark, and she picks what goes there. Then the question mark is in the
/// middle of the row, and the top level grows towers: one, two, three… how
/// tall is the next? A pattern is heard as much as seen: the row is read
/// aloud, each picture hopping at its name, and again after a slip. A wrong
/// pick wiggles away; after two, the right one glows.
class PatternsGame extends StatefulWidget {
  const PatternsGame(this.c, {super.key});
  final GameController c;

  @override
  State<PatternsGame> createState() => PatternsGameState();
}

@visibleForTesting
class PatternsGameState extends State<PatternsGame> with RoundVoice {
  late PatternRound _round;
  final _tried = <int>{};
  final _wiggles = <int, int>{};

  /// Hops of each picture in the row, one each time it's read.
  final _hops = <int, int>{};
  int _slips = 0, _deal = 0;
  bool _solved = false;

  /// The row has been read this round: a reminder is only the question.
  bool _read = false;
  Timer? _next, _reader;

  @visibleForTesting
  PatternRound get debugRound => _round;

  @override
  GameController get voiceOf => widget.c;

  @override
  String? get promptClip => _solved ? null : (_round.towers ? VoiceLine.patternsTower : (_round.gap ? VoiceLine.patternsGap : VoiceLine.trainNext));

  /// The pause starts when the row has been read.
  @override
  Duration get idleAfter => super.idleAfter + (_read && !(_reader?.isActive ?? false) ? Duration.zero : _rowTime);

  @override
  void sayPrompt() => _read ? super.sayPrompt() : _readRow();

  /// What the voice says for [p]: its name, or how tall a tower is.
  String _nameOf(String p) => _round.towers ? numberClip(p.characters.length) : emojiWordClip(p)!;

  static const _breath = Duration(milliseconds: 120), _gapBeat = Duration(milliseconds: 700);

  /// How long the row takes to read.
  Duration get _rowTime => _round.shown.fold(_round.gap ? _gapBeat : Duration.zero, (d, p) => d + afterVoice(_nameOf(p), breath: _breath));

  /// "Apple, banana, apple, banana… What comes next?" The empty place in a
  /// row's middle is a beat of silence.
  void _readRow() {
    _reader?.cancel();
    if (!mounted || _solved) return;
    _read = true;
    final shown = _round.shown;
    var k = 0, waited = false;
    void step() {
      if (!mounted) return;
      if (k == shown.length) {
        super.sayPrompt();
        return;
      }
      if (_round.gap && k == _round.hole && !waited) {
        waited = true;
        _reader = Timer(_gapBeat, step);
        return;
      }
      final name = _nameOf(shown[k]);
      widget.c.say(name);
      setState(() => _hops[k] = (_hops[k] ?? 0) + 1);
      k++;
      _reader = Timer(afterVoice(name, breath: _breath), step);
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
    _round = patternRound(widget.c.level, widget.c.random, lastSet: _deal == 0 ? null : _round.set);
    _tried.clear();
    _hops.clear();
    _read = false;
    _slips = 0;
    _solved = false;
    _deal++;
    askSoon();
    if (mounted) setState(() {});
  }

  void _pick(int i) {
    if (_solved || _tried.contains(i)) return;
    skipAsk();
    _reader?.cancel();
    if (_round.choices[i] != _round.answer) {
      _slips++;
      widget.c.cue();
      setState(() {
        _tried.add(i);
        _wiggles[i] = (_wiggles[i] ?? 0) + 1;
      });
      // Listen again: the row says what goes there.
      _reader = Timer(const Duration(milliseconds: 700), _readRow);
      stillHere();
      return;
    }
    widget.c.sound(Sfx.snap);
    quiet();
    widget.c.say(VoiceLine.patternsYes);
    setState(() => _solved = true);
    unawaited(widget.c.finishRound(countingResult(_slips, choices: _round.choices.length), emoji: _round.answer.characters.first));
    _next = Timer(afterVoice(VoiceLine.patternsYes, atLeast: const Duration(milliseconds: 2400)), _newRound);
  }

  String get _question => _round.gap ? 'Which one is missing?' : 'What comes next?';

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final r = _round;
    return Backdrop(
      top: const Color(0xFFF3EEFF),
      bottom: const Color(0xFFFFF4E6),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PlayArea(
            top: 140,
            child: LayoutBuilder(builder: (context, box) {
              final count = r.shown.length + 1;
              final wide = box.maxWidth > box.maxHeight;
              Widget tower(String p, double e) => Column(mainAxisSize: MainAxisSize.min, verticalDirection: VerticalDirection.up, children: [for (final c in p.characters) DEmoji(c, size: e)]);

              /// The row with its empty place, each picture drawn by [picture]
              /// in a box [width] wide ([height] tall, or as tall as it is).
              List<Widget> row(Widget Function(String) picture, {required double width, required double question, double? height}) {
                Widget at(String id, String label, Widget child) => tid(id, Semantics(label: label, excludeSemantics: true, child: SizedBox(width: width, height: height, child: Center(heightFactor: 1, child: child))));
                return [for (final (i, p) in r.shown.indexed) at('patterns.item.$i', p, Hop(count: _hops[i] ?? 0, child: picture(p)))]
                  ..insert(r.hole, at('patterns.slot', _solved ? r.answer : _question, _solved ? Hop(count: 1, child: picture(r.answer)) : _Question(size: question)));
              }

              List<Widget> choices(Widget Function(String) picture, {required double size, double? width}) => [
                    for (final (i, p) in r.choices.indexed)
                      PictureTile(
                        id: 'patterns.choice.$i',
                        label: p,
                        size: size,
                        width: width,
                        tried: _tried.contains(i),
                        hint: (_slips >= 2 || idleHint) && p == r.answer && !_solved,
                        wiggles: _wiggles[i] ?? 0,
                        onTap: () => _pick(i),
                        child: picture(p),
                      ),
                  ];

              if (r.towers) {
                // One emoji size for the towers and the answers, sized by the
                // tallest of them. On a wide screen they stand side by side, so
                // each has the whole height. All stand on one floor, to compare.
                final tallest = [...r.shown, ...r.choices].map((p) => p.characters.length).reduce(math.max);
                final gap = t.space.lg;
                final e = math.min(
                  wide ? math.min((box.maxHeight - 40) / (tallest + 0.7), (box.maxWidth - gap * 5) / 11.2) : math.min((box.maxHeight - gap * 3) / 2 / (tallest + 0.7), box.maxWidth / 6),
                  150 * t.scale,
                );
                final towers = Row(key: ValueKey(_deal), mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: row((p) => tower(p, e), width: e * 1.4, question: e * 1.3));
                final answers = Row(mainAxisSize: MainAxisSize.min, spacing: gap, children: choices((p) => Container(height: e * 0.94 * tallest, alignment: Alignment.bottomCenter, child: tower(p, e * 0.94)), size: e * (tallest + 0.7), width: e * 1.8));
                return wide
                    ? Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [towers, answers])
                    : Column(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [towers, answers]);
              }
              // A long row wraps on a tall screen.
              final perRow = wide ? count : math.min(count, 5);
              final lines = (count / perRow).ceil();
              final cell = math.min(math.min(box.maxWidth / perRow * 0.96, box.maxHeight * 0.48 / lines), 260 * t.scale);
              final choice = math.min(math.min(box.maxWidth / 3.4, box.maxHeight * 0.36), 280 * t.scale);
              return Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  Wrap(
                    key: ValueKey(_deal),
                    alignment: WrapAlignment.center,
                    children: row((p) => DEmoji(p, size: cell * 0.78), width: cell, height: cell, question: cell * 0.86),
                  ),
                  Wrap(alignment: WrapAlignment.center, spacing: t.space.lg, runSpacing: t.space.lg, children: choices((p) => DEmoji(p, size: choice * 0.62), size: choice)),
                ],
              );
            }),
          ),
          TopPrompt(
            child: PromptPill(
              id: 'patterns.ask',
              label: _solved ? 'You found the pattern!' : _question,
              onSayAgain: _readRow,
              children: [DEmoji('👉', size: 44 * t.scale), SizedBox(width: t.space.xs), DEmoji(_solved ? '✨' : '❓', size: 44 * t.scale)],
            ),
          ),
        ],
      ),
    );
  }
}

/// The empty place in the row: a dashed ring with a "?" that
/// breathes.
class _Question extends StatefulWidget {
  const _Question({required this.size});
  final double size;

  @override
  State<_Question> createState() => _QuestionState();
}

class _QuestionState extends State<_Question> with TickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));
  late final AmbientTicker _ticker = AmbientTicker(this, _tick, fps: () => DTheme.of(context).policy.ambientFps);

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _pulse.dispose();
    super.dispose();
  }

  // The question mark breathes forever: on the slowest displays it does so
  // at the tier's ambient fps, not every vsync (SPEC §12.3).
  void _tick(Duration elapsed) {
    final cycle = _pulse.duration!.inMilliseconds * 2; // forward, then reverse
    final p = (elapsed.inMilliseconds % cycle) / cycle;
    _pulse.value = p < 0.5 ? p * 2 : 2 - p * 2;
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.92, end: 1.04).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
          child: SizedBox.square(
            dimension: widget.size,
            child: CustomPaint(painter: const _DashedRing(), child: Center(child: DEmoji('❓', size: widget.size * 0.5))),
          ),
        ),
      );
}

class _DashedRing extends CustomPainter {
  const _DashedRing();

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2 - 4;
    final c = size.center(Offset.zero);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(3, r * 0.06)
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFF9B8CE8);
    const dashes = 18;
    for (var i = 0; i < dashes; i++) {
      final a = i * 2 * math.pi / dashes;
      canvas.drawArc(Rect.fromCircle(center: c, radius: r), a, math.pi / dashes, false, p);
    }
  }

  @override
  bool shouldRepaint(_DashedRing old) => false;
}
