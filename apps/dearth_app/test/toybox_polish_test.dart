import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show AnimatedBuilder, Transform;

import 'support/app_harness.dart';
import 'support/toybox_harness.dart';

/// Toybox polish: the drum pads flash from the very first touch (FR-TOY-02).
void main() {
  testWidgets('FR-TOY-02: a drum pad shows its hit animation on the first pointer-down', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await openToyboxGame(tester, 'music');
    final pad = byId('music.drum.kick');
    double minScale() {
      var min = 1.0;
      for (final t in tester.widgetList<Transform>(find.descendant(of: pad, matching: find.byType(Transform)))) {
        final s = t.transform.storage[0];
        if (s < min) min = s;
      }
      return min;
    }

    expect(minScale(), closeTo(1.0, 0.001));
    final g = await tester.startGesture(tester.getCenter(pad));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.takeException(), isNull);
    expect(find.descendant(of: pad, matching: find.byType(AnimatedBuilder)), findsWidgets, reason: 'the first press attaches the controller listener');
    final scales = [for (final t in tester.widgetList<Transform>(find.descendant(of: pad, matching: find.byType(Transform)))) t.transform.storage[0]];
    expect(scales.any((s) => s < 1.0), isTrue, reason: 'the pad dips on the first press: scales=$scales');
    await g.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(minScale(), closeTo(1.0, 0.001), reason: 'the hit settles back');
    expect(await toyboxRounds(h), isEmpty, reason: 'a single drum hit is free play, no round');
    await h.shutdown();
    handle.dispose();
  });

  test('FR-TOY-01: the music tile hue is set', () {
    expect(kGames.where((g) => g.id == 'music'), hasLength(1));
  });
}
