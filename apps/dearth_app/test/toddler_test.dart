import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/app/toddler.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

void main() {
  testWidgets('SPEC §11.10: a tap storm shows the gentle overlay, blocks what is underneath, and offers the Toybox', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, overrides: [tapStormEnabledProvider.overrideWithValue(true)]);
    await h.settle();
    // Tap a harmless part of Home six times within a second.
    for (var i = 0; i < 6; i++) {
      await tester.tapAt(const Offset(600, 300));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await h.settle();
    expect(byId('littlehands'), findsOneWidget);
    // Underlying controls can't be reached while the overlay is up.
    await tester.tapAt(tester.getCenter(find.text('Little hands detected')));
    await h.settle();
    expect(byId('quickadd.sheet'), findsNothing);
    await tester.tap(byId('littlehands.dismiss'));
    await h.settle();
    expect(byId('littlehands'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §9.3: toddler lock hides navigation and notifications and exits only through the grown-up corner', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/settings/screensaver');
    await h.settle();
    await tester.ensureVisible(byId('device.toddlerlock'));
    await h.settle();
    await tester.tap(byId('device.toddlerlock'));
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isTrue);
    expect(byId('screen.toybox'), findsOneWidget, reason: 'toddler lock pins the display to the Toybox');
    expect(byId('nav.more'), findsNothing);
    expect(byId('nav.lock'), findsNothing);
    h.container.read(toastProvider).show('Should stay hidden');
    await h.settle();
    expect(byId('toast'), findsNothing, reason: 'notifications are suppressed');

    final glyph = byId('toybox.grownups');
    final g = await tester.startGesture(tester.getCenter(glyph));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3, milliseconds: 200));
    await g.up();
    await h.settle(30);
    expect(h.container.read(deviceSettingsProvider).toddlerLock, isFalse);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/');
    await h.shutdown();
    handle.dispose();
  });
}
