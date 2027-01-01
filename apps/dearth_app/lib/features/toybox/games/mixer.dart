import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'coloring.dart' show kCrayons;
import 'game_widgets.dart';
import 'voice_widgets.dart';

/// Color Mixer (SPEC FR-TOY-03, Appendix B: mixing colors). Paint jars on a
/// shelf, a glass bowl, a pale chameleon, and a rainbow with only its red,
/// yellow and blue stripes. She taps a jar (or drags it over) and it pours;
/// after the second the spoon stirs, the layers swirl into one and the voice
/// says "Red and yellow make... orange!" The chameleon turns that color and
/// the bowl paints the missing stripe; with all three the rainbow is whole.
/// Later the voice asks for a color ("Can you make... green?"), then white
/// comes along for a pink and a light blue cloud, and at the top she guesses
/// what two paints will make before the spoon stirs. The wrong two still
/// make their color, by name, and the bowl empties to try again; after two
/// slips, or a long pause, the right jars glow. The pill shows it all as a
/// sum of dots.
class MixerGame extends StatefulWidget {
  const MixerGame(this.c, {super.key});
  final GameController c;

  @override
  State<MixerGame> createState() => MixerGameState();
}

const Color _kInk = Color(0xFF2B2440);
const Color _kHint = Color(0xFFFFC93C);

/// The chameleon before it has a color.
const Color _kPale = Color(0xFFDFE5DA);

Color _crayon(String name) => kCrayons.firstWhere((c) => c.$1 == name).$2;

Color mixPaintColor(MixPaint p) => _crayon(p.name);

Color mixColor(MixColor c) => c == MixColor.cream ? const Color(0xFFFFF3A8) : _crayon(c.name);

/// Light enough to need a darker edge than its own shade.
Color _edge(Color c) => c.computeLuminance() > 0.85 ? const Color(0xFFAAB0C6) : Color.lerp(c, _kInk, 0.32)!;

/// What the game is doing: only at [ready] is it her turn.
enum _Phase { pouring, ready, mixing, done, rainbow }

@visibleForTesting
class MixerGameState extends State<MixerGame> with TickerProviderStateMixin, RoundVoice {
  late MixRound _round;
  late int _level;
  _Phase _phase = _Phase.pouring;

  /// What's painted in this picture. It carries over from round to round,
  /// whatever the level.
  final _made = <MixColor>{};

  /// The paints in the bowl, first one at the bottom.
  final _in = <MixPaint>[];

  /// The same as last seen: what the bowl shows while it empties.
  List<MixPaint> _seen = const [];

  /// The jar over the bowl now, and the one she tapped meanwhile.
  MixPaint? _pouring, _queued;

  /// What the bowl's two paints made, from the moment they start to mix.
  MixColor? _result;

  /// The color a stripe or a cloud is being painted in.
  MixColor? _painting;

  /// The last color asked for, so the next picture starts with another.
  MixColor? _last;
  Color _skin = _kPale;
  String? _skinName;
  int _slips = 0, _buddyHops = 0, _buddyShakes = 0, _bowlWiggles = 0;
  final _tried = <MixColor>{};
  final _jarWiggles = <MixPaint, int>{};
  final _tileWiggles = <MixColor, int>{};

  /// The jar in her hand, whose finger it is, and where it is.
  MixPaint? _held;
  int? _pointer;
  final _hand = ValueNotifier<Offset>(Offset.zero);

  /// Where the pouring jar set off from: its place, or her hand.
  Offset? _pourFrom;
  final _timers = <Timer>[];

  late final _pour = AnimationController(vsync: this);
  late final _fill = AnimationController(vsync: this);
  late final _mix = AnimationController(vsync: this);
  late final _stripe = AnimationController(vsync: this, duration: const Duration(milliseconds: 1300));
  late final _show = AnimationController(vsync: this, duration: const Duration(milliseconds: 4200));

  @visibleForTesting
  MixRound get debugRound => _round;

  @visibleForTesting
  Set<MixColor> get debugMade => _made;

  @visibleForTesting
  List<MixPaint> get debugIn => _in;

  @visibleForTesting
  bool get debugReady => _phase == _Phase.ready;

  @visibleForTesting
  bool get debugRainbow => _phase == _Phase.rainbow;

  @override
  GameController get voiceOf => widget.c;

  @override
  String? get promptClip => _phase != _Phase.ready
      ? null
      : switch (_round.ask) {
          MixAsk.free => VoiceLine.mixerStart,
          MixAsk.add || MixAsk.make => mixAskClip(_round.target!),
          MixAsk.guess => mixGuessClip(_round.target!),
        };

  bool get _hint => _phase == _Phase.ready && (idleHint || _slips >= 2);

  /// The jars that glow as a hint: what's still to pour for the color asked
  /// for, or for one that's missing from the rainbow.
  Set<MixPaint> get _hintJars {
    if (!_hint || _round.ask == MixAsk.guess || _pouring != null) return const {};
    if (_round.target case final target?) return target.parts.difference(_in.toSet());
    final missing = kMixStripes.where((c) => !_made.contains(c) && (_in.isEmpty || c.parts.contains(_in.first)));
    if (missing.isEmpty) return _round.paints.toSet().difference(_in.toSet());
    return missing.first.parts.difference(_in.toSet());
  }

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
    for (final a in [_pour, _fill, _mix, _stripe, _show]) {
      a.dispose();
    }
    _hand.dispose();
    super.dispose();
  }

  void _after(Duration d, VoidCallback f) => _timers.add(Timer(d, () {
        if (mounted) f();
      }));

  void _newRound() {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    _level = widget.c.level;
    // The picture is whole for this level (it was painted at a higher one).
    if (mixGoals(_level).every(_made.contains)) _made.clear();
    _round = mixRound(_level, widget.c.random, made: _made, last: _last);
    _last = _round.target ?? _last;
    _slips = 0;
    _tried.clear();
    _tileWiggles.clear();
    _setUp();
  }

  /// An empty bowl, and the paints that go in by themselves; then it's her
  /// turn.
  void _setUp({Duration ask = const Duration(milliseconds: 600)}) {
    setState(() {
      _phase = _Phase.pouring;
      _in.clear();
      _result = _queued = _painting = null;
      _mix.value = 0;
      if (_round.target != null) {
        _skin = _kPale;
        _skinName = null;
      }
    });
    _fill.value = 0;
    void herTurn() {
      setState(() => _phase = _Phase.ready);
      askSoon(after: ask);
    }

    switch (_round) {
      case MixRound(ask: MixAsk.add, poured: final paint!):
        _after(const Duration(milliseconds: 500), () => _pourIn(paint, then: herTurn));
      case MixRound(ask: MixAsk.guess, target: final target!):
        // The question names them: they pour without a word.
        _after(const Duration(milliseconds: 500), () => _pourIn(target.a, aloud: false, then: () => _pourIn(target.b, aloud: false, then: herTurn)));
      case _:
        herTurn();
    }
  }

  /// [paint]'s jar goes over the bowl, pours, and goes back to the shelf.
  void _pourIn(MixPaint paint, {bool aloud = true, required VoidCallback then}) {
    // The next voice line waits for the paint's name.
    final d = aloud ? afterVoice(colorClip(paint.name), atLeast: const Duration(milliseconds: 1150), breath: const Duration(milliseconds: 120)) : const Duration(milliseconds: 900);
    setState(() => _pouring = paint);
    if (aloud) widget.c.say(colorClip(paint.name));
    _pour.duration = d;
    unawaited(_pour.forward(from: 0));
    _after(d * _kPours, () {
      widget.c.sound(Sfx.pour, volume: 0.45);
      setState(() {
        _in.add(paint);
        _seen = List.of(_in);
      });
      unawaited(_fill.animateTo(_in.length / 2, duration: d * (_kPoured - _kPours)));
    });
    _after(d, () {
      setState(() => _pouring = _pourFrom = null);
      then();
    });
  }

  bool _canTake(MixPaint p) => _phase == _Phase.ready && _round.ask != MixAsk.guess && !_in.contains(p) && p != _pouring && p != _queued && _in.length + (_pouring != null && !_in.contains(_pouring) ? 1 : 0) + (_queued != null ? 1 : 0) < 2;

  void _tapJar(MixPaint p) {
    if (!_canTake(p)) {
      widget.c.sound(Sfx.pop, volume: 0.3);
      // One that's in already says who it is; the rest wait their turn.
      if (_phase == _Phase.ready && _pouring == null) {
        stillHere();
        widget.c.say(colorClip(p.name));
      }
      setState(() => _jarWiggles[p] = (_jarWiggles[p] ?? 0) + 1);
      return;
    }
    quiet();
    idleHint = false;
    if (_pouring != null) {
      widget.c.sound(Sfx.pop, volume: 0.3);
      setState(() => _queued = p);
      return;
    }
    _pourHers(p);
  }

  void _pourHers(MixPaint p) => _pourIn(p, then: () {
        if (_in.length == 2) {
          _stir();
        } else if (_queued case final next?) {
          _queued = null;
          _pourHers(next);
        } else {
          stillHere();
        }
      });

  /// Two paints in: the spoon goes round while the voice says what they make,
  /// and the color is there when it's named.
  void _stir() {
    final made = mixOf(_in.first, _in.last);
    quiet();
    widget.c.say(mixMakesClip(made));
    final d = afterVoice(mixMakesClip(made), breath: Duration.zero);
    setState(() {
      _phase = _Phase.mixing;
      _result = made;
      _held = _pointer = null;
    });
    _mix.duration = d * 0.85;
    unawaited(_mix.forward(from: 0));
    _after(d + const Duration(milliseconds: 150), () => _mixed(made));
  }

  void _mixed(MixColor made) {
    final target = _round.target;
    if (target != null && made != target) {
      _slips++;
      widget.c.cue();
      setState(() {
        _phase = _Phase.done;
        _buddyShakes++;
      });
      _drain(after: const Duration(milliseconds: 600));
      _after(const Duration(milliseconds: 1100), _setUp);
      return;
    }
    final fresh = mixGoals(_level).contains(made) && !_made.contains(made);
    widget.c.sound(Sfx.sparkle, volume: 0.5);
    setState(() {
      _phase = _Phase.done;
      _skin = mixColor(made);
      _skinName = made.words;
      _buddyHops++;
      if (fresh) _painting = made;
    });
    _drain(after: fresh ? Duration.zero : const Duration(milliseconds: 550));
    if (fresh) {
      unawaited(_stripe.forward(from: 0));
      _after(_stripe.duration!, () => setState(() {
            _made.add(made);
            _painting = null;
          }));
    }
    final whole = mixGoals(_level).every((c) => c == made || _made.contains(c));
    if (target == null && !whole) {
      // Mixing freely, the round goes on until the rainbow is whole.
      _after(Duration(milliseconds: fresh ? 1500 : 1000), _setUp);
      return;
    }
    unawaited(widget.c.finishRound(mixResult(_round.ask, _slips), level: _level, emoji: '🌈'));
    _after(const Duration(milliseconds: 2700), whole ? _shine : _newRound);
  }

  void _drain({required Duration after}) => _after(after, () => unawaited(_fill.animateTo(0, duration: const Duration(milliseconds: 450))));

  /// The rainbow is whole: its stripes ripple, and the chameleon turns every
  /// color in it.
  void _shine() {
    setState(() => _phase = _Phase.rainbow);
    widget.c.say(VoiceLine.mixerDone);
    unawaited(_show.forward(from: 0));
    const notes = [0, 2, 4, 7, 9, 12];
    for (final (i, (name, color)) in _kBands.indexed) {
      _after(_show.duration! * (0.08 + 0.13 * i), () {
        widget.c.sound(Sfx.xylophone, volume: 0.3, rate: math.pow(2, notes[i] / 12).toDouble());
        setState(() {
          _skin = color;
          _skinName = name;
          if (i.isEven) _buddyHops++;
        });
      });
    }
    _after(_show.duration!, () {
      _show.value = 0;
      _made.clear();
      _skin = _kPale;
      _skinName = null;
      _newRound();
    });
  }

  void _guess(MixColor c) {
    if (_phase != _Phase.ready) return;
    if (c != _round.target) {
      stillHere();
      widget.c.cue();
      widget.c.say(colorClip(c.name));
      setState(() {
        // The same wrong guess twice is one slip.
        if (_tried.add(c)) _slips++;
        _tileWiggles[c] = (_tileWiggles[c] ?? 0) + 1;
      });
      return;
    }
    widget.c.sound(Sfx.pop, volume: 0.4);
    _stir();
  }

  /// The bowl: a paint she has thought better of goes out again; otherwise it
  /// says what's in it.
  void _tapBowl() {
    if (_phase == _Phase.ready && _pouring == null) {
      stillHere();
      if (_in.length == 1 && _round.poured == null) {
        widget.c.sound(Sfx.pour, volume: 0.3, rate: 1.3);
        setState(_in.clear);
        unawaited(_fill.animateTo(0, duration: const Duration(milliseconds: 350)));
        return;
      }
      if (_in.isNotEmpty) widget.c.say(colorClip(_in.last.name));
    }
    widget.c.sound(Sfx.ding, volume: 0.15);
    setState(() => _bowlWiggles++);
  }

  void _tapBuddy() {
    widget.c.sound(Sfx.boing, volume: 0.35);
    if (_phase == _Phase.ready) stillHere();
    setState(() => _buddyHops++);
  }

  void _sayAgain() {
    if (_phase != _Phase.ready || _pouring != null) return;
    stillHere();
    sayPrompt();
  }

  void _down(MixPaint p, PointerDownEvent e, Offset home) {
    if (_held != null || !_canTake(p) || _pouring != null) return;
    // It answers the finger at once: it lifts.
    widget.c.sound(Sfx.blip, volume: 0.25);
    _hand.value = home;
    setState(() {
      _held = p;
      _pointer = e.pointer;
    });
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer == _pointer) _hand.value += e.localDelta;
  }

  /// Wherever she lets go, it pours: a drag is as good as a tap.
  void _up(MixPaint p, PointerEvent e, {bool cancelled = false}) {
    if (e.pointer == _pointer) {
      _pourFrom = _hand.value;
      setState(() => _held = _pointer = null);
    }
    if (cancelled) {
      _pourFrom = null;
    } else {
      _tapJar(p);
    }
  }

  String _askLabel() {
    String both() => '${_in.first.name} and ${_in.last.name}';
    String cap(String s) => s[0].toUpperCase() + s.substring(1);
    return switch (_phase) {
      _Phase.rainbow => 'You painted a rainbow!',
      _Phase.pouring => 'Pouring',
      _Phase.mixing => 'Mixing ${both()}',
      _Phase.done => '${cap(both())} made ${_result!.words}',
      _Phase.ready => switch (_round) {
          MixRound(ask: MixAsk.free) => 'Mix two paints',
          MixRound(ask: MixAsk.add, :final target!, :final poured!) => 'Make ${target.words}: ${poured.name} is in',
          MixRound(ask: MixAsk.guess, :final target!) => 'What do ${target.a.name} and ${target.b.name} make?',
          MixRound(:final target!) => 'Make ${target.words}',
        },
    };
  }

  String _bowlLabel() {
    if (_in.isEmpty) return 'The bowl is empty';
    return 'In the bowl: ${_phase == _Phase.done ? _result!.words : [for (final p in _in) p.name].join(' and ')}';
  }

  String _rainbowLabel() {
    final goals = mixGoals(_level);
    final done = [for (final c in goals) if (_made.contains(c)) c.words];
    return done.isEmpty ? 'Nothing painted yet' : 'Painted: ${done.join(', ')}';
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final asked = _round.target;
    final mixing = _phase == _Phase.mixing || _phase == _Phase.done;
    return LayoutBuilder(builder: (context, box) {
      final plan = MixerLayout(box.biggest, MediaQuery.paddingOf(context), top: t.space.md + 84 * t.scale, places: _round.ask == MixAsk.guess ? 3 : _round.paints.length);
      var mask = 0;
      for (final c in _made) {
        mask |= 1 << c.index;
      }
      // Stripes to come are white; the one asked for shows a hint of its color,
      // unless the color is what she's guessing.
      final ghost = asked != null && _round.ask != MixAsk.guess && !_made.contains(asked) && _phase != _Phase.rainbow ? asked : null;
      return Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(child: DStillPaint(painter: _MeadowPainter(plan))),
          Positioned.fromRect(
            rect: plan.rainbow,
            child: tid(
              'mixer.rainbow',
              Semantics(
                label: _rainbowLabel(),
                excludeSemantics: true,
                child: Stack(
                  clipBehavior: Clip.none,
                  fit: StackFit.expand,
                  children: [
                    if (_phase == _Phase.rainbow)
                      RepaintBoundary(child: CustomPaint(painter: _RainbowPainter(plan.radius, mask, null, wave: _show)))
                    else
                      DStillPaint(painter: _RainbowPainter(plan.radius, mask, ghost), outset: EdgeInsets.all(plan.radius * 0.06)),
                  ],
                ),
              ),
            ),
          ),
          if (_painting case final c?)
            Positioned.fill(
              child: IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _StripePainter(plan, c, mask, _stripe)))),
            ),
          _buddy(plan),
          _bowl(plan),
          if (_round.ask == MixAsk.guess && (_phase == _Phase.ready || mixing))
            for (final (i, c) in _round.choices.indexed) _tile(c, plan.places[i])
          else if (_phase != _Phase.rainbow) ...[
            for (final (i, p) in _shelf.indexed)
              if (p != _pouring && p != _held) _jar(p, plan.places[i], plan),
            // The jar on the move is over everything else.
            for (final (i, p) in _shelf.indexed)
              if (p == _pouring || p == _held) _jar(p, plan.places[i], plan),
          ],
          TopPrompt(
            child: PromptPill(
              id: 'mixer.ask',
              label: _askLabel(),
              onSayAgain: _sayAgain,
              children: [
                SizedBox(
                  width: 230 * t.scale,
                  height: 46 * t.scale,
                  child: _phase == _Phase.rainbow
                      ? Center(child: DEmoji('🌈', size: 44 * t.scale))
                      : DStillPaint(
                          painter: _SumPainter(
                            _in.isEmpty ? null : mixPaintColor(_in.first),
                            _in.length < 2 ? null : mixPaintColor(_in.last),
                            mixing ? mixColor(_result!) : (asked == null || _round.ask == MixAsk.guess ? null : mixColor(asked)),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ],
      );
    });
  }

  /// The jars on the shelf; at the guessing level only the two that pour.
  List<MixPaint> get _shelf => _round.ask == MixAsk.guess ? [_round.target!.a, _round.target!.b] : _round.paints;

  Widget _buddy(MixerLayout plan) => Positioned.fromRect(
        rect: plan.buddy,
        child: tid(
          'mixer.buddy',
          Semantics(
            button: true,
            label: _skinName == null ? 'Chameleon, no color yet' : 'Chameleon, $_skinName',
            onTap: _tapBuddy,
            excludeSemantics: true,
            child: GestureDetector(
              excludeFromSemantics: true,
              behavior: HitTestBehavior.opaque,
              onTapDown: (_) => _tapBuddy(),
              child: RepaintBoundary(
                child: Hop(
                  count: _buddyHops,
                  child: Wiggle(
                    count: _buddyShakes,
                    child: TweenAnimationBuilder<Color?>(
                      tween: ColorTween(end: _skin),
                      duration: const Duration(milliseconds: 380),
                      builder: (context, skin, _) => CustomPaint(size: plan.buddy.size, painter: _ChameleonPainter(skin ?? _skin)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  Widget _bowl(MixerLayout plan) => Positioned.fromRect(
        rect: plan.bowl,
        child: tid(
          'mixer.bowl',
          Semantics(
            button: true,
            label: _bowlLabel(),
            onTap: _tapBowl,
            excludeSemantics: true,
            child: GestureDetector(
              excludeFromSemantics: true,
              behavior: HitTestBehavior.opaque,
              onTapDown: (_) => _tapBowl(),
              child: Wiggle(
                count: _bowlWiggles,
                child: RepaintBoundary(
                  child: CustomPaint(
                    size: plan.bowl.size,
                    painter: _BowlPainter(
                      _seen.isEmpty ? null : mixPaintColor(_seen.first),
                      _seen.length < 2 ? null : mixPaintColor(_seen.last),
                      _result == null ? null : mixColor(_result!),
                      fill: _fill,
                      mix: _mix,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  Widget _tile(MixColor c, Rect place) {
    final size = math.min(place.width, place.height);
    final target = c == _round.target;
    return Positioned.fromRect(
      key: ValueKey(('tile', c)),
      rect: place,
      child: Center(
        child: PictureTile(
          id: 'mixer.guess.${c.name}',
          label: '${c.words}${_tried.contains(c) ? ', tried' : (_hint && target ? ', glowing' : '')}',
          size: size,
          tried: _tried.contains(c),
          hint: _hint && target,
          wiggles: _tileWiggles[c] ?? 0,
          hops: target && _phase != _Phase.ready ? 1 : 0,
          onTap: () => _guess(c),
          child: SizedBox.square(dimension: size * 0.7, child: DStillPaint(painter: _SplatPainter(mixColor(c)))),
        ),
      ),
    );
  }

  Widget _jar(MixPaint p, Rect place, MixerLayout plan) {
    final hint = _hintJars.contains(p);
    final used = _in.contains(p) && p != _pouring;
    final lifted = p == _held || p == _queued;
    Widget face = SizedBox.fromSize(
      size: place.size,
      child: DStillPaint(painter: _JarPainter(mixPaintColor(p), glow: hint, low: used), outset: EdgeInsets.all(place.width * 0.12)),
    );
    if ((_jarWiggles[p] ?? 0) > 0) face = Wiggle(count: _jarWiggles[p]!, child: face);
    final jar = tid(
      'mixer.jar.${p.name}',
      Semantics(
        button: true,
        label: '${p.name} paint${_in.contains(p) ? ', in the bowl' : (hint ? ', glowing' : '')}',
        onTap: () => _tapJar(p),
        excludeSemantics: true,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) => _down(p, e, place.center),
          onPointerMove: _move,
          onPointerUp: (e) => _up(p, e),
          onPointerCancel: (e) => _up(p, e, cancelled: true),
          child: AnimatedScale(scale: lifted ? 1.1 : 1, duration: const Duration(milliseconds: 120), child: face),
        ),
      ),
    );
    return AnimatedBuilder(
      key: ValueKey(('jar', p)),
      animation: Listenable.merge([_pour, _hand]),
      child: jar,
      builder: (context, jar) {
        var at = place.center;
        var turn = 0.0;
        if (p == _held) {
          at = _hand.value;
        } else if (p == _pouring) {
          final pose = plan.pourPose(place);
          final k = _pour.value;
          final up = Curves.easeInOutCubic.transform((k / _kPours).clamp(0, 1)), back = Curves.easeInOutCubic.transform(((k - _kPoured) / (1 - _kPoured)).clamp(0, 1));
          at = back > 0 ? Offset.lerp(pose.at, place.center, back)! : Offset.lerp(_pourFrom ?? place.center, pose.at, up)!;
          turn = pose.turn * up * (1 - back);
        }
        final moved = Positioned.fromRect(rect: place, child: Transform.translate(offset: at - place.center, child: Transform.rotate(angle: turn, child: jar)));
        if (p != _pouring) return moved;
        return Positioned.fill(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _StreamPainter(plan, place, mixPaintColor(p), _pour.value, _fill.value)))),
              moved,
            ],
          ),
        );
      },
    );
  }
}

/// When a pouring jar starts to pour and when it's done, as a share of the
/// way there and back.
const double _kPours = 0.32, _kPoured = 0.74;

/// The rainbow's stripes, outside in.
final List<(String, Color)> _kBands = [
  for (final name in const ['red', 'orange', 'yellow', 'green', 'blue', 'purple']) (name, _crayon(name)),
];

/// Where everything stands: the rainbow up in the scene with the bowl under
/// it (inside it on a wide screen), the chameleon to the bowl's right, and the
/// shelf along the bottom, or on the right of a phone on its side.
@visibleForTesting
class MixerLayout {
  MixerLayout(this.size, EdgeInsets safe, {required double top, required int places}) {
    final room = Rect.fromLTRB(safe.left, safe.top + top, size.width - safe.right, size.height - safe.bottom);
    aside = size.width > size.height && room.height < 420;
    late final Rect scene;
    if (aside) {
      final pitch = math.min(room.width * 0.19, room.height * 0.48);
      final h = pitch * 0.92, w = h * 0.82;
      final block = Rect.fromLTRB(room.right - pitch * 2 - room.width * 0.02, room.top, room.right - room.width * 0.02, room.bottom);
      this.places = [
        for (var i = 0; i < places; i++)
          Rect.fromCenter(
            // Two rows of two; an odd one out sits in the middle.
            center: Offset(block.center.dx + (i == 2 && places == 3 ? 0 : (i.isEven ? -pitch / 2 : pitch / 2)), block.center.dy + (i < 2 ? -pitch / 2 : pitch / 2)),
            width: w,
            height: h,
          ),
      ];
      shelf = null;
      scene = Rect.fromLTRB(room.left, room.top, block.left, room.bottom - room.height * 0.03);
    } else {
      final pitch = math.min(room.width * 0.24, room.height * 0.2);
      final h = pitch * 0.96, w = h * 0.82;
      final board = pitch * 0.14, y = room.bottom - board * 1.6 - h / 2;
      this.places = [for (var i = 0; i < places; i++) Rect.fromCenter(center: Offset(room.center.dx + (i - (places - 1) / 2) * pitch, y), width: w, height: h)];
      shelf = Rect.fromCenter(center: Offset(room.center.dx, y + h / 2 + board / 2), width: math.min(pitch * 4.3, room.width * 0.98), height: board);
      scene = Rect.fromLTRB(room.left, room.top, room.right, y - h / 2 - room.height * 0.02);
    }
    final tall = scene.height > scene.width;
    radius = math.min(scene.width * 0.435, scene.height * (tall ? 0.46 : 0.62));
    final bowlW = tall ? math.min(scene.width * 0.56, (scene.height - radius * 1.2) * 0.95 / _kBowl) : radius * 1.04;
    // On an upright screen the rainbow comes down toward the bowl.
    final spare = tall ? math.max(0.0, scene.height - radius * 1.2 - bowlW * _kBowl) : 0.0;
    final foot = Offset(scene.center.dx, scene.top + radius * 1.03 + spare * 0.4);
    rainbow = Rect.fromLTRB(foot.dx - radius * 1.12, foot.dy - radius, foot.dx + radius * 1.12, foot.dy + radius * 0.2);
    ground = foot.dy + radius * 0.05;
    if (tall) {
      final buddyW = math.min(scene.width * 0.36, bowlW * 0.72);
      final left = scene.center.dx - (bowlW + buddyW) / 2;
      bowl = Rect.fromLTWH(left, scene.bottom - bowlW * _kBowl, bowlW, bowlW * _kBowl);
      buddy = Rect.fromLTWH(bowl.right - buddyW * 0.02, scene.bottom - buddyW * _kBuddy, buddyW, buddyW * _kBuddy);
    } else {
      bowl = Rect.fromLTWH(scene.center.dx - bowlW / 2, scene.bottom - bowlW * _kBowl, bowlW, bowlW * _kBowl);
      // Beside the rainbow if there's room, else in front of its foot.
      final beside = scene.right - foot.dx - radius * 1.14;
      final buddyW = beside > radius * 0.5 ? math.min(beside * 0.96, radius * 0.8) : radius * 0.56;
      buddy = Rect.fromLTWH(beside > radius * 0.5 ? foot.dx + radius * 1.14 : bowl.right + radius * 0.02, scene.bottom - buddyW * _kBuddy, buddyW, buddyW * _kBuddy);
    }
  }

  /// Heights over widths.
  static const double _kBowl = 0.74, _kBuddy = 0.78;

  final Size size;

  /// The shelf's places are on the right, two by two.
  late final bool aside;

  /// A jar's or a guess's place, left to right.
  late final List<Rect> places;
  late final Rect? shelf;
  late final Rect rainbow, bowl, buddy;

  /// The rainbow's outer edge.
  late final double radius;

  /// Where the meadow starts.
  late final double ground;

  /// The middle of the rainbow's foot.
  Offset get foot => Offset(rainbow.center.dx, rainbow.top + radius);

  /// The jar from [place], tipped over the bowl: on its own side of it.
  ({Offset at, double turn, Offset mouth}) pourPose(Rect place) {
    final side = place.center.dx <= bowl.center.dx + 1 && !aside ? 1.0 : -1.0;
    const turn = 2.0;
    final mouth = Offset(bowl.center.dx - side * bowl.width * 0.1, bowl.top - bowl.height * 0.1);
    final reach = place.height * 0.46;
    return (at: mouth - Offset(side * reach * math.sin(turn), -reach * math.cos(turn)), turn: side * turn, mouth: mouth);
  }

  @override
  bool operator ==(Object other) => other is MixerLayout && other.size == size && other.rainbow == rainbow && other.bowl == bowl && other.shelf == shelf;

  @override
  int get hashCode => Object.hash(size, rainbow, bowl, shelf);
}

/// Sky, hills and the shelf.
class _MeadowPainter extends CustomPainter {
  const _MeadowPainter(this.plan);
  final MixerLayout plan;

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas.drawRect(box, Paint()..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFFD9E8FF), Color(0xFFFBF6FF)]).createShader(box));
    void hill(double left, double top, double right, Color color) => canvas.drawPath(
          Path()
            ..moveTo(0, left)
            ..quadraticBezierTo(size.width / 2, top, size.width, right)
            ..lineTo(size.width, size.height)
            ..lineTo(0, size.height)
            ..close(),
          Paint()..color = color,
        );
    final g = plan.ground, below = size.height - g;
    hill(g + below * 0.06, g - below * 0.1, g + below * 0.12, const Color(0xFFD6F0B8));
    hill(g + below * 0.4, g + below * 0.22, g + below * 0.3, const Color(0xFFC1E59A));
    if (plan.shelf case final shelf?) {
      final wood = RRect.fromRectAndRadius(shelf, Radius.circular(shelf.height * 0.5));
      canvas
        ..drawRRect(wood.shift(Offset(0, shelf.height * 0.35)), Paint()..color = const Color(0x22000000))
        ..drawRRect(wood, Paint()..color = const Color(0xFFD9A066))
        ..drawRRect(
          wood,
          Paint()
            ..color = const Color(0xFFB07A45)
            ..style = PaintingStyle.stroke
            ..strokeWidth = shelf.height * 0.14,
        );
    }
    // The ground they stand on.
    for (final r in [plan.bowl, plan.buddy]) {
      canvas.drawOval(Rect.fromCenter(center: Offset(r.center.dx, r.bottom - r.height * 0.01), width: r.width * 0.8, height: r.height * 0.12), Paint()..color = const Color(0x1F2B2440));
    }
  }

  @override
  bool shouldRepaint(_MeadowPainter old) => old.plan != plan;
}

/// A stripe's width and the radius of its middle, for a rainbow of [radius].
double _bandWidth(double radius) => radius * 0.07;
double _bandRadius(double radius, int i) => radius - _bandWidth(radius) * (i + 0.5);

/// Paints a cloud [w] wide around [c]: circles on a flat foot, a size up in
/// the edge's color first.
void _cloud(Canvas canvas, Offset c, double w, Color color, Color edge) {
  void puffs(double grow, Color color) {
    final paint = Paint()..color = color;
    for (final (x, y, r) in const [(-0.3, 0.02, 0.17), (-0.1, -0.1, 0.22), (0.14, -0.06, 0.2), (0.32, 0.03, 0.15)]) {
      canvas.drawCircle(c + Offset(x * w, y * w), r * w + grow, paint);
    }
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(c.dx - 0.47 * w, c.dy, c.dx + 0.47 * w, c.dy + 0.19 * w).inflate(grow), Radius.circular(0.1 * w + grow)), paint);
  }

  puffs(w * 0.022, edge);
  puffs(0, color);
}

Offset _cloudAt(double radius, MixColor c) => Offset((c == MixColor.pink ? -1 : 1) * radius * 0.79, radius * 0.03);

void _clouds(Canvas canvas, Offset foot, double radius, int made, MixColor? ghost) {
  for (final m in kMixClouds) {
    final color = mixColor(m), has = made & (1 << m.index) != 0;
    final fill = has ? color : (m == ghost ? Color.lerp(Colors.white, color, 0.36)! : Colors.white);
    _cloud(canvas, foot + _cloudAt(radius, m), radius * 0.62, fill, has ? _edge(color) : const Color(0xFFC9D2E6));
  }
}

/// The rainbow and the clouds at its feet: what's in [made] in color, the
/// rest white, the one asked for ([ghost]) in a hint of its color. [wave]
/// ripples the stripes once it's whole.
class _RainbowPainter extends CustomPainter {
  _RainbowPainter(this.radius, this.made, this.ghost, {this.wave}) : super(repaint: wave);
  final double radius;
  final int made;
  final MixColor? ghost;
  final Animation<double>? wave;

  bool _has(MixColor c) => made & (1 << c.index) != 0;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, radius);
    final b = _bandWidth(radius);
    void arc(double r, double width, Color color) => canvas.drawArc(
          Rect.fromCircle(center: c, radius: r),
          math.pi,
          math.pi,
          false,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = width,
        );
    // One white rainbow under the stripes: the missing ones show it.
    arc(radius - b * 3, b * 6 + radius * 0.03, Colors.white);
    for (final (i, (name, color)) in _kBands.indexed) {
      final mix = kMixStripes.where((m) => m.name == name).firstOrNull;
      final bump = wave == null ? 0.0 : math.sin(((wave!.value - 0.08 - 0.13 * i) / 0.2).clamp(0.0, 1.0) * math.pi);
      final r = _bandRadius(radius, i);
      if (mix == null || _has(mix)) {
        arc(r, b * (1.02 + 0.5 * bump), color);
      } else if (mix == ghost) {
        arc(r, b * 0.86, Color.lerp(Colors.white, color, 0.36)!);
      } else {
        // Two fine lines: a stripe that's waiting.
        arc(r - b * 0.46, b * 0.06, const Color(0xFFD5D0E6));
        arc(r + b * 0.46, b * 0.06, const Color(0xFFD5D0E6));
      }
    }
    _clouds(canvas, c, radius, made, ghost);
  }

  @override
  bool shouldRepaint(_RainbowPainter old) => old.radius != radius || old.made != made || old.ghost != ghost || old.wave != wave;
}

/// The bowl's color on its way into the picture: a drop flies to the stripe's
/// foot and runs along it, or into its cloud.
class _StripePainter extends CustomPainter {
  _StripePainter(this.plan, this.color, this.made, this.t) : super(repaint: t);
  final MixerLayout plan;
  final MixColor color;
  final int made;
  final Animation<double> t;

  @override
  void paint(Canvas canvas, Size size) {
    const flight = 0.32;
    final paint = mixColor(color), radius = plan.radius;
    final stripe = _kBands.indexWhere((b) => b.$1 == color.name);
    final cloud = kMixClouds.contains(color);
    final to = plan.foot + (cloud ? _cloudAt(radius, color) : Offset(-_bandRadius(radius, stripe), 0));
    final from = Offset(plan.bowl.center.dx, plan.bowl.top);
    if (t.value < flight) {
      final k = Curves.easeInOut.transform(t.value / flight);
      final top = Offset((from.dx + to.dx) / 2, math.min(from.dy, to.dy) - radius * 0.35);
      final at = Offset.lerp(Offset.lerp(from, top, k), Offset.lerp(top, to, k), k)!;
      canvas
        ..drawCircle(at, radius * 0.065, Paint()..color = _edge(paint))
        ..drawCircle(at, radius * 0.055, Paint()..color = paint);
      return;
    }
    final k = Curves.easeInOut.transform((t.value - flight) / (1 - flight));
    if (cloud) {
      _cloud(canvas, to, radius * 0.62 * (1 + 0.12 * math.sin(k * math.pi)), Color.lerp(Colors.white, paint, k)!, Color.lerp(const Color(0xFFC9D2E6), _edge(paint), k)!);
      return;
    }
    final b = _bandWidth(radius);
    canvas.drawArc(
      Rect.fromCircle(center: plan.foot, radius: _bandRadius(radius, stripe)),
      math.pi,
      math.pi * k,
      false,
      Paint()
        ..color = paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = b * 1.02,
    );
    final end = math.pi * (1 + k);
    if (k < 1) canvas.drawCircle(plan.foot + Offset(math.cos(end), math.sin(end)) * _bandRadius(radius, stripe), b * 0.8, Paint()..color = paint);
    // The clouds stand in front of the stripe's ends.
    _clouds(canvas, plan.foot, radius, made, null);
  }

  @override
  bool shouldRepaint(_StripePainter old) => old.plan != plan || old.color != color || old.made != made;
}

/// The glass bowl: the first paint lies at the bottom, the second on top, and
/// the spoon swirls them into what they make.
class _BowlPainter extends CustomPainter {
  _BowlPainter(this.first, this.second, this.result, {required this.fill, required this.mix}) : super(repaint: Listenable.merge([fill, mix]));
  final Color? first, second, result;

  /// How full it is, and how far the spoon has mixed it.
  final Animation<double> fill, mix;

  static Path _glass(Size s) => Path()
    ..moveTo(s.width * 0.04, s.height * 0.08)
    ..cubicTo(s.width * 0.05, s.height * 0.66, s.width * 0.2, s.height * 0.97, s.width * 0.4, s.height * 0.97)
    ..lineTo(s.width * 0.6, s.height * 0.97)
    ..cubicTo(s.width * 0.8, s.height * 0.97, s.width * 0.95, s.height * 0.66, s.width * 0.96, s.height * 0.08)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final glass = _glass(size);
    final k = mix.value;
    canvas.drawPath(glass, Paint()..color = const Color(0x99FFFFFF));

    // The spoon stands in the bowl, and goes round while it mixes.
    final stir = k > 0 && k < 1 ? math.sin(k * math.pi * 8) * 0.3 * math.sin(k * math.pi) : 0.0;
    canvas
      ..save()
      ..translate(w * (0.52 + stir * 0.5), h * 0.82)
      ..rotate(0.42 + stir * 0.7)
      ..drawLine(Offset.zero, Offset(0, -h * 1.02), Paint()
        ..color = const Color(0xFFB07A45)
        ..strokeWidth = w * 0.052
        ..strokeCap = StrokeCap.round)
      ..drawLine(Offset.zero, Offset(0, -h * 1.02), Paint()
        ..color = const Color(0xFFDDA96E)
        ..strokeWidth = w * 0.034
        ..strokeCap = StrokeCap.round)
      ..drawOval(Rect.fromCenter(center: Offset(0, h * 0.02), width: w * 0.13, height: h * 0.2), Paint()..color = const Color(0xFFDDA96E))
      ..restore();

    if (first != null && fill.value > 0.01) {
      double level(double f) => h * (0.97 - 0.7 * f);
      final top = level(fill.value), seam = second == null ? top : level(math.min(fill.value, 0.5));
      final blend = result == null ? 0.0 : Curves.easeIn.transform(((k - 0.25) / 0.75).clamp(0, 1));
      final low = Color.lerp(first, result ?? first, blend)!, high = Color.lerp(second ?? first, result ?? second ?? first, blend)!;
      canvas
        ..save()
        ..clipPath(glass)
        ..drawRect(Rect.fromLTRB(0, second == null ? top : top + h * 0.01, w, h), Paint()..color = low);
      if (second != null) {
        // The seam between them swells into waves as the spoon goes round.
        final sway = (top - level(0)).abs() * 0.42 * math.sin((k * 1.6).clamp(0, 1) * math.pi / 2);
        final path = Path()..moveTo(0, top);
        const steps = 48;
        for (var i = 0; i <= steps; i++) {
          final x = i / steps;
          path.lineTo(x * w, (seam + sway * (0.65 * math.sin(x * math.pi * 3.4 + k * math.pi * 6) + 0.35 * math.sin(x * math.pi * 6 - k * math.pi * 5))).clamp(top, h));
        }
        path
          ..lineTo(w, top)
          ..close();
        canvas.drawPath(path, Paint()..color = high);
      }
      canvas
        ..drawRect(Rect.fromLTWH(0, top, w, h * 0.035), Paint()..color = Color.lerp(high, Colors.white, 0.4)!)
        ..restore();
    }

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas
      ..drawPath(glass, line
        ..color = const Color(0xFF8FA9C4)
        ..strokeWidth = w * 0.022)
      ..drawLine(Offset(w * 0.02, h * 0.08), Offset(w * 0.98, h * 0.08), line
        ..color = const Color(0xFF8FA9C4)
        ..strokeWidth = w * 0.05)
      ..drawLine(Offset(w * 0.02, h * 0.08), Offset(w * 0.98, h * 0.08), line
        ..color = const Color(0xFFE8F1FA)
        ..strokeWidth = w * 0.024)
      // A shine on the glass.
      ..drawPath(
        Path()
          ..moveTo(w * 0.13, h * 0.26)
          ..quadraticBezierTo(w * 0.15, h * 0.52, w * 0.25, h * 0.72),
        line
          ..color = const Color(0xB3FFFFFF)
          ..strokeWidth = w * 0.03,
      );
  }

  @override
  bool shouldRepaint(_BowlPainter old) => old.first != first || old.second != second || old.result != result;
}

/// The paint falling from a tipped jar into the bowl.
class _StreamPainter extends CustomPainter {
  const _StreamPainter(this.plan, this.place, this.color, this.t, this.fill);
  final MixerLayout plan;
  final Rect place;
  final Color color;
  final double t, fill;

  @override
  void paint(Canvas canvas, Size size) {
    if (t < _kPours || t > _kPoured) return;
    final k = (t - _kPours) / (_kPoured - _kPours);
    final mouth = plan.pourPose(place).mouth;
    final end = plan.bowl.top + plan.bowl.height * (0.97 - 0.7 * fill);
    // It runs down, and at the end lets go of the jar.
    final from = mouth.dy + (end - mouth.dy) * ((k - 0.8) / 0.2).clamp(0, 1), to = mouth.dy + (end - mouth.dy) * (k / 0.2).clamp(0, 1);
    if (to <= from) return;
    final w = place.width * 0.2;
    canvas
      ..drawLine(Offset(mouth.dx, from), Offset(mouth.dx, to), Paint()
        ..color = _edge(color)
        ..strokeWidth = w * 1.25
        ..strokeCap = StrokeCap.round)
      ..drawLine(Offset(mouth.dx, from), Offset(mouth.dx, to), Paint()
        ..color = color
        ..strokeWidth = w
        ..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(_StreamPainter old) => old.t != t || old.fill != fill || old.color != color || old.plan != plan || old.place != place;
}

/// A jar of paint with a face. [low] when some of it is in the bowl.
class _JarPainter extends CustomPainter {
  const _JarPainter(this.color, {this.glow = false, this.low = false});
  final Color color;
  final bool glow, low;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final body = RRect.fromRectAndRadius(Rect.fromLTRB(w * 0.05, h * 0.17, w * 0.95, h * 0.985), Radius.circular(w * 0.2));
    final neck = RRect.fromRectAndRadius(Rect.fromLTRB(w * 0.16, h * 0.03, w * 0.84, h * 0.2), Radius.circular(w * 0.07));
    final edge = _edge(color);
    if (glow) {
      canvas
        ..drawRRect(body.inflate(w * 0.1), Paint()..color = const Color(0x88FFD54F))
        ..drawRRect(neck.inflate(w * 0.1), Paint()..color = const Color(0x88FFD54F))
        ..drawRRect(body.inflate(w * 0.05), Paint()..color = _kHint)
        ..drawRRect(neck.inflate(w * 0.05), Paint()..color = _kHint);
    }
    final line = Paint()
      ..color = edge
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.045;
    canvas
      ..drawRRect(neck, Paint()..color = const Color(0xFFF1F5FA))
      ..drawRRect(neck, line)
      ..drawRRect(body, Paint()..color = const Color(0xFFF1F5FA))
      ..save()
      ..clipRRect(body)
      ..drawRect(Rect.fromLTRB(0, h * (low ? 0.52 : 0.25), w, h), Paint()..color = color)
      ..restore()
      ..drawRRect(body, line)
      ..drawLine(Offset(w * 0.18, h * 0.36), Offset(w * 0.18, h * 0.62), Paint()
        ..color = const Color(0x99FFFFFF)
        ..strokeWidth = w * 0.06
        ..strokeCap = StrokeCap.round);
    final ink = Paint()..color = _kInk;
    for (final x in const [0.36, 0.64]) {
      canvas
        ..drawCircle(Offset(w * x, h * 0.6), w * 0.062, ink)
        ..drawCircle(Offset(w * (x + 0.018), h * 0.587), w * 0.02, Paint()..color = Colors.white);
    }
    canvas.drawArc(
      Rect.fromCenter(center: Offset(w * 0.5, h * 0.66), width: w * 0.24, height: h * 0.14),
      0.25,
      math.pi - 0.5,
      false,
      Paint()
        ..color = _kInk
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * 0.04
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_JarPainter old) => old.color != color || old.glow != glow || old.low != low;
}

/// A splat of paint: a guess.
class _SplatPainter extends CustomPainter {
  const _SplatPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide, c = size.center(Offset.zero);
    void splat(double grow, Color color) {
      final paint = Paint()..color = color;
      canvas.drawCircle(c, s * 0.3 + grow, paint);
      for (final (turn, far, r) in const [(0.2, 0.3, 0.11), (1.1, 0.33, 0.09), (1.9, 0.29, 0.12), (2.9, 0.34, 0.08), (3.7, 0.3, 0.12), (4.6, 0.35, 0.09), (5.4, 0.3, 0.11)]) {
        canvas.drawCircle(c + Offset(math.cos(turn), math.sin(turn)) * far * s, r * s + grow, paint);
      }
      // Two drops that flew off.
      canvas
        ..drawCircle(c + Offset(s * 0.4, -s * 0.36), s * 0.055 + grow, paint)
        ..drawCircle(c + Offset(-s * 0.42, s * 0.34), s * 0.04 + grow, paint);
    }

    splat(s * 0.025, _edge(color));
    splat(0, color);
    canvas.drawOval(Rect.fromCenter(center: c + Offset(-s * 0.1, -s * 0.12), width: s * 0.17, height: s * 0.1), Paint()..color = const Color(0x99FFFFFF));
  }

  @override
  bool shouldRepaint(_SplatPainter old) => old.color != color;
}

/// The round as a sum of paint dots: this and this make that. A dot that
/// isn't known yet is a dashed ring.
class _SumPainter extends CustomPainter {
  const _SumPainter(this.a, this.b, this.sum);
  final Color? a, b, sum;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height, r = h * 0.42;
    final ink = Paint()
      ..color = _kInk
      ..strokeWidth = h * 0.11
      ..strokeCap = StrokeCap.round;
    void dot(double x, Color? color) {
      final c = Offset(x * size.width, h / 2);
      final ring = Paint()
        ..color = color == null ? const Color(0xFFA99CCB) : _edge(color)
        ..style = PaintingStyle.stroke
        ..strokeWidth = h * 0.08;
      if (color != null) {
        canvas
          ..drawCircle(c, r, Paint()..color = color)
          ..drawCircle(c, r, ring);
        return;
      }
      // Dashes: a full ring would look like white paint.
      for (var i = 0; i < 8; i++) {
        canvas.drawArc(Rect.fromCircle(center: c, radius: r), i * math.pi / 4, math.pi / 7, false, ring);
      }
    }

    dot(0.1, a);
    dot(0.5, b);
    dot(0.9, sum);
    final d = h * 0.15;
    final plus = Offset(size.width * 0.3, h / 2), equals = Offset(size.width * 0.7, h / 2);
    canvas
      ..drawLine(plus - Offset(d, 0), plus + Offset(d, 0), ink)
      ..drawLine(plus - Offset(0, d), plus + Offset(0, d), ink)
      ..drawLine(equals + Offset(-d, -d * 0.65), equals + Offset(d, -d * 0.65), ink)
      ..drawLine(equals + Offset(-d, d * 0.65), equals + Offset(d, d * 0.65), ink);
  }

  @override
  bool shouldRepaint(_SumPainter old) => old.a != a || old.b != b || old.sum != sum;
}

/// A chameleon in [skin], looking left at the bowl, its tail curled.
class _ChameleonPainter extends CustomPainter {
  const _ChameleonPainter(this.skin);
  final Color skin;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 100, size.height / 78);
    final edge = Color.lerp(skin, _kInk, 0.34)!, light = Color.lerp(skin, Colors.white, 0.45)!, dark = Color.lerp(skin, _kInk, 0.16)!;
    Paint stroke(Color c, double w) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // The tail: out from the back and round into a curl.
    final tail = Path()..moveTo(66, 50);
    tail.quadraticBezierTo(72, 59, 82, 57);
    for (var i = 0; i <= 40; i++) {
      final a = math.pi / 2 - i / 40 * math.pi * 3.1, r = 15.5 - i * 0.29;
      tail.lineTo(82 + math.cos(a) * r, 41.5 + math.sin(a) * r);
    }
    canvas
      ..drawPath(tail, stroke(edge, 7))
      ..drawPath(tail, stroke(skin, 4.4));

    // Legs, the far pair darker.
    for (final (x, foot, color) in [(40.0, 36.0, dark), (62.0, 65.0, dark), (32.0, 28.0, skin), (55.0, 57.0, skin)]) {
      final leg = Path()
        ..moveTo(x, 56)
        ..lineTo(foot, 72)
        ..lineTo(foot - 5, 73);
      canvas
        ..drawPath(leg, stroke(edge, 9))
        ..drawPath(leg, stroke(color, 6));
    }

    // The crest, the body and the head in one outline.
    final body = Path()
      ..moveTo(7, 40)
      ..cubicTo(6, 28, 16, 16, 30, 15)
      ..cubicTo(35, 10, 42, 8, 46, 9)
      ..cubicTo(45, 15, 46, 19, 49, 23)
      ..cubicTo(64, 21, 77, 34, 74, 50)
      ..cubicTo(70, 63, 48, 66, 34, 61)
      ..cubicTo(26, 57, 25, 53, 22, 50)
      ..cubicTo(14, 50, 8, 46, 7, 40)
      ..close();
    canvas
      ..drawPath(body, stroke(edge, 4))
      ..drawPath(body, Paint()..color = skin)
      ..drawOval(const Rect.fromLTRB(33, 48, 64, 61), Paint()..color = light);
    for (final (x, y, r) in const [(53.0, 31.0, 3.2), (63.0, 37.0, 2.6), (54.0, 41.0, 2.4), (65.0, 46.0, 2.0)]) {
      canvas.drawCircle(Offset(x, y), r, Paint()..color = dark);
    }

    // The eye on its turret, looking at the bowl, a smile and a cheek.
    canvas
      ..drawCircle(const Offset(25, 30), 9.5, Paint()..color = edge)
      ..drawCircle(const Offset(25, 30), 8, Paint()..color = light)
      ..drawCircle(const Offset(24, 30), 5.6, Paint()..color = Colors.white)
      ..drawCircle(const Offset(22.4, 30.6), 3.5, Paint()..color = _kInk)
      ..drawCircle(const Offset(23.4, 29.2), 1.1, Paint()..color = Colors.white)
      ..drawPath(
        Path()
          ..moveTo(9, 40.5)
          ..quadraticBezierTo(17, 47, 27, 42.5),
        stroke(_kInk, 1.9),
      )
      ..drawCircle(const Offset(32, 42), 2.8, Paint()..color = const Color(0x66FF6F91))
      ..restore();
  }

  @override
  bool shouldRepaint(_ChameleonPainter old) => old.skin != skin;
}
