import 'dart:convert';

import 'package:dearth_app/app/destinations.dart';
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

Finder _idStart(String prefix) => find.byWidgetPredicate((w) => w is Semantics && (w.properties.identifier ?? '').startsWith(prefix));

/// Hub-paired kid-room/custom displays can unlock Settings with a Hub proof,
/// but SEC-15 keeps household writes read-only while own-row display settings
/// still save.
void main() {
  Future<AppHarness> hubDisplay(WidgetTester tester, String role, {Size size = const Size(1920, 1080)}) async {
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
        Session(mode: SessionMode.hub, hubUrl: 'http://hub.test', deviceId: 'd-display', token: 't', role: role, deviceName: 'Kid display'),
      ),
      hubApiProvider.overrideWithValue(api),
      syncClientProvider.overrideWithValue(null),
    ]);
    final seed = Mutator(store: SyncStore(h.db), clock: HlcClock('seed'), sink: (_) async {});
    await tester.runAsync(() => seed.commit([
          seed.makeOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'color': 0, 'emoji': '👩', 'sort_key': 'a'}),
          seed.makeOp('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child, 'color': 8, 'emoji': '🧒', 'sort_key': 'b'}),
          seed.makeOp('devices', 'd-display', {'name': 'Kid display', 'role': role}),
          seed.makeOp('settings', Ids.setting('household', SettingKeys.toybox), {
            'scope': 'household',
            'key': SettingKeys.toybox,
            'value': jsonEncode({'budget': 15, 'volume': 0.4}),
          }),
        ]));
    await h.settle(30);
    final ok = await tester.runAsync(() => h.container.read(grownUpProvider.notifier).unlock('2468'));
    expect(ok, isTrue);
    await h.settle(10);
    return h;
  }

  for (final role in [DeviceRole.kidRoom, DeviceRole.custom]) {
    final label = role == DeviceRole.kidRoom ? 'kid room' : 'custom';
    testWidgets('SEC-15: unlocked $label Settings hides Hub-admin controls, shows its role and still saves own-row display settings', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await hubDisplay(tester, role);
      final router = h.container.read(routerProvider);

      expect(destinationVisibleForRole(kDestinations[destinationIndex('photos')], role), isFalse);
      expect(destinationVisibleForRole(kDestinations[destinationIndex('toybox')], role), isTrue);
      expect(byId('nav.toybox'), findsOneWidget);
      expect(byId('nav.home'), findsNothing, reason: 'the wall rail only offers the Toybox');

      // People: read-only, with withheld PIN hashes reported honestly.
      router.go('/settings/people');
      await h.settle();
      expect(byId('people.add'), findsNothing);
      expect(byId('people.managed'), findsOneWidget);
      expect(find.text('People and PINs are managed on the Hub’s admin display.'), findsOneWidget, reason: 'one clear managed message, not footer + row');
      expect(labelOf(tester, 'people.p-mom'), contains('PIN managed on the Hub'));
      expect(labelOf(tester, 'people.p-mom'), isNot(contains('no PIN')));
      await tester.tap(byId('people.p-mom'), warnIfMissed: false);
      await h.settle();
      expect(byId('profile.editor'), findsNothing, reason: 'profile edits are Hub-admin-only');

      // The nav only offers sections this role can use, and says why.
      router.go('/settings');
      await h.settle();
      expect(byId('settings.restricted'), findsOneWidget);
      expect(byId('settings.nav.household'), findsNothing);
      expect(byId('settings.nav.calendars'), findsNothing);
      expect(byId('settings.nav.device'), findsOneWidget);
      expect(byId('settings.nav.toybox'), findsOneWidget);

      // Device: real role name, no role picker; own display settings save.
      router.go('/settings/device');
      await h.settle();
      expect(byId('device.role.kitchen'), findsNothing);
      expect(byId('device.role.personal'), findsNothing);
      expect(labelOf(tester, 'device.role.value'), role == DeviceRole.kidRoom ? 'Kid room' : 'Custom');
      await tester.ensureVisible(byId('device.reducedmotion'));
      await h.settle(2);
      await tester.tap(byId('device.reducedmotion'));
      await h.settle(10);
      expect(h.container.read(deviceSettingsProvider).reducedMotion, isTrue);
      await tester.ensureVisible(byId('device.textscale.larger'));
      await h.settle(2);
      await tester.tap(byId('device.textscale.larger'));
      await h.settle(10);
      expect(h.container.read(deviceSettingsProvider).textScale, 1.3);

      // Toybox: household rules are hidden, read-only insights remain.
      router.go('/settings/toybox');
      await h.settle();
      expect(byId('toybox.restricted'), findsOneWidget);
      expect(_idStart('toybox.budget'), findsNothing);
      expect(_idStart('toybox.volume'), findsNothing);
      expect(_idStart('toybox.on.'), findsNothing);
      expect(_idStart('toybox.pin.'), findsNothing);
      expect(byId('toybox.week.summary'), findsOneWidget);

      // Photo frame & night: own-row rows stay (toddler lock included), the
      // household schedule is hidden.
      router.go('/settings/screensaver');
      await h.settle();
      expect(byId('screensaver.restricted'), findsOneWidget);
      expect(byId('ss.idle.2-min'), findsNothing);
      expect(byId('device.toddlerlock'), findsOneWidget);
      await tester.ensureVisible(byId('device.keepawake'));
      await h.settle(2);
      await tester.tap(byId('device.keepawake'));
      await h.settle(10);
      expect(h.container.read(deviceSettingsProvider).keepAwake, isFalse);

      await h.shutdown();
      handle.dispose();
    });
  }

  testWidgets('SEC-15: a custom phone shows only the Toybox bar item', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await hubDisplay(tester, DeviceRole.custom, size: const Size(390, 844));
    expect(byId('nav.toybox'), findsOneWidget);
    expect(byId('nav.home'), findsNothing);
    expect(byId('nav.more'), findsNothing);
    await h.shutdown();
    handle.dispose();
  });
}
