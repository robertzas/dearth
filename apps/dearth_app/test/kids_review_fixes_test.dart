import 'dart:async';

import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/features/kids/sticker_book.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Size;

import 'support/app_harness.dart';

/// Regression tests for the Kids screen, sticker book and reward surprise:
/// the protected tab relocks, the choice row fits a tiny phone, and reduced
/// motion skips the gift-box wobble.
void main() {
  Future<void> enterPin(WidgetTester tester, AppHarness h, String pin) async {
    for (final d in pin.split('')) {
      await tester.tap(byId('pin.key.$d'));
      await h.settle(1);
    }
    await tester.tap(byId('pin.key.ok'));
    await h.settle(10);
  }

  testWidgets('SPEC §9.3: relocking grown-up mode returns Kids to a kid tab and resets the Grown-ups choice', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [w.op('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)})]);
    h.container.read(routerProvider).go('/kids');
    await h.settle();
    expect(byId('kids.myday'), findsOneWidget);

    await tester.tap(byId('kids.tab.grown-ups'));
    await h.settle();
    expect(byId('grownup.sheet'), findsOneWidget);
    await enterPin(tester, h, '2468');
    expect(byId('grownup.sheet'), findsNothing);
    expect(find.text('HOUSEHOLD CHORES TODAY'), findsOneWidget);
    expect(byId('kids.myday'), findsNothing);

    // Auto-relock (or any lock) must close the protected view.
    h.container.read(grownUpProvider.notifier).lock();
    await h.settle();
    expect(find.text('HOUSEHOLD CHORES TODAY'), findsNothing);
    expect(byId('kids.myday'), findsOneWidget);

    // Unlocking again does not resurrect the old tab choice.
    expect(await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468')), isTrue);
    await h.settle();
    expect(find.text('HOUSEHOLD CHORES TODAY'), findsNothing);
    expect(byId('kids.myday'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('the sticker book’s four choices fit a 320 dp phone without overflow', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, size: const Size(320, 568));
    await h.write((w) => [
          w.op('ledger_entries', 'sticker-for-layout', {
            'profile_id': 'p-ava',
            'currency': Currency.sticker,
            'delta': 1,
            'reason': 'demo',
            'at_ms': h.container.read(appClockProvider).nowMs(),
          }, kind: OpKind.insertOnly),
        ]);
    final kid = h.container.read(kidsProvider).firstWhere((k) => k.id == 'p-ava');
    final ctx = tester.element(byId('screen.home'));
    unawaited(openStickerBook(ctx, kid));
    await tester.pump();
    await h.settle();
    expect(byId('screen.stickers'), findsOneWidget);
    expect(tester.takeException(), isNull);
    for (var i = 0; i < 4; i++) {
      final spot = byId('stickers.choice.$i');
      expect(spot, findsOneWidget);
      final rect = tester.getRect(spot);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
      expect(rect.width, greaterThan(24));
    }
    expect(tester.takeException(), isNull);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('SPEC §11.4: reduced motion opens the reward surprise without the wobble', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester);
    await h.write((w) => [
          w.op('devices', Session.demoDeviceId, {
            'settings': const DeviceSettings(reducedMotion: true).settingsJson(),
          }),
          w.op('ledger_entries', 'jar-topup-reduced', {
            'profile_id': 'p-ava',
            'currency': Currency.jar,
            'delta': 10,
            'reason': 'demo',
            'at_ms': h.container.read(appClockProvider).nowMs(),
          }, kind: OpKind.insertOnly),
        ]);
    h.container.read(routerProvider).go('/kids');
    await h.settle();
    await tester.ensureVisible(byId('kids.jar.open'));
    await h.settle();
    await tester.tap(byId('kids.jar.open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(byId('kids.surprise'), findsOneWidget);
    expect(find.text('What’s inside?'), findsNothing, reason: 'no wobble phase');
    expect(find.text('Opening…'), findsNothing);
    expect(find.text('Yay!'), findsOneWidget);
    await h.shutdown();
    handle.dispose();
  });
}
