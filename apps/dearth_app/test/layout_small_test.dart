import 'dart:convert';

import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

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
    await h.settle();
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
        const Session(mode: SessionMode.hub, hubUrl: 'http://hub.test', deviceId: 'd-display', token: 't', deviceName: 'Display'),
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

  testWidgets('320×568 @1.3: the PIN reset panel lays out without overflow', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, size: small);
    await applyTextScale(h);
    await tester.runAsync(() => h.container.read(grownUpProvider.notifier).requirePinReset());
    await h.settle(4);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(byId('settings.pinreset.pad'), findsOneWidget);
    expect(byId('settings.pinreset.noadult'), findsNothing);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await tester.ensureVisible(byId('pin.key.9'));
    await h.settle(2);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });

  testWidgets('320×568 @1.3: the child-only PIN reset name field and pad lay out without overflow', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await AppHarness.demo(tester, size: small);
    await h.write((w) => [
          w.op('profiles', 'p-mom', {'archived': true}),
          w.op('profiles', 'p-dad', {'archived': true}),
        ]);
    await h.settle();
    await applyTextScale(h);
    await tester.runAsync(() => h.container.read(grownUpProvider.notifier).requirePinReset());
    await h.settle(4);
    h.container.read(routerProvider).go('/settings');
    await h.settle();
    expect(byId('settings.pinreset'), findsOneWidget);
    expect(byId('settings.pinreset.noadult'), findsOneWidget);
    expect(byId('settings.pinreset.name'), findsOneWidget);
    expect(byId('settings.pinreset.pad'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await tester.ensureVisible(byId('settings.pinreset.name'));
    await h.settle(2);
    await tester.ensureVisible(byId('pin.key.9'));
    await h.settle(2);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });

  Future<AppHarness> restrictedDisplay(WidgetTester tester, String role) async {
    final now = AppHarness.defaultNow.millisecondsSinceEpoch;
    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.url.path == '/api/auth/unlock') {
          return http.Response(
            jsonEncode({'profileId': 'p-mom', 'proof': 'proof-1', 'untilMs': now + 2 * 60 * 1000, 'nowMs': now, 'ttlMs': 2 * 60 * 1000}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(api.close);
    final h = await AppHarness.boot(tester, size: small, overrides: [
      initialSessionProvider.overrideWithValue(
        Session(mode: SessionMode.hub, hubUrl: 'http://hub.test', deviceId: 'd-display', token: 't', role: role, deviceName: 'Kid display'),
      ),
      hubApiProvider.overrideWithValue(api),
      syncClientProvider.overrideWithValue(null),
    ]);
    final m = Mutator(store: SyncStore(h.db), clock: HlcClock('seed'), sink: (_) async {});
    await tester.runAsync(() => m.commit([
          m.makeOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'color': 0, 'emoji': '👩', 'sort_key': 'a'}),
          m.makeOp('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child, 'color': 8, 'emoji': '🧒', 'sort_key': 'b'}),
          m.makeOp('devices', 'd-display', {
            'name': 'Kid display',
            'role': role,
            'settings': jsonEncode({...const DeviceSettings().settingsJson(), 'textScale': 1.3}),
          }),
        ]));
    await h.settle(30);
    final ok = await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468'));
    expect(ok, isTrue);
    await h.settle(10);
    return h;
  }

  for (final role in [DeviceRole.kidRoom, DeviceRole.custom]) {
    testWidgets('320×568 @1.3: restricted $role Device, Toybox and Photo frame & night screens lay out without overflow', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await restrictedDisplay(tester, role);
      final router = h.container.read(routerProvider);

      router.go('/settings/device');
      await h.settle();
      expect(byId('screen.settings.device'), findsOneWidget);
      expect(byId('device.role'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expectNoFallbackText();
      await tester.ensureVisible(byId('device.role'));
      await h.settle(2);
      expect(tester.takeException(), isNull);
      expectNoFallbackText();

      router.go('/settings/toybox');
      await h.settle();
      expect(byId('screen.settings.toybox'), findsOneWidget);
      expect(byId('toybox.restricted'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expectNoFallbackText();

      router.go('/settings/screensaver');
      await h.settle();
      expect(byId('screen.settings.screensaver'), findsOneWidget);
      expect(byId('screensaver.restricted'), findsOneWidget);
      expect(byId('device.keepawake'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expectNoFallbackText();
      await tester.ensureVisible(byId('device.keepawake'));
      await h.settle(2);
      expect(tester.takeException(), isNull);
      expectNoFallbackText();

      await h.shutdown();
      handle.dispose();
    });
  }

  testWidgets('320×568 @1.3: Hub admin device rows and the role sheet lay out without overflow', (tester) async {
    final handle = tester.ensureSemantics();
    final devices = <Map<String, Object?>>[
      {'id': 'd-display', 'name': 'Kitchen frame', 'role': 'kitchen', 'admin': true, 'online': true},
      {'id': 'dev-kid', 'name': 'Kid tablet', 'role': 'kid_room', 'admin': false, 'online': true},
    ];
    http.Response ok(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});
    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/status') {
          return ok({'hub': {'version': 'test', 'seq': 1}, 'devices': devices, 'pendingPairings': <Object>[]});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final h = await AppHarness.boot(tester, size: small, overrides: [
      initialSessionProvider.overrideWithValue(
        const Session(mode: SessionMode.hub, hubUrl: 'http://hub.test', deviceId: 'd-display', token: 't', admin: true, deviceName: 'Kitchen frame'),
      ),
      hubApiProvider.overrideWithValue(api),
      syncClientProvider.overrideWithValue(null),
    ]);
    final m = Mutator(store: SyncStore(h.db), clock: HlcClock('seed'), sink: (_) async {});
    await tester.runAsync(() => m.commit([
          m.makeOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'color': 0, 'emoji': '👩', 'sort_key': 'a'}),
          m.makeOp('devices', 'd-display', {
            'name': 'Kitchen frame',
            'role': DeviceRole.kitchen,
            'settings': jsonEncode({...const DeviceSettings().settingsJson(), 'textScale': 1.3}),
          }),
        ]));
    await h.settle(30);
    h.container.read(routerProvider).go('/settings/hub');
    await h.settle();
    expect(byId('screen.settings.hub'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await tester.scrollUntilVisible(byId('hub.device.dev-kid'), 200, scrollable: find.byType(Scrollable).first);
    await h.settle(3);
    expect(byId('hub.device.dev-kid.role'), findsOneWidget);
    expect(byId('hub.device.dev-kid.remove'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await tester.ensureVisible(byId('hub.device.dev-kid.role'));
    await h.settle(2);
    await tester.tap(byId('hub.device.dev-kid.role'));
    await h.settle();
    expect(byId('hub.device.dev-kid.sheet'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await tester.ensureVisible(byId('hub.device.dev-kid.save'));
    await h.settle(2);
    expect(tester.takeException(), isNull);
    expectNoFallbackText();
    await h.shutdown();
    handle.dispose();
  });
}
