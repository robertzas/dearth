import 'dart:math' as math;

import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

DTheme _theme(DThemeMode mode) => DTheme(
      colors: DColors.of(mode),
      scale: 1,
      displayClass: DisplayClass.wallL,
      policy: TierPolicy.of(PerfTier.t2),
    );

Widget _host(DTheme t, Widget child) => MaterialApp(
      theme: buildThemeData(t),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  testWidgets('UX-13/M6: light DChip person text meets AA on its rendered tint', (tester) async {
    final t = _theme(DThemeMode.light);
    for (var i = 0; i < kProfileColors.length; i++) {
      final pc = PersonColors.of(i, DColors.light);
      await tester.pumpWidget(_host(t, DChip(label: 'Person $i', personColor: pc)));
      await tester.pumpAndSettle();
      final text = tester.widget<Text>(find.text('Person $i'));
      final container = tester.widget<Container>(find.descendant(of: find.byType(DChip), matching: find.byType(Container)));
      final bg = (container.decoration! as BoxDecoration).color!;
      expect(bg, pc.tint, reason: 'color $i');
      expect(_contrast(text.style!.color!, bg), greaterThanOrEqualTo(4.5), reason: 'color $i');
    }
  });

  testWidgets('UX-13/M6: light tonal button text meets AA on its accent tint', (tester) async {
    final t = _theme(DThemeMode.light);
    await tester.pumpWidget(_host(t, DButton(label: 'Tonal', tone: DButtonTone.tonal, onPressed: () {})));
    final text = tester.widget<Text>(find.text('Tonal'));
    final container = tester.widget<Container>(find.descendant(of: find.byType(DButton), matching: find.byType(Container)));
    final bg = (container.decoration! as BoxDecoration).color!;
    expect(bg, DColors.light.accentTint);
    expect(text.style!.color, DColors.light.accent);
    expect(_contrast(text.style!.color!, bg), greaterThanOrEqualTo(4.5));
  });
}
