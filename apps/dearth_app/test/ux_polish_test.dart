import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/features/toybox/toybox_screen.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  test('FR-SET-04: the Toybox game hues all carry legible ink (UX-5)', () {
    for (final e in kGameHues.entries) {
      expect(_contrast(inkOnColor(e.value), e.value), greaterThanOrEqualTo(4.5), reason: e.key);
    }
  });

  test('ARCH-21: DeviceSettings round-trips every stored field', () {
    const original = DeviceSettings(
      role: DeviceRole.personal,
      name: 'Kitchen frame',
      orientation: 'landscape',
      diagonalIn: 27.5,
      viewingDistance: 'far',
      tierOverride: 't1',
      theme: 'evening',
      userScale: 1.2,
      idleMinutes: 2,
      screensaver: false,
      nightMode: false,
      keepAwake: false,
      reducedMotion: true,
      textScale: 1.3,
      highContrast: true,
      colorBlind: true,
      sounds: false,
      haptics: false,
      toddlerLock: true,
      brightness: 'system',
      brightnessBias: 1,
      nightScreen: 'off',
      darkRoomNight: true,
      updates: 'nightly',
    );
    final d = Device(
      id: 'd1',
      syncClock: '{}',
      syncHlc: 'h',
      syncSeq: 0,
      deleted: false,
      name: original.name,
      role: original.role,
      orientation: original.orientation,
      diagonalIn: original.diagonalIn,
      viewingDistance: original.viewingDistance,
      tierOverride: original.tierOverride,
      settings: 's',
    );
    final row = d.copyWith(settings: encodeJson(original.settingsJson()));
    final parsed = DeviceSettings.fromRow(row);
    expect(parsed, original);
    expect(parsed.hashCode, original.hashCode);
  });

  testWidgets('FR-SET-04 / FR-SET-01: accessibility and screen-size settings persist and preview live', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/settings/device');
    await h.settle();
    await tester.ensureVisible(byId('device.textscale.larger'));
    await tester.tap(byId('device.textscale.larger'));
    await h.settle();
    expect(h.container.read(deviceSettingsProvider).textScale, 1.3);
    await tester.ensureVisible(byId('device.highcontrast'));
    await tester.tap(byId('device.highcontrast'));
    await h.settle();
    expect(h.container.read(deviceSettingsProvider).highContrast, isTrue);
    await tester.ensureVisible(byId('device.colorblind'));
    await tester.tap(byId('device.colorblind'));
    await h.settle();
    expect(h.container.read(deviceSettingsProvider).colorBlind, isTrue);
    // The theme picks up the independent text scale and palette.
    final ctx = tester.element(byId('device.colorblind'));
    expect(DTheme.of(ctx).textScale, 1.3);
    expect(DTheme.of(ctx).text.body.fontSize, greaterThan(0));
    await tester.ensureVisible(byId('device.diagonal'));
    await h.settle();
    await tester.tap(byId('device.diagonal'));
    await h.settle();
    expect(byId('device.diagonal.sheet'), findsOneWidget);
    expect(find.textContaining('Measure the lit diagonal'), findsOneWidget);
    await tester.tap(byId('device.diagonal.save'));
    await h.settle();
    expect(h.container.read(deviceSettingsProvider).diagonalIn, isNotNull);
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('UX-21: “This week” starts on the household week start', (tester) async {
    final handle = tester.ensureSemantics();
    // Demo clock is Saturday 2026-10-03. Sunday-start week: Sep 27; Monday: Sep 28.
    final h = await AppHarness.demo(tester, overrides: [weekStartProvider.overrideWithValue(DateTime.monday)]);
    await h.settle();
    expect(byId('home.week.2026-09-28'), findsOneWidget);
    expect(byId('home.week.2026-09-27'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('UX-22: the compact phone Today header shows the clock', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, size: const Size(390, 844));
    await h.settle();
    expect(byId('home.clock'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
  test('ARCH-17: the UI profile palette matches the core palette values', () {
    expect(kProfileColors, [for (final p in kProfilePalette) Color(p.$2)]);
    expect(kNoteColors, hasLength(6));
  });

}
