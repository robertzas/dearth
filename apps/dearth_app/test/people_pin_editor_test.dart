import 'package:dearth_app/app/router.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/app_harness.dart';

/// SPEC §9.1 / FR-SET-02: setting an adult PIN in People accepts 4–6 digits,
/// matching onboarding; 4-digit PINs submit with OK and must be confirmed.
void main() {
  Future<void> enterPin(WidgetTester tester, AppHarness h, String digits, {required bool ok}) async {
    for (final d in digits.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    if (ok) {
      await tester.tap(byId('pin.key.ok'));
      await h.settle(30);
    }
  }

  testWidgets('the People PIN editor chooses and confirms a 5-digit PIN, then saves the verified hash', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/settings/people');
    await h.settle();
    await tester.tap(byId('people.add'));
    await h.settle();
    await tester.enterText(find.descendant(of: byId('profile.name'), matching: find.byType(EditableText)), 'Grandma');
    await h.settle();
    await tester.ensureVisible(byId('profile.pin.set'));
    await tester.tap(byId('profile.pin.set'));
    await h.settle();
    expect(find.text('Choose a 4–6 digit PIN'), findsOneWidget);
    expect(find.text('Choose a 4-digit PIN'), findsNothing);

    await enterPin(tester, h, '12345', ok: false);
    expect(find.text('Enter it again'), findsNothing, reason: '5 digits may grow to 6 until OK is tapped');
    await tester.tap(byId('pin.key.ok'));
    await h.settle(3);
    expect(find.text('Enter it again'), findsOneWidget);
    await enterPin(tester, h, '12345', ok: true);
    expect(find.text('Enter it again'), findsNothing, reason: 'confirmed: the PIN sheet closes');

    await tester.ensureVisible(byId('profile.save'));
    await tester.tap(byId('profile.save'));
    await h.settle(6);
    expect(byId('profile.editor'), findsNothing);
    final people = (await tester.runAsync(() => h.db.select(h.db.profiles).get()))!;
    final grandma = people.singleWhere((p) => p.name == 'Grandma');
    expect(grandma.pinHash, isNotNull);
    expect(verifyPin('12345', grandma.pinHash!), isTrue);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('a 4-digit People PIN needs OK for both entries; a wrong confirmation returns to choosing', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/settings/people');
    await h.settle();
    await tester.tap(byId('people.add'));
    await h.settle();
    await tester.enterText(find.descendant(of: byId('profile.name'), matching: find.byType(EditableText)), 'Nana');
    await h.settle();
    await tester.ensureVisible(byId('profile.pin.set'));
    await tester.tap(byId('profile.pin.set'));
    await h.settle();

    await enterPin(tester, h, '2468', ok: false);
    expect(find.text('Enter it again'), findsNothing, reason: 'a 4-digit PIN only submits with OK');
    await tester.tap(byId('pin.key.ok'));
    await h.settle(3);
    expect(find.text('Enter it again'), findsOneWidget);

    await enterPin(tester, h, '1111', ok: true);
    expect(find.text('Choose a 4–6 digit PIN'), findsOneWidget, reason: 'mismatch resets to choose');
    expect(find.text('Enter it again'), findsNothing);

    await enterPin(tester, h, '2468', ok: true);
    expect(find.text('Enter it again'), findsOneWidget);
    await enterPin(tester, h, '2468', ok: true);
    expect(find.text('Enter it again'), findsNothing);

    await tester.ensureVisible(byId('profile.save'));
    await tester.tap(byId('profile.save'));
    await h.settle(6);
    expect(byId('profile.editor'), findsNothing);
    final people = (await tester.runAsync(() => h.db.select(h.db.profiles).get()))!;
    final nana = people.singleWhere((p) => p.name == 'Nana');
    expect(verifyPin('2468', nana.pinHash!), isTrue);
    expect(verifyPin('1111', nana.pinHash!), isFalse);
    await h.shutdown();
    handle.dispose();
  });
}
