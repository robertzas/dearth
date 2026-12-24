import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'game_widgets.dart';
import 'voice_widgets.dart';

/// Banana Balance (SPEC FR-TOY-03, Appendix B: comparing quantities). A
/// see-saw with a monkey on the middle and a pile of bananas (later a number
/// card) on each end. The voice asks "Which side has more?", or fewer. She
/// taps a side: on the right one the heavier side goes down, the monkey hops,
/// and the voice says "Five is more than three." A wrong side wiggles and says
/// how many it has ("Three."), and the right one glows; a long pause asks
/// again. At the top one side is short: she taps the basket, the voice counts
/// each banana onto her plate and the plank comes up, until it's level ("It
/// balances!"). One too many tips it the other way; a tap on her plate takes
/// a banana off.
class BalanceGame extends StatefulWidget {
  const BalanceGame(this.c, {super.key});
  final GameController c;

  @override
  State<BalanceGame> createState() => BalanceGameState();
}

@visibleForTesting
class BalanceGameState extends State<BalanceGame> {
  BalanceRound? _round;
  int _slips = 0, _deal = 0, _monkeyHops = 0;
  final _wiggles = <bool, int>{};
  bool _solved = false;
  Timer? _ask, _idle, _say, _next;

  // Building: the bananas on her plate (the right one), and the hint.
  int _mine = 0, _basketHops = 0;
  bool _nudge = false, _resting = false;

  @visibleForTesting
  BalanceRound get debugRound => _round!;

  /// The plank's tilt: 0 level, negative when the left side is down.
  @visibleForTesting
  double get debugTilt {
    final r = _round!;
    if (r.ask != BalanceAsk.build) return _solved ? (r.leftMore ? -_tilt : _tilt) : 0;
    // As far down as it is heavy: she sees each banana bring it closer.
    final d = _mine - r.left.count;
    return d.sign * _tilt * math.min(1, 0.25 + 0.15 * d.abs());
  }

  static const _tilt = 0.17;

  /// Bananas on the plate she fills.
  @visibleForTesting
  int get debugMine => _mine;

  @override
  void initState() {
    super.initState();
    _newRound();
  }

  @override
  void dispose() {
    for (final t in [_ask, _idle, _say, _next]) {
      t?.cancel();
    }
    super.dispose();
  }

  void _newRound() {
    _round = balanceRound(widget.c.level, widget.c.random, last: _round);
    _slips = 0;
    _solved = _nudge = _resting = false;
    _mine = _round!.right.count;
    _wiggles.clear();
    _say?.cancel();
    _deal++;
    _ask?.cancel();
    // The plank levels out and the new loads land before the question.
    _ask = Timer(const Duration(milliseconds: 700), _sayPrompt);
    _waitIdle();
    if (mounted) setState(() {});
  }

  void _sayPrompt() => widget.c.say(_solved ? _yes : balanceAskClip(_round!.ask));

  String get _yes => _round!.ask == BalanceAsk.build ? VoiceLine.balanceEven : balanceMoreClip(_round!.more, _round!.fewer);

  /// A long pause asks again (not a slip); building, what to tap glows too.
  void _waitIdle() {
    _idle?.cancel();
    _idle = Timer(const Duration(seconds: 12), () {
      if (!mounted || _solved || !widget.c.remindAgain()) return;
      _sayPrompt();
      if (_round!.ask == BalanceAsk.build) setState(() => _nudge = true);
      _waitIdle();
    });
  }

  /// A banana from the basket onto her plate ([by] 1), or back off it (-1).
  /// The plank rests a moment before it counts as balanced, so she can go one
  /// too far and see it tip.
  void _load(int by) {
    final r = _round!;
    if (_solved || _resting) return;
    _waitIdle();
    if (_mine + by < 0 || _mine + by > kBalanceMax) {
      widget.c.cue();
      return;
    }
    // A second finger, or a second tap, doesn't put on another.
    _resting = true;
    if (by > 0 && _mine == r.left.count) _slips++;
    widget.c.sound(Sfx.pop, volume: 0.45);
    setState(() {
      _mine += by;
      _nudge = false;
      if (by > 0) _basketHops++;
    });
    widget.c.say(numberClip(_mine));
    _say?.cancel();
    _say = Timer(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      setState(() => _resting = false);
      if (_mine != r.left.count) return;
      _say = Timer(afterVoice(numberClip(_mine), atLeast: const Duration(milliseconds: 1100)), () {
        if (!mounted) return;
        _idle?.cancel();
        setState(() {
          _solved = true;
          _monkeyHops++;
        });
        widget.c.sound(Sfx.boing, volume: 0.5);
        widget.c.say(VoiceLine.balanceEven);
        unawaited(widget.c.finishRound(balanceResult(_slips, ask: r.ask), emoji: '🍌'));
        _next = Timer(afterVoice(VoiceLine.balanceEven, atLeast: const Duration(milliseconds: 3000)), _newRound);
      });
    });
  }

  void _tap(bool left) {
    final r = _round!;
    if (r.ask == BalanceAsk.build) {
      // Her plate takes a banana off when it has too many; otherwise a side
      // just says how many it holds.
      if (!left && !_solved && _mine > r.left.count) {
        _load(-1);
      } else if (!_resting) {
        _waitIdle();
        widget.c.say(numberClip(left ? r.left.count : _mine));
        setState(() => _wiggles[left] = (_wiggles[left] ?? 0) + 1);
      }
      return;
    }
    final side = left ? r.left : r.right;
    if (_solved) {
      widget.c.say(numberClip(side.count));
      return;
    }
    _waitIdle();
    if (left != r.answerLeft) {
      _slips++;
      widget.c.cue();
      widget.c.say(numberClip(side.count));
      setState(() => _wiggles[left] = (_wiggles[left] ?? 0) + 1);
      return;
    }
    _idle?.cancel();
    widget.c.sound(Sfx.boing, volume: 0.5);
    setState(() {
      _solved = true;
      _monkeyHops++;
    });
    // As the plank comes down, the voice says why.
    _say = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final clip = balanceMoreClip(r.more, r.fewer);
      widget.c.say(clip);
      unawaited(widget.c.finishRound(balanceResult(_slips, ask: r.ask), emoji: '🍌'));
      _next = Timer(afterVoice(clip, atLeast: const Duration(milliseconds: 3000)), _newRound);
    });
  }

  String _askLabel() {
    final r = _round!;
    return switch (r.ask) {
      BalanceAsk.build => _solved ? 'It balances: ${r.left.count} and $_mine' : 'Put on bananas until it balances',
      _ when _solved => '${r.more} is more than ${r.fewer}',
      BalanceAsk.more => 'Which side has more?',
      BalanceAsk.fewer => 'Which side has fewer?',
    };
  }

  String _describe(BalanceSide s) => s.numeral ? 'card ${s.count}' : '${s.count} banana${s.count == 1 ? '' : 's'}';

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final r = _round!;
    return Backdrop(
      top: const Color(0xFFE4F6FF),
      bottom: const Color(0xFFFFF4D6),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PlayArea(
            top: 140,
            child: LayoutBuilder(builder: (context, box) {
              // Building needs room for the basket: beside the see-saw on a
              // wide screen, under it on a tall one.
              final build = r.ask == BalanceAsk.build;
              final w = box.maxWidth, h = box.maxHeight, wide = w > h;
              final basket = !build ? 0.0 : (wide ? math.min(h * 0.34, w * 0.15) : math.min(w * 0.32, h * 0.18));
              final l = _Layout.of(Size(wide ? w - basket * 1.1 : w, wide ? h : h - basket * 1.1));
              return Stack(
                key: ValueKey(_deal),
                clipBehavior: Clip.none,
                children: [
                  // The stand, under the plank's middle.
                  Positioned(
                    left: l.pivot.dx - l.stand.width / 2,
                    top: l.pivot.dy,
                    width: l.stand.width,
                    height: l.stand.height,
                    child: const RepaintBoundary(child: DStillPaint(painter: _StandPainter())),
                  ),
                  Positioned(
                    left: l.pivot.dx - l.plank / 2,
                    top: l.pivot.dy - l.load,
                    width: l.plank,
                    height: l.load + l.thick,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: debugTilt),
                      duration: const Duration(milliseconds: 1100),
                      curve: Curves.elasticOut,
                      builder: (context, a, child) => Transform.rotate(angle: a, alignment: Alignment(0, 1 - l.thick / (l.load + l.thick)), child: child),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          // The plank.
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            height: l.thick,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: const Color(0xFFC8874B),
                                borderRadius: BorderRadius.circular(l.thick / 2),
                                border: Border.all(color: const Color(0xFF8E5A2C), width: math.max(2, l.thick * 0.12)),
                              ),
                            ),
                          ),
                          for (final left in const [true, false])
                            Positioned(
                              left: left ? 0 : null,
                              right: left ? null : 0,
                              bottom: l.thick * 0.6,
                              width: l.side,
                              height: l.load,
                              child: _sideOf(left, l),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (build)
                    Positioned(
                      left: wide ? w - basket : l.pivot.dx + (l.plank - l.side) / 2 - basket / 2,
                      top: wide ? math.min(h - basket, l.pivot.dy + l.stand.height - basket) : math.min(h - basket, l.pivot.dy + l.stand.height + basket * 0.1),
                      width: basket,
                      height: basket,
                      child: _basket(basket),
                    ),
                  // The monkey rides the middle, where the plank doesn't move.
                  Positioned(
                    left: l.pivot.dx - l.monkey / 2,
                    top: l.pivot.dy - l.monkey * 0.92,
                    child: IgnorePointer(child: Hop(count: _monkeyHops, child: DEmoji('🐒', size: l.monkey))),
                  ),
                ],
              );
            }),
          ),
          TopPrompt(
            child: PromptPill(
              id: 'balance.ask',
              label: _askLabel(),
              onSayAgain: _sayPrompt,
              children: [DEmoji('🍌', size: 40 * t.scale), SizedBox(width: t.space.xs), DEmoji('⚖️', size: 40 * t.scale)],
            ),
          ),
        ],
      ),
    );
  }

  /// The bananas she puts on, one a tap.
  Widget _basket(double size) => DPressable(
        id: 'balance.basket',
        semanticLabel: 'Bananas to put on',
        excludeSemantics: true,
        onTap: () => _load(1),
        pressedScale: 0.94,
        borderRadius: BorderRadius.circular(size * 0.2),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (_nudge && !_solved && _mine < _round!.left.count) Positioned.fill(child: Transform.scale(scale: 1.12, child: const DecoratedBox(decoration: BoxDecoration(color: Color(0xAAFFD54F), shape: BoxShape.circle)))),
            Positioned.fill(
              child: Hop(
                count: _basketHops,
                child: Stack(
                  children: [
                    for (final (x, y) in const [(0.12, 0.1), (0.46, 0.08), (0.29, 0.0)]) Positioned(left: size * x, top: size * y, child: DEmoji('🍌', size: size * 0.42)),
                    Positioned(left: 0, right: 0, top: size * 0.4, bottom: size * 0.02, child: const DStillPaint(painter: _BasketPainter())),
                  ],
                ),
              ),
            ),
          ],
        ),
      );

  Widget _sideOf(bool left, _Layout l) {
    final r = _round!;
    final build = r.ask == BalanceAsk.build, hers = build && !left;
    final side = left ? r.left : (hers ? BalanceSide(_mine, numeral: false) : r.right);
    final answer = !build && left == r.answerLeft;
    final glow = !_solved && (hers ? _mine > r.left.count && !_resting : _slips >= 1 && answer);
    return DPressable(
      id: 'balance.side.${left ? 'left' : 'right'}',
      semanticLabel: '${left ? 'Left' : 'Right'}: ${_describe(side)}${_solved && answer ? ', ${r.ask.name}' : ''}',
      excludeSemantics: true,
      onTap: () => _tap(left),
      pressedScale: 0.96,
      borderRadius: BorderRadius.circular(l.side * 0.1),
      child: Wiggle(
        count: _wiggles[left] ?? 0,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: side.numeral ? _Card(count: side.count, size: math.min(l.side * 0.5, l.load * 0.42)) : _Pile(count: side.count, size: l.banana, rows: l.rows, drop: hers),
              ),
            ),
            _Plate(width: l.side * 0.9, glow: glow),
          ],
        ),
      ),
    );
  }
}

/// Bananas piled the way a child would: four along the bottom, then three,
/// two and one (ten at most), so a pile reads at a glance; narrower and
/// taller on a tall screen ([rows]: how many each row holds, bottom up). With
/// [drop] a new banana falls into its place.
class _Pile extends StatelessWidget {
  const _Pile({required this.count, required this.size, required this.rows, this.drop = false});
  final bool drop;
  final int count;
  final double size;
  final List<int> rows;

  @override
  Widget build(BuildContext context) {
    final rows = <int>[];
    var left = count;
    for (final cap in this.rows) {
      if (left == 0) break;
      final n = math.min(cap, left);
      rows.add(n);
      left -= n;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (k, n) in rows.indexed.toList().reversed)
          SizedBox(
            key: ValueKey(k), // a row on top leaves the ones below as they are
            height: size * 0.78,
            child: Row(mainAxisSize: MainAxisSize.min, children: [for (var i = 0; i < n; i++) SizedBox(width: size * 0.9, child: Center(child: _banana()))]),
          ),
      ],
    );
  }

  Widget _banana() {
    final banana = DEmoji('🍌', size: size);
    if (!drop) return banana;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1, end: 0),
      duration: const Duration(milliseconds: 420),
      curve: Curves.bounceOut,
      builder: (context, k, child) => Transform.translate(offset: Offset(0, -k * size * 1.4), child: child),
      child: banana,
    );
  }
}

/// The front of a wicker basket.
class _BasketPainter extends CustomPainter {
  const _BasketPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final ink = Paint()
      ..color = const Color(0xFF8E5A2C)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(2, w * 0.025)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final side = Path()
      ..moveTo(w * 0.06, h * 0.16)
      ..lineTo(w * 0.94, h * 0.16)
      ..lineTo(w * 0.82, h * 0.96)
      ..lineTo(w * 0.18, h * 0.96)
      ..close();
    canvas.drawPath(side, Paint()..color = const Color(0xFFDDA15E));
    for (final y in const [0.44, 0.7]) {
      final inset = 0.06 + (y - 0.16) * 0.15;
      canvas.drawLine(Offset(w * inset, h * y), Offset(w * (1 - inset), h * y), ink);
    }
    for (final x in const [0.3, 0.5, 0.7]) {
      canvas.drawLine(Offset(w * x, h * 0.2), Offset(w * (0.5 + (x - 0.5) * 0.76), h * 0.94), ink);
    }
    final rim = RRect.fromRectAndRadius(Rect.fromLTRB(w * 0.02, h * 0.04, w * 0.98, h * 0.24), Radius.circular(h * 0.1));
    canvas
      ..drawPath(side, ink)
      ..drawRRect(rim, Paint()..color = const Color(0xFFC8874B))
      ..drawRRect(rim, ink);
  }

  @override
  bool shouldRepaint(_BasketPainter old) => false;
}

/// A number card standing on the plate, in the Toybox's print.
class _Card extends StatelessWidget {
  const _Card({required this.count, required this.size});
  final int count;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(size * 0.18), border: Border.all(color: const Color(0xFFF2C46B), width: size * 0.05), boxShadow: t.elevation.e1),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [for (final d in '$count'.split('')) GlyphView(d, height: size * 0.58, color: const Color(0xFF2B2440))],
      ),
    );
  }
}

/// A shallow dish at the end of the plank; it glows as a hint.
class _Plate extends StatelessWidget {
  const _Plate({required this.width, required this.glow});
  final double width;
  final bool glow;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        width: width,
        height: width * 0.12,
        decoration: BoxDecoration(
          color: const Color(0xFFFFF8EC),
          borderRadius: BorderRadius.vertical(top: Radius.circular(width * 0.03), bottom: Radius.circular(width * 0.08)),
          border: Border.all(color: glow ? const Color(0xFFFFC93C) : const Color(0xFFE2C08D), width: glow ? 6 : 3),
          // A solid halo, not a blur: blurs are too slow to animate on a frame.
          boxShadow: [BoxShadow(color: glow ? const Color(0x88FFD54F) : const Color(0x00FFD54F), spreadRadius: glow ? 12 : 0)],
        ),
      );
}

/// The see-saw's stand: a wooden triangle on a little base.
class _StandPainter extends CustomPainter {
  const _StandPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final wood = Paint()..color = const Color(0xFFB4743E);
    final ink = Paint()
      ..color = const Color(0xFF8E5A2C)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(2, w * 0.04)
      ..strokeJoin = StrokeJoin.round;
    final tri = Path()
      ..moveTo(w / 2, 0)
      ..lineTo(w * 0.92, h * 0.86)
      ..lineTo(w * 0.08, h * 0.86)
      ..close();
    canvas
      ..drawPath(tri, wood)
      ..drawPath(tri, ink);
    final base = RRect.fromRectAndRadius(Rect.fromLTWH(0, h * 0.84, w, h * 0.16), Radius.circular(h * 0.06));
    canvas
      ..drawRRect(base, Paint()..color = const Color(0xFF8E5A2C))
      ..drawCircle(Offset(w / 2, h * 0.06), w * 0.08, Paint()..color = const Color(0xFF6E4421));
  }

  @override
  bool shouldRepaint(_StandPainter old) => false;
}

/// The see-saw sized to the play area and centred in it: as wide as fits,
/// the loads above the plank, the stand below its middle. Piles are 4-3-2-1
/// on a wide screen and 3-3-2-1-1 on a tall one, where height is plenty
/// and width isn't.
class _Layout {
  _Layout(this.pivot, this.plank, this.thick, this.side, this.load, this.banana, this.monkey, this.stand, this.rows);

  factory _Layout.of(Size area) {
    final tall = area.height > area.width;
    final rows = tall ? const [3, 3, 2, 1, 1] : const [4, 3, 2, 1];
    final plank = math.min(area.width * 0.94, area.height * 1.7);
    final side = plank * 0.36;
    final thick = math.max(10.0, plank * 0.03);
    final stand = Size(plank * 0.16, math.min(plank * 0.16, area.height * 0.22));
    final load = math.min(area.height * 0.9 - stand.height, side * (tall ? 1.9 : 1.25));
    // Wide enough for the bottom row, tall enough for every row.
    final banana = math.min(side * 0.9 / (rows.first * 0.9), load * 0.86 / (rows.length * 0.78) - 2);
    // The whole see-saw, centred, a little above the middle.
    final pivotY = (area.height - load - stand.height) * 0.42 + load;
    return _Layout(Offset(area.width / 2, pivotY), plank, thick, side, load, banana, math.min(side * 0.42, load * 0.5), stand, rows);
  }

  final Offset pivot;
  final double plank, thick, side, load, banana, monkey;
  final Size stand;
  final List<int> rows;
}
