import 'package:dearth_app/features/calendar/views/painted.dart';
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

Widget _host(DTheme t, Widget child) => MaterialApp(
      theme: buildThemeData(t),
      home: DThemeScope(theme: t, child: Scaffold(body: Center(child: SizedBox(width: 200, height: 200, child: child)))),
    );

/// SPEC §11.4: painted tap targets skip their press fade under reduced motion.
void main() {
  for (final reduced in [true, false]) {
    testWidgets('SPEC §11.4: painted target press animation ${reduced ? 'is skipped' : 'runs'} with reducedMotion=$reduced', (tester) async {
      var taps = 0;
      await tester.pumpWidget(_host(
        _theme(reduced: reduced),
        PaintedTargets(
          radius: const Radius.circular(8),
          targets: [
            PaintedTarget(
              id: 'test.target',
              label: 'Target',
              box: (_) => const Rect.fromLTWH(0, 0, 200, 200),
              onTap: () => taps++,
            ),
          ],
          child: const SizedBox.expand(),
        ),
      ));
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(tester.getCenter(find.byType(PaintedTargets)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.binding.transientCallbackCount, reduced ? 0 : greaterThan(0));
      await gesture.up();
      await tester.pump();
      expect(taps, 1);
    });
  }
}
