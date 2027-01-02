import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'game_widgets.dart';
import 'voice_widgets.dart';

/// Alphabet Castle (SPEC FR-TOY-03, Appendix B: the whole alphabet). A
/// castle at dusk with a dark window for each letter, A to Z. "Everyone is
/// asleep! Tap the windows to wake them up!": a tapped window lights, a
/// picture looks out and the voice says "B. Buh, buh, ball." Later the voice
/// asks for a letter ("Find the letter B.", "Which letter does ball start
/// with?") among a few glowing windows, then anywhere on the castle. Lit
/// windows stay lit from round to round, so she ends every castle with the
/// whole alphabet: the voice reads it as each window hops, the rooster
/// crows, the sun comes up and the flags with it, and then it's night at a
/// new castle. A wrong window wiggles and says its letter; after two, or a
/// long pause, the right one lights its frame.
class CastleGame extends StatefulWidget {
  const CastleGame(this.c, {super.key});
  final GameController c;

  @override
  State<CastleGame> createState() => CastleGameState();
}

@visibleForTesting
class CastleGameState extends State<CastleGame> with SingleTickerProviderStateMixin, RoundVoice {
  CastleRound? _round;

  /// Who looks out of each lit window, by letter. The castle's, not the
  /// round's: it lasts until all twenty-six are lit, whatever the level does.
  final _lit = <String, PictureWord>{};
  final _tried = <String>{};
  final _hops = <String, int>{};
  final _wiggles = <String, int>{};
  int _slips = 0;
  bool _solved = false, _reading = false, _morning = false;

  /// The letter the voice is reading in the alphabet at the end.
  String? _read;
  final _timers = <Timer>[];

  /// The night sky over the morning one: 1 at night. The morning is only
  /// there while some of it shows.
  late final AnimationController _night = AnimationController(vsync: this, value: 1, duration: const Duration(milliseconds: 1600))..addStatusListener((s) {
      if (s == AnimationStatus.completed && mounted) setState(() {});
    });

  @visibleForTesting
  CastleRound get debugRound => _round!;

  @visibleForTesting
  Set<String> get debugLit => _lit.keys.toSet();

  @visibleForTesting
  bool get debugMorning => _morning;

  @override
  GameController get voiceOf => widget.c;

  @override
  String? get promptClip {
    final r = _round!;
    if (_solved) return null;
    return switch (r.ask) {
      // Some are up already: the next one still asleep, by name.
      CastleAsk.wake => _lit.isEmpty ? VoiceLine.castleStart : findLetterClip(_nextDark!),
      CastleAsk.find => findLetterClip(r.answer!),
      CastleAsk.firstSound => firstSoundClip(r.word!),
    };
  }

  String? get _nextDark => kAlphabet.split('').where((l) => !_lit.containsKey(l)).firstOrNull;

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
    _night.dispose();
    super.dispose();
  }

  void _after(Duration d, VoidCallback f) => _timers.add(Timer(d, () {
        if (mounted) f();
      }));

  void _newRound() {
    _timers.clear(); // all fired: a round starts from the last of them
    _round = castleRound(widget.c.level, widget.c.random, lit: _lit.keys.toSet());
    _tried.clear();
    _slips = 0;
    _solved = false;
    askSoon();
    if (mounted) setState(() {});
  }

  /// The speaker: the question again, and at a half-lit castle the window it
  /// names shows itself.
  void _sayAgain() {
    stillHere();
    sayPrompt();
    if (_round!.ask == CastleAsk.wake && _lit.isNotEmpty) setState(() => idleHint = true);
  }

  void _tap(String letter) {
    void hop() => _hops[letter] = (_hops[letter] ?? 0) + 1;
    if (_reading) {
      // The voice is reading the alphabet: a hop, no word over it.
      widget.c.sound(Sfx.pop, volume: 0.3);
      setState(hop);
      return;
    }
    final r = _round!;
    if (r.ask == CastleAsk.wake) {
      _wake(letter);
      return;
    }
    if (_solved) return;
    stillHere();
    if (letter == r.answer) {
      _found(letter);
      return;
    }
    widget.c.say(letterNameClip(letter));
    if (!r.choices.contains(letter)) {
      // Not one of the glowing windows: it says who it is, and it's no slip.
      setState(hop);
      return;
    }
    widget.c.cue();
    setState(() {
      // The same wrong window twice is one slip.
      if (_tried.add(letter)) _slips++;
      _wiggles[letter] = (_wiggles[letter] ?? 0) + 1;
    });
  }

  /// Waking them up: any window, in any order, as often as she likes.
  void _wake(String letter) {
    final clip = letterClip(letter);
    widget.c.say(clip);
    final fresh = !_lit.containsKey(letter);
    if (fresh) widget.c.sound(Sfx.pop, volume: 0.4);
    setState(() {
      idleHint = false;
      _lit[letter] = letterSound(letter).picture;
      _hops[letter] = (_hops[letter] ?? 0) + 1;
    });
    if (_solved) return;
    stillHere();
    if (_nextDark != null) return;
    quiet();
    _solved = true;
    _after(afterVoice(clip), () {
      unawaited(widget.c.finishRound(castleResult(_round!, 0), emoji: '🏰'));
      _after(const Duration(milliseconds: 2400), _readAlphabet);
    });
  }

  void _found(String letter) {
    final r = _round!;
    quiet();
    final word = r.word ?? letterSound(letter).picture;
    final clip = r.word == null ? letterClip(letter) : firstSoundHintClip(word);
    widget.c.sound(Sfx.sparkle, volume: 0.5);
    widget.c.say(clip);
    setState(() {
      _solved = true;
      _lit[letter] = word;
      _hops[letter] = (_hops[letter] ?? 0) + 1;
    });
    unawaited(widget.c.finishRound(castleResult(r, _slips), emoji: word.emoji));
    _after(afterVoice(clip, atLeast: const Duration(milliseconds: 3200)), _nextDark == null ? _readAlphabet : _newRound);
  }

  /// Every window is lit: A to Z out loud, then morning.
  void _readAlphabet() {
    setState(() => _reading = true);
    var at = Duration.zero;
    for (final letter in kAlphabet.split('')) {
      _after(at, () {
        widget.c.say(letterNameClip(letter));
        setState(() {
          _read = letter;
          _hops[letter] = (_hops[letter] ?? 0) + 1;
        });
      });
      at += afterVoice(letterNameClip(letter), breath: const Duration(milliseconds: 140));
    }
    at += const Duration(milliseconds: 300);
    _after(at, () {
      widget.c.sound(Sfx.rooster, volume: 0.35);
      unawaited(_night.reverse());
      setState(() {
        _read = null;
        _morning = true;
      });
    });
    at += const Duration(milliseconds: 1500);
    _after(at, () => widget.c.say(VoiceLine.castleDone));
    _after(at + afterVoice(VoiceLine.castleDone) + const Duration(milliseconds: 2500), () {
      unawaited(_night.forward());
      _lit.clear();
      _reading = _morning = false;
      _newRound();
    });
  }

  String _askLabel() {
    final r = _round!;
    if (_morning) return 'Good morning, castle!';
    if (_lit.length == kAlphabet.length) return 'Everyone is awake!';
    if (r.ask == CastleAsk.wake) return 'Wake the castle: ${_lit.length} of ${kAlphabet.length} awake';
    if (_solved) return 'You found it!';
    return r.ask == CastleAsk.find ? 'Find the letter ${r.answer}' : 'Which letter does ${r.word!.word} start with?';
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final r = _round!;
    final icon = 44 * t.scale;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_night.value < 1 || _morning) const RepaintBoundary(child: DStillPaint(key: ValueKey('morning'), painter: _SkyPainter(night: false))),
        RepaintBoundary(child: DStillPaint(key: const ValueKey('night'), painter: const _SkyPainter(night: true), opacity: _night)),
        LayoutBuilder(builder: (context, box) {
          final plan = CastleLayout(box.biggest, MediaQuery.paddingOf(context), top: t.space.md + 84 * t.scale);
          final flag = plan.pitch.width * 0.34;
          return Stack(
            children: [
              // Behind the castle until morning, then up: one night controller
              // drives every flag instead of 26 implicit animation controllers (PERF-2).
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: _night,
                  builder: (context, _) => Stack(
                    fit: StackFit.expand,
                    children: [
                      for (final (i, tip) in plan.flags.indexed)
                        Positioned(
                          left: tip.dx - flag * 0.06,
                          top: tip.dy - flag * 0.94 + _night.value * (flag * 0.94 + plan.pitch.height * 0.75),
                          width: flag,
                          height: flag,
                          child: IgnorePointer(child: CustomPaint(painter: _FlagPainter(_kFlagPaints[i % _kFlagPaints.length]))),
                        ),
                    ],
                  ),
                ),
              ),
              Positioned.fill(child: RepaintBoundary(child: DStillPaint(painter: _CastlePainter(plan)))),
              for (final (i, l) in kLetterSounds.indexed) Positioned.fromRect(rect: plan.windows[i], child: _window(l.letter, plan.windows[i].size)),
            ],
          );
        }),
        TopPrompt(
          child: PromptPill(
            id: 'castle.ask',
            label: _askLabel(),
            onSayAgain: _sayAgain,
            children: switch (r.ask) {
              CastleAsk.wake => [DEmoji(_nextDark == null ? '🌞' : '😴', size: icon), SizedBox(width: t.space.xs), DEmoji('🏰', size: icon)],
              CastleAsk.find => [DEmoji('🔍', size: icon), SizedBox(width: t.space.xs), DEmoji(_solved ? '🙌' : '❓', size: icon)],
              CastleAsk.firstSound => [DEmoji(r.word!.emoji, size: icon * 1.25), SizedBox(width: t.space.xs), DEmoji(_solved ? '🙌' : '❓', size: icon)],
            },
          ),
        ),
      ],
    );
  }

  Widget _window(String letter, Size size) {
    final r = _round!;
    final who = _lit[letter];
    final asked = r.ask != CastleAsk.wake && !_solved && who == null;
    // A few windows glow to choose from; anywhere on the castle, none does.
    final choice = asked && r.choices.length <= 6 && r.choices.contains(letter) && !_tried.contains(letter);
    final hint = (idleHint || _slips >= 2) && (r.ask == CastleAsk.wake ? letter == _nextDark && idleHint : asked && letter == r.answer);
    final read = _read == letter;
    final w = size.width, h = size.height;
    final arch = BorderRadius.vertical(top: Radius.circular(w * 0.46), bottom: Radius.circular(w * 0.1));
    final (fill, edge, wide) = switch (0) {
      _ when read => (Colors.white, const Color(0xFFFFB020), 0.07),
      _ when who != null => (const Color(0xFFFFE9A3), const Color(0xFFFFC44D), 0.035),
      _ when hint => (const Color(0xFF6A56C9), const Color(0xFFFFD54F), 0.1),
      _ when choice => (const Color(0xFF6A56C9), const Color(0xFFFFE9A3), 0.05),
      _ => (const Color(0xFF332B66), const Color(0xFF6E63B0), 0.03),
    };
    final ink = who != null || read ? letterColor(letter) : (choice || hint ? Colors.white : const Color(0xFFCFC6F5));
    return DPressable(
      id: 'castle.window.$letter',
      semanticLabel: 'Letter $letter, ${who != null ? 'awake: ${who.word}' : (choice || hint ? 'glowing' : 'asleep')}',
      excludeSemantics: true,
      onTap: () => _tap(letter),
      borderRadius: arch,
      child: Hop(
        count: _hops[letter] ?? 0,
        child: Wiggle(
          count: _wiggles[letter] ?? 0,
          child: DAnimatedBox(
            width: w,
            height: h,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: arch,
              border: Border.all(color: edge, width: w * wide),
              // A solid halo, always in the list so it fades in (as PictureTile's).
              boxShadow: [BoxShadow(color: hint ? const Color(0x99FFD54F) : const Color(0x00FFD54F), spreadRadius: hint ? w * 0.09 : 0)],
            ),
            child: _WindowFace(letter: r.small ? letter.toLowerCase() : letter, ink: ink, height: h, emoji: who?.emoji),
          ),
        ),
      ),
    );
  }
}

/// Behind the glass: the letter, and once it's lit whoever looks out over
/// the sill.
class _WindowFace extends StatelessWidget {
  const _WindowFace({required this.letter, required this.ink, required this.height, this.emoji});
  final String letter;
  final Color ink;
  final double height;
  final String? emoji;

  @override
  Widget build(BuildContext context) {
    // Small letters share one band, so p hangs lower than b as in print.
    final small = letter != letter.toUpperCase();
    final glyph = GlyphView(letter, height: height * (small ? 0.56 : 0.4), color: ink, weight: 1.5, frameTop: small ? 0 : null, frameBottom: small ? 14 : null);
    return Stack(
      fit: StackFit.expand,
      children: [
        // Over the picture it's a little smaller, and p's and y's tails stop
        // short of it.
        Align(
          alignment: Alignment(0, emoji == null ? (small ? 0.3 : 0.05) : (small ? -0.94 : -0.72)),
          child: emoji == null ? glyph : Transform.scale(scale: small ? 0.8 : 0.88, alignment: small ? Alignment.topCenter : Alignment.center, child: glyph),
        ),
        if (emoji case final e?)
          Align(
            alignment: const Alignment(0, 0.9),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 420),
              curve: Curves.easeOutBack,
              builder: (context, k, child) => Transform.scale(scale: k, alignment: Alignment.bottomCenter, child: child),
              child: DEmoji(e, size: height * (small ? 0.35 : 0.38)),
            ),
          ),
      ],
    );
  }
}

/// Where everything on the castle goes, for a screen of any shape: the
/// windows in rows that read A to Z, with the gate in a gap in the middle of
/// the last row. A wide castle has a tower each side; a tall one has
/// turrets on its corners.
@visibleForTesting
class CastleLayout {
  CastleLayout(Size size, EdgeInsets safe, {required double top}) {
    // Letters per row: a wall's, an upright phone's, a phone's on its side.
    const shapes = [
      [6, 7, 7, 6],
      [4, 4, 4, 4, 4, 4, 2],
      [9, 9, 8],
    ];
    final roomW = size.width - safe.horizontal - 16, roomH = size.height - safe.bottom - top - safe.top;
    var best = 0.0;
    for (final rows in shapes) {
      final cols = rows.reduce(math.max);
      final tall = rows.length > cols;
      final w = roomW / (cols + 0.3 + (tall ? 0 : 1.6)), h = roomH / (rows.length + 0.55 + (tall ? 1.6 : 0.6));
      final p = Size(math.min(w, h * 1.05), math.min(h, w * 1.12));
      if (p.shortestSide <= best) continue;
      best = p.shortestSide;
      this.tall = tall;
      _rows = rows;
      pitch = p;
    }
    final px = pitch.width, py = pitch.height;
    final cols = _rows.reduce(math.max);
    ground = size.height - safe.bottom - py * 0.3;
    final cx = safe.left + (size.width - safe.horizontal) / 2;
    body = Rect.fromLTRB(cx - px * (cols + 0.3) / 2, ground - py * (_rows.length + 0.25), cx + px * (cols + 0.3) / 2, ground);
    windows = [
      for (final (r, n) in _rows.indexed)
        for (var i = 0; i < n; i++) _cell(r, r == _rows.length - 1 && i >= n ~/ 2 ? cols - n + i : i, r == _rows.length - 1 ? cols : n),
    ];
    final gap = cols - _rows.last;
    gate = Rect.fromLTRB(cx - px * (gap == 1 ? 0.44 : 0.7), ground - py * 0.98, cx + px * (gap == 1 ? 0.44 : 0.7), ground);
    final tw = px * (tall ? 1.15 : 0.74);
    towers = tall
        ? [Rect.fromLTWH(body.left, body.top - py * 0.45, tw, py * 0.5), Rect.fromLTWH(body.right - tw, body.top - py * 0.45, tw, py * 0.5)]
        : [Rect.fromLTRB(body.left - tw, body.top - py * 0.2, body.left, ground), Rect.fromLTRB(body.right, body.top - py * 0.2, body.right + tw, ground)];
    flags = [
      Offset(towers[0].center.dx, towers[0].top - py * 0.55),
      if (!tall) ...[Offset(body.left + body.width * 0.24, body.top - py * 0.22), Offset(body.right - body.width * 0.24, body.top - py * 0.22)],
      Offset(towers[1].center.dx, towers[1].top - py * 0.55),
    ];
  }

  late final double ground;
  late final Rect body, gate;

  /// From one window to the next, across and down.
  late Size pitch;
  late bool tall;
  late List<int> _rows;

  /// A to Z.
  late final List<Rect> windows;

  /// Left and right.
  late final List<Rect> towers;

  /// Where a flag's pole meets the stone, left to right.
  late final List<Offset> flags;

  /// The window in column [col] of [of] centred ones, in [row].
  Rect _cell(int row, int col, int of) => Rect.fromCenter(
        center: Offset(body.center.dx + (col - (of - 1) / 2) * pitch.width, body.top + pitch.height * (row + 0.58)),
        width: pitch.width * 0.82,
        height: pitch.height * 0.84,
      );

  @override
  bool operator ==(Object other) => other is CastleLayout && other.body == body && other.pitch == pitch && other.tall == tall && other.ground == ground;

  @override
  int get hashCode => Object.hash(body, pitch, tall, ground);
}

const List<Color> _kFlagPaints = [Color(0xFFFF5D73), Color(0xFFFFC93C), Color(0xFF3EC1A4), Color(0xFF4C9BF5)];

/// The castle's stone, roofs and gate, and the hill it stands on. Painted once.
class _CastlePainter extends CustomPainter {
  const _CastlePainter(this.plan);
  final CastleLayout plan;

  @override
  void paint(Canvas canvas, Size size) {
    final px = plan.pitch.width, py = plan.pitch.height;
    final body = plan.body, gate = plan.gate;
    final stone = Paint()..color = const Color(0xFF9287CF);
    final shade = Paint()..color = const Color(0xFF7D71BC);
    final sill = Paint()..color = const Color(0xFFB6ADE6);
    final roof = Paint()..color = const Color(0xFFE4577B);
    final eave = Paint()..color = const Color(0xFFC23F63);

    // The hill, with a path from the gate.
    canvas.drawPath(
      Path()
        ..moveTo(0, plan.ground + py * 0.1)
        ..quadraticBezierTo(size.width / 2, plan.ground - py * 0.45, size.width, plan.ground + py * 0.1)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close(),
      Paint()..color = const Color(0xFF3B7A63),
    );
    canvas.drawPath(
      Path()
        ..moveTo(gate.left, plan.ground)
        ..lineTo(gate.right, plan.ground)
        ..lineTo(gate.right + px * 0.35, size.height)
        ..lineTo(gate.left - px * 0.35, size.height)
        ..close(),
      Paint()..color = const Color(0xFFD9B98A),
    );

    void merlons(double left, double right, double top) {
      final n = math.max(2, ((right - left) / (px * 0.5)).round());
      final step = (right - left) / (n * 2 - 1);
      for (var i = 0; i < n; i++) {
        canvas.drawRect(Rect.fromLTWH(left + i * 2 * step, top - py * 0.22, step, py * 0.24), stone);
      }
    }

    for (final tower in plan.towers) {
      canvas.drawRect(tower, shade);
      final cx = tower.center.dx, over = tower.width * 0.14;
      canvas.drawPath(
        Path()
          ..moveTo(tower.left - over, tower.top)
          ..lineTo(cx, tower.top - py * 0.56)
          ..lineTo(tower.right + over, tower.top)
          ..close(),
        roof,
      );
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(tower.left - over, tower.top - py * 0.03, tower.right + over, tower.top + py * 0.06), Radius.circular(py * 0.04)), eave);
      // Arrow slits: too thin to look like a window to tap.
      if (!plan.tall) {
        for (var y = tower.top + py * 0.6; y < plan.ground - py * 0.5; y += py) {
          canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(cx, y), width: px * 0.06, height: py * 0.3), Radius.circular(px * 0.03)), Paint()..color = const Color(0xFF5B5096));
        }
      }
    }
    final inner = plan.tall ? plan.towers[0].width : 0.0;
    merlons(body.left + inner + (inner > 0 ? px * 0.12 : 0), body.right - inner - (inner > 0 ? px * 0.12 : 0), body.top);
    canvas.drawRect(body, stone);

    for (final w in plan.windows) {
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(w.left - w.width * 0.05, w.bottom - py * 0.01, w.width * 1.1, py * 0.065), Radius.circular(py * 0.03)), sill);
    }

    // The gate: planks under an arch, two iron bands, a ring to knock with.
    final arch = RRect.fromRectAndCorners(gate, topLeft: Radius.circular(gate.width / 2), topRight: Radius.circular(gate.width / 2));
    canvas.drawRRect(arch.inflate(px * 0.05), Paint()..color = const Color(0xFF6A5FA8));
    canvas.save();
    canvas.clipRRect(arch);
    canvas.drawRect(gate, Paint()..color = const Color(0xFFA9703C));
    final plank = Paint()
      ..color = const Color(0xFF84522A)
      ..strokeWidth = px * 0.025;
    for (var i = 1; i < 5; i++) {
      final x = gate.left + gate.width * i / 5;
      canvas.drawLine(Offset(x, gate.top), Offset(x, gate.bottom), plank);
    }
    final iron = Paint()..color = const Color(0xFF4A4270);
    for (final y in const [0.42, 0.78]) {
      canvas.drawRect(Rect.fromLTWH(gate.left, gate.top + gate.height * y, gate.width, py * 0.06), iron);
    }
    canvas.restore();
    canvas.drawCircle(
      Offset(gate.center.dx + gate.width * 0.2, gate.top + gate.height * 0.63),
      px * 0.06,
      Paint()
        ..color = const Color(0xFFFFC93C)
        ..style = PaintingStyle.stroke
        ..strokeWidth = px * 0.03,
    );
  }

  @override
  bool shouldRepaint(_CastlePainter old) => old.plan != plan;
}

/// The sky behind the castle: dusk with a moon and stars, or a sunny
/// morning. Painted once each.
class _SkyPainter extends CustomPainter {
  const _SkyPainter({required this.night});
  final bool night;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    final w = size.width, h = size.height, s = size.shortestSide;
    final colors = night ? const [Color(0xFF25245E), Color(0xFF5B4594), Color(0xFFE58E8B)] : const [Color(0xFF7CC8FF), Color(0xFFC5E9FF), Color(0xFFFFF0C2)];
    canvas.drawRect(box, Paint()..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: colors, stops: const [0, 0.55, 1]).createShader(box));
    if (night) {
      final rng = math.Random(7);
      for (var i = 0; i < 46; i++) {
        canvas.drawCircle(Offset(rng.nextDouble() * w, rng.nextDouble() * h * 0.55), s * (0.0015 + rng.nextDouble() * 0.0025), Paint()..color = const Color(0xFFFFF6D6).withValues(alpha: 0.5 + rng.nextDouble() * 0.5));
      }
      final moon = Offset(w * 0.75, h * 0.085);
      canvas.drawPath(
        Path.combine(PathOperation.difference, Path()..addOval(Rect.fromCircle(center: moon, radius: s * 0.05)), Path()..addOval(Rect.fromCircle(center: moon + Offset(-s * 0.022, -s * 0.012), radius: s * 0.043))),
        Paint()..color = const Color(0xFFFFF1B8),
      );
      return;
    }
    // Between the towers, clear of the speaker.
    final sun = Offset(w * 0.75, h * 0.085);
    canvas.drawCircle(sun, s * 0.07, Paint()..color = const Color(0x66FFE27A));
    canvas.drawCircle(sun, s * 0.05, Paint()..color = const Color(0xFFFFD54F));
    final cloud = Paint()..color = const Color(0xE6FFFFFF);
    for (final (x, y, k) in const [(0.12, 0.3, 1.0), (0.9, 0.05, 0.7), (0.33, 0.1, 0.8)]) {
      for (final (dx, dy, r) in const [(-0.06, 0.012, 0.03), (0.0, 0.0, 0.045), (0.06, 0.014, 0.032)]) {
        canvas.drawCircle(Offset(w * x + s * dx * k, h * y + s * dy * k), s * r * k, cloud);
      }
    }
  }

  @override
  bool shouldRepaint(_SkyPainter old) => old.night != night;
}

/// A pennant on its pole.
class _FlagPainter extends CustomPainter {
  const _FlagPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    canvas.drawRect(Rect.fromLTWH(0, 0, w * 0.12, h), Paint()..color = const Color(0xFF6B4A2E));
    canvas.drawPath(
      Path()
        ..moveTo(w * 0.12, h * 0.04)
        ..lineTo(w, h * 0.31)
        ..lineTo(w * 0.12, h * 0.58)
        ..close(),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_FlagPainter old) => old.color != color;
}
