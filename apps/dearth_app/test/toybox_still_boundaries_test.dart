import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// SPEC §12.3: the web paints DStillPaint live, so any still scene beside a
/// moving ancestor needs its own RepaintBoundary; the display's rasterized
/// path is unchanged.
void main() {
  void expectBoundaries(WidgetTester tester) {
    final paints = find.byType(DStillPaint).evaluate().toList();
    expect(paints, isNotEmpty);
    for (final element in paints) {
      var bounded = false;
      element.visitAncestorElements((ancestor) {
        if (ancestor.widget is RepaintBoundary) {
          bounded = true;
          return false;
        }
        return true;
      });
      expect(bounded, isTrue, reason: '${element.widget} shares an animated parent without its own RepaintBoundary');
    }
  }

  Future<void> traceGlyph(WidgetTester tester) async {
    for (var guard = 0; guard < 8 && !labelOf(tester, 'trace.board').endsWith('traced'); guard++) {
      final points = <Offset>[];
      for (var i = 0; byId('trace.point.$i').evaluate().isNotEmpty; i++) {
        points.add(tester.getCenter(byId('trace.point.$i')));
      }
      final finger = await tester.startGesture(points.first);
      for (var i = 1; i < points.length; i++) {
        for (var k = 1; k <= 3; k++) {
          await finger.moveTo(Offset.lerp(points[i - 1], points[i], k / 3)!);
        }
      }
      await finger.up();
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(labelOf(tester, 'trace.board'), endsWith('traced'));
  }

  testWidgets('SPEC §12.3: Caterpillar Count still art has a RepaintBoundary while moving', (tester) async {
    final handle = tester.ensureSemantics();
    DStillPaint.rasterize = false;
    addTearDown(() => DStillPaint.rasterize = true);
    final h = await openToyboxGame(tester, 'caterpillar', level: 1);
    await tester.pump(const Duration(milliseconds: 120));
    expectBoundaries(tester);
    await tester.tap(byId('caterpillar.cell.1'));
    await tester.pump(const Duration(milliseconds: 120));
    expectBoundaries(tester);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §12.3: Number Tracing ten-frames keep their own RepaintBoundary beside the counted things', (tester) async {
    final handle = tester.ensureSemantics();
    DStillPaint.rasterize = false;
    addTearDown(() => DStillPaint.rasterize = true);
    final h = await openToyboxGame(tester, 'numbers', level: 3);
    await tester.pump(const Duration(milliseconds: 120));
    expectBoundaries(tester);
    await traceGlyph(tester);
    await tester.pump(const Duration(milliseconds: 1250));
    await tester.pump(const Duration(milliseconds: 120));
    expectBoundaries(tester);
    await h.shutdown();
    handle.dispose();
  });
}
