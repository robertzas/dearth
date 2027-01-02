import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'game_widgets.dart';
import 'voice_widgets.dart';

const Color _ink = Color(0xFF7C4DFF);

/// Letter & Name Tracing (SPEC FR-TOY-03, Appendix B: pre-writing). Lines
/// and curves first, then capitals, then small letters, then the whole
/// alphabet with her own name in between, a letter at a time. Each visit
/// deals every letter of its level before any comes round again. A green
/// dot shows where each stroke starts and little arrows which way it goes;
/// the ink follows her finger only along the path. Each letter is named as
/// it comes up and sounded out when it's done ("B. Buh, buh, ball.").
class TracingGame extends StatefulWidget {
  const TracingGame(this.c, {super.key});
  final GameController c;

  @override
  State<TracingGame> createState() => TracingGameState();
}

@visibleForTesting
class TracingGameState extends State<TracingGame> with RoundVoice {
  List<String> _glyphs = const [];

  /// What this visit's rounds traced, so every letter comes up in turn.
  final List<List<String>> _traced = [];
  int _at = 0, _slips = 0, _strokes = 0, _deal = 0;
  bool _done = false;
  Timer? _next, _ask;

  @visibleForTesting
  List<String> get debugGlyphs => _glyphs;

  @visibleForTesting
  int get debugAt => _at;

  bool get _isName => _glyphs.length > 1;

  @override
  GameController get voiceOf => widget.c;

  /// Her name opens with "Let's write your name!"; after that, and for a
  /// single letter, the letter to trace. A line has no name: how it's done.
  @override
  String? get promptClip => _isName && _at == 0 ? VoiceLine.traceName : (glyphFor(_glyphs[_at]).isStroke ? VoiceLine.traceLines : letterNameClip(_glyphs[_at]));

  @override
  void initState() {
    super.initState();
    _newRound();
  }

  @override
  void dispose() {
    _next?.cancel();
    _ask?.cancel();
    super.dispose();
  }

  void _newRound() {
    _glyphs = letterTraceRound(widget.c.level, widget.c.random, name: widget.c.kid.name, done: _traced);
    _traced.add(_glyphs);
    _at = 0;
    _slips = 0;
    _strokes = 0;
    _done = false;
    _deal++;
    _ask?.cancel();
    askSoon();
    // How a line is traced is said once; after that only into a long pause.
    if (_traced.length > 1 && glyphFor(_glyphs.first).isStroke) skipAsk();
    // Her name: then its first letter.
    if (_isName) _ask = Timer(const Duration(milliseconds: 600) + afterVoice(VoiceLine.traceName), _sayGlyph);
    if (mounted) setState(() {});
  }

  void _sayGlyph() {
    final g = _glyphs[_at];
    if (!glyphFor(g).isStroke) widget.c.say(letterNameClip(g));
  }

  void _onTrace(TraceEvent e, Tracer t) {
    stillHere();
    switch (e) {
      case TraceEvent.strayed:
        widget.c.cue();
      case TraceEvent.strokeDone:
        widget.c.sound(Sfx.pop, volume: 0.5);
      case TraceEvent.glyphDone:
        _glyphDone(t);
      case TraceEvent.none || TraceEvent.started || TraceEvent.moved:
        break;
    }
  }

  void _glyphDone(Tracer t) {
    _ask?.cancel();
    _slips += t.slips;
    _strokes += t.glyph.strokes.length;
    widget.c.sound(Sfx.sparkle);
    final g = _glyphs[_at];
    final last = _at == _glyphs.length - 1;
    final said = !t.glyph.isStroke && !(last && _isName);
    if (said) widget.c.say(letterClip(g));
    if (!last) {
      // The next letter's name waits for this one's sound to finish.
      const beat = Duration(milliseconds: 2200);
      quiet();
      _next = Timer(said ? afterVoice(letterClip(g), atLeast: beat) : beat, () {
        if (!mounted) return;
        setState(() => _at++);
        askSoon(after: Duration.zero);
      });
      return;
    }
    quiet();
    setState(() => _done = true);
    if (_isName) widget.c.say(VoiceLine.traceNameDone);
    unawaited(widget.c.finishRound(resultFor(_slips, allowed: _strokes), emoji: '✏️'));
    _next = Timer(const Duration(milliseconds: 3600), _newRound);
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final g = glyphFor(_glyphs[_at]);
    // Name letters share one band, so small letters stay small.
    final (top, bottom) = _isName ? (0.0, 14.0) : (g.isStroke ? (0.0, 10.0) : (0.0, g.bottom > 10.6 ? 14.0 : 10.0));
    final label = _isName ? 'Trace your name: ${_glyphs.join()}' : (g.isStroke ? 'Trace the line' : 'Trace ${g.char}');
    return Backdrop(
      top: const Color(0xFFFFFBF2),
      bottom: const Color(0xFFF1ECFF),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PlayArea(
            top: 130,
            child: TraceBoard(
              key: ValueKey('$_deal.$_at'),
              glyph: g,
              frameTop: top,
              frameBottom: bottom,
              paperLines: !g.isStroke,
              hint: idleHint,
              onEvent: _onTrace,
            ),
          ),
          TopPrompt(
            child: PromptPill(
              id: 'tracing.ask',
              label: _done ? 'All traced!' : label,
              onSayAgain: sayPrompt,
              children: [
                DEmoji('✏️', size: 44 * t.scale),
                SizedBox(width: t.space.sm),
                if (g.isStroke)
                  GlyphView(g.char, height: 44 * t.scale, color: _ink, weight: 1.6)
                else
                  // Her name as she writes it: done letters in color, this one
                  // in ink, the rest waiting in grey.
                  for (var i = 0; i < _glyphs.length; i++)
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: 2 * t.scale),
                      child: GlyphView(
                        _glyphs[i],
                        height: 52 * t.scale,
                        frameTop: 0,
                        frameBottom: 14,
                        color: i < _at || _done ? letterColor(_glyphs[i]) : (i == _at ? _ink : const Color(0xFFCFC8E0)),
                      ),
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Number Tracing (SPEC FR-TOY-03, Appendix B: numerals, 1–5 → 0–9 → 10–20).
/// The voice names the number; once it's traced, that many things pop up and
/// the voice counts them ("One, two, three."). A number past nine is ten and
/// some more, the way she'll learn to see it: its two digits are traced one
/// after the other, then a whole ten-frame fills at once ("Ten.") and the
/// rest are counted on into a second one ("Eleven. Twelve.").
class NumbersGame extends StatefulWidget {
  const NumbersGame(this.c, {super.key});
  final GameController c;

  @override
  State<NumbersGame> createState() => NumbersGameState();
}

@visibleForTesting
class NumbersGameState extends State<NumbersGame> with RoundVoice {
  static const _things = ['🍎', '⭐', '🐞', '🎈', '🐟', '🌸', '🍓', '🐥', '🦋', '🍪'];
  int? _n;
  String _thing = '🍎';
  int _shown = 0, _deal = 0;
  bool _done = false;
  Timer? _next, _count;

  @visibleForTesting
  int get debugNumber => _n!;

  @override
  GameController get voiceOf => widget.c;

  @override
  String? get promptClip => numberClip(_n!);

  @override
  void initState() {
    super.initState();
    _newRound();
  }

  @override
  void dispose() {
    _next?.cancel();
    _count?.cancel();
    super.dispose();
  }

  void _newRound() {
    final rng = widget.c.random;
    _n = numberTraceRound(widget.c.level, rng, last: _n);
    _thing = _things[rng.nextInt(_things.length)];
    _shown = 0;
    _done = false;
    _deal++;
    askSoon();
    if (mounted) setState(() {});
  }

  /// The pause for the cheer before counting starts, and the time each
  /// counted thing gets: a number clip runs up to ~1 s, and a beat of quiet
  /// after it keeps the words apart. A steady beat, not each clip's length:
  /// counting has a rhythm.
  static const _countLead = Duration(milliseconds: 1200);
  static const _countBeat = Duration(milliseconds: 1300);

  /// Counting beats a number takes: one per thing, or for ten and more one
  /// for the whole ten and one per thing after it.
  static int _beats(int n) => n >= 10 ? n - 9 : math.max(n, 1);

  void _countOne() {
    final n = _n!;
    setState(() => _shown = n >= 10 && _shown == 0 ? 10 : _shown + 1);
    // Each beat a little higher, from the first beat (the ten, past nine).
    widget.c.sound(Sfx.tap, volume: 0.35, rate: 1 + (n >= 10 ? _shown - 9 : _shown) * 0.06);
    widget.c.say(numberClip(_shown));
  }

  void _onTrace(TraceEvent e, Tracer t) {
    stillHere();
    switch (e) {
      case TraceEvent.strayed:
        widget.c.cue();
      case TraceEvent.strokeDone:
        widget.c.sound(Sfx.pop, volume: 0.5);
      case TraceEvent.glyphDone:
        quiet();
        widget.c.sound(Sfx.sparkle);
        setState(() => _done = true);
        unawaited(widget.c.finishRound(resultFor(t.slips, allowed: t.glyph.strokes.length), emoji: '🔢'));
        // After the cheer, each thing pops up as the voice says its number:
        // one clip per thing, so the voice can never run ahead of what she
        // sees (a single "one, two, three" clip did, at a pace too quick to
        // follow on the frame's small speaker).
        _count = Timer(_countLead, () {
          if (!mounted) return;
          if (_n == 0) return widget.c.say(countClip(0));
          _countOne();
          _count = Timer.periodic(_countBeat, (timer) {
            if (!mounted || _shown >= _n!) return timer.cancel();
            _countOne();
          });
        });
        _next = Timer(_countLead + _countBeat * _beats(_n!) + const Duration(milliseconds: 2400), _newRound);
      case TraceEvent.none || TraceEvent.started || TraceEvent.moved:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final n = _n!;
    // Not inside a Hop: its key changes with each cheer, which would start
    // the board (and its ink) over.
    final board = TraceBoard(key: ValueKey(_deal), glyph: glyphFor('$n'), hint: idleHint, onEvent: _onTrace);
    final things = tid(
      'numbers.count',
      Semantics(
        label: _done ? '$_shown of $n' : 'Nothing yet',
        excludeSemantics: true,
        child: LayoutBuilder(builder: (context, box) {
          // Past nine: ten and some more, in ten-frames.
          if (n >= 10) return Center(child: _TenFrames(shown: _shown, thing: _thing, box: box.biggest));
          final size = math.min(box.maxWidth / 3.4, box.maxHeight / 4.4).clamp(24.0, 110 * t.scale);
          return Center(
            child: n == 0 && _done
                ? DEmoji('🍽️', size: size * 1.6)
                : Wrap(
                    alignment: WrapAlignment.center,
                    spacing: size * 0.18,
                    runSpacing: size * 0.18,
                    children: [for (var i = 0; i < _shown; i++) Hop(count: 1, child: DEmoji(_thing, size: size))],
                  ),
          );
        }),
      ),
    );
    return Backdrop(
      top: const Color(0xFFF0FAFF),
      bottom: const Color(0xFFFFF5E8),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PlayArea(
            top: 130,
            child: LayoutBuilder(
              builder: (context, box) => box.maxWidth > box.maxHeight
                  ? Row(children: [Expanded(flex: 3, child: board), Expanded(flex: 2, child: things)])
                  : Column(children: [Expanded(flex: 3, child: board), Expanded(flex: 2, child: things)]),
            ),
          ),
          TopPrompt(
            child: PromptPill(
              id: 'numbers.ask',
              label: _done ? '$n!' : 'Trace $n',
              onSayAgain: sayPrompt,
              children: [DEmoji('✏️', size: 44 * t.scale), SizedBox(width: t.space.sm), GlyphView('$n', height: 48 * t.scale, color: _ink)],
            ),
          ),
        ],
      ),
    );
  }
}

/// Two ten-frames, side by side or one above the other (whichever gives the
/// bigger cells in [box]), filled row by row with [shown] things: the
/// first frame, then the second. 14 is a full frame and four more.
class _TenFrames extends StatelessWidget {
  const _TenFrames({required this.shown, required this.thing, required this.box});
  final int shown;
  final String thing;
  final Size box;

  @override
  Widget build(BuildContext context) {
    // A frame is five cells by two inside a rim of 0.3 cells; side by side
    // the frames are 0.4 cells apart, stacked a whole cell.
    final sideBySide = math.min(box.width / 11.6, box.height / 2.6);
    final oneOnTop = math.min(box.width / 5.6, box.height / 6.2);
    final stack = oneOnTop >= sideBySide;
    final cell = math.max(math.min(stack ? oneOnTop : sideBySide, 110 * DTheme.of(context).scale), 12.0);
    final frame = Size(cell * 5.6, cell * 2.6);
    final gap = cell * (stack ? 1 : 0.4);
    Offset origin(int f) => stack ? Offset(0, f * (frame.height + gap)) : Offset(f * (frame.width + gap), 0);
    final size = stack ? Size(frame.width, frame.height * 2 + gap) : Size(frame.width * 2 + gap, frame.height);
    return SizedBox.fromSize(
      size: size,
      child: Stack(
        children: [
          for (var f = 0; f < 2; f++)
            Positioned(
              left: origin(f).dx,
              top: origin(f).dy,
              width: frame.width,
              height: frame.height,
              child: RepaintBoundary(child: DStillPaint(painter: _TenFramePainter(cell), shareKey: 'numbers.tenframe', outset: EdgeInsets.only(bottom: cell * 0.12))),
            ),
          for (var i = 0; i < shown && i < 20; i++)
            Positioned(
              left: origin(i ~/ 10).dx + cell * (0.3 + (i % 5)) + cell * 0.12,
              top: origin(i ~/ 10).dy + cell * (0.3 + (i % 10) ~/ 5) + cell * 0.12,
              child: Hop(count: 1, child: DEmoji(thing, size: cell * 0.76)),
            ),
        ],
      ),
    );
  }
}

/// An empty ten-frame: a white board with a soft shadow and a lilac rim,
/// two rows of five faint cells.
class _TenFramePainter extends CustomPainter {
  const _TenFramePainter(this.cell);
  final double cell;

  @override
  void paint(Canvas canvas, Size size) {
    final board = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(cell * 0.4));
    canvas
      ..drawRRect(board.shift(Offset(0, cell * 0.1)), Paint()..color = const Color(0x1A2B2440))
      ..drawRRect(board, Paint()..color = Colors.white)
      ..drawRRect(
        board.deflate(cell * 0.06),
        Paint()
          ..color = const Color(0xFFEADFF7)
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(2, cell * 0.08),
      );
    final empty = Paint()..color = const Color(0x142B2440);
    for (var i = 0; i < 10; i++) {
      final r = Rect.fromLTWH(cell * (0.3 + i % 5) + cell * 0.06, cell * (0.3 + i ~/ 5) + cell * 0.06, cell * 0.88, cell * 0.88);
      canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(cell * 0.18)), empty);
    }
  }

  @override
  bool shouldRepaint(_TenFramePainter old) => old.cell != cell;
}

/// One glyph to trace: writing lines, a soft dotted path, a green dot where
/// the stroke starts (or where she left it), arrows showing the way, and
/// ink that follows her finger. Only the first finger traces.
class TraceBoard extends StatefulWidget {
  const TraceBoard({super.key, required this.glyph, required this.onEvent, this.frameTop = 0, this.frameBottom = 10, this.paperLines = true, this.hint = false});
  final Glyph glyph;
  final void Function(TraceEvent event, Tracer tracer) onEvent;

  /// The band the glyph sits in (glyph units): 0–10 for capitals and
  /// digits, 0–14 with room for descenders.
  final double frameTop, frameBottom;

  /// Top, middle and base lines, as on handwriting paper.
  final bool paperLines;

  /// She has paused: a light behind the dot where her finger goes.
  final bool hint;

  @override
  State<TraceBoard> createState() => _TraceBoardState();
}

class _TraceBoardState extends State<TraceBoard> {
  late Tracer _tracer = Tracer(widget.glyph);
  final _inked = ValueNotifier<int>(0);
  int? _pointer;
  Offset _origin = Offset.zero;
  double _unit = 1;

  @override
  void didUpdateWidget(TraceBoard old) {
    super.didUpdateWidget(old);
    if (old.glyph != widget.glyph) {
      _tracer = Tracer(widget.glyph);
      _inked.value++;
    }
  }

  @override
  void dispose() {
    _inked.dispose();
    super.dispose();
  }

  math.Point<double> _toGlyph(Offset local) => math.Point((local.dx - _origin.dx) / _unit, (local.dy - _origin.dy) / _unit);

  Offset _toBoard(math.Point<double> p) => _origin + Offset(p.x * _unit, p.y * _unit);

  void _handle(TraceEvent e) {
    if (e == TraceEvent.none) return;
    _inked.value++;
    // The dot and the waypoints move when a stroke ends or she wanders off.
    if (e != TraceEvent.moved && e != TraceEvent.started) setState(() {});
    widget.onEvent(e, _tracer);
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.glyph;
    final tracer = _tracer;
    return LayoutBuilder(builder: (context, box) {
      const pad = 1.4;
      final band = widget.frameBottom - widget.frameTop;
      _unit = math.min(box.maxHeight / (band + pad * 2), box.maxWidth / (math.max(g.width, 6) + pad * 2));
      _origin = Offset((box.maxWidth - g.width * _unit) / 2, (box.maxHeight - band * _unit) / 2 - widget.frameTop * _unit);
      // About as wide as the path.
      final dot = 1.9 * _unit;
      final resume = tracer.resume;
      final pts = tracer.done ? const <math.Point<double>>[] : g.strokes[tracer.stroke];
      // Points along the rest of this stroke, for tests to trace through.
      final waypoints = [for (var i = tracer.reached; i < pts.length; i += 6) pts[i], if (pts.isNotEmpty) pts.last];
      return Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_pointer != null) return;
          _pointer = e.pointer;
          _handle(tracer.down(_toGlyph(e.localPosition)));
        },
        onPointerMove: (e) {
          if (e.pointer == _pointer) _handle(tracer.move(_toGlyph(e.localPosition)));
        },
        onPointerUp: (e) => _lift(e.pointer),
        onPointerCancel: (e) => _lift(e.pointer),
        child: Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(painter: _PaperPainter(g, _origin, _unit, lines: widget.paperLines, top: widget.frameTop)),
              ),
            ),
            Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: _InkPainter(tracer, _origin, _unit, repaint: _inked)))),
            if (resume != null && widget.hint)
              Positioned(left: _toBoard(resume).dx - dot * 1.4, top: _toBoard(resume).dy - dot * 1.4, child: HintGlow(size: dot * 2.8)),
            if (resume != null)
              Positioned(
                left: _toBoard(resume).dx - dot / 2,
                top: _toBoard(resume).dy - dot / 2,
                child: IgnorePointer(child: _StartDot(size: dot)),
              ),
            for (var i = 0; i < waypoints.length; i++)
              Positioned(
                left: _toBoard(waypoints[i]).dx - 6,
                top: _toBoard(waypoints[i]).dy - 6,
                // Not hit-testable: an empty box never takes the finger.
                child: tid('trace.point.$i', const SizedBox(width: 12, height: 12)),
              ),
            Positioned(
              left: 0,
              bottom: 0,
              child: tid(
                'trace.board',
                Semantics(
                  label: tracer.done ? '${g.char} traced' : 'Tracing ${g.char}: ${tracer.stroke} of ${g.strokes.length} done',
                  excludeSemantics: true,
                  child: const SizedBox(width: 12, height: 12),
                ),
              ),
            ),
          ],
        ),
      );
    });
  }

  void _lift(int pointer) {
    if (pointer != _pointer) return;
    _pointer = null;
    _tracer.up();
  }
}

/// Handwriting lines and the glyph's path: a wide soft band with a dotted
/// middle.
class _PaperPainter extends CustomPainter {
  const _PaperPainter(this.g, this.origin, this.unit, {required this.lines, required this.top});
  final Glyph g;
  final Offset origin;
  final double unit;
  final bool lines;
  final double top;

  Offset _at(math.Point<double> p) => origin + Offset(p.x * unit, p.y * unit);

  @override
  void paint(Canvas canvas, Size size) {
    if (lines) {
      final line = Paint()
        ..color = const Color(0xFFBCD4F0)
        ..strokeWidth = math.max(2, unit * 0.12);
      for (final y in [0.0, 10.0]) {
        canvas.drawLine(Offset(0, origin.dy + y * unit), Offset(size.width, origin.dy + y * unit), line);
      }
      // The dashed middle line.
      final mid = origin.dy + 5 * unit;
      for (var x = 0.0; x < size.width; x += unit * 1.2) {
        canvas.drawLine(Offset(x, mid), Offset(x + unit * 0.6, mid), line);
      }
    }
    final band = Paint()
      ..color = const Color(0xFFE9E3F8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0 * unit
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final dots = Paint()..color = Colors.white;
    for (final s in g.strokes) {
      if (s.length == 1) {
        canvas.drawCircle(_at(s.first), unit * 1.1, Paint()..color = const Color(0xFFE9E3F8));
        continue;
      }
      final path = Path()..moveTo(_at(s.first).dx, _at(s.first).dy);
      for (final p in s.skip(1)) {
        path.lineTo(_at(p).dx, _at(p).dy);
      }
      canvas.drawPath(path, band);
      for (var i = 0; i < s.length; i += 4) {
        canvas.drawCircle(_at(s[i]), unit * 0.13, dots);
      }
    }
  }

  @override
  bool shouldRepaint(_PaperPainter old) => old.g != g || old.origin != origin || old.unit != unit || old.lines != lines;
}

/// What she has traced, and arrows along the rest of the current stroke.
class _InkPainter extends CustomPainter {
  _InkPainter(this.t, this.origin, this.unit, {required Listenable repaint}) : super(repaint: repaint);
  final Tracer t;
  final Offset origin;
  final double unit;

  Offset _at(math.Point<double> p) => origin + Offset(p.x * unit, p.y * unit);

  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = _ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3 * unit
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    void run(List<math.Point<double>> s, int upTo) {
      if (s.length == 1) {
        canvas.drawCircle(_at(s.first), unit * 0.85, Paint()..color = _ink);
        return;
      }
      if (upTo < 1) return;
      final path = Path()..moveTo(_at(s.first).dx, _at(s.first).dy);
      for (final p in s.skip(1).take(upTo)) {
        path.lineTo(_at(p).dx, _at(p).dy);
      }
      canvas.drawPath(path, ink);
    }

    final strokes = t.glyph.strokes;
    for (var i = 0; i < strokes.length && i < t.stroke; i++) {
      run(strokes[i], strokes[i].length);
    }
    if (t.done) return;
    final s = strokes[t.stroke];
    if (s.length > 1) run(s, t.reached);
    // Arrows: little chevrons pointing the way, every two and a half units.
    final arrow = Paint()
      ..color = const Color(0xFFB4A6E0)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.22 * unit
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (var i = t.reached + 6; i + 2 < s.length; i += 10) {
      final a = _at(s[i]), b = _at(s[i + 2]);
      final d = b - a;
      if (d.distance == 0) continue;
      final dir = d / d.distance;
      final side = Offset(-dir.dy, dir.dx);
      final tip = a + dir * unit * 0.35;
      canvas.drawPath(
        Path()
          ..moveTo((tip - dir * unit * 0.45 + side * unit * 0.4).dx, (tip - dir * unit * 0.45 + side * unit * 0.4).dy)
          ..lineTo(tip.dx, tip.dy)
          ..lineTo((tip - dir * unit * 0.45 - side * unit * 0.4).dx, (tip - dir * unit * 0.45 - side * unit * 0.4).dy),
        arrow,
      );
    }
  }

  @override
  bool shouldRepaint(_InkPainter old) => old.t != t || old.origin != origin || old.unit != unit;
}

/// Where to put her finger: a green dot that gently breathes (at 30 fps on
/// the slowest displays; still with reduced motion).
class _StartDot extends StatefulWidget {
  const _StartDot({required this.size});
  final double size;

  @override
  State<_StartDot> createState() => _StartDotState();
}

class _StartDotState extends State<_StartDot> with SingleTickerProviderStateMixin {
  late final AmbientTicker _ticker = AmbientTicker(this, _tick, fps: () => DTheme.of(context).policy.ambientFps);
  final _phase = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    unawaited(_ticker.start());
  }

  @override
  void dispose() {
    _ticker.dispose();
    _phase.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    final t = DTheme.of(context);
    if (t.reducedMotion) return;
    _phase.value = (elapsed.inMilliseconds % 1400) / 1400;
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
        valueListenable: _phase,
        builder: (context, p, child) => Transform.scale(scale: 1 + 0.14 * math.sin(p * math.pi), child: child),
        // Painted once; only the scale changes.
        child: RepaintBoundary(
          child: Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              color: const Color(0xFF3CC36B),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: widget.size * 0.14),
            ),
          ),
        ),
      );
}
