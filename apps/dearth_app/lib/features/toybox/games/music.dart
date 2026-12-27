import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/sound.dart';
import '../game_host.dart';
import 'game_widgets.dart';

/// The eight bars' colors: a rainbow, low to high.
const List<Color> kBarColors = [
  Color(0xFFE94B4B), Color(0xFFF28C38), Color(0xFFF5C334), Color(0xFF6CC04A), //
  Color(0xFF2EB8A6), Color(0xFF3D8FE0), Color(0xFF6A5ACD), Color(0xFFB25FD6),
];

const List<String> _noteNames = ['C', 'D', 'E', 'G', 'A', 'high C', 'high D', 'high E'];

/// Xylophone & Drums (SPEC FR-TOY-02, Appendix B: music and rhythm). Eight
/// pentatonic bars (anything sounds good) and four drums, sounding on the
/// finger going down, not up: instruments can't wait. The parrot starts
/// "echo me": the toy plays a little tune, then it's her turn; after two
/// slips, or a long pause, the bar that comes next lights up. The sheep and
/// the cow are songs she knows: each next bar lights, and she plays along.
class MusicGame extends StatefulWidget {
  const MusicGame(this.c, {super.key});
  final GameController c;

  @override
  State<MusicGame> createState() => MusicGameState();
}

enum _Echo { off, listening, yourTurn }

@visibleForTesting
class MusicGameState extends State<MusicGame> {
  /// Rings per bar: each bar listens to its own, so a hit redraws one bar,
  /// not the whole toy (a toddler drums with several fingers).
  final _lit = [for (var i = 0; i < kXylophoneMidi.length; i++) ValueNotifier<int>(0)];

  /// The bar to play next, lit: one at most.
  final _next = [for (var i = 0; i < kXylophoneMidi.length; i++) ValueNotifier<bool>(false)];
  _Echo _echo = _Echo.off;
  List<int> _tune = const [];
  int _played = 0, _slips = 0;

  /// The bar she just got right: hit again, it rings and is no slip.
  int? _justPlayed;

  /// The song she follows, and how many of its notes she has played.
  BarSong? _song;
  final _at = ValueNotifier<int>(0);
  Timer? _player, _hello, _idle;

  /// The tune to echo, for tests.
  @visibleForTesting
  List<int> get debugTune => _tune;

  /// The bar lit as the next one, for tests.
  @visibleForTesting
  int? get debugNext => switch (_next.indexWhere((n) => n.value)) { -1 => null, final i => i };

  @override
  void initState() {
    super.initState();
    _hello = Timer(const Duration(milliseconds: 600), () => widget.c.say(VoiceLine.musicStart));
  }

  @override
  void dispose() {
    _player?.cancel();
    _hello?.cancel();
    _idle?.cancel();
    for (final n in [..._lit, ..._next, _at]) {
      n.dispose();
    }
    super.dispose();
  }

  void _ring(int bar) {
    widget.c.sound(Sfx.xylophone, rate: math.pow(2, (kXylophoneMidi[bar] - kXylophoneBaseMidi) / 12).toDouble());
    _lit[bar].value++;
  }

  /// Lights [bar] as the one to play next, or none.
  void _light(int? bar) {
    for (final (i, n) in _next.indexed) {
      n.value = i == bar;
    }
  }

  /// A long pause in a tune: what to do, twice at most, with the next bar lit
  /// (a pause isn't a slip).
  void _armIdle() {
    _idle?.cancel();
    if (_song == null && _echo != _Echo.yourTurn) return;
    _idle = Timer(const Duration(seconds: 10), () {
      if (!mounted || !widget.c.remindAgain()) return;
      if (_song == null) _light(_tune[_played]);
      widget.c.say(_song == null ? VoiceLine.musicTurn : VoiceLine.musicLights);
      _armIdle();
    });
  }

  void _hit(int bar) {
    _hello?.cancel();
    // The parrot is playing: the bar dips without a sound, so the touch
    // still answers but the tune stays clear.
    if (_echo == _Echo.listening) {
      _lit[bar].value++;
      return;
    }
    _ring(bar);
    _armIdle();
    final song = _song;
    if (song != null) {
      _follow(song, bar);
    } else if (_echo == _Echo.yourTurn) {
      _echoed(bar);
    }
  }

  void _echoed(int bar) {
    if (bar == _tune[_played]) {
      _justPlayed = bar;
      if (++_played == _tune.length) {
        final level = math.max(2, widget.c.level);
        _idle?.cancel();
        _light(null);
        setState(() => _echo = _Echo.off);
        widget.c.say(VoiceLine.musicYes);
        unawaited(widget.c.finishRound(resultFor(_slips, allowed: 1), emoji: '🦜', level: level));
      } else {
        _light(_slips >= 2 ? _tune[_played] : null);
      }
    } else if (bar != _justPlayed) {
      // Not that one: a gentle "uh-uh". The first time, the tune again; after
      // that she goes on from where she is, with the next bar lit.
      _slips++;
      widget.c.cue();
      if (_slips < 2) {
        _play(after: const Duration(milliseconds: 900));
      } else {
        _light(_tune[_played]);
      }
    }
  }

  /// A song's note, if [bar] is the lit one; any other bar just rings.
  void _follow(BarSong song, int bar) {
    if (bar != song.bars[_at.value]) return;
    if (++_at.value < song.bars.length) {
      _light(song.bars[_at.value]);
      return;
    }
    _endTune();
    widget.c.say(VoiceLine.musicYes);
    // Played along, not known by heart: it doesn't move the parrot's ladder.
    unawaited(widget.c.finishRound(GameResult.played, emoji: song.emoji));
  }

  /// Back to free play.
  void _endTune() {
    _player?.cancel();
    _idle?.cancel();
    _light(null);
    setState(() {
      _echo = _Echo.off;
      _song = null;
    });
  }

  /// Starts [song]; its button again stops it.
  void _startSong(BarSong song) {
    _hello?.cancel();
    final stop = _song == song;
    _endTune();
    if (stop) return;
    setState(() => _song = song);
    _at.value = 0;
    _light(song.bars.first);
    widget.c.say(VoiceLine.musicLights);
    _armIdle();
  }

  void _startEcho() {
    _hello?.cancel();
    _endTune();
    final level = math.max(2, widget.c.level);
    _tune = echoPattern(level, widget.c.random);
    _slips = 0;
    // What to do first, then the tune once that's said.
    widget.c.say(VoiceLine.musicEcho);
    _play(after: afterVoice(VoiceLine.musicEcho, atLeast: const Duration(milliseconds: 400)));
  }

  /// Plays the tune, lighting each bar, then hands over.
  void _play({Duration after = const Duration(milliseconds: 400)}) {
    _player?.cancel();
    _played = 0;
    _justPlayed = null;
    _idle?.cancel();
    _light(null);
    setState(() => _echo = _Echo.listening);
    var i = -1;
    _player = Timer(after, () {
      void next() {
        i++;
        if (!mounted) return;
        if (i < _tune.length) {
          _ring(_tune[i]);
          _player = Timer(const Duration(milliseconds: 520), next);
        } else {
          setState(() => _echo = _Echo.yourTurn);
          widget.c.say(VoiceLine.musicTurn);
          if (_slips >= 2) _light(_tune.first);
          _armIdle();
        }
      }

      next();
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Backdrop(
      top: const Color(0xFFFFF4DE),
      bottom: const Color(0xFFFFE2B8),
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(t.space.lg, 96 * t.scale, t.space.lg, t.space.lg),
          child: LayoutBuilder(builder: (context, box) {
            final wide = box.maxWidth > box.maxHeight * 0.9;
            final bars = _Xylophone(lit: _lit, next: _next, onHit: _hit, sideways: !wide);
            final drums = _Drums(onHit: (sfx) {
              _hello?.cancel();
              _armIdle();
              widget.c.sound(sfx);
            });
            return Column(
              children: [
                // Always tappable (a tap while the parrot plays does nothing):
                // a button that loses its handler changes semantics role, and
                // Flutter web rebuilds the node without its test id.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _SongButton(song: kBarSongs.first, playing: _song == kBarSongs.first, at: _at, onTap: () => _startSong(kBarSongs.first)),
                      SizedBox(width: t.space.lg),
                      _EchoButton(state: _echo, onTap: switch (_echo) { _Echo.off => _startEcho, _Echo.yourTurn => _play, _Echo.listening => () {} }),
                      SizedBox(width: t.space.lg),
                      _SongButton(song: kBarSongs.last, playing: _song == kBarSongs.last, at: _at, onTap: () => _startSong(kBarSongs.last)),
                    ],
                  ),
                ),
                SizedBox(height: t.space.md),
                Expanded(flex: 6, child: bars),
                SizedBox(height: t.space.lg),
                Expanded(flex: 3, child: drums),
              ],
            );
          }),
        ),
      ),
    );
  }
}

/// The parrot: "echo me" (the toy plays, she plays it back).
class _EchoButton extends StatelessWidget {
  const _EchoButton({required this.state, required this.onTap});
  final _Echo state;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final (emoji, label) = switch (state) {
      _Echo.off => ('🦜', 'Echo me'),
      _Echo.listening => ('👂', 'Listen…'),
      _Echo.yourTurn => ('👉', 'Your turn! (tap to hear it again)'),
    };
    return DPressable(
      id: 'music.echo',
      semanticLabel: label,
      excludeSemantics: true,
      onTap: onTap,
      borderRadius: t.radius.pill,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: t.space.lg, vertical: t.space.sm),
        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.85), borderRadius: t.radius.pill, boxShadow: t.elevation.e1),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            DEmoji(emoji, size: 40 * t.scale),
            if (state != _Echo.off) ...[
              SizedBox(width: t.space.sm),
              for (var i = 0; i < 3; i++) DEmoji(state == _Echo.listening ? '🎵' : '✨', size: 24 * t.scale),
            ],
          ],
        ),
      ),
    );
  }
}

/// A song she knows, as its animal; ringed in gold while she plays it.
class _SongButton extends StatelessWidget {
  const _SongButton({required this.song, required this.playing, required this.at, required this.onTap});
  final BarSong song;
  final bool playing;
  final ValueListenable<int> at;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return ValueListenableBuilder<int>(
      valueListenable: at,
      builder: (context, played, child) => DPressable(
        id: 'music.song.${song.id}',
        semanticLabel: playing ? '${song.title}: $played of ${song.bars.length}' : song.title,
        excludeSemantics: true,
        onTap: onTap,
        borderRadius: t.radius.pill,
        child: child!,
      ),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: t.space.md, vertical: t.space.sm),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.85),
          borderRadius: t.radius.pill,
          border: Border.all(color: playing ? const Color(0xFFFFB300) : const Color(0x00FFB300), width: 4 * t.scale),
          boxShadow: t.elevation.e1,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [DEmoji(song.emoji, size: 40 * t.scale), DEmoji('🎵', size: 24 * t.scale)]),
      ),
    );
  }
}

/// A finger down on any of [child] plays at once (and keeps playing with
/// several fingers); semantics taps play too.
class _Instant extends StatelessWidget {
  const _Instant({required this.id, required this.label, required this.onHit, required this.child});
  final String id;
  final String label;
  final VoidCallback onHit;
  final Widget child;

  @override
  Widget build(BuildContext context) => tid(
        id,
        Semantics(
          button: true,
          label: label,
          onTap: onHit,
          excludeSemantics: true,
          child: Listener(behavior: HitTestBehavior.opaque, onPointerDown: (_) => onHit(), child: child),
        ),
      );
}

class _Xylophone extends StatelessWidget {
  const _Xylophone({required this.lit, required this.next, required this.onHit, required this.sideways});
  final List<ValueNotifier<int>> lit;
  final List<ValueNotifier<bool>> next;
  final ValueChanged<int> onHit;

  /// Bars stacked top to bottom on a narrow screen.
  final bool sideways;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final n = kXylophoneMidi.length;
    return LayoutBuilder(builder: (context, box) {
      final gap = (sideways ? box.maxHeight : box.maxWidth) * 0.018;
      final thick = ((sideways ? box.maxHeight : box.maxWidth) - gap * (n - 1)) / n;
      final long = sideways ? box.maxWidth : box.maxHeight;
      final children = [
        for (var i = 0; i < n; i++)
          _Instant(
            id: 'music.bar.$i',
            label: _noteNames[i],
            onHit: () => onHit(i),
            child: RepaintBoundary(
              child: ValueListenableBuilder<int>(
                valueListenable: lit[i],
                builder: (context, hits, _) => ValueListenableBuilder<bool>(
                  valueListenable: next[i],
                  builder: (context, light, _) => _Bar(color: kBarColors[i], length: long * (1 - i * 0.055), thick: thick, sideways: sideways, hits: hits, light: light, radius: t.radius.s),
                ),
              ),
            ),
          ),
      ];
      return sideways
          ? Column(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: children)
          : Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: children);
    });
  }
}

/// One bar: dips and glows when it rings ([hits] counts rings); a gold edge and
/// a star while it's the one to play next.
class _Bar extends StatelessWidget {
  const _Bar({required this.color, required this.length, required this.thick, required this.sideways, required this.hits, required this.light, required this.radius});
  final Color color;
  final double length, thick, radius;
  final bool sideways;
  final int hits;

  /// Lit: the one to play next.
  final bool light;

  @override
  Widget build(BuildContext context) {
    final w = sideways ? length : thick, h = sideways ? thick : length;
    final pin = math.min(math.min(w, h) * 0.16, math.max(w, h) * 0.12);
    return TweenAnimationBuilder<double>(
      key: ValueKey(hits),
      tween: Tween(begin: hits == 0 ? 0 : 1, end: 0),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOut,
      builder: (context, glow, child) => Transform.translate(
        offset: sideways ? Offset(glow * 6, 0) : Offset(0, glow * 6),
        child: Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: Color.lerp(color, Colors.white, glow * 0.45),
            borderRadius: BorderRadius.circular(radius),
            border: light ? Border.all(color: const Color(0xFFFFFFFF), width: math.min(w, h) * 0.07) : null,
            // A flat shadow and a solid halo as it rings: an animated blur
            // is a full blur pass per frame on the wall display.
            boxShadow: [if (light) BoxShadow(color: const Color(0xFFFFB300), spreadRadius: math.min(w, h) * 0.08), BoxShadow(color: color.withValues(alpha: 0.35 * glow), spreadRadius: glow * 8), BoxShadow(color: Color.lerp(color, Colors.black, 0.25)!.withValues(alpha: 0.5), offset: const Offset(0, 4))],
          ),
          child: child,
        ),
      ),
      // The two pins that hold a bar to the frame.
      child: Flex(
        direction: sideways ? Axis.horizontal : Axis.vertical,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (var i = 0; i < 2; i++) ...[
            if (i == 1 && light)
              Flexible(
                child: Container(
                  width: math.min(w, h) * 0.6,
                  height: math.min(w, h) * 0.6,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                  child: DEmoji('⭐', size: math.min(w, h) * 0.42),
                ),
              ),
            Padding(
              // Short bars (a landscape phone) have room for both pins too.
              padding: EdgeInsets.all(math.min(math.min(w, h) * 0.28, math.max(w, h) * 0.12)),
              child: Container(width: pin, height: pin, decoration: const BoxDecoration(color: Color(0xCCFFFFFF), shape: BoxShape.circle)),
            ),
          ],
        ],
      ),
    );
  }
}

class _Drums extends StatelessWidget {
  const _Drums({required this.onHit});
  final ValueChanged<Sfx> onHit;

  static const _kit = [
    (Sfx.kick, 'Big drum', '🥁', Color(0xFFD9534F)),
    (Sfx.snare, 'Snare', '👏', Color(0xFF5B5BD6)),
    (Sfx.tom, 'Tom', '🛢️', Color(0xFF2EB8A6)),
    (Sfx.hat, 'Cymbal', '🔔', Color(0xFFE5B53D)),
  ];

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final d = math.min(box.maxHeight, box.maxWidth / _kit.length * 0.86);
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (final (sfx, name, emoji, color) in _kit)
            _Instant(
              id: 'music.drum.${sfx.name}',
              label: name,
              onHit: () => onHit(sfx),
              child: _Pad(diameter: sfx == Sfx.kick ? d : d * 0.86, emoji: emoji, color: color),
            ),
        ],
      );
    });
  }
}

/// A drum skin: a ring that flashes on a hit.
class _Pad extends StatefulWidget {
  const _Pad({required this.diameter, required this.emoji, required this.color});
  final double diameter;
  final String emoji;
  final Color color;

  @override
  State<_Pad> createState() => _PadState();
}

class _PadState extends State<_Pad> with SingleTickerProviderStateMixin {
  AnimationController? _hit;

  void _down() {
    // The controller starts on the first press; setState attaches its
    // AnimatedBuilder on that same first frame, so the very first tap shows
    // the flash (PERF: no controller per pad until touched).
    if (_hit == null) {
      final hit = AnimationController(vsync: this, duration: const Duration(milliseconds: 260));
      setState(() => _hit = hit);
    }
    _hit!.forward(from: 0);
  }

  @override
  void dispose() {
    _hit?.dispose();
    super.dispose();
  }

  Widget _skin(double k, bool animating, Widget child) => Transform.scale(
        scale: 1 - 0.06 * (animating ? k : 0),
        child: Container(
          width: widget.diameter,
          height: widget.diameter,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Color.lerp(Colors.white, widget.color, 0.25),
            border: Border.all(color: widget.color, width: widget.diameter * (0.07 + 0.05 * (animating ? k : 0))),
          ),
          alignment: Alignment.center,
          child: child,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final child = DEmoji(widget.emoji, size: widget.diameter * 0.42);
    final hit = _hit;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _down(),
      child: hit == null
          ? _skin(0, false, child)
          : AnimatedBuilder(
              animation: hit,
              builder: (context, child) => _skin(1 - Curves.easeOut.transform(hit.value), hit.isAnimating, child!),
              child: child,
            ),
    );
  }
}
