import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/features/kids/celebration.dart';
import 'package:dearth_app/features/kids/kids_screen.dart';
import 'package:dearth_app/features/toybox/games/game_widgets.dart';
import 'package:dearth_app/features/weather/weather_chart.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// SPEC §12.2: what stands still is drawn from an image, and nothing that
/// moves or fades needs a layer; §12.6: memory pressure lets the images go.
void main() {
  Iterable<RawImage> images(WidgetTester tester, Finder within) => tester.widgetList<RawImage>(find.descendant(of: within, matching: find.byType(RawImage)));

  testWidgets('SPEC §12.6: memory pressure clears the emoji and still pictures as well; those on screen come back', (tester) async {
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/toybox');
    await h.settle();
    h.container.read(routerProvider).go('/kids');
    await h.settle();
    final emoji = find.descendant(of: find.byType(DEmoji), matching: find.byType(RawImage));
    final before = tester.widget<RawImage>(emoji.first).image!;
    tester.binding.handleMemoryPressure();
    await tester.pump();
    expect(before.debugDisposed, isTrue);
    for (final i in tester.widgetList<RawImage>(find.byType(RawImage))) {
      expect(i.image?.debugDisposed ?? false, isFalse);
    }
    expect(emoji, findsWidgets);
    expect(tester.takeException(), isNull);
    await h.shutdown();
  });

  testWidgets('SPEC §12.2: a celebration fades its emoji and its praise by their own alpha, under no Opacity', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/kids');
    await h.settle();
    celebrate(tester.element(find.byType(KidsScreen)), emoji: '🦷', buddy: '🦊', message: 'High five!');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final party = byId('celebration');
    expect(party, findsOneWidget);
    expect(find.ancestor(of: party, matching: find.byType(Opacity)), findsNothing);
    expect(find.descendant(of: party, matching: find.byType(Opacity)), findsNothing);
    expect(find.descendant(of: party, matching: find.byType(Text)), findsNothing);
    expect(images(tester, party), isNotEmpty);
    expect(images(tester, party).map((i) => i.opacity), everyElement(isNotNull));
    expect(find.bySemanticsLabel('High five!'), findsOneWidget, reason: 'still read out');
    await tester.pump(const Duration(seconds: 5));
    await h.settle(3);
    expect(byId('celebration'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §12.2: a game’s backdrop is one still image behind its child, which gets the whole box', (tester) async {
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Backdrop(top: Color(0xFF8FD3FE), bottom: Color(0xFFE3F5FF), child: SizedBox(key: Key('game'))),
    ));
    expect(tester.getSize(find.byKey(const Key('game'))), tester.getSize(find.byType(Backdrop)));
    expect(images(tester, find.byType(Backdrop)).single.image!.width, 1);
  });

  testWidgets('FR-WX-06: the hourly chart is an image, painted again when a new forecast changes the same hours', (tester) async {
    Widget chart(double temp) => MaterialApp(
          theme: buildThemeData(DTheme(colors: DColors.light, scale: 1, displayClass: DisplayClass.wallL, policy: TierPolicy.of(PerfTier.t1))),
          home: Center(
            child: SizedBox(
              width: 600,
              child: HourlyChart(hours: [for (var i = 0; i < 24; i++) WxHour(timeMs: i * 3600000, tempC: temp + i)], imperial: false, nowMs: 0, hourLabel: (ms) => '${ms ~/ 3600000}'),
            ),
          ),
        );
    await tester.pumpWidget(chart(10));
    final first = images(tester, find.byType(HourlyChart)).single.image!;
    await tester.pumpWidget(chart(20));
    expect(first.debugDisposed, isTrue, reason: 'the old picture is let go');
    expect(images(tester, find.byType(HourlyChart)).single.image!.debugDisposed, isFalse);
  });
}
