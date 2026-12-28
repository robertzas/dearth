import 'dart:convert';
import 'dart:ui' show Size;

import 'package:dearth_app/app/destinations.dart';
import 'package:dearth_app/app/grown_up.dart';
import 'package:dearth_app/app/router.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/app_harness.dart';

/// SEC-15 / SEC-3: Settings, the shell and role labels follow the
/// authoritative paired role (Welcome/session), never just a stale synced
/// `devices` row. Hub/Solo displays never offer a dead local role picker.
void main() {
  Future<AppHarness> bootDisplay(
    WidgetTester tester, {
    required SessionMode mode,
    required String sessionRole,
    required String rowRole,
    bool admin = false,
    Size size = const Size(1920, 1080),
  }) async {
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
    final h = await AppHarness.boot(tester, size: size, overrides: [
      initialSessionProvider.overrideWithValue(
        Session(mode: mode, hubUrl: 'http://hub.test', deviceId: 'd-display', token: 't', role: sessionRole, admin: admin, deviceName: 'Display'),
      ),
      hubApiProvider.overrideWithValue(api),
      syncClientProvider.overrideWithValue(null),
    ]);
    final seed = Mutator(store: SyncStore(h.db), clock: HlcClock('seed'), sink: (_) async {});
    await tester.runAsync(() => seed.commit([
          seed.makeOp('profiles', 'p-mom', {
            'name': 'Mom',
            'role': ProfileRole.adult,
            'color': 0,
            'emoji': '👩',
            'sort_key': 'a',
            'pin_hash': hashPin('2468', iterations: 1),
          }),
          seed.makeOp('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child, 'color': 8, 'emoji': '🧒', 'sort_key': 'b'}),
          seed.makeOp('devices', 'd-display', {'name': 'Display', 'role': rowRole}),
        ]));
    await h.settle(30);
    final ok = await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468'));
    expect(ok, isTrue);
    await h.settle(10);
    return h;
  }

  for (final (sessionRole, rowRole, label) in [
    (DeviceRole.kitchen, DeviceRole.personal, 'session kitchen over a stale personal row'),
    (DeviceRole.entry, DeviceRole.kitchen, 'session entry over a stale kitchen row'),
  ]) {
    testWidgets('SEC-15: a paired display labels its role from the session ($label)', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await bootDisplay(tester, mode: SessionMode.hub, sessionRole: sessionRole, rowRole: rowRole);
      h.container.read(routerProvider).go('/settings/device');
      await h.settle();
      expect(byId('device.role.kitchen'), findsNothing);
      expect(byId('device.role.personal'), findsNothing);
      expect(byId('device.role'), findsOneWidget);
      expect(labelOf(tester, 'device.role.value'), sessionRole == DeviceRole.kitchen ? 'Kitchen' : 'Entry');
      expect(labelOf(tester, 'device.role'), contains('managed on the Hub’s admin display'));
      await h.shutdown();
      handle.dispose();
    });
  }

  for (final (mode, role, admin) in [
    (SessionMode.hub, DeviceRole.kitchen, false),
    (SessionMode.hub, DeviceRole.personal, true),
    (SessionMode.solo, DeviceRole.kitchen, true),
    (SessionMode.solo, DeviceRole.personal, true),
  ]) {
    testWidgets('${mode.name} ${admin ? 'admin ' : ''}$role display has no role picker and points at the right control', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await bootDisplay(tester, mode: mode, sessionRole: role, rowRole: role, admin: admin);
      h.container.read(routerProvider).go('/settings/device');
      await h.settle();
      expect(byId('device.role.kitchen'), findsNothing);
      expect(byId('device.role.personal'), findsNothing);
      expect(byId('device.role'), findsOneWidget);
      expect(labelOf(tester, 'device.role.value'), role == DeviceRole.kitchen ? 'Kitchen' : 'Personal');
      if (admin) {
        expect(labelOf(tester, 'device.role'), contains('change it in Settings → Hub → Devices'));
        expect(labelOf(tester, 'device.role'), isNot(contains('managed on the Hub’s admin display')));
      } else {
        expect(labelOf(tester, 'device.role'), contains('managed on the Hub’s admin display'));
      }
      await h.shutdown();
      handle.dispose();
    });
  }

  for (final (sessionRole, rowRole) in [
    (DeviceRole.kidRoom, DeviceRole.kitchen),
    (DeviceRole.kitchen, DeviceRole.kidRoom),
    (DeviceRole.custom, DeviceRole.personal),
    (DeviceRole.personal, DeviceRole.custom),
  ]) {
    final restricted = isRestrictedRole(sessionRole) || isRestrictedRole(rowRole);
    testWidgets('SEC-15: session $sessionRole with a $rowRole devices row keeps nav, Settings and labels consistent', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await bootDisplay(tester, mode: SessionMode.hub, sessionRole: sessionRole, rowRole: rowRole);
      final router = h.container.read(routerProvider);
      String location() => router.routerDelegate.currentConfiguration.uri.path;

      if (restricted) {
        expect(byId('nav.toybox'), findsOneWidget);
        expect(byId('nav.home'), findsNothing, reason: 'a restricted effective role offers only the Toybox');
        router.go('/photos');
        await h.settle();
        expect(location(), '/toybox');
        router.go('/settings/household');
        await h.settle();
        expect(location(), '/settings', reason: 'restricted direct section URLs fall back to the section list');
        expect(byId('settings.restricted'), findsOneWidget);
        expect(byId('settings.nav.household'), findsNothing);
        expect(byId('settings.nav.device'), findsOneWidget);
        router.go('/settings/people');
        await h.settle();
        expect(byId('people.add'), findsNothing);
        expect(byId('people.managed'), findsOneWidget);
        expect(find.text('People and PINs are managed on the Hub’s admin display.'), findsOneWidget, reason: 'one managed message, no duplicate footer');
        router.go('/settings/device');
        await h.settle();
        expect(byId('device.role.kitchen'), findsNothing);
        expect(byId('device.role.personal'), findsNothing);
        final expected = isRestrictedRole(sessionRole) ? sessionRole : rowRole;
        expect(labelOf(tester, 'device.role.value'), expected == DeviceRole.kidRoom ? 'Kid room' : 'Custom');
        expect(labelOf(tester, 'device.role'), contains('managed on the Hub’s admin display'));
      } else {
        expect(byId('nav.home'), findsOneWidget, reason: 'an unrestricted effective role keeps the full rail');
        expect(byId('nav.toybox'), findsOneWidget);
      }
      await h.shutdown();
      handle.dispose();
    });
  }
}
