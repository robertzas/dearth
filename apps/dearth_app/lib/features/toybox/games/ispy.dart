import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'game_widgets.dart';
import 'shapes.dart';
import 'storytime.dart';
import 'voice_widgets.dart';

/// The colors I Spy names, as paint.
const Map<String, Color> kSpyPaint = {
  'red': Color(0xFFE53935),
  'orange': Color(0xFFFB8C00),
  'yellow': Color(0xFFFDD835),
  'green': Color(0xFF43A047),
  'blue': Color(0xFF1E88E5),
  'purple': Color(0xFF8E24AA),
  'pink': Color(0xFFF06292),
  'brown': Color(0xFF8D6E63),
  'white': Color(0xFFFFFFFF),
  'black': Color(0xFF212121),
};

const Map<String, ToyShape> _spyShapes = {
  'round': ToyShape.circle,
  'star': ToyShape.star,
  'heart': ToyShape.heart,
  'triangle': ToyShape.triangle,
  'square': ToyShape.square,
};

/// I Spy (SPEC FR-TOY-03, Appendix B: vocabulary and attention). Things stand
/// about in one of Story Time's scenes, some half behind a bush or a rock, and
/// the voice spies one: something yellow, then something round, then something
/// that starts with B. The pill shows the clue too (a dab of paint, a shape, a
/// letter). A wrong thing says its name; the right one comes out from behind
/// its bush and the voice says why ("The banana is yellow!"). After two misses
/// the one she's looking for glows.
class SpyGame extends StatefulWidget {
  const SpyGame(this.c, {super.key});
  final GameController c;

  @override
  State<SpyGame> createState() => SpyGameState();
}

@visibleForTesting
class SpyGameState extends State<SpyGame> with RoundVoice {
  SpyRound? _round;

  /// How far each thing is nudged in the room its place leaves it (−1 to 1),
  /// so the scene looks scattered rather than tiled.
  List<Offset> _nudges = const [];
  final _tried = <String>{};
  final _wiggles = <String, int>{};
  int _slips = 0, _deal = 0;
  bool _solved = false;
  Timer? _next;

  @visibleForTesting
  SpyRound get debugRound => _round!;

  @override
  GameController get voiceOf => widget.c;

  @override
  String? get promptClip => spyClip(_round!.clue, _round!.value);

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
    final rng = widget.c.random;
    final r = _round = spyRound(widget.c.level, rng, last: _round?.answer.word, lastScene: _round?.scene);
    _nudges = [for (final _ in r.things) Offset(rng.nextDouble() * 2 - 1, rng.nextDouble() * 2 - 1)];
    _tried.clear();
    _slips = 0;
    _solved = false;
    _deal++;
    askSoon();
    if (mounted) setState(() {});
  }

  void _pick(PictureWord w) {
    final r = _round!;
    if (_solved) return;
    stillHere();
    if (w != r.answer) {
      widget.c.say(w.clip);
      // Asked again it only says its name again: one thing is one slip.
      if (!_tried.contains(w.word)) {
        _slips++;
        widget.c.cue();
      }
      setState(() {
        _tried.add(w.word);
        _wiggles[w.word] = (_wiggles[w.word] ?? 0) + 1;
      });
      return;
    }
    quiet();
    widget.c.sound(Sfx.sparkle);
    final why = spyYesClip(r.clue, w);
    widget.c.say(why);
    setState(() => _solved = true);
    unawaited(widget.c.finishRound(countingResult(_slips), emoji: w.emoji));
    _next = Timer(afterVoice(why, atLeast: const Duration(milliseconds: 3000)), _newRound);
  }

  String get _clueText => switch (_round!.clue) {
        SpyClue.color => 'something ${_round!.value}',
        SpyClue.shape => _round!.value == 'round' || _round!.value == 'square' ? 'something ${_round!.value}' : 'something shaped like a ${_round!.value}',
        SpyClue.letter => 'something that starts with ${_round!.value}',
      };

  Widget _clue(DTheme t) {
    final r = _round!;
    final s = 56 * t.scale;
    return switch (r.clue) {
      SpyClue.color => Container(
          width: s,
          height: s,
          decoration: BoxDecoration(color: kSpyPaint[r.value], shape: BoxShape.circle, border: Border.all(color: const Color(0x33000000), width: 2)),
        ),
      SpyClue.shape => ToyShapeView(_spyShapes[r.value]!, size: s, color: const Color(0xFF9E9AAE)),
      SpyClue.letter => LetterPair(r.value, height: s),
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final r = _round!;
    final screen = MediaQuery.sizeOf(context);
    final wide = screen.width > screen.height;
    return Stack(
      fit: StackFit.expand,
      children: [
        // High ground, so that everything stands on it.
        RepaintBoundary(child: DStillPaint(painter: StoryScenePainter(r.scene, ground: (wide ? 0.29 : 0.17) - (r.scene == StoryScene.sea ? StoryScenePainter.seabed : 0)))),
        PlayArea(
          top: 120,
          child: LayoutBuilder(builder: (context, box) {
            // Two rows across a wide scene, two columns up a tall one; the
            // front row is nearest, and biggest.
            final n = r.things.length;
            final cols = wide ? (n / 2).ceil() : 2;
            final rows = (n / cols).ceil();
            final cell = Size(box.maxWidth / cols, box.maxHeight / rows);
            final base = math.min(math.min(cell.width * 0.8, cell.height * 0.84), 300 * t.scale);
            ({PictureWord word, Offset at, double size, bool flip}) place(int i) {
              final row = i ~/ cols;
              final size = base * (rows == 1 ? 1 : 0.8 + 0.2 * row / (rows - 1));
              final inRow = math.min(cols, n - row * cols);
              final center = Offset((i % cols + 0.5 + (cols - inRow) / 2) * cell.width, (row + 0.5) * cell.height);
              // Room left over once the thing, and what hides it, are in.
              final room = Offset(math.max(0, cell.width - size * 1.15), math.max(0, cell.height - size * 1.1)) / 2;
              return (word: r.things[i], at: center + Offset(_nudges[i].dx * room.dx, _nudges[i].dy * room.dy), size: size, flip: _nudges[i].dx > 0);
            }

            // Drawn from the back to the front; the one she found, before
            // everything.
            final places = [for (var i = 0; i < n; i++) place(i)]..sort((a, b) => a.at.dy.compareTo(b.at.dy));
            bool found(PictureWord w) => _solved && w == r.answer;
            places.sort((a, b) => (found(a.word) ? 1 : 0) - (found(b.word) ? 1 : 0));
            return Stack(
              key: ValueKey(_deal),
              clipBehavior: Clip.none,
              children: [
                for (final p in places) ...[
                  Positioned(
                    key: ValueKey(p.word.word),
                    left: p.at.dx - p.size / 2,
                    top: p.at.dy - p.size / 2,
                    child: _Thing(
                      word: p.word,
                      size: p.size,
                      tried: _tried.contains(p.word.word),
                      hint: (_slips >= 2 || idleHint) && p.word == r.answer && !_solved,
                      found: found(p.word),
                      wiggles: _wiggles[p.word.word] ?? 0,
                      onTap: () => _pick(p.word),
                    ),
                  ),
                  // Over the thing's lower third. A finger on it is a finger
                  // on the thing.
                  if (r.hidden.contains(p.word) && !found(p.word))
                    Positioned(
                      key: ValueKey('${p.word.word} hides'),
                      left: p.at.dx - p.size * (p.flip ? 0.52 : 0.64),
                      top: p.at.dy + p.size * 0.08,
                      width: p.size * 1.16,
                      height: p.size * 0.46,
                      child: IgnorePointer(child: RepaintBoundary(child: DStillPaint(painter: _CoverPainter(r.scene, flip: p.flip)))),
                    ),
                ],
              ],
            );
          }),
        ),
        TopPrompt(
          child: PromptPill(
            id: 'ispy.ask',
            label: _solved ? 'You found it: ${r.answer.word}!' : 'I spy $_clueText',
            onSayAgain: sayPrompt,
            children: [DEmoji('👁️', size: 48 * t.scale), SizedBox(width: t.space.sm), _clue(t)],
          ),
        ),
      ],
    );
  }
}

class _Thing extends StatelessWidget {
  const _Thing({required this.word, required this.size, required this.tried, required this.hint, required this.found, required this.wiggles, required this.onTap});
  final PictureWord word;
  final double size;
  final bool tried, hint, found;
  final int wiggles;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // Color and shape in the label too, for grown-ups' screen readers.
    final label = [word.word, ?word.color, ?word.shape].join(', ');
    return DPressable(
      id: 'ispy.thing.${word.word}',
      semanticLabel: found ? '$label, found' : label,
      excludeSemantics: true,
      onTap: onTap,
      pressedScale: 0.92,
      borderRadius: BorderRadius.circular(size / 2),
      child: Hop(
        count: found ? 1 : 0,
        child: Wiggle(
          count: wiggles,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            width: size,
            height: size,
            alignment: Alignment.center,
            // Nothing round it in the scene until it's tried, hinted or found.
            decoration: BoxDecoration(
              color: found || hint ? const Color(0xDDFFF6D0) : Color(tried ? 0x66FFFFFF : 0x00FFFFFF),
              shape: BoxShape.circle,
              border: Border.all(color: hint || found ? const Color(0xFFFFC93C) : const Color(0x00FFC93C), width: 6),
              // A solid halo, never an animated blur.
              boxShadow: [BoxShadow(color: hint ? const Color(0x88FFD54F) : const Color(0x00FFD54F), spreadRadius: hint ? 10 : 0)],
            ),
            child: DEmoji(word.emoji, size: size * 0.76),
          ),
        ),
      ),
    );
  }
}

/// What a thing hides behind: a bush on a meadow, rocks by the sea, a drift
/// in the snow. In the scene's own colors, so it's never what is asked for.
class _CoverPainter extends CustomPainter {
  const _CoverPainter(this.scene, {required this.flip});
  final StoryScene scene;
  final bool flip;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    if (flip) {
      canvas
        ..translate(w, 0)
        ..scale(-1, 1);
    }
    // Lumps (centre and radius, in widths and heights) on a flat foot.
    void lumps(List<(double, double, double)> at, Color color) {
      final paint = Paint()..color = color;
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(-w, -h, w * 3, h * 2));
      for (final (x, y, r) in at) {
        canvas.drawCircle(Offset(x * w, y * h), r * h, paint);
      }
      canvas.restore();
    }

    void bush(Color dark, Color light) {
      lumps(const [(0.14, 0.82, 0.3), (0.32, 0.55, 0.44), (0.56, 0.48, 0.47), (0.76, 0.64, 0.4), (0.9, 0.85, 0.25), (0.32, 0.85, 0.4), (0.52, 0.85, 0.4), (0.72, 0.85, 0.4)], dark);
      lumps(const [(0.3, 0.42, 0.2), (0.54, 0.32, 0.22), (0.75, 0.52, 0.17), (0.42, 0.74, 0.13), (0.64, 0.72, 0.14)], light);
    }

    void rock(double x0, double x1, double top, Color dark, Color light) {
      final path = Path()
        ..moveTo(x0 * w, h)
        ..quadraticBezierTo((x0 + 0.01) * w, h * (top + 0.25), (x0 + (x1 - x0) * 0.3) * w, h * top)
        ..quadraticBezierTo((x0 + (x1 - x0) * 0.62) * w, h * (top - 0.08), (x0 + (x1 - x0) * 0.82) * w, h * (top + 0.22))
        ..quadraticBezierTo(x1 * w, h * (top + 0.5), x1 * w, h)
        ..close();
      canvas
        ..drawPath(path, Paint()..color = dark)
        ..save()
        ..clipPath(path)
        ..drawOval(Rect.fromLTRB((x0 - 0.02) * w, h * (top - 0.2), (x0 + (x1 - x0) * 0.68) * w, h * (top + 0.42)), Paint()..color = light)
        ..restore();
    }

    switch (scene) {
      case StoryScene.sunset:
        bush(const Color(0xFF4C8A55), const Color(0xFF63A163));
      case StoryScene.night:
        bush(const Color(0xFF1F463E), const Color(0xFF2B574C));
      case StoryScene.beach || StoryScene.sea || StoryScene.space:
        rock(0.36, 0.99, 0.2, const Color(0xFF8A8F9C), const Color(0xFFA9AEBA));
        rock(0.02, 0.56, 0.36, const Color(0xFF777C8A), const Color(0xFF969BA8));
      case StoryScene.snow:
        lumps(const [(0.2, 0.92, 0.5), (0.5, 0.85, 0.75), (0.8, 0.95, 0.48)], const Color(0xFFCFDFEF));
        lumps(const [(0.2, 1.02, 0.5), (0.5, 0.95, 0.75), (0.8, 1.05, 0.48)], const Color(0xFFF7FBFF));
      case StoryScene.day || StoryScene.rain || StoryScene.party:
        bush(const Color(0xFF55A25A), const Color(0xFF6FBA6C));
    }
  }

  @override
  bool shouldRepaint(_CoverPainter old) => old.scene != scene || old.flip != flip;
}
