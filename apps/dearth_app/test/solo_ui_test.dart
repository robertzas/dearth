import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// "Run it on this device" (SPEC §7.2 Solo mode, FR-SET-01): the first-run
/// form. Starting the built-in Hub itself is covered in solo_test.dart (it
/// needs real sockets, which widget tests fake).
void main() {
  Future<void> type(WidgetTester tester, String id, String text) => tester.enterText(find.descendant(of: byId(id), matching: find.byType(EditableText)), text);

  Future<void> start(WidgetTester tester, AppHarness h) async {
    await tester.ensureVisible(byId('onboarding.solo.start'));
    await tester.tap(byId('onboarding.solo.start'));
    await h.settle(3);
  }

  testWidgets('FR-SET-01: "Run it on this device" asks for the household, a grown-up and a PIN before starting', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.boot(tester);
    await h.settle();
    expect(byId('onboarding.solo'), findsOneWidget, reason: 'native platforms can run the Hub inside the app');
    await tester.tap(byId('onboarding.solo'));
    await h.settle(5);
    expectNoFallbackText();
    await start(tester, h);
    expect(labelOf(tester, 'onboarding.error'), contains('household'));
    await type(tester, 'onboarding.solo.family', 'The Parkers');
    await start(tester, h);
    expect(labelOf(tester, 'onboarding.error'), contains('your name'));
    await type(tester, 'onboarding.solo.grownup', 'Sam');
    await type(tester, 'onboarding.solo.pin', '12');
    await start(tester, h);
    expect(labelOf(tester, 'onboarding.error'), contains('PIN'));
    expect(h.container.read(sessionProvider).isReady, isFalse, reason: 'nothing starts until the form is complete');
    await h.shutdown();
    handle.dispose();
  });
  testWidgets('FR-SET-01 / UX-7: first-run calibration shows a live preview and offers size, orientation and distance', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.boot(tester);
    await h.settle();
    await tester.tap(byId('onboarding.hub'));
    await h.settle();
    expect(byId('onboarding.diagonal'), findsOneWidget);
    expect(byId('onboarding.calibration.preview'), findsOneWidget);
    final before = tester.widget<Text>(find.descendant(of: byId('onboarding.calibration.preview'), matching: find.byType(Text))).style!.fontSize;
    await tester.tap(byId('onboarding.distance.far'));
    await h.settle();
    final after = tester.widget<Text>(find.descendant(of: byId('onboarding.calibration.preview'), matching: find.byType(Text))).style!.fontSize;
    expect(after, isNot(before), reason: 'the preview follows viewing distance');
    await tester.tap(byId('onboarding.orientation.portrait'));
    await h.settle();
    expect(tester.getSemantics(byId('onboarding.orientation.portrait')).flagsCollection.isSelected, Tristate.isTrue);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('FR-SET-01 / UX-7: pending calibration is applied to the device row once a session starts', (tester) async {
    final h = await AppHarness.demo(tester);
    await h.settle();
    await tester.runAsync(() => h.db.kvSet('onboarding.calibration', jsonEncode({'diagonalIn': 46.0, 'orientation': 'portrait', 'viewingDistance': 'far'})));
    // Any device-settings update re-checks the pending calibration once the row exists.
    await h.write((w) => [w.op('devices', h.container.read(sessionProvider).effectiveDeviceId, {'name': 'Renamed'})]);
    await h.settle(20);
    final s = h.container.read(deviceSettingsProvider);
    expect(s.diagonalIn, 46.0);
    expect(s.orientation, 'portrait');
    expect(s.viewingDistance, 'far');
    expect(await tester.runAsync(() => h.db.kvGet('onboarding.calibration')), isNull);
    await h.shutdown();
  });

}
