import 'package:dearth_app/app/router.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// SPEC §9.1 / FR-SET-02: setting an adult PIN in People accepts 4–6 digits,
/// matching onboarding.
void main() {
  testWidgets('the People PIN editor chooses and confirms a 5-digit PIN', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    h.container.read(routerProvider).go('/settings/people');
    await h.settle();
    await tester.tap(byId('people.add'));
    await h.settle();
    await tester.ensureVisible(byId('profile.pin.set'));
    await tester.tap(byId('profile.pin.set'));
    await h.settle();
    expect(find.text('Choose a 4–6 digit PIN'), findsOneWidget);
    expect(find.text('Choose a 4-digit PIN'), findsNothing);
    for (final digit in ['1', '2', '3', '4', '5']) {
      await tester.tap(byId('pin.key.$digit'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await h.settle(3);
    expect(find.text('Enter it again'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
}
