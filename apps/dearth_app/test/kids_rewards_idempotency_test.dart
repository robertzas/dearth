import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// M5 / FR-KID-13/14: reward actions are idempotent on kid surfaces; a double
/// tap must not spend a full jar twice or stack duplicate redemption requests.
void main() {
  testWidgets('M5: double-tapping kids.jar.open spends a full jar once and shows one surprise', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    // Demo Ava starts with 4 jar tokens; capacity defaults to 10.
    await h.write((w) => [
          w.op('ledger_entries', 'jar-topup-m5', {
            'profile_id': 'p-ava',
            'currency': Currency.jar,
            'delta': 6,
            'reason': 'demo',
            'at_ms': h.container.read(appClockProvider).nowMs(),
          }, kind: OpKind.insertOnly),
        ]);
    h.container.read(routerProvider).go('/kids');
    await h.settle();
    await tester.ensureVisible(byId('kids.jar.open'));
    await h.settle(2);

    await tester.tap(byId('kids.jar.open'));
    await tester.tap(byId('kids.jar.open'), warnIfMissed: false);
    await h.settle(40);

    final ledger = (await tester.runAsync(() => h.db.select(h.db.ledgerEntries).get()))!;
    final reveals = ledger.where((e) => e.reason == LedgerReason.jarReveal && e.profileId == 'p-ava').toList();
    expect(reveals, hasLength(1), reason: 'one tap opens the jar; the second in-flight tap is ignored');
    expect(reveals.single.delta, -10);
    expect(balances(ledger, 'p-ava')[Currency.jar], 0);
    expect(byId('kids.surprise'), findsOneWidget, reason: 'one reveal dialog');
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('M5: double-tapping kids.stars.redeem creates one pending request', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [
          w.op('profiles', 'p-ava', {'kid_stage': KidStage.preschool}),
          w.op('ledger_entries', 'star-topup-m5', {
            'profile_id': 'p-ava',
            'currency': Currency.star,
            'delta': 2,
            'reason': 'demo',
            'at_ms': h.container.read(appClockProvider).nowMs(),
          }, kind: OpKind.insertOnly),
        ]);
    h.container.read(routerProvider).go('/kids');
    await h.settle();
    await tester.ensureVisible(byId('kids.stars.redeem'));
    await h.settle(2);

    await tester.tap(byId('kids.stars.redeem'));
    await tester.tap(byId('kids.stars.redeem'), warnIfMissed: false);
    await h.settle();

    final requests = (await tester.runAsync(() => h.db.select(h.db.redemptions).get()))!;
    expect(requests.where((r) => r.profileId == 'p-ava').length, 1, reason: 'one pending ask, not a duplicate on double tap');
    expect(requests.single.status, RedemptionStatus.pending);
    expect(byId('kids.stars.asked'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
}
