import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Lazy stand-ins for Flutter's per-item implicit animations (PERF-2,
/// SPEC §12.1). Each makes no controller until a value actually changes: at
/// rest it is a plain `Positioned`, `Transform` or `FadeTransition`, so a
/// board of cards/tiles mounts no tickers. Once used, the controller follows
/// the same timing and curve as the implicit widget it replaces.

/// A `Positioned` whose geometry animates from the first change (panel 1,
/// SPEC §12.1). At rest it is a plain `Positioned` with no ticker.
class DAnimatedPositioned extends StatefulWidget {
  const DAnimatedPositioned({
    super.key,
    required this.child,
    this.left,
    this.top,
    this.right,
    this.bottom,
    this.width,
    this.height,
    required this.duration,
    this.curve = Curves.linear,
  })  : assert(left == null || right == null || width == null),
        assert(top == null || bottom == null || height == null);

  final Widget child;
  final double? left, top, right, bottom, width, height;
  final Duration duration;
  final Curve curve;

  @override
  State<DAnimatedPositioned> createState() => _DAnimatedPositionedState();
}

typedef _Rect = ({double? left, double? top, double? right, double? bottom, double? width, double? height});

double? _lerpValue(double? a, double? b, double t) {
  if (a == null && b == null) return null;
  if (a == null) return b;
  if (b == null) return a;
  return a + (b - a) * t;
}

class _DAnimatedPositionedState extends _LazyImplicitState<DAnimatedPositioned, _Rect> {
  @override
  _Rect targetOf(DAnimatedPositioned w) => (left: w.left, top: w.top, right: w.right, bottom: w.bottom, width: w.width, height: w.height);

  @override
  _Rect lerpValue(_Rect from, _Rect to, double t) => (
        left: _lerpValue(from.left, to.left, t),
        top: _lerpValue(from.top, to.top, t),
        right: _lerpValue(from.right, to.right, t),
        bottom: _lerpValue(from.bottom, to.bottom, t),
        width: _lerpValue(from.width, to.width, t),
        height: _lerpValue(from.height, to.height, t),
      );

  @override
  Duration durationOf(DAnimatedPositioned w) => w.duration;

  @override
  Curve curveOf(DAnimatedPositioned w) => w.curve;

  @override
  Widget buildValue(BuildContext context, _Rect value) => Positioned(
        left: value.left,
        top: value.top,
        right: value.right,
        bottom: value.bottom,
        width: value.width,
        height: value.height,
        child: widget.child,
      );

  @override
  Widget build(BuildContext context) => buildValue(context, shown);
}

/// A `Transform.scale` whose scale animates from the first change; plain
/// `Transform` at rest.
class DAnimatedScale extends StatefulWidget {
  const DAnimatedScale({
    super.key,
    required this.scale,
    required this.duration,
    this.curve = Curves.linear,
    this.alignment = Alignment.center,
    required this.child,
  });

  final double scale;
  final Duration duration;
  final Curve curve;
  final Alignment alignment;
  final Widget child;

  @override
  State<DAnimatedScale> createState() => _DAnimatedScaleState();
}

class _DAnimatedScaleState extends _LazyImplicitState<DAnimatedScale, double> {
  @override
  double targetOf(DAnimatedScale w) => w.scale;

  @override
  double lerpValue(double from, double to, double t) => from + (to - from) * t;

  @override
  Duration durationOf(DAnimatedScale w) => w.duration;

  @override
  Curve curveOf(DAnimatedScale w) => w.curve;

  @override
  Widget buildValue(BuildContext context, double value) => Transform.scale(scale: value, alignment: widget.alignment, child: widget.child);

  @override
  Widget build(BuildContext context) => buildValue(context, shown);
}

/// A `Transform.rotate` whose turns animate from the first change; plain
/// `Transform` at rest.
class DAnimatedRotation extends StatefulWidget {
  const DAnimatedRotation({
    super.key,
    required this.turns,
    required this.duration,
    this.curve = Curves.linear,
    this.alignment = Alignment.center,
    required this.child,
  });

  final double turns;
  final Duration duration;
  final Curve curve;
  final Alignment alignment;
  final Widget child;

  @override
  State<DAnimatedRotation> createState() => _DAnimatedRotationState();
}

class _DAnimatedRotationState extends _LazyImplicitState<DAnimatedRotation, double> {
  @override
  double targetOf(DAnimatedRotation w) => w.turns;

  @override
  double lerpValue(double from, double to, double t) => from + (to - from) * t;

  @override
  Duration durationOf(DAnimatedRotation w) => w.duration;

  @override
  Curve curveOf(DAnimatedRotation w) => w.curve;

  @override
  Widget buildValue(BuildContext context, double value) =>
      Transform.rotate(angle: value * 2 * math.pi, alignment: widget.alignment, child: widget.child);

  @override
  Widget build(BuildContext context) => buildValue(context, shown);
}

/// A fade whose opacity animates from the first change; no opacity layer at
/// rest (0 or 1) and no controller until used.
class DAnimatedOpacity extends StatefulWidget {
  const DAnimatedOpacity({
    super.key,
    required this.opacity,
    required this.duration,
    this.curve = Curves.linear,
    required this.child,
  });

  final double opacity;
  final Duration duration;
  final Curve curve;
  final Widget child;

  @override
  State<DAnimatedOpacity> createState() => _DAnimatedOpacityState();
}

class _DAnimatedOpacityState extends _LazyImplicitState<DAnimatedOpacity, double> {
  @override
  double targetOf(DAnimatedOpacity w) => w.opacity;

  @override
  double lerpValue(double from, double to, double t) => from + (to - from) * t;

  @override
  Duration durationOf(DAnimatedOpacity w) => w.duration;

  @override
  Curve curveOf(DAnimatedOpacity w) => w.curve;

  @override
  Widget buildValue(BuildContext context, double value) => FadeTransition(opacity: AlwaysStoppedAnimation<double>(value), child: widget.child);

  @override
  Widget build(BuildContext context) => buildValue(context, shown);
}

/// The lazy stand-in for a `TweenAnimationBuilder<double>`: at rest it shows
/// the target with no controller; an initial `begin` different from `end`
/// animates when mounted (an entrance after interaction), and later target
/// changes animate from the current value.
class DTweenBuilder extends StatefulWidget {
  const DTweenBuilder({
    super.key,
    required this.tween,
    required this.duration,
    this.curve = Curves.linear,
    required this.builder,
    this.child,
    this.onEnd,
  });

  final Tween<double> tween;
  final Duration duration;
  final Curve curve;
  final Widget Function(BuildContext context, double value, Widget? child) builder;
  final Widget? child;
  final VoidCallback? onEnd;

  @override
  State<DTweenBuilder> createState() => _DTweenBuilderState();
}

class _DTweenBuilderState extends State<DTweenBuilder> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _curved;
  double? _from, _to;
  bool _animating = false;
  bool _startedMount = false;

  double get _target {
    final end = widget.tween.end;
    assert(end != null, 'DTweenBuilder.tween.end must be non-null');
    return end!;
  }

  double get _shown {
    if (!_animating) return _target;
    return _from! + (_to! - _from!) * _curved!.value;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_startedMount) return;
    _startedMount = true;
    final begin = widget.tween.begin;
    if (begin == null || begin == _target || widget.duration == Duration.zero) return;
    _animate(begin, _target, widget.duration, widget.curve);
  }

  @override
  void didUpdateWidget(DTweenBuilder old) {
    super.didUpdateWidget(old);
    final oldTarget = old.tween.end;
    final newTarget = widget.tween.end;
    assert(newTarget != null, 'DTweenBuilder.tween.end must be non-null');
    if (newTarget == oldTarget) return;
    final current = _animating ? _from! + (_to! - _from!) * _curved!.value : oldTarget;
    if (widget.duration == Duration.zero) {
      _controller?.stop();
      _animating = false;
      _from = _to = null;
      return;
    }
    _animate(current!, newTarget!, widget.duration, widget.curve);
  }

  void _animate(double from, double to, Duration duration, Curve curve) {
    if (from == to) {
      _controller?.stop();
      _animating = false;
      _from = _to = null;
      return;
    }
    final c = _controller ??= AnimationController(vsync: this)
      ..addListener(_tick)
      ..addStatusListener(_status);
    if (_curved == null || _curved!.curve != curve) {
      _curved?.dispose();
      _curved = CurvedAnimation(parent: c, curve: curve);
    }
    _from = from;
    _to = to;
    _animating = true;
    c
      ..duration = duration
      ..forward(from: 0);
  }

  void _tick() => setState(() {});

  void _status(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    setState(() {
      _animating = false;
      _from = _to = null;
    });
    widget.onEnd?.call();
  }

  @override
  void dispose() {
    _curved?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _shown, widget.child);
}

/// Shared controller: none until the first value change, then a single
/// controller drives the interpolation. Mirrors the timing of the widget it
/// replaces (reduced motion is handled by callers/the game).
abstract class _LazyImplicitState<W extends StatefulWidget, T> extends State<W> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _curved;
  T? _from, _to;
  bool _animating = false;

  T targetOf(W widget);
  T lerpValue(T from, T to, double t);
  Duration durationOf(W widget);
  Curve curveOf(W widget);
  Widget buildValue(BuildContext context, T value);

  T get shown {
    if (!_animating || _curved == null) return targetOf(widget);
    return lerpValue(_from as T, _to as T, _curved!.value);
  }

  @override
  void didUpdateWidget(covariant W old) {
    super.didUpdateWidget(old);
    final oldTarget = targetOf(old);
    final newTarget = targetOf(widget);
    if (newTarget == oldTarget) return;
    final current = _animating ? lerpValue(_from as T, _to as T, _curved!.value) : oldTarget;
    if (durationOf(widget) == Duration.zero) {
      _controller?.stop();
      _animating = false;
      _from = _to = null;
      return;
    }
    if (current == newTarget) {
      _controller?.stop();
      _animating = false;
      _from = _to = null;
      return;
    }
    final c = _controller ??= AnimationController(vsync: this)
      ..addListener(_tick)
      ..addStatusListener(_status);
    final curve = curveOf(widget);
    if (_curved == null || _curved!.curve != curve) {
      _curved?.dispose();
      _curved = CurvedAnimation(parent: c, curve: curve);
    }
    _from = current;
    _to = newTarget;
    _animating = true;
    c
      ..duration = durationOf(widget)
      ..forward(from: 0);
  }

  void _tick() => setState(() {});

  void _status(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    setState(() {
      _animating = false;
      _from = _to = null;
    });
  }

  @override
  void dispose() {
    _curved?.dispose();
    _controller?.dispose();
    super.dispose();
  }
}
