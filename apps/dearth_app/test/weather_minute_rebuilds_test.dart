import 'dart:async';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/features/home/home_card.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// SPEC §12.4: a minute tick rebuilds only what its display depends on.
void main() {
  final nowMs = AppHarness.defaultNow.millisecondsSinceEpoch;
  final report = WeatherReport(
    fetchedMs: nowMs,
    current: WxCurrent(observedMs: nowMs, source: 'test', tempC: 20, condition: WxCondition.clear),
    locationLabel: 'Test',
  );

  testWidgets('SPEC §12.4: HeaderWeather does not rebuild each minute while its stale state is unchanged', (tester) async {
    final handle = tester.ensureSemantics();
    final minutes = StreamController<DateTime>.broadcast();
    addTearDown(minutes.close);
    final h = await AppHarness.demo(tester, overrides: [
      minuteProvider.overrideWith((ref) => minutes.stream),
      weatherProvider.overrideWith((ref) => Stream.value(report)),
    ]);
    await h.settle();
    Finder button() => find.byWidgetPredicate((w) => w is DPressable && w.id == 'home.weather');
    expect(button(), findsOneWidget);
    final before = tester.widget<DPressable>(button());

    minutes.add(AppHarness.defaultNow.add(const Duration(minutes: 1)));
    await h.settle(3);
    expect(byId('home.weather.stale'), findsNothing);
    expect(tester.widget<DPressable>(button()), same(before), reason: 'a fresh report stays the same widget');

    minutes.add(AppHarness.defaultNow.add(const Duration(minutes: 31)));
    await h.settle(3);
    expect(byId('home.weather.stale'), findsOneWidget);
    expect(tester.widget<DPressable>(button()), isNot(same(before)), reason: 'going stale changes the header');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §12.4: Sun & moon does not rebuild each minute while the moon and daylight display are unchanged', (tester) async {
    final handle = tester.ensureSemantics();
    final minutes = StreamController<DateTime>.broadcast();
    addTearDown(minutes.close);
    final h = await AppHarness.demo(tester, overrides: [
      minuteProvider.overrideWith((ref) => minutes.stream),
      weatherProvider.overrideWith((ref) => Stream.value(report)),
    ]);
    h.container.read(routerProvider).go('/weather');
    await h.settle();
    Finder card() => find.byWidgetPredicate((w) => w is HomeCard && w.id == 'weather.sun');
    expect(card(), findsOneWidget);
    final before = tester.widget<HomeCard>(card());
    Finder moonText() => find.descendant(of: byId('weather.moon'), matching: find.byType(Text));
    final moonBefore = tester.widget<Text>(moonText()).data;

    minutes.add(AppHarness.defaultNow.add(const Duration(minutes: 1)));
    await h.settle(3);
    expect(tester.widget<HomeCard>(card()), same(before));
    expect(tester.widget<Text>(moonText()).data, moonBefore);
    await h.shutdown();
    handle.dispose();
  });
}
