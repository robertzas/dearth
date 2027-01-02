import 'dart:ui' show Tristate;

import 'package:dearth_app/app/router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// FR-CMP-02: the phone companion bar keeps Toybox in More and keeps More
/// selected while the Toybox is open.
void main() {
  testWidgets('FR-CMP-02: More on a phone lists Toybox, opens it and stays selected', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, size: const Size(390, 844));
    expect(byId('nav.more'), findsOneWidget);
    await tester.tap(byId('nav.more'));
    await h.settle();
    expect(byId('nav.more.sheet'), findsOneWidget);
    await tester.ensureVisible(byId('more.toybox'));
    await h.settle(2);
    expect(labelOf(tester, 'more.toybox'), 'Toys');
    await tester.tap(byId('more.toybox'));
    await h.settle(10);
    expect(byId('nav.more.sheet'), findsNothing);
    expect(byId('screen.toybox'), findsOneWidget);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/toybox');
    expect(tester.getSemantics(byId('nav.more')).flagsCollection.isSelected, Tristate.isTrue, reason: 'More stays highlighted while on Toybox');
    await h.shutdown();
    handle.dispose();
  });
}
