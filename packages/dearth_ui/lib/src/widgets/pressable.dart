import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/dearth_theme.dart';
import '../tokens/metrics.dart';

/// Wraps [child] in its own semantics node carrying a stable test identifier
/// (SPEC §16.3). On web it renders as `flt-semantics-identifier`, which the
/// Playwright suite selects on. Identifiers are part of the test contract.
Widget tid(String id, Widget child) => Semantics(identifier: id, container: true, child: child);

/// A whole screen's test id. Its children always keep their own semantics
/// nodes: text merged into the screen's node would give it a role, and when
/// the screen's data arrived and that text moved into a child, Flutter web
/// rebuilt the node without its identifier (`screen.kids` went missing on
/// some loads).
Widget screenTid(String id, Widget child) => Semantics(identifier: id, container: true, explicitChildNodes: true, child: child);

/// The one tappable primitive (SPEC §11.1, §12.3): a layer-backed press scale
/// and highlight instead of Material ink sparkle, generous hit areas, an
/// optional deliberate long press (≥ 600 ms), and button semantics with an
/// optional test [id].
class DPressable extends StatefulWidget {
  const DPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.longPressDuration = const Duration(milliseconds: 600),
    this.id,
    this.semanticLabel,
    this.selected,
    this.toggled,
    this.borderRadius,
    this.pressedScale = 0.97,
    this.highlightColor,
    this.enabled = true,
    this.haptic = false,
    this.behavior = HitTestBehavior.opaque,
    this.excludeSemantics = false,
    this.pressFeedback = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Duration longPressDuration;
  final String? id;
  final String? semanticLabel;
  final bool? selected;

  /// Switch/checkbox state for screen readers (UX-14).
  final bool? toggled;
  final BorderRadius? borderRadius;
  final double pressedScale;
  final Color? highlightColor;
  final bool enabled;
  final bool haptic;
  final HitTestBehavior behavior;

  /// Leaf controls whose [semanticLabel] already says everything set this so
  /// screen readers don't read the label and the child text twice.
  final bool excludeSemantics;

  /// Off for items inside a scrolling grid: the press fade is an opacity
  /// layer and the scale a transform over the item, and every scroll begins
  /// with a pointer-down on some item (AGENTS rule 8). Taps still work.
  final bool pressFeedback;

  @override
  State<DPressable> createState() => _DPressableState();
}

class _DPressableState extends State<DPressable> with SingleTickerProviderStateMixin {
  // Made on the first press, not at build: a controller's ticker subscribes
  // to its TickerMode, and every branch switch toggles that for each of the
  // dozens of pressables on a screen (SPEC §12.1 build budget).
  AnimationController? _press;
  CurvedAnimation? _scale;
  bool _haptics = true;

  bool get _interactive => widget.enabled && (widget.onTap != null || widget.onLongPress != null);

  @override
  void didUpdateWidget(DPressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_interactive && (_press?.value ?? 0) > 0) _press!.reverse();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (reducedMotionOf(context) && _press != null) {
      _press!.stop();
      _press!.value = 0;
    }
  }

  @override
  void dispose() {
    _scale?.dispose();
    _press?.dispose();
    super.dispose();
  }

  void _down() {
    if (!_interactive || !widget.pressFeedback) return;
    if (reducedMotionOf(context)) return;
    if (_press == null) {
      final press = AnimationController(vsync: this, duration: DMotion.micro, reverseDuration: DMotion.fast);
      setState(() {
        _press = press;
        _scale = CurvedAnimation(parent: press, curve: Curves.easeOut, reverseCurve: Curves.easeOutCubic);
      });
    }
    _press!.forward();
  }

  void _up() {
    final press = _press;
    if (!widget.pressFeedback || press == null) return;
    if (press.isAnimating || press.value > 0) press.reverse();
  }

  void _tap() {
    if (!_interactive || widget.onTap == null) return;
    if (widget.haptic && _haptics) HapticFeedback.selectionClick();
    widget.onTap!();
  }

  void _longPress() {
    if (!_interactive || widget.onLongPress == null) return;
    if (_haptics) HapticFeedback.mediumImpact();
    _up();
    widget.onLongPress!();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    _haptics = t.haptics;
    final reduced = reducedMotionOf(context);

    // Scale and highlight are one render object that paints the child
    // straight through until pressed: no transform, paint object or ticker
    // per pressable at rest (it's in nearly every row, chip and cell). The
    // same tree whatever the flags, so toggling them never remounts the child.
    final Widget content = _PressFeedback(
      press: widget.pressFeedback && !reduced ? _scale : null,
      pressedScale: widget.pressedScale,
      highlight: widget.highlightColor ?? t.colors.inkPrimary.withValues(alpha: t.colors.isDark ? 0.10 : 0.06),
      radius: widget.borderRadius ?? t.radius.card,
      child: widget.child,
    );

    final gestures = <Type, GestureRecognizerFactory>{
      TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
        TapGestureRecognizer.new,
        (r) => r
          ..onTapDown = (_) {
            _down();
          }
          ..onTapUp = (_) {
            _up();
          }
          ..onTapCancel = _up
          ..onTap = widget.onTap == null ? null : _tap,
      ),
      if (widget.onLongPress != null)
        LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
          () => LongPressGestureRecognizer(duration: widget.longPressDuration),
          (r) => r
            ..onLongPressStart = (_) {
              _down();
            }
            ..onLongPress = _longPress
            ..onLongPressEnd = (_) {
              _up();
            }
            ..onLongPressCancel = _up,
        ),
    };

    Widget detector = RawGestureDetector(
      behavior: widget.behavior,
      gestures: _interactive ? gestures : const {},
      excludeFromSemantics: true,
      child: content,
    );
    // A pointer cursor only means something with a mouse: on touch-only
    // platforms the region would be one more render object per pressable.
    if (kHasMouse) detector = MouseRegion(cursor: _interactive ? SystemMouseCursors.click : MouseCursor.defer, child: detector);

    return Semantics(
      container: true,
      button: _interactive,
      enabled: widget.enabled,
      selected: widget.selected,
      toggled: widget.toggled,
      identifier: widget.id,
      label: widget.semanticLabel,
      excludeSemantics: widget.excludeSemantics,
      onTap: widget.onTap == null || !widget.enabled ? null : _tap,
      onLongPress: widget.onLongPress == null || !widget.enabled ? null : _longPress,
      child: detector,
    );
  }
}

/// Web and desktop can have a mouse; Android and iOS displays are touch.
final bool kHasMouse = kIsWeb || const {TargetPlatform.linux, TargetPlatform.macOS, TargetPlatform.windows}.contains(defaultTargetPlatform);

/// The press feedback: while [press] is above 0 the child is drawn scaled
/// toward [pressedScale] about its centre with [highlight] over its rounded
/// box, faded by the same animation. At rest it paints the child as it is.
/// Hit testing is never scaled (a press only shrinks the box by 3 %).
class _PressFeedback extends SingleChildRenderObjectWidget {
  const _PressFeedback({required this.press, required this.pressedScale, required this.highlight, required this.radius, required super.child});

  final Animation<double>? press;
  final double pressedScale;
  final Color highlight;
  final BorderRadius radius;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPressFeedback(press, pressedScale, highlight, radius);

  @override
  void updateRenderObject(BuildContext context, _RenderPressFeedback renderObject) {
    renderObject
      ..press = press
      ..pressedScale = pressedScale
      ..highlight = highlight
      ..radius = radius;
  }
}

class _RenderPressFeedback extends RenderProxyBox {
  _RenderPressFeedback(this._press, this._pressedScale, this._highlight, this._radius);

  Animation<double>? _press;
  set press(Animation<double>? v) {
    if (identical(v, _press)) return;
    if (attached) _press?.removeListener(markNeedsPaint);
    _press = v;
    if (attached) _press?.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  double _pressedScale;
  set pressedScale(double v) {
    if (v == _pressedScale) return;
    _pressedScale = v;
    markNeedsPaint();
  }

  Color _highlight;
  set highlight(Color v) {
    if (v == _highlight) return;
    _highlight = v;
    markNeedsPaint();
  }

  BorderRadius _radius;
  set radius(BorderRadius v) {
    if (v == _radius) return;
    _radius = v;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _press?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _press?.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final v = (_press?.value ?? 0).clamp(0.0, 1.0);
    if (v <= 0) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    final s = 1 + (_pressedScale - 1) * v;
    final centre = offset + size.center(Offset.zero);
    final transform = Matrix4.identity()
      ..translateByDouble(centre.dx, centre.dy, 0, 1)
      ..scaleByDouble(s, s, 1, 1)
      ..translateByDouble(-centre.dx, -centre.dy, 0, 1);
    layer = context.pushTransform(needsCompositing, Offset.zero, transform, (context, _) {
      super.paint(context, offset);
      context.canvas.drawRRect(_radius.toRRect(offset & size), Paint()..color = _highlight.withValues(alpha: _highlight.a * v));
    }, oldLayer: layer is TransformLayer ? layer! as TransformLayer : null);
  }
}

/// Hold-to-activate with ring progress feedback (kiosk exit gesture, the
/// grown-up corner on kid surfaces; SPEC §9.3, §11.10). A tap does nothing.
class DHoldToActivate extends StatefulWidget {
  const DHoldToActivate({
    super.key,
    required this.child,
    required this.onActivated,
    this.duration = const Duration(seconds: 3),
    this.id,
    this.semanticLabel,
    this.ringColor,
  });

  final Widget child;
  final VoidCallback onActivated;
  final Duration duration;
  final String? id;
  final String? semanticLabel;
  final Color? ringColor;

  @override
  State<DHoldToActivate> createState() => _DHoldToActivateState();
}

class _DHoldToActivateState extends State<DHoldToActivate> with SingleTickerProviderStateMixin {
  bool _haptics = true;
  late final AnimationController _c = AnimationController(vsync: this, duration: widget.duration)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) {
        if (_haptics) HapticFeedback.heavyImpact();
        _c.value = 0;
        widget.onActivated();
      }
    });

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    _haptics = t.haptics;
    return Semantics(
      container: true,
      identifier: widget.id,
      label: widget.semanticLabel,
      // Long-press semantic action lets assistive tech (and E2E) trigger it.
      onLongPress: widget.onActivated,
      child: Listener(
        onPointerDown: (_) => _c.forward(from: 0),
        onPointerUp: (_) {
          if (mounted) _c.reverse();
        },
        onPointerCancel: (_) {
          if (mounted) _c.reverse();
        },
        behavior: HitTestBehavior.opaque,
        child: Stack(
          alignment: Alignment.center,
          children: [
            widget.child,
            Positioned.fill(
              child: IgnorePointer(
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _c,
                    builder: (context, _) => _c.value == 0
                        ? const SizedBox.shrink()
                        : CustomPaint(painter: _HoldRingPainter(_c.value, widget.ringColor ?? t.colors.accent, 4 * t.scale)),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HoldRingPainter extends CustomPainter {
  _HoldRingPainter(this.progress, this.color, this.stroke);
  final double progress;
  final Color color;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.min(size.width, size.height) / 2 - stroke;
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: r);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * progress,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_HoldRingPainter old) => old.progress != progress || old.color != color;
}
