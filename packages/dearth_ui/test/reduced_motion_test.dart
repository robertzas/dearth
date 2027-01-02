import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

DTheme _theme({required bool reduced}) => DTheme(
      colors: DColors.light,
      scale: 1,
      displayClass: DisplayClass.wallL,
      policy: TierPolicy.of(PerfTier.t2),
      reducedMotion: reduced,
    );

Widget _host(DTheme t, Widget child, {bool disableAnimations = false}) => MaterialApp(
      theme: buildThemeData(t),
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(data: mq.copyWith(disableAnimations: disableAnimations), child: child!);
      },
      home: DThemeScope(theme: t, child: Scaffold(body: Center(child: child))),
    );

const _reduceCases = <(String, bool, bool)>[
  ('app setting', true, false),
  ('platform preference', false, true),
];

void main() {
  for (final (label, reducedTheme, disableAnimations) in _reduceCases) {
    testWidgets('UX-17/L5: $label reduces sheets to a <=150 ms fade without slide', (tester) async {
      await tester.pumpWidget(_host(
        _theme(reduced: reducedTheme),
        Builder(builder: (context) => DButton(label: 'Open sheet', onPressed: () => showDSheet<void>(context, title: 'Sheet', builder: (_) => const Text('Sheet body')))),
        disableAnimations: disableAnimations,
      ));
      await tester.tap(find.text('Open sheet'));
      await tester.pump();
      expect(find.ancestor(of: find.text('Sheet body'), matching: find.byType(SlideTransition)), findsNothing);
      expect(find.ancestor(of: find.text('Sheet body'), matching: find.byType(FadeTransition)), findsWidgets);
      final route = ModalRoute.of(tester.element(find.text('Sheet body')));
      expect(route, isNotNull);
      expect(route!.transitionDuration, lessThanOrEqualTo(const Duration(milliseconds: 150)));
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.text('Sheet body'), findsOneWidget);
    });

    testWidgets('UX-17/L5: $label reduces confirm dialogs to a <=150 ms fade without scale', (tester) async {
      await tester.pumpWidget(_host(
        _theme(reduced: reducedTheme),
        Builder(builder: (context) => DButton(label: 'Open dialog', onPressed: () => confirmDialog(context, title: 'Confirm?', message: 'Sure?'))),
        disableAnimations: disableAnimations,
      ));
      await tester.tap(find.text('Open dialog'));
      await tester.pump();
      expect(find.ancestor(of: find.text('Confirm?'), matching: find.byType(ScaleTransition)), findsNothing);
      expect(find.ancestor(of: find.text('Confirm?'), matching: find.byType(SlideTransition)), findsNothing);
      expect(find.ancestor(of: find.text('Confirm?'), matching: find.byType(FadeTransition)), findsWidgets);
      final route = ModalRoute.of(tester.element(find.text('Confirm?')));
      expect(route, isNotNull);
      expect(route!.transitionDuration, lessThanOrEqualTo(const Duration(milliseconds: 150)));
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.text('Confirm?'), findsOneWidget);
    });

    testWidgets('UX-17/L5: $label leaves pressables with no press animation ticker', (tester) async {
      var taps = 0;
      await tester.pumpWidget(_host(
        _theme(reduced: reducedTheme),
        DPressable(onTap: () => taps++, child: const SizedBox(width: 100, height: 100)),
        disableAnimations: disableAnimations,
      ));
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      final gesture = await tester.startGesture(tester.getCenter(find.byType(DPressable)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.binding.transientCallbackCount, 0, reason: 'reduced motion must not start a press scale ticker');
      await gesture.up();
      await tester.pump();
      expect(taps, 1);
    });
  }

  for (final (label, reducedTheme, disableAnimations) in _reduceCases) {
    testWidgets('UX-17/L5: $label leaves a wrong PIN with the static error and no shake', (tester) async {
      var submitted = 0;
      await tester.pumpWidget(_host(
        _theme(reduced: reducedTheme),
        DPinPad(
          onSubmit: (_) async {
            submitted++;
            return false;
          },
        ),
        disableAnimations: disableAnimations,
      ));
      for (final d in ['1', '2', '3', '4']) {
        await tester.tap(find.text(d));
        await tester.pump();
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(submitted, 1);
      expect(find.text('That PIN didn’t match'), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0, reason: 'the static error stays; no shake ticker runs');
    });
  }

  testWidgets('UX-17/L5 control: without reduced motion sheets slide, dialogs scale and pressables animate', (tester) async {
    await tester.pumpWidget(_host(
      _theme(reduced: false),
      Builder(builder: (context) => Column(children: [
            DButton(label: 'Open sheet', onPressed: () => showDSheet<void>(context, title: 'Sheet', builder: (_) => const Text('Sheet body'))),
            DButton(label: 'Open dialog', onPressed: () => confirmDialog(context, title: 'Confirm?')),
          ])),
    ));
    await tester.tap(find.text('Open sheet'));
    await tester.pump();
    expect(find.ancestor(of: find.text('Sheet body'), matching: find.byType(SlideTransition)), findsWidgets);
    final sheetRoute = ModalRoute.of(tester.element(find.text('Sheet body')))!;
    expect(sheetRoute.transitionDuration, greaterThan(const Duration(milliseconds: 150)));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('Sheet body'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open dialog'));
    await tester.pump();
    expect(find.ancestor(of: find.text('Confirm?'), matching: find.byType(ScaleTransition)), findsWidgets);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    var taps = 0;
    await tester.pumpWidget(_host(_theme(reduced: false), DPressable(onTap: () => taps++, child: const SizedBox(width: 100, height: 100))));
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(tester.getCenter(find.byType(DPressable)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(taps, 1);
  });
}
