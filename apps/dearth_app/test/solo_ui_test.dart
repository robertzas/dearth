import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/solo/built_in_hub.dart';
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
    await h.settle();
    final s = h.container.read(deviceSettingsProvider);
    expect(s.diagonalIn, 46.0);
    expect(s.orientation, 'portrait');
    expect(s.viewingDistance, 'far');
    expect(await tester.runAsync(() => h.db.kvGet('onboarding.calibration')), isNull);
    await h.shutdown();
  });

  testWidgets('FR-SET-01: finishing Solo onboarding unlocks grown-up mode and lands on Settings → Household', (tester) async {
    final handle = tester.ensureSemantics();
    final tmp = Directory.systemTemp.createTempSync('dearth-solo-ui-');
    // The built-in Hub runs for real on loopback; let the test client reach it.
    HttpOverrides.global = null;
    builtInHubDirOverride = '${tmp.path}/hub';
    addTearDown(() {
      builtInHubDirOverride = null;
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final h = await AppHarness.boot(tester);
    await h.settle();
    await tester.tap(byId('onboarding.solo'));
    await h.settle(5);
    await type(tester, 'onboarding.solo.family', 'The Parkers');
    await type(tester, 'onboarding.solo.grownup', 'Sam');
    await type(tester, 'onboarding.solo.pin', '2468');
    await tester.ensureVisible(byId('onboarding.solo.start'));
    await tester.tap(byId('onboarding.solo.start'));
    // The built-in Hub starts in a real isolate and syncs over loopback;
    // pump until onboarding finishes and the route lands.
    for (var i = 0; i < 80; i++) {
      await h.settle(10);
      if (h.container.read(sessionProvider).isSolo &&
          h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path == '/settings/household' &&
          byId('settings.section.household').evaluate().isNotEmpty &&
          byId('household.name').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(h.container.read(sessionProvider).isSolo, isTrue);
    expect(h.container.read(routerProvider).routerDelegate.currentConfiguration.uri.path, '/settings/household');
    expect(byId('screen.settings'), findsOneWidget);
    expect(byId('settings.section.household'), findsOneWidget);
    expect(byId('settings.locked'), findsNothing, reason: 'the adult who just chose the PIN is already unlocked');
    expect(h.container.read(grownUpOpenProvider), isTrue);
    expect(byId('household.name'), findsOneWidget, reason: 'the household settings are editable, not a locked placeholder');
    await h.shutdown();
    // The hub isolate's exit message arrives in the test's fake zone: keep
    // pumping real time while erase waits for it to stop.
    var erased = false;
    unawaited(BuiltInHub.erase().then((_) => erased = true));
    for (var i = 0; i < 80 && !erased; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(erased, isTrue, reason: 'the built-in Hub stopped cleanly');
    handle.dispose();
  });
}
