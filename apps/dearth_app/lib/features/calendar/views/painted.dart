import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

/// Words for a painter: one line, or up to [lines] with an ellipsis, in
/// [width] when it's given.
TextPainter paintedText(String text, TextStyle style, TextScaler scaler, {double? width, int lines = 1}) => TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: lines,
      ellipsis: width == null ? null : '…',
      textScaler: scaler,
    )..layout(maxWidth: width == null ? double.infinity : (width < 0 ? 0 : width));

/// A spot on a painted picture, for a finger, a mouse and a screen reader:
/// [box] places it in the picture's size, [id] is its `tid`. Without [onTap]
/// it is only read out (a forecast in an event's corner).
@immutable
class PaintedTarget {
  const PaintedTarget({this.id, required this.label, required this.box, this.onTap, this.onLongPress});
  final String? id;
  final String label;
  final Rect Function(Size size) box;
  final VoidCallback? onTap;
  final GestureLongPressStartCallback? onLongPress;
}

/// [child], a picture of many things, with a [PaintedTarget] for each: one
/// detector finds what was tapped, one painter highlights it and names them all
/// for screen readers. A few widgets per target cost as much as painting them
/// did (SPEC §12.1); these add none, whatever their number.
class PaintedTargets extends StatefulWidget {
  const PaintedTargets({
    super.key,
    required this.targets,
    required this.radius,
    this.onTapElsewhere,
    this.onLongPressMove,
    this.onLongPressEnd,
    this.onLongPressCancel,
    required this.child,
  });

  /// The last one wins where they overlap, as the last painted is on top.
  final List<PaintedTarget> targets;

  /// The press highlight's corners.
  final Radius radius;

  /// A tap beside every target, however long it takes.
  final ValueChanged<Offset>? onTapElsewhere;

  /// What follows a [PaintedTarget.onLongPress], with the global position.
  final ValueChanged<Offset>? onLongPressMove;
  final VoidCallback? onLongPressEnd;
  final VoidCallback? onLongPressCancel;
  final Widget child;

  @override
  State<PaintedTargets> createState() => _PaintedTargetsState();
}

class _PaintedTargetsState extends State<PaintedTargets> with SingleTickerProviderStateMixin {
  // Made on the first press, like DPressable's.
  AnimationController? _press;

  /// Where the last press was, to fade out there.
  Rect? _pressed;

  /// What the finger went down on: it is what a tap opens.
  PaintedTarget? _down;
  bool _over = false;

  @override
  void dispose() {
    _press?.dispose();
    super.dispose();
  }

  PaintedTarget? _at(Offset p) {
    final size = context.size!;
    for (final t in widget.targets.reversed) {
      if (t.onTap != null && t.box(size).contains(p)) return t;
    }
    return null;
  }

  void _tapDown(Offset p) {
    final t = _down = _at(p);
    if (t == null) return;
    // Reduced motion gets the tap itself, not its fade (SPEC §11.4).
    if (reducedMotionOf(context)) return;
    if (_press == null) setState(() => _press = AnimationController(vsync: this, duration: DMotion.micro, reverseDuration: DMotion.fast));
    _pressed = t.box(context.size!);
    _press!.forward();
  }

  void _release() => _press?.reverse();

  void _tapUp(Offset p) {
    _release();
    final t = _down;
    t == null ? widget.onTapElsewhere?.call(p) : t.onTap!();
  }

  @override
  Widget build(BuildContext context) {
    final c = DTheme.of(context).colors;
    final face = CustomPaint(
      foregroundPainter: _TargetsPainter(this, widget.targets, c.inkPrimary.withValues(alpha: c.isDark ? 0.10 : 0.06), widget.radius, _press),
      child: widget.child,
    );
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true, // each target speaks for itself
      gestures: {
        TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
          TapGestureRecognizer.new,
          (r) => r
            ..onTapDown = ((d) => _tapDown(d.localPosition))
            ..onTapUp = ((d) => _tapUp(d.localPosition))
            ..onTapCancel = _release,
        ),
        if (widget.onLongPressMove != null)
          _TargetLongPress: GestureRecognizerFactoryWithHandlers<_TargetLongPress>(
            _TargetLongPress.new,
            (r) => r
              ..onTarget = ((p) => _at(p)?.onLongPress != null)
              ..onLongPressStart = ((d) => _at(d.localPosition)?.onLongPress?.call(d))
              ..onLongPressMoveUpdate = ((d) => widget.onLongPressMove!(d.globalPosition))
              ..onLongPressEnd = ((_) => widget.onLongPressEnd?.call())
              ..onLongPressCancel = widget.onLongPressCancel,
          ),
      },
      child: !kHasMouse
          ? face
          : MouseRegion(
              cursor: _over ? SystemMouseCursors.click : MouseCursor.defer,
              onHover: (e) {
                final over = _at(e.localPosition) != null;
                if (over != _over) setState(() => _over = over);
              },
              child: face,
            ),
    );
  }
}

/// A long press (600 ms) that only a target answers: elsewhere the tap keeps
/// its time, however long the finger stays.
class _TargetLongPress extends LongPressGestureRecognizer {
  _TargetLongPress() : super(duration: const Duration(milliseconds: 600));
  late bool Function(Offset local) onTarget;

  @override
  bool isPointerAllowed(PointerDownEvent event) => onTarget(event.localPosition) && super.isPointerAllowed(event);
}

class _TargetsPainter extends CustomPainter {
  _TargetsPainter(this.state, this.targets, this.highlight, this.radius, this.press) : super(repaint: press);
  final _PaintedTargetsState state;
  final List<PaintedTarget> targets;
  final Color highlight;
  final Radius radius;
  final Animation<double>? press;

  @override
  void paint(Canvas canvas, Size size) {
    final v = press?.value ?? 0;
    final box = state._pressed;
    if (v > 0 && box != null) canvas.drawRRect(RRect.fromRectAndRadius(box, radius), Paint()..color = highlight.withValues(alpha: highlight.a * v));
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder => (size) => [
        for (final t in targets)
          CustomPainterSemantics(
            rect: t.box(size),
            properties: SemanticsProperties(identifier: t.id, label: t.label, button: t.onTap != null, textDirection: TextDirection.ltr, onTap: t.onTap),
          ),
      ];

  @override
  bool shouldRepaint(_TargetsPainter old) => old.press != press || old.highlight != highlight || old.radius != radius;

  // The taps are the last build's: the same words can open a changed event.
  @override
  bool shouldRebuildSemantics(_TargetsPainter old) => !identical(old.targets, targets);
}
