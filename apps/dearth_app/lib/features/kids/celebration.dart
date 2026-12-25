import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Celebration styles from the catalog (SPEC FR-KID-20).
enum CelebrationStyle { confetti, stars, bubbles }

CelebrationStyle? _last;

/// Praise for effort, not totals (SPEC FR-KID-21).
const List<String> kPraise = ['You did it yourself!', 'Great helping!', 'Wow, look at you!', 'High five!', 'Super job!', 'You’re a big helper!'];

String randomPraise([math.Random? r]) => kPraise[(r ?? math.Random()).nextInt(kPraise.length)];

/// Plays a celebration over the whole app (SPEC FR-KID-03/20): a particle
/// burst, the buddy dancing, and praise. Styles never repeat twice in a
/// row; [calm] (bedtime) is slow sparkles; reduced motion shows only the
/// praise. It never blocks taps.
void celebrate(BuildContext context, {required String emoji, String? buddy, required String message, bool calm = false, bool big = false}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final choices = calm
      ? const [CelebrationStyle.stars]
      : [
          for (final s in CelebrationStyle.values)
            if (s != _last) s,
        ];
  final style = choices[math.Random().nextInt(choices.length)];
  _last = style;
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _Celebration(style: style, emoji: emoji, buddy: buddy, message: message, calm: calm, big: big, onDone: () => entry.remove()),
  );
  overlay.insert(entry);
}

class _Particle {
  _Particle(math.Random r)
    : x = r.nextDouble(),
      speed = r.nextDouble(),
      phase = r.nextDouble() * math.pi * 2,
      spin = (r.nextDouble() - 0.5) * 14,
      angle = r.nextDouble() * math.pi * 2,
      size = 0.6 + r.nextDouble() * 0.8,
      color = r.nextInt(_colors.length),
      delay = r.nextDouble() * 0.25;

  final double x, speed, phase, spin, angle, size, delay;
  final int color;
}

const _colors = [Color(0xFFFF6B6B), Color(0xFFFFC145), Color(0xFF4ECDC4), Color(0xFF5B5BD6), Color(0xFFFF8FD8), Color(0xFF7ED957)];

class _Celebration extends StatefulWidget {
  const _Celebration({
    required this.style,
    required this.emoji,
    required this.buddy,
    required this.message,
    required this.calm,
    required this.big,
    required this.onDone,
  });

  final CelebrationStyle style;
  final String emoji;
  final String? buddy;
  final String message;
  final bool calm;
  final bool big;
  final VoidCallback onDone;

  @override
  State<_Celebration> createState() => _CelebrationState();
}

class _CelebrationState extends State<_Celebration> with SingleTickerProviderStateMixin {
  late final Duration _length = Duration(milliseconds: widget.calm ? 3200 : (widget.big ? 3000 : 2300));

  // Progress 0…1. An ambient ticker drives it, not an animation controller:
  // a controller asks for every vsync, and on T1 the whole screen would be
  // drawn at the panel's full rate for the length of the burst (SPEC §12.3).
  final ValueNotifier<double> _phase = ValueNotifier<double>(0);
  late final AmbientTicker _ticker = AmbientTicker(this, _tick, fps: () => DTheme.of(context).policy.ambientFps);
  // Fade in fast, hold, fade out over the last fifth. The emoji and the pill
  // are images that take it as their own alpha: an `Opacity` around them would
  // be an offscreen pass on every frame of the dance (SPEC §12.2).
  late final Animation<double> _fade = Animation.fromValueListenable(_phase, transformer: const _HoldFade().transform);
  List<_Particle> _particles = const [];
  bool _done = false;

  @override
  void initState() {
    super.initState();
    unawaited(_ticker.start());
  }

  void _tick(Duration elapsed) {
    final p = (elapsed.inMicroseconds / _length.inMicroseconds).clamp(0.0, 1.0);
    _phase.value = p;
    if (p >= 1 && !_done) {
      _done = true;
      _ticker.stop();
      widget.onDone();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_particles.isEmpty) {
      final t = DTheme.of(context);
      final n = math.min(t.policy.maxParticles, widget.big ? 140 : (widget.calm ? 40 : 80));
      final r = math.Random();
      _particles = [for (var i = 0; i < n; i++) _Particle(r)];
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final pill = _Pill(widget.message, opacity: _fade);
    // An overlay entry has no route Material above it: supply the text
    // defaults (no debug underline).
    if (t.reducedMotion) {
      return IgnorePointer(
        child: Material(
          type: MaterialType.transparency,
          child: Center(
            child: tid('celebration', pill),
          ),
        ),
      );
    }
    final s = (widget.big ? 150 : 112) * t.scale;
    return IgnorePointer(
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(child: CustomPaint(painter: _ParticlePainter(_phase, _particles, widget.style))),
            Center(
              child: ValueListenableBuilder<double>(
                valueListenable: _phase,
                builder: (context, p, child) {
                  // Pop in with overshoot, then a little dance.
                  final pop = Curves.elasticOut.transform((p / 0.35).clamp(0.0, 1.0));
                  final wiggle = widget.calm ? 0.0 : math.sin(p * math.pi * 8) * 0.12 * (1 - p);
                  return Transform.scale(
                    scale: 0.4 + 0.6 * pop,
                    child: Transform.rotate(angle: wiggle, child: child),
                  );
                },
                child: tid(
                  'celebration',
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.buddy != null) ...[DEmoji(widget.buddy!, size: s, opacity: _fade), SizedBox(width: t.space.md)],
                          DEmoji(widget.emoji, size: s, opacity: _fade),
                        ],
                      ),
                      SizedBox(height: t.space.lg),
                      pill,
                    ],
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

/// Opacity curve: in over the first 8 %, out over the last 20 %.
class _HoldFade extends Curve {
  const _HoldFade();

  @override
  double transformInternal(double t) => t < 0.08 ? t / 0.08 : (t > 0.8 ? (1 - t) / 0.2 : 1);
}

/// The praise on its pill, painted once into an image that fades by its own
/// alpha.
class _Pill extends StatelessWidget {
  const _Pill(this.message, {required this.opacity});
  final String message;
  final Animation<double> opacity;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final padding = EdgeInsets.symmetric(horizontal: t.space.xl, vertical: t.space.md);
    final shadow = t.elevation.e2.single;
    return LayoutBuilder(builder: (context, box) {
      final painter = _PillPainter(
        message,
        style: t.text.kidTitle.copyWith(color: t.colors.onAccent),
        scaler: MediaQuery.textScalerOf(context),
        textWidth: math.max(0, box.maxWidth - padding.horizontal),
        padding: padding,
        decoration: BoxDecoration(color: t.colors.accent, borderRadius: t.radius.pill, boxShadow: [shadow]),
      );
      final text = painter._layout();
      final size = padding.inflateSize(text.size);
      text.dispose();
      return Semantics(
        label: message,
        child: SizedBox.fromSize(
          size: size,
          // How far the shadow reaches past the pill.
          child: DStillPaint(painter: painter, opacity: opacity, outset: EdgeInsets.all(shadow.blurSigma * 3 + shadow.spreadRadius + shadow.offset.distance)),
        ),
      );
    });
  }
}

class _PillPainter extends CustomPainter {
  const _PillPainter(this.message, {required this.style, required this.scaler, required this.textWidth, required this.padding, required this.decoration});
  final String message;
  final TextStyle style;
  final TextScaler scaler;
  final double textWidth;
  final EdgeInsets padding;
  final BoxDecoration decoration;

  TextPainter _layout() => TextPainter(text: TextSpan(text: message, style: style), textDirection: TextDirection.ltr, textAlign: TextAlign.center, textScaler: scaler)..layout(maxWidth: textWidth);

  @override
  void paint(Canvas canvas, Size size) {
    final box = decoration.createBoxPainter();
    box.paint(canvas, Offset.zero, ImageConfiguration(size: size));
    box.dispose();
    final text = _layout();
    text
      ..paint(canvas, padding.topLeft)
      ..dispose();
  }

  @override
  bool shouldRepaint(_PillPainter old) =>
      old.message != message || old.style != style || old.scaler != scaler || old.textWidth != textWidth || old.padding != padding || old.decoration != decoration;
}

class _ParticlePainter extends CustomPainter {
  _ParticlePainter(this.anim, this.particles, this.style) : super(repaint: anim);
  final ValueListenable<double> anim;
  final List<_Particle> particles;
  final CelebrationStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    final unit = math.min(size.width, size.height) / 60;
    for (final q in particles) {
      final p = ((anim.value - q.delay) / (1 - q.delay)).clamp(0.0, 1.0);
      if (p <= 0) continue;
      final alpha = p > 0.8 ? (1 - p) / 0.2 : 1.0;
      paint.color = _colors[q.color].withValues(alpha: alpha);
      switch (style) {
        case CelebrationStyle.confetti:
          final x = (q.x + math.sin(p * 6 + q.phase) * 0.03) * size.width;
          final y = (-0.1 + p * (1.15 + q.speed * 0.4)) * size.height;
          canvas.save();
          canvas.translate(x, y);
          canvas.rotate(q.angle + p * q.spin);
          canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: unit * q.size * 1.6, height: unit * q.size * 0.8), paint);
          canvas.restore();
        case CelebrationStyle.stars:
          final d = Curves.easeOutCubic.transform(p) * (0.25 + q.speed * 0.35) * size.longestSide;
          final c = size.center(Offset.zero) + Offset(math.cos(q.angle), math.sin(q.angle)) * d;
          // One cached unit star, transformed per particle: a Path per star
          // per frame was 80+ allocations on the frame's slow CPU.
          canvas.save();
          canvas.translate(c.dx, c.dy);
          canvas.rotate(q.angle + p * q.spin * 0.3);
          final s = unit * q.size * 1.3;
          canvas.scale(s, s);
          canvas.drawPath(_unitStar, paint);
          canvas.restore();
        case CelebrationStyle.bubbles:
          final x = (q.x + math.sin(p * 4 + q.phase) * 0.04) * size.width;
          final y = (1.1 - p * (1.2 + q.speed * 0.5)) * size.height;
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = unit * 0.25;
          canvas.drawCircle(Offset(x, y), unit * q.size * 1.5, paint);
          paint.style = PaintingStyle.fill;
      }
    }
  }

  static final Path _unitStar = _star(Offset.zero, 1, 0);

  static Path _star(Offset c, double r, double rotation) {
    final path = Path();
    for (var i = 0; i < 10; i++) {
      final a = rotation + i * math.pi / 5 - math.pi / 2;
      final rr = i.isEven ? r : r * 0.45;
      final pt = c + Offset(math.cos(a), math.sin(a)) * rr;
      i == 0 ? path.moveTo(pt.dx, pt.dy) : path.lineTo(pt.dx, pt.dy);
    }
    return path..close();
  }

  @override
  bool shouldRepaint(_ParticlePainter old) => old.particles != particles || old.style != style;
}
