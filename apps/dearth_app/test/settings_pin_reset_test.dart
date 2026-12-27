import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// OPS-5 / Solo restore: the restored household has no adult PIN, so Settings
/// first asks for a new 4–6 digit PIN (confirmed) and then unlocks normally.
void main() {
  Future<void> enterPin(WidgetTester tester, AppHarness h, String digits) async {
    for (final d in digits.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await h.settle(6);
  }

  testWidgets('OPS-5: a restored household sets and confirms a new grown-up PIN before Settings opens', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await tester.runAsync(() => h.container.read(grownUpProvider.notifier).requirePinReset());
    await h.settle(4);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(byId('settings.pinreset.pad'), findsOneWidget);
    expect(find.textContaining('restored backup has no grown-up PIN'), findsOneWidget);

    await enterPin(tester, h, '2468');
    expect(byId('settings.pinreset'), findsOneWidget, reason: 'still confirming the chosen PIN');
    expect(find.text('Enter it again'), findsOneWidget);
    await enterPin(tester, h, '2468');
    await h.settle(30);

    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    expect(byId('settings.pinreset'), findsNothing);
    expect(byId('screen.settings'), findsOneWidget, reason: 'unlocked normal Settings after setting the PIN');
    expect(h.container.read(grownUpOpenProvider), isTrue);
    final people = (await tester.runAsync(() => h.db.select(h.db.profiles).get()))!;
    final mom = people.singleWhere((p) => p.id == 'p-mom');
    expect(verifyPin('2468', mom.pinHash!), isTrue);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('OPS-5: a mismatched confirmation stays on the setup panel with the flag set', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await tester.runAsync(() => h.container.read(grownUpProvider.notifier).requirePinReset());
    await h.settle(4);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    await enterPin(tester, h, '1234');
    expect(find.text('Enter it again'), findsOneWidget);
    await enterPin(tester, h, '4321');
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(find.text('Choose a 4–6 digit PIN'), findsOneWidget);
    expect(h.container.read(grownUpProvider).pinResetRequired, isTrue);
    await enterPin(tester, h, '1234');
    await enterPin(tester, h, '1234');
    await h.settle(30);
    expect(h.container.read(grownUpProvider).pinResetRequired, isFalse);
    expect(byId('screen.settings'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
}
