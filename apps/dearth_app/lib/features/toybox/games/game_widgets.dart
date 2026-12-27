import 'dart:math' as math;

import 'package:dearth_ui/dearth_ui.dart';
import 'package:material_ui/material_ui.dart';

/// A shake each time [count] grows: "not that one".
class Wiggle extends StatelessWidget {
  const Wiggle({super.key, required this.count, required this.child});
  final int count;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // No controller at rest: a hundred cells mount with zero wiggle (PERF-2).
    if (count == 0) return child;
    return TweenAnimationBuilder<double>(
      key: ValueKey(count),
      tween: Tween(begin: 1, end: 0),
      duration: const Duration(milliseconds: 550),
      builder: (context, k, child) => Transform.translate(offset: Offset(math.sin(k * math.pi * 5) * 12 * k, 0), child: child),
      child: child,
    );
  }
}

/// A hop each time [count] grows: "yes, that one".
class Hop extends StatelessWidget {
  const Hop({super.key, required this.count, required this.child});
  final int count;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (count == 0) return child;
    return TweenAnimationBuilder<double>(
      key: ValueKey(count),
      tween: Tween(begin: 1, end: 0),
      duration: const Duration(milliseconds: 600),
      builder: (context, k, child) => Transform.translate(offset: Offset(0, -math.sin(k * math.pi) * 24), child: child),
      child: child,
    );
  }
}

/// A big picture to choose: a white rounded tile that fades back once
/// tried, glows as a hint, and keeps its tap handler (and so its test id on
/// the web) in every state.
class PictureTile extends StatelessWidget {
  const PictureTile({
    super.key,
    required this.id,
    required this.label,
    required this.child,
    required this.size,
    required this.onTap,
    this.tried = false,
    this.hint = false,
    this.wiggles = 0,
    this.hops = 0,
    this.width,
  });

  final String id;
  final String label;
  final Widget child;
  final double size;

  /// Wider than tall, for towers and rows.
  final double? width;
  final VoidCallback onTap;
  final bool tried, hint;
  final int wiggles, hops;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final r = BorderRadius.circular(size * 0.22);
    return DPressable(
      id: id,
      semanticLabel: label,
      excludeSemantics: true,
      onTap: onTap,
      pressedScale: 0.94,
      borderRadius: r,
      child: Hop(
        count: hops,
        child: Wiggle(
          count: wiggles,
          child: DAnimatedBox(
            duration: const Duration(milliseconds: 250),
            width: width ?? size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tried ? const Color(0xFFECE6DA) : Colors.white,
              borderRadius: r,
              border: Border.all(color: hint ? const Color(0xFFFFC93C) : const Color(0xFFE3DCF5), width: hint ? 7 : 3),
              // A solid halo, not a blur, always first in the list so a
              // change animates only the halo: blurs are too slow to animate
              // on a frame.
              boxShadow: [BoxShadow(color: hint ? const Color(0x88FFD54F) : const Color(0x00FFD54F), spreadRadius: hint ? 10 : 0), ...t.elevation.e1],
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// A hint's light: warm yellow fading out to the edge of its box. Drawn
/// from one image (`DStillPaint(shareKey: HintGlowPainter, …)`): a radial
/// gradient that breathes is drawn again on every frame otherwise.
class HintGlowPainter extends CustomPainter {
  const HintGlowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas.drawOval(box, Paint()..shader = const RadialGradient(colors: [Color(0xAAFFF2A8), Color(0x00FFF2A8)]).createShader(box));
  }

  @override
  bool shouldRepaint(HintGlowPainter old) => false;
}

/// A hint that breathes: a soft light behind the spot that comes next (the
/// hole that fits, the dot to start from). It takes no touches.
class HintGlow extends StatefulWidget {
  const HintGlow({super.key, required this.size});
  final double size;

  @override
  State<HintGlow> createState() => _HintGlowState();
}

class _HintGlowState extends State<HintGlow> with TickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  late final AmbientTicker _ticker = AmbientTicker(this, _tick, fps: () => DTheme.of(context).policy.ambientFps);

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _pulse.dispose();
    super.dispose();
  }

  // The hint ring breathes forever: on the slowest displays it does so at
  // the tier's ambient fps, not every vsync (SPEC §12.3).
  void _tick(Duration elapsed) {
    final cycle = _pulse.duration!.inMilliseconds * 2; // forward, then reverse
    final p = (elapsed.inMilliseconds % cycle) / cycle;
    _pulse.value = p < 0.5 ? p * 2 : 2 - p * 2;
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: RepaintBoundary(
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.9, end: 1.1).animate(_pulse),
            child: SizedBox.square(dimension: widget.size, child: const DStillPaint(shareKey: HintGlowPainter, painter: HintGlowPainter())),
          ),
        ),
      );
}

/// A soft two-color backdrop, drawn from an image (SPEC §12.2).
class Backdrop extends StatelessWidget {
  const Backdrop({super.key, required this.top, required this.bottom, this.child = const SizedBox.expand()});
  final Color top, bottom;
  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(child: RepaintBoundary(child: DStillGradient(top: top, bottom: bottom))),
          child,
        ],
      );
}

/// The playfield under the home button: padded, safe.
class PlayArea extends StatelessWidget {
  const PlayArea({super.key, required this.child, this.top = 96});
  final Widget child;
  final double top;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return SafeArea(child: Padding(padding: EdgeInsets.fromLTRB(t.space.lg, top * t.scale, t.space.lg, t.space.lg), child: child));
  }
}

/// A number and its dots, in rows of five like a ten-frame: an answer
/// tile's face (Drum Count, Peekaboo Pals).
class NumberDots extends StatelessWidget {
  const NumberDots({super.key, required this.n, required this.size});
  final int n;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    Widget row(int k) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [for (var i = 0; i < k; i++) Container(width: size * 0.1, height: size * 0.1, margin: EdgeInsets.all(size * 0.012), decoration: const BoxDecoration(color: Color(0xFFE86A92), shape: BoxShape.circle))],
        );
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('$n', style: t.text.kidDisplay.copyWith(fontSize: size * 0.42, height: 1, color: const Color(0xFF2B2440))),
        SizedBox(height: size * 0.04),
        row(math.min(n, 5)),
        if (n > 5) row(n - 5),
      ],
    );
  }
}
