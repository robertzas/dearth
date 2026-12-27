import 'dart:convert';

import 'package:dearth_app/app/display_state.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/features/calendar/agenda_row.dart';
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

DTheme _theme(DThemeMode mode, {bool highContrast = false, bool colorBlind = false}) => DTheme(
      colors: DColors.of(mode, highContrast: highContrast, colorBlind: colorBlind),
      scale: 1,
      displayClass: DisplayClass.wallL,
      policy: TierPolicy.of(PerfTier.t2),
    );

Widget _host(DTheme t, Widget child) => MaterialApp(
      theme: buildThemeData(t),
      home: DThemeScope(theme: t, child: Scaffold(body: Center(child: child))),
    );

/// §11.9: components paint their semantic fills with the matching on-ink
/// token, not hardcoded white, including evening/night/color-blind palettes.
void main() {
  testWidgets('NowDivider uses onDanger in evening, night high-contrast and color-blind-safe palettes', (tester) async {
    for (final (mode, hc, cb) in const [
      (DThemeMode.evening, false, false),
      (DThemeMode.night, true, false),
      (DThemeMode.night, false, true),
      (DThemeMode.light, false, true),
    ]) {
      final t = _theme(mode, highContrast: hc, colorBlind: cb);
      await tester.pumpWidget(_host(t, const NowDivider(label: 'Now')));
      final text = tester.widget<Text>(find.text('Now'));
      expect(text.style?.color, t.colors.onDanger, reason: '${mode.name} hc=$hc cb=$cb');
      expect(_contrast(t.colors.onDanger, t.colors.danger), greaterThanOrEqualTo(4.5));
    }
  });

  testWidgets('the kid timeline done badge uses onSuccess in evening and night high-contrast', (tester) async {
    for (final (mode, hc, cb) in const [
      (DThemeMode.evening, false, false),
      (DThemeMode.night, true, false),
      (DThemeMode.night, false, true),
    ]) {
      final handle = tester.ensureSemantics();
      final h = await AppHarness.demo(tester, overrides: [themeModeProvider.overrideWithValue(mode)]);
      await h.write((w) => [
            w.op('devices', Session.demoDeviceId, {
              'settings': jsonEncode(DeviceSettings(highContrast: hc, colorBlind: cb).settingsJson()),
            }),
          ]);
      h.container.read(routerProvider).go('/calendar');
      await h.settle();
      await tester.tap(byId('cal.view.timeline'));
      await h.settle();
      final badge = find.descendant(of: byId('timeline.p-ava.stop.routine-rt-morning'), matching: find.byIcon(Icons.check_rounded));
      expect(badge, findsOneWidget);
      final colors = DColors.of(mode, highContrast: hc, colorBlind: cb);
      expect(tester.widget<Icon>(badge).color, colors.onSuccess, reason: '${mode.name} hc=$hc cb=$cb');
      expect(_contrast(colors.onSuccess, colors.success), greaterThanOrEqualTo(4.5));
      await h.shutdown();
      handle.dispose();
    }
  });

  testWidgets('a ringing timer pill uses onWarning on color-blind-safe night', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, overrides: [themeModeProvider.overrideWithValue(DThemeMode.night)]);
    await h.write((w) => [
          w.op('devices', Session.demoDeviceId, {
            'settings': jsonEncode(const DeviceSettings(colorBlind: true).settingsJson()),
          }),
        ]);
    await h.settle();
    final now = h.container.read(appClockProvider).nowMs();
    await h.write((w) => [w.op('kitchen_timers', 'tm-pasta', startTimerFields('Pasta', const Duration(minutes: 10), now - 10 * 60000 - 500))]);
    await h.settle(10);
    final colors = DColors.of(DThemeMode.night, colorBlind: true);
    expect(_contrast(colors.onWarning, colors.warning), greaterThanOrEqualTo(4.5));
    final pill = byId('timers.pill');
    expect(pill, findsOneWidget);
    final texts = find.descendant(of: pill, matching: find.byType(Text));
    final label = texts.evaluate().map((e) => e.widget).whereType<Text>().firstWhere((t) => (t.data ?? '').contains('done!'));
    expect(label.style?.color, colors.onWarning);
    final stop = texts.evaluate().map((e) => e.widget).whereType<Text>().firstWhere((t) => t.data == 'Stop');
    expect(stop.style?.color, colors.onWarning);
    final alarm = tester.widget<Icon>(find.descendant(of: pill, matching: find.byIcon(Icons.alarm_rounded)));
    expect(alarm.color, colors.onWarning);
    await h.shutdown();
    handle.dispose();
  });
}
