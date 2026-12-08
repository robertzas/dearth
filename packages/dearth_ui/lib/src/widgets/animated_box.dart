import 'package:material_ui/material_ui.dart';

import '../theme/dearth_theme.dart';
import '../tokens/metrics.dart';

/// A box whose [decoration] cross-fades when it changes (a chip or row
/// turning selected, a checkbox filling): the per-item stand-in for
/// `AnimatedContainer`, which makes an `AnimationController` for every
/// instance at build. Its ticker subscribes to its `TickerMode`, which the
/// shell flips for every item on each branch switch (AGENTS → Performance,
/// SPEC §12.1). This one makes its controller on the first change and is a
/// plain `Container` until then.
///
/// Only the decoration animates; size, padding, margin and alignment take
/// their new values at once (no row here changes its geometry with state).
class DAnimatedBox extends StatefulWidget {
  const DAnimatedBox({
    super.key,
    required this.decoration,
    this.child,
    this.width,
    this.height,
    this.padding,
    this.margin,
    this.alignment,
    this.duration = DMotion.fast,
    this.curve = DMotion.standardCurve,
  });

  final Decoration decoration;
  final Widget? child;
  final double? width;
  final double? height;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final AlignmentGeometry? alignment;

  /// Shortened by reduced motion (`DTheme.motion`).
  final Duration duration;
  final Curve curve;

  @override
  State<DAnimatedBox> createState() => _DAnimatedBoxState();
}

class _DAnimatedBoxState extends State<DAnimatedBox> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _curved;
  DecorationTween? _tween;

  // Read from the theme in build, so didUpdateWidget has it without a lookup.
  Duration _duration = DMotion.fast;

  Decoration get _decoration {
    final tween = _tween, curved = _curved;
    return tween == null || curved == null ? widget.decoration : tween.evaluate(curved);
  }

  @override
  void didUpdateWidget(DAnimatedBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.decoration == oldWidget.decoration) return;
    final tween = _tween, curved = _curved;
    final from = tween != null && curved != null ? tween.evaluate(curved) : oldWidget.decoration;
    if (_duration == Duration.zero) {
      _controller?.stop();
      _tween = null;
      return;
    }
    final c = _controller ??= AnimationController(vsync: this)
      ..addListener(_tick)
      ..addStatusListener(_status);
    if (_curved == null || _curved!.curve != widget.curve) {
      _curved?.dispose();
      _curved = CurvedAnimation(parent: c, curve: widget.curve);
    }
    _tween = DecorationTween(begin: from, end: widget.decoration);
    c
      ..duration = _duration
      ..forward(from: 0);
  }

  void _tick() => setState(() {});

  void _status(AnimationStatus s) {
    // At rest the box draws widget.decoration itself, not a tween at 1.
    if (s == AnimationStatus.completed) setState(() => _tween = null);
  }

  @override
  void dispose() {
    _curved?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _duration = DTheme.of(context).motion(widget.duration);
    return Container(
      width: widget.width,
      height: widget.height,
      padding: widget.padding,
      margin: widget.margin,
      alignment: widget.alignment,
      decoration: _decoration,
      child: widget.child,
    );
  }
}
