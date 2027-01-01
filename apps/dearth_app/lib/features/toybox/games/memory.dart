import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../../../shared/face_photo.dart';
import '../game_host.dart';
import '../toybox_data.dart';
import 'voice_widgets.dart';

const Color _hue = Color(0xFF7067E8);
const Color _matchedRing = Color(0xFF4CC46A);

/// Memory Match (SPEC FR-TOY-02, Appendix B: working memory). The cards lie
/// face down and she turns two at a time. A pair stays up with a sparkle; two
/// that differ just turn back over, so nothing is ever "wrong". The first
/// levels show every face for a moment before the cards turn. Every other
/// board shows the family's own faces, once enough of them have a photo.
class MemoryGame extends StatefulWidget {
  const MemoryGame(this.c, {super.key});
  final GameController c;

  @override
  State<MemoryGame> createState() => MemoryGameState();
}

@visibleForTesting
class MemoryGameState extends State<MemoryGame> with RoundVoice {
  /// The cards' faces: emoji, or on a family board profile ids.
  List<String> _deck = const [];
  late final Map<String, Profile> _people = {for (final p in widget.c.people) p.id: p};
  bool _family = false;
  final _up = <int>[];
  final _matched = <int>{};
  int _misses = 0, _deal = 0;
  bool _peeking = false;

  /// Two different faces showing, about to turn back.
  bool _differ = false;
  Timer? _timer;

  /// The faces in board order, for tests.
  @visibleForTesting
  List<String> get debugDeck => _deck;

  @visibleForTesting
  bool get debugPeeking => _peeking;

  @override
  GameController get voiceOf => widget.c;

  @override
  String? get promptClip => VoiceLine.memoryAsk;

  /// A long pause: two cards that match glow, the one she has turned among
  /// them.
  Set<int> get _hinted {
    if (!idleHint || _differ) return const {};
    final open = [for (var i = 0; i < _deck.length; i++) if (!_matched.contains(i)) i];
    final first = _up.firstOrNull ?? open.firstOrNull;
    return first == null ? const {} : {for (final i in open) if (_deck[i] == _deck[first]) i};
  }

  @visibleForTesting
  Set<int> get debugHinted => _hinted;

  @override
  void initState() {
    super.initState();
    _newBoard();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _newBoard() {
    _timer?.cancel();
    final level = widget.c.level;
    final family = memoryFamily(level, [for (final f in whoFaces(widget.c.people, widget.c.kid.id)) f.id], lastWasFamily: _family);
    _family = family.isNotEmpty;
    _deck = _family ? memoryDeck(level, widget.c.random, faces: family) : memoryDeck(level, widget.c.random);
    _deal++;
    _up.clear();
    _matched.clear();
    _misses = 0;
    _differ = false;
    _peeking = memoryPeek(level);
    if (_peeking) {
      _timer = Timer(const Duration(milliseconds: 2200), () {
        if (!mounted) return;
        setState(() => _peeking = false);
        askSoon(after: Duration.zero);
      });
    } else {
      askSoon();
    }
    if (mounted) setState(() {});
  }

  void _turn(int i) {
    if (_peeking || _matched.contains(i) || _up.contains(i)) return;
    if (_differ) {
      // She is already after the next card: turn the last two back now.
      _timer?.cancel();
      _up.clear();
      _differ = false;
    }
    if (_up.length == 2) return; // a pair settling in
    widget.c.sound(Sfx.tap, volume: 0.7);
    stillHere();
    skipAsk();
    setState(() => _up.add(i));
    // Each card says what it is (when the voice knows the word); a second
    // card that matches says so instead.
    final match = _up.length == 2 && _deck[_up[0]] == _deck[_up[1]];
    final name = emojiWordClip(_deck[i]);
    if (match) {
      widget.c.say(VoiceLine.memoryMatch);
    } else if (name != null) {
      widget.c.say(name);
    }
    if (_up.length < 2) return;
    final a = _up[0], b = _up[1];
    if (match) {
      _timer = Timer(const Duration(milliseconds: 420), () => _pair(a, b));
    } else {
      _misses++;
      _differ = true;
      _timer = Timer(const Duration(milliseconds: 1300), () {
        if (!mounted) return;
        setState(() {
          _up.clear();
          _differ = false;
        });
      });
    }
  }

  void _pair(int a, int b) {
    if (!mounted) return;
    widget.c.sound(Sfx.sparkle);
    setState(() {
      _matched
        ..add(a)
        ..add(b);
      _up.clear();
      // The next pair is hers to find.
      idleHint = false;
    });
    if (_matched.length < _deck.length) return;
    quiet();
    unawaited(widget.c.finishRound(memoryResult(_deck.length ~/ 2, _misses), emoji: _family ? '👪' : _deck[a]));
    _timer = Timer(const Duration(milliseconds: 2600), _newBoard);
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final hinted = _hinted;
    return Stack(
      fit: StackFit.expand,
      children: [
        const RepaintBoundary(child: DStillPaint(painter: _BackdropPainter())),
        SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(t.space.lg, 96 * t.scale, t.space.lg, t.space.lg),
            child: LayoutBuilder(builder: (context, box) {
              final gap = 14 * t.scale;
              final grid = memoryGrid(_deck.length, box.biggest, gap: gap, maxWidth: 300 * t.scale);
              return Center(
                child: SizedBox(
                  width: grid.cols * grid.card.width + gap * (grid.cols - 1),
                  child: Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    alignment: WrapAlignment.center,
                    children: [
                      for (var i = 0; i < _deck.length; i++)
                        _Card(
                          key: ValueKey('$_deal.$i'),
                          index: i,
                          face: _deck[i],
                          person: _family ? _people[_deck[i]] : null,
                          up: _peeking || _up.contains(i) || _matched.contains(i),
                          matched: _matched.contains(i),
                          hint: hinted.contains(i),
                          size: grid.card,
                          onTap: () => _turn(i),
                        ),
                    ],
                  ),
                ),
              );
            }),
          ),
        ),
        if (_peeking)
          Positioned(
            top: t.space.md,
            left: 0,
            right: 0,
            child: SafeArea(child: Center(child: tid('memory.look', Semantics(label: 'Look!', excludeSemantics: true, child: GamePill(children: [DEmoji('👀', size: 44 * t.scale)]))))),
          )
        else
          TopPrompt(
            child: PromptPill(
              id: 'memory.ask',
              label: _matched.length == _deck.length ? 'All found!' : 'Find two that match',
              onSayAgain: sayPrompt,
              children: [DEmoji('⭐', size: 40 * t.scale), SizedBox(width: t.space.xs), DEmoji('⭐', size: 40 * t.scale)],
            ),
          ),
      ],
    );
  }
}

/// The columns that make [n] cards (width ÷ height = [aspect]) as big as
/// they can be in [area], up to [maxWidth] each.
@visibleForTesting
({int cols, Size card}) memoryGrid(int n, Size area, {double gap = 12, double aspect = 0.82, double maxWidth = double.infinity}) {
  final grids = [
    for (var cols = 1; cols <= n; cols++)
      (cols: cols, rows: (n / cols).ceil(), w: math.min(math.min((area.width - gap * (cols - 1)) / cols, (area.height - gap * ((n / cols).ceil() - 1)) / (n / cols).ceil() * aspect), maxWidth)),
  ];
  final biggest = grids.map((g) => g.w).reduce(math.max);
  // Among the biggest cards, the squarest board with no gaps is easiest to
  // scan; a wide screen takes the extra column, a tall one the extra row.
  double score(({int cols, int rows, double w}) g) => (g.cols - g.rows).abs() + 3.0 * (g.cols * g.rows - n) + (area.width >= area.height ? -g.cols : g.cols) * 0.01;
  final best = grids.where((g) => g.w >= biggest - 1).reduce((a, b) => score(b) < score(a) ? b : a);
  return (cols: best.cols, card: Size(best.w, best.w / aspect));
}

class _Card extends StatelessWidget {
  const _Card({super.key, required this.index, required this.face, required this.person, required this.up, required this.matched, required this.hint, required this.size, required this.onTap});
  final int index;
  final String face;

  /// Whose face it is, on a family board.
  final Profile? person;
  final bool up, matched, hint;
  final Size size;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size.width * 0.14);
    return DPressable(
      id: 'memory.card.$index',
      // The face is read out once it shows, the way she sees it.
      semanticLabel: up ? (person?.nickname ?? person?.name ?? face) : 'Card ${index + 1}',
      excludeSemantics: true,
      onTap: onTap,
      pressedScale: 0.94,
      borderRadius: radius,
      // A solid halo, as on a hinted tile (`PictureTile`).
      child: DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, boxShadow: hint ? [BoxShadow(color: const Color(0xFFFFC93C), spreadRadius: size.width * 0.05)] : const []),
        child: RepaintBoundary(child: TweenAnimationBuilder<double>(
          tween: Tween(end: up ? 1 : 0),
          duration: const Duration(milliseconds: 340),
          curve: Curves.easeInOutCubic,
          builder: (context, k, _) {
            final showFace = k >= 0.5;
            // At rest a card is drawn flat: a perspective matrix (even with
            // no turn in it) sends everything under it down the GPU's slow
            // path on every frame, and a board of them cost the kitchen
            // frame 100–400 ms a frame.
            final side = SizedBox.fromSize(size: size, child: RepaintBoundary(child: showFace ? _Face(face: face, person: person, matched: matched, radius: radius) : _Back(radius: radius)));
            if (k == 0 || k == 1) return side;
            final m = Matrix4.identity()
              ..setEntry(3, 2, 0.001)
              ..rotateY(math.pi * k);
            // Past halfway the card shows its other side, not a mirror image.
            if (showFace) m.rotateY(math.pi);
            return Transform(
              alignment: Alignment.center,
              transform: m,
              child: side,
            );
          },
        )),
      ),
    );
  }
}

class _Face extends StatelessWidget {
  const _Face({required this.face, required this.person, required this.matched, required this.radius});
  final String face;
  final Profile? person;
  final bool matched;
  final BorderRadius radius;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final p = person;
    return LayoutBuilder(builder: (context, box) {
      final card = DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: radius,
          border: Border.all(color: matched ? _matchedRing : const Color(0xFFD9D6FA), width: box.maxWidth * (matched ? 0.05 : 0.025)),
          boxShadow: t.elevation.e1,
        ),
        child: Center(child: p == null ? DEmoji(face, size: box.maxWidth * 0.62) : ProfileAvatar(p, size: box.maxWidth * 0.84)),
      );
      if (!matched) return card;
      // A found pair hops once.
      return TweenAnimationBuilder<double>(
        tween: Tween(begin: 1.12, end: 1),
        duration: const Duration(milliseconds: 600),
        curve: Curves.elasticOut,
        builder: (context, s, child) => Transform.scale(scale: s, child: child),
        child: card,
      );
    });
  }
}

class _Back extends StatelessWidget {
  const _Back({required this.radius});
  final BorderRadius radius;

  // One image for every back in the deck: a gradient under a rounded edge
  // is drawn again on every frame otherwise (DStillPaint).
  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, boxShadow: DTheme.of(context).elevation.e1),
        child: const DStillPaint(shareKey: _BackPainter, painter: _BackPainter()),
      );
}

/// A card back: a violet card (its corners as round as the card's), an
/// inset frame and a four-point sparkle.
class _BackPainter extends CustomPainter {
  const _BackPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, Radius.circular(size.width * 0.14)),
      Paint()..shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color.lerp(_hue, Colors.white, 0.3)!, _hue]).createShader(box),
    );
    final s = size.shortestSide;
    final frame = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.025
      ..color = Colors.white.withValues(alpha: 0.55);
    canvas.drawRRect(RRect.fromRectAndRadius((Offset.zero & size).deflate(s * 0.08), Radius.circular(s * 0.09)), frame);
    final c = size.center(Offset.zero);
    final r = s * 0.24, w = s * 0.06;
    final star = Path()
      ..moveTo(c.dx, c.dy - r)
      ..quadraticBezierTo(c.dx + w, c.dy - w, c.dx + r, c.dy)
      ..quadraticBezierTo(c.dx + w, c.dy + w, c.dx, c.dy + r)
      ..quadraticBezierTo(c.dx - w, c.dy + w, c.dx - r, c.dy)
      ..quadraticBezierTo(c.dx - w, c.dy - w, c.dx, c.dy - r)
      ..close();
    canvas.drawPath(star, Paint()..color = Colors.white.withValues(alpha: 0.9));
    final dot = Paint()..color = Colors.white.withValues(alpha: 0.6);
    for (final (dx, dy) in [(-0.3, -0.3), (0.3, 0.3), (0.3, -0.3), (-0.3, 0.3)]) {
      canvas.drawCircle(c + Offset(dx * s, dy * s), s * 0.03, dot);
    }
  }

  @override
  bool shouldRepaint(_BackPainter old) => false;
}

/// The table: lavender into sky blue, corner to corner.
class _BackdropPainter extends CustomPainter {
  const _BackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas.drawRect(box, Paint()..shader = const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFFEDEBFF), Color(0xFFDDF3FF)]).createShader(box));
  }

  @override
  bool shouldRepaint(_BackdropPainter old) => false;
}
