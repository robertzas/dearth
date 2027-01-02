import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'game_widgets.dart';
import 'voice_widgets.dart';

/// Caterpillar Count (SPEC FR-TOY-03, Appendix B: counting to fifty). A
/// hungry caterpillar on a board of one to fifty. "Tap the red apple, and
/// count!": the next number is ripe and glows; she taps it, the caterpillar
/// munches it, the voice says it, and it stays as a segment of the body in
/// the color of its ten. Later the board ahead is in blossom and she picks
/// the next number from three apples in a basket; then it walks along a row
/// counting and stops where a number is missing; then it eats whole tens.
/// Ten numbers are a round, the next goes on from there, and at fifty it
/// spins a cocoon and flies off as a butterfly with a band of every ten in
/// its wings. A wrong apple wiggles and says its number; after two, or a
/// long pause, the right one glows.
class CaterpillarGame extends StatefulWidget {
  const CaterpillarGame(this.c, {super.key});
  final GameController c;

  @override
  State<CaterpillarGame> createState() => CaterpillarGameState();
}

/// A segment's color, by its ten: light, so the dark digits read on all five.
const List<Color> kTenColors = [Color(0xFF9BD94F), Color(0xFFFFD23F), Color(0xFFFF9A76), Color(0xFFC8A2F8), Color(0xFF74CBF7)];

const Color _kInk = Color(0xFF2B2440);
const Duration _kFlight = Duration(milliseconds: 380);

Color _tenColor(int n) => kTenColors[((n - 1) ~/ 10).clamp(0, kTenColors.length - 1)];

@visibleForTesting
class CaterpillarGameState extends State<CaterpillarGame> with SingleTickerProviderStateMixin, RoundVoice {
  CaterpillarRound? _round;

  /// The level this caterpillar is at. A step up waits for the next one, so
  /// every level counts from one; a step down doesn't wait.
  late int _level;

  /// How far it has eaten: the caterpillar's, not the round's.
  int _eaten = 0;

  /// The number she's asked for now; null while it eats, walks or rests.
  CaterpillarPick? _pick;
  final _tried = <int>{};
  final _hops = <int, int>{};
  final _wiggles = <int, int>{};
  final _appleWiggles = <int, int>{};
  int _slips = 0, _slipsHere = 0, _deal = 0;

  /// Whether the question has been asked this round: it isn't before every
  /// number.
  bool _asked = false;

  /// The basket apple on its way to the caterpillar.
  int? _flying;
  bool _fed = false, _turning = false;
  final _timers = <Timer>[];

  /// The turn into a butterfly, from the last number to the empty sky.
  late final AnimationController _show = AnimationController(vsync: this, duration: const Duration(milliseconds: 7500));

  /// Cells as they were last built: a bite changes two of the fifty.
  final _cells = <int, (Object, Widget)>{};

  @visibleForTesting
  CaterpillarRound get debugRound => _round!;

  @visibleForTesting
  CaterpillarPick? get debugPick => _pick;

  @visibleForTesting
  int get debugEaten => _eaten;

  @visibleForTesting
  bool get debugTurning => _turning;

  @override
  GameController get voiceOf => widget.c;

  @override
  String? get promptClip {
    final pick = _pick;
    if (pick == null) return null;
    return switch (_round!.ask) {
      CaterpillarAsk.tap => _eaten == 0 ? VoiceLine.caterpillarStart : findNumberClip(pick.number),
      CaterpillarAsk.next => VoiceLine.caterpillarNext,
      CaterpillarAsk.missing => VoiceLine.caterpillarMissing,
      CaterpillarAsk.tens => VoiceLine.caterpillarTens,
    };
  }

  bool get _hint => _pick != null && _flying == null && (idleHint || _slipsHere >= 2);

  @override
  void initState() {
    super.initState();
    _newRound();
  }

  @override
  void dispose() {
    for (final t in _timers) {
      t.cancel();
    }
    _show.dispose();
    super.dispose();
  }

  void _after(Duration d, VoidCallback f) => _timers.add(Timer(d, () {
        if (mounted) f();
      }));

  void _newRound() {
    _timers.clear(); // all fired: a round starts from the last of them
    _level = _eaten == 0 ? widget.c.level : math.min(_level, widget.c.level);
    _round = caterpillarRound(_level, widget.c.random, from: _eaten);
    _slips = 0;
    _asked = _fed = false;
    if (_round!.pickFor(_eaten + _round!.step) == null) {
      _after(const Duration(milliseconds: 700), _walk);
    } else {
      _walk();
    }
    if (mounted) setState(() {});
  }

  /// On to the next number: hers to feed, or eaten as the voice counts.
  void _walk() {
    final r = _round!;
    if (_eaten >= r.to) {
      _rowDone();
      return;
    }
    final next = _eaten + r.step;
    final pick = r.pickFor(next);
    if (pick == null) {
      _eat(next);
      _after(afterVoice(numberClip(next), breath: const Duration(milliseconds: 120)), _walk);
      return;
    }
    // After a stretch of counting, the question comes again.
    if (!_asked || r.ask == CaterpillarAsk.missing) {
      askSoon(after: Duration(milliseconds: _asked || r.ask == CaterpillarAsk.missing ? 250 : 600));
    } else {
      idleHint = false;
      stillHere();
    }
    setState(() {
      _asked = true;
      _pick = pick;
      _tried.clear();
      _appleWiggles.clear();
      _slipsHere = 0;
      _deal++;
    });
  }

  void _eat(int n) {
    widget.c.sound(Sfx.munch, volume: 0.4);
    widget.c.say(numberClip(n));
    setState(() => _eaten = n);
  }

  void _sayAgain() {
    if (_pick == null) {
      // It's counting, or resting: the number it's at.
      if (_eaten > 0 && !_turning) widget.c.say(numberClip(_eaten));
      return;
    }
    stillHere();
    sayPrompt();
  }

  void _tapCell(int n) {
    final pick = _pick;
    if (pick != null && _flying == null) stillHere();
    if (_round!.ask == CaterpillarAsk.tap && pick?.number == n) {
      quiet();
      _pick = null;
      _eat(n);
      // The next is ripe at once; only the last waits to be heard.
      if (n < _round!.to) {
        _walk();
      } else {
        _after(afterVoice(numberClip(n)), _walk);
      }
      return;
    }
    widget.c.sound(Sfx.pop, volume: 0.3);
    // Any other says who it is, and is no slip; not over the voice's own count.
    if (pick != null && _flying == null || _fed) widget.c.say(numberClip(n));
    setState(() {
      final moves = n <= _eaten ? _hops : _wiggles;
      moves[n] = (moves[n] ?? 0) + 1;
    });
  }

  void _tapApple(int i) {
    final pick = _pick;
    if (pick == null || _flying != null) return;
    final n = pick.apples[i];
    if (n != pick.number) {
      stillHere();
      widget.c.cue();
      widget.c.say(numberClip(n));
      setState(() {
        // The same wrong apple twice is one slip.
        if (_tried.add(i)) {
          _slips++;
          _slipsHere++;
        }
        _appleWiggles[i] = (_appleWiggles[i] ?? 0) + 1;
      });
      return;
    }
    quiet();
    widget.c.sound(Sfx.pop, volume: 0.4);
    setState(() => _flying = i);
    _after(_kFlight, () {
      setState(() {
        _flying = null;
        _pick = null;
      });
      if (_round!.step == 1) {
        _eat(n);
        _after(afterVoice(numberClip(n), breath: const Duration(milliseconds: 120)), _walk);
      } else {
        _eatTen(n);
      }
    });
  }

  /// A whole ten in one bite: the body runs along the row, a note a segment.
  void _eatTen(int n) {
    const beat = Duration(milliseconds: 60);
    widget.c.sound(Sfx.munch, volume: 0.4);
    widget.c.say(numberClip(n));
    final from = _eaten;
    for (var k = 1; k <= n - from; k++) {
      _after(beat * k, () {
        if (k.isOdd) widget.c.sound(Sfx.xylophone, volume: 0.25, rate: math.pow(2, (k - 1) / 12).toDouble());
        setState(() => _eaten = from + k);
      });
    }
    _after(afterVoice(numberClip(n), atLeast: beat * 10 + const Duration(milliseconds: 500)), _walk);
  }

  /// The round's numbers are eaten: they ripple, and the next ten follow, or
  /// after fifty the butterfly.
  void _rowDone() {
    final r = _round!;
    quiet();
    setState(() => _fed = true);
    unawaited(widget.c.finishRound(caterpillarResult(r, _slips), level: _level, emoji: _eaten == kCaterpillarEnd ? '🦋' : '🐛'));
    for (var i = 0; i < 10; i++) {
      final n = r.to - 9 + i;
      _after(Duration(milliseconds: 300 + 70 * i), () => setState(() => _hops[n] = (_hops[n] ?? 0) + 1));
    }
    _after(const Duration(milliseconds: 2700), _eaten == kCaterpillarEnd ? _turn : _newRound);
  }

  void _turn() {
    setState(() => _turning = true);
    widget.c.sound(Sfx.sparkle, volume: 0.4);
    unawaited(_show.forward(from: 0));
    _after(_show.duration! * _kOpens, () {
      widget.c.sound(Sfx.sparkle, volume: 0.5);
      widget.c.say(VoiceLine.caterpillarDone);
    });
    _after(_show.duration!, () {
      _show.value = 0;
      _eaten = 0;
      _hops.clear();
      _wiggles.clear();
      _turning = false;
      _newRound();
    });
  }

  String _askLabel() {
    if (_turning) return 'You made a butterfly!';
    if (_fed) return 'The caterpillar ate $_eaten';
    if (_pick == null || _flying != null) return 'Counting: $_eaten';
    return switch (_round!.ask) {
      CaterpillarAsk.tap => 'Feed the caterpillar ${_pick!.number}',
      CaterpillarAsk.next => 'What comes after $_eaten?',
      CaterpillarAsk.missing => 'Which number is missing after $_eaten?',
      CaterpillarAsk.tens => 'Count by tens: what comes after $_eaten?',
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final r = _round!;
    final icon = 44 * t.scale;
    return LayoutBuilder(builder: (context, box) {
      final plan = CaterpillarLayout(box.biggest, MediaQuery.paddingOf(context), top: t.space.md + 84 * t.scale, basket: r.ask != CaterpillarAsk.tap);
      return Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(child: DStillPaint(painter: _GardenPainter(plan))),
          AnimatedBuilder(
            animation: _show,
            // Shrinks into the cocoon.
            builder: (context, board) => Transform.scale(scale: 1 - Curves.easeInBack.transform((_show.value / _kSpun).clamp(0, 1)), child: board),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (var n = 1; n <= kCaterpillarEnd; n++) _cell(n, plan),
                _head(plan),
                if (_pick case final pick? when pick.apples.isNotEmpty)
                  for (final (i, a) in pick.apples.indexed) _apple(i, a, plan),
              ],
            ),
          ),
          if (_turning) Positioned.fill(child: IgnorePointer(child: _Butterfly(show: _show, branch: plan.branches.lastWhere((y) => y < box.maxHeight * 0.45, orElse: () => plan.branches.first)))),
          TopPrompt(
            child: PromptPill(
              id: 'caterpillar.ask',
              label: _askLabel(),
              onSayAgain: _sayAgain,
              children: [
                DEmoji(_turning ? '🦋' : '🐛', size: icon),
                SizedBox(width: t.space.xs),
                DEmoji(_turning || _fed ? '🎉' : (r.ask == CaterpillarAsk.tap ? '🍎' : '❓'), size: icon),
              ],
            ),
          ),
        ],
      );
    });
  }

  /// What stands at [n] on the board.
  _CellLook _look(int n) {
    final r = _round!;
    if (n <= _eaten) return n == _eaten ? _CellLook.bite : _CellLook.segment;
    final next = n == _eaten + r.step && _pick != null;
    switch (r.ask) {
      case CaterpillarAsk.tap:
        return next ? (_hint ? _CellLook.glowing : _CellLook.ripe) : _CellLook.unripe;
      case CaterpillarAsk.missing when n <= r.to:
        return r.pickFor(n) == null ? _CellLook.unripe : (next ? _CellLook.here : _CellLook.gap);
      case _:
        return next ? _CellLook.here : _CellLook.blossom;
    }
  }

  Widget _cell(int n, CaterpillarLayout plan) {
    final look = _look(n);
    final hops = _hops[n] ?? 0, wiggles = _wiggles[n] ?? 0;
    final key = (plan, look, hops, wiggles);
    if (_cells[n] case (final was, final cell) when was == key) return cell;
    Widget face = RepaintBoundary(child: DStillPaint(painter: _CellPainter(look, n), shareKey: ('caterpillar', look, look.numbered ? n : 0), outset: EdgeInsets.all(plan.pitch.height * 0.12)));
    if (look.numbered) {
      // Only on what has moved: a controller a cell costs even at rest.
      if (wiggles > 0) face = Wiggle(count: wiggles, child: face);
      if (hops > 0) face = Hop(count: hops, child: face);
      face = DPressable(
        id: 'caterpillar.cell.$n',
        semanticLabel: switch (look) { _CellLook.segment || _CellLook.bite => '$n, eaten', _CellLook.ripe || _CellLook.glowing => '$n, ripe', _ => '$n' },
        excludeSemantics: true,
        onTap: () => _tapCell(n),
        pressedScale: 0.94,
        borderRadius: BorderRadius.circular(plan.pitch.height * 0.4),
        child: face,
      );
    }
    final cell = Positioned.fromRect(key: ValueKey(n), rect: plan.cell(n), child: face);
    _cells[n] = (key, cell);
    return cell;
  }

  /// The face goes with the last number it ate, and crawls in from the cell
  /// before with its mouth open.
  Widget _head(CaterpillarLayout plan) {
    final n = _eaten;
    final size = plan.pitch;
    final at = n == 0 ? plan.cell(1).translate(-size.width * CaterpillarLayout.kStep, 0) : plan.cell(n);
    Widget face(bool open) => RepaintBoundary(child: DStillPaint(painter: _HeadPainter(n, open: open), outset: EdgeInsets.fromLTRB(size.width * 0.1, size.height * 0.4, size.width * 0.1, 0)));
    return Positioned.fromRect(
      rect: at,
      child: IgnorePointer(
        child: TweenAnimationBuilder<double>(
          key: ValueKey(n),
          tween: Tween(begin: n == 0 ? 1 : 0, end: 1),
          duration: const Duration(milliseconds: 340),
          builder: (context, k, _) => Transform.translate(
            offset: Offset((Curves.easeOut.transform(k) - 1) * size.width, 0),
            child: Hop(count: _hops[n] ?? 0, child: face(k < 0.6)),
          ),
        ),
      ),
    );
  }

  /// An apple in the basket: it flies to its place on the board when it's
  /// the one.
  Widget _apple(int i, int n, CaterpillarLayout plan) {
    final slot = plan.apples[i];
    final flying = _flying == i;
    final spot = plan.cell(_pick!.number);
    final at = flying ? Rect.fromCenter(center: spot.center, width: slot.width, height: slot.height) : slot;
    final hint = _hint && n == _pick!.number;
    final tried = _tried.contains(i);
    final look = tried ? _CellLook.tried : (hint ? _CellLook.glowing : _CellLook.ripe);
    return AnimatedPositioned(
      key: ValueKey(('apple', _deal, i)),
      duration: _kFlight,
      curve: Curves.easeInOutCubic,
      left: at.left,
      top: at.top,
      width: at.width,
      height: at.height,
      child: AnimatedScale(
        scale: flying ? spot.height / slot.height : 1,
        duration: _kFlight,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0.4, end: 1),
          duration: Duration(milliseconds: 260 + i * 70),
          curve: Curves.easeOutBack,
          builder: (context, k, child) => Transform.scale(scale: k, child: child),
          child: DPressable(
            id: 'caterpillar.apple.$i',
            semanticLabel: 'Apple $n${tried ? ', tried' : (hint ? ', glowing' : '')}',
            excludeSemantics: true,
            onTap: () => _tapApple(i),
            pressedScale: 0.94,
            borderRadius: BorderRadius.circular(slot.height * 0.45),
            child: Wiggle(count: _appleWiggles[i] ?? 0, child: RepaintBoundary(child: DStillPaint(painter: _CellPainter(look, n, halo: hint), outset: EdgeInsets.all(slot.height * 0.12)))),
          ),
        ),
      ),
    );
  }
}

/// One to fifty in rows for a screen of any shape: tens on a wide one, two
/// fives a ten on a tall one, whichever makes the bigger cells. The basket's
/// three apples stand beside the board, or lie under it on an upright screen.
@visibleForTesting
class CaterpillarLayout {
  CaterpillarLayout(Size size, EdgeInsets safe, {required double top, required bool basket}) {
    final roomW = size.width - safe.horizontal, roomH = size.height - safe.vertical - top;
    final below = basket && size.height > size.width, side = basket && !below;
    var best = 0.0;
    for (final cols in const [10, 5]) {
      // Room over the first row for the feelers, and before it for the face
      // that looks in at the start.
      var h = roomH / (kCaterpillarEnd / cols + (cols == 5 ? 4 * _kTenGap : 0) + _kFeelers + 0.1 + (below ? _kBasket : 0));
      var w = roomW / (cols + _kFace + 0.3 + (side ? _kBasket : 0));
      h = math.min(h, w * 1.2);
      w = math.min(w, h * 1.2);
      if (math.min(w, h) <= best) continue;
      best = math.min(w, h);
      this.cols = cols;
      pitch = Size(w, h);
    }
    final w = pitch.width, h = pitch.height;
    final board = Size(w * cols, h * (kCaterpillarEnd / cols + (cols == 5 ? 4 * _kTenGap : 0)));
    // Everything is centred as one in what's left under the prompt.
    final wide = w * (_kFace + 0.3) + board.width + (side ? w * _kBasket : 0), high = h * (_kFeelers + 0.1) + board.height + (below ? h * _kBasket : 0);
    // Without the basket the board itself is in the middle, if the face fits.
    final left = basket ? (roomW - wide) / 2 + w * _kFace : math.max((roomW - board.width) / 2, w * _kFace);
    origin = Offset(safe.left + left, safe.top + top + (roomH - high) / 2 + h * _kFeelers);
    if (!basket) return;
    final apple = best * 1.3;
    final step = math.min(best * 1.7, (side ? board.height - best * 0.2 : roomW - w * 0.4) / 3);
    final middle = side ? Offset(origin.dx + board.width + w * (_kBasket / 2 + 0.05), origin.dy + board.height / 2) : Offset(safe.left + roomW / 2, origin.dy + board.height + h * (_kBasket / 2 + 0.05));
    apples = [for (var i = -1; i <= 1; i++) Rect.fromCenter(center: middle + (side ? Offset(0, i * step) : Offset(i * step, 0)), width: apple, height: apple)];
    crate = apples.first.expandToInclude(apples.last).inflate(best * 0.08);
  }

  /// Between two tens when each takes two rows.
  static const double _kTenGap = 0.14;

  /// Room kept for the feelers, the face and the basket, in cells. The face is
  /// wider than a cell and looks in from before the first.
  static const double _kFeelers = 0.24, _kFace = 0.98, _kBasket = 1.7;

  late int cols;

  /// From one number to the next, across and down.
  late Size pitch;
  late final Offset origin;

  /// The basket's apples, and the basket.
  List<Rect> apples = const [];
  Rect? crate;

  int get rows => kCaterpillarEnd ~/ cols;

  /// The height of each row's branch, top to bottom.
  List<double> get branches => [for (var row = 0; row < rows; row++) cell(row * cols + 1).top + pitch.height * 0.945];

  /// Where the face starts, before it has eaten: what it paints, not its cell.
  Rect get face {
    final first = cell(1);
    return Rect.fromCenter(center: first.center.translate(-pitch.width * kStep, 0), width: pitch.width * 1.14, height: pitch.height);
  }

  /// How far before the first number that is, in cells.
  static const double kStep = 0.86;

  Rect cell(int n) {
    final row = (n - 1) ~/ cols, col = (n - 1) % cols;
    return Rect.fromLTWH(origin.dx + col * pitch.width, origin.dy + (row + (cols == 5 ? (n - 1) ~/ 10 * _kTenGap : 0)) * pitch.height, pitch.width, pitch.height);
  }

  @override
  bool operator ==(Object other) => other is CaterpillarLayout && other.cols == cols && other.pitch == pitch && other.origin == origin && other.crate == crate;

  @override
  int get hashCode => Object.hash(cols, pitch, origin, crate);
}

/// What a number on the board (or in the basket) looks like.
enum _CellLook {
  /// Eaten: part of the body.
  segment,

  /// The last one eaten: an apple until the head has crawled over it.
  bite,

  /// The next to eat, and the same after a long pause.
  ripe,
  glowing,

  /// A number still to come.
  unripe,

  /// A wrong apple.
  tried,

  /// No number to see yet: a blossom, a missing one, the one she's asked for.
  blossom(numbered: false),
  gap(numbered: false),
  here(numbered: false);

  const _CellLook({this.numbered = true});
  final bool numbered;
}

/// [n] in the Toybox's digits, centred on [at], [height] tall.
void _paintNumber(Canvas canvas, Offset at, double height, int n, Color color) {
  const weight = 1.5;
  final glyphs = [for (final d in '$n'.split('')) glyphFor(d)];
  double widthOf(Glyph g) => (g.width + weight) * height / (g.bottom - g.top + weight);
  final gap = height * 0.05;
  var x = at.dx - (glyphs.fold(0.0, (sum, g) => sum + widthOf(g)) + gap * (glyphs.length - 1)) / 2;
  for (final g in glyphs) {
    canvas
      ..save()
      ..translate(x, at.dy - height / 2);
    GlyphPainter(g, color: color, weight: weight).paint(canvas, Size(widthOf(g), height));
    canvas.restore();
    x += widthOf(g) + gap;
  }
}

/// The body's stadium in a cell of [size].
RRect _bodyIn(Size size, {double grow = 1}) => RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(size.width / 2, size.height * 0.5), width: size.width * 1.01 * grow, height: size.height * 0.76 * grow),
      Radius.circular(size.height * 0.38 * grow),
    );

class _CellPainter extends CustomPainter {
  const _CellPainter(this.look, this.n, {this.halo = true});
  final _CellLook look;
  final int n;

  /// The light round a ripe apple on the board; in the basket only the hint
  /// has it.
  final bool halo;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final mid = Offset(w / 2, h * 0.5);
    switch (look) {
      case _CellLook.segment:
        final fill = _tenColor(n), edge = Color.lerp(fill, _kInk, 0.4)!;
        for (final x in const [0.32, 0.68]) {
          canvas.drawOval(Rect.fromCenter(center: Offset(w * x, h * 0.885), width: h * 0.17, height: h * 0.1), Paint()..color = edge);
        }
        final body = _bodyIn(size);
        canvas
          ..drawRRect(body, Paint()..color = fill)
          ..drawRRect(
            body.deflate(h * 0.012),
            Paint()
              ..color = edge
              ..style = PaintingStyle.stroke
              ..strokeWidth = h * 0.028,
          );
        _paintNumber(canvas, mid, h * 0.42, n, _kInk);
      case _CellLook.ripe || _CellLook.glowing:
        if (halo) {
          final bright = look == _CellLook.glowing;
          canvas
            ..drawCircle(mid, h * (bright ? 0.58 : 0.5), Paint()..color = bright ? const Color(0xFFFFD54F) : const Color(0xB3FFE27A))
            ..drawCircle(mid, h * 0.46, Paint()..color = const Color(0xFFFFF6D0));
        }
        _paintApple(canvas, size, const Color(0xFFE5484D), const Color(0xFFB3282F), Colors.white, scale: halo ? 1.06 : 1.16);
      case _CellLook.bite:
        _paintApple(canvas, size, const Color(0xFFE5484D), const Color(0xFFB3282F), Colors.white);
      case _CellLook.unripe:
        _paintApple(canvas, size, const Color(0xFFE3F0BF), const Color(0xFFA9C46C), const Color(0xFF5B7530));
      case _CellLook.tried:
        _paintApple(canvas, size, const Color(0xFFEDE4DC), const Color(0xFFC9BCB0), const Color(0xFF9A8C80), scale: 1.16);
      case _CellLook.blossom:
        for (var i = 0; i < 5; i++) {
          final a = i * math.pi * 2 / 5 - math.pi / 2;
          canvas.drawCircle(mid + Offset(math.cos(a), math.sin(a)) * h * 0.1, h * 0.082, Paint()..color = const Color(0xFFFFC2D9));
        }
        canvas.drawCircle(mid, h * 0.06, Paint()..color = const Color(0xFFFFC93C));
      case _CellLook.gap || _CellLook.here:
        final asked = look == _CellLook.here;
        if (asked) canvas.drawCircle(mid, h * 0.5, Paint()..color = const Color(0x99FFD54F));
        canvas
          ..drawCircle(mid, h * 0.38, Paint()..color = Colors.white)
          ..drawCircle(
            mid,
            h * 0.36,
            Paint()
              ..color = asked ? const Color(0xFFFFB020) : const Color(0xFFC7D3B0)
              ..style = PaintingStyle.stroke
              ..strokeWidth = h * 0.045,
          );
    }
  }

  void _paintApple(Canvas canvas, Size size, Color fill, Color edge, Color ink, {double scale = 1}) {
    final h = size.height * scale;
    canvas
      ..save()
      ..translate(size.width / 2, size.height * 0.5);
    final body = Path()
      ..moveTo(0, -h * 0.27)
      ..cubicTo(h * 0.14, -h * 0.4, h * 0.4, -h * 0.34, h * 0.4, -h * 0.02)
      ..cubicTo(h * 0.4, h * 0.26, h * 0.2, h * 0.42, h * 0.07, h * 0.37)
      ..quadraticBezierTo(0, h * 0.34, -h * 0.07, h * 0.37)
      ..cubicTo(-h * 0.2, h * 0.42, -h * 0.4, h * 0.26, -h * 0.4, -h * 0.02)
      ..cubicTo(-h * 0.4, -h * 0.34, -h * 0.14, -h * 0.4, 0, -h * 0.27)
      ..close();
    canvas
      ..drawPath(body, Paint()..color = fill)
      ..drawPath(
        body,
        Paint()
          ..color = edge
          ..style = PaintingStyle.stroke
          ..strokeWidth = h * 0.026,
      )
      ..drawLine(
        Offset(0, -h * 0.26),
        Offset(h * 0.03, -h * 0.42),
        Paint()
          ..color = const Color(0xFF7A5230)
          ..strokeWidth = h * 0.045
          ..strokeCap = StrokeCap.round,
      )
      ..drawPath(
        Path()
          ..moveTo(h * 0.03, -h * 0.34)
          ..quadraticBezierTo(h * 0.1, -h * 0.47, h * 0.24, -h * 0.42)
          ..quadraticBezierTo(h * 0.17, -h * 0.3, h * 0.03, -h * 0.34),
        Paint()..color = const Color(0xFF6BB23F),
      );
    _paintNumber(canvas, Offset(0, h * 0.03), h * 0.36, n, ink);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CellPainter old) => old.look != look || old.n != n || old.halo != halo;
}

/// The caterpillar's face round the number it's at: eyes over the top edge
/// looking ahead, feelers, cheeks and a mouth.
class _HeadPainter extends CustomPainter {
  const _HeadPainter(this.n, {required this.open});
  final int n;
  final bool open;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final fill = _tenColor(math.max(n, 1)), edge = Color.lerp(fill, _kInk, 0.4)!;
    final body = _bodyIn(size, grow: 1.1);
    final line = Paint()
      ..color = edge
      ..style = PaintingStyle.stroke
      ..strokeWidth = h * 0.032
      ..strokeCap = StrokeCap.round;
    for (final s in const [-1.0, 1.0]) {
      canvas
        ..drawPath(Path()..moveTo(w / 2 + s * h * 0.12, h * 0.12)..quadraticBezierTo(w / 2 + s * h * 0.16, -h * 0.16, w / 2 + s * h * 0.34, -h * 0.24), line)
        ..drawCircle(Offset(w / 2 + s * h * 0.35, -h * 0.25), h * 0.055, Paint()..color = const Color(0xFFFF6B8A))
        ..drawOval(Rect.fromCenter(center: Offset(w / 2 + s * h * 0.2, h * 0.92), width: h * 0.19, height: h * 0.11), Paint()..color = edge);
    }
    canvas
      ..drawRRect(body, Paint()..color = fill)
      ..drawRRect(body.deflate(h * 0.014), line);
    for (final s in const [-1.0, 1.0]) {
      final eye = Offset(w / 2 + s * h * 0.155, h * 0.1);
      canvas
        ..drawCircle(eye, h * 0.145, Paint()..color = edge)
        ..drawCircle(eye, h * 0.122, Paint()..color = Colors.white)
        ..drawCircle(eye + Offset(h * 0.035, h * 0.015), h * 0.068, Paint()..color = _kInk)
        ..drawCircle(eye + Offset(h * 0.055, -h * 0.01), h * 0.022, Paint()..color = Colors.white)
        ..drawOval(Rect.fromCenter(center: Offset(w / 2 + s * h * 0.33, h * 0.68), width: h * 0.13, height: h * 0.09), Paint()..color = const Color(0x80FF6B8A));
    }
    if (n > 0) _paintNumber(canvas, Offset(w / 2, h * 0.48), h * 0.38, n, _kInk);
    final mouth = Offset(w / 2, n > 0 ? h * 0.785 : h * 0.62);
    if (open) {
      canvas.drawOval(Rect.fromCenter(center: mouth, width: h * 0.17, height: h * 0.12), Paint()..color = const Color(0xFFA3203C));
    } else {
      final k = n > 0 ? 1.0 : 1.7;
      canvas.drawPath(
        Path()
          ..moveTo(mouth.dx - h * 0.09 * k, mouth.dy - h * 0.02 * k)
          ..quadraticBezierTo(mouth.dx, mouth.dy + h * 0.07 * k, mouth.dx + h * 0.09 * k, mouth.dy - h * 0.02 * k),
        Paint()
          ..color = _kInk
          ..style = PaintingStyle.stroke
          ..strokeWidth = h * 0.03
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(_HeadPainter old) => old.n != n || old.open != open;
}

/// The garden behind the board, a branch for each row, and the basket.
/// Painted once.
class _GardenPainter extends CustomPainter {
  const _GardenPainter(this.plan);
  final CaterpillarLayout plan;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    final w = plan.pitch.width, h = plan.pitch.height;
    canvas.drawRect(box, Paint()..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFFCDEBFF), Color(0xFFF2FBE4)]).createShader(box));
    void hill(double left, double top, double right, Color color) => canvas.drawPath(
          Path()
            ..moveTo(0, size.height * left)
            ..quadraticBezierTo(size.width / 2, size.height * top, size.width, size.height * right)
            ..lineTo(size.width, size.height)
            ..lineTo(0, size.height)
            ..close(),
          Paint()..color = color,
        );
    hill(0.88, 0.78, 0.93, const Color(0xFFD3EEB4));
    hill(0.97, 0.9, 0.94, const Color(0xFFBCE293));

    final bark = Paint()
      ..color = const Color(0xFFB98A5A)
      ..strokeWidth = h * 0.075
      ..strokeCap = StrokeCap.round;
    void leaf(Offset at, double turn, double size) {
      canvas
        ..save()
        ..translate(at.dx, at.dy)
        ..rotate(turn)
        ..drawPath(
          Path()
            ..moveTo(0, 0)
            ..quadraticBezierTo(size * 0.5, -size * 0.42, size, 0)
            ..quadraticBezierTo(size * 0.5, size * 0.42, 0, 0),
          Paint()..color = const Color(0xFF86C558),
        )
        ..restore();
    }

    for (var row = 0; row < plan.rows; row++) {
      final first = plan.cell(row * plan.cols + 1), last = plan.cell((row + 1) * plan.cols);
      final y = plan.branches[row];
      final from = Offset(first.left - w * 0.12, y), to = Offset(last.right + w * 0.12, y);
      leaf(to, -0.5, h * 0.3);
      leaf(to, 0.35, h * 0.26);
      leaf(from, math.pi + 0.45, h * 0.26);
      canvas.drawLine(from, to, bark);
    }

    if (plan.crate case final crate?) {
      final shape = RRect.fromRectAndRadius(crate, Radius.circular(crate.shortestSide * 0.24));
      canvas
        ..drawRRect(shape, Paint()..color = const Color(0xFFF3DDB8))
        ..drawRRect(
          shape,
          Paint()
            ..color = const Color(0xFFC9995F)
            ..style = PaintingStyle.stroke
            ..strokeWidth = h * 0.06,
        );
    }
  }

  @override
  bool shouldRepaint(_GardenPainter old) => old.plan != plan;
}

/// When the board has shrunk away, the cocoon opens, and the butterfly
/// leaves, as parts of the turn.
const double _kSpun = 0.12, _kOpens = 0.32, _kLeaves = 0.82;

/// The cocoon, hanging from the branch at [branch], then the butterfly: out
/// it comes, flaps where it is, and flies away over the top.
class _Butterfly extends StatelessWidget {
  const _Butterfly({required this.show, required this.branch});
  final Animation<double> show;
  final double branch;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final s = box.biggest.shortestSide * 0.62;
        double part(double from, double to, double v) => ((v - from) / (to - from)).clamp(0.0, 1.0);
        final cocoon = SizedBox(width: s * 0.32, height: s * 0.66, child: const RepaintBoundary(child: DStillPaint(painter: _CocoonPainter())));
        final wing = SizedBox(width: s * 0.5, height: s * 0.86, child: const RepaintBoundary(child: DStillPaint(painter: _WingPainter(), shareKey: _WingPainter)));
        final body = SizedBox(width: s * 0.2, height: s * 0.86, child: const RepaintBoundary(child: DStillPaint(painter: _ButterflyBodyPainter())));
        return AnimatedBuilder(
          animation: show,
          builder: (context, _) {
            final v = show.value;
            if (v < _kOpens) {
              final k = Curves.easeOutBack.transform(part(_kSpun, _kSpun + 0.06, v));
              // It swings more and more.
              final turn = math.sin(v * 150) * 0.2 * part(_kSpun + 0.06, _kOpens, v);
              return Stack(children: [
                Positioned(
                  left: (box.maxWidth - s * 0.32) / 2,
                  top: branch,
                  child: Transform.rotate(angle: turn, alignment: Alignment.topCenter, child: Transform.scale(scale: k, alignment: Alignment.topCenter, child: cocoon)),
                ),
              ]);
            }
            final k = Curves.easeOutBack.transform(part(_kOpens, _kOpens + 0.08, v));
            final off = Curves.easeInCubic.transform(part(_kLeaves, 1, v));
            final flap = 0.62 + 0.38 * math.cos((v - _kOpens) * 105);
            final bob = math.sin((v - _kOpens) * 34) * s * 0.04;
            // From where the cocoon hung.
            final from = branch + s * 0.36 - box.maxHeight / 2;
            return Center(
              child: Transform.translate(
                offset: Offset(off * box.maxWidth * 0.3, from * (1 - part(_kOpens, _kLeaves, v)) + bob - off * (box.maxHeight * 0.5 + s)),
                child: Transform.scale(
                  scale: k * (1 - off * 0.3),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Transform.scale(scaleX: flap, alignment: Alignment.centerRight, child: Transform.flip(flipX: true, child: wing)),
                          Transform.scale(scaleX: flap, alignment: Alignment.centerLeft, child: wing),
                        ],
                      ),
                      body,
                    ],
                  ),
                ),
              ),
            );
          },
        );
      });
}

/// A cocoon wound in the caterpillar's five colors, on a short thread.
class _CocoonPainter extends CustomPainter {
  const _CocoonPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height, top = h * 0.09;
    final edge = Paint()
      ..color = const Color(0xFF8A7BB0)
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = w * 0.045;
    canvas.drawLine(Offset(w / 2, 0), Offset(w / 2, top), edge);
    // Widest over the middle, drawn to a point below.
    final shape = Path()
      ..moveTo(w / 2, top)
      ..cubicTo(w * 0.86, top, w * 0.97, h * 0.3, w * 0.95, h * 0.45)
      ..cubicTo(w * 0.92, h * 0.7, w * 0.64, h * 0.9, w / 2, h * 0.98)
      ..cubicTo(w * 0.36, h * 0.9, w * 0.08, h * 0.7, w * 0.05, h * 0.45)
      ..cubicTo(w * 0.03, h * 0.3, w * 0.14, top, w / 2, top)
      ..close();
    canvas
      ..save()
      ..clipPath(shape);
    final band = (h - top) / 5;
    for (final (i, c) in kTenColors.indexed) {
      canvas.drawRect(Rect.fromLTWH(0, top + band * i, w, band + 1), Paint()..color = Color.lerp(c, Colors.white, 0.3)!);
    }
    final thread = Paint()
      ..color = Colors.white.withValues(alpha: 0.75)
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.028;
    for (var i = 1; i < 11; i++) {
      final y = top + (h - top) * i / 11;
      canvas.drawPath(Path()..moveTo(0, y)..quadraticBezierTo(w / 2, y + h * 0.06, w, y - h * 0.03), thread);
    }
    canvas
      ..restore()
      ..drawPath(shape, edge);
  }

  @override
  bool shouldRepaint(_CocoonPainter old) => false;
}

/// A right wing, hinged at its left edge: a band for each ten, the first
/// nearest the body.
class _WingPainter extends CustomPainter {
  const _WingPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final hinge = Offset(0, h * 0.5);
    final wing = Path()
      ..moveTo(0, h * 0.5)
      ..cubicTo(w * 0.1, h * 0.12, w * 0.5, -h * 0.02, w * 0.84, h * 0.06)
      ..cubicTo(w * 1.06, h * 0.14, w * 0.98, h * 0.46, w * 0.62, h * 0.52)
      ..cubicTo(w * 0.94, h * 0.6, w * 0.86, h * 0.92, w * 0.56, h * 0.95)
      ..cubicTo(w * 0.3, h * 0.97, w * 0.06, h * 0.76, 0, h * 0.5)
      ..close();
    for (final (i, c) in kTenColors.indexed.toList().reversed) {
      final k = 0.24 + 0.19 * i;
      canvas
        ..save()
        ..translate(hinge.dx, hinge.dy)
        ..scale(k)
        ..translate(-hinge.dx, -hinge.dy)
        ..drawPath(wing, Paint()..color = c)
        ..restore();
    }
    canvas.drawPath(
      wing,
      Paint()
        ..color = _kInk
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = w * 0.03,
    );
    for (final (x, y, r) in const [(0.82, 0.16, 0.05), (0.72, 0.3, 0.035), (0.66, 0.84, 0.045)]) {
      canvas.drawCircle(Offset(w * x, h * y), w * r, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(_WingPainter old) => false;
}

/// The body between the wings, with the caterpillar's face.
class _ButterflyBodyPainter extends CustomPainter {
  const _ButterflyBodyPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final line = Paint()
      ..color = _kInk
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.05
      ..strokeCap = StrokeCap.round;
    final head = Offset(w / 2, h * 0.27);
    for (final s in const [-1.0, 1.0]) {
      canvas
        ..drawPath(Path()..moveTo(w / 2 + s * w * 0.1, h * 0.2)..quadraticBezierTo(w / 2 + s * w * 0.14, h * 0.06, w / 2 + s * w * 0.4, h * 0.05), line)
        ..drawCircle(Offset(w / 2 + s * w * 0.4, h * 0.05), w * 0.07, Paint()..color = const Color(0xFFFF6B8A));
    }
    final body = RRect.fromRectAndRadius(Rect.fromLTRB(w * 0.32, h * 0.3, w * 0.68, h * 0.86), Radius.circular(w * 0.18));
    final fill = Paint()..color = kTenColors.first;
    canvas
      ..drawRRect(body, fill)
      ..drawRRect(body, line)
      ..drawCircle(head, w * 0.3, fill)
      ..drawCircle(head, w * 0.3, line);
    for (final s in const [-1.0, 1.0]) {
      final eye = head + Offset(s * w * 0.12, -w * 0.05);
      canvas
        ..drawCircle(eye, w * 0.095, Paint()..color = Colors.white)
        ..drawCircle(eye, w * 0.055, Paint()..color = _kInk)
        ..drawCircle(head + Offset(s * w * 0.2, w * 0.09), w * 0.045, Paint()..color = const Color(0x99FF6B8A));
    }
    canvas.drawPath(Path()..moveTo(head.dx - w * 0.08, head.dy + w * 0.09)..quadraticBezierTo(head.dx, head.dy + w * 0.18, head.dx + w * 0.08, head.dy + w * 0.09), line..strokeWidth = w * 0.035);
  }

  @override
  bool shouldRepaint(_ButterflyBodyPainter old) => false;
}
