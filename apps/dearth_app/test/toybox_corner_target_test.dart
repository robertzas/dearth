import 'package:dearth_app/app/router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// L4 / SPEC §11.1: the Toybox grown-up corner is the only exit from toddler
/// lock and must meet the touch target at every uiScale.
void main() {
  Future<void> checkTarget(WidgetTester tester, Size size, double minSide) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, size: size);
    h.container.read(routerProvider).go('/toybox');
    await h.settle();
    final glyph = byId('toybox.grownups');
    expect(glyph, findsOneWidget);
    final extent = tester.getSize(glyph);
    expect(extent.width, greaterThanOrEqualTo(minSide), reason: '$size: width');
    expect(extent.height, greaterThanOrEqualTo(minSide), reason: '$size: height');
    expect(tester.takeException(), isNull);
    await h.shutdown();
    handle.dispose();
  }

  testWidgets('L4: the Toybox grown-up corner meets the 48 dp phone touch target', (tester) async {
    await checkTarget(tester, const Size(390, 844), 48);
  });

  testWidgets('L4: the Toybox grown-up corner meets the 64 dp wall touch target', (tester) async {
    await checkTarget(tester, const Size(1920, 1080), 64);
  });
}
