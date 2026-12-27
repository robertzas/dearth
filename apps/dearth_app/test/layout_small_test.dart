import 'dart:convert';

import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/app_harness.dart';

/// Small-phone layout coverage (SPEC §11.2, §11.10): 320×568 with the
/// independent text size at its largest setting must not overflow the Home
/// header/cards, onboarding, or the locked/recovery Settings empty states.
void main() {
  const small = Size(320, 568);

  Future<void> applyTextScale(AppHarness h) async {
    final id = h.container.read(sessionProvider).effectiveDeviceId;
    await h.write((w) => [
          w.op('devices', id, {
            'settings': jsonEncode({...const DeviceSettings().settingsJson(), 'textScale': 1.3}),
          }),
        ]);
    await h.settle(20);
  }

  testWidgets('320×568 @1.3: onboarding lays out without overflow', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.boot(tester, size: small);
    await h.settle();
    await applyTextScale(h);
    expect(byId('screen.onboarding'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('320×568 @1.3: Home header and cards lay out without overflow', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, size: small);
    await applyTextScale(h);
    expect(byId('screen.home'), findsOneWidget);
    expect(byId('home.clock'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    // The next tab's cards (Today/Calendar) also fit at the narrowest width.
    h.container.read(routerProvider).go('/calendar');
    await h.settle();
    expect(byId('screen.calendar'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('320×568 @1.3: the Settings locked empty state lays out without overflow', (tester) async {
    final handle = tester.ensureSemantics();
    final api = HubApi(Uri.parse('http://hub.test'), token: 't', client: MockClient((_) async => http.Response('{}', 404)));
    addTearDown(api.close);
    final h = await AppHarness.boot(tester, size: small, overrides: [
      initialSessionProvider.overrideWithValue(
        const Session(mode: SessionMode.hub, hubUrl: 'http://hub.test', deviceId: 'd-display', token: 't', role: DeviceRole.kitchen, admin: false, deviceName: 'Display'),
      ),
      hubApiProvider.overrideWithValue(api),
      syncClientProvider.overrideWithValue(null),
    ]);
    final m = Mutator(store: SyncStore(h.db), clock: HlcClock('seed'), sink: (_) async {});
    await tester.runAsync(() => m.commit([
          m.makeOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'color': 0, 'emoji': '👩', 'sort_key': 'a', 'pin_hash': hashPin('2468', iterations: 1)}),
          m.makeOp('devices', 'd-display', {
            'name': 'Display',
            'role': DeviceRole.kitchen,
            'settings': jsonEncode({...const DeviceSettings().settingsJson(), 'textScale': 1.3}),
          }),
        ]));
    await h.settle(30);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    expect(byId('screen.settings.locked'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });
}
