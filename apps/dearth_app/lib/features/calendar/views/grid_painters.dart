import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/data/household.dart';
import '../../../core/providers.dart';

/// The red now-line; the only part of the grid that ticks.
class NowLine extends ConsumerWidget {
  const NowLine({super.key, required this.hourH});
  final double hourH;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final now = ref.watch(nowMinuteMsProvider);
    final time = ref.watch(householdTimeProvider);
    final y = time.minuteOfDay(now) / 60 * hourH;
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(painter: _NowPainter(y, t.colors.danger, 2.5 * t.scale)),
      ),
    );
  }
}

class _NowPainter extends CustomPainter {
  _NowPainter(this.y, this.color, this.stroke);
  final double y;
  final Color color;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = stroke;
    canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    canvas.drawCircle(Offset(0, y), stroke * 2.4, p);
  }

  @override
  bool shouldRepaint(_NowPainter old) => old.y != y || old.color != color;
}

/// The hours: a line each with its label, a lighter one at the half, and the
/// lines between columns.
class GridPainter extends CustomPainter {
  GridPainter({
    required this.hourH,
    required this.gutter,
    required this.columns,
    required this.groupEvery,
    required this.line,
    required this.halfLine,
    required this.groupLine,
    required this.label,
    required this.h24,
  });
  final double hourH;
  final double gutter;
  final int columns;

  /// Draws a stronger line every [groupEvery] columns (day groups in the
  /// three-day People view); 0 = none.
  final int groupEvery;
  final Color line;
  final Color halfLine;
  final Color groupLine;
  final TextStyle label;
  final bool h24;

  @override
  void paint(Canvas canvas, Size size) {
    final full = Paint()..color = line;
    final half = Paint()..color = halfLine;
    final group = Paint()..color = groupLine;
    for (var h = 0; h < 24; h++) {
      final y = h * hourH;
      if (h > 0) canvas.drawRect(Rect.fromLTWH(gutter, y, size.width - gutter, 1), full);
      canvas.drawRect(Rect.fromLTWH(gutter, y + hourH / 2, size.width - gutter, 1), half);
      if (h == 0) continue;
      final tp = _hourLabels(label, h24)[h];
      tp.paint(canvas, Offset(gutter - tp.width - 8, y - tp.height / 2));
    }
    final colW = (size.width - gutter) / columns;
    for (var i = 0; i <= columns - 1; i++) {
      final strong = groupEvery > 0 && i > 0 && i % groupEvery == 0;
      canvas.drawRect(Rect.fromLTWH(gutter + i * colW - (strong ? 1 : 0), 0, strong ? 2 : 1, size.height), strong ? group : full);
    }
  }

  /// Laid-out hour labels for the last style seen: every paged week and day
  /// paints the same 23 labels.
  static (TextStyle, bool, List<TextPainter>)? _labelCache;

  /// Drops the hour labels, disposing each painter first (SPEC §12.6). The
  /// next painted grid lays them out again.
  static void clearLabelCache() {
    for (final tp in _labelCache?.$3 ?? const <TextPainter>[]) {
      tp.dispose();
    }
    _labelCache = null;
  }

  @visibleForTesting
  static List<TextPainter> get debugLabelPainters => _labelCache?.$3 ?? const [];

  static List<TextPainter> _hourLabels(TextStyle style, bool h24) {
    final cached = _labelCache;
    if (cached != null && cached.$1 == style && cached.$2 == h24) return cached.$3;
    clearLabelCache();
    final labels = [
      for (var h = 0; h < 24; h++)
        TextPainter(
          text: TextSpan(text: h24 ? '${h.toString().padLeft(2, '0')}:00' : '${h % 12 == 0 ? 12 : h % 12} ${h < 12 ? 'AM' : 'PM'}', style: style),
          textDirection: TextDirection.ltr,
        )..layout(),
    ];
    _labelCache = (style, h24, labels);
    return labels;
  }

  @override
  bool shouldRepaint(GridPainter o) =>
      o.hourH != hourH || o.gutter != gutter || o.columns != columns || o.groupEvery != groupEvery || o.line != line || o.groupLine != groupLine || o.label != label || o.h24 != h24;
}
